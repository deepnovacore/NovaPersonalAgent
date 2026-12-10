import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/workspace_shell.dart';
import 'package:nova_mobile/agent_core/system_prompt.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;
import 'support/turn_time.dart';

class _ThinkingSettings extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => ModelConfiguration(
    endpoint: 'https://model.invalid',
    model: 'fixture',
    key: 'fixture-key',
    thinking: ThinkingLevel.high,
  );
}

class PromptModel extends ModelClient {
  String instructions = '';
  ThinkingLevel? thinking;
  List<Map<String, dynamic>> sent = [];
  List<Map<String, dynamic>> advertised = [];
  String? model;
  bool rejectKey = false;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration config,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    if (rejectKey) {
      throw const ModelRequestFailure('invalid_api_key', status: 401);
    }
    sent = messages;
    advertised = tools;
    model = config.model;
    thinking = config.thinking;
    instructions = messages
        .where((m) => m['role'] == 'system')
        .map((m) => m['content'])
        .join('\n');
    yield {'content': 'Ready'};
  }
}

class RecordingShell extends WorkspaceShell {
  RecordingShell(super.workspace);
  int cancellations = 0;
  @override
  Future<void> cancel() async {
    cancellations++;
  }
}

ToolRunner fullWorkspaceTools() => ToolRunner(
  registry: ToolRegistry(
    snapshot: () => {},
    mutate: (_, {required operationId}) async => {},
    hasConflict: () => false,
    fetch: (_) async => {},
    workspace: AgentWorkspace(Directory('/unused-test-workspace')),
  ),
  journal: ToolJournal(MemoryPersistence()),
);

/// Workspace, shell and Android app control: the tools whose guidance the
/// prompt carries only when they are offered.
ToolRunner workspaceShellAndAppTools() {
  final workspace = AgentWorkspace(Directory('/unused-test-workspace'));
  return ToolRunner(
    registry: ToolRegistry(
      snapshot: () => {},
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      workspace: workspace,
      shell: WorkspaceShell(workspace),
      requestDeviceTask: (_, _) async => {},
    ),
    journal: ToolJournal(MemoryPersistence()),
  );
}

class AuthorFailureModel extends ModelClient {
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    throw const ModelRequestFailure('quota_exceeded', status: 429);
  }
}

Future<ModelConfiguration> authorConfiguration() async => ModelConfiguration(
  endpoint: 'https://example.test/v1',
  model: 'author',
  key: 'ephemeral',
);

class SelectableSettings extends ModelSettings {
  ModelConfiguration? selection;
  bool broken = false;

  @override
  Future<ModelConfiguration?> read() async {
    if (broken) throw const AgentFailure('provider_credential_missing');
    return selection;
  }
}

