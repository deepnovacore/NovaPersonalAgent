import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/proactive_inbox.dart';

import '../agent_chat_test.dart' show FakeNative;
import '../agent_core_test.dart' show MemoryPersistence;
import '../chat_copy_clear_test.dart' show hold, dismissMenu;

class _Model extends ModelClient {
  final requests = <List<Map<String, dynamic>>>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    requests.add(messages);
    yield {'content': 'fresh answer'};
  }
}

final _envelope = {
  'v': 1,
  'kind': 'task_result',
  'source': {'type': 'schedule', 'id': 's1', 'title': '晨报'},
  'admission': 'exempt',
  'urgency': 'normal',
};

List<Map> _messages(ConversationStore store) =>
    (store.conversation(ConversationStore.mainId)['messages'] as List)
        .cast<Map>();

Future<ConversationStore> _answered() async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  await store.ensureMain();
  await store.append(ConversationStore.mainId, {
    'role': 'user',
    'content': 'question',
  });
  await store.append(ConversationStore.mainId, {
    'role': 'assistant',
    'content': 'answer',
  });
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  for (final showProcess in [true, false]) {
    testWidgets('a result that arrived after the reply is not the turn\'s '
        'reply and survives regenerating it (process $showProcess)', (
      tester,
    ) async {
      final store = await _answered();
      await deliverProactive(
        store,
        id: 'scheduled-result:r1',
        text: '晨报\nmorning brief',
        envelope: _envelope,
      );
      final settings = ModelSettings(native: FakeNative());
      await settings.save(
        endpoint: 'https://api.example.com/v1',
        model: 'm',
        key: 'secret',
      );
      final model = _Model();
      final host = AgentCoreHost(
        store: store,
        settings: settings,
        clientFactory: () => model,
      );
      addTearDown(host.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalChatPanel(
              host: host,
              conversationId: ConversationStore.mainId,
              language: 'en',
              showProcess: showProcess,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The proactive message copies but offers no regenerate.
      await hold(tester, find.textContaining('morning brief'));
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Regenerate'), findsNothing);
      await dismissMenu(tester);

      // The real reply still regenerates; the proactive message stays.
      await hold(tester, find.text('answer'), 'Regenerate');
      expect(model.requests, hasLength(1));
      expect(_messages(store).map((m) => m['content']).toList(), [
        '晨报\nmorning brief',
        'question',
        'fresh answer',
      ]);
      expect(
        _messages(store).where((m) => m['id'] == 'scheduled-result:r1'),
        hasLength(1),
      );
    });
  }

  test(
    'truncation keeps proactive messages and never takes one as the reply',
    () async {
      final store = await _answered();
      await deliverProactive(store, id: 'p1', text: 'one', envelope: _envelope);
      await deliverProactive(store, id: 'p2', text: 'two', envelope: _envelope);
      final reply = _messages(
        store,
      ).firstWhere((m) => m['content'] == 'answer');
      await store.truncateForRegeneration(
        ConversationStore.mainId,
        reply['time'] as String,
      );
      expect(_messages(store).map((m) => m['id']), ['p1', 'p2']);

      await store.append(ConversationStore.mainId, {
        'role': 'user',
        'content': 'q2',
      });
      await deliverProactive(
        store,
        id: 'p3',
        text: 'three',
        envelope: _envelope,
      );
      await expectLater(
        store.truncateForRegeneration(
          ConversationStore.mainId,
          _messages(store).last['time'] as String,
        ),
        throwsStateError,
      );
    },
  );
}
