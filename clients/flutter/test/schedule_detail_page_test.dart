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
    List<Map<String, dynamic>> opened = const [],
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
      onResult: (run) async => opened.add(run),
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
    await tester.pumpAndSettle();
    expect(find.text('Here is the answer'), findsNothing);
    // It settles: the answer read while it was going is not kept.
    runner.answers[run['run_id']] = 'Here is the answer';
    await runner.cancel(run['run_id'], run['control_revision']);
    await tester.pumpAndSettle();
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
    final opened = <Map<String, dynamic>>[];
    await tester.pumpWidget(
      page(
        runner,
        id,
        opened: opened,
        space: ScheduleSpaceView(self: 'phone', work: work),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('The whole answer'), findsOneWidget);
    expect(find.text('The whole'), findsNothing);
    await tester.tap(find.text('The whole answer'));
    await tester.pumpAndSettle();
    expect(opened.single['run_id'], run['run_id']);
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
    await tester.pumpAndSettle();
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
    await tester.pumpAndSettle();
    expect(find.text('Every morning, read'), findsOneWidget);
    expect(find.text('Old ask'), findsNothing);
    expect(find.text('2 条消息'), findsOneWidget);
  });
}
