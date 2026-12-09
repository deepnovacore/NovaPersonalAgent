import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/conversation_home.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:nova_mobile/ui/pending_delete.dart';

import 'agent_chat_test.dart' show FakeNative;
import 'agent_core_test.dart' show MemoryPersistence;
import 'chat_copy_clear_test.dart' show hold;

class _Model extends ModelClient {
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    yield {'content': 'unused'};
  }
}

Future<ModelSettings> _settings() async {
  final settings = ModelSettings(native: FakeNative());
  await settings.save(
    endpoint: 'https://api.example.com/v1',
    model: 'm',
    key: 'secret',
  );
  return settings;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<(ConversationStore, String, AgentCoreHost)> chat(
    WidgetTester tester,
    MemoryPersistence persistence,
  ) async {
    final store = ConversationStore(persistence);
    await store.open();
    final id = await store.create();
    await store.append(id, {'role': 'user', 'content': 'first question'});
    await store.append(id, {'role': 'assistant', 'content': 'first answer'});
    await store.append(id, {'role': 'user', 'content': 'second question'});
    await store.append(id, {'role': 'assistant', 'content': 'second answer'});
    final host = AgentCoreHost(
      store: store,
      settings: await _settings(),
      clientFactory: _Model.new,
    );
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(host: host, conversationId: id, language: 'en'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (store, id, host);
  }

  testWidgets('deleting a message hides it, for good, and keeps the history', (
    tester,
  ) async {
    final persistence = MemoryPersistence();
    final (store, id, host) = await chat(tester, persistence);
    final before = jsonEncode(store.conversation(id)['messages']);

    await hold(tester, find.text('first answer'));
    expect(find.byKey(const ValueKey('message.copy')), findsOneWidget);
    expect(find.byKey(const ValueKey('message.delete')), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(find.text('first answer'), findsNothing);
    expect(find.text('second answer'), findsOneWidget);
    expect(find.text('Message deleted'), findsOneWidget);
    // Written only once the undo window is over.
    expect(store.hiddenMessageIds(id), isEmpty);
    await tester.pump(PendingDelete.defaultWindow + const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('first answer'), findsNothing);
    expect(store.hiddenMessageIds(id), hasLength(1));
    expect(jsonEncode(store.conversation(id)['messages']), before);

    // A store opened anew still hides it, and the history is whole.
    final reopened = ConversationStore(persistence);
    await tester.runAsync(reopened.open);
    expect(reopened.hiddenMessageIds(id), store.hiddenMessageIds(id));
    expect(jsonEncode(reopened.conversation(id)['messages']), before);
    expect(
      (reopened.conversation(id)['messages'] as List).map((m) => m['content']),
      contains('first answer'),
    );
  });

  testWidgets('undo brings the message back and writes nothing', (
    tester,
  ) async {
    final (store, id, _) = await chat(tester, MemoryPersistence());
    await hold(tester, find.text('second question'), 'Delete');
    expect(find.text('second question'), findsNothing);
    await tester.tap(find.byKey(NovaFloatingNotice.actionKey));
    await tester.pumpAndSettle();
    expect(find.text('second question'), findsOneWidget);
    await tester.pump(PendingDelete.defaultWindow + const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('second question'), findsOneWidget);
    expect(store.hiddenMessageIds(id), isEmpty);
  });

  testWidgets('no delete while a reply is being written here', (tester) async {
    final (_, id, host) = await chat(tester, MemoryPersistence());
    host.busy = true;
    host.activeConversationId = id;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(host: host, conversationId: id, language: 'en'),
        ),
      ),
    );
    // A running turn animates: pump a while instead of settling.
    await tester.pump();
    await tester.longPress(find.text('first answer'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Copy'), findsOneWidget);
    expect(find.byKey(const ValueKey('message.delete')), findsNothing);
    host.busy = false;
    await tester.pumpWidget(const SizedBox());
  });

  test('hideMessage and unhideMessage keep messages as they are', () async {
    final persistence = MemoryPersistence();
    final store = ConversationStore(persistence);
    await store.open();
    final id = await store.create();
    await store.append(id, {'role': 'user', 'content': 'q'});
    await store.append(id, {'role': 'assistant', 'content': 'a'});
    final messages = jsonEncode(store.conversation(id)['messages']);
    final ids = [
      for (final m in store.conversation(id)['messages'] as List)
        m['id'] as String,
    ];
    await store.hideMessage(id, ids);
    expect(store.hiddenMessageIds(id), ids.toSet());
    await store.unhideMessage(id, [ids.first]);
    expect(store.hiddenMessageIds(id), {ids.last});
    final reopened = ConversationStore(persistence);
    await reopened.open();
    expect(reopened.hiddenMessageIds(id), {ids.last});
    await reopened.unhideMessage(id, [ids.last]);
    expect(reopened.conversation(id).containsKey('hidden_message_ids'), false);
    expect(jsonEncode(reopened.conversation(id)['messages']), messages);
  });

  test('a reply takes the steps of its turn along, not a call', () {
    final messages = <Map>[
      {'role': 'user', 'id': 'u0', 'content': 'earlier'},
      {'role': 'assistant', 'id': 'r0', 'content': 'earlier answer'},
      {'role': 'user', 'id': 'u', 'content': 'weather and call'},
      {
        'role': 'assistant',
        'id': 'e',
        'content': '',
        'tool_calls': [
          {'id': 'c1'},
        ],
      },
      {'role': 'tool', 'id': 't', 'tool_call_id': 'c1', 'content': 'sunny'},
      {
        'role': 'tool',
        'id': 'call',
        'tool_name': 'phone_call',
        'content': '{}',
      },
      {'role': 'assistant', 'id': 'r', 'content': 'Sunny, called.'},
    ];
    expect(hiddenWithReply(messages, 'r'), ['t', 'e']);
    expect(hiddenWithReply(messages, 'r0'), isEmpty);
    expect(hiddenWithReply(messages, 'u'), isEmpty);
    expect(hiddenWithReply(messages, 'call'), isEmpty);
  });

  test('a clear keeps hidden only the messages it left', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    for (final text in ['a', 'b', 'c']) {
      await store.append(id, {'role': 'user', 'content': text});
    }
    final messages = (store.conversation(id)['messages'] as List).cast<Map>();
    final ids = [for (final m in messages) m['id'] as String];
    await store.hideMessage(id, [ids[0], ids[2]]);
    await store.clearConversation(
      id,
      only: {messageClearKey(messages[0])!, messageClearKey(messages[1])!},
    );
    expect(store.hiddenMessageIds(id), {ids[2]});
    await store.clearConversation(id);
    expect(store.conversation(id).containsKey('hidden_message_ids'), false);
  });

  testWidgets('the task list neither names nor previews a deleted message', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationHome(
            changes: ValueNotifier(0),
            conversations: () => [
              {
                'id': 'chat:a',
                'messages': [
                  {'id': 'u1', 'role': 'user', 'content': 'first ask'},
                  {'id': 'u2', 'role': 'user', 'content': 'second ask'},
                  {'id': 'r1', 'role': 'assistant', 'content': 'kept reply'},
                  {'id': 'r2', 'role': 'assistant', 'content': 'gone reply'},
                ],
                'hidden_message_ids': ['u1', 'r2'],
              },
            ],
            showSchedules: false,
            onNew: null,
            onOpen: (_) {},
          ),
        ),
      ),
    );
    expect(find.textContaining('second ask'), findsOneWidget);
    expect(find.textContaining('kept reply'), findsOneWidget);
    expect(find.textContaining('first ask'), findsNothing);
    expect(find.textContaining('gone reply'), findsNothing);
  });
}
