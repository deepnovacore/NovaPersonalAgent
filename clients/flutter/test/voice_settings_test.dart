import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:nova_mobile/voice/voice_settings_sheet.dart';

class _Native implements LocalAgent {
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {}
}

VoiceConfiguration configured({String key = 'test-key'}) =>
    const VoiceConfiguration().copyWith(
      integrated: const VoiceConfiguration().integrated.copyWith(key: key),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'a call with no model of its own uses one the user has a key for',
    () async {
      final settings = VoiceSettings();
      expect(await settings.suggestedFastLlm(), isNull);
      // A key for a known provider: its recommended model.
      await settings.credentials.save(
        endpoint: 'https://api.deepseek.com',
        key: 'deepseek-secret',
      );
      var (protocol, service) = (await settings.suggestedFastLlm())!;
      expect(service.endpoint, 'https://api.deepseek.com');
      expect(service.model, isNotEmpty);
      expect(service.key, isEmpty, reason: 'the key stays in the credentials');
      // The chat's own cloud model wins.
      final chat = ModelSettings(native: _Native());
      await chat.save(
        endpoint: 'https://api.openai.com/v1',
        model: 'gpt-4.1-mini',
        key: 'openai-secret',
        protocol: ModelProtocol.responses,
      );
      (protocol, service) = (await settings.suggestedFastLlm())!;
      expect(protocol, FastLlmProtocol.responses);
      expect(
        (service.endpoint, service.model),
        ('https://api.openai.com/v1', 'gpt-4.1-mini'),
      );
      // On the phone's own model, the cloud model it left is still used.
      await chat.useLocal('qwen3.5-0.8b');
      (protocol, service) = (await settings.suggestedFastLlm())!;
      expect(service.model, 'gpt-4.1-mini');
    },
  );

  test(
    'recording compatibility is opt-in and survives secure settings saves',
    () async {
      final legacy = configured().toJson()..remove('recordingCompatible');
      expect(
        VoiceConfiguration.fromJson(legacy).toJson()['recordingCompatible'],
        false,
      );
      final enabled = VoiceConfiguration.fromJson({
        ...legacy,
        'recordingCompatible': true,
      });
      final settings = VoiceSettings();
      await settings.save(enabled);
      expect((await settings.read())!.toJson()['recordingCompatible'], true);
    },
  );

  testWidgets(
    'Android voice settings expose a saved recording switch',
    (tester) async {
      final settings = VoiceSettings();
      final initial = await settings.save(configured());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VoiceSettingsSheet(settings: settings, initial: initial),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('voice.recordingCompatible'));
      expect(toggle, findsOneWidget);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(
        (await VoiceSettings().read())!.toJson()['recordingCompatible'],
        true,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  test(
    'a key that no longer resolves keeps its choice and fails closed',
    () async {
      final settings = VoiceSettings();
      final saved = await settings.save(configured());
      final id = saved.integrated.credentialId;
      expect(id, isNotNull);
      await settings.credentials.delete(id!);
      // No key reaches a session: the read refuses instead.
      await expectLater(settings.read(), throwsA(isA<AgentFailure>()));
      // Still the one the user chose, never cleared nor swapped for another.
      expect((await settings.readDraft())!.integrated.credentialId, id);
    },
  );

  test('secure round trip is independent of text settings', () async {
    const storage = FlutterSecureStorage();
    await storage.write(key: ModelSettings.storageKey, value: 'text-config');
    final settings = VoiceSettings();
    expect(await settings.read(), isNull);
    final saved = await settings.save(configured());
    final loaded = (await settings.read())!;
    expect(loaded.toJson(), saved.toJson());
    expect(await storage.read(key: ModelSettings.storageKey), 'text-config');
    final json =
        jsonDecode((await storage.read(key: VoiceSettings.storageKey))!) as Map;
    expect(json['pipeline'], 'integrated');
    expect(json['integratedProfile'], 'qwen');
    expect(json['version'], 1);
  });

  test(
    'ASR-only configuration works without integrated, LLM or TTS credentials',
    () async {
      final settings = VoiceSettings();
      final saved = await settings.saveAsr(
        provider: SpeechProvider.volcengine,
        asr: const VoiceServiceConfiguration(
          endpoint: 'wss://example.com/asr',
          key: 'asr-key',
          resourceId: 'asr-resource',
        ),
      );
      expect(saved.integrated.key, isEmpty);
      expect(saved.fastLlm.key, isEmpty);
      expect((await settings.readForDictation())!.asr.key, 'asr-key');
      await expectLater(settings.read(), throwsA(isA<AgentFailure>()));
      final full = await settings.save(
        (await settings.readDraft())!.copyWith(
          integrated: configured().integrated,
        ),
      );
      expect(full.asr.key, isEmpty);
      expect((await settings.readForDictation())!.asr.key, 'asr-key');
      expect((await settings.read())!.integrated.key, 'test-key');
    },
  );

  test('dictation readiness never leases a trial token', () async {
    var leased = 0;
    Future<bool> held = Future.value(true);
    final settings = VoiceSettings(
      localInstalled: (_) async => false,
      experience: (_) async {
        leased++;
        return const VoiceConfiguration();
      },
      experienceHeld: () => held,
    );
    expect(await settings.dictationReady(), isTrue);
    held = Future.value(false);
    expect(await settings.dictationReady(), isFalse);
    expect(leased, 0);
    await settings.saveAsr(
      provider: SpeechProvider.volcengine,
      asr: const VoiceServiceConfiguration(
        endpoint: 'wss://example.com/asr',
        key: 'asr-key',
        resourceId: 'asr-resource',
      ),
    );
    expect(await settings.dictationReady(), isTrue);
    expect(leased, 0);
  });

  test('Volcengine needs only a key on its official endpoints', () async {
    final asr = VoiceConfiguration.speechDefaults(
      SpeechProvider.volcengine,
      asr: true,
    );
    final tts = VoiceConfiguration.speechDefaults(
      SpeechProvider.volcengine,
      asr: false,
    );
    expect(asr.endpoint, VoiceConfiguration.volcengineAsrEndpoint);
    expect(tts.endpoint, VoiceConfiguration.volcengineTtsEndpoint);
    expect(tts.voice, VoiceConfiguration.volcengineVoices.first.$1);
    final saved = await VoiceSettings().saveAsr(
      provider: SpeechProvider.volcengine,
      asr: asr.copyWith(key: 'volc-key', resourceId: ''),
    );
    expect(saved.asr.resourceId, 'volc.seedasr.sauc.duration');
  });

  test('any Doubao voice id maps to its generation like the runtime', () {
    String? of(String voice) =>
        VoiceConfiguration.volcengineVoiceResource(voice);
    expect(of('zh_female_vv_uranus_bigtts'), 'seed-tts-2.0');
    expect(of('saturn_zh_female_cancan_tob'), 'seed-tts-2.0');
    expect(of('zh_male_someone_mars_bigtts'), 'seed-tts-1.0');
    expect(of(' zh_female_other_moon_bigtts '), 'seed-tts-1.0');
    expect(of('S_my_cloned_voice'), isNull);
  });

  test('a preset Volcengine voice brings its own model generation', () async {
    final tts = VoiceConfiguration.speechDefaults(
      SpeechProvider.volcengine,
      asr: false,
    );
    VoiceConfiguration draft(String voice, String resource) =>
        configured().copyWith(
          pipeline: VoicePipeline.cascaded,
          asrProvider: SpeechProvider.volcengine,
          asr: VoiceConfiguration.speechDefaults(
            SpeechProvider.volcengine,
            asr: true,
          ).copyWith(key: 'volc'),
          ttsProvider: SpeechProvider.volcengine,
          tts: tts.copyWith(key: 'volc', voice: voice, resourceId: resource),
          fastLlm: const VoiceServiceConfiguration(
            endpoint: 'https://example.com/v1',
            model: 'model',
            key: 'llm',
          ),
        );
    final settings = VoiceSettings();
    const amanda = 'en_female_amanda_mars_bigtts';
    expect(
      (await settings.save(draft(amanda, 'seed-tts-2.0'))).tts.resourceId,
      'seed-tts-1.0',
    );
    expect(
      (await settings.save(draft(tts.voice, ''))).tts.resourceId,
      'seed-tts-2.0',
    );
    // A resource the user typed is theirs, whatever voice they pick.
    expect(
      (await settings.save(
        draft(amanda, 'volc.service_type.10029'),
      )).tts.resourceId,
      'volc.service_type.10029',
    );
  });

  test(
    'ASR save preserves conversation settings and scopes retained secrets',
    () async {
      final settings = VoiceSettings();
      await settings.save(configured());
      const service = VoiceServiceConfiguration(
        endpoint: 'wss://example.com/asr',
        key: 'asr-key',
        resourceId: 'resource',
      );
      final saved = await settings.saveAsr(
        provider: SpeechProvider.volcengine,
        asr: service,
      );
      final retained = await settings.saveAsr(
        provider: SpeechProvider.volcengine,
        asr: service.copyWith(key: '', resourceId: ''),
      );
      expect(retained.asr.toJson(), saved.asr.toJson());
      expect(retained.integrated.credentialId, saved.integrated.credentialId);
      expect((await settings.read())!.integrated.key, 'test-key');
      await expectLater(
        settings.saveAsr(
          provider: SpeechProvider.volcengine,
          asr: service.copyWith(
            endpoint: 'wss://other.example/asr',
            key: '',
            resourceId: '',
          ),
        ),
        throwsA(isA<AgentFailure>()),
      );
      expect(
        (await settings.readForDictation())!.asr.endpoint,
        service.endpoint,
      );
      await settings.saveAsr(
        provider: SpeechProvider.selfHosted,
        asr: service.copyWith(key: '', resourceId: ''),
      );
      expect((await settings.readForDictation())!.asr.key, isEmpty);
    },
  );

  test(
    'saving dictation alone leaves the stored synthesis setup as is',
    () async {
      final stored = VoiceConfiguration.speechDefaults(
        SpeechProvider.volcengine,
        asr: false,
      ).copyWith(voice: 'zh_female_tianmeitaozi_mars_bigtts');
      expect(stored.resourceId, 'seed-tts-2.0');
      FlutterSecureStorage.setMockInitialValues({
        VoiceSettings.storageKey: jsonEncode(
          configured()
              .copyWith(ttsProvider: SpeechProvider.volcengine, tts: stored)
              .toJson(),
        ),
      });
      final settings = VoiceSettings();
      await settings.saveAsr(
        provider: SpeechProvider.volcengine,
        asr: const VoiceServiceConfiguration(
          endpoint: 'wss://example.com/asr',
          key: 'asr-key',
          resourceId: 'resource',
        ),
      );
      final draft = (await settings.readDraft())!;
      expect(draft.tts.toJson(), stored.toJson());
      // A full save corrects the pair.
      final full = await settings.save(draft);
      expect(full.tts.resourceId, 'seed-tts-1.0');
    },
  );

  test('blank key preserved only for same endpoint and provider', () async {
    final settings = VoiceSettings();
    final original = await settings.save(configured());
    final blank = original.copyWith(
      integrated: original.integrated.copyWith(model: 'another-model', key: ''),
    );
    expect((await settings.save(blank)).integrated.key, 'test-key');
    await expectLater(
      settings.save(
        blank.copyWith(
          integrated: blank.integrated.copyWith(
            endpoint: 'wss://other.example/realtime',
          ),
        ),
      ),
      throwsA(isA<AgentFailure>()),
    );
    await expectLater(
      settings.save(
        blank.copyWith(integratedProfile: IntegratedVoiceService.openai),
      ),
      throwsA(isA<AgentFailure>()),
    );
    expect(
      (await settings.read())!.integratedProfile,
      IntegratedVoiceService.qwen,
    );
    expect((await settings.read())!.integrated.key, 'test-key');
  });

  test(
    'cascaded secrets keep one key per provider and separate scopes',
    () async {
      final settings = VoiceSettings();
      final original = const VoiceConfiguration().copyWith(
        pipeline: VoicePipeline.cascaded,
        asr: const VoiceConfiguration().asr.copyWith(key: 'asr-secret'),
        tts: const VoiceConfiguration().tts.copyWith(key: 'tts-secret'),
        fastLlm: const VoiceServiceConfiguration(
          endpoint: 'https://example.com/v1/chat/completions',
          model: 'fast',
          key: 'llm-secret',
        ),
      );
      await settings.save(original);
      final blank = original.copyWith(
        asr: original.asr.copyWith(key: ''),
        tts: original.tts.copyWith(key: ''),
        fastLlm: original.fastLlm.copyWith(key: ''),
      );
      final saved = await settings.save(blank);
      // Recognition and synthesis are both Gemini here: one provider, one key,
      // so the key typed last is the one both use.
      expect(saved.asr.key, 'tts-secret');
      expect(saved.tts.key, 'tts-secret');
      expect(saved.asr.credentialId, saved.tts.credentialId);
      expect(await settings.credentials.list(), hasLength(2));
      expect(saved.fastLlmConfiguration.key, 'llm-secret');
      await expectLater(
        settings.save(
          blank.copyWith(
            fastLlm: blank.fastLlm.copyWith(
              endpoint: 'https://other.example/chat',
            ),
          ),
        ),
        throwsA(isA<AgentFailure>()),
      );
      final selfHosted = await settings.save(
        blank.copyWith(ttsProvider: SpeechProvider.selfHosted),
      );
      expect(selfHosted.tts.key, isEmpty); // Same address, different provider.
    },
  );

  test('forebrain reuses the matching model key without copying it', () async {
    const storage = FlutterSecureStorage();
    Future<void> modelKey(String key) => storage.write(
      key: ModelSettings.storageKey,
      value: jsonEncode({
        'endpoint': 'https://api.openai.com/v1/responses',
        'model': 'text-model',
        'key': key,
      }),
    );
    await modelKey('model-secret');
    final settings = VoiceSettings();
    final draft = const VoiceConfiguration().copyWith(
      pipeline: VoicePipeline.cascaded,
      asr: const VoiceConfiguration().asr.copyWith(key: 'asr-key'),
      tts: const VoiceConfiguration().tts.copyWith(key: 'tts-key'),
      fastLlm: const VoiceServiceConfiguration(
        endpoint: 'https://api.openai.com/v1',
        model: 'voice-model',
      ),
    );
    expect((await settings.save(draft)).fastLlm.key, 'model-secret');
    expect((await settings.readDraft())!.fastLlm.key, isEmpty);
    expect((await settings.read())!.fastLlmConfiguration.key, 'model-secret');
    final shared = (await settings.credentials.resolve(
      draft.fastLlm.endpoint,
    ))!;
    await settings.credentials.save(
      id: shared.id,
      endpoint: shared.endpoint,
      key: 'rotated-secret',
    );
    expect((await settings.read())!.fastLlm.key, 'rotated-secret');
    for (final endpoint in [
      'https://different.example/v1',
      'https://api.openai.com/another/v1',
    ]) {
      await expectLater(
        settings.save(
          draft.copyWith(fastLlm: draft.fastLlm.copyWith(endpoint: endpoint)),
        ),
        throwsA(isA<AgentFailure>()),
      );
    }
    await storage.delete(key: ModelSettings.storageKey);
    expect((await settings.read())!.fastLlm.key, 'rotated-secret');
    await settings.credentials.delete(shared.id);
    await expectLater(settings.read(), throwsA(isA<AgentFailure>()));
    final explicit = await settings.save(
      draft.copyWith(fastLlm: draft.fastLlm.copyWith(key: 'voice-secret')),
    );
    expect(explicit.fastLlm.key, 'voice-secret');
    expect((await settings.read())!.fastLlm.key, 'voice-secret');
  });

  test(
    'retained voice settings follow the one device-wide key per provider',
    () async {
      // Development builds: one key per provider for every Space.
      ProviderCredentials.sharedByDefault = true;
      addTearDown(() => ProviderCredentials.sharedByDefault = false);
      final previousSpace = SpaceStorage.active;
      addTearDown(() => SpaceStorage.active = previousSpace);
      const storage = FlutterSecureStorage();
      const spaceA = SpaceRecord(
        id: 'voice-a',
        name: 'A',
        mode: SpaceMode.standalone,
      );
      const spaceB = SpaceRecord(
        id: 'voice-b',
        name: 'B',
        mode: SpaceMode.standalone,
      );
      final draft = const VoiceConfiguration().copyWith(
        pipeline: VoicePipeline.cascaded,
        asr: const VoiceConfiguration().asr.copyWith(key: 'asr-key'),
        tts: const VoiceConfiguration().tts.copyWith(key: 'tts-key'),
        fastLlm: const VoiceServiceConfiguration(
          endpoint: 'https://api.openai.com/v1',
          model: 'voice-model',
        ),
      );
      Future<void> modelKey(String key) => storage.write(
        key: SpaceStorage.secureKey(ModelSettings.storageKey),
        value: jsonEncode({
          'endpoint': draft.fastLlm.endpoint,
          'model': 'text-model',
          'key': key,
        }),
      );
      SpaceStorage.active = spaceA;
      final settingsA = VoiceSettings(storage: storage);
      final modelKeyA = SpaceStorage.secureKey(ModelSettings.storageKey);
      final voiceKeyA = SpaceStorage.secureKey(VoiceSettings.storageKey);
      await modelKey('a-secret');
      await settingsA.save(draft);

      SpaceStorage.active = spaceB;
      // Another Space's older key for the same provider is merged into the
      // single device-wide key, which every Space then uses.
      await modelKey('b-secret');
      expect((await settingsA.read())!.fastLlm.key, 'b-secret');
      expect(
        (await settingsA.credentials.list()).where(
          (e) => e.endpoint == draft.fastLlm.endpoint,
        ),
        hasLength(1),
      );
      expect((await settingsA.save(draft)).fastLlm.key, 'b-secret');
      expect(await storage.read(key: voiceKeyA), isNotNull);
      expect(
        await storage.read(
          key: SpaceStorage.secureKey(VoiceSettings.storageKey),
        ),
        isNull,
      );

      await storage.delete(key: modelKeyA);
      expect((await settingsA.read())!.fastLlm.key, 'b-secret');
      final credentialA = (await settingsA.credentials.resolve(
        draft.fastLlm.endpoint,
      ))!;
      await settingsA.credentials.delete(credentialA.id);
      await expectLater(settingsA.read(), throwsA(isA<AgentFailure>()));
      await expectLater(settingsA.save(draft), throwsA(isA<AgentFailure>()));
    },
  );

  test(
    'public URLs require TLS, reject embedded credentials and parameters',
    () {
      for (final endpoint in [
        'ws://example.com/audio',
        'https://example.com/audio',
        'wss://user:secret@example.com/audio',
        'wss://example.com/audio?key=secret',
        'wss://example.com/audio#secret',
        'wss:///audio',
        'wss://example.com/a b',
      ]) {
        expect(
          () => configured()
              .copyWith(
                integrated: configured().integrated.copyWith(
                  endpoint: endpoint,
                ),
              )
              .validate(),
          throwsA(isA<AgentFailure>()),
          reason: endpoint,
        );
      }
      for (final endpoint in [
        'ws://localhost:8000/audio',
        'ws://127.0.0.1/audio',
        'ws://[::1]:8000/audio',
        'wss://example.com/audio',
      ]) {
        expect(
          () => configured()
              .copyWith(
                integrated: configured().integrated.copyWith(
                  endpoint: endpoint,
                ),
              )
              .validate(),
          returnsNormally,
        );
      }
    },
  );

  test('required values and header injection are rejected', () {
    for (final service in [
      configured().integrated.copyWith(key: ''),
      configured().integrated.copyWith(key: 'secret\r\nInjected: bad'),
      configured().integrated.copyWith(model: ''),
      configured().integrated.copyWith(voice: ''),
    ]) {
      expect(
        () => configured().copyWith(integrated: service).validate(),
        throwsA(isA<AgentFailure>()),
      );
    }
    expect(
      () => configured()
          .copyWith(
            integratedProfile: IntegratedVoiceService.stepfun,
            integrated: configured().integrated.copyWith(voice: ''),
          )
          .validate(),
      returnsNormally,
    );
  });

  test(
    'malformed secure data gives a fixed error without secret text',
    () async {
      const storage = FlutterSecureStorage();
      for (final raw in [
        'secret invalid json',
        jsonEncode({'version': 99, 'secret': 'private'}),
      ]) {
        await storage.write(key: VoiceSettings.storageKey, value: raw);
        await expectLater(
          VoiceSettings().read(),
          throwsA(
            isA<AgentFailure>().having(
              (e) => e.toString(),
              'error',
              'voice_settings_unavailable',
            ),
          ),
        );
      }
    },
  );

  test('unknown enum never falls back to a different provider', () {
    final value = configured().toJson()..['integratedProfile'] = 'unknown';
    expect(() => VoiceConfiguration.fromJson(value), throwsArgumentError);
  });

  testWidgets('voice page never creates secret controllers', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VoiceSettingsSheet(
            settings: VoiceSettings(),
            initial: configured(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('test-key'), findsNothing);
    expect(
      find.byKey(const ValueKey('integrated.credentials')),
      findsOneWidget,
    );
  });

  group('on-device voice model', () {
    const local = VoiceConfiguration(
      pipeline: VoicePipeline.cascaded,
      asrProvider: SpeechProvider.local,
      asr: VoiceServiceConfiguration(model: iosDefaultAsrId),
      ttsProvider: SpeechProvider.local,
      tts: VoiceServiceConfiguration(model: iosDefaultTtsId),
      fastLlmProtocol: FastLlmProtocol.local,
      fastLlm: VoiceConfiguration.localFastLlmService,
    );

    test('needs no endpoint or key and runs as the local protocol', () {
      local.validate();
      final model = local.fastLlmConfiguration;
      expect(model.protocol, ModelProtocol.local);
      expect(model.endpoint, localModelEndpoint);
      expect(model.model, iosLocalLlmId);
      expect(model.key, isEmpty);
      final back = VoiceConfiguration.fromJson(
        jsonDecode(jsonEncode(local.toJson())) as Map<String, dynamic>,
      );
      expect(back.fastLlmProtocol, FastLlmProtocol.local);
      expect(back.toJson(), local.toJson());
    });

    test('a leftover endpoint, key or voice is refused', () {
      for (final service in const [
        VoiceServiceConfiguration(
          endpoint: 'https://llm.example/v1',
          model: iosLocalLlmId,
        ),
        VoiceServiceConfiguration(model: iosLocalLlmId, key: 'k'),
        VoiceServiceConfiguration(model: iosLocalLlmId, voice: '3'),
        VoiceServiceConfiguration(),
      ]) {
        expect(
          () => local.copyWith(fastLlm: service).validate(),
          throwsA(isA<AgentFailure>()),
        );
      }
    });

    test('saves without any credential', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final saved = await VoiceSettings().save(local);
      expect(saved.fastLlmConfiguration.isLocal, isTrue);
      expect(
        (await VoiceSettings().readDraft())!.fastLlmProtocol,
        FastLlmProtocol.local,
      );
    });
  });
}
