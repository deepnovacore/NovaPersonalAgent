import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/app_link_card.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'local_chat_preview_test.dart' show PreviewWorkspace;

/// A turn that opened Apple Maps on the user's say-so.
Future<(ConversationStore, String)> _conversation(
  String reply, {
  String status = 'handoff_requested',
}) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  await store.append(id, {'role': 'user', 'content': '导航到深圳体育馆'});
  await store.append(id, {
    'role': 'assistant',
    'content': '',
    'tool_calls': [
      {
        'id': 'call-open',
        'function': {
          'name': 'maps_open',
          'arguments': jsonEncode({
            'latitude': 22.5531,
            'longitude': 114.0566,
            'name': '深圳体育馆',
            'mode': 'directions',
          }),
        },
      },
    ],
  });
  await store.append(id, {
    'role': 'tool',
    'tool_call_id': 'call-open',
    'tool_name': 'maps_open',
    'content': jsonEncode({
      'status': 'completed',
      'data': {'status': status},
    }),
  });
  await store.append(id, {'role': 'assistant', 'content': reply});
  return (store, id);
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    ConversationStore store,
    String id,
  ) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    final host = AgentCoreHost(
      store: store,
      settings: ModelSettings(),
      tools: ToolRunner(
        registry: ToolRegistry(
          snapshot: () => {},
          mutate: (input, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          workspace: PreviewWorkspace(),
        ),
        journal: ToolJournal(MemoryPersistence()),
      ),
    );
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: LocalChatPanel(host: host, conversationId: id, language: 'zh'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('opening Apple Maps leaves a route card under the reply', (
    tester,
  ) async {
    final (store, id) = await _conversation('已在 Apple 地图里发起去深圳体育馆的驾车导航。');
    await pump(tester, store, id);
    final card = find.byType(AppLinkCard);
    expect(card, findsOneWidget);
    expect(
      find.descendant(of: card, matching: find.text('深圳体育馆')),
      findsNWidgets(2),
    );
    expect(
      find.descendant(of: card, matching: find.text('我的位置')),
      findsOneWidget,
    );
  });

  testWidgets('a reply that links the same place shows one card', (
    tester,
  ) async {
    final (store, id) = await _conversation(
      '已为你打开导航。\nhttps://maps.apple.com/?daddr=22.5532,114.0567&q=%E6%B7%B1%E5%9C%B3%E4%BD%93%E8%82%B2%E9%A6%86&dirflg=d',
    );
    await pump(tester, store, id);
    expect(find.byType(AppLinkCard), findsOneWidget);
  });

  testWidgets('a hand-off that did not happen leaves no card', (tester) async {
    final (store, id) = await _conversation('没能打开地图。', status: 'declined');
    await pump(tester, store, id);
    expect(find.byType(AppLinkCard), findsNothing);
  });
}
