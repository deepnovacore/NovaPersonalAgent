import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

/// Round 0 calls life_list; the following rounds answer with [replies] in
/// order, where an empty string is a round that only reasoned.
class _Model extends ModelClient {
  _Model(this.replies);
  final List<String> replies;
  final offered = <List<String>>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    final round = offered.length;
    offered.add([for (final t in tools) t['function']['name'] as String]);
    if (round == 0) {
      yield {
        'tool_calls': [
          {
            'index': 0,
            'id': 'call-0',
            'function': {
              'name': 'life_list',
              'arguments': jsonEncode({'kind': 'todo'}),
            },
          },
        ],
      };
      return;
    }
    final text = replies[round - 1];
    if (text.startsWith('call+')) {
      // A text-only round that still emits a call beside its answer.
      yield {
        'content': text.substring(5),
        'tool_calls': [
          {
            'index': 0,
            'id': 'call-$round',
            'function': {'name': 'life_list', 'arguments': '{}'},
          },
        ],
      };
    } else if (text.isEmpty) {
      yield {'reasoning': 'The file says alpha, beta, gamma.'};
    } else {
      yield {'content': text};
    }
  }
}

Future<(AgentCoreHost, ConversationStore, String)> _host(_Model model) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  final journal = ToolJournal(MemoryPersistence());
  await journal.open();
  final host = AgentCoreHost(
    store: store,
    settings: FixtureSettings(),
    clientFactory: () => model,
    tools: ToolRunner(
      journal: journal,
      registry: ToolRegistry(
        snapshot: () => {
          'todos': <dynamic>[],
          'ideas': <dynamic>[],
          'goals': <dynamic>[],
        },
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        automaticExecution: true,
      ),
    ),
  );
  addTearDown(host.dispose);
  return (host, store, id);
}

void main() {
  test('an empty reply after tools gets one text-only follow-up', () async {
    final model = _Model(['', 'alpha, beta, gamma']);
    final (host, store, id) = await _host(model);
    await host.send(id, 'List my todos', approve: (_) async => true);
    expect(host.error, isNull);
    expect(model.offered, hasLength(3));
    expect(model.offered.last, isEmpty);
    final last = (store.conversation(id)['messages'] as List).last as Map;
    expect(last['role'], 'assistant');
    expect(last['content'], 'alpha, beta, gamma');
  });

  test('a second empty reply still fails as empty_response', () async {
    final model = _Model(['', '']);
    final (host, _, id) = await _host(model);
    await host.send(id, 'List my todos', approve: (_) async => true);
    expect(host.error, 'empty_response');
    expect(model.offered, hasLength(3));
  });

  test('a call emitted in the follow-up is dropped, the answer kept', () async {
    final model = _Model(['', 'call+alpha, beta, gamma']);
    final (host, store, id) = await _host(model);
    await host.send(id, 'List my todos', approve: (_) async => true);
    expect(host.error, isNull);
    expect(model.offered, hasLength(3));
    final last = (store.conversation(id)['messages'] as List).last as Map;
    expect(last['content'], 'alpha, beta, gamma');
    expect(last['tool_calls'], isNull);
  });
}
