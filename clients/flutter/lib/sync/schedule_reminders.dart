import 'dart:async';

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
    ));
  }
  out.sort((a, b) => a.at.compareTo(b.at));
  return out.take(reminderCap).toList();
}

/// Keeps the booked reminders in step with [repository] and the Space.
/// Native calls go out one at a time and only when the plan changed, except
/// [refresh] with `force` (each app open: the system may have shown or
/// dropped some meanwhile).
class ScheduleReminders {
  ScheduleReminders({
    required this.repository,
    required this.space,
    this.book = ScheduleWake.remind,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    repository.addListener(refresh);
    refresh(force: true);
  }

  final ScheduleRepository repository;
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
          final plan = planReminders(
            items: repository.items,
            runs: repository.runs,
            space: space(),
            now: _now(),
          );
          final key = [
            for (final r in plan)
              '${r.tag}|${r.at.millisecondsSinceEpoch}|${r.title}|${r.body}',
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
    repository.removeListener(refresh);
  }
}
