import 'dart:async';

import 'package:flutter/foundation.dart' show Listenable;

import '../agent_core/schedule_repository.dart';
import '../agent_core/schedule_wake.dart';
import '../space/space_language.dart';
import 'space_schedules.dart' show noticeTag;

// 15 §3.5: "time's up" reminders as local calendar notifications.
// T1, the phone alone: at the next run of each task; a tap opens the app,
// whose foreground wake runs it. T2, other devices in the Space: 30 minutes
// after the slot, the moment this phone would take an `auto` task over
// (T7); the result notice withdraws it natively. Pinned to this phone it
// stays at the slot (the run waits for the foreground); pinned elsewhere
// this phone could not run it, so nothing is booked.

const fallbackDelay = Duration(minutes: 30);

/// iOS keeps 64 pending notifications per app: room is left for the rest.
const reminderCap = 60;

/// What the Space says, read at planning time. [shared] is true only with
/// other members; [finished] tells a slot whose result is in the work log.
typedef ReminderSpace = ({
  bool shared,
  String device,
  bool Function(String schedule, String slot)? finished,
});

List<Reminder> planReminders({
  required List<Map<String, dynamic>> items,
  required List<Map<String, dynamic>> runs,
  required ReminderSpace space,
  required DateTime now,
}) {
  final out = <Reminder>[];
  for (final item in items) {
    final id = item['id'];
    if (id is! String || item['enabled'] != true) continue;
    final executor = space.shared
        ? ((item['space'] as Map?)?['executor'] as String? ?? 'auto')
        : space.device;
    if (executor != space.device && executor != 'auto') continue;
    final delay = executor == 'auto' && space.shared
        ? fallbackDelay
        : Duration.zero;
    // A slot still waiting for its claim, then the next one: the earliest
    // still ahead is booked, one per task.
    final slots = [
      for (final run in runs)
        if (run['schedule_id'] == id && run['status'] == 'claimed')
          (run['slot'] as Map?)?['scheduled_at'],
      (item['next_slot'] as Map?)?['scheduled_at'],
    ];
    DateTime? at;
    for (final slot in slots) {
      if (slot is! String) continue;
      final time = DateTime.tryParse(slot)?.add(delay);
      if (time == null || !time.isAfter(now)) continue;
      if (space.finished?.call(id, slot) ?? false) continue;
      if (at == null || time.isBefore(at)) at = time;
    }
    if (at == null) continue;
    final raw = item['title'];
    out.add((
      tag: noticeTag(id),
      title: raw is String && raw.trim().isNotEmpty
          ? raw.trim()
          : spaceText('定时任务', 'Scheduled task'),
      body: spaceText('到点了，点开开始。', 'Time is up. Open to start.'),
      at: at,
      todo: null,
    ));
  }
  out.sort((a, b) => a.at.compareTo(b.at));
  return out.take(reminderCap).toList();
}

/// A todo's own reminder: an open todo whose `remind_at` is still ahead
/// rings on every device that holds the Space (each books its own copy;
/// Done anywhere closes the todo, so the others withdraw on their next
/// plan). The tag stays within the native 64-character limit.
List<Reminder> planTodoReminders({
  required List<Object?> todos,
  required DateTime now,
}) {
  final out = <Reminder>[];
  for (final row in todos) {
    if (row is! Map) continue;
    final id = row['id'], title = row['title'], at = row['remind_at'];
    if (id is! String || id.isEmpty || title is! String || at is! String) {
      continue;
    }
    if (!const ['open', 'doing', 'waiting'].contains(row['status'])) continue;
    final time = DateTime.tryParse(at);
    if (time == null || !time.isAfter(now)) continue;
    final local = time.toLocal();
    final clock =
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    out.add((
      tag: todoReminderTag(id),
      title: title.trim().isEmpty ? spaceText('提醒', 'Reminder') : title.trim(),
      body: spaceText('$clock · 到点了', '$clock · Time is up'),
      at: time,
      todo: id,
    ));
  }
  return out;
}

