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
import 'package:nova_mobile/ui/local_schedules_page.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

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
  }) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      ScheduleClock.channel,
      (call) async => call.method == 'localTimezone' ? 'Asia/Kathmandu' : null,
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
      MaterialApp(home: LocalSchedulesPage(runner: runner)),
    );
    await tester.pump();
    return runner;
  }

  Future<void> settle(WidgetTester tester) async {
    // A busy page animates its progress bar, so it never fully settles.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('creating states the chosen permission and the device zone', (
    tester,
  ) async {
    final runner = await open(tester);
    await tester.tap(find.byTooltip('新建定时任务'));
    await settle(tester);
    // The device zone, not a hard-coded UTC, is offered.
    final zone = find.widgetWithText(TextField, 'Asia/Kathmandu');
    expect(zone, findsOneWidget);
    // Fixture hosts can only compute UTC calendars.
    await tester.enterText(zone, 'UTC');
    // The old blanket promise was untrue for workspace writes.
    expect(find.textContaining('写入或访问新网站仍需你确认'), findsNothing);
    expect(find.textContaining('不会修改事项、文件'), findsOneWidget);
    await tester.ensureVisible(find.text('只读'));
    await tester.tap(find.text('只读'));
    await settle(tester);
    expect(find.text('每次确认'), findsWidgets);
    await tester.tap(find.text('自动执行').last);
    await settle(tester);
    expect(find.textContaining('前台后台都不再询问'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '名称'), 'Nightly');
    await tester.enterText(find.widgetWithText(TextField, '具体要做什么'), 'Tidy');
    await tester.enterText(find.widgetWithText(TextField, '时间 HH:mm'), '23:59');
    await tester.ensureVisible(find.widgetWithText(TextField, '名称'));
    await tester.tap(find.text('授权并创建'));
    await settle(tester);
    await settle(tester);
    final item = runner.repository.items.single;
    expect(item['permission'], 'auto');
    expect(item['rule']['timezone'], 'UTC');
    expect(find.textContaining('自动执行'), findsOneWidget);
  });

  testWidgets('with only the on-device model nothing is authorized', (
    tester,
  ) async {
    Future<String> attempt(ModelSettings settings) async {
      final runner = await open(tester, settings: settings);
      await tester.tap(find.byTooltip('新建定时任务'));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, '名称'), 'Nightly');
      await tester.enterText(find.widgetWithText(TextField, '具体要做什么'), 'Tidy');
      await tester.enterText(
        find.widgetWithText(TextField, '时间 HH:mm'),
        '23:59',
      );
      await tester.ensureVisible(find.text('授权并创建'));
      await tester.tap(find.text('授权并创建'));
      await settle(tester);
      await settle(tester);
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

  testWidgets('a rule can be edited and deleted from its row', (tester) async {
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
    await tester.tap(find.byTooltip('编辑 Morning'));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Morning'), 'Dawn');
    await tester.tap(find.text('保存'));
    await settle(tester);
    await settle(tester);
    expect(runner.repository.items.single['title'], 'Dawn');
    expect(runner.repository.items.single['revision'], 2);
    await tester.tap(find.byTooltip('删除 Dawn'));
    await settle(tester);
    await tester.tap(find.text('删除'));
    await settle(tester);
    await settle(tester);
    expect(runner.repository.items, isEmpty);
  });
}
