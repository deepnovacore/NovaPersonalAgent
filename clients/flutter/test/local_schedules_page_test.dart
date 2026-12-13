import 'package:flutter/cupertino.dart' show CupertinoActionSheetAction;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/agent_core/scheduled_agent_runner.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/schedule_view.dart';
import 'package:nova_mobile/sync/work_log.dart';
import 'package:nova_mobile/ui/goal_card.dart';
import 'package:nova_mobile/ui/local_schedules_page.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'local_tasks_test.dart' show chineseOnScreen;

class _Settings extends ModelSettings {
  _Settings({this.local = false});
  final bool local;
  @override
  Future<ModelConfiguration?> read() async => local
      ? ModelConfiguration(
          endpoint: localModelEndpoint,
          model: 'qwen3.5-2b-mlx',
          key: '',
          protocol: ModelProtocol.local,
        )
      : ModelConfiguration(
          endpoint: 'https://model.invalid',
          model: 'fixture',
          key: 'fixture-key',
        );
}

class _NoModel extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => null;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<ScheduledAgentRunner> open(
    WidgetTester tester, {
    Map<String, dynamic>? seed,
    ModelSettings? settings,
    String language = 'zh',
    String zone = 'Asia/Kathmandu',
    ScheduleSpaceView Function()? space,
    DateTime Function()? now,
    ValueNotifier<String?>? openRequest,
  }) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      ScheduleClock.channel,
      (call) async => call.method == 'localTimezone' ? zone : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        ScheduleClock.channel,
        null,
      ),
    );
    final life = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      backgroundReader: true,
    );
    final repository = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: now,
    );
    late ScheduledAgentRunner runner;
    await life.open();
    await repository.open();
    if (seed != null) await repository.create(seed);
    runner = ScheduledAgentRunner(repository, life, settings ?? _Settings());
    addTearDown(() {
      runner.dispose();
      repository.dispose();
      life.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: LocalSchedulesPage(
          runner: runner,
          language: language,
          space: space,
          openRequest: openRequest,
        ),
      ),
    );
    await tester.pump();
    return runner;
  }

  // The example cards are tall: scroll the quiet "add manually" link into
  // the lazily built list before using it.
  Future<Finder> manual(WidgetTester tester) async {
    final link = find.byKey(const ValueKey('schedule.manual'));
    await tester.scrollUntilVisible(
      link,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    return link;
  }

  Future<void> settle(WidgetTester tester) async {
    // A busy page animates its progress bar, so it never fully settles.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('the English page and form show no Chinese', (tester) async {
    await open(tester, language: 'en');
    await settle(tester);
    expect(find.byKey(const ValueKey('schedule.examples')), findsOneWidget);
    expect(chineseOnScreen(tester), isEmpty);
    await tester.tap(await manual(tester));
    await settle(tester);
    expect(find.text('New schedule'), findsOneWidget);
    expect(chineseOnScreen(tester), isEmpty);
    await tester.tap(find.text('Weekly'));
    await settle(tester);
    expect(find.text('Mon'), findsOneWidget);
    expect(chineseOnScreen(tester), isEmpty);
  });

  testWidgets('a preset is confirmed in a sheet, created, then opened; it '
      'is not offered again', (tester) async {
    // Fixture hosts can only compute UTC calendars.
    final runner = await open(tester, zone: 'UTC');
    final english = schedulePresets('zh')[1];
    expect(english.name, '英语陪练');
    final card = find.byKey(ValueKey('schedule.example:${english.name}'));
    await tester.scrollUntilVisible(
      card,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(card);
    await settle(tester);
    // Nothing is saved until 开始.
    expect(runner.repository.items, isEmpty);
    expect(find.text('每天 07:30'), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
    // Alone: no device to choose.
    expect(find.text('执行设备'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('schedule.preset.start')));
    await settle(tester);
    await settle(tester);
    final item = runner.repository.items.single;
    expect(item['title'], '英语陪练');
    expect(item['goal'], english.goal);
    expect(item['permission'], 'read_only');
    expect(item['rule'], {'kind': 'daily', 'timezone': 'UTC', 'time': '07:30'});
    expect(item['provider'], 'https://model.invalid|fixture');
    expect(find.text('定时任务已创建'), findsOneWidget);
    // Straight into its page, results first said to be coming.
    expect(find.byKey(const ValueKey('schedule.results')), findsOneWidget);
    expect(find.text('执行结果将显示在此处，并发送通知。'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    expect(
      find.byKey(ValueKey('schedule.example:${english.name}')),
      findsNothing,
    );
    expect(
      find.byKey(ValueKey('schedule.example:${schedulePresets('zh')[0].name}')),
      findsOneWidget,
    );
  });

  testWidgets('a preset cannot start on the on-device model', (tester) async {
    final runner = await open(tester, settings: _Settings(local: true));
    await tester.tap(
      find.byKey(ValueKey('schedule.example:${schedulePresets('zh')[0].name}')),
    );
    await settle(tester);
    expect(find.textContaining('定时任务需使用云端模型'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('schedule.preset.start')),
          )
          .onPressed,
      isNull,
    );
    expect(runner.repository.items, isEmpty);
    // The manual form sits behind a quiet link.
    expect(find.byType(GoalCardPlus), findsWidgets);
  });

  testWidgets('creating states the chosen permission and the device zone', (
    tester,
  ) async {
    final runner = await open(tester);
    await tester.tap(await manual(tester));
    await settle(tester);
    expect(find.text('新的定时任务'), findsOneWidget);
    // Saving waits for what to do.
    expect(
      tester
          .widget<TextButton>(find.byKey(const ValueKey('schedule.save')))
          .onPressed,
      isNull,
    );
    // The device zone, not a hard-coded UTC, is offered, folded away.
    expect(find.text('Asia/Kathmandu'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('schedule.zone')));
    await settle(tester);
    // Fixture hosts can only compute UTC calendars.
    await tester.enterText(
      find.widgetWithText(TextField, '时区，例如 Asia/Shanghai'),
      'UTC',
    );
    // The old blanket promise was untrue for workspace writes.
    expect(find.textContaining('写入或访问新网站仍需你确认'), findsNothing);
    final auto = find.byKey(const ValueKey('schedule.permission.auto'));
    await tester.dragUntilVisible(
      find.textContaining('不修改事项与文件'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    expect(find.textContaining('不修改事项与文件'), findsOneWidget);
    await tester.ensureVisible(auto);
    await tester.tap(find.byKey(const ValueKey('schedule.permission.auto')));
    await settle(tester);
    expect(find.textContaining('前台与后台均不再确认'), findsOneWidget);
    await tester.dragUntilVisible(
      find.widgetWithText(TextField, '名称'),
      find.byType(ListView),
      const Offset(0, 300),
    );
    await tester.enterText(find.widgetWithText(TextField, '名称'), 'Nightly');
    await tester.enterText(find.widgetWithText(TextField, '任务说明'), 'Tidy');
    // The time is picked on a wheel and kept until 完成.
    await tester.tap(find.byKey(const ValueKey('schedule.time')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('schedule.wheel.done')));
    await settle(tester);
    expect(find.text('09:00'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('schedule.save')));
    await settle(tester);
    await settle(tester);
    final item = runner.repository.items.single;
    expect(item['permission'], 'auto');
    expect(item['rule'], {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'});
    // A new hand-written task reads connected messages only when chosen.
    expect((item['context'] as Map)['messages'], isNot(true));
    // The list says only when; the rest is in the detail (board B ④).
    expect(find.text('自动执行'), findsNothing);
    expect(find.text('定时任务已创建'), findsOneWidget);
    NovaFloatingNotice.dismiss();
    await settle(tester);
    await tester.scrollUntilVisible(
      find.text('Nightly'),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Nightly'));
    await settle(tester);
    expect(find.text('自动执行'), findsOneWidget);
    expect(find.text('Tidy'), findsOneWidget);
    // Only this phone: no device to choose.
    expect(find.byKey(const ValueKey('schedule.executor')), findsNothing);
  });

  testWidgets('with only the on-device model nothing is authorized', (
    tester,
  ) async {
    Future<String> attempt(ModelSettings settings) async {
      // A fresh tree each time, so no page or route carries over.
      await tester.pumpWidget(const SizedBox());
      final runner = await open(tester, settings: settings);
      await tester.tap(await manual(tester));
      await settle(tester);
      // Known before anything is typed: the form does not open at all.
      expect(find.byKey(const ValueKey('schedule.save')), findsNothing);
      expect(runner.repository.items, isEmpty);
      final shown = tester.widget(find.textContaining('操作未完成').first);
      return shown is Text
          ? shown.data!
          : (shown as EditableText).controller.text;
    }

    // The same outcome as having no model at all.
    final noModel = await attempt(_NoModel());
    expect(await attempt(_Settings(local: true)), noModel);
  });

  testWidgets('a schedule asked for from outside opens in its own page', (
    tester,
  ) async {
    // Set before the list exists, as a tap in the main conversation does
    // while the tab switches (feedback 12-12 ⑤).
    final request = ValueNotifier<String?>(null);
    addTearDown(request.dispose);
    final seed = {
      'title': 'Morning',
      'goal': 'Read',
      'acceptance': 'Summary',
      'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
      'provider': 'https://model.invalid|fixture',
      'context': {'life': true, 'web': false},
    };
    request.value = 'missing';
    final runner = await open(tester, seed: seed, openRequest: request);
    await settle(tester);
    // Gone meanwhile: the list stays.
    expect(find.byKey(const ValueKey('schedule.results')), findsNothing);
    expect(request.value, isNull);
    request.value = runner.repository.items.single['id'] as String;
    await settle(tester);
    expect(find.byKey(const ValueKey('schedule.results')), findsOneWidget);
    expect(request.value, isNull);
  });

  testWidgets('a rule is edited, paused and deleted from its detail', (
    tester,
  ) async {
    final runner = await open(
      tester,
      seed: {
        'title': 'Morning',
        'goal': 'Read',
        'acceptance': 'Summary',
        'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
        'provider': 'https://model.invalid|fixture',
        'context': {'life': true, 'web': false},
      },
    );
    await settle(tester);
    expect(find.text('计划时间到达时发送提醒，点按即可执行。'), findsOneWidget);
    await tester.tap(find.text('Morning'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('schedule.edit')));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Morning'), 'Dawn');
    await tester.tap(find.text('保存'));
    await settle(tester);
    await settle(tester);
    expect(runner.repository.items.single['title'], 'Dawn');
    expect(runner.repository.items.single['revision'], 2);
    // An edit keeps what the rule had: no connected messages added.
    expect(
      (runner.repository.items.single['context'] as Map)['messages'],
      isNot(true),
    );
    expect(find.text('Dawn'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('schedule.enabled')));
    await settle(tester);
    expect(runner.repository.items.single['enabled'], isFalse);
    await tester.tap(find.byKey(const ValueKey('schedule.delete')));
    await settle(tester);
    // Asks first, in the app's action sheet.
    expect(find.text('删除定时任务「Dawn」？'), findsOneWidget);
    await tester.tap(find.widgetWithText(CupertinoActionSheetAction, '删除'));
    await settle(tester);
    // Off the list at once; deleted after the undo window.
    expect(find.text('已删除定时任务「Dawn」'), findsOneWidget);
    expect(runner.repository.items, hasLength(1));
    await tester.pump(const Duration(seconds: 7));
    await settle(tester);
    await settle(tester);
    expect(runner.repository.items, isEmpty);
    // Back on the list.
    expect(await manual(tester), findsOneWidget);
  });

  testWidgets('a rule on the list is deleted by a swipe or a hold, after '
      'the user confirms', (tester) async {
    final runner = await open(
      tester,
      seed: {
        'title': 'Morning',
        'goal': 'Read',
        'acceptance': 'Summary',
        'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
        'provider': 'https://model.invalid|fixture',
        'context': {'life': true, 'web': false},
      },
    );
    await settle(tester);
    // A swipe asks; cancel keeps it.
    await tester.drag(find.text('Morning'), const Offset(-500, 0));
    await settle(tester);
    expect(find.text('删除定时任务「Morning」？'), findsOneWidget);
    await tester.tap(find.widgetWithText(CupertinoActionSheetAction, '取消'));
    await settle(tester);
    expect(find.text('Morning'), findsOneWidget);
    expect(runner.repository.items, hasLength(1));
    // A hold asks too; delete hides it, and it is gone after the undo window.
    await tester.longPress(find.text('Morning'));
    await settle(tester);
    await tester.tap(find.widgetWithText(CupertinoActionSheetAction, '删除'));
    await settle(tester);
    expect(find.text('已删除定时任务「Morning」'), findsOneWidget);
    await tester.pump(const Duration(seconds: 7));
    await settle(tester);
    await settle(tester);
    expect(runner.repository.items, isEmpty);
  });

  testWidgets('with a computer: who ran it only in the detail, a missed run '
      'on the list, and the device can be changed', (tester) async {
    final work = WorkModel('phone');
    var clock = DateTime.utc(2026, 12, 3, 8);
    final runner = await open(
      tester,
      now: () => clock,
      seed: {
        'title': 'Morning',
        'goal': 'Read',
        'acceptance': 'Summary',
        'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
        'provider': 'https://model.invalid|fixture',
        'context': {'life': true, 'web': false},
      },
    );
    final id = runner.repository.items.single['id'] as String;
    // The computer ran the 3rd's; nobody ran the 4th's in time.
    const slot = '2026-12-03T09:00:00.000Z';
    await work.apply([
      (
        op: {'type': 'schedule.claim', 'schedule': id, 'slot': slot},
        from: 'mac',
        own: false,
      ),
      (
        op: {
          'type': 'schedule.result',
          'schedule': id,
          'slot': slot,
          'status': 'done',
          'result': {'text': 'ok'},
        },
        from: 'mac',
        own: false,
      ),
    ]);
    clock = DateTime.utc(2026, 12, 4, 12);
    expect(await runner.repository.claimDue(), isEmpty);
    await tester.pumpWidget(
      MaterialApp(
        home: LocalSchedulesPage(
          runner: runner,
          space: () => ScheduleSpaceView(
            self: 'phone',
            members: const {'phone', 'mac'},
            names: const {'mac': 'MacBook Pro', 'phone': 'iPhone'},
            owner: 'mac',
            work: work,
          ),
        ),
      ),
    );
    await settle(tester);
    // Automatic: this phone takes over while the computer is away, and a
    // phone runs only once the user taps its reminder.
    expect(find.text('计划时间到达时发送提醒，点按即可执行。'), findsOneWidget);
    expect(find.textContaining('未执行：MacBook Pro 不在线'), findsOneWidget);
    await tester.tap(find.text('Morning'));
    await settle(tester);
    expect(find.text('自动（当前：MacBook Pro）'), findsOneWidget);
    // Who ran each one and how, beside its time; the log's text below.
    expect(
      find.textContaining('MacBook Pro · 已完成', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('ok'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('schedule.executor')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('schedule.executor:phone')));
    await settle(tester);
    expect(runner.repository.items.single['space'], {'executor': 'phone'});
    expect(find.text('iPhone'), findsWidgets);
  });
}
