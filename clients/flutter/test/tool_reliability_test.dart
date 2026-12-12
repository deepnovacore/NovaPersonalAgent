import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/apple_tools.dart';
import 'package:nova_mobile/agent_core/system_prompt.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/skills.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

/// One scripted round: a tool call, a reasoning-only round (empty text) or
/// a text reply.
sealed class _Step {}

class _Call extends _Step {
  _Call(this.name, [this.args = const {}]);
  final String name;
  final Map<String, dynamic> args;
}

class _Text extends _Step {
  _Text(this.text);
  final String text;
}

class _Model extends ModelClient {
  _Model(this.steps);
  final List<_Step> steps;
  final offered = <List<String>>[];
  final requests = <List<Map<String, dynamic>>>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    final round = offered.length;
    offered.add([for (final t in tools) t['function']['name'] as String]);
    requests.add(messages);
    final step = round < steps.length ? steps[round] : _Text('Done');
    switch (step) {
      case _Call(:final name, :final args):
        yield {
          'tool_calls': [
            {
              'index': 0,
              'id': 'call-$round',
              'function': {'name': name, 'arguments': jsonEncode(args)},
            },
          ],
        };
      case _Text(:final text) when text.isEmpty:
        yield {'reasoning': 'The skill says how to set it.'};
      case _Text(:final text):
        yield {'content': text};
    }
  }
}

ToolRegistry _registry() => ToolRegistry(
  snapshot: () => {
    'todos': <dynamic>[],
    'ideas': <dynamic>[],
    'goals': <dynamic>[],
  },
  mutate: (_, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  automaticExecution: true,
  browser: (tool, args, _, _) async => {'page': 'ok'},
  skills: SkillCatalog(),
);

Future<(AgentCoreHost, ConversationStore, String)> _host(
  _Model model, [
  ToolRegistry? registry,
]) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  final journal = ToolJournal(MemoryPersistence());
  await journal.open();
  final host = AgentCoreHost(
    store: store,
    settings: FixtureSettings(),
    clientFactory: () => model,
    tools: ToolRunner(journal: journal, registry: registry ?? _registry()),
  );
  addTearDown(host.dispose);
  return (host, store, id);
}

Map<String, dynamic> _result(ConversationStore store, String id, String call) =>
    jsonDecode(
          ((store.conversation(id)['messages'] as List).lastWhere(
                    (m) => m['tool_call_id'] == call,
                  )
                  as Map)['content']
              as String,
        )
        as Map<String, dynamic>;

String _lastReply(ConversationStore store, String id) =>
    ((store.conversation(id)['messages'] as List).last as Map)['content']
        as String;

