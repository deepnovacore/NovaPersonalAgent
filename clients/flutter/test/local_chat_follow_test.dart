import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

void main() {
  Future<(AgentCoreHost, LocalChatPanelState)> mount(
    WidgetTester tester,
  ) async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    for (var i = 0; i < 30; i++) {
      await store.append(id, {
        'role': i.isEven ? 'user' : 'assistant',
        'content': 'Message $i about the plan for the week ahead.',
      });
    }
    final host = AgentCoreHost(
      store: store,
      settings: FixtureSettings(),
      tools: ToolRunner(
        registry: ToolRegistry(
          snapshot: () => {},
          mutate: (input, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          workspace: AgentWorkspace(Directory('/unused-follow-workspace')),
        ),
        journal: ToolJournal(MemoryPersistence()),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(host: host, conversationId: id, language: 'en'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (
      host,
      tester.state<LocalChatPanelState>(find.byType(LocalChatPanel)),
    );
  }

  double gap(ScrollController scroll) =>
      scroll.position.maxScrollExtent - scroll.position.pixels;

  testWidgets('the keyboard sliding up keeps the latest message in view', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final (host, panel) = await mount(tester);
    expect(gap(panel.scroll), lessThan(1));
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    await tester.pumpAndSettle();
    expect(panel.scroll.position.maxScrollExtent, greaterThan(0));
    expect(gap(panel.scroll), lessThan(1));
    await tester.pumpWidget(const SizedBox());
    host.dispose();
  });

  testWidgets('the keyboard leaves a chat read further up where it is', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final (host, panel) = await mount(tester);
    panel.scroll.jumpTo(0);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    await tester.pumpAndSettle();
    expect(panel.scroll.position.pixels, 0);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
  });

  testWidgets('starting to type brings the latest message along', (
    tester,
  ) async {
    final (host, panel) = await mount(tester);
    panel.scroll.jumpTo(0);
    await tester.pump();
    await tester.showKeyboard(find.byType(TextField).first);
    await tester.pumpAndSettle();
    // Focus alone keeps the place being read.
    expect(panel.scroll.position.pixels, 0);
    await tester.enterText(find.byType(TextField).first, 'Hi');
    await tester.pumpAndSettle();
    expect(gap(panel.scroll), lessThan(1));
    await tester.pumpWidget(const SizedBox());
    host.dispose();
  });
}
