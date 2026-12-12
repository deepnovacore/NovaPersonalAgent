import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/call/call_controller.dart';
import 'package:nova_mobile/call/call_platform.dart';
import 'package:nova_mobile/call/call_sheet.dart';
import 'package:nova_mobile/call/call_task.dart';
import 'package:nova_mobile/ui/theme.dart';

import 'fixtures/call_fakes.dart';

const _number = '+15555550100123456789';

void main() {
  late FakeCallPlatform platform;
  late FakeVoiceProvider provider;
  late CallController calls;

  setUp(() {
    platform = FakeCallPlatform();
    provider = FakeVoiceProvider();
    calls = CallController(
      platform: platform,
      createProvider: () async => provider,
      present: () {},
    );
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showCallSheet(context, calls, language: 'zh'),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> propose(WidgetTester tester) async {
    await tester.runAsync(() async {
      unawaited(
        calls.request({
          'number': _number,
          'goal': '订位',
          'callee': '小店',
          'questions': ['几点有位？'],
        }),
      );
      await settle();
    });
  }

  FilledButton callButton(WidgetTester tester) =>
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, '拨打'));

  testWidgets('confirm face shows the full number and gates on readiness', (
    tester,
  ) async {
    platform.readiness = const CallReadiness(
      supported: true,
      helper: true,
      granted: false,
      phonePermission: false,
      phase: 'none',
    );
    await propose(tester);
    await open(tester);
    expect(find.text(_number), findsOneWidget);
    expect(find.text('让 NearSide 打这通电话？'), findsOneWidget);
    expect(find.text('完成通话设置'), findsOneWidget);
    expect(callButton(tester).onPressed, isNull);

    await tester.runAsync(() async {
      platform.readiness = const CallReadiness(
        supported: true,
        helper: true,
        granted: true,
        phonePermission: true,
        phase: 'ready',
      );
      await calls.refreshReadiness();
    });
    await tester.pumpAndSettle();
    expect(find.text('完成通话设置'), findsNothing);
    expect(callButton(tester).onPressed, isNotNull);
  });

  testWidgets('call button confirms with the edited goal', (tester) async {
    await propose(tester);
    await open(tester);
    await tester.enterText(find.widgetWithText(TextField, '目的'), '改订三位');
    await tester.enterText(find.widgetWithText(TextField, '称呼'), '小李');
    await tester.tap(find.widgetWithText(FilledButton, '拨打'));
    await tester.pump();
    final decision = calls.proposal!.decision;
    expect(decision.isCompleted, isTrue);
    final task = await tester.runAsync(() => decision.future);
    expect(task!.goal, '改订三位');
    expect(task.callerName, '小李');
    expect(task.number, _number);
    expect(task.callee, '小店');
  });

  testWidgets('an empty goal is not submitted', (tester) async {
    await propose(tester);
    await open(tester);
    await tester.enterText(find.widgetWithText(TextField, '目的'), '  ');
    await tester.tap(find.widgetWithText(FilledButton, '拨打'));
    await tester.pump();
    expect(calls.proposal!.decision.isCompleted, isFalse);
    expect(find.text('请填写通话目的'), findsOneWidget);
  });

  testWidgets('cancel declines and closes the sheet', (tester) async {
    await propose(tester);
    await open(tester);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(calls.proposal!.decision.isCompleted, isTrue);
    expect(
      await tester.runAsync(() => calls.proposal!.decision.future),
      isNull,
    );
    expect(find.text('让 NearSide 打这通电话？'), findsNothing);
  });

  testWidgets('result face closes and clears the outcome', (tester) async {
    calls.outcome = CallOutcome(
      CallStatus.failed,
      reason: 'busy',
      transcript: [CallCaption(true, '你好')],
    );
    await open(tester);
    expect(find.text('没打成'), findsOneWidget);
    expect(find.text('手机正在通话中。'), findsOneWidget);
    expect(find.text('你好'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(calls.outcome, isNull);
    expect(find.text('没打成'), findsNothing);
  });

  Future<void> live(WidgetTester tester) async {
    await tester.runAsync(() async {
      unawaited(calls.request({'number': _number, 'goal': '订位'}));
      await settle();
      calls.confirm(calls.proposal!.task);
      await settle();
      platform.push('audio_ready');
      await settle();
    });
    await open(tester);
  }

  testWidgets('the hint shows once local listening is unavailable', (
    tester,
  ) async {
    await live(tester);
    await tester.runAsync(() async {
      platform.push('monitor_off');
      await settle();
    });
    await tester.pump();
    expect(find.byType(SegmentedButton<CallMonitorMode>), findsNothing);
    expect(find.textContaining('听不到 NearSide'), findsOneWidget);
    await tester.runAsync(() async {
      await calls.session!.hangup();
      platform.push('ended', {'reason': 'local_hangup'});
      await settle();
    });
    await tester.pumpAndSettle(const Duration(seconds: 9));
  });

  testWidgets('a live call collapses into its card and keeps going', (
    tester,
  ) async {
    await live(tester);
    await tester.tap(find.byKey(const ValueKey('callSheet.collapse')));
    await tester.pumpAndSettle();
    expect(find.text('挂断'), findsNothing);
    expect(calls.session, isNotNull);
    await tester.runAsync(() async {
      await calls.session!.hangup();
      platform.push('ended', {'reason': 'local_hangup'});
      await settle();
    });
    await tester.pumpAndSettle(const Duration(seconds: 9));
  });

  testWidgets('back does not drop a number waiting for confirmation', (
    tester,
  ) async {
    await propose(tester);
    await open(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('让 NearSide 打这通电话？'), findsOneWidget);
    expect(calls.proposal!.decision.isCompleted, isFalse);
  });

  group('candidates', () {
    const other = '+15555550101';
    Future<void> proposeWith(WidgetTester tester, List<Map> candidates) async {
      await tester.runAsync(() async {
        unawaited(
          calls.request({
            'number': '+15555550100',
            'goal': '订位',
            'callee': '小店',
            'number_source': '高德地图',
            'candidates': candidates,
          }),
        );
        await settle();
      });
    }

    testWidgets('two candidates show both full numbers; picking one dials it', (
      tester,
    ) async {
      await proposeWith(tester, [
        {'name': '小店', 'number': '+15555550100', 'address': '一号路'},
        {'name': '分店', 'number': other},
      ]);
      await open(tester);
      expect(find.text('+15555550100'), findsOneWidget);
      expect(find.text(other), findsOneWidget);
      expect(find.text('一号路'), findsOneWidget);
      expect(find.text('号码来源：高德地图'), findsOneWidget);
      expect(callButton(tester).onPressed, isNotNull);

      await tester.tap(find.byKey(const ValueKey('candidate:$other')));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '拨打'));
      await tester.pump();
      final task = await tester.runAsync(() => calls.proposal!.decision.future);
      expect(task!.number, other);
      // The branch picked is who gets called, not the one first proposed.
      expect(task.callee, '分店');
    });

    testWidgets('the matching candidate is preselected', (tester) async {
      await proposeWith(tester, [
        {'name': '分店', 'number': other},
        {'name': '小店', 'number': '+15555550100'},
      ]);
      await open(tester);
      await tester.tap(find.widgetWithText(FilledButton, '拨打'));
      await tester.pump();
      final task = await tester.runAsync(() => calls.proposal!.decision.future);
      expect(task!.number, '+15555550100');
    });

    testWidgets('a single candidate looks like today', (tester) async {
      await proposeWith(tester, [
        {'name': '小店', 'number': '+15555550100'},
      ]);
      await open(tester);
      expect(find.text('选择要拨打的号码'), findsNothing);
      expect(find.text('+15555550100'), findsOneWidget);
    });

    testWidgets('the call button waits for readiness with candidates', (
      tester,
    ) async {
      platform.readiness = const CallReadiness(
        supported: true,
        helper: true,
        granted: false,
        phonePermission: false,
        phase: 'none',
      );
      await proposeWith(tester, [
        {'name': '小店', 'number': '+15555550100'},
        {'name': '分店', 'number': other},
      ]);
      await open(tester);
      expect(callButton(tester).onPressed, isNull);
    });
  });
}
