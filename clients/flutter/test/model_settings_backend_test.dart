import 'dart:async';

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
      expect((await ordinary.credentials.resolve(endpoint))?.key, 'key-two');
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
    'same endpoint keys retain the selected reference in every model lane',
    () async {
      final settings = ModelSettings(native: _Native());
      const endpoint = 'https://api.openai.com/v1';
      final first = await settings.credentials.save(
        endpoint: endpoint,
        key: 'first',
      );
      for (final support in [false, true]) {
        final second = await settings.credentials.save(
          endpoint: endpoint,
          key: 'second',
        );
        final backend = LocalModelSettingsBackend(settings, support: support);
        await backend.load();
        await backend.save(
          ModelSettingsInput(
            providerId: second.id,
            endpoint: endpoint,
            model: 'chosen',
            protocol: ModelProtocol.chatCompletions,
          ),
        );
        expect((await backend.load()).providerId, second.id);
        expect(
          (await settings.readForPurpose(
            support ? ModelPurpose.support : ModelPurpose.conversationText,
          ))!.key,
          'second',
        );
        await backend.saveCredential(
          ModelSettingsInput(
            providerId: second.id,
            endpoint: endpoint,
            model: '',
            protocol: ModelProtocol.chatCompletions,
            newKey: 'second',
          ),
        );
        expect((await settings.credentials.get(first.id))!.key, 'first');
        await settings.credentials.delete(second.id);
        expect(await backend.hasCredential(second.id, endpoint), isFalse);
        await expectLater(
          settings.readForPurpose(
            support ? ModelPurpose.support : ModelPurpose.conversationText,
          ),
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

    test('keys sharing an endpoint end with their last four characters, '
        'never more', () async {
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
      final labels = [
        for (final p in await backend.savedProviders()) p.labelFor('zh'),
      ];
      expect(labels, [
        '阿里云百炼 (Qwen) · 尾号 a3f9',
        '阿里云百炼 (Qwen) · 尾号 77b2',
        'DeepSeek',
      ]);
      expect(
        [for (final p in await backend.savedProviders()) p.labelFor('en')],
        [
          'Alibaba Bailian (Qwen) · …a3f9',
          'Alibaba Bailian (Qwen) · …77b2',
          'DeepSeek',
        ],
      );
      for (final label in labels) {
        expect(label, isNot(contains('key-')));
      }
      // The conversation model's provider list reads the same, without
      // duplicates.
      final names = [
        for (final p in (await backend.load()).providers) p.label('zh'),
      ];
      expect(names.toSet(), hasLength(names.length));
      expect(names, containsAll(labels));
    });

    test('a stored label suffix names the key before its last characters', () {
      final rows = distinguishSavedProviders(const [
        ProviderCredential(
          id: 'asr',
          endpoint: qwen,
          label: '阿里云百炼 (Qwen) · 语音识别',
          key: 'sk-speech-key-0001',
        ),
        ProviderCredential(
          id: 'chat',
          endpoint: qwen,
          label: '阿里云百炼 (Qwen)',
          key: 'sk-chat-key-0002',
        ),
      ]);
      expect(rows.map((p) => p.labelFor('zh')), [
        '阿里云百炼 (Qwen) · 语音识别',
        '阿里云百炼 (Qwen) · 尾号 0002',
      ]);
      // The migration's role names are Nova's own words, so they translate.
      expect(
        rows.first.labelFor('en'),
        'Alibaba Bailian (Qwen) · Speech recognition',
      );
    });

    test('short or colliding keys are numbered, and custom labels already '
        'carry their suffix', () {
      const relay = 'https://relay.example/v1';
      final rows = distinguishSavedProviders(const [
        ProviderCredential(id: 'a', endpoint: qwen, label: 'x', key: 'short'),
        ProviderCredential(id: 'b', endpoint: qwen, label: 'x', key: 'tiny'),
        ProviderCredential(
          id: 'c',
          endpoint: relay,
          label: '$relay · 对话',
          key: 'sk-relay-aaaa-1111',
        ),
        ProviderCredential(
          id: 'd',
          endpoint: relay,
          label: relay,
          key: 'sk-relay-bbbb-1111',
        ),
      ]);
      expect(rows.map((p) => p.labelFor('zh')), [
        '阿里云百炼 (Qwen) · 密钥 1',
        '阿里云百炼 (Qwen) · 密钥 2',
        '$relay · 对话',
        '$relay · 密钥 2',
      ]);
      expect(rows[1].labelFor('en'), 'Alibaba Bailian (Qwen) · Key 2');
      expect(rows[2].labelFor('en'), '$relay · Chat');
      expect(
        rows.map((p) => p.labelFor('zh')).join(),
        isNot(contains('short')),
      );
    });

    test('a person\'s own label stays as written; a lone migrated key reads '
        'as its plain provider', () {
      const relay = 'https://relay.example/v1';
      final rows = distinguishSavedProviders(const [
        ProviderCredential(
          id: 'mine',
          endpoint: relay,
          label: 'Relay · 工作用',
          key: 'sk-relay-aaaa-1111',
        ),
        ProviderCredential(
          id: 'old',
          endpoint: 'https://other.example/v1',
          label: 'https://other.example/v1 · 语音识别',
          key: 'sk-other-bbbb-2222',
        ),
      ]);
      expect(rows[0].labelFor('en'), 'Relay · 工作用');
      expect(rows[1].labelFor('en'), 'https://other.example/v1');
      expect(rows[1].labelFor('zh'), 'https://other.example/v1');
    });
  });
}
