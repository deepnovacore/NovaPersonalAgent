import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/agent_core/scheduled_agent_runner.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/ui/local_schedules_page.dart';
import 'package:nova_mobile/ui/local_workspace.dart';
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
    ValueChanged<String>? onAsk,
    String language = 'zh',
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
      MaterialApp(
        home: LocalSchedulesPage(
          runner: runner,
          onAsk: onAsk,
          language: language,
        ),
      ),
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

  testWidgets('the English page and form show no Chinese', (tester) async {
    await open(tester, onAsk: (_) {}, language: 'en');
    await settle(tester);
    expect(find.byKey(const ValueKey('schedule.examples')), findsOneWidget);
    expect(chineseOnScreen(tester), isEmpty);
    await tester.tap(find.byKey(const ValueKey('schedule.manual')));
    await settle(tester);
    expect(find.text('New schedule'), findsOneWidget);
    expect(chineseOnScreen(tester), isEmpty);
    await tester.tap(find.text('Weekly'));
    await settle(tester);
    expect(find.text('Mon'), findsOneWidget);
    expect(chineseOnScreen(tester), isEmpty);
  });

  testWidgets('English local-data controls show no Chinese', (tester) async {
    final life = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      backgroundReader: true,
    );
    addTearDown(life.dispose);
    await life.open();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LifeControls(host: life, language: 'en'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Tasks and activity'), findsOneWidget);
    expect(chineseOnScreen(tester), isEmpty);
  });

  testWidgets('examples start a chat draft; nothing is saved', (tester) async {
    final asked = <String>[];
    final runner = await open(tester, onAsk: asked.add);
    await tester.tap(
      find.byKey(
        ValueKey('schedule.example:${scheduleExamples('zh').first.$2}'),
      ),
    );
    await settle(tester);
    expect(asked, [scheduleExamples('zh').first.$2]);
    expect(runner.repository.items, isEmpty);
    // There is no "+": the manual form sits behind a quiet link.
    expect(find.byIcon(LucideIcons.plus), findsNothing);
    expect(find.byKey(const ValueKey('schedule.manual')), findsOneWidget);
  });

  testWidgets('creating states the chosen permission and the device zone', (
    tester,
  ) async {
    final runner = await open(tester);
    await tester.tap(find.byKey(const ValueKey('schedule.manual')));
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
      find.textContaining('不会修改事项、文件'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    expect(find.textContaining('不会修改事项、文件'), findsOneWidget);
    await tester.ensureVisible(auto);
    await tester.tap(find.byKey(const ValueKey('schedule.permission.auto')));
    await settle(tester);
    expect(find.textContaining('前台后台都不再询问'), findsOneWidget);
    await tester.dragUntilVisible(
      find.widgetWithText(TextField, '名称'),
      find.byType(ListView),
      const Offset(0, 300),
    );
    await tester.enterText(find.widgetWithText(TextField, '名称'), 'Nightly');
    await tester.enterText(find.widgetWithText(TextField, '具体要做什么'), 'Tidy');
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
    expect(find.textContaining('直接执行'), findsOneWidget);
  });

  testWidgets('with only the on-device model nothing is authorized', (
    tester,
  ) async {
    Future<String> attempt(ModelSettings settings) async {
      // A fresh tree each time, so no page or route carries over.
      await tester.pumpWidget(const SizedBox());
      final runner = await open(tester, settings: settings);
      await tester.tap(find.byKey(const ValueKey('schedule.manual')));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, '名称'), 'Nightly');
      await tester.enterText(find.widgetWithText(TextField, '具体要做什么'), 'Tidy');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('schedule.save')));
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