/// [time] as a todo's `remind_at`: local wall clock with its offset, to
/// the second, e.g. 2026-12-08T15:00:00+08:00.
String reminderMoment(DateTime time) {
  final local = time.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  final offset = local.timeZoneOffset;
  final minutes = offset.inMinutes.abs();
  return '${local.year.toString().padLeft(4, '0')}-${two(local.month)}-'
      '${two(local.day)}T${two(local.hour)}:${two(local.minute)}:'
      '${two(local.second)}${offset.isNegative ? '-' : '+'}'
      '${two(minutes ~/ 60)}:${two(minutes % 60)}';
}

/// What a button press replaced, so its undo puts back exactly that and
/// only while the todo still holds what the press wrote.
typedef ReminderUndo = ({String? status, String? remindAt, String? wrote});

bool _sameMoment(Object? a, DateTime? b) {
  final parsed = a is String ? DateTime.tryParse(a) : null;
  return parsed != null &&
      b != null &&
      parsed.difference(b).inMilliseconds.abs() < 1000;
}

/// The life update a reminder's button stands for, against [row] as it is
/// now, with what to keep for its undo; null when the todo is gone, the
/// button belonged to a reminder the todo no longer has (moved or done
/// elsewhere), or nothing is left to undo.
({Map<String, dynamic> update, ReminderUndo? undo})? reminderActionUpdate(
  ReminderAction action,
  Map? row, {
  ReminderUndo? undo,
}) {
  if (row == null || row['version'] is! int) return null;
  final base = {
    'op': 'update',
    'kind': 'todo',
    'id': action.todo,
    'expected_version': row['version'],
  };
  final status = row['status'] as String?, remindAt = row['remind_at'];
  final open = const ['open', 'doing', 'waiting'].contains(status);
  // A stale notification (the todo moved meanwhile) changes nothing.
  final current = action.due == null || _sameMoment(remindAt, action.due);
  switch (action.action) {
    case 'done' when open && current:
      return (
        update: {...base, 'status': 'done'},
        undo: (status: status, remindAt: null, wrote: null),
      );
    case 'snooze' when open && current && action.until != null:
      final wrote = reminderMoment(action.until!);
      return (
        update: {...base, 'remind_at': wrote},
        undo: (status: null, remindAt: remindAt as String?, wrote: wrote),
      );
    // Only a done this device's press wrote: never another device's.
    case 'undo_done' when status == 'done' && undo?.status != null:
      return (update: {...base, 'status': undo!.status}, undo: null);
    case 'undo_snooze'
        when open &&
            undo != null &&
            undo.wrote != null &&
            remindAt == undo.wrote:
      return (update: {...base, 'remind_at': undo.remindAt}, undo: null);
  }
  return null;
}

/// Whether a reminder set just now will show, asked when the user sets one
/// (the moment notifications are needed, never at launch): `ok`,
/// `asking_permission` (the system prompt is up), `notifications_off` or
/// `may_be_late` (no exact alarms here).
Future<String> reminderDelivery() async {
  final readiness = await ScheduleWake.reminderReadiness();
  if (readiness == null) return 'ok';
  if (readiness.notifications == 'undecided') {
    await ScheduleWake.requestNotifications();
    // iOS answers once the person chose; Android's prompt is still up.
    final after = await ScheduleWake.reminderReadiness();
    if (after == null || after.notifications == 'undecided') {
      return 'asking_permission';
    }
    if (after.notifications == 'denied') return 'notifications_off';
    return after.exact ? 'ok' : 'may_be_late';
  }
  if (readiness.notifications == 'denied') return 'notifications_off';
  return readiness.exact ? 'ok' : 'may_be_late';
}

String todoReminderTag(String todoId) {
  final safe = todoId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
  return 'todo-${safe.length > 40 ? safe.substring(0, 40) : safe}';
}

/// Both kinds, the soonest first: when the platform cap bites, what rings
/// next is booked and a far one waits for a later plan.
List<Reminder> mergeReminders(List<Reminder> todos, List<Reminder> tasks) => ([
  ...todos,
  ...tasks,
]..sort((a, b) => a.at.compareTo(b.at))).take(reminderCap).toList();

/// Within the last day or ahead: a notification that may still be showing.
bool _recent(Object? remindAt, DateTime now) {
  final at = remindAt is String ? DateTime.tryParse(remindAt) : null;
  return at != null && at.isAfter(now.subtract(const Duration(days: 1)));
}