void main() {
  _promptPrefixTests();
  test('the experience model is a foreground default with the same tools and '
      'context as the user\'s own model', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    await store.append(id, {
      'role': 'assistant',
      'content': 'Old private text',
    });
    final settings = SelectableSettings();
    final model = PromptModel();
    final host = AgentCoreHost(
      store: store,
      settings: settings,
      experienceModel: authorConfiguration,
      clientFactory: () => model,
      additionalContext: (_) async => 'Private connector context',
      tools: fullWorkspaceTools(),
    );
    addTearDown(host.dispose);

    await host.send(id, 'First turn', approve: (_) async => true);
    expect(model.model, 'author');
    final experienceTools = [
      for (final t in model.advertised) t['function']['name'],
    ];
    expect(experienceTools, contains('life_create'));
    expect(model.instructions, contains('Private connector context'));
    expect(
      model.sent
          .where((m) => m['role'] != 'system')
          .map((m) => withoutTurnTime(m['content'])),
      ['Old private text', 'First turn'],
    );

    settings.selection = await FixtureSettings().read();
    await host.send(id, 'Private turn', approve: (_) async => true);
    expect(model.model, 'fixture');
    expect([
      for (final t in model.advertised) t['function']['name'],
    ], experienceTools);
    final lastRequest = model.sent;
    model.rejectKey = true;
    await host.send(id, 'Rejected key');
    expect(host.error, 'model_http_401');
    expect(model.sent, same(lastRequest));
    model.rejectKey = false;
    settings.broken = true;
    await host.send(id, 'Keep this draft');
    expect(host.error, 'provider_credential_missing');
    expect(model.sent, same(lastRequest));
    settings.broken = false;
    settings.selection = null;
    await host.send(id, 'Background task', userAuthored: false);
    expect(host.error, 'model_settings_required');
    expect(model.sent, same(lastRequest));
  });

  test('experience requests stay within the gateway limits, cut at a user '
      'message in steps', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    for (var i = 0; i < 130; i++) {
      await store.append(id, {
        'role': i.isEven ? 'user' : 'assistant',
        'content': 'Visible message $i',
      });
    }
    final model = PromptModel();
    final host = AgentCoreHost(
      store: store,
      settings: SelectableSettings(),
      experienceModel: authorConfiguration,
      clientFactory: () => model,
    );
    addTearDown(host.dispose);
    await host.send(id, 'Continue');
    final visible = model.sent.where((m) => m['role'] != 'system').toList();
    expect(model.sent.length, lessThanOrEqualTo(128));
    expect(visible.first['role'], 'user');
    expect(withoutTurnTime(visible.last['content']), 'Continue');
    final before = (store.conversation(id)['messages'] as List).length;
    await host.send(id, '字' * (96 * 1024));
    expect(host.error, 'experience_request_too_large');
    expect((store.conversation(id)['messages'] as List).length, before);
  });

  test('the experience window keeps its cut while the history grows', () {
    Map<String, dynamic> m(String role, int size) => {
      'role': role,
      'content': 'x' * size,
    };
    final history = <Map<String, dynamic>>[
      m('system', 100),
      for (var i = 0; i < 40; i++) ...[
        m('user', 1000),
        {
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'c$i',
              'type': 'function',
              'function': {'name': 'web_fetch', 'arguments': '{}'},
            },
          ],
        },
        {'role': 'tool', 'tool_call_id': 'c$i', 'content': 'y' * 2000},
        m('assistant', 500),
      ],
    ];
    expect(experienceWindow(history.sublist(0, 20), const []).length, 20);
    final first = experienceWindow(history, const []);
    expect(utf8.encode(jsonEncode(first)).length, lessThan(128 * 1024));
    expect(first.length, lessThanOrEqualTo(128));
    expect(first[1]['role'], 'user');
    // A tool result never loses its call.
    for (final (i, e) in first.indexed) {
      if (e['role'] == 'tool') expect(first[i - 1]['tool_calls'], isNotNull);
    }
    // One more short turn keeps the same first message: the prefix holds.
    final grown = experienceWindow([
      ...history,
      m('user', 20),
      m('assistant', 20),
    ], const []);
    expect(identical(grown[1], first[1]), isTrue);
  });

  test(
    'background turns keep original model and context even with author callback',
    () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final model = PromptModel();
      var prepared = 0;
      final host = AgentCoreHost(
        store: store,
        settings: FixtureSettings(),
        clientFactory: () => model,
        experienceModel: () async => throw StateError('must not call author'),
        beforeModel: (_) async => prepared++,
        additionalContext: (_) async => 'Original private context',
      );
      addTearDown(host.dispose);
      await host.send(id, 'Scheduled task', userAuthored: false);
      expect(model.model, 'fixture');
      expect(model.instructions, contains('Original private context'));
      expect(prepared, greaterThan(0));
    },
  );

  test('only the user\'s own turns think at the level they chose', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    final model = PromptModel();
    final host = AgentCoreHost(
      store: store,
      settings: _ThinkingSettings(),
      clientFactory: () => model,
    );
    addTearDown(host.dispose);
    await host.send(id, 'Scheduled task', userAuthored: false);
    expect(model.thinking, ThinkingLevel.auto);
    await host.send(id, 'Hello');
    expect(model.thinking, ThinkingLevel.high);
  });

  test(
    'author quota failure is explicit and never changes the original model',
    () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final settings = SelectableSettings();
      final host = AgentCoreHost(
        store: store,
        settings: settings,
        experienceModel: authorConfiguration,
        clientFactory: AuthorFailureModel.new,
        beforeModel: (_) async =>
            throw StateError('must not persist author token'),
      );
      addTearDown(host.dispose);
      await host.send(id, 'Hello');
      expect(host.error, 'experience_quota_exceeded');
      expect(host.lastTurnCompleted, false);
      expect(await settings.read(), isNull);
    },
  );

  test(
    'host describes baked ReportLab defaults and verifies Chinese readback',
    () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final model = PromptModel();
      final host = AgentCoreHost(
        store: store,
        settings: FixtureSettings(),
        clientFactory: () => model,
        tools: workspaceShellAndAppTools(),
      );
      addTearDown(host.dispose);
      await host.send(id, '生成中文 PDF', approve: (_) async => true);
      expect(model.instructions, contains('Helvetica fonts automatically use'));
      expect(model.instructions, contains('do not download or install fonts'));
      expect(
        model.instructions,
        contains('read generated PDFs back with pypdf'),
      );
      expect(model.instructions, contains('if the font is absent, report it'));
      expect(
        model.instructions,
        isNot(contains('verified-hash OFL font download')),
      );
    },
  );

  test(
    'host requires page-grounded paper explanations without invented coverage',
    () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final model = PromptModel();
      final host = AgentCoreHost(
        store: store,
        settings: FixtureSettings(),
        clientFactory: () => model,
        tools: workspaceShellAndAppTools(),
      );
      addTearDown(host.dispose);
      await host.send(id, '帮我解读一下这篇 paper', approve: (_) async => true);
      for (final instruction in [
        'extract text page by page in bounded chunks',
        'paper explanation without page citations is incomplete',
        'PDF pages actually read',
        'Do not silently cut each page',
        'if output is truncated, read the omitted pages/chunks',
        'page citation such as (p.3)',
        'actual PDF page citation',
        'explicitly disclose unread sections',
        'never invent novelty, results or citations',
      ]) {
        expect(model.instructions, contains(instruction));
      }
    },
  );
  test(
    'host cancels only its active shell tool, not unrelated conversation work',
    () async {
      final workspace = AgentWorkspace(Directory('/unused-test-workspace'));
      final shell = RecordingShell(workspace);
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final registry = ToolRegistry(
        snapshot: () => {},
        mutate: (input, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        workspace: workspace,
        shell: shell,
      );
      final host = AgentCoreHost(
        store: store,
        settings: FixtureSettings(),
        tools: ToolRunner(
          registry: registry,
          journal: ToolJournal(MemoryPersistence()),
        ),
      );
      host.cancel();
      expect(shell.cancellations, 0);
      host.activeTool = 'file_read';
      host.cancel();
      expect(shell.cancellations, 0);
      host.activeTool = 'shell_execute';
      host.cancel();
      // A streamed tool name alone is not a running shell command.
      expect(shell.cancellations, 0);
      host.debugExecutingTool = 'shell_execute';
      host.cancel();
      expect(shell.cancellations, 1);
      host.debugExecutingTool = null;
      host.activeTool = null;
      host.dispose();
      expect(shell.cancellations, 1);
    },
  );
  test(
    'host explains native app actions alongside file and Linux tools',
    () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final model = PromptModel();
      final host = AgentCoreHost(
        store: store,
        settings: FixtureSettings(),
        clientFactory: () => model,
        tools: workspaceShellAndAppTools(),
      );
      addTearDown(host.dispose);
      await host.send(id, 'Build a game', approve: (_) async => true);
      for (final tool in [
        'file_read',
        'file_write',
        'file_edit',
        'shell_execute',
      ]) {
        expect(model.instructions, contains(tool));
      }
      expect(
        model.instructions,
        contains('self-contained HTML with inline CSS and JavaScript'),
      );
      expect(model.instructions, contains('bundle'));
      expect(
        model.instructions,
        contains('Relative files and network assets are not loaded'),
      );
      expect(model.instructions, contains('Linux'));
      expect(model.instructions, contains('Python'));
      expect(model.instructions, contains('package installation'));
      expect(model.instructions, contains('device_run_task'));
      expect(model.instructions, contains('opening Android apps'));
      final nativeTool = ToolRegistry(
        snapshot: () => {},
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        requestDeviceTask: (_, _) async => {},
      ).definitions.singleWhere((t) => t.name == 'device.run_task');
      expect(
        nativeTool.wire['function']['description'],
        contains('Operates an installed app'),
      );
      // The rest of the app-control guidance comes with the Device skill.
      expect(deviceSkillBody, contains('operate an installed Android app'));
      expect(model.instructions, contains('nova-file:///workspace/'));
      expect(
        model.instructions,
        contains(
          'nova-browser inspect --path /workspace/index.html --script /workspace/check.js',
        ),
      );
      final shellDescription = const ToolDefinition(
        'shell.execute',
        'local',
        false,
        {},
      ).wire['function']['description'];
      for (final description in [model.instructions, shellDescription]) {
        expect(description, contains('synchronous JavaScript function BODY'));
        expect(
          description,
          contains('no Promise, await or timer-based checks'),
        );
        expect(
          description,
          contains('return {title: document.title, clicked: true}'),
        );
        expect(description, contains('throw on failed assertions'));
        expect(description, contains('execution_ok only means'));
      }
      expect(model.instructions, isNot(contains('artifact_write')));
      expect(model.instructions, isNot(contains('not Python')));
    },
  );
}

