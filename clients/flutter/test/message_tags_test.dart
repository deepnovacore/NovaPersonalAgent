import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/message_tags.dart';

import 'agent_core_test.dart' show MemoryPersistence;

ModelConfiguration _route({bool local = false}) => ModelConfiguration(
  endpoint: local ? localModelEndpoint : 'https://model.invalid',
  model: 'chat',
  key: local ? '' : 'test-key',
  protocol: local ? ModelProtocol.local : ModelProtocol.chatCompletions,
);

class _Host extends AgentCoreHost {
  _Host({required super.store, bool local = false})
    : super(settings: ModelSettings()) {
    turnModel = _route(local: local);
  }
  void changed() => notifyListeners();
}

void main() {
  test('only known kinds come back, and other shows nothing', () {
    expect(cleanMessageTag('{"tag":"thanks"}'), 'thanks');
    expect(cleanMessageTag(' Greeting '), 'greeting');
    expect(cleanMessageTag('{"tag":"other"}'), isNull);
    expect(cleanMessageTag('{"tag":"rm -rf"}'), isNull);
    expect(cleanMessageTag('not json at all'), isNull);
    expect(cleanMessageTag('{"tag":"navigation"}'), 'navigation');
    expect(cleanMessageTag('{"tag":"ride"}'), 'ride');
    // Kinds no longer shown: a question or something shared is other.
    expect(cleanMessageTag('{"tag":"question"}'), isNull);
    expect(cleanMessageTag('{"tag":"share"}'), isNull);
    expect(messageTagEmoji['question'], isNull);
    expect(messageTagEmoji['share'], isNull);
    expect(messageTagEmoji['navigation'], '🧭');
    expect(messageTagEmoji['ride'], '🚕');
    // Without a JSON mode: fenced, or after its thinking.
    expect(cleanMessageTag('```json\n{"tag": "greeting"}\n```'), 'greeting');
    expect(
      cleanMessageTag('<think>用户在打招呼 {x}</think>\n{"tag":"greeting"}'),
      'greeting',
    );
  });

  test('the prompt keeps task for explicit requests and has no question', () {
    final prompt = messageTagMessages('x').first['content'] as String;
    expect(prompt, contains('navigation'));
    expect(prompt, contains('ride'));
    expect(prompt, contains('When unsure, answer other'));
    expect(prompt, isNot(contains('question,')));
    expect(prompt, isNot(contains('share (')));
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

  test('nothing is asked before the turn is routed', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    final host = _Host(store: store)..turnModel = null;
    addTearDown(host.dispose);
    var asked = 0;
    final tagger = MessageTagger(
      host,
      model: (_, _) async {
        asked++;
        return '{"tag":"thanks"}';
      },
    );
    addTearDown(tagger.dispose);
    host
      ..busy = true
      ..activeConversationId = id
      ..pendingUserText = '谢谢'
      ..changed();
    expect(asked, 0);
    // Routed on-device after all: still never asked.
    host
      ..turnModel = _route(local: true)
      ..changed();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(asked, 0);
  });

  test('an on-device conversation is never sent out for a tag', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    final host = _Host(store: store, local: true);
    addTearDown(host.dispose);
    var asked = 0;
    final tagger = MessageTagger(
      host,
      model: (_, _) async {
        asked++;
        return '{"tag":"thanks"}';
      },
    );
    addTearDown(tagger.dispose);
    host
      ..busy = true
      ..activeConversationId = id
      ..pendingUserText = '谢谢'
      ..changed();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(asked, 0);
  });

  test('a slow call is withdrawn, not just ignored', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    final host = _Host(store: store);
    addTearDown(host.dispose);
    final withdrawn = Completer<void>();
    final tagger = MessageTagger(
      host,
      timeout: const Duration(milliseconds: 5),
      model: (_, cancelled) {
        unawaited(cancelled.then((_) => withdrawn.complete()));
        return Completer<String>().future;
      },
    );
    addTearDown(tagger.dispose);
    host
      ..busy = true
      ..activeConversationId = id
      ..pendingUserText = '你好'
      ..changed();
    await withdrawn.future.timeout(const Duration(seconds: 1));
  });

  test('the same words in a later turn are asked again', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    final host = _Host(store: store, local: true);
    addTearDown(host.dispose);
    var asked = 0;
    final tagger = MessageTagger(
      host,
      model: (_, _) async {
        asked++;
        return '{"tag":"thanks"}';
      },
    );
    addTearDown(tagger.dispose);
    host
      ..busy = true
      ..activeConversationId = id
      ..turnStartedAt = DateTime(2026, 1, 1)
      ..pendingUserText = '谢谢'
      ..changed();
    expect(asked, 0);
    host
      ..turnModel = _route()
      ..turnStartedAt = DateTime(2026, 1, 2)
      ..changed();
    expect(asked, 1);
  });

  test('dispose withdraws every call in flight', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final a = await store.create(), b = await store.create();
    final host = _Host(store: store);
    addTearDown(host.dispose);
    final withdrawn = <Future<void>>[];
    final tagger = MessageTagger(
      host,
      timeout: const Duration(minutes: 1),
      model: (_, cancelled) {
        withdrawn.add(cancelled);
        return Completer<String>().future;
      },
    );
    host
      ..busy = true
      ..activeConversationId = a
      ..pendingUserText = '你好'
      ..changed()
      ..activeConversationId = b
      ..changed();
    expect(withdrawn, hasLength(2));
    tagger.dispose();
    await Future.wait(withdrawn).timeout(const Duration(seconds: 1));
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
      // Stored before question was dropped: shown without a badge.
      await store.append(id, {
        'role': 'user',
        'content': '今天下雨吗',
        'tag': 'question',
      });
      await store.append(id, {'role': 'assistant', 'content': '不下。'});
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
    expect(find.text('今天下雨吗'), findsOneWidget);
    expect(find.text('🤔'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
