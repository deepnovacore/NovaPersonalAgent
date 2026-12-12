import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_catalog.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_presets.dart';
import 'package:nova_mobile/agent_core/model_probe.dart';

void main() {
  group('model presets', () {
    test('ids are unique and every preset is a valid configuration', () {
      expect({
        for (final p in modelPresets) p.id,
      }, hasLength(modelPresets.length));
      for (final p in modelPresets) {
        // Native iOS/Android refuse plain http, so every preset is https.
        expect(Uri.parse(p.endpoint).scheme, 'https', reason: p.id);
        expect(Uri.parse(p.keyUrl).scheme, 'https', reason: p.id);
        // Same validation as saving: a preset must never be unsavable.
        ModelConfiguration(
          endpoint: p.endpoint,
          model: p.recommendedModels.isEmpty ? 'm' : p.recommendedModels.first,
          key: 'k',
          protocol: p.protocol,
        );
      }
    });

    test('every name that contains Chinese has an English form', () {
      final cjk = RegExp(r'[\u3400-\u9fff]');
      var translated = 0;
      for (final p in modelPresets) {
        expect(p.label('zh'), p.name, reason: p.id);
        if (cjk.hasMatch(p.name)) {
          translated++;
          expect(p.nameEn, isNotNull, reason: p.id);
        }
        expect(cjk.hasMatch(p.label('en')), isFalse, reason: p.id);
      }
      expect(translated, 12);
      expect(ModelPreset.byId('deepseek')!.label('en'), 'DeepSeek');
      expect(ModelPreset.byId('zhipu')!.label('en'), 'Zhipu GLM');
    });

    test('a coding plan key on the pay-as-you-go preset moves to its plan', () {
      expect(ModelPreset.planFor('qwen', ' sk-sp-abc')?.id, 'bailian-coding');
      expect(ModelPreset.planFor('qwen', 'sk-abc'), isNull);
      expect(ModelPreset.planFor('deepseek', 'sk-sp-abc'), isNull);
      expect(ModelPreset.planFor(null, 'sk-sp-abc'), isNull);
    });

    test('every coding plan has its own address, apart from pay-as-you-go', () {
      for (final id in [
        'zhipu-coding',
        'zai-coding',
        'bailian-coding',
        'ark-coding',
        'kimi-coding',
      ]) {
        final plan = ModelPreset.byId(id)!;
        expect(ModelPreset.forEndpoint(plan.endpoint)?.id, id);
        expect(plan.endpoint, contains('coding'), reason: id);
        expect(plan.availableOn(TargetPlatform.iOS), isTrue, reason: id);
      }
      // Typing a vendor's address still offers its pay-as-you-go preset.
      expect(ModelPreset.forHost('https://open.bigmodel.cn/x')?.id, 'zhipu');
      expect(
        ModelPreset.forHost('https://ark.cn-beijing.volces.com/x')?.id,
        'ark',
      );
    });

    test('a provider that needs the session header is not offered on iOS', () {
      for (final p in modelPresets) {
        expect(p.availableOn(TargetPlatform.android), isTrue, reason: p.id);
        expect(
          p.availableOn(TargetPlatform.iOS),
          p.sessionHeader == null,
          reason: p.id,
        );
      }
      expect(
        ModelPreset.byId('opencode-go')!.availableOn(TargetPlatform.iOS),
        isFalse,
      );
    });

    test(
      'a saved endpoint maps back to its preset, full route or Base URL',
      () {
        final deepseek = ModelPreset.byId('deepseek')!;
        expect(ModelPreset.forEndpoint(deepseek.endpoint)?.id, 'deepseek');
        expect(
          ModelPreset.forEndpoint('${deepseek.endpoint}/chat/completions/')?.id,
          'deepseek',
        );
        expect(
          ModelPreset.forEndpoint('https://api.openai.com/v1/responses')?.id,
          'openai',
        );
        expect(ModelPreset.forEndpoint('https://model.example/v1'), isNull);
        // OpenCode Go moved from /zen/go; saved settings keep their preset.
        expect(
          ModelPreset.forEndpoint(
            'https://opencode.ai/zen/go/v1/chat/completions',
          )?.id,
          'opencode-go',
        );
      },
    );

    test('Command Code sits beside OpenCode Go in both orders', () {
      for (final language in ['en', 'zh']) {
        final ids = [for (final p in orderedModelPresets(language)) p.id];
        expect(
          ids.indexOf('commandcode'),
          ids.indexOf('opencode-go') + 1,
          reason: language,
        );
      }
    });

    test('the catalogue covers the Mika providers with their defaults', () {
      for (final id in [
        'hunyuan',
        'qianfan',
        'minimax',
        'mistral',
        'groq',
        'opencode-go',
        'commandcode',
        'anthropic',
        'gemini',
        'openai',
      ]) {
        expect(ModelPreset.byId(id), isNotNull, reason: id);
      }
      // 18 Mika presets (local-only Ollama and LM Studio excluded: native
      // platforms require https), NearSide's international Moonshot and MiniMax
      // sites, five coding plans, Command Code, and Agnes's two sites.
      expect(modelPresets, hasLength(28));
      expect(ModelPreset.byId('hunyuan')!.capabilities.contextTokens, 256000);
      expect(ModelPreset.byId('minimax')!.capabilities.vision, isTrue);
      expect(
        ModelPreset.byId('opencode-go')!.sessionHeader,
        'x-opencode-session',
      );
      expect(ModelPreset.byId('deepseek')!.sessionHeader, isNull);
      expect(ModelPreset.byId('ollama'), isNull);
      expect(ModelPreset.byId('lmstudio'), isNull);
      expect(ModelPreset.byId('moonshot-cn')!.familyTokens, [
        'kimi',
        'moonshot',
      ]);
      expect(ModelPreset.byId('ark')!.familyTokens, ['doubao']);
      expect(ModelPreset.byId('openrouter')!.familyTokens, isEmpty);
    });

    test(
      'provider kinds follow Mika while the wire stays OpenAI-compatible',
      () {
        expect(
          ModelPreset.byId('anthropic')!.providerKind,
          ProviderKind.anthropic,
        );
        expect(ModelPreset.byId('gemini')!.providerKind, ProviderKind.gemini);
        expect(
          ModelPreset.byId('openai')!.providerKind,
          ProviderKind.openAiResponses,
        );
        expect(
          ModelPreset.byId('deepseek')!.providerKind,
          ProviderKind.openAiCompat,
        );
        // NearSide's client has no Messages / generateContent adapter, and saved
        // OpenAI settings are Chat Completions: every preset keeps that route.
        for (final p in modelPresets) {
          expect(p.protocol, ModelProtocol.chatCompletions, reason: p.id);
        }
      },
    );

    test('forHost suggests a preset for an official address on any path', () {
      expect(
        ModelPreset.forHost('https://api.deepseek.com/v1/chat')?.id,
        'deepseek',
      );
      expect(
        ModelPreset.forHost('https://API.ANTHROPIC.COM/v1/messages')?.id,
        'anthropic',
      );
      expect(ModelPreset.forHost('https://api.groq.com/other')?.id, 'groq');
      expect(
        ModelPreset.forHost('https://api.moonshot.ai/x')?.id,
        'moonshot-global',
      );
      expect(ModelPreset.forHost('https://model.example/v1'), isNull);
      expect(ModelPreset.forHost('http://127.0.0.1:11434/v1'), isNull);
      expect(ModelPreset.forHost('not a url'), isNull);
      expect(ModelPreset.forHost(''), isNull);
    });

    test('forEndpoint resolves presets by exact address', () {
      expect(ModelPreset.forEndpoint('http://127.0.0.1:11434/v1'), isNull);
      expect(
        ModelPreset.forEndpoint('https://api.anthropic.com/v1')?.id,
        'anthropic',
      );
    });

    test('Agnes has a China and an international site', () {
      final cn = ModelPreset.byId('agnes-cn')!;
      final global = ModelPreset.byId('agnes-global')!;
      expect(cn.endpoint, 'https://api.agnes-ai.cn/v1');
      expect(global.endpoint, 'https://apihub.agnes-ai.com/v1');
      expect(cn.international, isFalse);
      expect(global.international, isTrue);
      for (final p in [cn, global]) {
        expect(p.protocol, ModelProtocol.chatCompletions, reason: p.id);
        expect(p.recommendedModels.first, 'agnes-3.0-flash', reason: p.id);
        expect(p.capabilities.reasoning, isTrue, reason: p.id);
        expect(p.capabilities.contextTokens, 512000, reason: p.id);
        expect(p.shortLabel('zh'), 'Agnes', reason: p.id);
        expect(ModelPreset.billingOf(p.id), isNull, reason: p.id);
      }
      expect(
        ModelPreset.forEndpoint(
          'https://api.agnes-ai.cn/v1/chat/completions',
        )?.id,
        'agnes-cn',
      );
      expect(
        ModelPreset.forHost('https://apihub.agnes-ai.com/x')?.id,
        'agnes-global',
      );
      for (final language in ['en', 'zh']) {
        final ids = [for (final p in orderedModelPresets(language)) p.id];
        expect(ids, containsAll(['agnes-cn', 'agnes-global']));
      }
    });

    test('China and international Moonshot sites stay distinct', () {
      expect(
        ModelPreset.byId('moonshot-cn')!.endpoint,
        isNot(ModelPreset.byId('moonshot-global')!.endpoint),
      );
    });
  });

  group('listModels', () {
    late HttpServer server;
    late int status;
    late Object body;
    String? auth, path;
    setUp(() async {
      status = 200;
      body = {};
      auth = path = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        auth = request.headers.value('authorization');
        path = request.uri.path;
        request.response.statusCode = status;
        request.response.write(body is String ? body : jsonEncode(body));
        await request.response.close();
      });
    });
    tearDown(() => server.close(force: true));
    String base() => 'http://127.0.0.1:${server.port}/api/v1';

    test(
      'returns sorted ids, strips the models/ prefix, sends the key',
      () async {
        body = {
          'data': [
            {'id': 'models/gemini-b'},
            {'id': 'a-model'},
            {'id': 'a-model'},
            {'object': 'no id'},
          ],
        };
        final ids = await listModels(endpoint: base(), key: 'sk-test');
        expect(ids, ['a-model', 'gemini-b']);
        expect(auth, 'Bearer sk-test');
        expect(path, '/api/v1/models');
      },
    );

    test('accepts a saved full route as the endpoint', () async {
      body = {'data': []};
      expect(
        await listModels(endpoint: '${base()}/chat/completions', key: 'k'),
        isEmpty,
      );
      expect(path, '/api/v1/models');
    });

    test('maps HTTP failures to status codes', () async {
      for (final code in [401, 404]) {
        status = code;
        await expectLater(
          listModels(endpoint: base(), key: 'k'),
          throwsA(
            isA<ModelRequestFailure>().having(
              (e) => e.code,
              'code',
              'model_http_$code',
            ),
          ),
        );
      }
    });

    test('rejects a malformed body without leaking it', () async {
      body = 'not json';
      await expectLater(
        listModels(endpoint: base(), key: 'k'),
        throwsA(
          isA<AgentFailure>().having(
            (e) => e.code,
            'code',
            'invalid_model_response',
          ),
        ),
      );
      body = {'data': 'nope'};
      await expectLater(
        listModels(endpoint: base(), key: 'k'),
        throwsA(isA<AgentFailure>()),
      );
    });

    test('reports an unreachable host as a request failure', () async {
      final port = server.port;
      await server.close(force: true);
      await expectLater(
        listModels(endpoint: 'http://127.0.0.1:$port/v1', key: 'k'),
        throwsA(
          isA<AgentFailure>().having(
            (e) => e.code,
            'code',
            'model_request_failed',
          ),
        ),
      );
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });

    test(
      'refuses plain http to a non-loopback host and an empty key',
      () async {
        for (final args in [('http://example.com/v1', 'k'), (base(), '')]) {
          await expectLater(
            listModels(endpoint: args.$1, key: args.$2),
            throwsA(
              isA<AgentFailure>().having(
                (e) => e.code,
                'code',
                'invalid_model_settings',
              ),
            ),
          );
        }
      },
    );
  });

  test('billing is named only where a provider sells both', () {
    expect(ModelPreset.billingOf('zhipu-coding'), Billing.plan);
    expect(ModelPreset.billingOf('kimi-coding'), Billing.plan);
    expect(ModelPreset.billingOf('zhipu'), Billing.payAsYouGo);
    expect(ModelPreset.billingOf('qwen'), Billing.payAsYouGo);
    expect(ModelPreset.billingOf('deepseek'), isNull);
    expect(ModelPreset.billingOf(null), isNull);
  });

  test('only a shared-key provider gets a plan check', () {
    final check = ModelPreset.planCheckFor('zhipu-coding')!;
    expect(check.plan.id, 'zhipu-coding');
    expect(check.payAsYouGo.id, 'zhipu');
    expect(ModelPreset.planCheckFor('zhipu')!.plan.id, 'zhipu-coding');
    expect(ModelPreset.planCheckFor('qwen'), isNull);
  });

  test('a plan probe reads as has, has not, or unknown', () {
    expect(planAnswer(const ProbeToolCalled()), PlanAnswer.hasPlan);
    expect(planAnswer(const ProbeNoToolCall()), PlanAnswer.hasPlan);
    expect(
      planAnswer(
        const ProbeFailed(
          ModelRequestFailure(
            'model_http_429',
            status: 429,
            body: '{"error":{"code":"1113","message":"x"}}',
          ),
        ),
      ),
      PlanAnswer.noPlan,
    );
    expect(
      planAnswer(
        const ProbeFailed(
          ModelRequestFailure('model_http_429', status: 429, body: '{}'),
        ),
      ),
      PlanAnswer.unknown,
    );
    expect(
      planAnswer(const ProbeFailed(AgentFailure('network_unavailable'))),
      PlanAnswer.unknown,
    );
  });
}
