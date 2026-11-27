import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/call/call_card.dart';
import 'package:nova_mobile/call/call_task.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/tool_step.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

/// A conversation holding one finished call, shown in the chat panel.
Future<AgentCoreHost> pumpCall(
  WidgetTester tester, {
  required bool showProcess,
  required String? callee,
}) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  await store.append(id, {'role': 'user', 'content': '帮我订个位'});
  await store.append(id, {
    'role': 'assistant',
    'content': '',
    'tool_calls': [
      {
        'id': 'call-1',
        'type': 'function',
        'function': {
          'name': 'phone_call',
          'arguments': jsonEncode({'number': '15200000000'}),
        },
      },
    ],
  });
  await store.append(id, {
    'role': 'tool',
    'tool_call_id': 'call-1',
    'tool_name': 'phone_call',
    'content': jsonEncode({
      'untrusted': true,
      'status': 'completed',
      'data': {
        ...CallOutcome(
          CallStatus.completed,
          connectedMs: 44700,
          transcript: [CallCaption(true, '您好')],
        ).toToolResult(),
        'callee': ?callee,
      },
    }),
  });
  await store.append(id, {'role': 'assistant', 'content': '订好了。'});
  final host = AgentCoreHost(store: store, settings: FixtureSettings());
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LocalChatPanel(
          host: host,
          conversationId: id,
          language: 'zh',
          showProcess: showProcess,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return host;
}

void main() {
  for (final showProcess in [true, false]) {
    testWidgets('a stored call is a card (process shown: $showProcess)', (
      tester,
    ) async {
      final host = await pumpCall(
        tester,
        showProcess: showProcess,
        callee: '海底捞',
      );
      expect(find.byType(CallCard), findsOneWidget);
      expect(find.textContaining('海底捞'), findsOneWidget);
      expect(find.textContaining('15200000000'), findsNothing);
      expect(find.text('00:44'), findsOneWidget);
      // The card replaces the call's generic step row.
      expect(find.byType(ToolStepGroup), findsNothing);
      await tester.pumpWidget(const SizedBox());
      host.dispose();
    });
  }

  testWidgets('an older call without a callee names the number dialed', (
    tester,
  ) async {
    final host = await pumpCall(tester, showProcess: true, callee: null);
    expect(find.textContaining('15200000000'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
  });
}
