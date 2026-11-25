import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

void main() {
  test('workspace execution is an optional explicit schedule grant', () async {
    final repo = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => DateTime.utc(2026, 10, 17, 8),
    );
    await repo.open();
    final input = <String, dynamic>{
      'title': 'Build report',
      'goal': 'Run a report script',
      'acceptance': 'Saved report',
      'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
      'provider': 'fixture',
      'context': {'life': false, 'web': false, 'workspace': true},
    };
    final saved = await repo.create(input);
    expect(saved['context']['workspace'], true);
    input['context'] = {'life': false, 'web': false, 'workspace': 'true'};
    await expectLater(repo.create(input), throwsStateError);
    input['context'] = {'life': false, 'web': false};
    final legacy = await repo.create(input);
    expect(legacy['context']['workspace'], isNot(true));
  });
  test(
    'duplicate wakes and epoch changes keep one occurrence; unknown runs never replay',
    () async {
      var now = DateTime.utc(2026, 10, 17, 8);
      final disk = MemoryLifePersistence();
      var repo = ScheduleRepository(
        disk,
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => now,
      );
      await repo.open();
      await repo.create({
        'title': 'Fixture',
        'goal': 'Summarize my tasks',
        'acceptance': 'Return a summary',
        'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
        'provider': 'fixture',
        'context': {'life': true, 'web': false},
      });
      now = DateTime.utc(2026, 10, 17, 9, 30);
      final runs = await repo.claimDue();
      expect(runs.length, 1);
      expect(await repo.claimDue(), isEmpty);
      final id = runs.single['run_id'] as String;
      await repo.bindTask(id, 'task');
      await repo.checkpoint(id, 0, 'running');
      repo = ScheduleRepository(
        disk,
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => now,
      );
      await repo.open();
      expect(repo.run(id)['status'], 'outcome_unknown');
      expect(await repo.claimDue(), isEmpty);
      await repo.cancel(id, 0);
      await expectLater(repo.checkpoint(id, 0, 'completed'), throwsStateError);
      expect(repo.run(id)['status'], 'cancelled');
    },
  );
  test(
    'catchup only takes latest within two hours; clock rollback cannot reopen slots',
    () async {
      var now = DateTime.utc(2026, 10, 14, 8);
      final repo = ScheduleRepository(
        MemoryLifePersistence(),
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => now,
      );
      await repo.open();
      final definition = await repo.create({
        'title': 'Fixture',
        'goal': 'Read',
        'acceptance': 'Summary',
        'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
        'provider': 'fixture',
        'context': {'life': true, 'web': false},
      });
      now = DateTime.utc(2026, 10, 17, 10);
      expect((await repo.claimDue()).length, 1);
      expect(repo.items.single['missed_count'], 3);
      now = DateTime.utc(2026, 10, 16, 10);
      expect(await repo.claimDue(), isEmpty);
      expect(repo.items.single['id'], definition['id']);
    },
  );
  test('failed claim persistence cannot dispatch a run', () async {
    var now = DateTime.utc(2026, 10, 17, 8);
    final disk = MemoryLifePersistence();
    final repo = ScheduleRepository(
      disk,
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => now,
    );
    await repo.open();
    await repo.create({
      'title': 'Fixture',
      'goal': 'Read',
      'acceptance': 'Summary',
      'rule': {
        'kind': 'once',
        'timezone': 'UTC',
        'date': '2026-10-17',
        'time': '09:00',
      },
      'provider': 'fixture',
      'context': {'life': false, 'web': false},
    });
    now = DateTime.utc(2026, 10, 17, 9);
    disk.fail = true;
    await expectLater(repo.claimDue(), throwsStateError);
    expect(repo.runs, isEmpty);
    disk.fail = false;
    expect((await repo.claimDue()).length, 1);
  });
  Map<String, dynamic> input({
    Map<String, dynamic>? context,
    String? permission,
    Map<String, dynamic>? rule,
  }) => {
    'title': 'Fixture',
    'goal': 'Read',
    'acceptance': 'Summary',
    'rule': rule ?? {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
    'provider': 'fixture',
    'context': context ?? {'life': true, 'web': false},
    'permission': ?permission,
  };
  test('an interrupted run does not block the next slot', () async {
    var now = DateTime.utc(2026, 10, 17, 8);
    final disk = MemoryLifePersistence();
    ScheduleRepository open() => ScheduleRepository(
      disk,
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => now,
    );
    var repo = open();
    await repo.open();
    await repo.create(input());
    now = DateTime.utc(2026, 10, 17, 9, 30);
    final first = (await repo.claimDue()).single['run_id'] as String;
    await repo.bindTask(first, 'task');
    await repo.checkpoint(first, 0, 'running');
    // The process dies mid-run: reopening records the unknown outcome.
    repo = open();
    await repo.open();
    expect(repo.run(first)['status'], 'outcome_unknown');
    now = DateTime.utc(2026, 10, 18, 9, 30);
    final next = await repo.claimDue();
    expect(next.length, 1);
    expect(next.single['run_id'], isNot(first));
    expect(repo.items.single['missed_count'], 0);
    // The unknown run itself is never replayed.
    expect(repo.run(first)['status'], 'outcome_unknown');
  });
  test(
    'a rule stuck behind a historical unknown run fires after reopening',
    () async {
      var now = DateTime.utc(2026, 10, 20, 8);
      final disk = MemoryLifePersistence();
      var repo = ScheduleRepository(
        disk,
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => DateTime.utc(2026, 10, 17, 8),
      );
      await repo.open();
      final item = await repo.create(input());
      final stored = jsonDecode(disk.value!) as Map<String, dynamic>;
      (stored['items'] as List).single
        ..['cursor'] = DateTime.utc(2026, 10, 19, 9, 30).toIso8601String()
        ..['missed_count'] = 2;
      (stored['runs'] as List).add({
        'run_id': 'old',
        'schedule_id': item['id'],
        'definition': item,
        'slot': {'scheduled_at': '2026-10-17T09:00:00.000Z'},
        'status': 'outcome_unknown',
        'reason': 'process_interrupted',
        'control_revision': 0,
        'task_id': 'task',
        'claimed_at': '2026-10-17T09:00:00.000Z',
      });
      disk.value = jsonEncode(stored);
      repo = ScheduleRepository(
        disk,
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => now,
      );
      await repo.open();
      now = DateTime.utc(2026, 10, 20, 9, 5);
      expect((await repo.claimDue()).length, 1);
      expect(repo.items.single['missed_count'], 2);
    },
  );
  test('new rules are read-only unless a known permission is chosen', () async {
    final repo = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => DateTime.utc(2026, 10, 17, 8),
    );
    await repo.open();
    expect((await repo.create(input()))['permission'], 'read_only');
    for (final permission in ['read_only', 'confirm', 'auto']) {
      expect(
        (await repo.create(input(permission: permission)))['permission'],
        permission,
      );
    }
    await expectLater(
      repo.create(input(permission: 'everything')),
      throwsStateError,
    );
  });
  test('legacy rules migrate without gaining permissions', () async {
    final disk = MemoryLifePersistence();
    Map<String, dynamic> legacy(String id, Map<String, dynamic> context) => {
      ...input(context: context),
      'id': id,
      'owner_device_id': 'phone',
      'revision': 1,
      'enabled': true,
      'cursor': '2026-10-17T08:00:00.000Z',
      'next_slot': null,
      'missed_count': 0,
      'dst_gap_count': 0,
    };
    disk.value = jsonEncode({
      'version': 1,
      'items': [
        legacy('workspace', {'life': false, 'web': false, 'workspace': true}),
        legacy('mixed-life', {'life': true, 'web': false, 'workspace': true}),
        legacy('mixed-web', {'life': false, 'web': true, 'workspace': true}),
        legacy('life', {'life': true, 'web': false}),
        legacy('web', {'life': false, 'web': true, 'workspace': false}),
        {
          ...legacy('garbled', {
            'life': false,
            'web': false,
            'workspace': true,
          }),
          'permission': 'everything',
        },
      ],
      'runs': [],
    });
    ScheduleRepository open() => ScheduleRepository(
      disk,
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => DateTime.utc(2026, 10, 17, 8),
    );
    var repo = open();
    await repo.open();
    Map<String, dynamic> item(String id) =>
        repo.items.firstWhere((e) => e['id'] == id);
    // Unattended workspace writes were the only thing that ran without asking.
    expect(item('workspace')['permission'], 'auto');
    expect(item('workspace')['permission_migrated'], isNot(true));
    // Life writes and web fetches always asked: they must keep asking.
    for (final id in ['mixed-life', 'mixed-web']) {
      expect(item(id)['permission'], 'confirm', reason: id);
      expect(item(id)['permission_migrated'], true, reason: id);
    }
    expect(item('life')['permission'], 'read_only');
    expect(item('life')['permission_migrated'], true);
    // A present but unknown value is not a legacy rule and fails closed.
    expect(item('garbled')['permission'], 'read_only');
    expect(item('web')['permission'], 'read_only');
    expect(item('web')['permission_migrated'], isNot(true));
    // Migration is persisted and stable across restarts.
    repo = open();
    await repo.open();
    expect(item('mixed-life')['permission'], 'confirm');
    // An explicit edit clears the hint.
    final mixed = item('mixed-life');
    await repo.update(
      'mixed-life',
      mixed['revision'],
      input(
        context: {'life': true, 'web': false, 'workspace': true},
        permission: 'auto',
      ),
    );
    expect(item('mixed-life')['permission'], 'auto');
    expect(item('mixed-life').containsKey('permission_migrated'), false);
  });
  test('rules can be edited and deleted with their runs and storage', () async {
    var now = DateTime.utc(2026, 10, 17, 8);
    final purged = <String>[];
    final repo = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => now,
      purgeRun: (id) async => purged.add(id),
    );
    await repo.open();
    final created = await repo.create(input());
    final other = await repo.create(input());
    now = DateTime.utc(2026, 10, 17, 9, 30);
    final claimed = await repo.claimDue();
    final run = claimed.firstWhere((r) => r['schedule_id'] == created['id']);
    await expectLater(repo.update(created['id'], 9, input()), throwsStateError);
    final edited = await repo.update(created['id'], 1, {
      ...input(
        permission: 'confirm',
        rule: {'kind': 'daily', 'timezone': 'UTC', 'time': '11:00'},
      ),
      'title': 'Renamed',
    });
    expect(edited['title'], 'Renamed');
    expect(edited['permission'], 'confirm');
    expect(edited['revision'], 2);
    expect(edited['id'], created['id']);
    expect(edited['next_slot']['local_time'], '11:00');
    // The claimed run keeps the definition it was authorized with.
    expect(repo.run(run['run_id'])['definition']['title'], 'Fixture');
    await expectLater(
      repo.update(created['id'], 2, {...input(), 'title': ''}),
      throwsStateError,
    );
    await repo.bindTask(run['run_id'], 'task');
    await expectLater(repo.delete(created['id'], 2), throwsStateError);
    await repo.checkpoint(run['run_id'], 0, 'failed');
    await expectLater(repo.delete(created['id'], 1), throwsStateError);
    await repo.delete(created['id'], 2);
    expect(repo.items.single['id'], other['id']);
    expect(repo.runs.every((r) => r['schedule_id'] == other['id']), true);
    expect(purged, [run['run_id']]);
  });
  test('each rule keeps its latest runs and purges evicted storage', () async {
    var now = DateTime.utc(2026, 10, 1, 8);
    final purged = <String>[];
    var failing = true;
    final disk = MemoryLifePersistence();
    ScheduleRepository open() => ScheduleRepository(
      disk,
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => now,
      purgeRun: (id) async {
        if (failing) throw StateError('keychain');
        purged.add(id);
      },
    );
    var repo = open();
    await repo.open();
    await repo.create(input());
    final ids = <String>[];
    const kept = ScheduleRepository.runsKeptPerSchedule;
    for (var day = 1; day <= kept + 2; day++) {
      now = DateTime.utc(2026, 10, day, 9, 30);
      final id = (await repo.claimDue()).single['run_id'] as String;
      ids.add(id);
      await repo.bindTask(id, 'task');
      await repo.checkpoint(id, 0, 'running');
      await repo.checkpoint(id, 0, 'completed');
    }
    expect(repo.runs.map((r) => r['run_id']), ids.sublist(2));
    // A run still in flight never pushes out a finished result.
    now = DateTime.utc(2026, 10, kept + 3, 9, 30);
    final live = (await repo.claimDue()).single['run_id'];
    expect(repo.runs.map((r) => r['run_id']), [...ids.sublist(2), live]);
    // A failed keychain delete is remembered and retried, never forgotten.
    expect(purged, isEmpty);
    failing = false;
    repo = open();
    await repo.open();
    expect(purged.toSet(), ids.sublist(0, 2).toSet());
    expect(jsonDecode(disk.value!)['purge_pending'], isEmpty);
  });
  test(
    'a deferred run resumes once, expires, or yields to the next slot',
    () async {
      var now = DateTime.utc(2026, 10, 17, 8);
      final repo = ScheduleRepository(
        MemoryLifePersistence(),
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => now,
      );
      await repo.open();
      await repo.create(input(permission: 'confirm'));
      Future<String> defer() async {
        final id = (await repo.claimDue()).single['run_id'] as String;
        await repo.bindTask(id, 'task');
        await repo.checkpoint(id, 0, 'running');
        await repo.checkpoint(id, 0, 'deferred');
        return id;
      }

      now = DateTime.utc(2026, 10, 17, 9, 30);
      final first = await defer();
      await repo.releaseDeferred(first, resume: true);
      expect(repo.run(first)['status'], 'claimed');
      expect(repo.run(first)['task_id'], isNull);
      await expectLater(
        repo.releaseDeferred(first, resume: true),
        throwsStateError,
      );
      await repo.bindTask(first, 'task');
      await repo.checkpoint(first, 0, 'running');
      await repo.checkpoint(first, 0, 'deferred');
      await repo.releaseDeferred(first, resume: false);
      expect(repo.run(first)['status'], 'failed');
      now = DateTime.utc(2026, 10, 18, 9, 30);
      final second = await defer();
      now = DateTime.utc(2026, 10, 19, 9, 30);
      final third = (await repo.claimDue()).single['run_id'];
      expect(third, isNot(second));
      expect(repo.run(second)['status'], 'failed');
      expect(repo.run(second)['reason'], 'superseded_by_next_slot');
    },
  );
  test(
    'the device IANA zone is the default, with UTC as the fallback',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      expect(await ScheduleClock().localTimezone(), 'UTC');
      messenger.setMockMethodCallHandler(
        ScheduleClock.channel,
        (call) async => call.method == 'localTimezone' ? 'Asia/Shanghai' : null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(ScheduleClock.channel, null),
      );
      expect(await ScheduleClock().localTimezone(), 'Asia/Shanghai');
    },
  );
}
