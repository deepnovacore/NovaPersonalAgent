import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/chatgpt_accounts.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

class Native implements LocalAgent {
  Map<String, dynamic>? projected;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    if (method == 'saveModelSettings') projected = input;
  }
}

class FailingStorage extends FlutterSecureStorage {
  String? failKey;
  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (key == failKey) throw StateError('write_failed');
    await super.write(key: key, value: value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // These cover the shared registry of development builds; per-Space keys
  // (release builds) are in provider_credentials_space_test.dart.
  setUp(() {
    ProviderCredentials.sharedByDefault = true;
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
  });
  tearDown(() {
    SpaceStorage.active = null;
    ProviderCredentials.sharedByDefault = false;
  });
  test('providers coexist and custom paths never share a key', () async {
    final store = ProviderCredentials();
    final a = await store.save(endpoint: 'https://api.openai.com/v1', key: 'a');
    await store.save(
      endpoint: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
      key: 'q',
    );
    await store.save(endpoint: 'https://custom.example/v1', key: 'c');
    expect((await store.list()).length, 3);
    expect(
      (await store.resolve(IntegratedVoiceCatalog.openaiEndpoint))!.id,
      a.id,
    );
    expect(
      (await store.resolve(IntegratedVoiceCatalog.qwenEndpoint))!.key,
      'q',
    );
    expect(await store.resolve('https://custom.example/v1/responses'), isNull);
    expect(await store.resolve('https://custom.example/other'), isNull);
    expect(await store.resolve('https://dashscope.aliyuncs.com/other'), isNull);
  });
  test('Volcengine recognition and synthesis share one saved key', () async {
    const asr = 'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel';
    const tts = 'wss://openspeech.bytedance.com/api/v3/tts/bidirection';
    final store = ProviderCredentials();
    final saved = await store.save(endpoint: tts, key: 'volc');
    expect((await store.resolve(asr))!.id, saved.id);
    expect((await store.resolve(asr, credentialId: saved.id))!.key, 'volc');
    // Editing it from the other side keeps one record under its own scope.
    final edited = await store.save(id: saved.id, endpoint: asr, key: 'v2');
    expect(edited.endpoint, tts);
    expect(await store.list(), hasLength(1));
    expect((await store.resolve(tts))!.key, 'v2');
  });
  test('separate Volcengine keys stay on their own side, untouched', () async {
    const asr = 'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel';
    const tts = 'wss://openspeech.bytedance.com/api/v3/tts/bidirection';
    final registry = jsonEncode({
      'version': 1,
      'credentials': [
        {'id': 'a', 'endpoint': asr, 'label': 'ASR', 'key': 'asr-key'},
        {'id': 'b', 'endpoint': tts, 'label': tts, 'key': 'tts-key'},
      ],
    });
    FlutterSecureStorage.setMockInitialValues({
      ProviderCredentials.storageKey: registry,
    });
    final store = ProviderCredentials();
    expect((await store.resolve(asr))!.id, 'a');
    expect((await store.resolve(tts))!.id, 'b');
    expect((await store.resolve(tts, credentialId: 'b'))!.key, 'tts-key');
    // Reading never rewrites the registry, so older builds keep working.
    final raw = await const FlutterSecureStorage().read(
      key: ProviderCredentials.storageKey,
    );
    expect(raw, registry);
  });
  test(
    'model switch and rotation retain provider keys and update native',
    () async {
      final native = Native();
      final models = ModelSettings(native: native);
      await models.save(
        endpoint: 'https://api.openai.com/v1',
        model: 'a',
        key: 'a-key',
      );
      await models.save(
        endpoint: 'https://api.stepfun.com/v1',
        model: 'b',
        key: 'b-key',
      );
      await models.save(
        endpoint: 'https://api.openai.com/v1',
        model: 'a2',
        key: '',
      );
      expect((await models.readApiKey())!.key, 'a-key');
      final a = (await models.credentials.resolve(
        'https://api.openai.com/v1',
      ))!;
      await models.credentials.save(
        id: a.id,
        endpoint: a.endpoint,
        key: 'rotated',
      );
      await models.refreshApiKeyProjection();
      expect((await models.read())!.key, 'rotated');
      expect(native.projected!['key'], 'rotated');
      await models.credentials.delete(a.id);
      await expectLater(models.readApiKey(), throwsA(isA<AgentFailure>()));
    },
  );
  test(
    'legacy conflicts merge into one key without persisted voice secrets',
    () async {
      const storage = FlutterSecureStorage();
      await storage.write(
        key: ModelSettings.storageKey,
        value: jsonEncode({
          'endpoint': 'https://generativelanguage.googleapis.com/v1beta/openai',
          'model': 'chat',
          'key': 'chat-key',
        }),
      );
      final old = const VoiceConfiguration().copyWith(
        pipeline: VoicePipeline.cascaded,
        asr: const VoiceConfiguration().asr.copyWith(key: 'asr-key'),
        tts: const VoiceConfiguration().tts.copyWith(key: 'tts-key'),
        fastLlm: const VoiceServiceConfiguration(
          endpoint: 'https://generativelanguage.googleapis.com/v1beta/openai',
          model: 'fast',
          key: 'chat-key',
        ),
      );
      await storage.write(
        key: VoiceSettings.storageKey,
        value: jsonEncode(old.toJson()),
      );
      await ModelSettings(native: Native()).readApiKey();
      final voice = VoiceSettings();
      final draft = (await voice.readDraft())!;
      expect(draft.asr.key, isEmpty);
      // All three were Gemini keys: the conversation model's one is kept and
      // every voice slot now refers to it.
      final kept = (await voice.credentials.list()).single;
      expect(kept.key, 'chat-key');
      expect(draft.asr.credentialId, kept.id);
      expect(draft.tts.credentialId, kept.id);
      expect(draft.fastLlm.credentialId, kept.id);
      expect(await voice.credentials.takeMergeNotice(), isTrue);
      expect((await voice.read())!.asr.key, 'chat-key');
      expect((await voice.readForDictation())!.asr.key, 'chat-key');
      expect((await voice.read())!.tts.key, 'chat-key');
      final raw = (await storage.read(key: VoiceSettings.storageKey))!;
      expect(raw.contains('asr-key'), isFalse);
      expect(raw.contains('tts-key'), isFalse);
      final asr = (await voice.credentials.get(draft.asr.credentialId!))!;
      await voice.credentials.save(
        id: asr.id,
        endpoint: asr.endpoint,
        key: 'rotated',
      );
      await voice.save(draft.copyWith(tts: draft.tts.copyWith(voice: 'Puck')));
      expect((await voice.readDraft())!.asr.credentialId, asr.id);
      expect((await voice.readForDictation())!.asr.key, 'rotated');
      await voice.credentials.delete(asr.id);
      await expectLater(voice.readForDictation(), throwsA(isA<AgentFailure>()));
      expect(await voice.credentials.list(), isEmpty);
    },
  );
  test('failed or corrupt registry never rewrites legacy originals', () async {
    final storage = FailingStorage();
    final raw = jsonEncode({
      'endpoint': 'https://api.openai.com/v1',
      'model': 'chat',
      'key': 'original',
    });
    await storage.write(key: ModelSettings.storageKey, value: raw);
    storage.failKey = ProviderCredentials.storageKey;
    await expectLater(
      ModelSettings(storage: storage, native: Native()).readApiKey(),
      throwsA(isA<AgentFailure>()),
    );
    expect(await storage.read(key: ModelSettings.storageKey), raw);
    storage.failKey = null;
    await storage.write(key: ProviderCredentials.storageKey, value: 'corrupt');
    await expectLater(
      ModelSettings(storage: storage, native: Native()).readApiKey(),
      throwsA(isA<AgentFailure>()),
    );
    expect(await storage.read(key: ModelSettings.storageKey), raw);
    await storage.delete(key: ProviderCredentials.storageKey);
    final models = ModelSettings(storage: storage, native: Native());
    expect((await models.readApiKey())!.key, 'original');
    expect((await models.credentials.list()).length, 1);
    expect((await models.credentials.list()).length, 1);
  });
  test('concurrent instances serialize registry updates', () async {
    await Future.wait(
      List.generate(
        12,
        (i) => SpaceStorage.runScoped(
          SpaceRecord(
            id: 'space-$i',
            name: 'Space $i',
            mode: SpaceMode.standalone,
          ),
          () => ProviderCredentials().save(
            endpoint: 'https://custom.example/provider/$i',
            key: 'key-$i',
          ),
        ),
      ),
    );
    expect((await ProviderCredentials().list()).length, 12);
  });
  test(
    'malformed unrelated legacy service does not block valid providers',
    () async {
      const storage = FlutterSecureStorage();
      final raw = jsonEncode({
        'endpoint': 'http://unsafe.example/v1',
        'model': 'broken',
        'key': 'preserved',
      });
      await storage.write(key: ModelSettings.storageKey, value: raw);
      final credentials = ProviderCredentials();
      await credentials.save(
        endpoint: 'https://api.openai.com/v1',
        key: 'valid',
      );
      expect((await credentials.list()).single.key, 'valid');
      expect(await storage.read(key: ModelSettings.storageKey), raw);
      final voice = VoiceSettings();
      await voice.credentials.save(
        endpoint: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
        key: 'voice',
      );
      await voice.save(const VoiceConfiguration());
      expect((await voice.read())!.integrated.key, 'voice');
    },
  );
  test(
    'unused incomplete service never blocks the selected pipeline',
    () async {
      final voice = VoiceSettings();
      await voice.credentials.save(
        endpoint: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
        key: 'voice',
      );
      final draft = const VoiceConfiguration().copyWith(
        asr: const VoiceServiceConfiguration(
          endpoint: 'http://unfinished.example/asr',
        ),
      );
      expect((await voice.save(draft)).integrated.key, 'voice');
      expect((await voice.read())!.integrated.key, 'voice');
    },
  );
  test(
    'central credentials preserve OAuth mode and never borrow its token',
    () async {
      const storage = FlutterSecureStorage();
      final oauth = jsonEncode({
        'active': 'oaiapp_test',
        'accounts': [
          {
            'client_id': 'oaiapp_test',
            'access_token': 'oauth-token',
            'model': 'chat',
          },
        ],
      });
      await storage.write(key: ChatGptAccounts.storageKey, value: oauth);
      final native = Native();
      final models = ModelSettings(native: native);
      await models.credentials.save(
        endpoint: 'https://api.openai.com/v1',
        key: 'api-key',
      );
      await models.refreshApiKeyProjection();
      expect(await storage.read(key: ChatGptAccounts.storageKey), oauth);
      expect(native.projected, isNull);
      expect((await models.credentials.list()).single.key, 'api-key');
      final voice = VoiceSettings();
      await expectLater(
        voice.save(const VoiceConfiguration()),
        throwsA(isA<AgentFailure>()),
      );
      expect(
        (await voice.credentials.list()).any((e) => e.key == 'oauth-token'),
        isFalse,
      );
    },
  );
  test('Spaces share keys while voice selections stay scoped', () async {
    SpaceStorage.active = const SpaceRecord(
      id: 'a',
      name: 'A',
      mode: SpaceMode.standalone,
    );
    final modelA = ModelSettings(native: Native());
    final voiceA = VoiceSettings();
    SpaceStorage.active = const SpaceRecord(
      id: 'b',
      name: 'B',
      mode: SpaceMode.standalone,
    );
    await modelA.credentials.save(
      endpoint: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
      key: 'a-key',
    );
    await ProviderCredentials().save(
      endpoint: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
      key: 'b-key',
    );
    await voiceA.save(const VoiceConfiguration());
    // One key per provider: the second Space's key replaced the first.
    expect((await voiceA.read())!.integrated.key, 'b-key');
    expect((await modelA.credentials.list()).map((e) => e.key), ['b-key']);
    expect((await ProviderCredentials().list()).map((e) => e.key), ['b-key']);
    expect(await VoiceSettings().readDraft(), isNull);
  });

  test(
    'experience opened first imports existing Space keys without changing routes',
    () async {
      const storage = FlutterSecureStorage();
      // Different providers, so nothing is merged and every route stays.
      const endpoints = {
        'own': 'https://api.deepseek.com',
        'experience': 'https://api.openai.com/v1',
      };
      for (final MapEntry(key: id, value: endpoint) in endpoints.entries) {
        await storage.write(
          key: '${ProviderCredentials.storageKey}.space.$id',
          value: jsonEncode({
            'version': 1,
            'credentials': [
              {'id': id, 'endpoint': endpoint, 'label': id, 'key': '$id-key'},
            ],
          }),
        );
        await storage.write(
          key: '${ModelSettings.storageKey}.space.$id',
          value: jsonEncode({
            'endpoint': endpoint,
            'model': id,
            'credentialId': id,
          }),
        );
      }
      SpaceStorage.active = const SpaceRecord(
        id: 'experience',
        name: 'Experience',
        mode: SpaceMode.standalone,
        personaId: 'fixture',
      );
      final settings = ModelSettings(native: Native());
      expect((await settings.credentials.list()).map((e) => e.id).toSet(), {
        'own',
        'experience',
      });
      expect((await settings.read())!.key, 'experience-key');
      expect((await settings.read())!.model, 'experience');
      await settings.credentials.save(
        id: 'own',
        endpoint: endpoints['own']!,
        key: 'rotated',
      );
      expect((await ProviderCredentials().get('own'))!.key, 'rotated');
      await settings.credentials.delete('own');
      expect(await ProviderCredentials().get('own'), isNull);
      expect(
        await storage.read(key: '${ProviderCredentials.storageKey}.space.own'),
        isNull,
      );
      expect(
        await storage.read(key: '${ModelSettings.storageKey}.space.own'),
        contains('"credentialId":"own"'),
      );
    },
  );

  test(
    'failed shared migration preserves old registry and retries safely',
    () async {
      final storage = FailingStorage();
      final key = '${ProviderCredentials.storageKey}.space.own';
      final raw = jsonEncode({
        'version': 1,
        'credentials': [
          {
            'id': 'old',
            'endpoint': 'https://api.openai.com/v1',
            'label': 'Old',
            'key': 'secret',
          },
        ],
      });
      await storage.write(key: key, value: raw);
      storage.failKey = ProviderCredentials.storageKey;
      await expectLater(
        ProviderCredentials(storage: storage).list(),
        throwsA(isA<AgentFailure>()),
      );
      expect(await storage.read(key: key), raw);
      storage.failKey = null;
      expect(
        (await ProviderCredentials(storage: storage).list()).single.id,
        'old',
      );
      expect(await storage.read(key: key), isNull);
      expect(
        (await ProviderCredentials(storage: storage).list()).single.key,
        'secret',
      );
    },
  );

  test(
    'experience can discover legacy model and voice keys before opening their Space',
    () async {
      const storage = FlutterSecureStorage();
      const modelKey = '${ModelSettings.storageKey}.space.own';
      const voiceKey = '${VoiceSettings.storageKey}.space.own';
      await storage.write(
        key: modelKey,
        value: jsonEncode({
          'endpoint': 'https://api.openai.com/v1',
          'model': 'own-model',
          'key': 'old-chat',
        }),
      );
      await storage.write(
        key: voiceKey,
        value: jsonEncode(
          const VoiceConfiguration()
              .copyWith(
                integrated: const VoiceConfiguration().integrated.copyWith(
                  key: 'old-voice',
                ),
              )
              .toJson(),
        ),
      );
      SpaceStorage.active = const SpaceRecord(
        id: 'experience',
        name: 'Experience',
        mode: SpaceMode.standalone,
        personaId: 'fixture',
      );
      final keys = await ProviderCredentials().list();
      expect(keys.map((e) => e.key).toSet(), {'old-chat', 'old-voice'});
      expect(await storage.read(key: modelKey), isNot(contains('old-chat')));
      expect(await storage.read(key: voiceKey), isNot(contains('old-voice')));
      expect(await ModelSettings(native: Native()).read(), isNull);
      expect(await VoiceSettings().readDraft(), isNull);
    },
  );

  group('one key per provider', () {
    const openai = 'https://api.openai.com/v1';
    const qwen = 'https://dashscope.aliyuncs.com/compatible-mode/v1';
    const storage = FlutterSecureStorage();

    test('a new key replaces the saved one in place', () async {
      final store = ProviderCredentials();
      final first = await store.save(
        endpoint: openai,
        key: 'a',
        label: 'Mine',
        protocol: ModelProtocol.responses,
      );
      final second = await store.save(endpoint: '$openai/', key: 'b');
      expect(second.id, first.id);
      expect(second.label, 'Mine');
      expect(second.protocol, ModelProtocol.responses);
      expect((await store.list()).single.key, 'b');
      // The same key again is a no-op that writes nothing.
      final raw = await storage.read(key: ProviderCredentials.storageKey);
      expect((await store.save(endpoint: openai, key: 'b')).id, first.id);
      expect(await storage.read(key: ProviderCredentials.storageKey), raw);
      expect(await store.takeMergeNotice(), isFalse);
    });

    test('Volcengine partner scopes are not merged', () async {
      const asr = 'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel';
      const tts = 'wss://openspeech.bytedance.com/api/v3/tts/bidirection';
      final store = ProviderCredentials();
      final t = await store.save(endpoint: tts, key: 'tts-key');
      final a = await store.save(endpoint: asr, key: 'asr-key');
      expect(a.id, isNot(t.id));
      expect(await store.list(), hasLength(2));
      expect((await store.resolve(tts))!.key, 'tts-key');
    });

    Map<String, dynamic> credential(String id, String endpoint) => {
      'id': id,
      'endpoint': endpoint,
      'label': id,
      'key': '$id-key',
    };
    // Each slot points at an endpoint its credential can actually serve, so
    // the merged reference is checked by resolving it, not by comparing ids.
    Map<String, dynamic> voice(Map<String, (String, String)> slots) {
      final value =
          jsonDecode(jsonEncode(const VoiceConfiguration().toJson()))
              as Map<String, dynamic>;
      for (final MapEntry(key: slot, value: (endpoint, id)) in slots.entries) {
        (value[slot] as Map<String, dynamic>)
          ..['endpoint'] = endpoint
          ..['model'] = 'm'
          ..['credentialId'] = id;
      }
      return value;
    }

    const spaceModel = '${ModelSettings.storageKey}.space.s1';
    const spaceVoice = '${VoiceSettings.storageKey}.space.s1';
    const spaceSupport = '${ModelSettings.supportStorageKey}.space.s1';

    Map<String, String> duplicated() => {
      ProviderCredentials.storageKey: jsonEncode({
        'version': 1,
        'credentials': [
          credential('a', openai),
          credential('q1', qwen),
          credential('b', openai),
          credential('q2', qwen),
          credential('c', openai),
        ],
      }),
      // The conversation model uses the oldest OpenAI key; nothing uses Qwen.
      ModelSettings.storageKey: jsonEncode({
        'endpoint': openai,
        'model': 'chat',
        'credentialId': 'a',
      }),
      spaceModel: jsonEncode({
        'endpoint': openai,
        'model': 'chat',
        'credentialId': 'b',
      }),
      spaceSupport: jsonEncode({
        'endpoint': openai,
        'model': 'support',
        'protocol': 'chatCompletions',
        'credentialId': 'c',
      }),
      spaceVoice: jsonEncode(
        voice({
          'integrated': (IntegratedVoiceCatalog.qwenEndpoint, 'q1'),
          'asr': (openai, 'c'),
          'tts': (qwen, 'q1'),
          'fastLlm': (openai, 'b'),
        }),
      ),
    };

    Future<Map<String, Object?>> references() async => {
      'model': jsonDecode(
        (await storage.read(key: ModelSettings.storageKey))!,
      )['credentialId'],
      'spaceModel': jsonDecode(
        (await storage.read(key: spaceModel))!,
      )['credentialId'],
      'support': jsonDecode(
        (await storage.read(key: spaceSupport))!,
      )['credentialId'],
      for (final slot in ['integrated', 'asr', 'tts', 'fastLlm'])
        slot: jsonDecode(
          (await storage.read(key: spaceVoice))!,
        )[slot]['credentialId'],
    };

    Future<Map<String, String?>> voiceKeys() async {
      final value =
          jsonDecode((await storage.read(key: spaceVoice))!)
              as Map<String, dynamic>;
      return {
        for (final slot in ['integrated', 'asr', 'tts', 'fastLlm'])
          slot: (await ProviderCredentials().resolve(
            value[slot]['endpoint'] as String,
            credentialId: value[slot]['credentialId'] as String,
          ))?.key,
      };
    }

    const mergedKeys = {
      'integrated': 'q2-key',
      'asr': 'b-key',
      'tts': 'q2-key',
      'fastLlm': 'b-key',
    };
    const s1 = SpaceRecord(id: 's1', name: 'S1', mode: SpaceMode.standalone);

    const merged = {
      'model': 'b',
      'spaceModel': 'b',
      'support': 'b',
      'integrated': 'q2',
      'asr': 'b',
      'tts': 'q2',
      'fastLlm': 'b',
    };

    test('older duplicates merge: a used key wins, else the newest', () async {
      // Two conversation models use two OpenAI keys: the newer of those wins
      // over the even newer unused one.
      FlutterSecureStorage.setMockInitialValues(duplicated());
      final store = ProviderCredentials();
      expect((await store.list()).map((e) => e.id), ['b', 'q2']);
      expect(await references(), merged);
      expect(await voiceKeys(), mergedKeys);
      expect(await store.takeMergeNotice(), isTrue);
      expect(await store.takeMergeNotice(), isFalse);
      // Running again changes nothing and says nothing.
      final raw = await storage.readAll();
      expect((await ProviderCredentials().list()).map((e) => e.id), [
        'b',
        'q2',
      ]);
      expect(await storage.readAll(), raw);
      expect(await store.takeMergeNotice(), isFalse);
    });

    test('with only one key in use, that key is kept', () async {
      final initial = duplicated()..remove(spaceModel);
      FlutterSecureStorage.setMockInitialValues(initial);
      final store = ProviderCredentials();
      expect((await store.list()).map((e) => e.id), ['a', 'q2']);
      expect(
        jsonDecode((await storage.read(key: spaceSupport))!)['credentialId'],
        'a',
      );
      final voiceRefs =
          jsonDecode((await storage.read(key: spaceVoice))!)
              as Map<String, dynamic>;
      expect(voiceRefs['asr']['credentialId'], 'a');
      expect(voiceRefs['fastLlm']['credentialId'], 'a');
      expect(voiceRefs['integrated']['credentialId'], 'q2');
      expect(await voiceKeys(), {
        'integrated': 'q2-key',
        'asr': 'a-key',
        'tts': 'q2-key',
        'fastLlm': 'a-key',
      });
      // The repointed settings still resolve to the kept key.
      final models = ModelSettings(native: Native());
      expect((await models.readApiKey())!.key, 'a-key');
      SpaceStorage.active = const SpaceRecord(
        id: 's1',
        name: 'S1',
        mode: SpaceMode.standalone,
      );
      expect(
        (await ModelSettings(
          native: Native(),
        ).readForPurpose(ModelPurpose.support))!.key,
        'a-key',
      );
    });

    test('a merge interrupted before the registry write converges', () async {
      final failing = FailingStorage();
      FlutterSecureStorage.setMockInitialValues(duplicated());
      failing.failKey = ProviderCredentials.storageKey;
      await expectLater(
        ProviderCredentials(storage: failing).list(),
        throwsA(isA<AgentFailure>()),
      );
      // Settings already point at keys that are still in the old registry.
      expect(
        await storage.read(key: ProviderCredentials.storageKey),
        duplicated()[ProviderCredentials.storageKey],
      );
      expect(await references(), merged);
      // The aliases were written before the registry, so they survive too.
      expect(
        jsonDecode((await storage.read(key: ProviderCredentials.aliasKey))!),
        {'a': 'b', 'c': 'b', 'q1': 'q2'},
      );
      failing.failKey = null;
      final store = ProviderCredentials(storage: failing);
      expect((await store.list()).map((e) => e.id), ['b', 'q2']);
      expect(await references(), merged);
      expect(await store.takeMergeNotice(), isTrue);
      expect(
        (await ProviderCredentials().resolve(openai, credentialId: 'c'))!.id,
        'b',
      );
    });

    test('a merge whose notice write fails still tells the person', () async {
      final failing = FailingStorage();
      FlutterSecureStorage.setMockInitialValues(duplicated());
      failing.failKey = ProviderCredentials.mergeNoticeKey;
      await expectLater(
        ProviderCredentials(storage: failing).list(),
        throwsA(isA<AgentFailure>()),
      );
      // The notice is written before the registry, so nothing was merged yet.
      expect(
        await storage.read(key: ProviderCredentials.storageKey),
        duplicated()[ProviderCredentials.storageKey],
      );
      failing.failKey = null;
      final store = ProviderCredentials(storage: failing);
      expect((await store.list()).map((e) => e.id), ['b', 'q2']);
      expect(await store.takeMergeNotice(), isTrue);
      expect(await store.takeMergeNotice(), isFalse);
    });

    test(
      'the first support read after upgrade resolves the kept key',
      () async {
        FlutterSecureStorage.setMockInitialValues(duplicated());
        SpaceStorage.active = s1;
        // Nothing has touched the registry yet: this read starts the merge that
        // drops the support model's own key "c".
        final support = await ModelSettings(
          native: Native(),
        ).readForPurpose(ModelPurpose.support);
        expect(support!.key, 'b-key');
        expect(await references(), merged);
      },
    );

    test('the first voice read after upgrade resolves the kept key', () async {
      FlutterSecureStorage.setMockInitialValues(duplicated());
      SpaceStorage.active = s1;
      final dictation = await VoiceSettings().readForDictation();
      expect(dictation!.asr.key, 'b-key');
      expect(dictation.asr.credentialId, 'b');
    });

    test('a read-only (headless) store merges in memory only', () async {
      FlutterSecureStorage.setMockInitialValues(duplicated());
      final before = await storage.readAll();
      final headless = ProviderCredentials(readOnly: true);
      expect((await headless.list()).map((e) => e.id), ['b', 'q2']);
      // A merged-away key reads as the key the app's own merge will keep.
      expect((await headless.resolve(openai, credentialId: 'c'))!.key, 'b-key');
      expect((await headless.resolve(qwen, credentialId: 'q1'))!.id, 'q2');
      expect(
        (await ModelSettings(
          native: Native(),
          headless: true,
        ).readApiKey())!.key,
        'b-key',
      );
      SpaceStorage.active = s1;
      expect(
        (await ModelSettings(
          native: Native(),
          headless: true,
        ).readForPurpose(ModelPurpose.support))!.key,
        'b-key',
      );
      expect(await headless.takeMergeNotice(), isFalse);
      await expectLater(
        headless.save(endpoint: openai, key: 'new'),
        throwsA(
          isA<AgentFailure>().having(
            (f) => f.code,
            'code',
            'provider_credentials_read_only',
          ),
        ),
      );
      await expectLater(headless.delete('b'), throwsA(isA<AgentFailure>()));
      // Nothing was written, so a save made meanwhile by the app is never
      // overwritten by this engine's older snapshot.
      expect(await storage.readAll(), before);
      // The app's own store then performs the merge and tells the person.
      final app = ProviderCredentials();
      expect((await app.list()).map((e) => e.id), ['b', 'q2']);
      expect(await references(), merged);
      expect(await app.takeMergeNotice(), isTrue);
    });

    test(
      'a read-only store resolves a legacy inline key without writing',
      () async {
        FlutterSecureStorage.setMockInitialValues({
          ModelSettings.storageKey: jsonEncode({
            'endpoint': openai,
            'model': 'chat',
            'key': 'legacy-key',
          }),
        });
        final before = await storage.readAll();
        expect(
          (await ModelSettings(
            native: Native(),
            headless: true,
          ).readApiKey())!.key,
          'legacy-key',
        );
        expect(await storage.readAll(), before);
      },
    );
  });

  group('a rejected save writes no key', () {
    const gemini = 'https://generativelanguage.googleapis.com/v1beta';
    const storage = FlutterSecureStorage();

    Future<String?> registry() =>
        storage.read(key: ProviderCredentials.storageKey);

    setUp(() async {
      // A working Gemini conversation key; voice has no reference of its own.
      await ProviderCredentials().save(
        endpoint: '$gemini/openai',
        key: 'chat-key',
      );
    });

    test('dictation with a new key but no model', () async {
      final before = await registry();
      await expectLater(
        VoiceSettings().saveAsr(
          provider: SpeechProvider.gemini,
          asr: const VoiceServiceConfiguration(
            endpoint: gemini,
            model: '',
            key: 'other-key',
          ),
        ),
        throwsA(isA<AgentFailure>()),
      );
      expect(await registry(), before);
      expect((await ProviderCredentials().resolve(gemini))!.key, 'chat-key');
    });

    test('speech output with a new key but no model', () async {
      final before = await registry();
      await expectLater(
        VoiceSettings().saveTts(
          provider: SpeechProvider.gemini,
          tts: const VoiceServiceConfiguration(
            endpoint: gemini,
            model: '',
            voice: 'Kore',
            key: 'other-key',
          ),
        ),
        throwsA(isA<AgentFailure>()),
      );
      expect(await registry(), before);
    });

    test('a full voice setup with a new key but no model', () async {
      final before = await registry();
      await expectLater(
        VoiceSettings().save(
          const VoiceConfiguration(
            pipeline: VoicePipeline.cascaded,
            asr: VoiceServiceConfiguration(
              endpoint: gemini,
              model: '',
              key: 'other-key',
            ),
            fastLlm: VoiceServiceConfiguration(
              endpoint: '$gemini/openai',
              model: 'fast',
            ),
          ),
        ),
        throwsA(isA<AgentFailure>()),
      );
      expect(await registry(), before);
      expect(await VoiceSettings().readDraft(), isNull);
    });

    test('a bad key in one slot keeps a good key in another unsaved', () async {
      final before = await registry();
      await expectLater(
        VoiceSettings().save(
          const VoiceConfiguration(
            integrated: VoiceServiceConfiguration(
              endpoint: IntegratedVoiceCatalog.qwenEndpoint,
              model: IntegratedVoiceCatalog.qwenDefaultModel,
              voice: IntegratedVoiceCatalog.qwenDefaultVoice,
              key: 'qwen-key',
            ),
            asr: VoiceServiceConfiguration(
              endpoint: gemini,
              model: 'asr',
              key: 'bad\u0001key',
            ),
          ),
        ),
        throwsA(isA<AgentFailure>()),
      );
      expect(await registry(), before);
    });

    test('a conversation model with a new key but no model', () async {
      final before = await registry();
      await expectLater(
        ModelSettings(
          native: Native(),
        ).save(endpoint: '$gemini/openai', model: ' ', key: 'other-key'),
        throwsA(isA<AgentFailure>()),
      );
      expect(await registry(), before);
    });
  });

  group('a voice save stores its keys in one step', () {
    const gemini = 'https://generativelanguage.googleapis.com/v1beta';
    const storage = FlutterSecureStorage();
    // Gemini for recognition and synthesis; the key is typed once, under
    // recognition, and the forebrain uses the same Gemini key.
    const typedOnce = VoiceConfiguration(
      pipeline: VoicePipeline.cascaded,
      asr: VoiceServiceConfiguration(
        endpoint: gemini,
        model: 'asr',
        key: 'gemini-key',
      ),
      tts: VoiceServiceConfiguration(
        endpoint: gemini,
        model: 'tts',
        voice: 'Kore',
      ),
      fastLlm: VoiceServiceConfiguration(
        endpoint: '$gemini/openai',
        model: 'fast',
      ),
    );

    test('a key typed once serves every slot of its provider', () async {
      final saved = await VoiceSettings().save(typedOnce);
      expect(saved.asr.key, 'gemini-key');
      expect(saved.tts.key, 'gemini-key');
      expect(saved.fastLlm.key, 'gemini-key');
      expect(await ProviderCredentials().list(), hasLength(1));
    });

    test('a failed voice record write puts the keys back', () async {
      await ProviderCredentials().save(endpoint: gemini, key: 'old-key');
      final before = await storage.readAll();
      final failing = FailingStorage()..failKey = VoiceSettings.storageKey;
      await expectLater(
        VoiceSettings(storage: failing).save(typedOnce),
        throwsA(
          isA<AgentFailure>().having(
            (f) => f.code,
            'code',
            'voice_settings_save_failed',
          ),
        ),
      );
      expect(await storage.readAll(), before);
    });

    test('a failed key write changes nothing', () async {
      await ProviderCredentials().save(endpoint: gemini, key: 'old-key');
      final before = await storage.readAll();
      final failing = FailingStorage()
        ..failKey = ProviderCredentials.storageKey;
      await expectLater(
        VoiceSettings(storage: failing).save(typedOnce),
        throwsA(isA<AgentFailure>()),
      );
      await expectLater(
        VoiceSettings(
          storage: failing,
        ).saveAsr(provider: SpeechProvider.gemini, asr: typedOnce.asr),
        throwsA(isA<AgentFailure>()),
      );
      expect(await storage.readAll(), before);
    });
  });

  group('every reader settles on the same key', () {
    const openai = 'https://api.openai.com/v1';
    const storage = FlutterSecureStorage();

    // Legacy settings with different inline keys for the same endpoint.
    Map<String, String> legacy() => {
      ModelSettings.storageKey: jsonEncode({
        'endpoint': openai,
        'model': 'chat',
        'key': 'chat-key',
      }),
      VoiceSettings.storageKey: jsonEncode(
        jsonDecode(
          jsonEncode(
            const VoiceConfiguration(
              pipeline: VoicePipeline.cascaded,
              fastLlm: VoiceServiceConfiguration(
                endpoint: openai,
                model: 'fast',
              ),
            ).toJson(),
          ),
        )..['fastLlm']['key'] = 'voice-key',
      ),
    };

    test('a headless and a foreground migration keep the same key', () async {
      FlutterSecureStorage.setMockInitialValues(legacy());
      final headless = ProviderCredentials(readOnly: true);
      expect((await headless.resolve(openai))!.key, 'chat-key');
      expect(
        (await ModelSettings(
          native: Native(),
          headless: true,
        ).readApiKey())!.key,
        'chat-key',
      );
      // A stable id for the in-memory key, read after read.
      final id = (await headless.list()).single.id;
      expect((await headless.list()).single.id, id);
      expect((await headless.get(id))!.key, 'chat-key');
      expect(
        (await headless.resolve(openai, credentialId: id))!.key,
        'chat-key',
      );
      FlutterSecureStorage.setMockInitialValues(legacy());
      expect((await ProviderCredentials().resolve(openai))!.key, 'chat-key');
      expect(
        (await ModelSettings(native: Native()).readApiKey())!.key,
        'chat-key',
      );
    });

    Map<String, String> registry(List<String> ids) => {
      ProviderCredentials.storageKey: jsonEncode({
        'version': 1,
        'credentials': [
          for (final id in ids)
            {'id': id, 'endpoint': openai, 'label': id, 'key': '$id-key'},
        ],
      }),
    };

    test('a reference merged away elsewhere still resolves', () async {
      // "c" is merged into "b" after a reader took the reference.
      FlutterSecureStorage.setMockInitialValues(registry(['c', 'b']));
      final store = ProviderCredentials();
      expect((await store.list()).single.id, 'b');
      expect((await store.resolve(openai, credentialId: 'c'))!.key, 'b-key');
      // Across separate calls and a fresh instance: the alias is stored.
      expect((await store.resolve(openai, credentialId: 'c'))!.key, 'b-key');
      expect(
        (await ProviderCredentials().resolve(openai, credentialId: 'c'))!.key,
        'b-key',
      );
      expect(
        (await ProviderCredentials(
          readOnly: true,
        ).resolve(openai, credentialId: 'c'))!.key,
        'b-key',
      );
      // A found or aliased id never serves another provider.
      for (final id in ['b', 'c']) {
        expect(
          await store.resolve(
            'https://dashscope.aliyuncs.com/compatible-mode/v1',
            credentialId: id,
          ),
          isNull,
        );
      }
      // And an id that was never merged resolves to nothing.
      expect(await store.resolve(openai, credentialId: 'x'), isNull);
      expect(await storage.read(key: ModelSettings.storageKey), isNull);
    });

    test('a read-only store aliases a merge it only did in memory', () async {
      FlutterSecureStorage.setMockInitialValues(registry(['c', 'b']));
      final before = await storage.readAll();
      final headless = ProviderCredentials(readOnly: true);
      expect((await headless.resolve(openai, credentialId: 'c'))!.key, 'b-key');
      expect(await storage.readAll(), before);
    });

    test(
      'a deleted key never resolves, even after a new key is saved',
      () async {
        final store = ProviderCredentials();
        final old = await store.save(endpoint: openai, key: 'old');
        await store.delete(old.id);
        final replacement = await store.save(endpoint: openai, key: 'new');
        expect(replacement.id, isNot(old.id));
        expect(await store.resolve(openai, credentialId: old.id), isNull);
        expect((await store.resolve(openai))!.key, 'new');
      },
    );

    test('deleting a keeper drops the aliases that pointed at it', () async {
      FlutterSecureStorage.setMockInitialValues(registry(['c', 'b']));
      final store = ProviderCredentials();
      expect((await store.resolve(openai, credentialId: 'c'))!.id, 'b');
      await store.delete('b');
      expect(
        jsonDecode((await storage.read(key: ProviderCredentials.aliasKey))!),
        isEmpty,
      );
      await store.save(endpoint: openai, key: 'new');
      expect(await store.resolve(openai, credentialId: 'c'), isNull);
      expect(await store.resolve(openai, credentialId: 'b'), isNull);
    });

    test('import order never changes the kept key', () async {
      // Two older Spaces each typed a different key for the same endpoint
      // into their conversation model; both qualify as the kept key.
      Map<String, String> space(String id) => {
        '${ModelSettings.storageKey}.space.$id': jsonEncode({
          'endpoint': openai,
          'model': 'chat',
          'key': '$id-key',
        }),
      };
      final orders = [
        {...space('a'), ...space('b')},
        {...space('b'), ...space('a')},
      ];
      for (final readOnly in [true, false]) {
        final kept = <String>{};
        for (final order in orders) {
          FlutterSecureStorage.setMockInitialValues(order);
          // The storage really hands the records over in this order.
          expect((await storage.readAll()).keys, order.keys);
          final store = ProviderCredentials(readOnly: readOnly);
          kept.add((await store.list()).single.key);
          kept.add((await store.resolve(openai))!.key);
        }
        expect(kept, hasLength(1), reason: 'readOnly: $readOnly');
      }
    });
  });
}