class _TwoRoundModel extends ModelClient {
  final requests = <List<Map<String, dynamic>>>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration config,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    requests.add(jsonDecode(jsonEncode(messages)).cast<Map<String, dynamic>>());
    if (requests.length == 1) {
      yield {
        'tool_calls': [
          {
            'index': 0,
            'id': 'weather-1',
            'function': {'name': 'weather_now', 'arguments': '{}'},
          },
        ],
      };
    } else {
      yield {'content': 'Sunny'};
    }
  }
}

void _promptPrefixTests() {
  test('a turn keeps one system prompt and notes the time on the sent copy '
      'of the user message only', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    final model = _TwoRoundModel();
    final host = AgentCoreHost(
      store: store,
      settings: FixtureSettings(),
      clientFactory: () => model,
      tools: ToolRunner(
        registry: ToolRegistry(
          snapshot: () => {},
          mutate: (_, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          readWeather: () async => {'available': true, 'summary': 'sun'},
          runChatTask: (input, id) async => {},
          cancelChatTask: ({owner}) async {},
        ),
        journal: ToolJournal(MemoryPersistence()),
      ),
    );
    addTearDown(host.dispose);
    await host.send(id, 'Weather?', approve: (_) async => true);

    expect(model.requests, hasLength(2));
    final [first, second] = model.requests;
    expect(first.first, second.first);
    final prompt = first.first['content'] as String;
    expect(prompt, isNot(contains('Current device local date')));
    expect(prompt, isNot(contains('opening Android apps')));
    expect(prompt, contains('device_run_task makes supported system'));
    final time = RegExp(
      r'\n\n\[Current device local date and time: '
      r'\d{4}-\d\d-\d\dT\d\d:\d\d[+-]\d\d:\d\d\.\]$',
    );
    for (final request in model.requests) {
      final user = request.lastWhere((m) => m['role'] == 'user');
      expect(user['content'], startsWith('Weather?'));
      expect(user['content'], matches(time));
      expect(
        request.where(
          (m) => '${m['content']}'.contains('Current device local date'),
        ),
        hasLength(1),
      );
    }
    final stored = (store.conversation(id)['messages'] as List).firstWhere(
      (m) => m['role'] == 'user',
    );
    expect(stored['content'], 'Weather?');
  });
}
