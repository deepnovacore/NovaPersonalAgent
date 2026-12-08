import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/schedule_wake.dart';
import 'package:nova_mobile/sync/schedule_reminders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 12, 8, 6);
  Map<String, Object?> todo(
    String id, {
    String? at,
    String status = 'open',
    String title = 'Hand in the report',
  }) => {
    'id': id,
    'title': title,
    'status': status,
    'version': 3,
    'remind_at': ?at,
  };

  group('planTodoReminders', () {
    test('an open todo with a time ahead rings at that time', () {
      final plan = planTodoReminders(
        todos: [todo('a' * 64, at: '2026-12-08T15:00:00+08:00')],
        now: now,
      );
      expect(plan, hasLength(1));
      expect(plan.single.at, DateTime.utc(2026, 12, 8, 7));
      expect(plan.single.todo, 'a' * 64);
      expect(plan.single.tag, 'todo-${'a' * 40}');
      expect(plan.single.tag.length, lessThanOrEqualTo(64));
      expect(plan.single.title, 'Hand in the report');
    });

    test('past, closed, untimed and malformed todos stay silent', () {
      final plan = planTodoReminders(
        todos: [
          todo('past', at: '2026-12-08T13:00:00+08:00'),
          todo('done', at: '2026-12-08T15:00:00+08:00', status: 'done'),
          todo('gone', at: '2026-12-08T15:00:00+08:00', status: 'cancelled'),
          todo('none'),
          todo('bad', at: 'tomorrow'),
          'not a row',
        ],
        now: now,
      );
      expect(plan, isEmpty);
    });

    test('doing and waiting todos still ring', () {
      final plan = planTodoReminders(
        todos: [
          todo('d', at: '2026-12-08T15:00:00+08:00', status: 'doing'),
          todo('w', at: '2026-12-08T16:00:00+08:00', status: 'waiting'),
        ],
        now: now,
      );
      expect(plan.map((r) => r.todo), ['d', 'w']);
    });
  });

  test('mergeReminders books whatever rings soonest, either kind', () {
    Reminder r(String tag, int minutes, {String? todo}) => (
      tag: tag,
      title: tag,
      body: '',
      at: now.add(Duration(minutes: minutes)),
      todo: todo,
    );
    // Sixty far todos never crowd out a task due in a minute.
    final todos = [for (var i = 0; i < 60; i++) r('t$i', 1000 + i, todo: 'x')];
    final merged = mergeReminders(todos, [r('soon', 1)]);
    expect(merged, hasLength(reminderCap));
    expect(merged.first.tag, 'soon');
    expect(
      merged.map((m) => m.at).toList(),
      [...merged.map((m) => m.at)]..sort(),
    );
  });

  test('closedReminderTags takes back closed and vanished reminders only', () {
    final tags = closedReminderTags(
      todos: [
        todo('open', at: '2026-12-08T15:00:00+08:00'),
        todo('done', at: '2026-12-08T13:00:00+08:00', status: 'done'),
        todo('old', at: '2026-11-01T09:00:00+08:00', status: 'done'),
      ],
      booked: {todoReminderTag('gone'), todoReminderTag('open')},
      now: now,
    );
    expect(tags, [todoReminderTag('done'), todoReminderTag('gone')]..sort());
  });

  test('ScheduleReminders books nothing until life is open', () async {
    final booked = <List<Reminder>>[];
    List<Object?>? rows;
    final changes = ValueNotifier(0);
    final reminders = ScheduleReminders(
      repository: null,
      space: () => (shared: false, device: 'd', finished: null),
      todos: () => rows,
      todoChanges: changes,
      book: (plan) async {
        booked.add(plan);
        return true;
      },
      dismiss: (_) async {},
      now: () => now,
    );
    await Future<void>.delayed(Duration.zero);
    expect(booked, isEmpty);
    rows = [todo('a', at: '2026-12-08T15:00:00+08:00')];
    changes.value++;
    await Future<void>.delayed(Duration.zero);
    expect(booked.single.single.todo, 'a');
    reminders.dispose();
  });

  test('reminderMoment keeps the local offset, to the second', () {
    final moment = reminderMoment(DateTime.utc(2026, 12, 8, 7, 5, 9));
    expect(
      RegExp(
        r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$',
      ).hasMatch(moment),
      isTrue,
    );
    expect(DateTime.parse(moment), DateTime.utc(2026, 12, 8, 7, 5, 9));
  });

  group('reminderActionUpdate', () {
    final due = DateTime.utc(2026, 12, 8, 7);
    ReminderAction action(String kind, {DateTime? until, DateTime? at}) =>
        (todo: 'a', action: kind, at: now, due: at ?? due, until: until);
    final open = {
      'id': 'a',
      'version': 3,
      'status': 'doing',
      'remind_at': '2026-12-08T15:00:00+08:00',
    };

    test('done closes the todo and remembers its status for undo', () {
      final next = reminderActionUpdate(action('done'), open)!;
      expect(next.update, {
        'op': 'update',
        'kind': 'todo',
        'id': 'a',
        'expected_version': 3,
        'status': 'done',
      });
      final undo = reminderActionUpdate(action('undo_done'), {
        ...open,
        'status': 'done',
      }, undo: next.undo);
      expect(undo?.update['status'], 'doing');
    });

    test('a stale notification changes nothing', () {
      final moved = {...open, 'remind_at': '2026-12-08T18:00:00+08:00'};
      expect(reminderActionUpdate(action('done'), moved), isNull);
      expect(
        reminderActionUpdate(
          action('snooze', until: now.add(const Duration(minutes: 10))),
          moved,
        ),
        isNull,
      );
    });

    test('snooze moves the reminder; its undo puts the old time back', () {
      final until = now.add(const Duration(minutes: 10));
      final next = reminderActionUpdate(action('snooze', until: until), open)!;
      expect(next.update['remind_at'], reminderMoment(until));
      final snoozed = {...open, 'remind_at': next.update['remind_at']};
      final undo = reminderActionUpdate(
        action('undo_snooze'),
        snoozed,
        undo: next.undo,
      );
      expect(undo?.update['remind_at'], '2026-12-08T15:00:00+08:00');
      // Moved again meanwhile: the undo leaves the newer time alone.
      expect(
        reminderActionUpdate(action('undo_snooze'), open, undo: next.undo),
        isNull,
      );
    });

    test('a gone or already closed todo ignores the button', () {
      expect(reminderActionUpdate(action('done'), null), isNull);
      expect(
        reminderActionUpdate(action('done'), {...open, 'status': 'done'}),
        isNull,
      );
      expect(reminderActionUpdate(action('snooze'), open), isNull);
      expect(reminderActionUpdate(action('undo_done'), open), isNull);
    });
  });
}
