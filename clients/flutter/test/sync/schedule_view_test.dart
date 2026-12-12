import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/schedule_view.dart';
import 'package:nova_mobile/sync/work_log.dart';
import 'package:nova_mobile/ui/schedule_detail_page.dart';

// Board B ④: the list says when; a line only when the latest run went wrong;
// the detail says which device ran each one.

void main() {
  final now = DateTime(2026, 12, 4, 10); // A Friday, local time.

  test('when, in local words', () {
    expect(scheduleWhen(DateTime(2026, 12, 4, 17), now, 'zh'), '今天 17:00');
    expect(scheduleWhen(DateTime(2026, 12, 5, 8), now, 'zh'), '明天 8:00');
    expect(scheduleWhen(DateTime(2026, 12, 3, 8), now, 'zh'), '昨天 8:00');
    expect(scheduleWhen(DateTime(2026, 12, 2, 8), now, 'zh'), '前天 8:00');
    expect(scheduleWhen(DateTime(2026, 12, 7, 7, 30), now, 'zh'), '周一 7:30');
    expect(
      scheduleWhen(DateTime(2026, 12, 20, 9), now, 'zh'),
      '12月20日 周日 9:00',
    );
    expect(scheduleWhen(DateTime(2026, 12, 5, 8), now, 'en'), 'Tomorrow 8:00');
    expect(scheduleNext({'enabled': false}, now, 'zh'), '已暂停');
    expect(scheduleNext({'enabled': true}, now, 'zh'), '没有下一次了');
  });

  final item = {
    'id': 's1',
    'enabled': true,
    'next_slot': {'scheduled_at': '2026-12-05T00:00:00.000Z'},
  };
  Map<String, dynamic> run(
    String slot,
    String status, {
    bool tookOver = false,
    String executor = 'auto',
  }) => {
    'run_id': 'r-$slot',
    'schedule_id': 's1',
    'status': status,
    'slot': {'scheduled_at': slot},
    'definition': {
      'space': {'executor': executor},
    },
    'took_over': ?(tookOver ? true : null),
  };

  test('a missed run is on the list with the offline owner; a later good '
      'one clears it', () async {
    final work = WorkModel('phone');
    final space = ScheduleSpaceView(
      self: 'phone',
      members: const {'phone', 'mac'},
      names: const {'mac': 'MacBook Pro'},
      owner: 'mac',
      work: work,
    );
    final runs = [run('2026-12-04T01:00:00.000Z', 'missed')];
    final problem = scheduleProblem(item, runs, space)!;
    expect(
      scheduleProblemText(item, problem, space, now, 'zh'),
      endsWith('未执行：MacBook Pro 不在线'),
    );
    // Alone: no device to blame.
    expect(
      scheduleProblemText(item, problem, ScheduleSpaceView.alone, now, 'zh'),
      endsWith('未执行：计划时间无设备执行'),
    );
    await work.apply([
      for (final op in [
        {
          'type': 'schedule.claim',
          'schedule': 's1',
          'slot': '2026-12-05T01:00:00.000Z',
        },
        {
          'type': 'schedule.result',
          'schedule': 's1',
          'slot': '2026-12-05T01:00:00.000Z',
          'status': 'done',
          'result': {'text': 'ok'},
        },
      ])
        (op: op, from: 'mac', own: false),
    ]);
    expect(scheduleProblem(item, runs, space), isNull);
    final recent = scheduleRecent(item, runs, space);
    expect(recent.map((e) => (e.device, e.status)), [
      ('mac', 'completed'),
      ('phone', 'missed'),
    ]);
    // The computer's result reads from the log; the phone's own has none there.
    expect(recent.map((e) => e.text), ['ok', null]);
  });

  test('a slot this phone ran for the computer is "补执行"; one it skipped is '
      'told by the log', () async {
    final work = WorkModel('phone');
    final space = ScheduleSpaceView(
      self: 'phone',
      members: const {'phone', 'mac'},
      names: const {'mac': 'MacBook Pro', 'phone': 'iPhone'},
      owner: 'mac',
      work: work,
    );
    const mine = '2026-12-03T01:00:00.000Z',
        theirs = '2026-12-02T01:00:00.000Z';
    await work.apply([
      for (final (slot, from) in [(mine, 'phone'), (theirs, 'mac')]) ...[
        (
          op: {'type': 'schedule.claim', 'schedule': 's1', 'slot': slot},
          from: from,
          own: from == 'phone',
        ),
        (
          op: {
            'type': 'schedule.result',
            'schedule': 's1',
            'slot': slot,
            'status': 'done',
            'result': {'text': 'ok'},
          },
          from: from,
          own: from == 'phone',
        ),
      ],
    ]);
    final runs = [
      run(mine, 'completed', tookOver: true),
      run(theirs, 'skipped'),
    ];
    final recent = scheduleRecent(item, runs, space);
    expect(recent.first.run?['run_id'], 'r-$mine');
    expect(scheduleEntryStatus(item, recent.first, space, 'zh'), '补执行');
    expect(recent.last.device, 'mac');
    expect(recent.last.run, isNull);
    expect(scheduleEntryStatus(item, recent.last, space, 'zh'), '已完成');
    // Claimed as the owner, not in its place: just done.
    final entry = scheduleRecent(item, [run(mine, 'completed')], space).first;
    expect(scheduleEntryStatus(item, entry, space, 'zh'), '已完成');
  });

  test('a slot passed over leaves no run but shows; a cancelled run in the '
      'log stays cancelled', () async {
    final work = WorkModel('phone');
    final space = ScheduleSpaceView(
      self: 'phone',
      members: const {'phone', 'mac'},
      work: work,
    );
    final missed = {
      ...item,
      'missed_at': '2026-12-04T01:00:00.000Z',
      'missed_executor': 'iphone',
    };
    final problem = scheduleProblem(missed, const [], space)!;
    expect(problem.status, 'missed');
    // Pinned to the phone then: nobody else is blamed, whatever it is now.
    expect(
      scheduleProblemText(
        item,
        problem,
        ScheduleSpaceView(
          self: 'phone',
          members: const {'phone', 'mac'},
          owner: 'mac',
          work: work,
        ),
        now,
        'zh',
      ),
      endsWith('未执行：计划时间无设备执行'),
    );
    // Another device claimed that slot: theirs, not a miss here.
    await work.apply([
      (
        op: {
          'type': 'schedule.claim',
          'schedule': 's1',
          'slot': '2026-12-04T01:00:00.000Z',
        },
        from: 'mac',
        own: false,
      ),
    ]);
    expect(scheduleProblem(missed, const [], space), isNull);
    const slot = '2026-12-04T05:00:00.000Z';
    await work.apply([
      (
        op: {'type': 'schedule.claim', 'schedule': 's1', 'slot': slot},
        from: 'phone',
        own: true,
      ),
      (
        op: {
          'type': 'schedule.result',
          'schedule': 's1',
          'slot': slot,
          'status': 'failed',
          'result': {'outcome': 'cancelled'},
        },
        from: 'phone',
        own: true,
      ),
    ]);
    expect(scheduleRecent(missed, const [], space).first.status, 'cancelled');
    expect(scheduleProblem(missed, const [], space), isNull);
    // "Unknown" in the log, cancelled here afterwards: cancelled.
    const unknown = '2026-12-04T06:00:00.000Z';
    await work.apply([
      (
        op: {'type': 'schedule.claim', 'schedule': 's1', 'slot': unknown},
        from: 'phone',
        own: true,
      ),
      (
        op: {
          'type': 'schedule.result',
          'schedule': 's1',
          'slot': unknown,
          'status': 'unknown',
          'result': {'outcome': 'outcome_unknown'},
        },
        from: 'phone',
        own: true,
      ),
    ]);
    expect(
      scheduleRecent(missed, [run(unknown, 'cancelled')], space).first.status,
      'cancelled',
    );
  });
}
