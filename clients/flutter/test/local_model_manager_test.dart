import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart';
import 'package:nova_mobile/local_models/mirror_probe.dart';

const _gib = 1024 * 1024 * 1024;
const _ms = 'https://modelscope.cn/models/m/resolve/master';
const _hf = 'https://huggingface.co/m/resolve/abc';

String _sha(List<int> bytes) => crypto.sha256.convert(bytes).toString();
String _part(String name, List<int> bytes) =>
    '$name.${_sha(bytes).substring(0, 12)}.part';

class FakeTransport implements LocalModelTransport {
  FakeTransport(this.bodies);

  final Map<String, List<int>> bodies;
  final archives = <String, Map<String, String>>{};
  final fetches = <String>[];
  final policies = <bool>[];
  bool expensive = false;

  @override
  Future<bool> expensiveNetwork() async => expensive;
  final starts = <int>[];
  final extracts = <(String, List<String>)>[];
  final excluded = <String>[];
  final _cancelled = <String>{};
  final _lastUrl = <String, Uri>{};
  int? free;
  int chunk = 1000;
  Completer<void>? hashHold;
  final reachedHash = Completer<void>();
  Completer<void>? extractHold;
  final reachedExtract = Completer<void>();
  void Function(String path)? onFreeBytes;
  int? holdAt;
  Completer<void>? hold;
  final reachedHold = Completer<void>();

  @override
  Future<void> fetch({
    required String key,
    required Uri url,
    required String partPath,
    required int expectedBytes,
    required void Function(int receivedBytes) onBytes,
    bool allowExpensive = true,
  }) async {
    fetches.add('$url');
    policies.add(allowExpensive);
    _cancelled.remove(key);
    final body = bodies['$url'];
    if (body == null) {
      throw const LocalModelException('download_failed', 'offline');
    }
    final part = File(partPath);
    var written = part.existsSync() && _lastUrl[partPath] == url
        ? part.lengthSync()
        : 0;
    _lastUrl[partPath] = url;
    if (written == 0) part.writeAsBytesSync(const []);
    starts.add(written);
    onBytes(written);
    while (written < body.length) {
      if (_cancelled.contains(key)) {
        throw const LocalModelException('cancelled', 'cancelled');
      }
      final end = written + chunk > body.length ? body.length : written + chunk;
      part.writeAsBytesSync(body.sublist(written, end), mode: FileMode.append);
      written = end;
      onBytes(written);
      if (hold != null && holdAt != null && written >= holdAt!) {
        if (!reachedHold.isCompleted) reachedHold.complete();
        await hold!.future;
      }
      await Future<void>.delayed(Duration.zero);
    }
  }

