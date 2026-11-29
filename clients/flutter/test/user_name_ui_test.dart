import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/persona/user_name.dart';
import 'package:nova_mobile/persona/user_name_editor.dart';
import 'package:nova_mobile/ui/home_tab_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() {
    activeUserName = '';
    UserNameStore.debugShared = null;
  });

  test('the 我的 tab and 关于你 take the name once it is known', () {
    expect(HomeTab.me.label('zh'), '我的');
    expect(aboutUserTitle('zh'), '关于你');
    activeUserName = '小雨';
    expect(HomeTab.me.label('zh'), '小雨');
    expect(aboutUserTitle('zh'), '关于小雨');
    expect(aboutUserTitle('zh', 'Alex'), '关于 Alex');
    expect(aboutUserTitle('en'), 'About 小雨');
    activeUserName = 'Alexander';
    expect(HomeTab.me.label('en'), 'Me');
  });

  testWidgets('the receipt under a saved name opens the editor', (
    tester,
  ) async {
    final names = UserNameStore();
    await names.load();
    UserNameStore.debugShared = names;
    await names.setFromChat('小雨');
    expect(names.receipt.value, '小雨');
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    await store.append(id, {'role': 'user', 'content': '我叫小雨'});
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: id,
            onUserName: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final receipt = find.byKey(const ValueKey('chat.nameReceipt'));
    expect(receipt, findsOneWidget);
    expect(
      find.descendant(of: receipt, matching: find.textContaining('以后叫你小雨')),
      findsOneWidget,
    );
    await tester.tap(receipt);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('userName.field')), '阿雨');
    await tester.tap(find.byKey(const ValueKey('userName.save')));
    await tester.pumpAndSettle();
    expect(names.name, '阿雨');
    // Edited, the receipt has done its job.
    expect(receipt, findsNothing);
  });

  testWidgets('the editor refuses markup and can forget the name', (
    tester,
  ) async {
    final names = UserNameStore();
    await names.load();
    await names.set('小雨');
    String? result = 'unset';
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await editUserName(
              context,
              store: names,
              language: 'zh',
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('userName.field')),
      '<b>小雨</b>',
    );
    await tester.tap(find.byKey(const ValueKey('userName.save')));
    await tester.pumpAndSettle();
    expect(find.text('只写名字，20 个字以内'), findsOneWidget);
    expect(names.name, '小雨');
    await tester.tap(find.byKey(const ValueKey('userName.clear')));
    await tester.pumpAndSettle();
    expect(result, '');
    expect(names.name, isEmpty);
  });
}
