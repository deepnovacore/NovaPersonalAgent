import 'dart:convert';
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

  test(
    'a call held in the background keeps its speech, not the chat model',
    () async {
      await runtime.ensureLlm(iosLocalLlmId);
      await useSpeech();
      final release = runtime.holdSpeechInBackground();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await pumpEventQueue();
      expect(llm.unloads, 1);
      expect(speech.unloads, 0);
      speech.transcript = null;
      await useSpeech();
      expect(speech.transcribed, hasLength(2));
      await expectLater(runtime.ensureLlm(iosLocalLlmId), background());
      // The call ends while the app is still away: speech goes with it.
      release();
      release();
      await pumpEventQueue();
      expect(speech.unloads, 1);
      await expectLater(
        LocalAsr(
          model: iosDefaultAsrId,
          runtime: runtime,
        ).transcribe(Uint8List(320), CascadeCancellation()).toList(),
        throwsA(
          isA<CascadeFailure>().having(
            (e) => e.code,
            'code',
            'local_model_background',
          ),
        ),
      );
    },
  );

  group('keepWarm', () {
    test('loads the chat model ahead of the first turn, once', () async {
      final release = runtime.keepWarm(iosLocalLlmId);
      await pumpEventQueue();
      expect(llm.loads, hasLength(1));
      expect(runtime.loadedLlmDirectory, isNotNull);
      runtime.keepWarm(iosLocalLlmId)();
      await pumpEventQueue();
      expect(llm.loads, hasLength(1));
      release();
    });

    test('loads it again when the app comes back', () async {
      final back = <void>[];
      runtime.foregrounded.listen(back.add);
      final release = runtime.keepWarm(iosLocalLlmId);
      await pumpEventQueue();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await pumpEventQueue();
      expect(runtime.loadedLlmDirectory, isNull);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(llm.loads, hasLength(2));
      expect(back, hasLength(1));
      // Released: back in front, nothing is loaded for it.
      release();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await pumpEventQueue();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(llm.loads, hasLength(2));
    });

    test('a call held behind Picture in Picture loads its own model', () async {
      final warm = runtime.keepWarm(iosLocalLlmId);
      await pumpEventQueue();
      final hold = runtime.holdSpeechInBackground();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await pumpEventQueue();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(llm.loads, hasLength(1));
      hold();
      warm();
    });

    test('nothing loads in the background', () async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final release = runtime.keepWarm(iosLocalLlmId);
      await pumpEventQueue();
      expect(llm.loads, isEmpty);
      release();
    });
  });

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

  group('generateBackground', () {
    test('returns the concatenated text and passes maxTokens', () async {
      final epoch = runtime.epoch;
      await runtime.ensureLlm(iosLocalLlmId, epoch: epoch);
      final result = runtime.generateBackground(epoch, const [
        {'role': 'user', 'content': 'q'},
      ], maxTokens: 33);
      llm
        ..reasoning('hidden')
        ..text('ab')
        ..text('cd')
        ..done();
      expect(await result, 'abcd');
      expect(llm.generations.single.maxTokens, 33);
      expect(llm.cancels, 0);
    });

    test('defaults maxTokens to 96', () async {
      final epoch = runtime.epoch;
      final result = runtime.generateBackground(epoch, const []);
      llm.done();
      await result;
      expect(llm.generations.single.maxTokens, 96);
    });

    test('a second request while one runs is busy', () async {
      final epoch = runtime.epoch;
      final first = runtime.generateBackground(epoch, const []);
      await expectLater(
        runtime.generateBackground(epoch, const []),
        throwsA(
          isA<LocalModelException>().having((e) => e.code, 'code', 'busy'),
        ),
      );
      expect(llm.generations, hasLength(1));
      llm
        ..text('x')
        ..done();
      expect(await first, 'x');
    });

    test('an engine PlatformException keeps its code', () async {
      final epoch = runtime.epoch;
      final result = runtime.generateBackground(epoch, const []);
      llm.fail('context_overflow');
      await expectLater(
        result,
        throwsA(
          isA<LocalModelException>().having(
            (e) => e.code,
            'code',
            'context_overflow',
          ),
        ),
      );
    });

    test('a new request can start after success or error', () async {
      final epoch = runtime.epoch;
      final failed = runtime.generateBackground(epoch, const []);
      llm.fail('generation_failed');
      await expectLater(failed, throwsA(isA<LocalModelException>()));
      final ok = runtime.generateBackground(epoch, const []);
      llm
        ..text('1')
        ..done();
      expect(await ok, '1');
      final again = runtime.generateBackground(epoch, const []);
      llm
        ..text('2')
        ..done();
      expect(await again, '2');
      expect(llm.generations, hasLength(3));
    });

    test(
      'a foreground generate cancels it and starts only afterwards',
      () async {
        final epoch = runtime.epoch;
        await runtime.ensureLlm(iosLocalLlmId, epoch: epoch);
        final background = runtime.generateBackground(epoch, const []);
        final backgroundStream = llm.current!;
        final backgroundResult = expectLater(
          background,
          throwsA(
            isA<LocalModelException>().having(
              (e) => e.code,
              'code',
              'cancelled',
            ),
          ),
        );
        final events = <LocalLlmEvent>[];
        final foreground = runtime
            .generate(epoch, const [
              {'role': 'user', 'content': 'hi'},
            ])
            .listen(events.add);
        await pumpEventQueue();
        expect(llm.cancels, 1);
        expect(
          llm.generations,
          hasLength(1),
          reason: 'waits for the background',
        );
        backgroundStream.addError(PlatformException(code: 'cancelled'));
        unawaited(backgroundStream.close());
        await backgroundResult;
        await pumpEventQueue();
        expect(llm.generations, hasLength(2));
        expect(llm.log.sublist(llm.log.length - 3), [
          'generate',
          'cancel',
          'generate',
        ]);
        llm
          ..text('yo')
          ..done();
        await pumpEventQueue();
        expect(events.whereType<LocalLlmText>().single.text, 'yo');
        await foreground.cancel();
      },
    );

    test('a foreground generate with no background goes straight on', () async {
      final epoch = runtime.epoch;
      await runtime.ensureLlm(iosLocalLlmId, epoch: epoch);
      final sub = runtime.generate(epoch, const []).listen((_) {});
      await pumpEventQueue();
      expect(llm.cancels, 0);
      expect(llm.generations, hasLength(1));
      await sub.cancel();
      // After a finished background request it is straight again.
      final background = runtime.generateBackground(epoch, const []);
      llm.done();
      await background;
      final again = runtime.generate(epoch, const []).listen((_) {});
      await pumpEventQueue();
      expect(llm.cancels, 0);
      expect(llm.generations, hasLength(3));
      await again.cancel();
    });
  });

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

  test('an earlier version of a model keeps working until its update '
      'replaces it', () async {
    final root = Directory.systemTemp.createTempSync('outdated');
    addTearDown(() => root.deleteSync(recursive: true));
    File('${root.path}/$iosDefaultAsrId/$localModelMarker')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'id': iosDefaultAsrId,
          'files': {'sense-voice.tar.bz2': 'an-older-sha256'},
        }),
      );
    final manager = installedManager(root);
    expect(manager.installed(iosDefaultAsrId), isFalse);
    expect(manager.outdated(iosDefaultAsrId), isTrue);
    expect(manager.runnable(iosDefaultAsrId), isTrue);
    // It still takes space, so the storage panel counts it.
    expect((await manager.usage()).installedBytes, greaterThan(0));
    final runtime = fakeRuntime(manager);
    addTearDown(runtime.dispose);
    expect(await runtime.installed(iosDefaultAsrId), isTrue);
    final (:model, :directory) = await runtime.installedModel(
      iosDefaultAsrId,
      'asr',
    );
    expect(model.id, iosDefaultAsrId);
    expect(directory, manager.modelDirectory(iosDefaultAsrId));
    // A directory without a marker is not a model at all.
    expect(manager.outdated(iosDefaultTtsId), isFalse);
    expect(await runtime.installed(iosDefaultTtsId), isFalse);
  });
}
