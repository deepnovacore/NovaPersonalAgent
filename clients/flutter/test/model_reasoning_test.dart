import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';

void main() {
  group('the thinking level the user chose', () {
    final input = <Map<String, dynamic>>[
      {'role': 'user', 'content': 'hi'},
    ];
    Map<String, dynamic> body(
      String endpoint,
      String model,
      ThinkingLevel level, {
      ModelProtocol protocol = ModelProtocol.chatCompletions,
      bool background = false,
    }) => modelRequestBody(
      ModelConfiguration(
        endpoint: endpoint,
        model: model,
        key: 'synthetic',
        protocol: protocol,
        thinking: level,
      ),
      input,
      [],
      disableThinking: background,
    );
    const thinkingKeys = [
      'thinking',
      'reasoning',
      'reasoning_effort',
      'enable_thinking',
      'chat_template_kwargs',
    ];

    test('auto sends nothing and keeps the default cap', () {
      final b = body('https://example.com/v1', 'm', ThinkingLevel.auto);
      for (final k in thinkingKeys) {
        expect(b.containsKey(k), false, reason: k);
      }
      expect(b['max_tokens'], 12000);
    });

    test('Agnes reads chat_template_kwargs', () {
      const agnes = 'https://apihub.agnes-ai.com/v1';
      final high = body(agnes, 'agnes-3.0-flash', ThinkingLevel.high);
      expect(high['chat_template_kwargs'], {'enable_thinking': true});
      expect(high['max_tokens'], 65536);
      expect(
        body(
          agnes,
          'agnes-3.0-flash',
          ThinkingLevel.off,
        )['chat_template_kwargs'],
        {'enable_thinking': false},
      );
      expect(
        body(
          'https://api.agnes-ai.cn/v1',
          'agnes-3.0-flash',
          ThinkingLevel.medium,
        )['chat_template_kwargs'],
        {'enable_thinking': true},
      );
    });

    test('each provider gets the field it reads', () {
      expect(
        body(
          'https://example.com/v1',
          'm',
          ThinkingLevel.medium,
        )['reasoning_effort'],
        'medium',
      );
      expect(
        body(
          'https://openrouter.ai/api/v1',
          'x/y',
          ThinkingLevel.high,
        )['reasoning'],
        {'effort': 'high'},
      );
      expect(
        body(
          'https://open.bigmodel.cn/api/paas/v4',
          'glm-4.6',
          ThinkingLevel.low,
        )['thinking'],
        {'type': 'enabled'},
      );
      expect(
        body(
          'https://open.bigmodel.cn/api/paas/v4',
          'glm-5.3',
          ThinkingLevel.low,
        )['reasoning_effort'],
        'low',
      );
      final ds = body(
        'https://api.deepseek.com/v1',
        'deepseek-flash',
        ThinkingLevel.off,
      );
      expect(ds['thinking'], {'type': 'disabled'});
      expect(ds.containsKey('reasoning_effort'), false);
      final dsOn = body(
        'https://api.deepseek.com/v1',
        'deepseek-flash',
        ThinkingLevel.high,
      );
      expect(dsOn['thinking'], {'type': 'enabled'});
      expect(dsOn['reasoning_effort'], 'max');
      expect(
        body(
          'https://api.deepseek.com/v1',
          'deepseek-flash',
          ThinkingLevel.low,
        )['reasoning_effort'],
        'low',
      );
      expect(dsOn['max_tokens'], 65536);
      expect(
        body(
          'https://dashscope.aliyuncs.com/compatible-mode/v1',
          'qwen3-max',
          ThinkingLevel.high,
        )['enable_thinking'],
        true,
      );
    });

    test('models that refuse an effort are left alone', () {
      const openai = 'https://api.openai.com/v1';
      expect(
        body(
          openai,
          'gpt-4.1-mini',
          ThinkingLevel.high,
        ).containsKey('reasoning_effort'),
        false,
      );
      expect(
        body(openai, 'gpt-5', ThinkingLevel.low)['reasoning_effort'],
        'low',
      );
      const kimi = 'https://api.moonshot.cn/v1';
      expect(
        body(kimi, 'kimi-k2.6', ThinkingLevel.high).containsKey('thinking'),
        false,
      );
      expect(
        body(kimi, 'kimi-k3', ThinkingLevel.medium)['reasoning_effort'],
        'high',
      );
      expect(
        body(kimi, 'kimi-k3', ThinkingLevel.low)['reasoning_effort'],
        'low',
      );
    });

    test(
      'a thinking turn gets the largest cap its provider is known to take',
      () {
        expect(
          body('https://example.com/v1', 'm', ThinkingLevel.high)['max_tokens'],
          thinkingOutputTokens,
        );
        for (final (endpoint, model) in [
          ('https://open.bigmodel.cn/api/paas/v4', 'glm-5.3'),
          ('https://openrouter.ai/api/v1', 'x/y'),
          ('https://api.moonshot.cn/v1', 'kimi-k3'),
        ]) {
          expect(
            body(endpoint, model, ThinkingLevel.medium)['max_tokens'],
            65536,
            reason: endpoint,
          );
        }
        expect(
          body(
            'https://api.openai.com/v1',
            'gpt-5',
            ThinkingLevel.high,
          )['max_completion_tokens'],
          65536,
        );
        expect(
          body(
            'https://api.openai.com/v1',
            'gpt-4.1',
            ThinkingLevel.high,
          )['max_completion_tokens'],
          thinkingOutputTokens,
        );
      },
    );

    test('Responses carries reasoning.effort without adding a cap', () {
      final b = body(
        'https://api.openai.com/v1',
        'gpt-5',
        ThinkingLevel.high,
        protocol: ModelProtocol.responses,
      );
      expect(b['reasoning'], {'effort': 'high'});
      expect(b.containsKey('max_output_tokens'), false);
      expect(
        body(
          'https://api.openai.com/v1',
          'gpt-5',
          ThinkingLevel.auto,
          protocol: ModelProtocol.responses,
        ).containsKey('reasoning'),
        false,
      );
    });

    test('a background call stays off whatever the user chose', () {
      final b = body(
        'https://apihub.agnes-ai.com/v1',
        'agnes-3.0-flash',
        ThinkingLevel.high,
        background: true,
      );
      expect(b['chat_template_kwargs'], {'enable_thinking': false});
      expect(b['max_tokens'], 12000);
      expect(
        body(
          'https://example.com/v1',
          'm',
          ThinkingLevel.high,
          background: true,
        ).containsKey('reasoning_effort'),
        false,
      );
    });
  });

  test(
    'structured background requests opt into official JSON mode without changing chat',
    () {
      final ds = ModelConfiguration(
        endpoint: 'https://api.deepseek.com/v1',
        model: 'deepseek-flash',
        key: 'synthetic',
      );
      final input = <Map<String, dynamic>>[
        {'role': 'user', 'content': '只返回 JSON 对象'},
      ];
      final body = modelRequestBody(
        ds,
        input,
        [],
        disableThinking: true,
        jsonObject: true,
        includeUsage: true,
      );
      expect(body['response_format'], {'type': 'json_object'});
      expect(body['stream_options'], {'include_usage': true});
      expect(body['thinking'], {'type': 'disabled'});
      expect(body['max_tokens'], 12000);
      expect(
        modelRequestBody(ds, input, []).containsKey('response_format'),
        false,
      );
      expect(
        modelRequestBody(ds, input, []).containsKey('stream_options'),
        false,
      );
      final remote = ModelConfiguration(
        endpoint: 'https://example.com/v1',
        model: 'deepseek-flash',
        key: 'synthetic',
      );
      expect(
        modelRequestBody(
          remote,
          input,
          [],
          disableThinking: true,
          jsonObject: true,
        ).containsKey('response_format'),
        false,
      );
      expect(
        modelRequestBody(
          ds,
          input,
          [],
          jsonObject: true,
        ).containsKey('response_format'),
        false,
      );
    },
  );
  final deepseek = ModelConfiguration(
    endpoint: 'https://api.deepseek.com/v1',
    model: 'deepseek-reasoner',
    key: 'synthetic',
  );
  final qwen = ModelConfiguration(
    endpoint: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    model: 'qwen-flash',
    key: 'synthetic',
  );

  test(
    'chat explicitly enables supported provider thinking and leaves room for code',
    () {
      final body = modelRequestBody(deepseek, [], []);
      expect(body['thinking'], {'type': 'enabled'});
      // Thinking and tool source share the provider's output budget.
      expect(body['max_tokens'], 65536);
      final background = modelRequestBody(
        deepseek,
        [],
        [],
        disableThinking: true,
      );
      expect(background['thinking'], {'type': 'disabled'});
      expect(background['max_tokens'], 12000);
      expect(modelRequestBody(qwen, [], [])['enable_thinking'], true);
      expect(
        modelRequestBody(
          qwen,
          [],
          [],
          disableThinking: true,
        )['enable_thinking'],
        false,
      );
      final remote = ModelConfiguration(
        endpoint: 'https://example.com/v1',
        model: 'qwen-flash',
        key: 'synthetic',
      );
      final generic = modelRequestBody(remote, [], []);
      expect(generic.containsKey('thinking'), false);
      expect(generic.containsKey('enable_thinking'), false);
      expect(generic['max_tokens'], 12000);
    },
  );

  test('other Qwen3 models on DashScope think only in chat', () {
    ModelConfiguration route(
      String model, [
      String host = 'dashscope.aliyuncs.com',
    ]) => ModelConfiguration(
      endpoint: 'https://$host/compatible-mode/v1',
      model: model,
      key: 'synthetic',
    );
    Object? background(ModelConfiguration c) =>
        modelRequestBody(c, [], [], disableThinking: true)['enable_thinking'];
    expect(background(route('qwen3.7-plus')), false);
    expect(
      background(route('qwen3.7-plus', 'dashscope-intl.aliyuncs.com')),
      false,
    );
    // Chat keeps the provider's default.
    expect(
      modelRequestBody(
        route('qwen3.7-plus'),
        [],
        [],
      ).containsKey('enable_thinking'),
      false,
    );
    // Fixed modes and other hosts are left alone.
    expect(background(route('qwen3-235b-a22b-thinking-2507')), isNull);
    expect(background(route('qwen3-coder-instruct')), isNull);
    expect(background(route('qwen3.7-plus', 'example.com')), isNull);
  });

  test('background calls turn thinking off the way each provider takes it', () {
    Map<String, dynamic> off(String endpoint, String model) {
      final config = ModelConfiguration(
        endpoint: endpoint,
        model: model,
        key: 'synthetic',
      );
      final chat = modelRequestBody(config, [], []);
      final background = modelRequestBody(
        config,
        [],
        [],
        disableThinking: true,
      );
      // Chat is never changed.
      expect(
        chat.keys.where(
          (k) => [
            'thinking',
            'enable_thinking',
            'reasoning',
            'reasoning_effort',
          ].contains(k),
        ),
        isEmpty,
        reason: model,
      );
      return {
        for (final k in [
          'thinking',
          'enable_thinking',
          'reasoning',
          'reasoning_effort',
        ])
          if (background.containsKey(k)) k: background[k],
      };
    }

    const disabled = {
      'thinking': {'type': 'disabled'},
    };
    const zhipu = 'https://open.bigmodel.cn/api/paas/v4';
    expect(off(zhipu, 'glm-4.5-air'), disabled);
    expect(
      off('https://open.bigmodel.cn/api/coding/paas/v4', 'glm-5'),
      disabled,
    );
    expect(off('https://api.z.ai/api/coding/paas/v4', 'glm-4.6'), disabled);
    expect(off(zhipu, 'glm-5.2'), disabled);
    expect(off(zhipu, 'glm-4-flash'), isEmpty);
    // GLM-5.3 and later always think: a disable is refused, a low effort taken.
    const low = {'reasoning_effort': 'low'};
    expect(off(zhipu, 'glm-5.3'), low);
    expect(off(zhipu, 'glm-5.3-flashx'), low);
    expect(off(zhipu, 'glm-5.4'), low);
    expect(off('https://api.z.ai/api/coding/paas/v4', 'glm-5.10'), low);
    const ark = 'https://ark.cn-beijing.volces.com/api/v3';
    expect(off(ark, 'doubao-seed-2-0-lite-260428'), disabled);
    expect(
      off(
        'https://ark.cn-beijing.volces.com/api/coding/v3',
        'doubao-seed-code',
      ),
      disabled,
    );
    expect(off(ark, 'doubao-1-5-pro-32k-250115'), isEmpty);
    expect(off(ark, 'doubao-seed-character-260628'), isEmpty);
    expect(off('https://api.moonshot.cn/v1', 'kimi-k2.6'), disabled);
    expect(off('https://api.moonshot.ai/v1', 'kimi-k2.5'), disabled);
    expect(off('https://api.moonshot.cn/v1', 'kimi-k2-turbo-preview'), isEmpty);
    // K3 takes an effort of none; the code models refuse a disable.
    expect(off('https://api.moonshot.cn/v1', 'kimi-k3'), {
      'reasoning_effort': 'none',
    });
    expect(off('https://api.moonshot.cn/v1', 'kimi-k3.1-pro-highspeed'), {
      'reasoning_effort': 'none',
    });
    expect(off('https://api.moonshot.cn/v1', 'kimi-k2.7-code'), low);
    const gemini = 'https://generativelanguage.googleapis.com/v1beta/openai';
    expect(off(gemini, 'gemini-2.5-flash'), {'reasoning_effort': 'none'});
    expect(off(gemini, 'gemini-2.5-flash-lite'), {'reasoning_effort': 'none'});
    expect(off(gemini, 'gemini-2.5-pro'), {'reasoning_effort': 'minimal'});
    expect(off(gemini, 'gemini-3.5-flash'), {'reasoning_effort': 'minimal'});
    // Gemini 4 refuses MINIMAL; low is the floor.
    expect(off(gemini, 'gemini-4-hydrogen'), {'reasoning_effort': 'low'});
    expect(off('https://openrouter.ai/api/v1', 'z-ai/glm-4.6'), {
      'reasoning': {'effort': 'low'},
    });
    const silicon = 'https://api.siliconflow.cn/v1';
    expect(off(silicon, 'Qwen/Qwen3-32B'), {'enable_thinking': false});
    expect(off(silicon, 'Pro/zai-org/GLM-4.7'), {'enable_thinking': false});
    expect(off(silicon, 'deepseek-ai/DeepSeek-V3.2'), {
      'enable_thinking': false,
    });
    expect(off(silicon, 'zai-org/GLM-4.5-Air'), {'enable_thinking': false});
    expect(off(silicon, 'Pro/moonshotai/Kimi-K2.6'), {
      'enable_thinking': false,
    });
    expect(off(silicon, 'Qwen/Qwen3.8-27B'), {'enable_thinking': false});
    expect(off(silicon, 'Qwen/Qwen3-235B-A22B-Instruct-2507'), isEmpty);
    expect(off(silicon, 'zai-org/GLM-5.3-Flash'), isEmpty);
    expect(off(silicon, 'moonshotai/Kimi-K2.7-Code'), isEmpty);
    // MiniMax has no switch and refuses a disable; others are left as they were.
    expect(off('https://api.minimax.cn/v1', 'MiniMax-M4'), isEmpty);
    expect(off('https://api.openai.com/v1', 'gpt-4.1-mini'), isEmpty);
    expect(off('https://example.com/v1', 'glm-4.5'), isEmpty);
  });

  test('DeepSeek replays stored reasoning and fills the legacy empty field', () {
    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': 'system'},
      {
        'role': 'assistant',
        'content': '第一轮',
        'reasoning_content': '先思考',
        'reasoning': 'internal duplicate',
        '_nova_response_items': [
          {'type': 'reasoning'},
        ],
      },
      {'role': 'assistant', 'content': '旧轮次'},
      {'role': 'user', 'content': '继续'},
    ];
    final body = modelRequestBody(deepseek, messages, []);
    final history = body['messages'] as List;
    final replayed = history[1] as Map;
    expect(replayed['content'], '第一轮');
    expect(replayed['reasoning_content'], '先思考');
    expect(replayed.containsKey('reasoning'), false);
    expect(replayed.containsKey('_nova_response_items'), false);
    // Legacy assistant turns predate visible thinking; DeepSeek expects the field.
    expect((history[2] as Map)['reasoning_content'], '');
    // Building the wire history never mutates the stored turn.
    expect(messages[1]['reasoning_content'], '先思考');
  });

  test('non-DeepSeek hosts strip provider-private reasoning from the wire', () {
    final body = modelRequestBody(qwen, [
      {
        'role': 'assistant',
        'content': '答案',
        'reasoning_content': '不应上送',
        'reasoning': 'internal duplicate',
        '_nova_response_items': [
          {'type': 'reasoning'},
        ],
      },
      {'role': 'user', 'content': '继续'},
    ], []);
    final history = body['messages'] as List;
    final assistant = history[0] as Map;
    expect(assistant['content'], '答案');
    expect(assistant.containsKey('reasoning_content'), false);
    expect(assistant.containsKey('reasoning'), false);
    expect(assistant.containsKey('_nova_response_items'), false);
    expect((history[1] as Map)['content'], '继续');
  });

  test(
    'Chat Completions SSE normalizes reasoning_content and reasoning deltas',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        await request.drain<void>();
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        for (final event in [
          {
            'choices': [
              {
                'delta': {'reasoning_content': '先想'},
              },
            ],
          },
          {
            'choices': [
              {
                'delta': {'reasoning': '再想'},
              },
            ],
          },
          {
            'choices': [
              {
                'delta': {'content': '答案'},
              },
            ],
          },
          {
            'choices': [
              {
                'delta': {'reasoning_content': '更多', 'content': '了'},
              },
            ],
          },
        ]) {
          // HttpResponse defaults to latin1; encode the SSE bytes explicitly.
          request.response.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
        }
        request.response.add(utf8.encode('data: [DONE]\n\n'));
        await request.response.close();
      });
      final config = ModelConfiguration(
        endpoint: 'http://127.0.0.1:${server.port}',
        model: 'm',
        key: 'synthetic',
      );
      final chunks = await ModelClient().stream(config, []).toList();
      expect(chunks, hasLength(4));
      expect(chunks[0]['reasoning'], '先想');
      expect(chunks[1]['reasoning'], '再想');
      expect(chunks[2]['content'], '答案');
      expect(chunks[3]['reasoning'], '更多');
      expect(chunks[3]['content'], '了');
    },
  );

  test('reasoning bytes count against maxOutputBytes', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await request.drain<void>();
      request.response.headers.contentType = ContentType(
        'text',
        'event-stream',
      );
      final event = jsonEncode({
        'choices': [
          {
            'delta': {'reasoning_content': 'x' * 600},
          },
        ],
      });
      request.response.add(utf8.encode('data: $event\n\n'));
      request.response.add(utf8.encode('data: [DONE]\n\n'));
      await request.response.close();
    });
    final config = ModelConfiguration(
      endpoint: 'http://127.0.0.1:${server.port}',
      model: 'm',
      key: 'synthetic',
    );
    await expectLater(
      ModelClient(maxOutputBytes: 500).stream(config, []).toList(),
      throwsA(
        isA<AgentFailure>().having(
          (e) => e.code,
          'code',
          'model_response_too_large',
        ),
      ),
    );
  });

  test('Responses surfaces reasoning summaries but never fabricates them', () {
    final stream = ResponsesStream();
    // Encrypted-only reasoning has no human-readable summary.
    final encrypted = stream.add({
      'type': 'response.output_item.done',
      'item': {
        'type': 'reasoning',
        'id': 'r1',
        'encrypted_content': 'opaque',
        'summary': [],
      },
    });
    expect(encrypted.isEmpty, true);
    expect(encrypted.containsKey('reasoning'), false);
    final summarized = stream.add({
      'type': 'response.output_item.done',
      'item': {
        'type': 'reasoning',
        'id': 'r2',
        'summary': [
          {'type': 'summary_text', 'text': 'First thought'},
          {'type': 'summary_text', 'text': 'Second thought'},
        ],
      },
    });
    expect(summarized['reasoning'], 'First thought\nSecond thought');
    expect(stream.items, hasLength(2));
    // Replay of exact output items is unchanged.
    final completed = stream.add({
      'type': 'response.completed',
      'response': {'status': 'completed'},
    });
    expect(completed['_nova_response_items'], hasLength(2));
    expect(stream.finished, true);
  });
}
