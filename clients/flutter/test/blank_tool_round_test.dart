import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/tool_step.dart';
import 'package:nova_mobile/ui/tool_timeline.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'local_chat_preview_test.dart' show PreviewWorkspace;

void main() {
  testWidgets('tool rounds whose text is only whitespace draw no empty card', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    await store.append(id, {'role': 'user', 'content': '比一下价格'});
    for (var round = 0; round < 2; round++) {
      await store.append(id, {
        'role': 'assistant',
        'content': round == 0 ? '\n\n' : ' \n',
        'tool_calls': [
          {
            'id': 'call-$round',
            'function': {'name': 'web_search', 'arguments': '{}'},
          },
        ],
      });
      await store.append(id, {
        'role': 'tool',
        'tool_call_id': 'call-$round',
        'tool_name': 'web_search',
        'content': jsonEncode({'status': 'completed', 'data': {}}),
      });
    }
    await store.append(id, {'role': 'assistant', 'content': '拼多多最便宜。'});
    final host = AgentCoreHost(
      store: store,
      settings: ModelSettings(),
      tools: ToolRunner(
        registry: ToolRegistry(
          snapshot: () => {},
          mutate: (input, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          workspace: PreviewWorkspace(),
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
    // Only the answer has a card; both rounds' steps sit on it as one run.
    final cards = find.byKey(const ValueKey('reply.bubble'));
    expect(cards, findsOneWidget);
    expect(
      find.descendant(
        of: cards,
        matching: find.text('拼多多最便宜。', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate((w) => w is ToolStepChip || w is ToolTimeline),
      findsOneWidget,
    );
  });
}
