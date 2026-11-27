import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/voice/auto_read.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:nova_mobile/voice/voice_settings_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/speech_fixture.dart';

VoiceSettings _settings({required bool offline}) => VoiceSettings(
  localInstalled: (id) async => offline && id == iosDefaultTtsId,
);

Future<void> _save(VoiceConfiguration config) async {
  FlutterSecureStorage.setMockInitialValues({
    VoiceSettings.storageKey: jsonEncode(config.toJson()),
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    SpaceStorage.active = null;
    AutoRead.reset();
  });

  group('readForSpeech falls back to the offline voice', () {
    test('nothing saved, pack installed: speaks offline', () async {
      final config = (await _settings(offline: true).readForSpeech())!;
      expect(config.ttsProvider, SpeechProvider.local);
      expect(config.tts.model, iosDefaultTtsId);
    });

    test(
      'a cloud voice with no key: speaks offline, other fields kept',
      () async {
        final saved = speakable(key: '').copyWith(
          pipeline: VoicePipeline.cascaded,
          fastLlm: const VoiceServiceConfiguration(
            endpoint: 'https://llm.example/v1',
            model: 'fast',
          ),
        );
        await _save(saved);
        final config = (await _settings(offline: true).readForSpeech())!;
        expect(config.ttsProvider, SpeechProvider.local);
        expect(config.tts.model, iosDefaultTtsId);
        expect(config.fastLlm.endpoint, 'https://llm.example/v1');
      },
    );

    test('a cloud voice that works is never replaced', () async {
      await _save(speakable());
      final config = (await _settings(offline: true).readForSpeech())!;
      expect(config.ttsProvider, SpeechProvider.openaiCompatible);
      expect(config.tts.key, 'tts-key');
    });

    test('a saved offline voice whose files are gone cannot speak', () async {
      final local = const VoiceConfiguration().copyWith(
        ttsProvider: SpeechProvider.local,
        tts: VoiceConfiguration.speechDefaults(
          SpeechProvider.local,
          asr: false,
        ),
      );
      await _save(local);
      await expectLater(
        _settings(offline: false).readForSpeech(),
        throwsA(isA<AgentFailure>()),
      );
      expect(
        (await _settings(offline: true).readForSpeech())!.ttsProvider,
        SpeechProvider.local,
      );
    });

    test('an invalid cloud voice also falls back', () async {
      await _save(speakable(key: '', endpoint: 'http://tts.example.com'));
      final config = (await _settings(offline: true).readForSpeech())!;
      expect(config.ttsProvider, SpeechProvider.local);
    });

    test('no offline pack: nothing saved is unavailable, a broken voice '
        'fails as before', () async {
      expect(await _settings(offline: false).readForSpeech(), isNull);
      await _save(speakable(key: ''));
      await expectLater(
        _settings(offline: false).readForSpeech(),
        throwsA(
          isA<AgentFailure>().having(
            (e) => e.code,
            'code',
            'speech_settings_required',
          ),
        ),
      );
    });

    test('unreadable settings are not guessed at', () async {
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: 'not json',
      });
      await expectLater(
        _settings(offline: true).readForSpeech(),
        throwsA(isA<AgentFailure>()),
      );
    });
  });

  group('the read-aloud switch', () {
    Future<void> open(
      WidgetTester tester, {
      required bool offline,
      VoiceConfiguration? saved,
    }) async {
      tester.view.physicalSize = const Size(1000, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (saved != null) await _save(saved);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VoiceSettingsSheet(
              settings: _settings(offline: offline),
              initial: saved,
              speechOnly: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final toggle = find.byKey(const ValueKey('TTS.autoRead'));
    final note = find.byKey(const ValueKey('TTS.autoRead.needsVoice'));

    testWidgets('with no voice able to speak it stays off and says what to '
        'do', (tester) async {
      await open(tester, offline: false);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(note, findsOneWidget);
      expect(find.text('先选一个能用的声音，再打开。'), findsOneWidget);
      expect(AutoRead.enabled.value, isFalse);
    });

    testWidgets('a working cloud voice turns it on, no note', (tester) async {
      await open(tester, offline: false, saved: speakable());
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(note, findsNothing);
      expect(AutoRead.enabled.value, isTrue);
    });

    testWidgets('the offline voice counts, and the note clears once a voice '
        'exists', (tester) async {
      await open(tester, offline: true);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(note, findsNothing);
      expect(AutoRead.enabled.value, isTrue);
      // Turning it off is never blocked.
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(AutoRead.enabled.value, isFalse);
      expect(note, findsNothing);
    });
  });
}
