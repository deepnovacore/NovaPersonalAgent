import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/space/chat_message.dart';
import 'package:nova_mobile/ui/thinking_block.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'local_chat_preview_test.dart' show PreviewWorkspace;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

final _bubble = find.byKey(const ValueKey('reply.bubble'));
Finder _text(String text) => find.text(text, findRichText: true);
Finder _inBubble(Finder child) => find.descendant(of: _bubble, matching: child);
Finder _card(String path) => find.byKey(ValueKey('reply.file:$path'));

Future<void> _pump(
  WidgetTester tester,
  List<Map<String, dynamic>> messages, {
  PreviewWorkspace? workspace,
}) async {
  tester.view.physicalSize = const Size(390, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  for (final message in messages) {
    await store.append(id, message);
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
        workspace: workspace ?? PreviewWorkspace(),
      ),
      journal: ToolJournal(MemoryPersistence()),
    ),
  );
  addTearDown(host.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LocalChatPanel(host: host, conversationId: id),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Map<String, dynamic> _saved(String path) => {
  'role': 'tool',
  'tool_name': 'file_write',
  'content': jsonEncode({
    'status': 'completed',
    'data': {'path': path, 'url': 'nova-file://$path'},
  }),
};

void main() {
  testWidgets('only what Nova says sits in the bubble', (tester) async {
    await _pump(tester, [
      {'role': 'user', 'content': 'question'},
      {
        'role': 'assistant',
        'content': 'answer',
        'reasoning_content': 'pondering',
        'interrupted': true,
      },
    ]);
    expect(_bubble, findsOneWidget);
    expect(_inBubble(_text('answer')), findsOneWidget);
    expect(_inBubble(_text('question')), findsNothing);
    // How it got there is a quiet line on top of the same card.
    expect(_inBubble(find.byType(ThinkingBlock)), findsOneWidget);
    expect(
      tester.getTopLeft(find.byType(ThinkingBlock)).dy,
      lessThan(tester.getTopLeft(_text('answer')).dy),
    );
    expect(_inBubble(find.text('这条回复没说完')), findsNothing);
    expect(find.text('这条回复没说完'), findsOneWidget);
  });

  testWidgets('a reply with no words draws no bubble', (tester) async {
    await _pump(tester, [
      {'role': 'assistant', 'content': '', 'interrupted': true},
    ]);
    expect(_bubble, findsNothing);
  });

  testWidgets('files Nova made sit under the reply, one card each', (
    tester,
  ) async {
    final workspace = PreviewWorkspace();
    await _pump(tester, [
      {'role': 'user', 'content': 'make them'},
      _saved('/workspace/page.html'),
      {
        'role': 'assistant',
        'content':
            'done nova-file:///workspace/outputs/list.docx and '
            '`nova-file:///workspace/page.html`',
      },
    ], workspace: workspace);
    final reply = find.textContaining('done', findRichText: true);
    for (final path in [
      '/workspace/page.html',
      '/workspace/outputs/list.docx',
    ]) {
      expect(_card(path), findsOneWidget);
      expect(_inBubble(_card(path)), findsNothing);
      expect(
        tester.getTopLeft(_card(path)).dy,
        greaterThan(tester.getBottomLeft(reply).dy),
      );
    }
    expect(find.text('Word · 点开查看'), findsOneWidget);
    expect(find.text('网页 · 点开预览'), findsOneWidget);
    await tester.tap(_card('/workspace/page.html'));
    await tester.pumpAndSettle();
    expect(workspace.opened, ['nova-file:///workspace/page.html']);
  });

  testWidgets('more than three files fold behind a count', (tester) async {
    await _pump(tester, [
      {'role': 'user', 'content': 'make them'},
      for (final name in ['a', 'b', 'c', 'd']) _saved('/workspace/$name.html'),
      {'role': 'assistant', 'content': 'done'},
    ]);
    expect(_card('/workspace/b.html'), findsOneWidget);
    expect(_card('/workspace/c.html'), findsNothing);
    await tester.tap(find.text('还有 2 个文件'));
    await tester.pumpAndSettle();
    expect(_card('/workspace/d.html'), findsOneWidget);
  });

  testWidgets('a Space reply uses the same bubble, its status outside', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SpaceChatMessage(
            message: {
              'role': 'assistant',
              'text': 'space answer',
              'status': 'interrupted',
            },
          ),
        ),
      ),
    );
    expect(_inBubble(_text('space answer')), findsOneWidget);
    expect(find.byType(Text).evaluate().length, greaterThan(1));
    expect(_inBubble(find.byType(Text)), findsOneWidget);
  });

  testWidgets('a short Space reply with literal text hugs its words', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SpaceChatMessage(
            message: {'role': 'assistant', 'text': '你好呀', 'status': 'done'},
          ),
        ),
      ),
    );
    expect(_inBubble(find.byType(Text)), findsOneWidget);
    // Plain words size the bubble to themselves, not to the row.
    expect(tester.getSize(_bubble).width, lessThan(200));
  });
}
