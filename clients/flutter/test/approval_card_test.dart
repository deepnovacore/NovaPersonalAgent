import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/approval_card.dart';
import 'package:nova_mobile/ui/connector_approval.dart';
import 'package:nova_mobile/ui/failed_send.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/pending_delete.dart';

import 'agent_core_test.dart' show MemoryPersistence;

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  testWidgets('the card says what, where and keeps raw details folded', (
    tester,
  ) async {
    var allowed = 0, denied = 0;
    await tester.pumpWidget(
      _host(
        ApprovalCard(
          ask: const ApprovalAsk(
            icon: LucideIcons.notebookPen,
            title: '在 Notion 页面末尾追加一段',
            verb: '追加',
            facts: [('位置', '「周会记录」')],
            details: [('工具', 'notion.append')],
          ),
          language: 'zh',
          onAllow: () => allowed++,
          onDeny: () => denied++,
        ),
      ),
    );
    expect(find.text('在 Notion 页面末尾追加一段'), findsOneWidget);
    expect(find.text('追加'), findsOneWidget);
    expect(find.text('notion.append', findRichText: true), findsNothing);
    await tester.tap(find.byKey(const ValueKey('approval.details')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('approval.details.body')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('approval.allow')));
    await tester.tap(find.byKey(const ValueKey('approval.deny')));
    expect((allowed, denied), (1, 1));
  });

  testWidgets('while the answer is on its way the buttons rest', (
    tester,
  ) async {
    var allowed = 0;
    await tester.pumpWidget(
      _host(
        ApprovalCard(
          ask: const ApprovalAsk(
            icon: LucideIcons.globe,
            title: '在 example.com 提交「下单」',
            verb: '提交',
          ),
          language: 'zh',
          busy: true,
          onAllow: () => allowed++,
          onDeny: () {},
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('approval.allow')));
    expect(allowed, 0);
    expect(find.text('正在送达…'), findsOneWidget);
  });

  test('a tool without its own wording shows its name, raw args in 详情', () {
    final ask = approvalAskFor('device_run_task', {'goal': '打开小红书'}, 'zh');
    expect(ask.title, '操作手机');
    expect(ask.details, contains(('goal', '打开小红书')));
    expect(ask.title, isNot(contains('{')));
  });

  testWidgets('a failed message offers resend and copy', (tester) async {
    var resent = 0;
    await tester.pumpWidget(
      _host(
        FailedSend(
          text: '把周报模板发我一份',
          language: 'zh',
          onResend: () => resent++,
          onCopy: () {},
        ),
      ),
    );
    expect(find.text('没发出去'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('failed.resend')));
    expect(resent, 1);
  });

  testWidgets('a send that just failed turns into the failed bubble in place', (
    tester,
  ) async {
    Widget build({bool sending = false, bool arrive = true}) => _host(
      FailedSend(
        key: const ValueKey('unsent'),
        text: '把周报模板发我一份',
        language: 'zh',
        arrive: () => arrive,
        sending: sending,
        onResend: () {},
        onCopy: () {},
      ),
    );
    await tester.pumpWidget(build());
    final sent = tester.getSize(find.byKey(const ValueKey('unsent'))).height;
    await tester.pump();
    await tester.pump(NovaMotion.base ~/ 2);
    // The row is opening under the same bubble.
    final mid = tester.getSize(find.byKey(const ValueKey('unsent'))).height;
    expect(mid, greaterThan(sent));
    await tester.pumpAndSettle();
    expect(find.text('没发出去'), findsOneWidget);
    // Resending, the row says so in its place.
    await tester.pumpWidget(build(sending: true, arrive: false));
    // The spinner keeps going: wait out the crossfade, not the spinner.
    await tester.pump(NovaMotion.base);
    expect(find.text('发送中'), findsOneWidget);
    expect(find.text('没发出去'), findsNothing);
  });

  testWidgets('a cleared container shows again once the clear is written', (
    tester,
  ) async {
    final pending = PendingDelete();
    addTearDown(pending.dispose);
    final key = conversationClearKey('main');
    pending.delete(key, () async {}, reveal: true);
    expect(pending.isHidden(key), isTrue);
    await pending.flush();
    expect(pending.isHidden(key), isFalse);
  });

  test('a clear takes only what was there when asked', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    await store.append(id, {'role': 'user', 'content': 'old'});
    final taken = {
      for (final m in store.conversation(id)['messages'] as List)
        ?messageClearKey(m as Map),
    };
    // A scheduled result arrives inside the undo window.
    await store.append(id, {'role': 'assistant', 'content': 'arrived later'});
    await store.clearConversation(id, only: taken);
    final left = store.conversation(id)['messages'] as List;
    expect(left.map((m) => m['content']), ['arrived later']);
  });

  test('details carry every character of what is approved', () {
    final long = 'x' * 500;
    final ask = approvalAskFor('shell_run', {'command': long}, 'zh');
    expect(ask.details, contains(('command', long)));
  });

  test('a synced message sharing a time but not an id survives a clear', () {
    const time = '2026-12-07T08:00:00.000Z';
    final taken = {
      ?messageClearKey({'id': 'a', 'time': time}),
    };
    expect(keptAfterClear({'id': 'a', 'time': time}, taken), isFalse);
    expect(keptAfterClear({'id': 'b', 'time': time}, taken), isTrue);
  });
}
