import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:nova_mobile/call/call_answering.dart';
import 'package:nova_mobile/call/call_controller.dart';
import 'package:nova_mobile/call/call_platform.dart';
import 'package:nova_mobile/call/call_records.dart';
import 'package:nova_mobile/call/call_task.dart';
import 'package:nova_mobile/ui/calls_page.dart';
import 'package:nova_mobile/ui/theme.dart';

import 'fixtures/call_fakes.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

void main() {
  late FakeCallPlatform platform;
  late CallController calls;
  late CallRecordStore records;
  late List<CallAnsweringConfig> saved;
  late int presented;
  late bool answeringOn;

  setUp(() {
    platform = FakeCallPlatform();
    saved = [];
    presented = 0;
    answeringOn = true;
    records = CallRecordStore(MemoryLifePersistence());
    calls = CallController(
      platform: platform,
      createProvider: () async => null,
      present: () => presented++,
      loadAnswering: () async => CallAnsweringConfig(enabled: answeringOn),
      saveAnswering: (c) async => saved.add(c),
      records: records,
    );
  });
  tearDown(() => calls.dispose());

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(393, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(calls.start);
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: CallsPage(calls: calls, language: 'zh', records: records),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder row(String id) => find.byKey(ValueKey('calls.$id'));

  test('the Settings row says whether AI calling is off, unready or on', () {
    calls.answering = const CallAnsweringConfig();
    expect(callsStandingLabel(calls, 'zh'), '未开启');
    calls.answering = const CallAnsweringConfig(enabled: true);
    calls.standingBy = false;
    expect(callsStandingLabel(calls, 'zh'), '还差准备');
    expect(callsStandingLabel(calls, 'en'), 'Setup unfinished');
    calls.standingBy = true;
    expect(callsStandingLabel(calls, 'zh'), '待命中');
    // Not checked yet reads as standing by, as the drawer did.
    calls.standingBy = null;
    expect(callsStandingLabel(calls, 'en'), 'Standing by');
  });

  testWidgets('answering rules show only what applies', (tester) async {
    answeringOn = false;
    await open(tester);
    expect(find.text('AI 接打电话'), findsOneWidget);
    // Rules mean nothing while answering is off.
    expect(row('mode'), findsNothing);

    await tester.tap(row('enabled'));
    await tester.pumpAndSettle();
    expect(saved.last.enabled && saved.last.keepAlive, isTrue);
    expect(row('mode'), findsOneWidget);
    expect(row('wait'), findsNothing);
    expect(row('always'), findsNothing);
    expect(row('contacts'), findsOneWidget);
    expect(find.textContaining('不保存录音'), findsOneWidget);

    await tester.tap(row('scope'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅指定号码'));
    await tester.pumpAndSettle();
    expect(calls.answering.scope, CallAnswerScope.listed);
    expect(platform.configs.last.toNative()['scope'], 'listed');
    expect(row('always'), findsOneWidget);
    expect(row('contacts'), findsNothing);
  });

  testWidgets('with notifications off, auto answer says it will not run', (
    tester,
  ) async {
    platform.answeringState = const CallAnsweringStatus(
      offerNotifications: false,
    );
    await open(tester);
    expect(find.textContaining('没有开启横幅'), findsNothing);
    await tester.tap(row('mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动接听').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('没有开启横幅'), findsOneWidget);
  });

  testWidgets('a number moves between lists however it is written', (
    tester,
  ) async {
    await open(tester);
    await tester.runAsync(
      () => calls.setAnswering(
        calls.answering.copyWith(never: const ['+8613800000000']),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(row('scope'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅指定号码'));
    await tester.pumpAndSettle();
    await tester.tap(row('always'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calls.numbers.add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '138 0000 0000');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(calls.answering.always, hasLength(1));
    expect(calls.answering.never, isEmpty);
  });

  testWidgets('automatic answering turns on at once, with undo', (
    tester,
  ) async {
    await open(tester);
    Future<void> pick() async {
      await tester.tap(row('mode'));
      await tester.pumpAndSettle();
      // What it means is said on the choice itself.
      expect(find.textContaining('说明自己是 AI 助手'), findsOneWidget);
      await tester.tap(find.text('自动接听').last);
      await tester.pumpAndSettle();
    }

    await pick();
    expect(calls.answering.mode, CallAnswerMode.auto);
    expect(find.text('已开启自动接听'), findsOneWidget);
    await tester.tap(find.byKey(NovaFloatingNotice.actionKey));
    await tester.pumpAndSettle();
    expect(calls.answering.mode, CallAnswerMode.ask);
    expect(row('wait'), findsNothing);

    await pick();
    expect(calls.answering.mode, CallAnswerMode.auto);
    expect(platform.configs.last.toNative()['mode'], 'auto');
    NovaFloatingNotice.dismiss();
    await tester.pumpAndSettle();

    await tester.tap(row('wait'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('10 秒'));
    await tester.pumpAndSettle();
    expect(calls.answering.waitSeconds, 10);
    expect(find.textContaining('响铃 10 秒后'), findsOneWidget);
  });

  testWidgets('a manual call goes through the same confirmation', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('拨打'));
    await tester.pumpAndSettle();
    await tester.tap(row('dial'));
    await tester.pumpAndSettle();
    final next = find.byKey(const ValueKey('calls.dial.next'));
    expect(tester.widget<FilledButton>(next).onPressed, isNull);
    await tester.enterText(
      find.byKey(const ValueKey('calls.dial.number')),
      '+15555550100',
    );
    await tester.enterText(
      find.byKey(const ValueKey('calls.dial.goal')),
      '问问明晚有没有位子',
    );
    await tester.pump();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(presented, 1);
    expect(calls.proposal, isNotNull);
    calls.decline();
    await tester.pumpAndSettle();
  });

  testWidgets('the log opens a call, deletes it, and clears with a '
      'confirmation', (tester) async {
    // Seeded on disk: the store's own chain must run in the test's zone.
    final disk = MemoryLifePersistence()
      ..value = jsonEncode({
        'records': [
          for (final (id, result) in [('2', '快递放门口'), ('1', '订好了两位')])
            CallRecord(
              id: id,
              incoming: id == '2',
              startedAt: DateTime.now(),
              status: CallStatus.completed,
              number: '+15555550100',
              connectedSeconds: 75,
              result: result,
              transcript: const [(true, '您好，我是 NearSide'), (false, '你好')],
            ).toJson(),
        ],
      });
    records = CallRecordStore(disk);
    await open(tester);
    await tester.tap(find.text('记录'));
    await tester.pumpAndSettle();
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('1 分 15 秒'), findsNWidgets(2));
    await tester.tap(row('record.1'));
    await tester.pumpAndSettle();
    expect(find.text('订好了两位'), findsOneWidget);
    expect(find.text('您好，我是 NearSide'), findsOneWidget);
    await tester.tap(find.byTooltip('删除这条记录'));
    await tester.pumpAndSettle();
    // Gone at once; written after the undo window.
    expect(row('record.1'), findsNothing);
    expect(find.text('已删除这条通话记录'), findsOneWidget);
    await tester.tap(find.byKey(NovaFloatingNotice.actionKey));
    await tester.pumpAndSettle();
    expect(row('record.1'), findsOneWidget);
    await tester.tap(row('record.1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除这条记录'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(records.records.map((r) => r.id), ['2']);
    expect(row('record.1'), findsNothing);

    await tester.tap(row('clear'));
    await tester.pumpAndSettle();
    expect(find.text('还没有通话记录'), findsOneWidget);
    await tester.tap(find.byKey(NovaFloatingNotice.actionKey));
    await tester.pumpAndSettle();
    expect(records.records, hasLength(1));
    expect(row('record.2'), findsOneWidget);
    await tester.tap(row('clear'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(records.records, isEmpty);
    expect(find.text('还没有通话记录'), findsOneWidget);
  });

  testWidgets('setup lists each requirement with its own fix', (tester) async {
    platform.readiness = const CallReadiness(
      supported: true,
      helper: true,
      granted: false,
      phonePermission: true,
      phase: 'companion',
    );
    await open(tester);
    await tester.tap(row('readiness'));
    await tester.pumpAndSettle();
    expect(find.text('未授权'), findsOneWidget);
    expect(
      find.descendant(of: row('ready.companion'), matching: find.text('去设置')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row('ready.helper'), matching: find.text('去设置')),
      findsNothing,
    );
  });
}
