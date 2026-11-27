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

  testWidgets('the hint sits under the first on-device reply until dismissed', (
    tester,
  ) async {
    final (store, id) = await _conversation();
    await _pump(tester, store, id, _Settings());
    expect(_key('chat.localHint:$id'), findsOneWidget);
    expect(find.textContaining('只能聊天'), findsOneWidget);
    // Below its reply.
    expect(
      tester.getTopLeft(_key('chat.localHint:$id')).dy,
      greaterThan(tester.getTopLeft(find.text('好呀，想到哪说到哪。')).dy),
    );
    await tester.tap(_key('chat.localHint.dismiss'));
    await tester.pumpAndSettle();
    expect(_key('chat.localHint:$id'), findsNothing);
    expect(store.conversation(id)['local_hint_shown'], isTrue);

    // A later on-device reply in the same conversation brings no second hint.
    await store.append(id, {
      'role': 'assistant',
      'content': '还在呢。',
      'served_by': 'local',
    });
    await tester.pumpAndSettle();
    expect(_key('chat.localHint:$id'), findsNothing);
  });

  testWidgets('once a cloud model is chosen another way the hint goes', (
    tester,
  ) async {
    final (store, id) = await _conversation();
    await _pump(tester, store, id, _Settings(local: false));
    expect(find.text('好呀，想到哪说到哪。'), findsOneWidget);
    expect(_key('chat.localHint:$id'), findsNothing);
    // Nor with no model selected at all.
    await _pump(tester, store, id, _Settings(none: true));
    expect(_key('chat.localHint:$id'), findsNothing);
  });

  testWidgets('cloud replies get no hint', (tester) async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    await store.append(id, {'role': 'user', 'content': 'hi'});
    await store.append(id, {'role': 'assistant', 'content': 'cloud reply'});
    await _pump(tester, store, id, _Settings());
    expect(find.text('cloud reply'), findsOneWidget);
    expect(_key('chat.localHint:$id'), findsNothing);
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
    expect(_key('chat.localHint:$id'), findsNothing);
    expect(store.conversation(id)['local_hint_shown'], isTrue);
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
