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
import 'package:nova_mobile/ui/schedule_detail_page.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

class _Settings extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => ModelConfiguration(
    endpoint: 'https://model.invalid',
    model: 'fixture',
    key: 'fixture-key',
  );
}

/// A runner whose stored answers are set by the test.
class _Runner extends ScheduledAgentRunner {
  _Runner(super.repository, super.life, super.models);
  final answers = <String, String>{};
  @override
  Future<String?> storedResult(String runId) async => answers[runId];
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  late DateTime clock;

  // A run not yet settled spins "立即执行", so the page never fully settles.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<(_Runner, String, Map<String, dynamic>)> open(
    WidgetTester tester,
  ) async {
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
    clock = DateTime.utc(2026, 12, 3, 8);
    final life = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      backgroundReader: true,
    );
    final repository = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => clock,
    );
    await life.open();
    await repository.open();
    final runner = _Runner(repository, life, _Settings());
    addTearDown(() {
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
    }, setupConversation: 'chat:setup');
    clock = DateTime.utc(2026, 12, 3, 9, 30);
    final run = (await repository.claimDue()).single;
    return (runner, item['id'] as String, run);
  }

  Widget page(
    _Runner runner,
    String id, {
    ScheduleSpaceView space = ScheduleSpaceView.alone,
    Map<String, dynamic>? Function(String)? conversationOf,
  }) => MaterialApp(
    home: ScheduleDetailPage(
      runner: runner,
      id: id,
      space: () => space,
      // The runner is not started here; the repository says what changed.
      changes: runner.repository,
      permissionLabel: (key) => key,
      onEdit: (_) async {},
      conversationOf: conversationOf,
      onOpenConversation: (_) {},
      now: () => clock,
    ),
  );

  testWidgets('a run still going shows its result once it has one', (
    tester,
  ) async {
    final (runner, id, run) = await open(tester);
    await tester.pumpWidget(page(runner, id));
    await settle(tester);
    expect(find.text('Here is the answer'), findsNothing);
    // It settles: the answer read while it was going is not kept.
    runner.answers[run['run_id']] = 'Here is the answer';
    await runner.cancel(run['run_id'], run['control_revision']);
    await settle(tester);
    expect(find.text('Here is the answer'), findsOneWidget);
  });

  testWidgets('this phone\'s own run shows its full answer over the log\'s '
      'cut, and opens it', (tester) async {
    final (runner, id, run) = await open(tester);
    runner.answers[run['run_id']] = 'The whole answer';
    final work = WorkModel('phone');
    final slot = (run['slot'] as Map)['scheduled_at'] as String;
    await work.apply([
      (
        op: {'type': 'schedule.claim', 'schedule': id, 'slot': slot},
        from: 'phone',
        own: true,
      ),
      (
        op: {
          'type': 'schedule.result',
          'schedule': id,
          'slot': slot,
          'status': 'done',
          'result': {'text': 'The whole'},
        },
        from: 'phone',
        own: true,
      ),
    ]);
    await tester.pumpWidget(
      page(
        runner,
        id,
        space: ScheduleSpaceView(self: 'phone', work: work),
      ),
    );
    await settle(tester);
    expect(find.text('The whole answer'), findsOneWidget);
    expect(find.text('The whole'), findsNothing);
    await tester.tap(find.text('The whole answer'));
    await settle(tester);
    // Full screen, under when and how it went.
    expect(find.byKey(const ValueKey('message.reader')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('schedule.result')),
        matching: find.textContaining('The whole answer', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(find.textContaining(RegExp(r'^今天 .* · 已完成$')), findsOneWidget);
  });

  testWidgets('a failed run with a partial reply shows why above it', (
    tester,
  ) async {
    final (runner, id, run) = await open(tester);
    runner.answers[run['run_id']] = 'Partial answer';
    await runner.repository.checkpoint(
      run['run_id'],
      run['control_revision'],
      'failed',
      reason: 'tool_failed',
    );
    await tester.pumpWidget(page(runner, id));
    await settle(tester);
    expect(find.text('这一步没有完成\nPartial answer'), findsOneWidget);
  });

  testWidgets('a result in markdown previews as plain words', (tester) async {
    final (runner, id, run) = await open(tester);
    runner.answers[run['run_id']] = '# 收盘分析\n\n报告已写入 `report.md`，**结论**如下';
    await runner.cancel(run['run_id'], run['control_revision']);
    await tester.pumpWidget(page(runner, id));
    await settle(tester);
    expect(find.text('收盘分析\n报告已写入 report.md，结论如下'), findsOneWidget);
    expect(find.textContaining('#'), findsNothing);
  });

  testWidgets('a run left to the computer says its result has not come yet, '
      'and opens it once the log has it', (tester) async {
    final (runner, id, run) = await open(tester);
    final slot = (run['slot'] as Map)['scheduled_at'] as String;
    await runner.repository.settleElsewhere(
      run['run_id'],
      'skipped',
      'ran_elsewhere',
    );
    final work = WorkModel('phone');
    await work.apply([
      (
        op: {'type': 'schedule.claim', 'schedule': id, 'slot': slot},
        from: 'mac',
        own: false,
      ),
    ]);
    final space = ScheduleSpaceView(
      self: 'phone',
      members: const {'phone', 'mac'},
      names: const {'mac': 'MacBook'},
      work: work,
    );
    await tester.pumpWidget(page(runner, id, space: space));
    await settle(tester);
    expect(find.text('已在 MacBook 上执行，结果尚未同步'), findsOneWidget);
    // Nothing to open yet: no dialog with an empty result.
    await tester.tap(find.text('已在 MacBook 上执行，结果尚未同步'));
    await settle(tester);
    expect(find.byKey(const ValueKey('message.reader')), findsNothing);

    await work.apply([
      (
        op: {
          'type': 'schedule.result',
          'schedule': id,
          'slot': slot,
          'status': 'done',
          'result': {'text': 'Quotes from the computer'},
        },
        from: 'mac',
        own: false,
      ),
    ]);
    await tester.pumpWidget(page(runner, id, space: space));
    await settle(tester);
    await tester.tap(find.text('Quotes from the computer'));
    await settle(tester);
    expect(find.byKey(const ValueKey('message.reader')), findsOneWidget);
    expect(
      find.textContaining(RegExp(r'^今天 .* · MacBook · 已完成$')),
      findsOneWidget,
    );
  });

  testWidgets('delete is one trash key', (tester) async {
    final (runner, id, _) = await open(tester);
    await tester.pumpWidget(page(runner, id));
    await settle(tester);
    final key = find.byKey(const ValueKey('schedule.delete'));
    expect(key, findsOneWidget);
    expect(find.byTooltip('删除定时任务'), findsOneWidget);
    expect(find.text('删除这个定时任务'), findsNothing);
  });

  testWidgets('the setup chat counts only the messages the user sees', (
    tester,
  ) async {
    final (runner, id, _) = await open(tester);
    await tester.pumpWidget(
      page(
        runner,
        id,
        conversationOf: (conversation) => conversation == 'chat:setup'
            ? {
                'id': 'chat:setup',
                'messages': [
                  {'role': 'user', 'content': 'Every morning, read'},
                  {
                    'role': 'assistant',
                    'content': '',
                    'tool_calls': [
                      {'id': 'c1'},
                    ],
                  },
                  {'role': 'tool', 'content': '{"status":"created"}'},
                  {'role': 'assistant', 'content': 'Set.'},
                ],
              }
            : null,
      ),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('schedule.setup')), findsOneWidget);
    expect(find.text('Every morning, read'), findsOneWidget);
    expect(find.text('2 条消息'), findsOneWidget);
  });

  testWidgets('the setup chat leaves out messages deleted from it', (
    tester,
  ) async {
    final (runner, id, _) = await open(tester);
    await tester.pumpWidget(
      page(
        runner,
        id,
        conversationOf: (conversation) => conversation == 'chat:setup'
            ? {
                'id': 'chat:setup',
                'messages': [
                  {'id': 'u1', 'role': 'user', 'content': 'Old ask'},
                  {
                    'id': 'u2',
                    'role': 'user',
                    'content': 'Every morning, read',
                  },
                  {'id': 'r1', 'role': 'assistant', 'content': 'Set.'},
                  {'id': 'r2', 'role': 'assistant', 'content': 'Gone.'},
                ],
                'hidden_message_ids': ['u1', 'r2'],
              }
            : null,
      ),
    );
    await settle(tester);
    expect(find.text('Every morning, read'), findsOneWidget);
    expect(find.text('Old ask'), findsNothing);
    expect(find.text('2 条消息'), findsOneWidget);
  });
}
