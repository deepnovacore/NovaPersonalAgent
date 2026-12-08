import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_catalog.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';
import 'package:nova_mobile/settings/model_settings_backend.dart';
import 'package:nova_mobile/space/space_storage.dart';

import 'support/fake_model_http.dart';

class _Native implements LocalAgent {
  final calls = <(String, Map<String, dynamic>)>[];
  bool rejectClear = false;
  Future<void> Function()? onSave;

  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add((method, input));
    if (rejectClear && method == 'clearModelSettings') throw StateError('busy');
    if (method == 'saveModelSettings') await onSave?.call();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
  });

  test(
    'removing a custom model clears only its Space and retains saved keys',
    () async {
      const first = SpaceRecord(
        id: 'local-one',
        name: 'One',
        mode: SpaceMode.standalone,
      );
      const second = SpaceRecord(
        id: 'local-two',
        name: 'Two',
        mode: SpaceMode.standalone,
        personaId: 'fixture-persona',
      );
      const endpoint = 'https://model.example/v1';
      final native = _Native();
      final ordinary = SpaceStorage.runScoped(
        first,
        () => ModelSettings(native: native),
      );
      final persona = SpaceStorage.runScoped(
        second,
        () => ModelSettings(native: native),
      );

      await ordinary.save(
        endpoint: endpoint,
        model: 'ordinary',
        key: 'key-one',
      );
      await persona.save(endpoint: endpoint, model: 'persona', key: 'key-two');
      native.rejectClear = true;
      await expectLater(
        ordinary.clearConversationSelection(),
        throwsStateError,
      );
      expect((await ordinary.read())?.model, 'ordinary');

      native.rejectClear = false;
      final reader = SpaceStorage.runScoped(
        first,
        () => ModelSettings(native: native),
      );
      final writeStarted = Completer<void>();
      final allowWrite = Completer<void>();
      native.onSave = () {
        writeStarted.complete();
        return allowWrite.future;
      };
      final refresh = reader.refreshApiKeyProjection();
      await writeStarted.future;
      final clearing = SpaceStorage.runScoped(
        second,
        ordinary.clearConversationSelection,
      );
      await Future<void>.delayed(Duration.zero);
      expect(native.calls.last.$1, 'saveModelSettings');
      expect(native.calls.last.$2['space_id'], first.id);
      allowWrite.complete();
      await Future.wait([refresh, clearing]);
      expect(native.calls.last.$1, 'clearModelSettings');
      expect(native.calls.last.$2, {'space_id': first.id});
      expect(await ordinary.hasConversationSelection(), isFalse);
      expect(await ordinary.read(), isNull);
      // Each Space keeps its own key (release builds).
      expect((await ordinary.credentials.resolve(endpoint))?.key, 'key-one');
      expect((await persona.read())?.model, 'persona');
      expect((await persona.credentials.resolve(endpoint))?.key, 'key-two');
    },
  );

  test(
    'a saved key with no conversation model is proposed with its first model',
    () async {
      final settings = ModelSettings(native: _Native());
      const endpoint = 'https://api.openai.com/v1';
      final saved = await settings.credentials.save(
        endpoint: endpoint,
        key: 'only-key',
      );
      final conversation = await LocalModelSettingsBackend(settings).load();
      expect(conversation.providerId, saved.id);
      expect(conversation.endpoint, endpoint);
      expect(conversation.model, 'gpt-4.1-mini');
      // Nothing is written until the user confirms.
      expect(await settings.readConversationDraft(), isNull);
      // Information processing keeps following the conversation model.
      final support = await LocalModelSettingsBackend(
        settings,
        support: true,
      ).load();
      expect(support.following, isTrue);
      expect(support.providerId, isNull);
    },
  );

  test(
    'the first saved key wins over the default address and Ark gets no model',
    () async {
      final settings = ModelSettings(native: _Native());
      final ark = await settings.credentials.save(
        endpoint: 'https://ark.cn-beijing.volces.com/api/v3',
        key: 'ark-key',
      );
      await settings.credentials.save(
        endpoint: 'https://openrouter.ai/api/v1',
        key: 'or-key',
      );
      final view = await LocalModelSettingsBackend(settings).load();
      expect(view.providerId, ark.id);
      // Ark needs the user's own model or ep- endpoint id.
      expect(view.model, isEmpty);
    },
  );

  test('local view exposes selection and credential presence only', () async {
    final native = _Native();
    final settings = ModelSettings(native: native);
    final backend = LocalModelSettingsBackend(settings);
    final initial = await backend.load();
    expect(initial.providerId, isNull);
    expect(initial.providers, isEmpty);
    expect(initial.allowKeyEntry, isFalse);
    expect(initial.customEndpoint, isFalse);
    // No key yet, so no provider's model is suggested.
    expect(initial.model, isEmpty);
    expect(
      await backend.hasCredential(initial.providerId, initial.endpoint),
      false,
    );

    await backend.save(
      const ModelSettingsInput(
        providerId: null,
        endpoint: 'https://example.com/v1/responses',
        model: 'first-model',
        protocol: ModelProtocol.responses,
        newKey: 'private-key',
      ),
    );
    final view = await backend.load();
    expect(view.endpoint, 'https://example.com/v1/responses');
    expect(view.model, 'first-model');
    expect(view.protocol, ModelProtocol.responses);
    expect(
      view.providerId,
      (await settings.credentials.resolve(view.endpoint))!.id,
    );
    expect(view.providers.single.endpoint, view.endpoint);
    expect(await backend.hasCredential(null, view.endpoint), true);
    expect(
      await backend.hasCredential(null, 'https://other.example/v1'),
      false,
    );
    expect(
      [
        view.providerId,
        view.endpoint,
        view.model,
        view.notice,
        view.securityText,
        ...view.providers.map((provider) => provider.endpoint),
      ].join(),
      isNot(contains('private-key')),
    );

    await backend.save(
      ModelSettingsInput(
        providerId: null,
        endpoint: view.endpoint,
        model: 'second-model',
        protocol: view.protocol,
      ),
    );
    expect((await settings.read())!.key, 'private-key');
    expect(native.calls.last.$1, 'saveModelSettings');
    expect(native.calls.last.$2['model'], 'second-model');
    expect(native.calls.last.$2['key'], 'private-key');
  });

  test(
    'a new key for a saved provider replaces it in every model lane',
    () async {
      final settings = ModelSettings(native: _Native());
      const endpoint = 'https://api.openai.com/v1';
      for (final support in [false, true]) {
        final purpose = support
            ? ModelPurpose.support
            : ModelPurpose.conversationText;
        final first = await settings.credentials.save(
          endpoint: endpoint,
          key: 'first',
        );
        final backend = LocalModelSettingsBackend(settings, support: support);
        await backend.load();
        await backend.save(
          ModelSettingsInput(
            providerId: first.id,
            endpoint: endpoint,
            model: 'chosen',
            protocol: ModelProtocol.chatCompletions,
          ),
        );
        // Typed without naming the record: it still lands on the same one.
        final second = await settings.credentials.save(
          endpoint: endpoint,
          key: 'second',
        );
        expect(second.id, first.id);
        expect((await backend.load()).providerId, first.id);
        expect((await settings.readForPurpose(purpose))!.key, 'second');
        await backend.saveCredential(
          const ModelSettingsInput(
            providerId: null,
            endpoint: endpoint,
            model: '',
            protocol: ModelProtocol.chatCompletions,
            newKey: 'third',
          ),
        );
        expect((await settings.credentials.list()).single.id, first.id);
        expect((await settings.readForPurpose(purpose))!.key, 'third');
        expect(await backend.savedProviders(), hasLength(1));
        await settings.credentials.delete(first.id);
        expect(await backend.hasCredential(first.id, endpoint), isFalse);
        await expectLater(
          settings.readForPurpose(purpose),
          throwsA(isA<AgentFailure>()),
        );
      }
    },
  );

  group('listing goes to each provider\'s own route', () {
    Future<(ModelRequest, ModelListResult)> list(
      String providerId,
      String endpoint,
    ) async {
      final http = installModelHttp();
      final backend = LocalModelSettingsBackend(
        ModelSettings(native: _Native()),
      );
      final pending = backend.listModelsDetailed(
        ModelSettingsInput(
          providerId: providerId,
          endpoint: endpoint,
          model: '',
          protocol: ModelProtocol.chatCompletions,
          newKey: 'sk-test',
        ),
      );
      while (http.lists.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final request = http.lists.single;
      request.response.complete(
        ModelResponse(200, '{"data":[{"id":"listed-model"}],"has_more":false}'),
      );
      return (request, await pending);
    }

    test('Anthropic: its native /v1/models with x-api-key', () async {
      final (request, result) = await list(
        'anthropic',
        'https://api.anthropic.com/v1',
      );
      expect(
        request.url.toString(),
        'https://api.anthropic.com/v1/models?limit=1000',
      );
      expect(request.headers.values['x-api-key'], 'sk-test');
      expect(request.headers.values['anthropic-version'], '2023-06-01');
      expect(request.headers.values.containsKey('Authorization'), isFalse);
      expect((result as ModelListOk).models.single.id, 'listed-model');
    });

    test('Gemini: the OpenAI-compatible route with a Bearer key', () async {
      final (request, _) = await list(
        'gemini',
        'https://generativelanguage.googleapis.com/v1beta/openai',
      );
      expect(
        request.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/openai/models',
      );
      expect(request.headers.values['Authorization'], 'Bearer sk-test');
      expect(request.headers.values.containsKey('x-goog-api-key'), isFalse);
    });

    test('OpenAI: /models with a Bearer key', () async {
      final (request, _) = await list('openai', 'https://api.openai.com/v1');
      expect(request.url.toString(), 'https://api.openai.com/v1/models');
      expect(request.headers.values['Authorization'], 'Bearer sk-test');
    });
  });

  test('a saved provider keeps the protocol it was saved with', () async {
    final settings = ModelSettings(native: _Native());
    final backend = LocalModelSettingsBackend(settings);
    const custom = 'https://relay.example/v1';
    await backend.save(
      const ModelSettingsInput(
        providerId: null,
        endpoint: custom,
        model: 'm1',
        protocol: ModelProtocol.responses,
        newKey: 'custom-key',
      ),
    );
    // Another provider becomes the one in use.
    await backend.save(
      const ModelSettingsInput(
        providerId: 'deepseek',
        endpoint: 'https://api.deepseek.com',
        model: 'deepseek-flash',
        protocol: ModelProtocol.chatCompletions,
        newKey: 'ds-key',
      ),
    );
    var saved = {for (final p in await backend.savedProviders()) p.endpoint: p};
    expect(saved[custom]!.protocol, ModelProtocol.responses);
    expect(saved[custom]!.presetId, isNull);
    expect(
      saved['https://api.deepseek.com']!.protocol,
      ModelProtocol.chatCompletions,
    );
    expect(saved['https://api.deepseek.com']!.presetId, 'deepseek');

    // Replacing only the key keeps the protocol.
    await backend.saveCredential(
      const ModelSettingsInput(
        providerId: null,
        endpoint: custom,
        model: '',
        protocol: ModelProtocol.responses,
        newKey: 'custom-key-2',
      ),
    );
    // Saving the same key again with another protocol updates the record.
    await backend.save(
      const ModelSettingsInput(
        providerId: 'deepseek',
        endpoint: 'https://api.deepseek.com',
        model: 'deepseek-flash',
        protocol: ModelProtocol.responses,
      ),
    );
    saved = {for (final p in await backend.savedProviders()) p.endpoint: p};
    expect(saved[custom]!.protocol, ModelProtocol.responses);
    expect(
      saved['https://api.deepseek.com']!.protocol,
      ModelProtocol.responses,
    );
    expect((await settings.credentials.resolve(custom))!.key, 'custom-key-2');
  });

  test('the ChatGPT account route is never recorded on a key record', () async {
    final settings = ModelSettings(native: _Native());
    final backend = LocalModelSettingsBackend(settings);
    const custom = 'https://relay.example/v1';
    // A new key record starts unrecorded, so it reads as Chat Completions.
    await backend.saveCredential(
      const ModelSettingsInput(
        providerId: null,
        endpoint: custom,
        model: '',
        protocol: ModelProtocol.chatgptResponses,
        newKey: 'k1',
      ),
    );
    expect((await settings.credentials.resolve(custom))!.protocol, isNull);
    var saved = {for (final p in await backend.savedProviders()) p.endpoint: p};
    expect(saved[custom]!.protocol, ModelProtocol.chatCompletions);

    // A declared API survives a later attempt to record the account route.
    await backend.saveCredential(
      const ModelSettingsInput(
        providerId: null,
        endpoint: custom,
        model: '',
        protocol: ModelProtocol.responses,
      ),
    );
    await backend.saveCredential(
      const ModelSettingsInput(
        providerId: null,
        endpoint: custom,
        model: '',
        protocol: ModelProtocol.chatgptResponses,
      ),
    );
    saved = {for (final p in await backend.savedProviders()) p.endpoint: p};
    expect(saved[custom]!.protocol, ModelProtocol.responses);
    expect((await settings.credentials.resolve(custom))!.key, 'k1');
  });

  test(
    'records saved before protocols were stored read as the preset\'s',
    () async {
      final settings = ModelSettings(native: _Native());
      await settings.credentials.save(
        endpoint: 'https://api.deepseek.com',
        key: 'old-key',
      );
      await settings.credentials.save(
        endpoint: 'https://relay.example/v1',
        key: 'old-custom',
      );
      final saved = {
        for (final p in await LocalModelSettingsBackend(
          settings,
        ).savedProviders())
          p.endpoint: p.protocol,
      };
      expect(saved['https://api.deepseek.com'], ModelProtocol.chatCompletions);
      expect(saved['https://relay.example/v1'], ModelProtocol.chatCompletions);
    },
  );

  test(
    'support preserves credential references and resets to follow',
    () async {
      final settings = ModelSettings(native: _Native());
      final credential = await settings.credentials.save(
        endpoint: 'https://support.example/v1',
        key: 'support-private-key',
      );
      final backend = LocalModelSettingsBackend(settings, support: true);
      expect((await backend.load()).following, true);
      await backend.save(
        ModelSettingsInput(
          providerId: null,
          endpoint: credential.endpoint,
          model: 'support-model',
          protocol: ModelProtocol.responses,
        ),
      );
      final view = await backend.load();
      expect(view.following, false);
      expect(view.allowKeyEntry, false);
      expect(view.protocol, ModelProtocol.responses);
      expect(await backend.hasCredential(null, view.endpoint), true);
      await settings.credentials.delete(credential.id);
      // A key saved for the endpoint again is a new record: the deleted
      // reference stays unresolvable rather than binding to it.
      await settings.credentials.save(
        endpoint: credential.endpoint,
        key: 'replacement',
      );
      expect(await backend.hasCredential(null, view.endpoint), false);
      await expectLater(
        backend.save(
          ModelSettingsInput(
            providerId: null,
            endpoint: credential.endpoint,
            model: 'support-model',
            protocol: view.protocol,
          ),
        ),
        throwsA(isA<AgentFailure>()),
      );
      await backend.follow();
      expect((await backend.load()).following, true);
    },
  );

  group('saved key labels', () {
    const qwen = 'https://dashscope.aliyuncs.com/compatible-mode/v1';

    test('a provider with one key keeps its plain name', () async {
      final settings = ModelSettings(native: _Native());
      await settings.credentials.save(endpoint: qwen, key: 'sk-only-key-a3f9');
      final backend = LocalModelSettingsBackend(settings);
      final saved = (await backend.savedProviders()).single;
      expect(saved.labelFor('zh'), '阿里云百炼 (Qwen)');
      expect(saved.labelFor('en'), 'Alibaba Bailian (Qwen)');
      final view = await backend.load();
      expect(view.providers.single.label('zh'), '阿里云百炼 (Qwen)');
    });

    test('typing a new key for a saved provider keeps one row', () async {
      final settings = ModelSettings(native: _Native());
      await settings.credentials.save(endpoint: qwen, key: 'sk-first-key-a3f9');
      await settings.credentials.save(
        endpoint: qwen,
        key: 'sk-second-key-77b2',
      );
      await settings.credentials.save(
        endpoint: 'https://api.deepseek.com',
        key: 'sk-deepseek-1234',
      );
      final backend = LocalModelSettingsBackend(settings);
      expect(
        [for (final p in await backend.savedProviders()) p.labelFor('zh')],
        ['阿里云百炼 (Qwen)', 'DeepSeek'],
      );
      expect(
        [for (final p in (await backend.load()).providers) p.label('en')],
        ['Alibaba Bailian (Qwen)', 'DeepSeek'],
      );
      expect(
        (await settings.credentials.resolve(qwen))!.key,
        'sk-second-key-77b2',
      );
    });

    test(
      'a migrated role suffix is dropped; a person\'s own label stays',
      () async {
        const relay = 'https://relay.example/v1';
        const other = 'https://other.example/v1';
        FlutterSecureStorage.setMockInitialValues({
          ProviderCredentials.storageKey: jsonEncode({
            'version': 1,
            'credentials': [
              {
                'id': 'asr',
                'endpoint': qwen,
                'label': '阿里云百炼 (Qwen) · 语音识别',
                'key': 'sk-speech-key-0001',
              },
              {
                'id': 'mine',
                'endpoint': relay,
                'label': 'Relay · 工作用',
                'key': 'sk-relay-aaaa-1111',
              },
              {
                'id': 'old',
                'endpoint': other,
                'label': '$other · 语音识别',
                'key': 'sk-other-bbbb-2222',
              },
            ],
          }),
        });
        final rows = await LocalModelSettingsBackend(
          ModelSettings(native: _Native()),
        ).savedProviders();
        expect(rows.map((p) => p.labelFor('zh')), [
          '阿里云百炼 (Qwen)',
          'Relay · 工作用',
          other,
        ]);
        expect(rows.map((p) => p.labelFor('en')), [
          'Alibaba Bailian (Qwen)',
          'Relay · 工作用',
          other,
        ]);
      },
    );
  });

  test('a rejected model save leaves the shared key untouched', () async {
    const endpoint = 'https://api.openai.com/v1';
    const storage = FlutterSecureStorage();
    final settings = ModelSettings(native: _Native());
    await settings.credentials.save(endpoint: endpoint, key: 'working-key');
    final before = await storage.read(key: ProviderCredentials.storageKey);
    final backend = LocalModelSettingsBackend(settings);
    await backend.load();
    await expectLater(
      backend.save(
        const ModelSettingsInput(
          providerId: 'openai',
          endpoint: endpoint,
          model: '',
          protocol: ModelProtocol.chatCompletions,
          newKey: 'replacement-key',
        ),
      ),
      throwsA(isA<AgentFailure>()),
    );
    expect(await storage.read(key: ProviderCredentials.storageKey), before);
    expect(await storage.read(key: ModelSettings.storageKey), isNull);
  });

  test(
    'a save without a level leaves the model\'s stored level alone',
    () async {
      final settings = ModelSettings(native: _Native());
      final backend = LocalModelSettingsBackend(settings);
      const endpoint = 'https://example.com/v1';
      await settings.setThinking(endpoint, 'b', ThinkingLevel.off);
      await backend.save(
        const ModelSettingsInput(
          providerId: null,
          endpoint: endpoint,
          model: 'b',
          protocol: ModelProtocol.chatCompletions,
          newKey: 'private-key',
        ),
      );
      expect(await settings.thinkingFor(endpoint, 'b'), ThinkingLevel.off);
      await backend.save(
        const ModelSettingsInput(
          providerId: null,
          endpoint: endpoint,
          model: 'b',
          protocol: ModelProtocol.chatCompletions,
          thinking: ThinkingLevel.high,
        ),
      );
      expect(await settings.thinkingFor(endpoint, 'b'), ThinkingLevel.high);
    },
  );
}
