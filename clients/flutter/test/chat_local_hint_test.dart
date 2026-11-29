import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/space/space_storage.dart';

import 'agent_core_test.dart' show MemoryPersistence;

class _Settings extends ModelSettings {
  _Settings({this.lastCloud = true, this.local = true, this.none = false});
  final bool lastCloud, local, none;
  int switchedBack = 0;

  @override
  Future<ModelConfiguration?> read() async => none
      ? null
      : local
      ? ModelConfiguration(
          endpoint: localModelEndpoint,
          model: iosLocalLlmId,
          key: '',
          protocol: ModelProtocol.local,
        )
      : ModelConfiguration(
          endpoint: 'https://model.example/v1',
          model: 'cloud',
          key: 'k',
        );

  @override
  Future<bool> useLastCloud() async {
    switchedBack++;
    return lastCloud;
  }
}

Future<(ConversationStore, String)> _conversation() async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  await store.append(id, {'role': 'user', 'content': '今天有点累'});
  await store.append(id, {
    'role': 'assistant',
    'content': '好呀，想到哪说到哪。',
    'served_by': 'local',
  });
  return (store, id);
}

Future<AgentCoreHost> _pump(
  WidgetTester tester,
  ConversationStore store,
  String id,
  ModelSettings settings, {
  VoidCallback? onChooseModel,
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
          onChooseModel: onChooseModel,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return host;
}

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
  });

  testWidgets('the hint floats over the composer once, until dismissed', (
    tester,
  ) async {
    final (store, id) = await _conversation();
    await _pump(tester, store, id, _Settings());
    expect(_key('chat.localHint'), findsOneWidget);
    expect(find.textContaining('不出设备'), findsOneWidget);
    // Over the composer, not in the conversation.
    expect(
      tester.getBottomLeft(_key('chat.localHint')).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byType(TextField)).dy),
    );
    expect(
      tester.getTopLeft(_key('chat.localHint')).dy,
      greaterThan(tester.getTopLeft(find.text('好呀，想到哪说到哪。')).dy),
    );
    await tester.tap(_key('chat.localHint.dismiss'));
    await tester.pumpAndSettle();
    expect(_key('chat.localHint'), findsNothing);
    expect(store.localHintSeen, isTrue);

    // Another conversation brings no second hint.
    final other = await store.create();
    await _pump(tester, store, other, _Settings());
    expect(_key('chat.localHint'), findsNothing);
  });

  testWidgets('a conversation that saw the earlier hint counts as seen', (
    tester,
  ) async {
    final persistence = MemoryPersistence()
      ..value = jsonEncode({
        'schema_version': 1,
        'conversations': [
          {
            'id': 'old',
            'backend': 'local',
            'messages': [],
            'local_hint_shown': true,
          },
        ],
      });
    final store = ConversationStore(persistence);
    await store.open();
    expect(store.localHintSeen, isTrue);
  });

  testWidgets('once a cloud model is chosen another way the hint goes', (
    tester,
  ) async {
    final (store, id) = await _conversation();
    await _pump(tester, store, id, _Settings(local: false));
    expect(find.text('好呀，想到哪说到哪。'), findsOneWidget);
    expect(_key('chat.localHint'), findsNothing);
    // Nor with no model selected at all.
    await _pump(tester, store, id, _Settings(none: true));
    expect(_key('chat.localHint'), findsNothing);
  });

  testWidgets('the hint is there before the first reply', (tester) async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    await _pump(tester, store, id, _Settings());
    expect(_key('chat.localHint'), findsOneWidget);
  });

  testWidgets('sending a message moves past the hint', (tester) async {
    final (store, id) = await _conversation();
    await _pump(tester, store, id, _Settings());
    expect(_key('chat.localHint'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '还在吗');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(store.localHintSeen, isTrue);
    // It fades out over the next frames.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_key('chat.localHint'), findsNothing);
  });

  testWidgets('switching to cloud goes back to the last cloud model', (
    tester,
  ) async {
    final (store, id) = await _conversation();
    final settings = _Settings();
    var chooser = 0;
    await _pump(tester, store, id, settings, onChooseModel: () => chooser++);
    await tester.tap(_key('chat.localHint.cloud'));
    await tester.pumpAndSettle();
    expect(settings.switchedBack, 1);
    expect(chooser, 0);
    expect(_key('chat.localHint'), findsNothing);
    expect(store.localHintSeen, isTrue);
  });

  testWidgets('with no cloud model to go back to, the model page opens', (
    tester,
  ) async {
    final (store, id) = await _conversation();
    final settings = _Settings(lastCloud: false);
    var chooser = 0;
    await _pump(tester, store, id, settings, onChooseModel: () => chooser++);
    await tester.tap(_key('chat.localHint.cloud'));
    await tester.pumpAndSettle();
    expect(settings.switchedBack, 1);
    expect(chooser, 1);
  });
}
