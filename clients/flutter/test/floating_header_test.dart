import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/home_header.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/theme.dart';

import 'agent_core_test.dart' show MemoryPersistence;

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('the chat header floats: messages start below it, fade under '
      'it, and the pet folds into a pill once they scroll', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    for (var i = 0; i < 30; i++) {
      await store.append(id, {
        'role': i.isEven ? 'user' : 'assistant',
        'content': 'message $i',
      });
    }
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    final collapsed = ValueNotifier(false);
    addTearDown(collapsed.dispose);
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            padding: EdgeInsets.only(top: 47),
            viewPadding: EdgeInsets.only(top: 47),
          ),
          child: Scaffold(
            extendBodyBehindAppBar: true,
            appBar: NovaHomeHeader(
              avatar: avatar,
              leading: SettingsKey(onPressed: () => tapped++),
              onCall: () {},
              collapsed: collapsed,
            ),
            body: LocalChatPanel(
              host: host,
              conversationId: id,
              headerCollapsed: collapsed,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat.fade')), findsOneWidget);

    // At the top, the first message sits below the full header.
    final list = find.byType(Scrollable).first;
    await tester.drag(list, const Offset(0, 4000));
    await tester.pumpAndSettle();
    expect(collapsed.value, isFalse);
    expect(find.byKey(const ValueKey('home.pill')), findsNothing);
    final first = tester.getTopLeft(find.text('message 0', findRichText: true));
    expect(first.dy, greaterThanOrEqualTo(47 + novaHomeHeaderHeight));

    // Scrolled, the pet folds into the pill; the keys still work.
    await tester.drag(list, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(collapsed.value, isTrue);
    expect(find.byKey(const ValueKey('home.pill')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('home.settings')));
    expect(tapped, 1);
    expect(tester.takeException(), isNull);
  });
}