void main() {
  group('empty reply after skill_read only', () {
    test('retries with the tools the skill unlocked', () async {
      final model = _Model([
        _Call('skill_read', {'name': 'browser'}),
        _Text(''),
        _Call('browser_navigate', {'url': 'https://example.com'}),
        _Text('Opened it.'),
      ]);
      final (host, store, id) = await _host(model);
      await host.send(id, 'Open example.com', approve: (_) async => true);
      expect(host.error, isNull);
      // The follow-up after the empty round still offers the skill's tools.
      expect(model.offered[2], contains('browser_navigate'));
      final nudge = model.requests[2]
          .where((m) => m['role'] == 'system')
          .map((m) => m['content'] as String)
          .join('\n');
      expect(nudge, contains('Nothing has been done yet'));
      expect(_lastReply(store, id), 'Opened it.');
    });

    test('a second empty reply fails rather than answering blind', () async {
      final model = _Model([
        _Call('skill_read', {'name': 'browser'}),
        _Text(''),
        _Text(''),
      ]);
      final (host, _, id) = await _host(model);
      await host.send(id, 'Open example.com', approve: (_) async => true);
      expect(host.error, 'empty_response');
      expect(model.offered, hasLength(3));
      expect(model.offered.every((o) => o.isNotEmpty), isTrue);
    });
  });

  group('alarm or reminder claimed without a tool', () {
    test('gets one round with tools, then an honest reply', () async {
      final model = _Model([
        _Call('skill_read', {'name': 'browser'}),
        _Text('已为你设置好明天 8 点的闹钟，请在屏幕上确认即可生效。'),
        _Text('好的，已经帮你设好明天8点的闹钟啦。'),
      ]);
      final (host, store, id) = await _host(model);
      await host.send(id, '帮我设明天8点闹钟', approve: (_) async => true);
      expect(host.error, isNull);
      expect(model.offered, hasLength(3));
      expect(model.offered[2], isNotEmpty);
      expect(
        model.requests[2].map((m) => m['content']),
        contains(unbackedScheduleNote),
      );
      expect(_lastReply(store, id), unbackedScheduleReply('zh'));
      // The false claims never reached the transcript.
      final texts = (store.conversation(id)['messages'] as List)
          .map((m) => '${(m as Map)['content']}')
          .join();
      expect(texts, isNot(contains('请在屏幕上确认')));
    });

    test('the retry may still do it or explain', () async {
      final model = _Model([_Text('已为你设置好提醒。'), _Text('这次没能设置，因为提醒事项还没授权。')]);
      final (host, store, id) = await _host(model);
      await host.send(id, '提醒我明天吃午饭', approve: (_) async => true);
      expect(_lastReply(store, id), '这次没能设置，因为提醒事项还没授权。');
    });

    test('a question about an earlier alarm is left alone', () async {
      final model = _Model([_Text('已经设置好了，明天 8 点会响。')]);
      final (host, store, id) = await _host(model);
      await host.send(id, '我的闹钟设好了吗？', approve: (_) async => true);
      expect(model.offered, hasLength(1));
      expect(_lastReply(store, id), '已经设置好了，明天 8 点会响。');
    });

    test('asksForSchedule', () {
      expect(asksForSchedule('帮我设明天8点闹钟'), isTrue);
      expect(asksForSchedule('能帮我设个8点的闹钟吗？'), isTrue);
      expect(asksForSchedule('Can you set an alarm for 8?'), isTrue);
      expect(asksForSchedule('我的闹钟设好了吗？'), isFalse);
      expect(asksForSchedule('今天天气怎么样'), isFalse);
    });

    test('a read that shows it set backs the claim', () {
      expect(claimsUnbackedSchedule('你的闹钟已经设好了', {'alarms_list'}), isFalse);
      expect(claimsUnbackedSchedule('提醒已经设好了', {'reminders_list'}), isFalse);
    });

    test('the corrective note goes once a write completed', () async {
      final model = _Model([
        _Text('已为你设置好闹钟。'),
        _Call('life_create', {'kind': 'todo', 'title': '起床'}),
        _Text('好了。'),
      ]);
      final (host, _, id) = await _host(model);
      await host.send(id, '帮我设个闹钟', approve: (_) async => true);
      expect(
        model.requests[1].map((m) => m['content']),
        contains(unbackedScheduleNote),
      );
      expect(
        model.requests[2].map((m) => m['content']),
        isNot(contains(unbackedScheduleNote)),
      );
    });

    test('claimsUnbackedSchedule', () {
      expect(claimsUnbackedSchedule('已为你设置好明天8点的闹钟', {}), isTrue);
      expect(claimsUnbackedSchedule('提醒已添加好。', {}), isTrue);
      expect(claimsUnbackedSchedule("I've set an alarm for 8.", {}), isTrue);
      expect(claimsUnbackedSchedule('Your reminder is set.', {}), isTrue);
      // Backed by a completed write.
      expect(claimsUnbackedSchedule('已为你设置好闹钟', {'alarms_create'}), isFalse);
      expect(claimsUnbackedSchedule('提醒已添加好。', {'reminders_save'}), isFalse);
      // An unrelated completed tool does not back it.
      expect(
        claimsUnbackedSchedule('已为你设置好闹钟', {'skill_read', 'web_search'}),
        isTrue,
      );
      // Questions and refusals are not claims.
      expect(claimsUnbackedSchedule('要我帮你设好 8 点的闹钟吗？', {}), isFalse);
      expect(claimsUnbackedSchedule('闹钟没有设置成功，快捷指令未安装。', {}), isFalse);
      expect(claimsUnbackedSchedule("I couldn't set the alarm.", {}), isFalse);
      // Not about an alarm or reminder.
      expect(claimsUnbackedSchedule('已为你设置好主题颜色', {}), isFalse);
    });
  });

  group('alarms', () {
    ToolRegistry alarms(Map<String, dynamic> reply) => ToolRegistry(
      snapshot: () => {},
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      automaticExecution: true,
      appleAlarms: (tool, args) async => reply,
      connectors: () => {'alarms': true},
      skills: SkillCatalog(),
    );

    for (final (label, reply) in [
      ('a failed create', {'available': true, 'status': 'failed'}),
      ('a missing shortcut', {'available': true, 'status': 'needs_shortcut'}),
      (
        'a connector off',
        {'available': false, 'reason': 'alarms_not_connected'},
      ),
    ]) {
      test('$label is a failed call, not completed', () async {
        final model = _Model([
          _Call('skill_read', {'name': 'alarms'}),
          _Call('alarms_create', {
            'operation_id': 'op-12345678',
            'title': '起床',
            'fire_date': '2026-12-11T08:00:00+08:00',
          }),
          _Text('没能设置闹钟。'),
        ]);
        final (host, store, id) = await _host(model, alarms(reply));
        await host.send(id, '帮我设明天8点闹钟', approve: (_) async => true);
        expect(_result(store, id, 'call-1')['status'], 'failed');
        expect(host.error, 'tool_failed');
      });
    }
  });

  group('reminders on the iPhone', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    (ToolRegistry, List<Map<String, dynamic>>, List<Map<String, dynamic>>)
    registry() {
      final written = <Map<String, dynamic>>[],
          mutated = <Map<String, dynamic>>[];
      return (
        ToolRegistry(
          snapshot: () => {
            'todos': <dynamic>[],
            'ideas': <dynamic>[],
            'goals': <dynamic>[],
          },
          mutate: (input, {required operationId}) async {
            mutated.add(input);
            return {'id': 't1'};
          },
          hasConflict: () => false,
          fetch: (_) async => {},
          automaticExecution: true,
          writeNative: (input) async {
            written.add(input);
            return {
              'status': 'completed',
              'reminder': {'id': 'r1', 'title': '吃午饭', 'verified': true},
            };
          },
        ),
        written,
        mutated,
      );
    }

    Future<Map<String, dynamic>> run(
      ToolRegistry reg,
      String name,
      Map<String, dynamic> args,
    ) async => Map<String, dynamic>.from(
      await reg.execute(reg.resolve(name, args), args, 'op-$name'),
    );

    test('a timed todo is refused; reminders_save writes Reminders', () async {
      final (reg, written, mutated) = registry();
      final refused = await run(reg, 'life_create', {
        'kind': 'todo',
        'title': '吃午饭',
        'remind_at': '2026-12-11T12:00:00+08:00',
      });
      expect(refused['status'], 'failed');
      expect(refused['reason'], 'reminders_app_only');
      expect(mutated, isEmpty);
      final saved = await run(reg, 'reminders_save', {
        'op': 'create',
        'title': '吃午饭',
        'due': '2026-12-11T12:00:00+08:00',
      });
      expect(saved['status'], 'completed');
      expect(written.single['scope'], 'reminders');
      // A plain todo still saves.
      await run(reg, 'life_create', {'kind': 'todo', 'title': '买牛奶'});
      expect(mutated.single['title'], '买牛奶');
    });

    test('a refused timed todo stops the turn as failed', () async {
      final (reg, _, mutated) = registry();
      final model = _Model([
        _Call('life_create', {
          'kind': 'todo',
          'title': '吃午饭',
          'remind_at': '2026-12-11T12:00:00+08:00',
        }),
        _Text('这次没有设置成功。'),
      ]);
      final (host, store, id) = await _host(model, reg);
      await host.send(id, '提醒我明天吃午饭', approve: (_) async => true);
      expect(_result(store, id, 'call-0')['status'], 'failed');
      expect(mutated, isEmpty);
    });

    test('the descriptions send reminders to the Reminders app', () {
      final (reg, _, _) = registry();
      String described(String name) =>
          reg.definitions
                  .firstWhere((d) => d.wireName == name)
                  .wire['function']['description']
              as String;
      expect(described('reminders_save'), contains('never as a NearSide todo'));
      expect(
        described('reminders_save'),
        contains('permission_required_in_settings'),
      );
      expect(described('life_create'), contains('reminders_save'));
      expect(
        described('life_create'),
        isNot(contains('is a todo with remind_at')),
      );
    });
  });

  group('location', () {
    test('maps_search asks location_now for "nearby", not the user', () {
      final search = appleToolDescriptions['maps.search']!;
      expect(search, contains('location_now'));
      expect(search, isNot(contains('does not know where the user is')));
      expect(mapSkillBody, contains('location_now'));
    });
  });

  group('connected skill without tools', () {
    test(
      'skill_read says connected but tools missing, not "connect it"',
      () async {
        final reg = ToolRegistry(
          snapshot: () => {},
          mutate: (_, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          automaticExecution: true,
          connectors: () => {'qqdocs': true},
          skills: SkillCatalog(),
        );
        final tool = reg.resolve('skill_read', {'name': 'mcp-qqdocs'});
        final data = await reg.execute(tool, {'name': 'mcp-qqdocs'}, 'op-1');
        expect(data['reason'], skillToolsUnavailable);
        expect(data['message'], contains('is connected'));
        expect(
          loadedSkills([
            {
              'role': 'assistant',
              'tool_calls': [
                {
                  'id': 'a',
                  'function': {
                    'name': 'skill_read',
                    'arguments': '{"name":"mcp-qqdocs"}',
                  },
                },
              ],
            },
            {
              'role': 'tool',
              'tool_call_id': 'a',
              'tool_name': 'skill_read',
              'content': jsonEncode({'status': 'completed', 'data': data}),
            },
          ]),
          isEmpty,
        );
      },
    );

    test('a personal read pauses remote tools and says so', () {
      expect(fencedToolsNote, contains('Never say it is not connected'));
    });
  });
}
