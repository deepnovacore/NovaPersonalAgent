// Android runs offline voice (sherpa-onnx ASR/TTS) and two on-device chat models on llama.cpp
// (Qwen3.5 0.8B, MiniCPM-V 4.7 1B), each with its own files and memory gate: the catalog, the
// manager and the runtime must agree on that.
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
  test('Android runs its two chat models and the speech models iOS runs', () {
    expect(
      _catalog.models.where((model) => model.runsOnAndroid).map((m) => m.id),
      [
        androidLocalLlmId,
        androidMiniCpmLlmId,
        iosDefaultAsrId,
        iosDefaultTtsId,
      ],
    );
    for (final id in iosLocalLlmIds) {
      expect(_catalog.find(id)!.runsOnAndroid, isFalse, reason: id);
    }
    expect(_catalog.find('qwen3.5-2b')!.runsOnAndroid, isFalse);
    expect(_catalog.find(iosLocalLlmId)!.runsOnIos, isTrue);
  });

  test('Android downloads the desktop GGUF files; Qwen caps its pictures', () {
    final qwen = _catalog.find(androidLocalLlmId)!;
    expect(qwen.androidFiles, qwen.files);
    expect(qwen.androidFiles.map((f) => f.role), ['model', 'mmproj']);
    expect(qwen.androidDownloadBytes, 532517120 + 204987232);
    expect(qwen.iosFiles.map((f) => f.role), ['model']);
    expect(qwen.androidImageMaxTokens, 256);

    final minicpm = _catalog.find(androidMiniCpmLlmId)!;
    expect(minicpm.androidFiles, minicpm.files);
    expect(minicpm.androidDownloadBytes, minicpm.downloadBytes);
    expect(minicpm.androidImageMaxTokens, isNull);

    // Speech entries download what iOS downloads.
    final asr = _catalog.find(iosDefaultAsrId)!;
    expect(asr.androidFiles, asr.iosFiles);
  });

  test('the Android memory gate reads marketed sizes from total memory', () {
    final qwen = _catalog.find(androidLocalLlmId)!;
    final minicpm = _catalog.find(androidMiniCpmLlmId)!;
    // What phones report: about 0.5 GiB under the marketed size.
    int reported(int gb) => (gb - 0.6) * (1 << 30) ~/ 1;
    expect(qwen.androidFit(reported(3)), LocalModelFit.unsupported);
    expect(qwen.androidFit(reported(4)), LocalModelFit.supported);
    expect(qwen.androidFit(reported(6)), LocalModelFit.recommended);
    expect(minicpm.androidFit(reported(4)), LocalModelFit.unsupported);
    expect(minicpm.androidFit(reported(6)), LocalModelFit.supported);
    expect(minicpm.androidFit(reported(8)), LocalModelFit.recommended);
    final asr = _catalog.find(iosDefaultAsrId)!;
    for (final gb in [3, 6, 12]) {
      expect(asr.androidFit(gb << 30), asr.iosFit(gb << 30));
    }
  });

  test('capabilities per platform', () {
    expect(LocalRuntime.capabilitiesFor(ios: true, android: false), (
      speech: true,
      llm: true,
    ));
    expect(LocalRuntime.capabilitiesFor(ios: false, android: true), (
      speech: true,
      llm: true,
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

  group('an Android runtime without on-device chat', () {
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
        target: LocalModelTarget.android,
        openManager: () async => manager = LocalModelManager(
          root: root.path,
          catalog: _catalog,
          transport: _NoTransport(),
          ramBytes: 12 << 30,
          runsHere: created.runsHere,
          target: LocalModelTarget.android,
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

    test('never offers, downloads or loads a chat model', () async {
      final opened = (await runtime.manager())!;
      for (final id in [androidLocalLlmId, androidMiniCpmLlmId]) {
        expect(await runtime.installed(id), isFalse, reason: id);
        await expectLater(opened.download(id), _code('unsupported_model'));
      }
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

  group('an Android runtime', () {
    late Directory root;
    late LocalRuntime runtime;
    late LocalModelManager manager;
    late FakeLlm llm;

    setUp(() {
      root = Directory.systemTemp.createTempSync('android_local_chat');
      llm = FakeLlm();
      for (final model in _catalog.models) {
        File('${root.path}/${model.id}/$localModelMarker')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            jsonEncode({
              'id': model.id,
              'files': {for (final f in model.androidFiles) f.name: f.sha256},
            }),
          );
      }
      late final LocalRuntime created;
      created = LocalRuntime(
        speechSupported: true,
        llmSupported: true,
        target: LocalModelTarget.android,
        openManager: () async => manager = LocalModelManager(
          root: root.path,
          catalog: _catalog,
          transport: _NoTransport(),
          ramBytes: 12 << 30,
          runsHere: created.runsHere,
          target: LocalModelTarget.android,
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

    test('lists both chat models and the voice pack', () async {
      final opened = (await runtime.manager())!;
      expect(
        [for (final status in await opened.statuses()) status.id],
        [
          androidLocalLlmId,
          androidMiniCpmLlmId,
          iosDefaultAsrId,
          iosDefaultTtsId,
        ],
      );
      final qwen = await opened.status(androidLocalLlmId);
      expect(
        qwen.totalBytes,
        _catalog.find(androidLocalLlmId)!.androidDownloadBytes,
      );
      for (final id in iosLocalLlmIds) {
        await expectLater(
          runtime.ensureLlm(id),
          _code('local_model_unsupported'),
        );
      }
    });

    test(
      'loads Qwen with its picture cap and MiniCPM-V with the GPU encoder',
      () async {
        await runtime.manager();
        await runtime.ensureLlm(androidLocalLlmId);
        await runtime.ensureLlm(androidMiniCpmLlmId);
        expect(llm.loads, [
          (manager.modelDirectory(androidLocalLlmId), 4096),
          (manager.modelDirectory(androidMiniCpmLlmId), 4096),
        ]);
        expect(llm.loadOptions, [
          (imageMaxTokens: 256, visionGpu: false),
          (imageMaxTokens: null, visionGpu: true),
        ]);
      },
    );
  });
}
