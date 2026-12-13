import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoSwitch;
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
import 'package:nova_mobile/sync/device_calls.dart';
import 'package:nova_mobile/sync/schedule_view.dart';
import 'package:nova_mobile/sync/work_log.dart';
import 'package:nova_mobile/ui/local_schedules_page.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:nova_mobile/ui/schedule_detail_page.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

// Board schedule-run-now-1212: "立即执行" on the detail page, and the form's
// switch for connected messages.

class _Settings extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => ModelConfiguration(
    endpoint: 'https://model.invalid',
    model: 'fixture',
    key: 'fixture-key',
  );
}

/// Claims as the real one does, then holds the run until the test lets go.
class _Runner extends ScheduledAgentRunner {
  _Runner(super.repository, super.life, super.models);
  final ran = <String>[];
  final held = Completer<void>();
  @override
  Future<String> runNow(String scheduleId) async {
    ran.add(scheduleId);
    final run = await repository.claimManual(scheduleId);
    await held.future;
    return run['run_id'] as String;
  }
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  final clock = DateTime.utc(2026, 12, 3, 8);

  Future<(_Runner, String)> open(
    WidgetTester tester, {
    bool claimed = false,
    bool enabled = true,
    String? executor,
  }) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      ScheduleClock.channel,
      (call) async => call.method == 'localTimezone' ? 'UTC' : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        ScheduleClock.channel,
        null,
      ),
    );
    var now = clock;
    final life = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      backgroundReader: true,
    );
    final repository = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => now,
    );
    await life.open();
    await repository.open();
    final runner = _Runner(repository, life, _Settings());
    addTearDown(() {
      if (!runner.held.isCompleted) runner.held.complete();
      runner.dispose();
      repository.dispose();
      life.dispose();
    });
    final item = await repository.create({
      'title': 'Morning',
      'goal': 'Read',
      'acceptance': 'Summary',
      'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
      'provider': 'https://model.invalid|fixture',
      'context': {'life': false, 'web': false},
    });
    final id = item['id'] as String;
    if (executor != null) {
      await repository.setExecutor(
        id,
        repository.items.single['revision'],
        executor,
      );
    }
    if (!enabled) {
      await repository.setEnabled(
        id,
        repository.items.single['revision'],
        false,
      );
    }
    if (claimed) {
      now = DateTime.utc(2026, 12, 3, 9, 30);
      await repository.claimDue();
    }
    return (runner, id);
  }

  Widget page(
    _Runner runner,
    String id, {
    ScheduleSpaceView space = ScheduleSpaceView.alone,
    Future<void> Function(String, String)? runElsewhere,
  }) => MaterialApp(
    home: ScheduleDetailPage(
      runner: runner,
      id: id,
      space: () => space,
      changes: runner.repository,
      permissionLabel: (key) => key,
      onEdit: (_) async {},
      runElsewhere: runElsewhere,
      now: () => clock,
    ),
  );

  TextButton button(WidgetTester tester) =>
      tester.widget<TextButton>(find.byKey(const ValueKey('schedule.runNow')));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  // The 3-second notice goes before the test ends.
  Future<void> drain(WidgetTester tester) async {
    NovaFloatingNotice.dismiss();
    await tester.pump(const Duration(seconds: 4));
  }

  const computer = ScheduleSpaceView(
    self: 'phone',
    members: {'phone', 'mac'},
    names: {'mac': 'MacBook'},
  );

  testWidgets('a task of this phone runs here and shows it is running', (
    tester,
  ) async {
    final (runner, id) = await open(tester);
    await tester.pumpWidget(page(runner, id));
    await settle(tester);
    expect(find.text('立即执行'), findsOneWidget);
    expect(find.text('在本机立即执行一次，不影响计划执行'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('schedule.runNow')));
    await settle(tester);
    expect(runner.ran, [id]);
    expect(find.text('正在执行…'), findsOneWidget);
    expect(button(tester).onPressed, isNull);
    expect(find.text('正在执行，结果将显示在「执行记录」中'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('a task pinned to the computer asks it, not this phone', (
    tester,
  ) async {
    final (runner, id) = await open(tester, executor: 'mac');
    final asked = <(String, String)>[];
    await tester.pumpWidget(
      page(
        runner,
        id,
        space: computer,
        runElsewhere: (device, schedule) async => asked.add((device, schedule)),
      ),
    );
    await settle(tester);
    expect(find.text('在 MacBook 上立即执行一次，结果将同步到本机'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('schedule.runNow')));
    await settle(tester);
    expect(asked, [('mac', id)]);
    expect(runner.ran, isEmpty);
    expect(find.text('正在执行…'), findsOneWidget);
    // Two minutes without word: it can be asked again.
    await tester.pump(const Duration(minutes: 2));
    await settle(tester);
    expect(find.text('立即执行'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('an automatic task asks the current owner, not this phone', (
    tester,
  ) async {
    final (runner, id) = await open(tester);
    final asked = <(String, String)>[];
    await tester.pumpWidget(
      page(
        runner,
        id,
        space: const ScheduleSpaceView(
          self: 'phone',
          members: {'phone', 'mac'},
          names: {'mac': 'MacBook'},
          owner: 'mac',
        ),
        runElsewhere: (device, schedule) async => asked.add((device, schedule)),
      ),
    );
    await settle(tester);
    expect(find.text('自动（当前：MacBook）'), findsOneWidget);
    expect(find.text('在 MacBook 上立即执行一次，结果将同步到本机'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('schedule.runNow')));
    await settle(tester);
    expect(asked, [('mac', id)]);
    expect(runner.ran, isEmpty);
    await tester.pump(const Duration(minutes: 2));
    await drain(tester);
  });

  testWidgets('an automatic task whose owner is a phone (no "立即执行" '
      'there) runs here instead', (tester) async {
    final (runner, id) = await open(tester);
    final asked = <String>[];
    await tester.pumpWidget(
      page(
        runner,
        id,
        space: const ScheduleSpaceView(
          self: 'phone',
          members: {'phone', 'pixel'},
          names: {'pixel': 'Pixel'},
          owner: 'pixel',
        ),
        runElsewhere: (device, _) async {
          asked.add(device);
          throw const DeviceCallError('unknown_method');
        },
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('schedule.runNow')));
    await settle(tester);
    expect(asked, ['pixel']);
    expect(runner.ran, [id]);
    expect(find.textContaining('不支持立即执行'), findsNothing);
    await drain(tester);
  });

  testWidgets('an automatic task whose owner is known to be a phone runs '
      'here without asking it', (tester) async {
    final (runner, id) = await open(tester);
    final asked = <String>[];
    await tester.pumpWidget(
      page(
        runner,
        id,
        space: const ScheduleSpaceView(
          self: 'phone',
          members: {'phone', 'pixel'},
          names: {'pixel': 'Pixel'},
          owner: 'pixel',
          kinds: {'pixel': 'phone'},
        ),
        runElsewhere: (device, _) async => asked.add(device),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('schedule.runNow')));
    await settle(tester);
    expect(asked, isEmpty);
    expect(runner.ran, [id]);
    await drain(tester);
  });

  testWidgets('the computer offline: says so and the button comes back', (
    tester,
  ) async {
    final (runner, id) = await open(tester, executor: 'mac');
    await tester.pumpWidget(
      page(
        runner,
        id,
        space: computer,
        runElsewhere: (_, _) async => throw const DeviceCallError('offline'),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('schedule.runNow')));
    await settle(tester);
    expect(find.text('MacBook 当前不在线，请在其上线后重试'), findsOneWidget);
    expect(find.text('立即执行'), findsOneWidget);
    expect(button(tester).onPressed, isNotNull);
    expect(runner.ran, isEmpty);
  });

  testWidgets('a run of this task not yet settled holds the button', (
    tester,
  ) async {
    final (runner, id) = await open(tester, claimed: true);
    await tester.pumpWidget(page(runner, id));
    await settle(tester);
    expect(find.text('正在执行…'), findsOneWidget);
    expect(button(tester).onPressed, isNull);
  });

  testWidgets('the computer running it now, as the log says, holds the '
      'button too', (tester) async {
    final (runner, id) = await open(tester, executor: 'mac');
    final work = WorkModel('phone');
    await work.apply([
      (
        op: {
          'type': 'schedule.claim',
          'schedule': id,
          'slot': '2026-12-03T07:59:00.000Z',
        },
        from: 'mac',
        own: false,
      ),
    ]);
    await tester.pumpWidget(
      page(
        runner,
        id,
        space: ScheduleSpaceView(
          self: 'phone',
          members: const {'phone', 'mac'},
          names: const {'mac': 'MacBook'},
          work: work,
        ),
        runElsewhere: (_, _) async {},
      ),
    );
    await settle(tester);
    expect(find.textContaining('MacBook · 执行中'), findsOneWidget);
    expect(button(tester).onPressed, isNull);
  });

  testWidgets('while the computer is being asked, its earlier results do '
      'not bring the button back', (tester) async {
    final (runner, id) = await open(tester, executor: 'mac');
    final work = WorkModel('phone');
    const slot = '2026-12-02T09:00:00.000Z';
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
          'result': {'text': 'Yesterday'},
        },
        from: 'mac',
        own: false,
      ),
    ]);
    final answer = Completer<void>();
    Widget shown() => page(
      runner,
      id,
      space: ScheduleSpaceView(
        self: 'phone',
        members: const {'phone', 'mac'},
        names: const {'mac': 'MacBook'},
        work: work,
      ),
      runElsewhere: (_, _) => answer.future,
    );
    await tester.pumpWidget(shown());
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('schedule.runNow')));
    await settle(tester);
    // Rebuilt while the call is out.
    await tester.pumpWidget(shown());
    await settle(tester);
    expect(button(tester).onPressed, isNull);
    answer.complete();
    await settle(tester);
    expect(button(tester).onPressed, isNull);
    await drain(tester);
    await tester.pump(const Duration(minutes: 2));
  });

  testWidgets('pinned to another phone: says it cannot be asked', (
    tester,
  ) async {
    final (runner, id) = await open(tester, executor: 'mac');
    await tester.pumpWidget(
      page(
        runner,
        id,
        space: computer,
        runElsewhere: (_, _) async =>
            throw const DeviceCallError('unknown_method'),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('schedule.runNow')));
    await settle(tester);
    expect(find.text('MacBook 不支持立即执行，请改为在本机执行'), findsOneWidget);
  });

  testWidgets('paused on schedule, it can still run now', (tester) async {
    final (runner, id) = await open(tester, enabled: false);
    await tester.pumpWidget(page(runner, id));
    await settle(tester);
    expect(button(tester).onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey('schedule.runNow')));
    await settle(tester);
    expect(runner.ran, [id]);
    await drain(tester);
  });

  group('the form\'s connected messages', () {
    Future<ScheduledAgentRunner> list(
      WidgetTester tester, {
      Map<String, dynamic>? seed,
    }) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        ScheduleClock.channel,
        (call) async => call.method == 'localTimezone' ? 'UTC' : null,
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
      await life.open();
      await repository.open();
      if (seed != null) await repository.create(seed);
      final runner = ScheduledAgentRunner(repository, life, _Settings());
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

    final knowledge = find.byKey(const ValueKey('schedule.messages'));
    bool on(WidgetTester tester) => tester
        .widget<CupertinoSwitch>(
          find.descendant(
            of: knowledge,
            matching: find.byType(CupertinoSwitch),
          ),
        )
        .value;

    Future<void> show(WidgetTester tester, Finder target) =>
        tester.dragUntilVisible(
          target,
          find.byType(ListView).last,
          const Offset(0, -200),
        );

    testWidgets('a new task does not read them unless chosen', (tester) async {
      final runner = await list(tester);
      final link = find.byKey(const ValueKey('schedule.manual'));
      await tester.scrollUntilVisible(
        link,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(link);
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, '名称'), 'Nightly');
      await tester.enterText(find.widgetWithText(TextField, '任务说明'), 'Tidy');
      await show(tester, knowledge);
      expect(find.text('已连接的消息'), findsOneWidget);
      expect(find.text('飞书等来源中已选择的会话'), findsOneWidget);
      expect(on(tester), isFalse);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('schedule.save')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await settle(tester);
      await settle(tester);
      expect(
        (runner.repository.items.single['context'] as Map)['messages'],
        isNot(true),
      );
      await drain(tester);
    });

    testWidgets('an edit keeps what the task had, and can turn it on', (
      tester,
    ) async {
      final runner = await list(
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
      await tester.tap(find.text('Morning'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('schedule.edit')));
      await settle(tester);
      await show(tester, knowledge);
      await tester.ensureVisible(knowledge);
      await settle(tester);
      expect(on(tester), isFalse);
      await tester.tap(
        find.descendant(of: knowledge, matching: find.byType(CupertinoSwitch)),
      );
      await settle(tester);
      expect(on(tester), isTrue);
      await tester.tap(find.text('保存'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      final context = runner.repository.items.single['context'] as Map;
      expect(context['messages'], isTrue);
      expect(context['life'], isTrue);
    });
  });
}
