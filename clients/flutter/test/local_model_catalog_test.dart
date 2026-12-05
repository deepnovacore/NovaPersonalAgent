import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';

const _gib = 1024 * 1024 * 1024;

Map<String, Object?> _model({
  String stage = 'llm',
  String engine = 'llama.cpp',
  List<Map<String, Object?>>? files,
}) => {
  'id': 'test-model',
  'stage': stage,
  'engine': engine,
  'name': 'Test',
  'tier': '1B',
  'languages': ['zh'],
  'license': {'name': 'MIT', 'url': 'https://example.com/l'},
  'capabilities': {},
  'requirements': {
    'macos': {'minRamGB': 8, 'recommendedRamGB': 8},
    'ios': {'minRamGB': 6, 'recommendedRamGB': 8},
  },
  'files': files ?? [_file()],
};

Map<String, Object?> _file({
  Object? sources,
  String role = 'model',
  String name = 'model.gguf',
  Object? extract,
}) => {
  'role': role,
  'name': name,
  'bytes': 1,
  'sha256': 'a' * 64,
  'sources': sources ?? ['https://example.com/m'],
  'extract': ?extract,
};

LocalModelCatalog _parse(List<Map<String, Object?>> models) =>
    LocalModelCatalog.parse(
      jsonEncode({
        'schema': 'nova.local-models',
        'version': 1,
        'models': models,
      }),
    );

void main() {
  test(
    'the Flutter asset is byte-identical to the desktop catalog and parses',
    () {
      final asset = File('assets/local_models/catalog.json').readAsBytesSync();
      final desktop = File(
        '../desktop/src/main/local-models/catalog.json',
      ).readAsBytesSync();
      expect(asset, desktop);
      final catalog = LocalModelCatalog.parse(utf8.decode(asset));
      expect(catalog.models.length, greaterThanOrEqualTo(9));
      expect(catalog.find(iosLocalLlmId)!.stage, 'llm');
      expect(catalog.find(iosDefaultAsrId)!.stage, 'asr');
      expect(catalog.find(iosDefaultTtsId)!.stage, 'tts');
      expect(
        catalog.models
            .where((model) => model.stage == 'llm' && model.runsOnIos)
            .map((model) => model.id),
        iosLocalLlmIds,
      );
    },
  );

  test('the iOS LLMs are MLX entries and GGUF LLMs are never offered', () {
    final catalog = LocalModelCatalog.parse(
      File('assets/local_models/catalog.json').readAsStringSync(),
    );
    for (final id in iosLocalLlmIds) {
      final llm = catalog.find(id)!;
      expect(llm.engine, 'mlx', reason: id);
      expect(llm.iosDownloadBytes, llm.downloadBytes, reason: id);
      expect(localContextTokens(llm), 4096, reason: id);
    }
    expect(catalog.find(iosLocalLlmId)!.iosFiles.map((file) => file.role), [
      'model',
      'config',
      'template',
      'tokenizer',
      'tokenizer-config',
    ]);
    for (final id in iosLocalLlmIds) {
      expect(catalog.find(id)!.capabilities['vision'], isTrue, reason: id);
    }
    expect(catalog.find('qwen3.5-2b')!.runsOnIos, isFalse);
    expect(
      catalog.models.where((m) => m.engine == 'llama.cpp' && m.runsOnIos),
      isEmpty,
    );
    final asr = catalog.find(iosDefaultAsrId)!;
    expect(asr.iosFiles.single.extract, ['model.int8.onnx', 'tokens.txt']);
  });

  test('only SenseVoice ASR and Kokoro TTS run on iOS among speech models', () {
    final catalog = LocalModelCatalog.parse(
      File('assets/local_models/catalog.json').readAsStringSync(),
    );
    expect(catalog.find(iosDefaultAsrId)!.kind, 'sense-voice');
    expect(catalog.find(iosDefaultTtsId)!.kind, 'kokoro');
    expect(
      catalog.models.where((m) => m.runsOnIos).map((m) => m.id),
      unorderedEquals([...iosLocalLlmIds, iosDefaultAsrId, iosDefaultTtsId]),
    );
    for (final id in [
      'paraformer-zh-en-streaming-int8',
      'qwen3-asr-0.6b-int8',
      'matcha-zh-en',
    ]) {
      expect(catalog.find(id)!.runsOnIos, isFalse, reason: id);
    }
    expect(
      () => _parse([
        {..._model(stage: 'asr', engine: 'sherpa-onnx'), 'kind': 3},
      ]),
      throwsFormatException,
    );
  });

  test('validation refuses unsafe sources, archive rules and engines', () {
    expect(() => _parse([_model()]), returnsNormally);
    for (final sources in [
      ['http://example.com/m'],
      ['https://example.com/m?token=1'],
      ['https://example.com/m#x'],
      ['https://user:pw@example.com/m'],
      <String>[],
    ]) {
      expect(
        () => _parse([
          _model(files: [_file(sources: sources)]),
        ]),
        throwsA(isA<FormatException>()),
        reason: '$sources',
      );
    }
    expect(
      () => _parse([
        _model(
          files: [
            _file(role: 'archive', name: 'm.tar.bz2', extract: ['../x']),
          ],
        ),
      ]),
      throwsFormatException,
    );
    expect(
      () => _parse([
        _model(
          files: [
            _file(role: 'archive', name: 'm.zip', extract: ['*']),
          ],
        ),
      ]),
      throwsFormatException,
    );
    expect(
      () => _parse([
        _model(
          files: [
            _file(extract: ['*']),
          ],
        ),
      ]),
      throwsFormatException,
    );
    expect(
      () => _parse([
        _model(files: [_file(role: 'mmproj')]),
      ]),
      throwsFormatException,
      reason: 'an LLM needs a model file',
    );
    expect(
      () => _parse([_model(), _model()]),
      throwsFormatException,
      reason: 'duplicate id',
    );
    expect(() => _parse([_model(engine: 'mlx')]), returnsNormally);
    expect(
      () => _parse([_model(stage: 'asr', engine: 'mlx')]),
      throwsFormatException,
    );
    expect(
      () => LocalModelCatalog.parse(
        '{"schema":"nova.local-models","version":2,"models":[]}',
      ),
      throwsFormatException,
    );
    expect(() => LocalModelCatalog.parse('not json'), throwsFormatException);
  });

  test('device fit compares the marketed memory size', () {
    final model = _parse([_model()]).models.single;
    // A "4 GB" phone reports about 3.75 GiB.
    expect(model.iosFit(4026531840), LocalModelFit.unsupported);
    // A "6 GB" phone reports about 5.5 GiB.
    expect(model.iosFit(5905580032), LocalModelFit.supported);
    expect(model.iosFit(6 * _gib), LocalModelFit.supported);
    // An "8 GB" phone reports about 7.5 GiB.
    expect(model.iosFit(8053063680), LocalModelFit.recommended);
  });

  test('a retired chat model id reads as the phone\'s default model', () {
    expect(offeredLocalLlmId(iosSmallLlmId), iosSmallLlmId);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(offeredLocalLlmId('retired-llm'), iosLocalLlmId);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(offeredLocalLlmId('retired-llm'), androidLocalLlmId);
    debugDefaultTargetPlatformOverride = null;
  });
}
