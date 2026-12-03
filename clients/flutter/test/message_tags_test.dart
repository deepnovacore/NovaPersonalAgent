import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/message_tags.dart';

import 'agent_core_test.dart' show MemoryPersistence;

class _Host extends AgentCoreHost {
  _Host({required super.store}) : super(settings: ModelSettings());
  void changed() => notifyListeners();
}

void main() {
  test('only known kinds come back, and other shows nothing', () {
    expect(cleanMessageTag('{"tag":"thanks"}'), 'thanks');
    expect(cleanMessageTag(' Greeting '), 'greeting');
    expect(cleanMessageTag('{"tag":"other"}'), isNull);
    expect(cleanMessageTag('{"tag":"rm -rf"}'), isNull);
    expect(cleanMessageTag('not json at all'), isNull);
  });

  test('the message is tagged once it is stored', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    final host = _Host(store: store);
    addTearDown(host.dispose);
    final asked = <String>[];
    final reply = Completer<String>();
    final tagger = MessageTagger(
      host,
      model: (messages, _) {
        asked.add(messages.last['content'] as String);
        return reply.future;
      },
    );
    addTearDown(tagger.dispose);
    host
      ..busy = true
      ..activeConversationId = id
      ..pendingUserText = '谢谢你！';
    host.changed();
    host.changed();
    expect(asked, ['谢谢你！']);
    reply.complete('{"tag":"thanks"}');
    await Future<void>.delayed(Duration.zero);
    await store.append(id, {'role': 'user', 'content': '谢谢你！'});
    host
      ..pendingUserText = ''
      ..changed();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final messages = store.conversation(id)['messages'] as List;
    expect(messages.last['tag'], 'thanks');
  });

  test('no model or a slow one leaves no tag', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    await store.append(id, {'role': 'user', 'content': '你好'});
    final host = _Host(store: store);
    addTearDown(host.dispose);
    final tagger = MessageTagger(
      host,
      model: (_, _) => throw StateError('no_model'),
    );
    addTearDown(tagger.dispose);
    host
      ..busy = true
      ..activeConversationId = id
      ..pendingUserText = '你好'
      ..changed();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect((store.conversation(id)['messages'] as List).last['tag'], isNull);
  });

  testWidgets('a tagged message wears its badge', (tester) async {
    final store = ConversationStore(MemoryPersistence());
    await tester.runAsync(() async {
      await store.open();
    });
    late String id;
    await tester.runAsync(() async {
      id = await store.create();
      await store.append(id, {
        'role': 'user',
        'content': '早上好',
        'tag': 'greeting',
      });
      await store.append(id, {'role': 'assistant', 'content': '早！'});
    });
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(host: host, conversationId: id),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('👋'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('问候')), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });
}
