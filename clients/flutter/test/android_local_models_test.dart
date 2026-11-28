// Android runs offline voice (sherpa-onnx ASR/TTS) and the downloads it needs, but no on-device
// chat model: the catalog, the manager and the runtime must agree on that.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';

import 'support/local_model_fixture.dart';

final _catalog = LocalModelCatalog.parse(
  File('assets/local_models/catalog.json').readAsStringSync(),
);

class _NoTransport implements LocalModelTransport {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('transport');
}

Matcher _code(String code) => throwsA(
  isA<LocalModelException>().having((error) => error.code, 'code', code),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only the speech models iOS runs are marked for Android', () {
    expect(
      _catalog.models.where((model) => model.runsOnAndroid).map((m) => m.id),
      [iosDefaultAsrId, iosDefaultTtsId],
    );
    for (final model in _catalog.models.where((m) => m.stage == 'llm')) {
      expect(model.runsOnAndroid, isFalse, reason: model.id);
    }
    expect(_catalog.find(iosLocalLlmId)!.runsOnIos, isTrue);
  });

  test('capabilities per platform', () {
    expect(LocalRuntime.capabilitiesFor(ios: true, android: false), (
      speech: true,
      llm: true,
    ));
    expect(LocalRuntime.capabilitiesFor(ios: false, android: true), (
      speech: true,
      llm: false,
    ));
    expect(LocalRuntime.capabilitiesFor(ios: false, android: false), (
      speech: false,
      llm: false,
    ));
  });

  test('the shorthand still turns on both halves', () {
    final both = LocalRuntime(supported: true);
    expect(
      (both.speechSupported, both.llmSupported, both.supported),
      (true, true, true),
    );
    final none = LocalRuntime();
    expect(none.supported, isFalse);
    both.dispose();
    none.dispose();
  });

  group('an Android runtime', () {
    late Directory root;
    late LocalRuntime runtime;
    late LocalModelManager manager;
    late FakeLlm llm;

    setUp(() {
      root = Directory.systemTemp.createTempSync('android_local_models');
      llm = FakeLlm();
      // Every model has an install marker: nothing but the platform decides.
      for (final model in _catalog.models) {
        File('${root.path}/${model.id}/$localModelMarker')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            jsonEncode({
              'id': model.id,
              'files': {for (final f in model.iosFiles) f.name: f.sha256},
            }),
          );
      }
      late final LocalRuntime created;
      created = LocalRuntime(
        speechSupported: true,
        llmSupported: false,
        openManager: () async => manager = LocalModelManager(
          root: root.path,
          catalog: _catalog,
          transport: _NoTransport(),
          ramBytes: 12 << 30,
          runsHere: created.runsHere,
        ),
        llm: llm,
        speech: FakeSpeech(),
      );
      runtime = created;
    });
    tearDown(() {
      runtime.dispose();
      root.deleteSync(recursive: true);
    });

    test('lists and hands out the voice pack only', () async {
      expect(runtime.supported, isTrue);
      final opened = (await runtime.manager())!;
      expect(
        [for (final status in await opened.statuses()) status.id],
        [iosDefaultAsrId, iosDefaultTtsId],
      );
      expect(await runtime.installed(iosDefaultAsrId), isTrue);
      expect(await runtime.installed(iosDefaultTtsId), isTrue);
      expect(
        (await runtime.installedModel(iosDefaultAsrId, 'asr')).directory,
        manager.modelDirectory(iosDefaultAsrId),
      );
      expect(
        (await runtime.installedModel(iosDefaultTtsId, 'tts')).directory,
        manager.modelDirectory(iosDefaultTtsId),
      );
    });

    test('never offers, downloads or loads the chat model', () async {
      final opened = (await runtime.manager())!;
      expect(await runtime.installed(iosLocalLlmId), isFalse);
      await expectLater(
        runtime.installedModel(iosLocalLlmId, 'llm'),
        _code('local_model_unsupported'),
      );
      await expectLater(
        runtime.ensureLlm(iosLocalLlmId),
        _code('local_model_unsupported'),
      );
      await expectLater(
        opened.download(iosLocalLlmId),
        _code('unsupported_model'),
      );
      expect(llm.loads, isEmpty);
    });

    test('desktop-only speech models stay hidden', () async {
      await runtime.manager();
      for (final id in ['paraformer-zh-en-streaming-int8', 'matcha-zh-en']) {
        expect(await runtime.installed(id), isFalse, reason: id);
      }
    });
  });
}
