import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/conversation/phone_dictation.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';
import 'package:nova_mobile/local_models/local_speech.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/voice_provider_factory.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

import 'support/fake_audio.dart';
import 'support/local_model_fixture.dart';

final _localAsr = const VoiceConfiguration().copyWith(
  asrProvider: SpeechProvider.local,
  asr: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: true),
);
final _localTts = const VoiceConfiguration().copyWith(
  ttsProvider: SpeechProvider.local,
  tts: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: false),
);

Matcher _failure(String code) =>
    isA<CascadeFailure>().having((e) => e.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SpeechProvider.local settings', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('defaults are the catalog ids with no endpoint, key or voice', () {
      expect(_localAsr.asr.toJson(), {
        'endpoint': '',
        'model': iosDefaultAsrId,
        'key': '',
        'voice': '',
        'resourceId': '',
      });
      expect(_localTts.tts.model, iosDefaultTtsId);
      _localAsr.validateAsr();
      _localTts.validateTts();
      _localTts.copyWith(tts: _localTts.tts.copyWith(voice: '7')).validateTts();
    });

    test('anything network-shaped is rejected', () {
      for (final bad in [
        _localAsr.asr.copyWith(endpoint: 'https://asr.example/v1'),
        _localAsr.asr.copyWith(key: 'k'),
        _localAsr.asr.copyWith(model: ' '),
        _localAsr.asr.copyWith(resourceId: 'r'),
      ]) {
        expect(
          () => _localAsr.copyWith(asr: bad).validateAsr(),
          throwsA(isA<AgentFailure>()),
        );
      }
      expect(
        () => _localTts
            .copyWith(tts: _localTts.tts.copyWith(voice: 'af_alloy'))
            .validateTts(),
        throwsA(isA<AgentFailure>()),
      );
    });

    test(
      'saving and reading back keeps the local provider credential-free',
      () async {
        final settings = VoiceSettings(
          localInstalled: (id) async => id == iosDefaultAsrId,
        );
        await settings.saveAsr(
          provider: SpeechProvider.local,
          asr: _localAsr.asr,
        );
        final read = (await settings.readForDictation())!;
        expect(read.asrProvider, SpeechProvider.local);
        expect(read.asr.model, iosDefaultAsrId);
        expect(read.asr.credentialId, isNull);
        final raw = jsonDecode(
          (await const FlutterSecureStorage().read(
            key: VoiceSettings.storageKey,
          ))!,
        );
        expect(raw['asrProvider'], 'local');
        expect(
          jsonEncode(await const FlutterSecureStorage().readAll()),
          isNot(contains('provider-credentials')),
        );
      },
    );

    test(
      'a rejected local save writes no credential and leaves settings unchanged',
      () async {
        final settings = VoiceSettings();
        await settings.saveAsr(
          provider: SpeechProvider.local,
          asr: _localAsr.asr,
        );
        final before = await const FlutterSecureStorage().readAll();
        // A leftover cloud address and key from a cloud draft.
        final asr = _localAsr.asr.copyWith(
          endpoint: 'https://asr.example/v1',
          key: 'sk-leftover',
        );
        final tts = _localTts.tts.copyWith(
          endpoint: 'https://tts.example/v1',
          key: 'sk-leftover',
        );
        for (final save in [
          () => settings.saveAsr(provider: SpeechProvider.local, asr: asr),
          () => settings.saveTts(provider: SpeechProvider.local, tts: tts),
          () => settings.save(
            _localAsr.copyWith(
              pipeline: VoicePipeline.cascaded,
              asr: asr,
              ttsProvider: SpeechProvider.local,
              tts: tts,
            ),
          ),
        ]) {
          await expectLater(save(), throwsA(isA<AgentFailure>()));
          expect(await const FlutterSecureStorage().readAll(), before);
        }
        expect(await settings.credentials.list(), isEmpty);
      },
    );

    test('the factory builds on-device adapters', () {
      expect(createVoiceAsr(_localAsr), isA<LocalAsr>());
      final tts = createVoiceTts(
        _localTts.copyWith(tts: _localTts.tts.copyWith(voice: '5')),
      );
      expect(tts, isA<LocalTts>().having((t) => t.voice, 'voice', '5'));
      // No voice chosen: Mandarin by default, an English speaker for English.
      expect(
        createVoiceTts(_localTts),
        isA<LocalTts>().having((t) => t.voice, 'voice', ''),
      );
      expect(
        createVoiceTts(_localTts, language: 'en'),
        isA<LocalTts>().having((t) => t.voice, 'voice', '0'),
      );
      expect(
        createVoiceTts(
          _localTts.copyWith(tts: _localTts.tts.copyWith(voice: '5')),
          language: 'en',
        ),
        isA<LocalTts>().having((t) => t.voice, 'voice', '5'),
      );
      expect(voiceTtsAvailable(_localTts), isTrue);
    });
  });

  group('adapters', () {
    late Directory root;
    late FakeSpeech speech;
    late LocalRuntime runtime;

    setUp(() {
      root = Directory.systemTemp.createTempSync('local-speech');
      speech = FakeSpeech();
      runtime = fakeRuntime(
        installedManager(root, installed: [iosDefaultAsrId, iosDefaultTtsId]),
        speech: speech,
      );
    });
    tearDown(() {
      runtime.dispose();
      root.deleteSync(recursive: true);
    });

    test('ASR sends 16 kHz PCM to the installed model', () async {
      final result = LocalAsr(
        model: iosDefaultAsrId,
        runtime: runtime,
      ).transcribe(Uint8List(640), CascadeCancellation()).toList();
      await pumpEventQueue();
      speech.transcript!.complete('  你好  ');
      final transcripts = await result;
      expect(transcripts.single.text, '你好');
      expect(transcripts.single.isFinal, isTrue);
      expect(speech.transcribed.single, (
        bytes: 640,
        sampleRate: 16000,
        directory: '${root.path}/$iosDefaultAsrId',
        kind: 'sense-voice',
      ));
    });

    test('ASR cancellation settles at once', () async {
      final cancel = CascadeCancellation();
      final result = expectLater(
        LocalAsr(
          model: iosDefaultAsrId,
          runtime: runtime,
        ).transcribe(Uint8List(640), cancel),
        emitsError(_failure('cancelled')),
      );
      await pumpEventQueue();
      expect(speech.transcribed, hasLength(1));
      cancel.cancel();
      await result;
    });

    test('a missing model fails with local_model_missing', () async {
      final empty = Directory.systemTemp.createTempSync('local-none');
      final bare = fakeRuntime(installedManager(empty), speech: speech);
      await expectLater(
        LocalAsr(
          model: iosDefaultAsrId,
          runtime: bare,
        ).transcribe(Uint8List(2), CascadeCancellation()),
        emitsError(_failure('local_model_missing')),
      );
      await expectLater(
        LocalTts(
          model: iosDefaultTtsId,
          runtime: bare,
        ).synthesize('hi', CascadeCancellation()),
        emitsError(_failure('local_model_missing')),
      );
      expect(speech.transcribed, isEmpty);
      bare.dispose();
      empty.deleteSync(recursive: true);
      await expectLater(
        LocalAsr(
          model: iosDefaultAsrId,
          runtime: LocalRuntime(supported: false),
        ).transcribe(Uint8List(2), CascadeCancellation()),
        emitsError(_failure('local_model_unavailable')),
      );
    });

    test('catalog speech models the engine cannot run are refused', () async {
      final other = Directory.systemTemp.createTempSync('local-other');
      final runtime = fakeRuntime(
        installedManager(
          other,
          installed: ['paraformer-zh-en-streaming-int8', 'matcha-zh-en'],
        ),
        speech: speech,
      );
      await expectLater(
        LocalAsr(
          model: 'paraformer-zh-en-streaming-int8',
          runtime: runtime,
        ).transcribe(Uint8List(2), CascadeCancellation()),
        emitsError(_failure('local_model_unsupported')),
      );
      await expectLater(
        LocalTts(
          model: 'matcha-zh-en',
          runtime: runtime,
        ).synthesize('hi', CascadeCancellation()),
        emitsError(_failure('local_model_unsupported')),
      );
      expect(speech.transcribed, isEmpty);
      expect(speech.synthesized, isEmpty);
      runtime.dispose();
      other.deleteSync(recursive: true);
    });

    test('TTS re-chunks audio for the player and passes the speaker', () async {
      final chunks = <CascadeAudio>[];
      final done = Completer<void>();
      LocalTts(model: iosDefaultTtsId, voice: '9', runtime: runtime)
          .synthesize('你好', CascadeCancellation())
          .listen(chunks.add, onDone: done.complete);
      await pumpEventQueue();
      expect(speech.synthesized.single, (
        text: '你好',
        directory: '${root.path}/$iosDefaultTtsId',
        kind: 'kokoro',
        speakerId: 9,
      ));
      speech.audio!.add((pcm16: Uint8List(50000), sampleRate: 24000));
      await speech.audio!.close();
      await done.future;
      expect(chunks.map((c) => c.pcm.length), [24000, 24000, 2000]);
      expect(chunks.map((c) => c.sampleRate).toSet(), {24000});
    });

    test('TTS cancellation stops synthesis promptly', () async {
      final cancel = CascadeCancellation();
      final chunks = <CascadeAudio>[];
      final failed = Completer<Object>();
      LocalTts(
        model: iosDefaultTtsId,
        runtime: runtime,
      ).synthesize('hi', cancel).listen(chunks.add, onError: failed.complete);
      await pumpEventQueue();
      speech.audio!.add((pcm16: Uint8List(100), sampleRate: 24000));
      await pumpEventQueue();
      cancel.cancel();
      expect(await failed.future, _failure('cancelled'));
      expect(speech.audioCancelled, isTrue);
      expect(chunks, hasLength(1));
    });

    test(
      'a transcript that finishes after an unload is never published',
      () async {
        final binding = TestWidgetsFlutterBinding.instance;
        addTearDown(
          () =>
              binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
        );
        for (final (leave, code) in [
          (() => runtime.didHaveMemoryPressure(), 'cancelled'),
          (
            () => binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            ),
            'local_model_background',
          ),
        ]) {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          speech.transcript = null;
          final result = expectLater(
            LocalAsr(
              model: iosDefaultAsrId,
              runtime: runtime,
            ).transcribe(Uint8List(640), CascadeCancellation()),
            emitsError(_failure(code)),
          );
          await pumpEventQueue();
          expect(speech.transcript, isNotNull);
          leave();
          speech.transcript!.complete('late words');
          await result;
        }
      },
    );

    test('an engine failure caused by an unload reads as the unload', () async {
      final result = expectLater(
        LocalAsr(
          model: iosDefaultAsrId,
          runtime: runtime,
        ).transcribe(Uint8List(640), CascadeCancellation()),
        emitsError(_failure('cancelled')),
      );
      await pumpEventQueue();
      runtime.didHaveMemoryPressure();
      speech.transcript!.completeError(StateError('unloaded'));
      await result;
    });

    test('TTS audio produced after an unload is never published', () async {
      final chunks = <CascadeAudio>[];
      final failed = Completer<Object>();
      LocalTts(model: iosDefaultTtsId, runtime: runtime)
          .synthesize('你好', CascadeCancellation())
          .listen(chunks.add, onError: failed.complete);
      await pumpEventQueue();
      speech.audio!.add((pcm16: Uint8List(100), sampleRate: 24000));
      await pumpEventQueue();
      runtime.didHaveMemoryPressure();
      speech.audio!.add((pcm16: Uint8List(100), sampleRate: 24000));
      expect(await failed.future, _failure('cancelled'));
      expect(chunks, hasLength(1));
      expect(speech.audioCancelled, isTrue);
    });

    test('a long or empty segment is refused', () async {
      for (final text in ['', 'x' * 257]) {
        await expectLater(
          LocalTts(
            model: iosDefaultTtsId,
            runtime: runtime,
          ).synthesize(text, CascadeCancellation()),
          emitsError(_failure('invalid_tts_segment')),
        );
      }
    });
  });

  group('dictation fallback', () {
    final cloud = const VoiceConfiguration().copyWith(
      asrProvider: SpeechProvider.groq,
    );

    for (final (name, read, installed, expected) in [
      ('cloud configured, local installed', () async => cloud, true, 'groq'),
      ('cloud configured, nothing local', () async => cloud, false, 'groq'),
      ('nothing saved, local installed', () async => null, true, 'local'),
      (
        'unusable cloud draft, local installed',
        () async => throw const AgentFailure('dictation_settings_required'),
        true,
        'local',
      ),
      ('neither', () async => null, false, 'null'),
    ]) {
      test(name, () async {
        var asked = 0;
        final resolved = await withLocalDictationFallback(
          read,
          localAsrInstalled: () async {
            asked++;
            return installed;
          },
        )();
        expect(resolved?.asrProvider.name ?? 'null', expected);
        if (expected == 'groq') expect(asked, 0);
        if (expected == 'local') {
          expect(resolved!.asr.model, iosDefaultAsrId);
          resolved.validateAsr();
        }
      });
    }

    test('with neither, a failure is unchanged', () async {
      await expectLater(
        withLocalDictationFallback(
          () async => throw const AgentFailure('dictation_settings_required'),
          localAsrInstalled: () async => false,
        )(),
        throwsA(
          isA<AgentFailure>().having(
            (e) => e.code,
            'code',
            'dictation_settings_required',
          ),
        ),
      );
    });

    test('dictation starts with the local recogniser', () async {
      final audio = FakeAudio();
      VoiceConfiguration? used;
      final dictation = PhoneDictation(
        onText: (_) {},
        audio: audio,
        audioOwner: AudioOwner(),
        requestMicrophone: () async => true,
        readConfiguration: () async => null,
        localAsrInstalled: () async => true,
        createAsr: (config) {
          used = config;
          return createVoiceAsr(config);
        },
      );
      await dictation.begin('zh');
      // Capturing, though this fake microphone sends no sound to go live on.
      expect(dictation.busy, isTrue);
      expect(used!.asrProvider, SpeechProvider.local);
      await dictation.cancel();
      dictation.dispose();
      await pumpEventQueue();
      await audio.controller.close();
    });

    test('without either, dictation still asks for settings', () async {
      final audio = FakeAudio();
      final dictation = PhoneDictation(
        onText: (_) {},
        audio: audio,
        audioOwner: AudioOwner(),
        requestMicrophone: () async => fail('no microphone without ASR'),
        readConfiguration: () async => null,
        localAsrInstalled: () async => false,
      );
      await dictation.begin('zh');
      expect(dictation.notice, 'dictation_settings_required');
      dictation.dispose();
      await pumpEventQueue();
      await audio.controller.close();
    });
  });

  test('the offline voice gets names it would skip in a form it can say', () {
    expect(
      kokoroSpeakable('我在你的 iPhone 上用 MLX 运行'),
      '我在你的 i Phone 上用 M L X 运行',
    );
    expect(kokoroSpeakable('Open GitHub now.'), 'Open Git Hub now.');
    expect(kokoroSpeakable('明天 20℃，晴'), '明天 20度，晴');
    expect(kokoroSpeakable('It is 20℃ today'), 'It is 20 degrees today');
    expect(kokoroSpeakable('Around 20 ℃.'), 'Around 20 degrees.');
    expect(kokoroSpeakable('Hi, I am NearSide.'), 'Hi, I am Near Side.');
    expect(
      kokoroSpeakable('Ask ChatGPT or OpenAI'),
      'Ask Chat G P T or Open A I',
    );
    // Ordinary words, sentences and Chinese are left as they are.
    for (final plain in [
      'Sure, I can help.',
      'Nova',
      '明天下午三点半',
      'HELLO there',
    ]) {
      expect(kokoroSpeakable(plain), plain);
    }
  });
}
