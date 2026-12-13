import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/sync/space_task_runner.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'local_chat_documents_test.dart' show DocumentHost;

// "@" in the phone's chat: the device dropdown, and a send that names a
// device goes to `onMention` instead of the model.

const List<DelegateTarget> _targets = [
  (device: 'd-mac', name: 'MacBook Pro', kind: 'desktop'),
  (device: 'd-pad', name: 'iPad', kind: 'phone'),
];

// The phone's own 「本机」 row: offered by "@", but not a hand-over.
const DelegateTarget _self = (device: 'd-me', name: '本机', kind: 'phone');

void main() {
  testWidgets('a hand-over clears this chat\'s stale error; another chat\'s '
      'error never shows here (board task-narration-1213 ③)', (tester) async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create(), other = await store.create();
    final host = DocumentHost(
      store,
      ToolRunner(
        registry: ToolRegistry(
          snapshot: () => {},
          mutate: (_, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          workspace: AgentWorkspace(Directory('/unused')),
        ),
        journal: ToolJournal(MemoryPersistence()),
      ),
    );
    Widget panel(String conversation) => MaterialApp(
      home: Scaffold(
        body: LocalChatPanel(
          key: ValueKey(conversation),
          host: host,
          conversationId: conversation,
          mentionTargets: () => _targets,
          handOffTargets: () => _targets,
          onMention: (_, text) async => text.startsWith('@'),
        ),
      ),
    );
    final bar = find.byKey(const ValueKey('chat.error.text'));

    host.activeConversationId = other;
    host.error = 'tool_rejected';
    await tester.pumpWidget(panel(id));
    await tester.pump(NovaMotion.base);
    expect(bar, findsNothing, reason: 'another chat\'s error');

    host.activeConversationId = id;
    host.error = 'tool_rejected';
    await tester.pumpWidget(panel(id));
    await tester.pump(NovaMotion.base);
    expect(bar, findsOneWidget, reason: 'this chat\'s own error');

    await tester.enterText(find.byType(TextField), '@MacBook Pro 跑测试');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    await tester.pump(NovaMotion.base);
    await tester.pump(NovaMotion.base);
    expect(host.error, isNull);
    expect(
      bar,
      findsNothing,
      reason: 'handed over, the old error no longer stands',
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('typing @ shows the devices; a tap fills the name; send hands it '
      'off', (tester) async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    final host = DocumentHost(
      store,
      ToolRunner(
        registry: ToolRegistry(
          snapshot: () => {},
          mutate: (_, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          workspace: AgentWorkspace(Directory('/unused')),
        ),
        journal: ToolJournal(MemoryPersistence()),
      ),
    );
    final handed = <String>[], names = <String>[];
    final key = GlobalKey<LocalChatPanelState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            key: key,
            host: host,
            conversationId: id,
            language: 'en',
            mentionTargets: () => [_self, ..._targets],
            handOffTargets: () => _targets,
            onUserName: (name) async => names.add(name),
            onMention: (conversation, text) async {
              if (!text.startsWith('@')) return false;
              handed.add(text);
              return true;
            },
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('device-mention-menu')), findsNothing);
    await tester.enterText(find.byType(TextField), '@');
    await tester.pump();
    expect(find.byKey(const ValueKey('device-mention-menu')), findsOneWidget);
    expect(find.text('MacBook Pro'), findsOneWidget);
    expect(find.text('iPad'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '@mac');
    await tester.pump();
    expect(find.text('iPad'), findsNothing, reason: 'filtered by the prefix');
    // The menu opens in above the composer.
    await tester.pump(NovaMotion.base);
    await tester.tap(find.byKey(const ValueKey('device-mention:d-mac')));
    await tester.pump();
    expect(key.currentState!.input.text, '@MacBook Pro ');
    // It closes once picked, fading and giving its height back.
    await tester.pump(NovaMotion.base);
    await tester.pump(NovaMotion.quick);
    expect(find.byKey(const ValueKey('device-mention-menu')), findsNothing);

    await tester.enterText(find.byType(TextField), '@MacBook Pro 跑测试');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(handed, ['@MacBook Pro 跑测试']);

    // A task for that device, not this phone's name.
    await tester.enterText(find.byType(TextField), '@MacBook Pro 叫我小明');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(handed.last, '@MacBook Pro 叫我小明');
    expect(names, isEmpty);
    expect(
      store.conversation(id)['messages'],
      isEmpty,
      reason: 'the model is not asked',
    );

    // 「@本机 …」 stays with NearSide here, so the name is still taken.
    await tester.enterText(find.byType(TextField), '@本机 叫我小明');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(names, ['小明']);

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(
      (store.conversation(id)['messages'] as List).single['content'],
      'hello',
    );
  });
}
