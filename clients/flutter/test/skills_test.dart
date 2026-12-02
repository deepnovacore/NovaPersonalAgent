import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/skill_store.dart';
import 'package:nova_mobile/agent_core/skills.dart';
import 'package:nova_mobile/agent_core/system_prompt.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

/// Plays the model: each round makes the next scripted call, then replies.
class _Model extends ModelClient {
  _Model(this.calls);
  final List<(String, Map<String, dynamic>)> calls;
  var _round = 0;
  final offered = <List<String>>[];
  final systems = <String>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    offered.add([for (final t in tools) t['function']['name'] as String]);
    systems.add(messages.first['content'] as String);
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

class _Source implements ExternalToolSource {
  @override
  List<ToolDefinition> get definitions => [
    const ToolDefinition('github.search', 'read', false, {
      'type': 'object',
      'properties': {
        'q': {'type': 'string'},
      },
      'required': <String>[],
    }, description: 'search'),
    const ToolDefinition('mcp.amap.route', 'read', false, {
      'type': 'object',
      'properties': {},
      'required': <String>[],
    }, description: 'route'),
  ];
  @override
  Future<Map<String, dynamic>> execute(
    String name,
    Map<String, dynamic> a,
  ) async => {'ok': true};
}

ToolRegistry _registry({
  SkillCatalog? skills,
  Set<String>? allowedNames,
  AgentWorkspace? workspace,
}) => ToolRegistry(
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
  readProfile: (_, _) async => {'entries': <dynamic>[]},
  workspace: workspace,
  external: [_Source()],
  skills: skills,
  allowedNames: allowedNames,
);

Future<(AgentCoreHost, ConversationStore, String)> _host(
  _Model model,
  ToolRegistry registry,
) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  final journal = ToolJournal(MemoryPersistence());
  await journal.open();
  final host = AgentCoreHost(
    store: store,
    settings: FixtureSettings(),
    clientFactory: () => model,
    tools: ToolRunner(journal: journal, registry: registry),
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

void main() {
  test('skill tools wait until skill_read loads them', () async {
    final model = _Model([
      ('skill_read', {'name': 'browser'}),
      ('browser_navigate', {'url': 'https://example.com'}),
    ]);
    final (host, store, id) = await _host(
      model,
      _registry(skills: SkillCatalog()),
    );
    await host.send(id, 'Book it', approve: (_) async => true);
    expect(host.error, isNull);
    expect(model.offered[0], contains('skill_read'));
    expect(model.offered[0], contains('web_search'));
    expect(model.offered[0].where((n) => n.startsWith('browser_')), isEmpty);
    expect(model.offered[0], isNot(contains('github_search')));
    expect(model.offered[1], contains('browser_navigate'));
    final read = _result(store, id, 'call-1');
    expect(read['status'], 'completed');
    expect(read['data']['tools_from_next_step'], contains('browser_navigate'));
    expect(_result(store, id, 'call-2')['status'], 'completed');
    // The catalog is in the prompt; the browser guidance came in the result.
    expect(model.systems[0], contains('- browser: '));
    expect(model.systems[0], contains('- mcp-amap: '));
    expect(model.systems[0], isNot(contains('mcp_ are remote lookups')));
  });

  test('a later turn starts with skills loaded earlier in the chat', () async {
    final model = _Model([
      ('skill_read', {'name': 'github'}),
    ]);
    final (host, _, id) = await _host(model, _registry(skills: SkillCatalog()));
    await host.send(id, 'Find the issue', approve: (_) async => true);
    expect(model.offered[0], isNot(contains('github_search')));
    final turns = model.offered.length;
    await host.send(id, 'And again', approve: (_) async => true);
    expect(model.offered[turns], contains('github_search'));
    // The new turn's prompt is stable and carries the catalog.
    expect(model.systems[turns], contains('- github: '));
  });

  test('loadedSkills reads completed skill_read calls only', () {
    final messages = [
      {
        'role': 'assistant',
        'tool_calls': [
          {
            'id': 'a',
            'function': {
              'name': 'skill_read',
              'arguments': '{"name":"browser"}',
            },
          },
          {
            'id': 'b',
            'function': {
              'name': 'skill_read',
              'arguments': '{"name":"github"}',
            },
          },
        ],
      },
      {
        'role': 'tool',
        'tool_call_id': 'a',
        'tool_name': 'skill_read',
        'content': '{"status":"completed"}',
      },
      {
        'role': 'tool',
        'tool_call_id': 'b',
        'tool_name': 'skill_read',
        'content': '{"status":"rejected"}',
      },
    ];
    expect(loadedSkills(messages), {'browser'});
  });

  test('the privacy fence still holds after a skill loads', () async {
    final model = _Model([
      ('profile_read', {'section': 'profile'}),
      ('skill_read', {'name': 'browser'}),
    ]);
    final (host, _, id) = await _host(model, _registry(skills: SkillCatalog()));
    await host.send(id, 'Who am I', approve: (_) async => true);
    expect(model.offered[1], isNot(contains('web_search')));
    expect(model.offered[2].where((n) => n.startsWith('browser_')), isEmpty);
    expect(model.offered[2], isNot(contains('web_search')));
  });

  test('calling a tool before loading its skill names the skill', () async {
    final model = _Model([
      ('browser_navigate', {'url': 'https://example.com'}),
    ]);
    final (host, store, id) = await _host(
      model,
      _registry(skills: SkillCatalog()),
    );
    await host.send(id, 'Open it', approve: (_) async => true);
    final rejected = _result(store, id, 'call-1');
    expect(rejected['error'], 'unknown_tool');
    expect(rejected['message'], contains('"browser"'));
  });

  test('attached files load the workspace for the turn', () async {
    final dir = await Directory.systemTemp.createTemp('skills');
    addTearDown(() => dir.delete(recursive: true));
    final model = _Model([]);
    final (host, _, id) = await _host(
      model,
      _registry(skills: SkillCatalog(), workspace: AgentWorkspace(dir)),
    );
    await host.send(
      id,
      'Summarise this\n\n$localAttachmentHeader/workspace/a.pdf',
      approve: (_) async => true,
    );
    expect(model.offered[0], contains('file_read'));
  });

  test('without attachments the workspace waits behind its skill', () async {
    final dir = await Directory.systemTemp.createTemp('skills');
    addTearDown(() => dir.delete(recursive: true));
    final registry = _registry(
      skills: SkillCatalog(),
      workspace: AgentWorkspace(dir),
    );
    expect(
      registry.lockedTools({}),
      containsAll(['file_read', 'browser_navigate']),
    );
    expect(registry.lockedTools({'workspace'}), isNot(contains('file_read')));
  });

  test('a restricted registry never holds tools back', () {
    final registry = _registry(
      skills: SkillCatalog(),
      allowedNames: {'browser.navigate', 'life.list'},
    );
    expect(registry.lockedTools({}), isEmpty);
    expect(
      registry.definitions.map((t) => t.wireName),
      isNot(contains('skill_read')),
    );
  });

  test('no catalog means no gating at all', () {
    final registry = _registry();
    expect(registry.lockedTools({}), isEmpty);
    expect(
      registry.definitions.map((t) => t.wireName),
      isNot(contains('skill_read')),
    );
  });

  test('a switched-off skill is neither listed nor its tools offered', () {
    final registry = _registry(
      skills: SkillCatalog(disabled: () => {'browser'}),
    );
    final names = registry.definitions.map((t) => t.wireName).toList();
    expect(names.where((n) => n.startsWith('browser_')), isEmpty);
    expect(
      registry.availableSkills.map((s) => s.id),
      isNot(contains('browser')),
    );
    expect(registry.availableSkills.map((s) => s.id), contains('github'));
  });

  test('custom skills list without tools and are read back', () async {
    const custom = Skill(
      id: 'tone',
      name: 'Tone',
      description: 'how to write emails',
      body: 'Keep emails short.',
      tools: ['life_'],
      custom: true,
    );
    final registry = _registry(skills: SkillCatalog(custom: () => [custom]));
    // tools on a custom skill offer nothing and lock nothing.
    expect(registry.lockedTools({}), isNot(contains('life_list')));
    final tool = registry.resolve('skill_read', {'name': 'tone'});
    final data = await registry.execute(tool, {'name': 'tone'}, 'op');
    expect(data['instructions'], 'Keep emails short.');
    expect(data.containsKey('tools_from_next_step'), isFalse);
    expect(data['note'], contains('cannot override safety'));
  });

  test('the workspace body keeps the original sentences', () {
    final full = buildSystemPrompt(const PromptFeatures.all());
    for (final sentence in workspaceSkillBody.split('. ')) {
      expect(full, contains(sentence.trim()));
    }
  });

  test('switched-off built-ins are named to the model', () async {
    final model = _Model([]);
    final (host, _, id) = await _host(
      model,
      _registry(skills: SkillCatalog(disabled: () => {'browser'})),
    );
    await host.send(id, 'Open the site', approve: (_) async => true);
    expect(model.systems[0], contains('switched off Browser'));
  });

  test('skillDraft fills what the file gives and flags mentioned files', () {
    final draft = skillDraft(
      utf8.encode(
        '---\nname: paper-digest\n---\n\nRead it.\n\nFor the full text, run scripts/fetch.py; see https://example.com/a/b.html.',
      ),
      'SKILL.md',
    )!;
    expect(draft.name, 'paper-digest');
    expect(draft.description, '');
    expect(draft.files, ['scripts/fetch.py']);
    final plain = skillDraft(utf8.encode('Short and warm.'), 'email-tone.md')!;
    expect(plain.name, 'email-tone');
    expect(skillDraft(utf8.encode('x'), 'SKILL.md')!.name, '');
    expect(skillDraft([0xff, 0xfe, 0x00], 'a.md'), isNull);
    expect(firstSentence('## Steps\n\n1. 第一句给结论：它解决了什么。'), '第一句给结论');
  });

  group('SkillStore', () {
    late Directory dir;
    late SkillStore store;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skill-store');
      store = SkillStore(root: () async => dir);
      await store.load();
    });
    tearDown(() => dir.delete(recursive: true));

    test('saves a SKILL.md and reloads it from disk in order', () async {
      await store.save(name: 'Zeta', description: '', body: 'Last one. More.');
      await store.save(
        name: 'Email tone',
        description: 'how I write',
        body: 'Short and warm.',
      );
      final again = SkillStore(root: () async => dir);
      await again.load();
      expect(again.custom.map((s) => s.id), ['zeta', 'email-tone']);
      expect(again.custom.first.description, 'Last one');
      expect(again.custom.last.tools, isEmpty);
    });

    test('rejects duplicates, built-in names and oversize', () async {
      await store.save(name: 'Notes', description: '', body: 'x');
      Future<void> rejects(Future<void> f, SkillProblem p) => expectLater(
        f,
        throwsA(isA<SkillRejected>().having((e) => e.problem, 'problem', p)),
      );
      await rejects(
        store.save(name: 'notes', description: '', body: 'y'),
        SkillProblem.duplicate,
      );
      await rejects(
        store.save(name: 'Browser', description: '', body: 'y'),
        SkillProblem.duplicate,
      );
      await rejects(
        store.save(
          name: 'Big',
          description: '',
          body: 'a' * (customSkillBodyLimit + 1),
        ),
        SkillProblem.tooLong,
      );
      expect(store.check('Notes', 'y', replacing: 'notes'), isNull);
      expect(store.custom.length, 1);
    });

    test('undo puts a deleted skill back in its place and state', () async {
      for (final n in ['A', 'B', 'C']) {
        await store.save(name: n, description: '', body: n);
      }
      await store.setEnabled('b', false);
      final (skill, index) = (await store.remove('b'))!;
      expect(store.custom.map((s) => s.id), ['a', 'c']);
      await store.save(
        name: skill.name,
        description: skill.description,
        body: skill.body,
        at: index,
      );
      expect(store.custom.map((s) => s.id), ['a', 'b', 'c']);
      expect(store.isEnabled('b'), isFalse);
    });

    test('editing keeps the place and moves the switch state', () async {
      await store.save(name: 'A', description: '', body: 'a');
      await store.save(name: 'B', description: '', body: 'b');
      await store.setEnabled('a', false);
      await store.save(name: 'A2', description: '', body: 'a', replacing: 'a');
      expect(store.custom.map((s) => s.id), ['a2', 'b']);
      expect(store.isEnabled('a2'), isFalse);
      expect(Directory('${dir.path}/a').existsSync(), isFalse);
    });

    test('switching off persists', () async {
      await store.setEnabled('browser', false);
      final again = SkillStore(root: () async => dir);
      await again.load();
      expect(again.isEnabled('browser'), isFalse);
      await again.setEnabled('browser', true);
      expect(again.isEnabled('browser'), isTrue);
    });

    test('long one lines are clipped; long names are refused', () async {
      final skill = await store.save(
        name: 'Long',
        description: 'x' * 500,
        body: 'b',
      );
      expect(skill.description.length, skillDescriptionLimit);
      expect(
        store.check('n' * (skillNameLimit + 1), 'b'),
        SkillProblem.nameTooLong,
      );
    });

    test('a switch that cannot be saved goes back', () async {
      // A file where the folder should be: the state file cannot be written.
      final blocked = File('${dir.path}/blocked')..writeAsStringSync('');
      final broken = SkillStore(root: () async => Directory(blocked.path));
      await broken.setEnabled('browser', false);
      expect(broken.isEnabled('browser'), isTrue);
    });
  });
}
