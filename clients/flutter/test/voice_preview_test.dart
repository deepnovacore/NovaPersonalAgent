import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/speech_player.dart';
import 'package:nova_mobile/voice/voice_provider_factory.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:nova_mobile/voice/voice_settings_sheet.dart';

import 'support/speech_fixture.dart';

const _endpoint = 'https://tts.example.com/v1/audio/speech';

class _GatedSettings extends VoiceSettings {
  _GatedSettings(this.gate);
  final Completer<void> gate;
  int lookups = 0;
  @override
  Future<VoiceConfiguration> resolveSpeechDraft(
    VoiceConfiguration draft,
  ) async {
    lookups++;
    await gate.future;
    return super.resolveSpeechDraft(draft);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('speech factory', () {
    test('validates only the speech part', () {
      // Nothing else is configured: no ASR key and no forebrain model.
      final config = speakable().copyWith(pipeline: VoicePipeline.cascaded);
      expect(() => config.validate(), throwsA(anything));
      expect(createVoiceTts(config), isA<CascadeTts>());
      expect(voiceTtsAvailable(config), true);
    });

    test('availability needs a usable address, key, model and voice', () {
      expect(voiceTtsAvailable(null), false);
      expect(voiceTtsAvailable(const VoiceConfiguration()), false);
      expect(voiceTtsAvailable(speakable(key: '')), false);
      expect(voiceTtsAvailable(speakable(voice: '')), false);
      expect(
        voiceTtsAvailable(speakable(endpoint: 'http://tts.example.com')),
        false,
      );
      final recognitionOnly = speakable().copyWith(
        ttsProvider: SpeechProvider.groq,
      );
      expect(voiceTtsAvailable(recognitionOnly), false);
    });
  });

  group('voice settings preview', () {
    late SpeechAudio audio;
    late AudioOwner owner;
    late SpeechPlayer player;
    late List<VoiceConfiguration> used;
    late FakeTts tts;

    Future<void> open(
      WidgetTester tester, {
      VoiceConfiguration? initial,
      bool withPlayer = true,
      Completer<void>? gate,
      // Speech is set on the reading page; calls only point to it.
      bool speechOnly = true,
    }) async {
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base =
          initial ??
          speakable(key: '').copyWith(pipeline: VoicePipeline.cascaded);
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: jsonEncode(base.toJson()),
      });
      final settings = gate == null ? VoiceSettings() : _GatedSettings(gate);
      await settings.credentials.save(endpoint: _endpoint, key: 'saved-key');
      audio = SpeechAudio();
      owner = AudioOwner();
      used = [];
      tts = FakeTts(chunks: [pcm(4800)]);
      player = SpeechPlayer(
        audio: audio,
        owner: owner,
        readConfiguration: () async => null,
        createTts: (config) {
          used.add(config);
          return tts;
        },
        endGrace: const Duration(milliseconds: 30),
      );
      addTearDown(player.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VoiceSettingsSheet(
              settings: settings,
              initial: base,
              speechOnly: speechOnly,
              speech: withPlayer ? player : null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> settle(WidgetTester tester, [int steps = 6]) async {
      for (var i = 0; i < steps; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
    }

    testWidgets('no player, no preview button', (tester) async {
      await open(tester, withPlayer: false);
      expect(find.byKey(const ValueKey('TTS.preview')), findsNothing);
      expect(find.byKey(const ValueKey('TTS.voice')), findsOneWidget);
    });

    testWidgets('previews the unsaved form beside the voice field', (
      tester,
    ) async {
      await open(tester);
      await tester.enterText(find.byKey(const ValueKey('TTS.voice')), 'verse');
      final button = find.byKey(const ValueKey('TTS.preview'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester, 2);
      expect(used.single.tts.voice, 'verse');
      expect(used.single.tts.endpoint, _endpoint);
      expect(used.single.tts.key, 'saved-key');
      expect(find.text('停止'), findsOneWidget);
      expect(owner.busy, true);
      await tester.tap(button);
      await settle(tester);
      expect(find.text('试听'), findsOneWidget);
      expect(owner.busy, false);
      expect(
        (await VoiceSettings().readDraft())!.tts.voice,
        'alloy',
        reason: 'previewing does not save the form',
      );
    });

    testWidgets('a saved key is never sent to a different address', (
      tester,
    ) async {
      await open(tester);
      await tester.enterText(
        find.byKey(const ValueKey('TTS.endpoint')),
        'https://other.example.net/v1/audio/speech',
      );
      final button = find.byKey(const ValueKey('TTS.preview'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester);
      expect(used, isEmpty, reason: 'no request is built without a key');
      expect(tts.calls, 0);
      expect(find.byKey(const ValueKey('TTS.previewError')), findsOneWidget);
      // Back to the original address: the key for that address applies again.
      await tester.enterText(
        find.byKey(const ValueKey('TTS.endpoint')),
        _endpoint,
      );
      await tester.tap(button);
      await settle(tester, 2);
      expect(used.single.tts.key, 'saved-key');
    });

    testWidgets('closing the page while the key is looked up plays nothing', (
      tester,
    ) async {
      final gate = Completer<void>();
      await open(tester, gate: gate);
      final button = find.byKey(const ValueKey('TTS.preview'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.tap(button);
      final sheet = tester.widget<VoiceSettingsSheet>(
        find.byType(VoiceSettingsSheet),
      );
      expect((sheet.settings as _GatedSettings).lookups, 1);
      await tester.pumpWidget(const SizedBox());
      gate.complete();
      await settle(tester);
      expect(used, isEmpty);
      expect(tts.calls, 0);
      expect(owner.busy, false);
    });

    testWidgets('the reading page previews speech whatever the call mode', (
      tester,
    ) async {
      final base = speakable(
        key: '',
      ).copyWith(pipeline: VoicePipeline.integrated);
      await open(tester, initial: base);
      final button = find.byKey(const ValueKey('TTS.preview'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester, 2);
      expect(used.single.tts.key, 'saved-key');
      await tester.tap(button);
      await settle(tester);
    });

    testWidgets('saving another pipeline keeps the speech credential', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = VoiceSettings();
      final selfHosted = speakable(key: 'own-key').copyWith(
        ttsProvider: SpeechProvider.selfHosted,
        pipeline: VoicePipeline.integrated,
        integrated: const VoiceConfiguration().integrated.copyWith(key: 'k'),
      );
      await settings.save(selfHosted);
      final draft = (await settings.readDraft())!;
      expect(draft.tts.credentialId, isNotNull);
      await settings.save(draft);
      expect((await settings.readForSpeech())!.tts.key, 'own-key');
    });

    testWidgets('a fresh paired phone sets up speech output alone', (
      tester,
    ) async {
      await open(tester, initial: const VoiceConfiguration(), speechOnly: true);
      FlutterSecureStorage.setMockInitialValues({});
      final settings = VoiceSettings();
      expect(await settings.readDraft(), isNull);
      expect(find.byKey(const ValueKey('TTS.preview')), findsOneWidget);
      expect(find.byKey(const ValueKey('ASR.endpoint')), findsNothing);
      await settings.saveTts(
        provider: SpeechProvider.openaiCompatible,
        tts: speakable(key: 'k').tts,
      );
      final saved = (await settings.readForSpeech())!;
      expect(saved.tts.key, 'k');
      expect(voiceTtsAvailable(saved), true);
      expect(saved.pipeline, const VoiceConfiguration().pipeline);
      await expectLater(
        settings.saveTts(
          provider: SpeechProvider.openaiCompatible,
          tts: speakable(
            endpoint: 'https://other.example.net/v1/audio/speech',
            key: '',
          ).tts,
        ),
        throwsA(anything),
      );
      expect((await settings.readForSpeech())!.tts.key, 'k');
    });

    // Self-hosted reports the first code, Gemini and compatible services the second.
    for (final code in ['tts_http_failed', 'speech_http_failed']) {
      testWidgets('a rejected request is a readable error ($code)', (
        tester,
      ) async {
        await open(tester);
        tts = FakeTts(error: CascadeFailure(code));
        final button = find.byKey(const ValueKey('TTS.preview'));
        await tester.ensureVisible(button);
        await tester.tap(button);
        await settle(tester);
        expect(find.textContaining('服务拒绝了请求'), findsOneWidget);
        expect(owner.busy, false);
      });
    }

    testWidgets('previews with the saved Resource ID, as saving would', (
      tester,
    ) async {
      final official = VoiceConfiguration.speechDefaults(
        SpeechProvider.volcengine,
        asr: false,
      ).endpoint;
      for (final endpoint in [official, 'wss://tts.example.com/v3/tts']) {
        final base = const VoiceConfiguration().copyWith(
          ttsProvider: SpeechProvider.volcengine,
          tts: VoiceServiceConfiguration(
            endpoint: endpoint,
            voice: 'S_clone',
            resourceId: 'seed-icl-2.0',
          ),
        );
        FlutterSecureStorage.setMockInitialValues({
          VoiceSettings.storageKey: jsonEncode(base.toJson()),
        });
        final settings = VoiceSettings();
        await settings.credentials.save(endpoint: endpoint, key: 'k');
        final blank = base.copyWith(tts: base.tts.copyWith(resourceId: ''));
        expect(
          (await settings.resolveSpeechDraft(blank)).tts.resourceId,
          'seed-icl-2.0',
        );
        // The saved ID belongs to the saved address only.
        final moved = await settings
            .resolveSpeechDraft(
              blank.copyWith(
                tts: blank.tts.copyWith(endpoint: 'wss://other.example.net/t'),
              ),
            )
            .then<String?>((c) => c.tts.resourceId)
            .catchError((Object _) => null);
        expect(moved, isNot('seed-icl-2.0'));
      }
    });

    testWidgets('audio held by a call is reported, not taken', (tester) async {
      await open(tester);
      final call = Object();
      await owner.acquire(call, () async {});
      final button = find.byKey(const ValueKey('TTS.preview'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester);
      expect(find.textContaining('正在通话或语音输入'), findsOneWidget);
      expect(owner.owns(call), true);
      expect(tts.calls, 0);
    });
  });
}
