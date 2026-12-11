import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'local_chat_preview_test.dart' show PreviewWorkspace;

// The message that handed a task over gives way to its timeline only while
// that timeline is drawn; a task ended without steps seen keeps its words.
void main() {
  for (final shown in [true, false]) {
    testWidgets('hand-over words ${shown ? 'give way to' : 'stay without'} '
        'the timeline', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      await store.append(id, {'role': 'user', 'content': '@Mac 升级依赖'});
      await store.append(id, {
        'role': 'assistant',
        'content': '已交给 Mac',
        'space_task': 't1',
      });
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
            body: LocalChatPanel(
              host: host,
              conversationId: id,
              timelineTasks: () => shown ? const ['t1'] : const [],
              taskTimeline: (task) => Text('timeline:$task'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('timeline:t1'), shown ? findsOneWidget : findsNothing);
      expect(
        find.text('已交给 Mac', findRichText: true),
        shown ? findsNothing : findsOneWidget,
      );
    });
  }
}
