// 12-10 on the iPhone: with Amap, DiDi and alarms loaded in earlier turns,
// reading the Tencent Docs skill made the next experience request offer 65
// tools, and the gateway (deploy/novacore-beta/text.mjs) answers more than
// 64 with 400 invalid_request. Twice in a row, nothing the user could do.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/skills.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'agent_host_capabilities_test.dart'
    show SelectableSettings, authorConfiguration;

class _Tools implements ExternalToolSource {
  _Tools(this.names);
  final List<String> names;
  @override
  List<ToolDefinition> get definitions => [
    for (final n in names)
      ToolDefinition(n, 'read', false, {
        'type': 'object',
        'properties': <String, dynamic>{},
        'required': <String>[],
      }, description: n),
  ];
  @override
  Future<Map<String, dynamic>> execute(
    String n,
    Map<String, dynamic> a,
  ) async => {'ok': true};
}

/// The experience gateway: more than 64 tools is a 400, as text.mjs does.
class _Gateway extends ModelClient {
  _Gateway(this.calls);
  final List<(String, Map<String, dynamic>)> calls;
  final offered = <List<String>>[];
  var _round = 0;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    offered.add([for (final t in tools) t['function']['name'] as String]);
    if (tools.length > 64) {
      throw ModelRequestFailure(
        'invalid_request',
        status: 400,
        body: '{"error":{"code":"invalid_request"}}',
      );
    }
    final round = _round++;
    if (round < calls.length) {
      yield {
        'tool_calls': [
          {
            'index': 0,
            'id': 'call-${offered.length}',
            'function': {
              'name': calls[round].$1,
              'arguments': jsonEncode(calls[round].$2),
            },
          },
        ],
      };
    } else {
      yield {'content': 'Done'};
    }
  }
}

List<Map<String, dynamic>> _loaded(String skill, String id) => [
  {
    'role': 'assistant',
    'content': '',
    'tool_calls': [
      {
        'id': id,
        'type': 'function',
        'function': {'name': 'skill_read', 'arguments': '{"name":"$skill"}'},
      },
    ],
  },
  {
    'role': 'tool',
    'tool_call_id': id,
    'tool_name': 'skill_read',
    'content': jsonEncode({
      'status': 'completed',
      'data': {'name': skill, 'instructions': 'x'},
    }),
  },
];

void main() {
  test('an experience request sheds the longest unused earlier skills to '
      'stay within 64 tools, and skill_read brings one back', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    for (final m in [
      {'role': 'user', 'content': 'Route home'},
      ..._loaded('map', 'a'),
      {'role': 'assistant', 'content': 'Here'},
      {'role': 'user', 'content': 'A taxi'},
      ..._loaded('mcp-didi', 'b'),
      {'role': 'assistant', 'content': 'Here'},
    ]) {
      await store.append(id, m);
    }
    final journal = ToolJournal(MemoryPersistence());
    await journal.open();
    final registry = ToolRegistry(
      snapshot: () => {},
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      automaticExecution: true,
      external: [
        _Tools([
          for (var i = 0; i < 25; i++) 'mcp.amap.t$i',
          for (var i = 0; i < 20; i++) 'mcp.didi.t$i',
          for (var i = 0; i < 20; i++) 'mcp.qqdocs.t$i',
        ]),
      ],
      skills: SkillCatalog(),
    );
    final model = _Gateway([
      ('skill_read', {'name': 'mcp-qqdocs'}),
      ('mcp_amap_t0', {}),
      ('skill_read', {'name': 'map'}),
      ('mcp_amap_t0', {}),
    ]);
    final host = AgentCoreHost(
      store: store,
      settings: SelectableSettings(),
      experienceModel: authorConfiguration,
      clientFactory: () => model,
      tools: ToolRunner(journal: journal, registry: registry),
    );
    addTearDown(host.dispose);

    await host.send(id, '能读到我的腾讯文档吗', approve: (_) async => true);
    expect(host.error, isNull);
    for (final offered in model.offered) {
      expect(offered.length, lessThanOrEqualTo(experienceToolLimit));
    }
    // After the read: Tencent Docs is offered, Amap (the oldest) is put
    // away, DiDi (more recent) stays.
    expect(model.offered[1], contains('mcp_qqdocs_t0'));
    expect(model.offered[1], contains('mcp_didi_t0'));
    expect(model.offered[1], isNot(contains('mcp_amap_t0')));
    // Calling a put-away tool says to read its skill again, and the read
    // brings it back in place of DiDi.
    final rejected = jsonDecode(
      ((store.conversation(id)['messages'] as List).lastWhere(
                (m) => m['tool_call_id'] == 'call-2',
              )
              as Map)['content']
          as String,
    );
    expect(rejected['message'], contains('skill_read'));
    expect(model.offered[3], contains('mcp_amap_t0'));
    expect(model.offered[3], contains('mcp_qqdocs_t0'));
    expect(model.offered[3], isNot(contains('mcp_didi_t0')));
  });

  test('experienceShedSkills sheds this turn\'s oldest skills when one turn '
      'loads too many, keeping the newest', () {
    const counts = {'map': 25, 'didi': 20, 'qqdocs': 20};
    int offered(Set<String> s) => s.fold(0, (n, id) => n + counts[id]!);
    final loaded = {'map', 'didi', 'qqdocs'};
    // All three loaded in this turn: 65 tools, one over.
    expect(experienceShedSkills(loaded, const {}, offered), {'map'});
    // Earlier skills still go first.
    expect(experienceShedSkills(loaded, {'didi'}, offered), {'didi'});
    // Under the limit: nothing is shed.
    expect(
      experienceShedSkills({'didi', 'qqdocs'}, const {}, offered),
      isEmpty,
    );
  });

  test('loadedSkills lists the most recently read skill last', () {
    expect(
      loadedSkills([
        ..._loaded('map', 'a'),
        ..._loaded('mcp-didi', 'b'),
        ..._loaded('map', 'c'),
      ]).toList(),
      ['mcp-didi', 'map'],
    );
  });
}
