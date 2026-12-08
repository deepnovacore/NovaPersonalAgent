import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/experience/experience_session.dart';
import 'package:nova_mobile/experience/experience_voice.dart';
import 'package:nova_mobile/space/space_root.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/cascaded/speech_adapters.dart';
import 'package:nova_mobile/voice/tts_failure_copy.dart';
import 'package:nova_mobile/voice/voice_provider_factory.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _enrolled = {
  'novacore.experience.installation.v1':
      'sssssssssssssssssssssssssssssssssssssssssss',
  'novacore.experience.tester.v1': 'tester_sample',
};

Uint8List _grant([Duration life = const Duration(minutes: 5)]) =>
    Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'tester_id': 'tester_sample',
          'token': 't' * 43,
          'expires_at': DateTime.now().add(life).millisecondsSinceEpoch,
        }),
      ),
    );

Matcher _failure(String code) =>
    throwsA(isA<AgentFailure>().having((e) => e.code, 'code', code));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('each slot asks its own scope and builds a usable service', () async {
    FlutterSecureStorage.setMockInitialValues(_enrolled);
    final scopes = <Object?>[];
    final session = ExperienceSession(
      request: (uri, body, bearer) async {
        scopes.add(body!['scope']);
        return _grant();
      },
    );
    addTearDown(session.dispose);
    final call = (await experienceVoice(session, VoiceSlot.call))!;
    final dictation = (await experienceVoice(session, VoiceSlot.dictation))!;
    final speech = (await experienceVoice(session, VoiceSlot.speech))!;
    expect(scopes, ['realtime', 'asr', 'tts']);
    expect(isExperienceCall(call), isTrue);
    expect(call.integratedProfile, IntegratedVoiceService.qwen);
    expect(
      (call.integrated.endpoint, call.integrated.model, call.integrated.voice),
      (
        'wss://api.deepnovacore.com/nearside/beta/v1/realtime',
        'qwen-audio-3.0-realtime-flash',
        'longanqian',
      ),
    );
    expect(dictation.asrProvider, SpeechProvider.openaiCompatible);
    expect(dictation.asr.model, 'qwen3-asr-flash');
    expect(speech.ttsProvider, SpeechProvider.openaiCompatible);
    expect(
      (speech.tts.endpoint, speech.tts.model, speech.tts.voice),
      (experienceVoiceBase, 'qwen3-tts-flash', 'Cherry'),
    );
    // Valid as far as the adapters are concerned.
    createVoiceProvider(call);
    createVoiceAsr(dictation);
    createVoiceTts(speech);
  });

  test('no code, or a gateway without voice, is no service', () async {
    var requests = 0;
    final session = ExperienceSession(
      request: (uri, body, bearer) async {
        requests++;
        // An older gateway answers 400 to a scope it does not know.
        throw const ExperienceFailure('invalid_request');
      },
    );
    addTearDown(session.dispose);
    expect(await experienceVoice(session, VoiceSlot.call), isNull);
    expect(requests, 0);
    FlutterSecureStorage.setMockInitialValues(_enrolled);
    for (final slot in VoiceSlot.values) {
      expect(await experienceVoice(session, slot), isNull);
    }
    expect(requests, 3);
  });

  test(
    'a code no longer honoured, or a busy gateway, is said as such',
    () async {
      var failure = 'enrollment_inactive';
      final session = ExperienceSession(
        request: (uri, body, bearer) async => throw ExperienceFailure(failure),
      );
      addTearDown(session.dispose);
      FlutterSecureStorage.setMockInitialValues(_enrolled);
      await expectLater(
        experienceVoice(session, VoiceSlot.dictation),
        throwsA(
          isA<AgentFailure>().having(
            (f) => f.code,
            'code',
            'experience_inactive',
          ),
        ),
      );
      failure = 'rate_limited';
      await expectLater(
        experienceVoice(session, VoiceSlot.speech),
        throwsA(
          isA<AgentFailure>().having((f) => f.code, 'code', 'experience_busy'),
        ),
      );
    },
  );

  group('priority', () {
    var installed = false;
    final asked = <VoiceSlot>[];
    Future<VoiceConfiguration?> borrowed(VoiceSlot slot) async {
      asked.add(slot);
      return const VoiceConfiguration().copyWith(
        integrated: const VoiceServiceConfiguration(
          endpoint: experienceRealtimeEndpoint,
          model: 'm',
          voice: 'v',
          key: 'short-lived',
        ),
        asrProvider: SpeechProvider.openaiCompatible,
        ttsProvider: SpeechProvider.openaiCompatible,
      );
    }

    VoiceSettings settings({bool experience = true}) => VoiceSettings(
      localInstalled: (_) async => installed,
      experience: experience ? borrowed : null,
    );

    setUp(() {
      installed = false;
      asked.clear();
    });

    test('nothing saved borrows all three, and stores none of it', () async {
      final voice = settings();
      expect(isExperienceCall((await voice.read())!), isTrue);
      expect(
        (await voice.readForDictation())!.asrProvider,
        SpeechProvider.openaiCompatible,
      );
      expect(
        (await voice.readForSpeech())!.ttsProvider,
        SpeechProvider.openaiCompatible,
      );
      expect(asked, VoiceSlot.values);
      expect(await voice.readDraft(), isNull);
      expect(
        (await const FlutterSecureStorage().readAll()).values,
        isNot(contains(contains('short-lived'))),
      );
    });

    test('offline chosen with its pack gone never borrows', () async {
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: jsonEncode(
          const VoiceConfiguration()
              .copyWith(
                asrProvider: SpeechProvider.local,
                ttsProvider: SpeechProvider.local,
              )
              .toJson(),
        ),
      });
      final voice = settings();
      await expectLater(voice.readForDictation(), throwsA(isA<AgentFailure>()));
      await expectLater(voice.readForSpeech(), throwsA(isA<AgentFailure>()));
      expect(asked, isEmpty);
    });

    test('without it the old answers stand', () async {
      final voice = settings(experience: false);
      expect(await voice.read(), isNull);
      expect(await voice.readForDictation(), isNull);
      expect(await voice.readForSpeech(), isNull);
    });

    test('a working saved service is used, never the borrowed one', () async {
      await settings(experience: false).save(
        const VoiceConfiguration().copyWith(
          recordingCompatible: true,
          integrated: const VoiceConfiguration().integrated.copyWith(
            key: 'own-key',
          ),
        ),
      );
      final voice = settings();
      expect((await voice.read())!.integrated.key, 'own-key');
      expect(asked, isEmpty);
    });

    test('an unusable saved one borrows, keeping the recording mode', () async {
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: jsonEncode(
          const VoiceConfiguration(recordingCompatible: true).toJson(),
        ),
      });
      final voice = settings();
      final call = (await voice.read())!;
      expect(isExperienceCall(call), isTrue);
      expect(call.recordingCompatible, isTrue);
      expect(
        (await voice.readForDictation())!.asrProvider,
        SpeechProvider.openaiCompatible,
      );
      expect(
        (await voice.readForSpeech())!.ttsProvider,
        SpeechProvider.openaiCompatible,
      );
      final without = settings(experience: false);
      await expectLater(without.read(), _failure('voice_settings_unavailable'));
      await expectLater(
        without.readForDictation(),
        _failure('dictation_settings_required'),
      );
      await expectLater(
        without.readForSpeech(),
        _failure('speech_settings_required'),
      );
    });

    test('the installed offline pack beats it, except for calls', () async {
      installed = true;
      final voice = settings();
      expect(
        (await voice.readForDictation())!.asrProvider,
        SpeechProvider.local,
      );
      expect((await voice.readForSpeech())!.ttsProvider, SpeechProvider.local);
      expect(asked, isEmpty);
      expect(isExperienceCall((await voice.read())!), isTrue);
    });

    test('the phone-call feature never borrows', () async {
      final voice = settings();
      expect(await voice.read(allowExperience: false), isNull);
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: jsonEncode(
          const VoiceConfiguration().toJson(),
        ),
      });
      await expectLater(
        settings().read(allowExperience: false),
        _failure('voice_settings_unavailable'),
      );
      expect(asked, isEmpty);
    });

    test('settings that cannot be read still say so', () async {
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: 'damaged',
      });
      await expectLater(
        settings().read(),
        _failure('voice_settings_unavailable'),
      );
      expect(asked, isEmpty);
    });
  });

  test('the compatible adapters name only the two gateway refusals', () async {
    // The test binding answers every request itself; this one is loopback.
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    var body = '';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await request.drain<void>();
      request.response.statusCode = 429;
      request.response.write(body);
      await request.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}/v1';
    Matcher refused(String code) =>
        throwsA(isA<CascadeFailure>().having((e) => e.code, 'code', code));
    for (final (reply, code) in [
      (
        '{"error":{"code":"experience_quota_exhausted"}}',
        'experience_quota_exhausted',
      ),
      ('{"error":{"code":"experience_busy"}}', 'experience_busy'),
      ('{"error":{"code":"rate_limit_exceeded"}}', 'speech_http_failed'),
      ('not json', 'speech_http_failed'),
    ]) {
      body = reply;
      await expectLater(
        OpenAiCompatibleAsr(
          endpoint: base,
          model: 'm',
          apiKey: 'k',
        ).transcribe(Uint8List(320), CascadeCancellation()).drain<void>(),
        refused(code),
      );
      await expectLater(
        OpenAiCompatibleTts(
          endpoint: base,
          model: 'm',
          apiKey: 'k',
          voice: 'v',
        ).synthesize('hello', CascadeCancellation()).drain<void>(),
        refused(code),
      );
    }
    for (final code in ['experience_quota_exhausted', 'experience_busy']) {
      for (final text in [
        ttsFailureText(code, (zh, en) => zh)!,
        ttsFailureText(code, (zh, en) => en)!,
      ]) {
        expect(text, isNot(contains('密钥')));
        expect(text.toLowerCase(), isNot(contains('key')));
      }
    }
  });

  testWidgets(
    'redeeming a code makes composers re-check at once',
    (tester) async {
      SharedPreferences.setMockInitialValues({'language': 'en'});
      const space = SpaceRecord(
        id: 'voice-space',
        name: 'Test Space',
        mode: SpaceMode.standalone,
      );
      SpaceStorage.active = space;
      addTearDown(() => SpaceStorage.active = null);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) =>
                ((const NovaApp().build(context) as MaterialApp).home!
                        as SpaceRoot)
                    .standalonePageBuilder(space, () {}),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final before = VoiceSettings.saved.value;
      final session = ExperienceSession(
        request: (uri, body, bearer) async => _grant(),
      );
      addTearDown(session.dispose);
      await session.redeem('sample-code');
      await tester.pump();
      expect(VoiceSettings.saved.value, before + 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
  );
}
