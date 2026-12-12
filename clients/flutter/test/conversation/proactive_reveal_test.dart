import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/app.dart' show openedMessage, waitForMessage;

import '../agent_core_test.dart' show MemoryPersistence;
import '../scheduled_agent_runner_test.dart' show FixtureSettings;

final _envelope = {
  'v': 1,
  'kind': 'task_result',
  'source': {'type': 'schedule', 'id': 's1', 'title': '晨报'},
  'admission': 'exempt',
  'urgency': 'normal',
};

final _panel = GlobalKey<LocalChatPanelState>();

Future<ConversationStore> _pump(
  WidgetTester tester,
  List<Map<String, dynamic>> messages, {
  bool showProcess = true,
}) async {
  tester.view.physicalSize = const Size(390, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  await store.ensureMain();
  for (final message in messages) {
    await store.append(ConversationStore.mainId, message);
  }
  final host = AgentCoreHost(store: store, settings: FixtureSettings());
  addTearDown(host.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LocalChatPanel(
          key: _panel,
          host: host,
          conversationId: ConversationStore.mainId,
          showProcess: showProcess,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return store;
}

List<Map<String, dynamic>> _long(int turns) => [
  for (var i = 0; i < turns; i++) ...[
    {'id': 'u$i', 'role': 'user', 'content': 'question $i'},
    {'id': 'a$i', 'role': 'assistant', 'content': 'answer $i'},
  ],
];

bool _onScreen(WidgetTester tester, Finder finder) {
  if (finder.evaluate().isEmpty) return false;
  final rect = tester.getRect(finder);
  return rect.top >= 0 && rect.bottom <= 800;
}

void main() {
  testWidgets('a message far up the conversation is scrolled to', (
    tester,
  ) async {
    await _pump(tester, _long(150));
    expect(_onScreen(tester, find.text('answer 149')), isTrue);
    expect(find.text('answer 3'), findsNothing);
    final revealed = _panel.currentState!.revealMessage('a3');
    await tester.pumpAndSettle();
    expect(await revealed, isTrue);
    expect(_onScreen(tester, find.text('answer 3')), isTrue);
  });

  testWidgets('an id the conversation does not have changes nothing', (
    tester,
  ) async {
    await _pump(tester, _long(40));
    final revealed = _panel.currentState!.revealMessage('nope');
    await tester.pumpAndSettle();
    expect(await revealed, isFalse);
    expect(tester.takeException(), isNull);
    expect(_onScreen(tester, find.text('answer 39')), isTrue);
  });

  for (final showProcess in [true, false]) {
    testWidgets('a proactive message names its source (process $showProcess)', (
      tester,
    ) async {
      await _pump(tester, [
        {'id': 'u0', 'role': 'user', 'content': 'hi'},
        {
          'id': 'bad',
          'role': 'assistant',
          'content': 'broken envelope',
          'proactive': {'v': 2},
        },
        {'id': 'u1', 'role': 'user', 'content': 'hello'},
        {'id': 'a', 'role': 'assistant', 'content': 'plain reply'},
        {
          'id': 'p',
          'role': 'assistant',
          'content': 'morning brief',
          'proactive': _envelope,
        },
      ], showProcess: showProcess);
      expect(find.text('broken envelope'), findsOneWidget);
      final source = find.byKey(const ValueKey('message.proactive.source'));
      expect(source, findsOneWidget);
      expect(find.text('定时任务：晨报'), findsOneWidget);
      expect(
        tester.getTopLeft(source).dy,
        lessThan(tester.getTopLeft(find.text('morning brief')).dy),
      );
      // The reply before it stays: a message NearSide sent on its own is not
      // the turn's reply.
      expect(find.text('plain reply'), findsOneWidget);
    });
  }

  test('a tapped notification with a message opens that message', () {
    expect(openedMessage(null), isNull);
    expect(
      openedMessage((task: 'schedule.r1', conversation: null, message: null)),
      isNull,
    );
    expect(
      openedMessage((
        task: 'schedule.r1',
        conversation: null,
        message: 'scheduled-result:r1',
      )),
      (conversation: ConversationStore.mainId, message: 'scheduled-result:r1'),
    );
    expect(openedMessage((task: null, conversation: 'c1', message: 'm1')), (
      conversation: 'c1',
      message: 'm1',
    ));
  });

  test('waiting for a message gives up after the timeout', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    await store.ensureMain();
    expect(
      await waitForMessage(
        store,
        ConversationStore.mainId,
        'late',
        timeout: const Duration(milliseconds: 20),
      ),
      isFalse,
    );
  });

  testWidgets('a message that arrives late is waited for, then shown', (
    tester,
  ) async {
    final store = await _pump(tester, _long(60));
    final waited = waitForMessage(
      store,
      ConversationStore.mainId,
      'scheduled-result:r1',
    );
    // The conversation sync brings it in later.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await store.append(ConversationStore.mainId, {
      'id': 'scheduled-result:r1',
      'role': 'assistant',
      'content': 'the result',
      'proactive': _envelope,
    });
    await tester.pumpAndSettle();
    expect(await waited, isTrue);
    // Scrolled away from it first, so revealing has somewhere to go.
    _panel.currentState!.scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(_onScreen(tester, find.text('the result')), isFalse);
    final revealed = _panel.currentState!.revealMessage('scheduled-result:r1');
    await tester.pumpAndSettle();
    expect(await revealed, isTrue);
    expect(_onScreen(tester, find.text('the result')), isTrue);
  });
}
