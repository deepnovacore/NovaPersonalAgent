import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

VoiceSettings _settings({required bool offline}) => VoiceSettings(
  localInstalled: (id) async => offline && id == iosDefaultAsrId,
);

Future<void> _save(VoiceConfiguration config) async {
  FlutterSecureStorage.setMockInitialValues({
    VoiceSettings.storageKey: jsonEncode(config.toJson()),
  });
}

VoiceConfiguration _cloudAsr({String key = 'asr-key'}) =>
    const VoiceConfiguration().copyWith(
      asrProvider: SpeechProvider.openaiCompatible,
      asr: VoiceServiceConfiguration(
        endpoint: 'https://asr.example.com/v1/audio/transcriptions',
        model: 'whisper-1',
        key: key,
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    SpaceStorage.active = null;
  });

  group('readForDictation falls back to the offline recognizer', () {
    test('nothing saved, pack installed: ready offline', () async {
      final config = (await _settings(offline: true).readForDictation())!;
      expect(config.asrProvider, SpeechProvider.local);
      expect(config.asr.model, iosDefaultAsrId);
    });

    test('nothing saved, no pack: not ready', () async {
      expect(await _settings(offline: false).readForDictation(), isNull);
    });

    test(
      'a saved offline recognizer whose files are gone is not ready',
      () async {
        await _save(
          const VoiceConfiguration().copyWith(
            asrProvider: SpeechProvider.local,
            asr: VoiceConfiguration.speechDefaults(
              SpeechProvider.local,
              asr: true,
            ),
          ),
        );
        await expectLater(
          _settings(offline: false).readForDictation(),
          throwsA(isA<AgentFailure>()),
        );
        expect(
          (await _settings(offline: true).readForDictation())!.asrProvider,
          SpeechProvider.local,
        );
      },
    );

    test('a cloud recognizer that works is never replaced', () async {
      await _save(_cloudAsr());
      final config = (await _settings(offline: true).readForDictation())!;
      expect(config.asrProvider, SpeechProvider.openaiCompatible);
      expect(config.asr.key, 'asr-key');
    });

    test(
      'a broken cloud recognizer falls back when the pack is there',
      () async {
        await _save(_cloudAsr(key: ''));
        final config = (await _settings(offline: true).readForDictation())!;
        expect(config.asrProvider, SpeechProvider.local);
      },
    );
  });
}
