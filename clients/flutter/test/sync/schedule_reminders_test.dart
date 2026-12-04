import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/agent_core/schedule_wake.dart';
import 'package:nova_mobile/sync/schedule_reminders.dart';
import 'package:nova_mobile/sync/space_schedules.dart' show noticeTag;

import '../local_life_test.dart' show MemoryLifePersistence;

// 15 §3.5: T1 reminders at the slot when the phone is alone; T2 fallbacks
// 30 minutes after it when other devices may run the task.

final now = DateTime.utc(2026, 12, 4, 7);

Map<String, dynamic> item(
  String id, {
  String at = '2026-12-04T08:00:00.000Z',
  bool enabled = true,
  String? executor,
}) => {
  'id': id,
  'title': '每日英语',
  'enabled': enabled,
  'next_slot': {'scheduled_at': at},
  if (executor != null) 'space': {'executor': executor},
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  binding.platformDispatcher.localeTestValue = const Locale('zh');
  const alone = (shared: false, device: 'iphone', finished: null);

  test('T1: the next slot of each enabled task, earliest first', () {
    final plan = planReminders(
      items: [
        item('b', at: '2026-12-05T09:00:00.000Z'),
        item('a'),
        item('off', enabled: false),
        item('past', at: '2026-12-04T06:00:00.000Z'),
        // Pinned elsewhere means nothing to the phone alone.
        item('pinned', executor: 'mac'),
      ],
      runs: const [],
      space: alone,
      now: now,
    );
    expect(plan.map((r) => r.tag), [
      noticeTag('a'),
      noticeTag('pinned'),
      noticeTag('b'),
    ]);
    expect(plan.first.at, DateTime.utc(2026, 12, 4, 8));
    expect(plan.first.title, '每日英语');
    expect(plan.first.body, '到点了，点开开始。');
  });

  test('T2: auto 30 minutes late, pinned here on time, pinned elsewhere '
      'none; a slot with its result in is skipped', () {
    final done = <(String, String)>{};
    final shared = (
      shared: true,
      device: 'iphone',
      finished: (String s, String slot) => done.contains((s, slot)),
    );
    List<Reminder> plan() => planReminders(
      items: [
        item('auto'),
        item('here', executor: 'iphone'),
        item('mac', executor: 'mac'),
      ],
      runs: const [],
      space: shared,
      now: now,
    );
    expect(
      {for (final r in plan()) r.tag: r.at},
      {
        noticeTag('here'): DateTime.utc(2026, 12, 4, 8),
        noticeTag('auto'): DateTime.utc(2026, 12, 4, 8, 30),
      },
    );
    done.add(('auto', '2026-12-04T08:00:00.000Z'));
    expect(plan().map((r) => r.tag), [noticeTag('here')]);
  });

  test('a slot still waiting for its claim keeps its fallback after the '
      'next slot moved on', () {
    final plan = planReminders(
      items: [item('auto', at: '2026-12-05T08:00:00.000Z')],
      runs: [
        {
          'schedule_id': 'auto',
          'status': 'claimed',
          'slot': {'scheduled_at': '2026-12-04T06:45:00.000Z'},
        },
        {
          'schedule_id': 'auto',
          'status': 'skipped',
          'slot': {'scheduled_at': '2026-12-04T06:50:00.000Z'},
        },
      ],
      space: (shared: true, device: 'iphone', finished: null),
      now: now,
    );
    expect(plan.single.at, DateTime.utc(2026, 12, 4, 7, 15));
  });

  test('at most 60 are booked', () {
    final plan = planReminders(
      items: [
        for (var i = 0; i < 70; i++)
          item('t$i', at: now.add(Duration(minutes: 70 - i)).toIso8601String()),
      ],
      runs: const [],
      space: alone,
      now: now,
    );
    expect(plan, hasLength(reminderCap));
    expect(plan.first.tag, noticeTag('t69'));
  });

  test('booked again when the tasks change, and on each open', () async {
    final repository = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'iphone',
      clock: ScheduleClock(),
      now: () => now,
    );
    await repository.open();
    final booked = <List<Reminder>>[];
    final reminders = ScheduleReminders(
      repository: repository,
      space: () => alone,
      book: (list) async {
        booked.add(list);
        return true;
      },
      now: () => now,
    );
    await pumpEventQueue();
    expect(booked, [isEmpty]);
    await repository.create({
      'title': '每日英语',
      'goal': '一个单词',
      'acceptance': '给出例句',
      'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
      'provider': 'https://example.test|m',
      'context': {'life': false, 'web': false},
    });
    await pumpEventQueue();
    expect(booked.last.single.at, DateTime.utc(2026, 12, 4, 9));
    final count = booked.length;
    reminders.refresh();
    await pumpEventQueue();
    expect(booked, hasLength(count));
    reminders.refresh(force: true);
    await pumpEventQueue();
    expect(booked, hasLength(count + 1));
    reminders.dispose();
    repository.dispose();
  });

  test('a refused booking is tried again on the next change', () async {
    final repository = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'iphone',
      clock: ScheduleClock(),
      now: () => now,
    );
    await repository.open();
    var accept = false, calls = 0;
    final reminders = ScheduleReminders(
      repository: repository,
      space: () => alone,
      book: (_) async {
        calls++;
        return accept;
      },
      now: () => now,
    );
    await pumpEventQueue();
    expect(calls, 1);
    accept = true;
    reminders.refresh();
    await pumpEventQueue();
    expect(calls, 2);
    reminders.refresh();
    await pumpEventQueue();
    expect(calls, 2);
    reminders.dispose();
    repository.dispose();
  });
}
