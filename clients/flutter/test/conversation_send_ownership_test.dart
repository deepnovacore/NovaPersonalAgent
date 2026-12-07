import 'dart:async';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/failed_send.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

class DelayedSettings extends ModelSettings {
  final gate = Completer<ModelConfiguration?>();
  @override
  Future<ModelConfiguration?> read() => gate.future;
}

class RecordingHost extends AgentCoreHost {
  RecordingHost(ConversationStore store)
    : super(store: store, settings: ModelSettings());
  int cancellations = 0;
  @override
  void cancel() {
    cancellations++;
  }
}

class PlainReplySettings extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => ModelConfiguration(
    endpoint: 'https://example.com/v1',
    model: 'test',
    key: 'synthetic',
  );
}

class PlainReplyClient extends ModelClient {
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration config,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    yield {'content': 'Still here while your task runs'};
  }
}

void main() {
  test(
    'phone held by a background task does not block plain main conversation',
    () async {
      final store = ConversationStore(MemoryLifePersistence());
      await store.open();
      await store.ensureMain();
      final host = AgentCoreHost(
        store: store,
        settings: PlainReplySettings(),
        clientFactory: PlainReplyClient.new,
      )..deviceHeldByOther = () => true;
      try {
        await host.send(ConversationStore.mainId, 'Are you still here?');
        expect(host.error, isNull);
        expect(
          (store.conversation(ConversationStore.mainId)['messages'] as List)
              .last['content'],
          'Still here while your task runs',
        );
        expect(host.busy, false);
      } finally {
        host.dispose();
      }
    },
  );

  testWidgets(
    'sending in another chat does not stop a busy task or lose draft',
    (tester) async {
      final store = ConversationStore(MemoryLifePersistence());
      await store.open();
      final first = await store.create(), second = await store.create();
      final host = RecordingHost(store)
        ..busy = true
        ..activeConversationId = first;
      final key = GlobalKey<LocalChatPanelState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalChatPanel(
              key: key,
              host: host,
              conversationId: second,
              language: 'en',
            ),
          ),
        ),
      );
      key.currentState!.input.text = 'Keep for later';
      await tester.pump();
      expect(find.byTooltip('Stop'), findsNothing);
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      expect(host.cancellations, 0);
      expect(key.currentState!.input.text, 'Keep for later');
      expect(find.textContaining('Another task is running'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      host.dispose();
    },
  );

  testWidgets('a failed send stays in its own chat after switching chats', (
    tester,
  ) async {
    final store = ConversationStore(MemoryLifePersistence());
    await store.open();
    final first = await store.create(), second = await store.create();
    final settings = DelayedSettings();
    final host = AgentCoreHost(store: store, settings: settings);
    final key = GlobalKey<LocalChatPanelState>();
    Widget panel(String id) => MaterialApp(
      home: Scaffold(
        body: LocalChatPanel(
          key: key,
          host: host,
          conversationId: id,
          language: 'en',
        ),
      ),
    );
    await tester.pumpWidget(panel(first));
    key.currentState!.input.text = 'Original request';
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    await tester.pumpWidget(panel(second));
    settings.gate.complete(null);
    await tester.pumpAndSettle();
    expect(key.currentState!.input.text, isEmpty);
    expect(find.byType(FailedSend), findsNothing);
    await tester.pumpWidget(panel(first));
    await tester.pump();
    // It stays in the chat it was sent from, ready to resend.
    expect(key.currentState!.input.text, isEmpty);
    expect(find.widgetWithText(FailedSend, 'Original request'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
  });
  testWidgets('voice completion cannot clear identical text in another chat', (
    tester,
  ) async {
    final store = ConversationStore(MemoryLifePersistence());
    await store.open();
    final first = await store.create(), second = await store.create();
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    final gate = Completer<void>();
    final key = GlobalKey<LocalChatPanelState>();
    Widget panel(String id) => MaterialApp(
      home: Scaffold(
        body: LocalChatPanel(
          key: key,
          host: host,
          conversationId: id,
          language: 'en',
          onVoiceText: (_) => gate.future,
        ),
      ),
    );
    await tester.pumpWidget(panel(first));
    key.currentState!.input.text = 'Same text';
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpWidget(panel(second));
    key.currentState!.input.text = 'Same text';
    gate.complete();
    await tester.pump();
    expect(key.currentState!.input.text, 'Same text');
    await tester.pumpWidget(panel(first));
    expect(key.currentState!.input.text, isEmpty);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
  });
}
