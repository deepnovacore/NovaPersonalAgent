import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/space/space_storage.dart';

import 'agent_core_test.dart' show MemoryPersistence;

class _Settings extends ModelSettings {
  _Settings(this.thinking);
  final ThinkingLevel thinking;

  @override
  Future<ModelConfiguration?> read() async => ModelConfiguration(
    endpoint: 'https://model.example/v1',
    model: 'cloud',
    key: 'k',
    thinking: thinking,
  );
}

Future<(ConversationStore, String)> _conversation({bool tools = true}) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  await store.append(id, {'role': 'user', 'content': '画一只骑车的鹈鹕'});
  if (tools) {
    await store.append(id, {
      'role': 'assistant',
      'content': '',
      'tool_calls': [
        {
          'id': 'c1',
          'type': 'function',
          'function': {'name': 'file_write', 'arguments': '{}'},
        },
      ],
    });
    await store.append(id, {
      'role': 'tool',
      'tool_call_id': 'c1',
      'tool_name': 'file_write',
      'content': '{"status":"completed"}',
    });
  }
  await store.append(id, {'role': 'assistant', 'content': '做好了。'});
  return (store, id);
}

Future<void> _pump(
  WidgetTester tester,
  ConversationStore store,
  String id,
  ModelSettings settings, {
  VoidCallback? onTuneThinking,
}) async {
  final host = AgentCoreHost(store: store, settings: settings);
  addTearDown(host.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LocalChatPanel(
          host: host,
          conversationId: id,
          language: 'zh',
          onTuneThinking: onTuneThinking ?? () {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
  });

  testWidgets('a finished task on auto thinking offers it once per model', (
    tester,
  ) async {
    final (store, id) = await _conversation();
    var opened = 0;
    await _pump(
      tester,
      store,
      id,
      _Settings(ThinkingLevel.auto),
      onTuneThinking: () => opened++,
    );
    expect(_key('chat.thinkingHint'), findsOneWidget);
    await tester.tap(_key('chat.thinkingHint.adjust'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(_key('chat.thinkingHint'), findsNothing);
    expect(store.thinkingHintSeen('https://model.example/v1|cloud'), true);
  });

  testWidgets('closing it ends it', (tester) async {
    final (store, id) = await _conversation();
    await _pump(tester, store, id, _Settings(ThinkingLevel.off));
    await tester.tap(_key('chat.thinkingHint.dismiss'));
    await tester.pumpAndSettle();
    expect(_key('chat.thinkingHint'), findsNothing);
  });

  testWidgets('no hint for plain chat or a model already thinking', (
    tester,
  ) async {
    final (chat, chatId) = await _conversation(tools: false);
    await _pump(tester, chat, chatId, _Settings(ThinkingLevel.auto));
    expect(_key('chat.thinkingHint'), findsNothing);
    final (task, taskId) = await _conversation();
    await _pump(tester, task, taskId, _Settings(ThinkingLevel.medium));
    expect(_key('chat.thinkingHint'), findsNothing);
  });
}