  @override
  Future<void> cancel(String key) async {
    _cancelled.add(key);
    final pending = hold;
    hold = null;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  void release() {
    final pending = hold;
    hold = null;
    pending?.complete();
  }

  @override
  Future<int> receivedBytes(String partPath) async =>
      File(partPath).existsSync() ? File(partPath).lengthSync() : 0;

  @override
  Future<String> sha256(String path) async {
    if (hashHold case final hold?) {
      if (!reachedHash.isCompleted) reachedHash.complete();
      await hold.future;
    }
    return _sha(File(path).readAsBytesSync());
  }

  @override
  Future<void> extractTarBz2(
    String archivePath,
    String directory,
    List<String> rules,
  ) async {
    extracts.add((archivePath.split('/').last, rules));
    if (extractHold case final hold?) {
      if (!reachedExtract.isCompleted) reachedExtract.complete();
      await hold.future;
    }
    final entries =
        archives[archivePath
            .split('/')
            .last
            .replaceFirst(RegExp(r'\.[0-9a-f]{12}\.part$'), '')] ??
        {};
    for (final MapEntry(key: path, value: content) in entries.entries) {
      if (!rules.any(
        (rule) =>
            rule == '*' ||
            (rule.endsWith('/') ? path.startsWith(rule) : path == rule),
      )) {
        continue;
      }
      File('$directory/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
    }
  }

  @override
  Future<int?> freeBytes(String path) async {
    onFreeBytes?.call(path);
    return free;
  }

  @override
  Future<void> excludeFromBackup(String path) async => excluded.add(path);
}

final _model = List<int>.generate(10000, (index) => index % 251);
final _mmproj = utf8.encode('projector');

/// Defaults to the one LLM the iOS engines run; other ids or engines are desktop-only entries.
Map<String, Object?> _llm({
  String id = iosLocalLlmId,
  String engine = 'mlx',
  List<int>? model,
  int iosMin = 4,
}) => {
  'id': id,
  'stage': 'llm',
  'engine': engine,
  'name': 'LLM',
  'tier': '1B',
  'languages': ['zh'],
  'license': {'name': 'MIT', 'url': 'https://example.com/l'},
  'requirements': {
    'macos': {'minRamGB': 8, 'recommendedRamGB': 8},
    'ios': {'minRamGB': iosMin, 'recommendedRamGB': iosMin},
  },
  'files': [
    {
      'role': 'model',
      'name': 'model.gguf',
      'bytes': (model ?? _model).length,
      'sha256': _sha(model ?? _model),
      'sources': ['$_ms/$id.gguf', '$_hf/$id.gguf'],
    },
    {
      'role': 'mmproj',
      'name': 'mmproj.gguf',
      'bytes': _mmproj.length,
      'sha256': _sha(_mmproj),
      'sources': ['$_ms/mmproj.gguf'],
    },
  ],
};

Map<String, Object?> _asr(
  List<String> extract, {
  String id = 'test-asr',
  String kind = 'sense-voice',
}) => {
  'id': id,
  'stage': 'asr',
  'engine': 'sherpa-onnx',
  'kind': kind,
  'name': 'ASR',
  'tier': '标准',
  'license': {'name': 'MIT', 'url': 'https://example.com/l'},
  'requirements': {
    'macos': {'minRamGB': 8, 'recommendedRamGB': 8},
    'ios': {'minRamGB': 4, 'recommendedRamGB': 4},
  },
  'files': [
    {
      'role': 'archive',
      'name': 'asr.tar.bz2',
      'bytes': 5,
      'sha256': _sha(utf8.encode('bzip2')),
      'sources': ['$_ms/asr.tar.bz2'],
      'extract': extract,
    },
  ],
};

LocalModelCatalog _catalog(List<Map<String, Object?>> models) =>
    LocalModelCatalog.parse(
      jsonEncode({
        'schema': 'nova.local-models',
        'version': 1,
        'models': models,
      }),
    );

late Directory _temp;

LocalModelManager _manager(
  FakeTransport transport, {
  List<Map<String, Object?>>? models,
  int ram = 8 * _gib,
  String language = 'zh-CN',
  DateTime Function()? clock,
}) => LocalModelManager(
  root: '${_temp.path}/models',
  catalog: _catalog(models ?? [_llm()]),
  transport: transport,
  ramBytes: ram,
  language: () => language,
  clock: clock,
  mirrorProber: MirrorLatencyProber(
    probe: (_, {required timeout}) async => null,
    clock: clock,
  ),
);

Matcher _code(String code) => throwsA(
  isA<LocalModelException>().having((error) => error.code, 'code', code),
);

void main() {
  setUp(
    () => _temp = Directory.systemTemp.createTempSync('nova-local-models-'),
  );
  tearDown(() => _temp.deleteSync(recursive: true));

  test(
    'a download installs the verified model with a marker and skips the projector',
    () async {
      final transport = FakeTransport({
        '$_ms/$iosLocalLlmId.gguf': _model,
        '$_ms/asr.tar.bz2': utf8.encode('bzip2'),
        '$_ms/mmproj.gguf': _mmproj,
      });
      transport.archives['asr.tar.bz2'] = {'model.int8.onnx': 'onnx'};
      final manager = _manager(
        transport,
        models: [
          _llm(),
          _asr(['*']),
        ],
      );
      final files = await manager.download(iosLocalLlmId);
      final directory = '${_temp.path}/models/$iosLocalLlmId';
      expect(files, {'model': '$directory/model.gguf'});
      expect(File('$directory/model.gguf').readAsBytesSync(), _model);
      expect(File('$directory/mmproj.gguf').existsSync(), isFalse);
      final marker =
          jsonDecode(File('$directory/.nova-installed.json').readAsStringSync())
              as Map;
      expect(marker['id'], iosLocalLlmId);
      expect(marker['files'], {'model.gguf': _sha(_model)});
      expect(DateTime.parse(marker['installedAt'] as String).isUtc, isTrue);
      expect(transport.fetches, ['$_ms/$iosLocalLlmId.gguf']);
      expect(
        Directory('${_temp.path}/models/.partial/$iosLocalLlmId').existsSync(),
        isFalse,
      );
      final status = await manager.status(iosLocalLlmId);
      expect(
        (status.state, status.receivedBytes, status.totalBytes),
        (LocalModelState.installed, _model.length, _model.length),
      );
      expect(manager.installedFiles(iosLocalLlmId), files);
      await manager.download('test-asr');
      expect(transport.excluded, ['${_temp.path}/models']);
    },
  );

  test(
    'a cancelled download pauses and resumes from its partial file',
    () async {
      final transport = FakeTransport({'$_ms/$iosLocalLlmId.gguf': _model})
        ..holdAt = 4000
        ..hold = Completer<void>();
      final manager = _manager(transport);
      final states = <LocalModelState>[];
      manager.events.listen((event) {
        if (event is LocalModelStateEvent) states.add(event.state);
      });
      final first = manager.download(iosLocalLlmId);
      await transport.reachedHold.future;
      expect(
        (await manager.status(iosLocalLlmId)).state,
        LocalModelState.downloading,
      );
      await manager.cancel(iosLocalLlmId);
      await expectLater(first, _code('cancelled'));
      final paused = await manager.status(iosLocalLlmId);
      expect(
        (paused.state, paused.receivedBytes),
        (LocalModelState.paused, 4000),
      );
      await manager.download(iosLocalLlmId);
      expect(transport.starts, [0, 4000]);
      expect(manager.installed(iosLocalLlmId), isTrue);
      await pumpEventQueue();
      expect(states, [
        LocalModelState.downloading,
        LocalModelState.paused,
        LocalModelState.downloading,
        LocalModelState.installed,
      ]);
    },
  );

  test(
    'a failing mirror falls back to the next source and keeps the partial file',
    () async {
      final transport = FakeTransport({'$_hf/$iosLocalLlmId.gguf': _model});
      await _manager(transport).download(iosLocalLlmId);
      expect(transport.fetches, [
        '$_ms/$iosLocalLlmId.gguf',
        '$_hf/$iosLocalLlmId.gguf',
      ]);
    },
  );

  test(
    'a mirror serving different bytes is discarded and the next source downloads from zero',
    () async {
      final tampered = List<int>.filled(_model.length, 1);
      final transport = FakeTransport({
        '$_ms/$iosLocalLlmId.gguf': tampered,
        '$_hf/$iosLocalLlmId.gguf': _model,
      });
      final manager = _manager(transport);
      await manager.download(iosLocalLlmId);
      expect(transport.fetches, [
        '$_ms/$iosLocalLlmId.gguf',
        '$_hf/$iosLocalLlmId.gguf',
      ]);
      expect(transport.starts, [0, 0]);
      expect(
        File(
          '${_temp.path}/models/$iosLocalLlmId/model.gguf',
        ).readAsBytesSync(),
        _model,
      );
    },
  );

  test(
    'a checksum mismatch on every mirror deletes the part file and reports an error',
    () async {
      final tampered = List<int>.filled(_model.length, 1);
      final transport = FakeTransport({
        '$_ms/$iosLocalLlmId.gguf': tampered,
        '$_hf/$iosLocalLlmId.gguf': tampered,
      });
      final manager = _manager(transport);
      await expectLater(
        manager.download(iosLocalLlmId),
        _code('checksum_mismatch'),
      );
      final status = await manager.status(iosLocalLlmId);
      expect(
        (status.state, status.receivedBytes, status.error),
        (LocalModelState.error, 0, 'checksum_mismatch'),
      );
      expect(
        File(
          '${_temp.path}/models/.partial/$iosLocalLlmId/${_part('model.gguf', _model)}',
        ).existsSync(),
        isFalse,
      );
      expect(
        Directory('${_temp.path}/models/$iosLocalLlmId').existsSync(),
        isFalse,
      );
    },
  );

  test(
    'a pause during hashing still deletes a corrupt part instead of keeping it as progress',
    () async {
      final tampered = List<int>.filled(_model.length, 1);
      final transport = FakeTransport({
        '$_ms/$iosLocalLlmId.gguf': tampered,
        '$_hf/$iosLocalLlmId.gguf': tampered,
      })..hashHold = Completer<void>();
      final manager = _manager(transport);
      final download = manager.download(iosLocalLlmId);
      await transport.reachedHash.future;
      await manager.cancel(iosLocalLlmId);
      transport.hashHold!.complete();
      await expectLater(download, _code('cancelled'));
      expect(
        File(
          '${_temp.path}/models/.partial/$iosLocalLlmId/${_part('model.gguf', _model)}',
        ).existsSync(),
        isFalse,
      );
      final status = await manager.status(iosLocalLlmId);
      expect((status.state, status.receivedBytes), (LocalModelState.absent, 0));
      expect(transport.fetches, hasLength(1), reason: 'no second mirror');
    },
  );

  test(
    'a failed unpack leaves no staging behind and its retry starts clean',
    () async {
      final transport = FakeTransport({
        '$_ms/asr.tar.bz2': utf8.encode('bzip2'),
      });
      transport.archives['asr.tar.bz2'] = {'model.int8.onnx': 'onnx'};
      final manager = _manager(
        transport,
        models: [
          _asr(['model.int8.onnx', 'tokens.txt']),
        ],
      );
      final partial = '${_temp.path}/models/.partial/test-asr';
      await expectLater(manager.download('test-asr'), _code('archive_invalid'));
      expect(Directory('$partial/staging').existsSync(), isFalse);
      expect(
        File(
          '$partial/${_part('asr.tar.bz2', utf8.encode('bzip2'))}',
        ).existsSync(),
        isTrue,
        reason: 'the verified archive is kept for the retry',
      );
      // A staging directory left by a crash is gone before free space is measured.
      File('$partial/staging/big.bin')
        ..createSync(recursive: true)
        ..writeAsStringSync('x');
      final stagingAtCheck = <bool>[];
      transport.onFreeBytes = (_) =>
          stagingAtCheck.add(Directory('$partial/staging').existsSync());
      transport.archives['asr.tar.bz2'] = {
        'model.int8.onnx': 'onnx',
        'tokens.txt': 'tokens',
      };
      await manager.download('test-asr');
      expect(stagingAtCheck, [false]);
      expect(transport.fetches, ['$_ms/asr.tar.bz2'], reason: 'not refetched');
      expect(manager.installed('test-asr'), isTrue);
    },
  );

  test(
    'staging left by an interrupted commit hands moved files back instead of downloading again',
    () async {
      final transport = FakeTransport({
        '$_ms/$iosLocalLlmId.gguf': _model,
        '$_ms/asr.tar.bz2': utf8.encode('bzip2'),
      });
      final partial = '${_temp.path}/models/.partial/$iosLocalLlmId';
      // A crash after the model file moved into staging.
      File('$partial/staging/model.gguf')
        ..createSync(recursive: true)
        ..writeAsBytesSync(_model);
      final manager = _manager(transport);
      await manager.download(iosLocalLlmId);
      expect(transport.fetches, isEmpty);
      expect(manager.installed(iosLocalLlmId), isTrue);
    },
  );

  test(
    'downloads refuse to start without enough free disk space or memory',
    () async {
      final transport = FakeTransport({})..free = 512 * 1024 * 1024;
      await expectLater(
        _manager(transport).download(iosLocalLlmId),
        _code('insufficient_space'),
      );
      await expectLater(
        _manager(
          transport,
          models: [_llm(iosMin: 8)],
          ram: 6 * _gib,
        ).download(iosLocalLlmId),
        _code('unsupported_device'),
      );
      await expectLater(
        _manager(transport).download('missing'),
        _code('unknown_model'),
      );
      expect(transport.fetches, isEmpty);
    },
  );

  test('the low-space refusal names what must be freed', () async {
    final big = _llm();
    (big['files'] as List).first['bytes'] = 3 * _gib;
    // About 3.5 GB needed with the margin, 2.5 GB free: 1 GB short.
    final transport = FakeTransport({})..free = 5 * _gib ~/ 2;
    await expectLater(
      _manager(transport, models: [big]).download(iosLocalLlmId),
      throwsA(
        isA<LocalModelException>()
            .having((error) => error.code, 'code', 'insufficient_space')
            .having((error) => error.message, 'message', contains('约 1 GB')),
      ),
    );
  });

  test('concurrent downloads of one model share one transfer', () async {
    final transport = FakeTransport({'$_ms/$iosLocalLlmId.gguf': _model})
      ..holdAt = 1000
      ..hold = Completer<void>();
    final manager = _manager(transport);
    final first = manager.download(iosLocalLlmId);
    await transport.reachedHold.future;
    final second = manager.download(iosLocalLlmId);
    transport.release();
    expect(await first, await second);
    expect(transport.fetches, hasLength(1));
  });

  test(
    'remove waits for an active transfer and blocks downloads meanwhile',
    () async {
      final transport = FakeTransport({'$_ms/$iosLocalLlmId.gguf': _model})
        ..holdAt = 1000
        ..hold = Completer<void>();
      final manager = _manager(transport);
      final download = manager.download(iosLocalLlmId);
      await transport.reachedHold.future;
      final removal = manager.remove(iosLocalLlmId);
      await expectLater(download, _code('cancelled'));
      await removal;
      expect(
        (await manager.status(iosLocalLlmId)).state,
        LocalModelState.absent,
      );
      expect(
        Directory('${_temp.path}/models/.partial/$iosLocalLlmId').existsSync(),
        isFalse,
      );

      final again = manager.remove(iosLocalLlmId);
      await expectLater(manager.download(iosLocalLlmId), _code('busy'));
      await again;
      await manager.download(iosLocalLlmId);
      await manager.remove(iosLocalLlmId);
      expect(
        Directory('${_temp.path}/models/$iosLocalLlmId').existsSync(),
        isFalse,
      );
    },
  );

  test(
    'a download during the removal of an installed model is refused, not handed its files',
    () async {
      final transport = FakeTransport({'$_ms/$iosLocalLlmId.gguf': _model});
      final manager = _manager(transport);
      await manager.download(iosLocalLlmId);
      expect(manager.installed(iosLocalLlmId), isTrue);
      final removal = manager.remove(iosLocalLlmId);
      // The files are still on disk: deletion has not finished yet.
      expect(manager.installed(iosLocalLlmId), isTrue);
      await expectLater(manager.download(iosLocalLlmId), _code('busy'));
      await removal;
      expect(
        Directory('${_temp.path}/models/$iosLocalLlmId').existsSync(),
        isFalse,
      );
    },
  );

  test(
    'models the iOS engines cannot run are neither listed nor downloaded',
    () async {
      final transport = FakeTransport({
        '$_ms/desktop-llm.gguf': _model,
        '$_ms/other-mlx.gguf': _model,
        '$_ms/asr.tar.bz2': utf8.encode('bzip2'),
      });
      final manager = _manager(
        transport,
        models: [
          _llm(),
          _llm(id: 'desktop-llm', engine: 'llama.cpp'),
          _llm(id: 'other-mlx'),
          _asr(['*'], id: 'paraformer', kind: 'paraformer-streaming'),
          _asr(['*']),
        ],
      );
      for (final id in ['desktop-llm', 'other-mlx', 'paraformer']) {
        await expectLater(
          manager.download(id),
          _code('unsupported_model'),
          reason: id,
        );
      }
      expect(transport.fetches, isEmpty);
      expect((await manager.statuses()).map((status) => status.id), [
        iosLocalLlmId,
        'test-asr',
      ]);
    },
  );

  test(
    'archives unpack with the catalog rules and every required entry must be present',
    () async {
      final rules = ['model.int8.onnx', 'tokens.txt', 'tokenizer/'];
      final transport = FakeTransport({
        '$_ms/asr.tar.bz2': utf8.encode('bzip2'),
      });
      transport.archives['asr.tar.bz2'] = {
        'model.int8.onnx': 'onnx',
        'tokens.txt': 'tokens',
        'tokenizer/vocab.json': '{}',
        'test_wavs/a.wav': 'wav',
      };
      final manager = _manager(transport, models: [_asr(rules)]);
      final files = await manager.download('test-asr');
      expect(files, {'archive': '${_temp.path}/models/test-asr'});
      expect(
        File('${files['archive']}/tokens.txt').readAsStringSync(),
        'tokens',
      );
      expect(
        File('${files['archive']}/tokenizer/vocab.json').existsSync(),
        isTrue,
      );
      expect(Directory('${files['archive']}/test_wavs').existsSync(), isFalse);
      expect(transport.extracts.single.$2, rules);
      await manager.remove('test-asr');

      transport.archives['asr.tar.bz2'] = {'model.int8.onnx': 'onnx'};
      await expectLater(manager.download('test-asr'), _code('archive_invalid'));
      expect(manager.installed('test-asr'), isFalse);

      transport.archives['asr.tar.bz2'] = {};
      await expectLater(
        _manager(
          transport,
          models: [
            _asr(['*']),
          ],
        ).download('test-asr'),
        _code('archive_invalid'),
      );
    },
  );

  test('a part kept for other weights is discarded instead of resumed', () async {
    final transport = FakeTransport({'$_ms/$iosLocalLlmId.gguf': _model});
    final manager = _manager(transport);
    final partial = Directory(manager.partialDirectory(iosLocalLlmId))
      ..createSync(recursive: true);
    // Bytes of an earlier quant: a legacy unpinned part and one pinned to another digest.
    final legacy = File('${partial.path}/model.gguf.part')
      ..writeAsBytesSync(List.filled(10, 1));
    final other = File('${partial.path}/model.gguf.${'d' * 12}.part')
      ..writeAsBytesSync(List.filled(10, 1));
    File('${other.path}.source').writeAsStringSync('$_ms/$iosLocalLlmId.gguf');
    expect((await manager.status(iosLocalLlmId)).state, LocalModelState.absent);
    await manager.download(iosLocalLlmId);
    expect(transport.starts, [0]);
    expect(legacy.existsSync() || other.existsSync(), isFalse);
    expect(manager.installed(iosLocalLlmId), isTrue);
  });

  test(
    'a model dropped from the catalog is counted and can be deleted',
    () async {
      final manager = _manager(FakeTransport({}));
      final gone = Directory(manager.modelDirectory('gone-llm'))
        ..createSync(recursive: true);
      File(
        '${gone.path}/$localModelMarker',
      ).writeAsStringSync(jsonEncode({'id': 'gone-llm', 'files': {}}));
      File('${gone.path}/model.gguf').writeAsBytesSync(List.filled(1000, 0));
      final partial = Directory(manager.partialDirectory('gone-llm'))
        ..createSync(recursive: true);
      File('${partial.path}/x.part').writeAsBytesSync(List.filled(24, 0));
      // A directory this manager did not write is never offered for deletion.
      Directory(
        manager.modelDirectory('unrelated'),
      ).createSync(recursive: true);
      final markerBytes = File('${gone.path}/$localModelMarker').lengthSync();
      final usage = await manager.usage();
      expect(usage.orphans, [(id: 'gone-llm', bytes: 1024 + markerBytes)]);
      expect(usage.installedBytes, 1024 + markerBytes);
      expect(
        () => manager.remove('unrelated'),
        throwsA(isA<LocalModelException>()),
      );
      await manager.remove('gone-llm');
      expect(gone.existsSync() || partial.existsSync(), isFalse);
      expect(await manager.orphans(), isEmpty);
    },
  );

  test(
    'deleting an orphaned partial download leaves an unmarked same-named directory alone',
    () async {
      final manager = _manager(FakeTransport({}));
      final partial = Directory(manager.partialDirectory('keep-me'))
        ..createSync(recursive: true);
      File('${partial.path}/x.part').writeAsBytesSync(List.filled(24, 0));
      // Same name, no install marker: not this manager's directory.
      final user = Directory(manager.modelDirectory('keep-me'))
        ..createSync(recursive: true);
      File('${user.path}/notes.txt').writeAsStringSync('user data');
      expect(await manager.orphans(), [(id: 'keep-me', bytes: 24)]);
      await manager.remove('keep-me');
      expect(partial.existsSync(), isFalse);
      expect(File('${user.path}/notes.txt').readAsStringSync(), 'user data');
      for (final id in ['..', '.partial', '../x', 'a/b', '']) {
        expect(
          () => manager.remove(id),
          throwsA(isA<LocalModelException>()),
          reason: id,
        );
      }
      expect(Directory(manager.root).existsSync(), isTrue);
    },
  );

  test('removing only the unfinished part keeps the installed files', () async {
    final transport = FakeTransport({'$_ms/asr.tar.bz2': utf8.encode('bzip2')});
    transport.archives['asr.tar.bz2'] = {'model.int8.onnx': 'onnx'};
    final manager = _manager(
      transport,
      models: [
        _asr(['*']),
      ],
    );
    final files = await manager.download('test-asr');
    final part = Directory(manager.partialDirectory('test-asr'))
      ..createSync(recursive: true);
    File(
      '${part.path}/${_part('asr.tar.bz2', utf8.encode('bzip2'))}',
    ).writeAsStringSync('half');
    await manager.remove('test-asr', partialOnly: true);
    expect(part.existsSync(), isFalse);
    expect(manager.installed('test-asr'), isTrue);
    expect(Directory(files['archive']!).existsSync(), isTrue);
  });

  test(
    'a full removal asked during a partial one still removes the model',
    () async {
      final transport = FakeTransport({
        '$_ms/asr.tar.bz2': utf8.encode('bzip2'),
      });
      transport.archives['asr.tar.bz2'] = {'model.int8.onnx': 'onnx'};
      final manager = _manager(
        transport,
        models: [
          _asr(['*']),
        ],
      );
      final files = await manager.download('test-asr');
      final partial = manager.remove('test-asr', partialOnly: true);
      final full = manager.remove('test-asr');
      await partial;
      await full;
      expect(manager.installed('test-asr'), isFalse);
      expect(Directory(files['archive']!).existsSync(), isFalse);
    },
  );

  test('mirrors are ordered by interface language', () async {
    final sources = [
      'https://huggingface.co/a',
      'https://example.com/b',
      'https://www.modelscope.cn/c',
    ];
    expect(orderSources(sources, 'zh-CN'), [
      'https://www.modelscope.cn/c',
      'https://huggingface.co/a',
      'https://example.com/b',
    ]);
    expect(orderSources(sources, 'en'), sources);
    final transport = FakeTransport({'$_hf/$iosLocalLlmId.gguf': _model});
    await _manager(transport, language: 'en').download(iosLocalLlmId);
    expect(transport.fetches, ['$_hf/$iosLocalLlmId.gguf']);
  });

  test(
    'progress is throttled with the first and last values reported',
    () async {
      var now = DateTime(2026);
      final transport = FakeTransport({'$_ms/$iosLocalLlmId.gguf': _model})
        ..chunk = 100;
      final manager = _manager(
        transport,
        clock: () => now = now.add(const Duration(milliseconds: 50)),
      );
      final progress = <int>[];
      manager.events.listen((event) {
        if (event is LocalModelProgressEvent) progress.add(event.receivedBytes);
      });
      await manager.download(iosLocalLlmId);
      await pumpEventQueue();
      expect(progress.first, 0);
      expect(progress.last, _model.length);
      expect(
        progress.length,
        lessThan(40),
        reason: '${progress.length} events for 100 chunks',
      );
    },
  );

  group('packs', () {
    FakeTransport packTransport() => FakeTransport({
      '$_ms/$iosLocalLlmId.gguf': _model,
      '$_ms/asr.tar.bz2': utf8.encode('bzip2'),
    })..archives['asr.tar.bz2'] = {'model.int8.onnx': 'onnx-weights'};

    test('a pack installs every model in turn with no page involved', () async {
      final transport = packTransport();
      final manager = _manager(
        transport,
        models: [
          _llm(),
          _asr(['*']),
        ],
      );
      final phases = <(String, LocalModelPhase)>[];
      manager.events.listen((event) {
        if (event is LocalModelProgressEvent &&
            (phases.isEmpty || phases.last != (event.id, event.phase))) {
          phases.add((event.id, event.phase));
        }
      });
      final pack = manager.downloadPack([iosLocalLlmId, 'test-asr']);
      expect(manager.runningPack([iosLocalLlmId, 'test-asr']), isNotNull);
      expect(await pack, isNull);
      await pumpEventQueue();
      expect(manager.installed(iosLocalLlmId), isTrue);
      expect(manager.installed('test-asr'), isTrue);
      expect(manager.runningPack([iosLocalLlmId, 'test-asr']), isNull);
      expect(phases, [
        (iosLocalLlmId, LocalModelPhase.transferring),
        (iosLocalLlmId, LocalModelPhase.verifying),
        (iosLocalLlmId, LocalModelPhase.committing),
        ('test-asr', LocalModelPhase.transferring),
        ('test-asr', LocalModelPhase.verifying),
        ('test-asr', LocalModelPhase.committing),
      ]);
    });

    test(
      'a pause during verification takes effect and nothing more starts',
      () async {
        final transport = packTransport()..hashHold = Completer<void>();
        final manager = _manager(
          transport,
          models: [
            _llm(),
            _asr(['*']),
          ],
        );
        final ids = ['test-asr', iosLocalLlmId];
        final pack = manager.downloadPack(ids);
        await transport.reachedHash.future;
        expect(manager.phase('test-asr'), LocalModelPhase.verifying);
        expect(manager.packPausable(ids), isTrue);
        await manager.pausePack(ids);
        transport.hashHold!.complete();
        expect(await pack, isNull);
        expect(manager.installed('test-asr'), isFalse);
        expect(transport.fetches, ['$_ms/asr.tar.bz2']);
        // The verified bytes are kept for the resume.
        expect(
          (await manager.status('test-asr')).state,
          LocalModelState.paused,
        );
      },
    );

    test(
      'a pause while the first model commits lets it finish but keeps the next from starting',
      () async {
        final transport = packTransport()..extractHold = Completer<void>();
        final manager = _manager(
          transport,
          models: [
            _llm(),
            _asr(['*']),
          ],
        );
        final ids = ['test-asr', iosLocalLlmId];
        final pack = manager.downloadPack(ids);
        await transport.reachedExtract.future;
        expect(manager.phase('test-asr'), LocalModelPhase.committing);
        // The commit cannot stop, but the next model has not started.
        expect(manager.packPausable(ids), isTrue);
        await manager.pausePack(ids);
        expect(manager.packPausable(ids), isFalse);
        transport.extractHold!.complete();
        expect(await pack, isNull);
        expect(manager.installed('test-asr'), isTrue);
        expect(manager.installed(iosLocalLlmId), isFalse);
        expect(transport.fetches, ['$_ms/asr.tar.bz2']);
      },
    );

    test('a final commit is not pausable', () async {
      final transport = packTransport()..extractHold = Completer<void>();
      final manager = _manager(
        transport,
        models: [
          _llm(),
          _asr(['*']),
        ],
      );
      final ids = [iosLocalLlmId, 'test-asr'];
      final pack = manager.downloadPack(ids);
      await transport.reachedExtract.future;
      expect(manager.packPausable(ids), isFalse);
      transport.extractHold!.complete();
      expect(await pack, isNull);
    });

    test(
      'a pack held until Wi-Fi passes the policy and waits for bytes',
      () async {
        final transport = packTransport()
          ..holdAt = 1
          ..hold = Completer<void>();
        final manager = _manager(transport, models: [_llm()]);
        final ids = [iosLocalLlmId];
        expect(await manager.onExpensiveNetwork(), isFalse);
        transport.expensive = true;
        expect(await manager.onExpensiveNetwork(), isTrue);
        final pack = manager.downloadPack(
          ids,
          allowExpensive: false,
          waitingForWifi: true,
        );
        expect(manager.packWaitingForWifi(ids), isTrue);
        await transport.reachedHold.future;
        expect(transport.policies, [false]);
        // Bytes arrived: the system found Wi-Fi.
        expect(manager.packWaitingForWifi(ids), isFalse);
        transport.release();
        expect(await pack, isNull);
        expect(manager.installed(iosLocalLlmId), isTrue);
      },
    );

    test('joining under the other policy pauses and starts again', () async {
      final transport = packTransport()
        ..holdAt = 1
        ..hold = Completer<void>();
      final manager = _manager(transport, models: [_llm()]);
      final ids = [iosLocalLlmId];
      final waiting = manager.downloadPack(ids, allowExpensive: false);
      await transport.reachedHold.future;
      final cellular = manager.downloadPack(ids);
      expect(await waiting, isNull);
      expect(await cellular, isNull);
      expect(transport.policies, [false, true]);
      // The second attempt resumed from the bytes the first one kept.
      expect(transport.starts.last, greaterThan(0));
      expect(manager.installed(iosLocalLlmId), isTrue);
    });

    test('joining under the same policy shares the pack', () async {
      final transport = packTransport();
      final manager = _manager(transport, models: [_llm()]);
      final ids = [iosLocalLlmId];
      final first = manager.downloadPack(ids, allowExpensive: false);
      final second = manager.downloadPack(ids, allowExpensive: false);
      expect(identical(first, second), isTrue);
      expect(await first, isNull);
      expect(transport.policies, [false]);
    });

    test('a refusal comes back as the pack result, not an error', () async {
      final manager = _manager(FakeTransport({}), models: [_llm()]);
      final failure = await manager.downloadPack([iosLocalLlmId]);
      expect(failure?.id, iosLocalLlmId);
      expect(failure?.error.code, 'download_failed');
    });

    test('removing a running pack stops it before the next model', () async {
      final transport = packTransport()..extractHold = Completer<void>();
      final manager = _manager(
        transport,
        models: [
          _llm(),
          _asr(['*']),
        ],
      );
      final ids = ['test-asr', iosLocalLlmId];
      final pack = manager.downloadPack(ids);
      await transport.reachedExtract.future;
      final removal = manager.removePack(ids);
      transport.extractHold!.complete();
      await removal;
      expect(await pack, isNull);
      expect(manager.installed('test-asr'), isFalse);
      expect(manager.installed(iosLocalLlmId), isFalse);
      expect(transport.fetches, ['$_ms/asr.tar.bz2']);
    });

    test(
      'installed size is measured on disk, not taken from the catalogue',
      () async {
        final manager = _manager(
          packTransport(),
          models: [
            _asr(['*']),
          ],
        );
        expect(await manager.installedBytes('test-asr'), isNull);
        await manager.download('test-asr');
        final onDisk = Directory(manager.modelDirectory('test-asr'))
            .listSync(recursive: true)
            .whereType<File>()
            .fold<int>(0, (sum, file) => sum + file.lengthSync());
        expect(await manager.installedBytes('test-asr'), onDisk);
        expect(onDisk, isNot(manager.model('test-asr').iosDownloadBytes));
      },
    );
  });
}
