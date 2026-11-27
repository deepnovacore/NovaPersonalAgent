import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_local_ai/nova_local_ai.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';
import 'package:nova_mobile/local_models/local_speech.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';

import 'support/local_model_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late FakeLlm llm;
  late FakeSpeech speech;
  late LocalRuntime runtime;

  setUp(() {
    root = Directory.systemTemp.createTempSync('local-runtime');
    llm = FakeLlm();
    speech = FakeSpeech();
    runtime = fakeRuntime(
      installedManager(root, installed: [iosLocalLlmId, iosDefaultAsrId]),
      llm: llm,
      speech: speech,
    );
  });
  tearDown(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    runtime.dispose();
    root.deleteSync(recursive: true);
  });

  Future<void> useSpeech() async {
    final words = LocalAsr(
      model: iosDefaultAsrId,
      runtime: runtime,
    ).transcribe(Uint8List(320), CascadeCancellation()).toList();
    await pumpEventQueue();
    speech.transcript!.complete('hi');
    await words;
  }

  for (final state in [
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.detached,
  ]) {
    test(
      'leaving the foreground ($state) unloads the LLM and speech',
      () async {
        await runtime.ensureLlm(iosLocalLlmId);
        await useSpeech();
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await pumpEventQueue();
        expect(llm.unloads, 0);
        binding.handleAppLifecycleStateChanged(state);
        await pumpEventQueue();
        expect(llm.cancels, 1);
        expect(llm.unloads, 1);
        expect(speech.unloads, 1);
        expect(runtime.loadedLlmDirectory, isNull);
      },
    );
  }

  test(
    'memory pressure keeps the LLM loaded and frees only used speech',
    () async {
      await runtime.ensureLlm(iosLocalLlmId);
      binding.handleMemoryPressure();
      await pumpEventQueue();
      expect([llm.cancels, llm.unloads], [0, 0]);
      expect(speech.unloads, 0, reason: 'speech was never used');
      await useSpeech();
      binding.handleMemoryPressure();
      await pumpEventQueue();
      expect(speech.unloads, 1);
      expect(llm.unloads, 0);
      await runtime.ensureLlm(iosLocalLlmId);
      expect(llm.loads, hasLength(1), reason: 'still loaded');
      runtime.generate(runtime.epoch, const []);
    },
  );

  test(
    'a request admitted after an unload is never aborted by that unload',
    () async {
      await runtime.ensureLlm(iosLocalLlmId);
      llm.cancelGate = Completer<void>();
      // An unload with no lifecycle transition: the app stays in the foreground.
      unawaited(runtime.unloadAll());
      await pumpEventQueue();
      final epoch = runtime.epoch;
      final loading = runtime.ensureLlm(iosLocalLlmId, epoch: epoch);
      await pumpEventQueue();
      expect(llm.loads, hasLength(1), reason: 'waits for the teardown');
      llm.cancelGate!.complete();
      await loading;
      runtime.generate(epoch, const []);
      await pumpEventQueue();
      expect(llm.log, ['load', 'cancel', 'unload', 'load', 'generate']);
      expect(runtime.loadedLlmDirectory, isNotNull);
    },
  );

  test(
    'an unload during the first load completes only once nothing is loaded',
    () async {
      llm.loadGate = Completer<void>();
      final loading = runtime.ensureLlm(iosLocalLlmId);
      await pumpEventQueue();
      var unloaded = false;
      final unloading = runtime.unloadAll().then((_) => unloaded = true);
      await pumpEventQueue();
      expect(unloaded, isFalse, reason: 'the load still owns the engine');
      llm.loadGate!.complete();
      await expectLater(
        loading,
        throwsA(
          isA<LocalModelException>().having((e) => e.code, 'code', 'cancelled'),
        ),
      );
      await unloading;
      expect(runtime.loadedLlmDirectory, isNull);
      expect(llm.log, ['load', 'unload']);
    },
  );

  test(
    'the engine\'s background refusal maps to local_model_background',
    () async {
      llm.loadError = PlatformException(code: 'background');
      await expectLater(
        runtime.ensureLlm(iosLocalLlmId),
        throwsA(
          isA<LocalModelException>().having(
            (e) => e.code,
            'code',
            'local_model_background',
          ),
        ),
      );
      expect(runtime.loadedLlmDirectory, isNull);
    },
  );

  test('nothing to free means no engine calls', () async {
    binding.handleMemoryPressure();
    await runtime.manager();
    binding.handleMemoryPressure();
    await pumpEventQueue();
    expect([llm.unloads, llm.cancels, speech.unloads], [0, 0, 0]);
  });

  test('the engine unloading on its own is tracked', () async {
    await runtime.ensureLlm(iosLocalLlmId);
    llm.unloadedEvents.add('request');
    await pumpEventQueue();
    expect(runtime.loadedLlmDirectory, isNull);
  });

  test('a load finishing after the app left is undone', () async {
    llm.loadGate = Completer<void>();
    final loading = runtime.ensureLlm(iosLocalLlmId);
    await pumpEventQueue();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await pumpEventQueue();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    llm.loadGate!.complete();
    await expectLater(
      loading,
      throwsA(
        isA<LocalModelException>().having((e) => e.code, 'code', 'cancelled'),
      ),
    );
    expect(llm.unloads, 1);
    expect(runtime.loadedLlmDirectory, isNull);
  });

  Matcher background() => throwsA(
    isA<LocalModelException>().having(
      (e) => e.code,
      'code',
      'local_model_background',
    ),
  );

  test(
    'a load queued behind one that outlived the foreground never starts',
    () async {
      llm.loadGate = Completer<void>();
      final first = runtime.ensureLlm(iosLocalLlmId);
      final second = runtime.ensureLlm(iosLocalLlmId);
      await pumpEventQueue();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await pumpEventQueue();
      llm.loadGate!.complete();
      await expectLater(first, background());
      await expectLater(second, background());
      expect(llm.loads, hasLength(1));
      expect(runtime.loadedLlmDirectory, isNull);
    },
  );

  test('a generation cannot start after the app left', () async {
    final epoch = runtime.epoch;
    await runtime.ensureLlm(iosLocalLlmId, epoch: epoch);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await pumpEventQueue();
    expect(() => runtime.generate(epoch, const []), background());
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(
      () => runtime.generate(epoch, const []),
      throwsA(
        isA<LocalModelException>().having((e) => e.code, 'code', 'cancelled'),
      ),
      reason: 'unloaded since the request began',
    );
    expect(llm.generations, isEmpty);
  });

  test(
    'speech that was looking up its model when the app left never starts',
    () async {
      final opened = Completer<void>();
      final slow = LocalRuntime(
        supported: true,
        openManager: () async {
          await opened.future;
          return installedManager(
            root,
            installed: [iosDefaultAsrId, iosDefaultTtsId],
          );
        },
        llm: llm,
        speech: speech,
      );
      addTearDown(slow.dispose);
      final words = LocalAsr(
        model: iosDefaultAsrId,
        runtime: slow,
      ).transcribe(Uint8List(320), CascadeCancellation()).toList();
      final audio = LocalTts(
        model: iosDefaultTtsId,
        runtime: slow,
      ).synthesize('你好', CascadeCancellation()).toList();
      await pumpEventQueue();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await pumpEventQueue();
      opened.complete();
      for (final request in [words, audio]) {
        await expectLater(
          request,
          throwsA(
            isA<CascadeFailure>().having(
              (e) => e.code,
              'code',
              'local_model_background',
            ),
          ),
        );
      }
      expect(speech.transcribed, isEmpty);
      expect(speech.synthesized, isEmpty);
      // Nothing was marked loaded, so the next unload has nothing to free.
      slow.didHaveMemoryPressure();
      await pumpEventQueue();
      expect(speech.unloads, 0);
    },
  );

  test('no model is loaded while the app is in the background', () async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await expectLater(
      runtime.ensureLlm(iosLocalLlmId),
      throwsA(
        isA<LocalModelException>().having(
          (e) => e.code,
          'code',
          'local_model_background',
        ),
      ),
    );
    expect(llm.loads, isEmpty);
  });

  test(
    'off iOS everything reports unavailable without platform calls',
    () async {
      var opened = false;
      final off = LocalRuntime(
        supported: false,
        openManager: () async {
          opened = true;
          throw MissingPluginException();
        },
      );
      expect(await off.manager(), isNull);
      expect(await off.installed(iosDefaultAsrId), isFalse);
      await expectLater(
        off.ensureLlm(iosLocalLlmId),
        throwsA(
          isA<LocalModelException>().having(
            (e) => e.code,
            'code',
            'local_model_unavailable',
          ),
        ),
      );
      expect(opened, isFalse);
      off.dispose();
    },
  );

  test(
    'a manager that cannot open reads as unavailable and is retried',
    () async {
      var attempts = 0;
      final flaky = LocalRuntime(
        supported: true,
        openManager: () async {
          attempts++;
          throw MissingPluginException();
        },
      );
      expect(await flaky.installed(iosDefaultAsrId), isFalse);
      expect(await flaky.manager(), isNull);
      expect(attempts, 2);
      flaky.dispose();
    },
  );

  group('NovaLocalAiTransport', () {
    const channel = MethodChannel('nova/local_ai/v1');
    final messenger = binding.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('maps plugin errors to manager error codes', () async {
      var code = 'size_mismatch';
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'physicalMemoryBytes') return 8 << 30;
        throw PlatformException(code: code);
      });
      final transport = NovaLocalAiTransport();
      Future<void> fetch() => transport.fetch(
        key: 'k',
        url: Uri.parse('https://example.com/m'),
        partPath: '/p',
        expectedBytes: 1,
        onBytes: (_) {},
      );
      for (final (raised, expected) in [
        ('size_mismatch', 'download_failed'),
        ('cancelled', 'cancelled'),
        ('download_failed', 'download_failed'),
      ]) {
        code = raised;
        await expectLater(
          fetch(),
          throwsA(
            isA<LocalModelException>().having((e) => e.code, 'code', expected),
          ),
        );
      }
      code = 'archive_invalid';
      await expectLater(
        transport.extractTarBz2('/a', '/b', ['*']),
        throwsA(
          isA<LocalModelException>().having(
            (e) => e.code,
            'code',
            'archive_invalid',
          ),
        ),
      );
      // Pausing an already paused download is not an error.
      code = 'cancelled';
      await transport.cancel('k');
    });

    test('a missing plugin is unavailable, not a crash', () async {
      await expectLater(
        NovaLocalAiTransport(NovaLocalAi.instance).sha256('/x'),
        throwsA(
          isA<LocalModelException>().having(
            (e) => e.code,
            'code',
            'local_model_unavailable',
          ),
        ),
      );
    });
  });
}
