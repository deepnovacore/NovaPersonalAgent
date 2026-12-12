import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/call/call_card.dart';
import 'package:nova_mobile/call/call_controller.dart';
import 'package:nova_mobile/call/call_task.dart';
import 'package:nova_mobile/ui/theme.dart';

import 'fixtures/call_fakes.dart';

String zh(String zh, String en) => zh;

Map<String, dynamic> stored(CallOutcome outcome, {String callee = '海底捞'}) => {
  ...outcome.toToolResult(),
  'callee': callee,
};

Future<void> show(WidgetTester tester, Widget card) => tester.pumpWidget(
  MaterialApp(
    theme: novaTheme(),
    home: Scaffold(body: ListView(children: [card])),
  ),
);

void main() {
  group('a finished call', () {
    final done = stored(
      CallOutcome(
        CallStatus.completed,
        reason: 'agent_hangup',
        connectedMs: 44700,
        result: '今晚六点有位',
        transcript: [
          CallCaption(true, '您好，我是 AI 助理'),
          CallCaption(false, '您好，请讲', at: const Duration(seconds: 9)),
        ],
      ),
    );

    testWidgets('shows who, how it ended and how long', (tester) async {
      await show(tester, CallCard(state: CallCardState.fromResult(done, zh)!));
      expect(find.text('打电话'), findsOneWidget);
      expect(find.textContaining('海底捞'), findsOneWidget);
      expect(find.textContaining('通话结束'), findsOneWidget);
      expect(find.text('00:44'), findsOneWidget);
      // NearSide's reply says the result; the card does not repeat it.
      expect(find.textContaining('今晚六点有位'), findsNothing);
      expect(find.byKey(const ValueKey('callCard.hangUp')), findsNothing);
    });

    testWidgets('the transcript opens with speakers and times', (tester) async {
      await show(tester, CallCard(state: CallCardState.fromResult(done, zh)!));
      await tester.tap(find.byKey(const ValueKey('callCard.transcript')));
      await tester.pumpAndSettle();
      expect(find.text('通话 00:44 · 通话结束'), findsOneWidget);
      expect(find.text('NearSide · 00:00'), findsOneWidget);
      expect(find.text('对方 · 00:09'), findsOneWidget);
      expect(find.text('您好，请讲'), findsOneWidget);
    });

    testWidgets('no answer offers a retry and has no transcript', (
      tester,
    ) async {
      await show(
        tester,
        CallCard(
          state: CallCardState.fromResult(
            stored(const CallOutcome(CallStatus.unanswered)),
            zh,
          )!,
        ),
      );
      expect(find.textContaining('没人接'), findsOneWidget);
      expect(find.text('可以晚点再让我打，或者换一家。'), findsOneWidget);
      expect(find.byKey(const ValueKey('callCard.transcript')), findsNothing);
      expect(find.byKey(const ValueKey('callCard.clock')), findsNothing);
    });

    test('a malformed line time drops only that time', () {
      final call = CallCardState.fromResult({
        'status': 'completed',
        'transcript': [
          {'speaker': 'nova', 'text': '您好', 'at_seconds': '9'},
        ],
      }, zh)!;
      expect(call.transcript.single.text, '您好');
      expect(call.transcript.single.at, isNull);
    });

    testWidgets('a setup failure leads to the calls settings', (tester) async {
      var opened = 0;
      await show(
        tester,
        CallCard(
          state: CallCardState.fromResult(
            stored(
              const CallOutcome(
                CallStatus.failed,
                reason: 'helper_unavailable',
              ),
            ),
            zh,
          )!,
          onSetUp: () => opened++,
        ),
      );
      expect(find.text('手机操作助手没有连接。'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('callCard.setUp')));
      expect(opened, 1);
    });

    testWidgets('a failure the owner cannot fix has no setup button', (
      tester,
    ) async {
      await show(
        tester,
        CallCard(
          state: CallCardState.fromResult(
            stored(
              const CallOutcome(CallStatus.failed, reason: 'invalid_number'),
            ),
            zh,
          )!,
          onSetUp: () {},
        ),
      );
      expect(find.text('这个号码无法拨打。'), findsOneWidget);
      expect(find.byKey(const ValueKey('callCard.setUp')), findsNothing);
    });

    test('a result that is not a call has no card', () {
      expect(CallCardState.fromResult({'error': 'x'}, zh), isNull);
    });
  });

  group('a call in progress', () {
    testWidgets('shows the newest line, hangs up and reopens the sheet', (
      tester,
    ) async {
      var hungUp = 0, opened = 0;
      await show(
        tester,
        CallCard(
          state: CallCardState(
            callee: '海底捞',
            status: '通话中',
            live: true,
            canHangUp: true,
            talkingSince: DateTime.now().subtract(const Duration(seconds: 7)),
            latest: const CallLine(agent: false, text: '六点有位子'),
          ),
          onHangUp: () => hungUp++,
          onOpen: () => opened++,
        ),
      );
      expect(find.text('00:07'), findsOneWidget);
      expect(find.text('对方：六点有位子'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('callCard.hangUp')));
      expect(hungUp, 1);
      await tester.tap(find.byKey(const ValueKey('callCard.open')));
      expect(opened, 1);
      // The ticking clock stops with the card.
      await tester.pumpWidget(const SizedBox());
    });

    test('an earlier call or an answered one is never the live card', () {
      final calls = CallController(
        platform: FakeCallPlatform(),
        createProvider: () async => FakeVoiceProvider(),
        present: () {},
      );
      calls.outcome = const CallOutcome(CallStatus.completed);
      expect(CallCardState.fromController(calls, zh), isNull);
      expect(calls.placedCall, isNull);
    });

    test('follows the controller from confirmation to the call', () async {
      final platform = FakeCallPlatform();
      final calls = CallController(
        platform: platform,
        createProvider: () async => FakeVoiceProvider(),
        present: () {},
      );
      unawaited(
        calls.request({'number': '+15555550100', 'goal': '订位', 'callee': '小店'}),
      );
      await settle();
      var call = CallCardState.fromController(calls, zh)!;
      expect(call.callee, '小店');
      expect(call.status, '等你确认');
      expect(call.canHangUp, isFalse);

      calls.confirm(calls.proposal!.task);
      await settle();
      platform.push('audio_ready');
      await settle();
      call = CallCardState.fromController(calls, zh)!;
      expect(call.status, '通话中');
      expect(call.canHangUp, isTrue);
      expect(call.talkingSince, isNotNull);

      await calls.session!.hangup();
      platform.push('ended', {'reason': 'local_hangup'});
      await settle();
      // The ended call is the stored result's card now, not a live one.
      expect(calls.outcome, isNotNull);
      expect(CallCardState.fromController(calls, zh), isNull);
    });
  });
}