/// The tags of todo reminders to take back: todos closed since, and ones
/// gone from the Space, among those [booked] before.
List<String> closedReminderTags({
  required List<Object?> todos,
  required Set<String> booked,
  required DateTime now,
}) {
  final open = <String>{}, closed = <String>{};
  for (final row in todos) {
    if (row is! Map || row['id'] is! String) continue;
    final tag = todoReminderTag(row['id'] as String);
    if (const ['open', 'doing', 'waiting'].contains(row['status']) &&
        row['remind_at'] is String) {
      open.add(tag);
    } else if (booked.contains(tag) || _recent(row['remind_at'], now)) {
      closed.add(tag);
    }
  }
  return {...closed, ...booked.difference(open)}.toList()..sort();
}

/// Notifications booked beside the scheduler's and the todos': [reminders]
/// read at planning time, a change announced to listeners.
abstract interface class ExtraReminders implements Listenable {
  List<Reminder> get reminders;
}

/// Keeps the booked reminders in step with [repository] and the Space.
/// Native calls go out one at a time and only when the plan changed, except
/// [refresh] with `force` (each app open: the system may have shown or
/// dropped some meanwhile).
class ScheduleReminders {
  ScheduleReminders({
    required this.repository,
    required this.space,
    this.todos,
    this.todoChanges,
    this.extra,
    this.book = ScheduleWake.remind,
    this.dismiss = ScheduleWake.dismissReminders,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    repository?.addListener(refresh);
    todoChanges?.addListener(refresh);
    extra?.addListener(refresh);
    refresh(force: true);
  }

  /// Null where this device runs no scheduled tasks: only todos ring.
  final ScheduleRepository? repository;

  /// The Space's todos, read at planning time; [todoChanges] says when.
  /// Null from it while life is not open yet: nothing is booked then, so a
  /// cold start never clears the reminders the system already holds.
  final List<Object?>? Function()? todos;
  final Future<void> Function(List<String> tags) dismiss;

  /// Todo reminder tags this device has booked (or would take back).
  final _todoTags = <String>{};
  String? _dismissed;
  final Listenable? todoChanges;

  /// Other notifications this device books with the rest (the morning
  /// weather brief): the platform keeps one set, so they ride along.
  final ExtraReminders? extra;
  ReminderSpace Function() space;

  /// True once the platform holds the whole set.
  final Future<bool> Function(List<Reminder>) book;
  final DateTime Function() _now;
  String? _last;
  bool _busy = false, _again = false, _force = false, _closed = false;

  void refresh({bool force = false}) {
    if (_closed) return;
    _force |= force;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    unawaited(() async {
      try {
        do {
          _again = false;
          final now = _now(), repository = this.repository;
          final rows = todos == null ? const <Object?>[] : todos!();
          if (rows == null) continue;
          if (todos != null) {
            final gone = closedReminderTags(
              todos: rows,
              booked: _todoTags,
              now: now,
            );
            final key = gone.join(',');
            if (gone.isEmpty) {
              _dismissed = null;
            } else if (key != _dismissed) {
              _dismissed = key;
              await dismiss(gone);
            }
            _todoTags.removeAll(gone);
          }
          final todoPlan = planTodoReminders(todos: rows, now: now);
          _todoTags.addAll(todoPlan.map((r) => r.tag));
          final plan = mergeReminders(
            [...todoPlan, ...?extra?.reminders],
            repository == null
                ? <Reminder>[]
                : planReminders(
                    items: repository.items,
                    runs: repository.runs,
                    space: space(),
                    now: now,
                  ),
          );
          final key = [
            for (final r in plan)
              '${r.tag}|${r.at.millisecondsSinceEpoch}|${r.title}|${r.body}|${r.todo}',
          ].join('\n');
          if (key == _last && !_force) continue;
          _force = false;
          _last = null;
          if (await book(plan)) _last = key;
        } while (_again && !_closed);
      } finally {
        _busy = false;
      }
    }());
  }

  void dispose() {
    _closed = true;
    repository?.removeListener(refresh);
    todoChanges?.removeListener(refresh);
    extra?.removeListener(refresh);
  }
}
