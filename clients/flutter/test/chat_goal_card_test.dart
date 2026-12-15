import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/reminder_card.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/goal_card.dart';
import 'package:nova_mobile/ui/workbench_page.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'local_chat_preview_test.dart' show PreviewWorkspace;

/// A turn that set up a goal (and a plain todo) with `life_create`.
Future<(ConversationStore, String)> _conversation({
  Map<String, dynamic> goal = const {'kind': 'goal', 'title': '每天健康三餐'},
}) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  await store.append(id, {'role': 'user', 'content': '定个目标：每天健康三餐'});
  await store.append(id, {
    'role': 'assistant',
    'content': '',
    'tool_calls': [
      {
        'id': 'call-goal',
        'function': {'name': 'life_create', 'arguments': jsonEncode(goal)},
      },
      {
        'id': 'call-todo',
        'function': {
          'name': 'life_create',
          'arguments': jsonEncode({'kind': 'todo', 'title': '买菜'}),
        },
      },
    ],
  });
  for (final (call, row) in [('call-goal', 'g1'), ('call-todo', 't1')]) {
    await store.append(id, {
      'role': 'tool',
      'tool_call_id': call,
      'tool_name': 'life_create',
      'content': jsonEncode({
        'status': 'completed',
        'data': {'id': row},
      }),
    });
  }
  await store.append(id, {'role': 'assistant', 'content': '好的，目标已经建好了。'});
  return (store, id);
}

void main() {
  for (final (name, goal) in [
    ('', const {'kind': 'goal', 'title': '每天健康三餐'}),
    // Strict function calling fills what it leaves out with "".
    (
      ' (fields sent as empty strings)',
      const {
        'kind': 'goal',
        'title': '每天健康三餐',
        'remind_at': '',
        'goal_id': '',
        'note': '',
        'due': '',
      },
    ),
  ]) {
    testWidgets('a goal set up in the chat shows as its goal card and opens it'
        '$name', (tester) async {
      await _goalCardShows(tester, goal);
    });
  }

  testWidgets('with the steps hidden (main chat default) the card stays', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    final (store, id) = await _conversation();
    final life = <String, dynamic>{
      'todos': [],
      'ideas': [],
      'goals': [
        {
          'id': 'g1',
          'kind': 'goal',
          'title': '每天健康三餐',
          'status': 'active',
          'progress': {'done': 0, 'total': 0},
        },
      ],
      'profile': {},
    };
    final host = AgentCoreHost(
      store: store,
      settings: ModelSettings(),
      tools: ToolRunner(
        registry: ToolRegistry(
          snapshot: () => life,
          mutate: (input, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          workspace: PreviewWorkspace(),
        ),
        journal: ToolJournal(MemoryPersistence()),
      ),
    );
    addTearDown(host.dispose);
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: id,
            language: 'zh',
            showProcess: false,
            onOpenGoal: opened.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('chat-goal:g1'));
    expect(card, findsOneWidget);
    // Under the reply it led to.
    expect(
      tester.getTopLeft(card).dy,
      greaterThan(
        tester
            .getTopLeft(find.textContaining('目标已经建好了', findRichText: true))
            .dy,
      ),
    );
    await tester.tap(card);
    expect(opened, ['g1']);
  });

  testWidgets('the goals page opens the goal a chat card asked for', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => true);
    addTearDown(store.dispose);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [],
        'ideas': [],
        'goals': [
          {
            'kind': 'goal',
            'id': 'g',
            'title': 'Eat three healthy meals',
            'status': 'active',
            'progress': {'done': 0, 'total': 0},
            'version': 1,
          },
        ],
        'profile': {'about': '', 'version': 0},
      },
    });
    final focus = ValueNotifier<String?>(null);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkbenchPage(
            store: store,
            page: 4,
            onSettings: () {},
            focusGoal: focus,
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('goal.detail.g')), findsNothing);
    focus.value = 'g';
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('goal.detail.g')), findsOneWidget);
    // Consumed: it does not open again on the next rebuild.
    expect(focus.value, isNull);
  });
}

Future<void> _goalCardShows(
  WidgetTester tester,
  Map<String, dynamic> goal,
) async {
  tester.view.physicalSize = const Size(390, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  FlutterSecureStorage.setMockInitialValues({});
  final (store, id) = await _conversation(goal: goal);
  var life = <String, dynamic>{
    'todos': [
      {'id': 't1', 'kind': 'todo', 'title': '买菜', 'status': 'open'},
    ],
    'ideas': [],
    'goals': [
      {
        'id': 'g1',
        'kind': 'goal',
        'title': '每天健康三餐',
        'status': 'active',
        'progress': {'done': 1, 'total': 3},
      },
    ],
    'profile': {},
  };
  final host = AgentCoreHost(
    store: store,
    settings: ModelSettings(),
    tools: ToolRunner(
      registry: ToolRegistry(
        snapshot: () => life,
        mutate: (input, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        workspace: PreviewWorkspace(),
      ),
      journal: ToolJournal(MemoryPersistence()),
    ),
  );
  addTearDown(host.dispose);
  final opened = <String>[];
  Future<void> pump() => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LocalChatPanel(
          host: host,
          conversationId: id,
          language: 'zh',
          onOpenGoal: opened.add,
        ),
      ),
    ),
  );
  await pump();
  await tester.pumpAndSettle();
  // Only the goal gets a card; the todo made in the same turn does not.
  final card = find.byKey(const ValueKey('chat-goal:g1'));
  expect(card, findsOneWidget);
  expect(find.byType(GoalCard), findsOneWidget);
  expect(find.byType(ReminderCard), findsNothing);
  // No wider than a reply bubble may be, not the whole row.
  final column = tester.getSize(find.byType(ListView).first).width;
  expect(tester.getSize(card).width, lessThan(column * .85));
  expect(
    find.descendant(of: card, matching: find.text('每天健康三餐')),
    findsOneWidget,
  );
  expect(
    find.descendant(of: card, matching: find.text('已加到目标 · 完成 1 / 3 步')),
    findsOneWidget,
  );
  await tester.tap(card);
  expect(opened, ['g1']);

  // The card reads the goal live: paused shows so, archived hides it.
  life = {
    ...life,
    'goals': [
      {...(life['goals'] as List).single as Map, 'status': 'paused'},
    ],
  };
  await pump();
  await tester.pumpAndSettle();
  expect(find.text('已暂停'), findsOneWidget);
  life = {
    ...life,
    'goals': [
      {...(life['goals'] as List).single as Map, 'status': 'archived'},
    ],
  };
  await pump();
  await tester.pumpAndSettle();
  expect(find.byType(GoalCard), findsNothing);
}
