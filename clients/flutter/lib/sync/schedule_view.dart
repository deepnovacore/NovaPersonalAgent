import 'work_log.dart';
import '../ui/date_words.dart';

// Board B ④: what the schedule
// list and detail say. Normally only the next time; which device runs a task
// is in the detail, and on the list only when something went wrong.

/// What the Space says about schedules, read when the page builds.
class ScheduleSpaceView {
  const ScheduleSpaceView({
    required this.self,
    this.members = const {},
    this.names = const {},
    this.owner,
    this.work,
    this.kinds = const {},
  });

  /// No Space, or this phone alone in it.
  static const alone = ScheduleSpaceView(self: '');

  final String self;
  final Set<String> members;
  final Map<String, String> names;

  /// The device that takes `auto` tasks (the background owner), when known.
  final String? owner;
  final WorkModel? work;

  /// Each member's kind as the hub last saw it ('desktop', 'phone'…), when
  /// known: only a computer serves another device's 「立即执行」.
  final Map<String, String?> kinds;

  /// Other members besides this phone: who runs a task can differ.
  bool get shared => members.any((m) => m != self);

  /// The other members, for "执行设备".
  List<String> get devices => [
    self,
    ...(members.where((m) => m != self).toList()..sort()),
  ];

  String name(String device, String language) {
    final known = names[device];
    if (known != null && known.isNotEmpty) return known;
    if (device == self) return language == 'zh' ? '这台手机' : 'This phone';
    final short = device.length < 4 ? device : device.substring(0, 4);
    return language == 'zh'
        ? '设备 ${short.toUpperCase()}'
        : 'Device ${short.toUpperCase()}';
  }

  /// Finished runs of [schedule] in the work log: slot → (device, status,
  /// text), the status in the runner's words and the result's text as the
  /// log keeps it (2000 characters at most). The result's own `outcome` says
  /// more than the log's three (a cancelled run is `failed` there).
  Map<String, ({String device, String status, String? text})> results(
    String schedule,
  ) {
    final prefix = 'schedule:$schedule|';
    return {
      for (final e in (work?.items ?? const <String, Map>{}).entries)
        if (e.key.startsWith(prefix) &&
            e.value['state'] == 'finished' &&
            e.value['claimer'] is String &&
            e.value['status'] is String)
          e.key.substring(prefix.length): (
            device: e.value['claimer'] as String,
            status: switch ((e.value['result'] as Map?)?['outcome']) {
              final String outcome when _outcomes.contains(outcome) => outcome,
              _ => switch (e.value['status']) {
                'done' => 'completed',
                'failed' => 'failed',
                _ => 'outcome_unknown',
              },
            },
            text: switch ((e.value['result'] as Map?)?['text']) {
              final String text when text.trim().isNotEmpty => text.trim(),
              _ => null,
            },
          ),
    };
  }

  /// Slots of [schedule] another device claimed and is still running, by
  /// slot → device: a "立即执行" there has no run on this phone to show it.
  Map<String, String> running(String schedule) {
    final prefix = 'schedule:$schedule|';
    return {
      for (final e in (work?.items ?? const <String, Map>{}).entries)
        if (e.key.startsWith(prefix) &&
            e.value['state'] == 'running' &&
            e.value['claimer'] is String &&
            e.value['claimer'] != self)
          e.key.substring(prefix.length): e.value['claimer'] as String,
    };
  }

  static const _outcomes = {
    'completed',
    'failed',
    'outcome_unknown',
    'cancelled',
    'missed',
  };
}

/// "今天 8:00", "明天 7:30", "周五 17:00", "12月8日 周一 8:00", in this phone's
/// local time.
/// The device that runs [item], as the Tasks tab's device filter names it:
/// `''` for this phone, else the device id. `auto` goes to the background
/// owner, or this phone while none is known.
String scheduleRunsOn(Map<String, dynamic> item, ScheduleSpaceView space) {
  var device = (item['space'] as Map?)?['executor'] as String? ?? 'auto';
  // A device that left the Space hands its schedules to automatic, as the
  // scheduler does.
  if (device != space.self && !space.members.contains(device)) device = 'auto';
  if (device == 'auto') device = space.owner ?? space.self;
  return device == space.self ? '' : device;
}

String scheduleWhen(DateTime at, DateTime now, String language) {
  final local = at.toLocal(), today = now.toLocal();
  final clock = '${local.hour}:${local.minute.toString().padLeft(2, '0')}';
  // Calendar days, not elapsed time: a daylight-saving day is 23 or 25 hours.
  final days = DateTime.utc(
    local.year,
    local.month,
    local.day,
  ).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
  final zh = language == 'zh';
  final day = switch (days) {
    0 => zh ? '今天' : 'Today',
    1 => zh ? '明天' : 'Tomorrow',
    -1 => zh ? '昨天' : 'Yesterday',
    -2 when zh => '前天',
    > 1 && < 7 => weekdayWord(local, language),
    _ => dayLabel(local, language),
  };
  return '$day $clock';
}

/// The list row's second line: the next time, or why there is none.
String scheduleNext(Map<String, dynamic> item, DateTime now, String language) {
  final zh = language == 'zh';
  if (item['enabled'] != true) return zh ? '已暂停' : 'Paused';
  final at = DateTime.tryParse(
    '${(item['next_slot'] as Map?)?['scheduled_at']}',
  );
  if (at == null) return zh ? '没有下一次了' : 'No more runs';
  return scheduleWhen(at, now, language);
}

/// One run in "执行记录": when, on which device, how it went. [run] is the
/// local run behind it, when there is one (its full result can be read);
/// [executor] who was to run it then, when this phone knows; [text] the
/// result as the Space's log has it, for a run on another device.
typedef ScheduleEntry = ({
  DateTime at,
  String? device,
  String status,
  Map<String, dynamic>? run,
  String? executor,
  String? text,
});

/// Local runs and the Space's results for [item], newest first. A slot in
/// both is told by the log's result, which says which device ran it.
List<ScheduleEntry> scheduleRecent(
  Map<String, dynamic> item,
  List<Map<String, dynamic>> runs,
  ScheduleSpaceView space, {
  int limit = 10,
  DateTime? now,
}) {
  final id = item['id'];
  final bySlot = <String, ScheduleEntry>{};
  for (final run in runs) {
    if (run['schedule_id'] != id) continue;
    final slot = (run['slot'] as Map?)?['scheduled_at'];
    final at = slot is String ? DateTime.tryParse(slot) : null;
    if (at == null) continue;
    // Settled elsewhere: the log's claim says who; without it, nobody known.
    final elsewhere = run['status'] == 'skipped';
    final claim = id is String ? space.work?.item(scheduleKey(id, slot)) : null;
    final claimer = claim?['claimer'];
    bySlot[slot] = (
      at: at,
      device: elsewhere ? (claimer is String ? claimer : null) : space.self,
      status: run['status'] as String? ?? '',
      run: run,
      executor:
          ((run['definition'] as Map?)?['space'] as Map?)?['executor']
              as String? ??
          'auto',
      text: null,
    );
  }
  // A slot passed over as too late leaves no run, only this.
  // Not if another device claimed that slot: it is theirs, result or not.
  final missedAt = item['missed_at'];
  if (missedAt is String &&
      id is String &&
      !bySlot.containsKey(missedAt) &&
      space.work?.item(scheduleKey(id, missedAt))?['claimer'] == null) {
    final at = DateTime.tryParse(missedAt);
    if (at != null) {
      bySlot[missedAt] = (
        at: at,
        device: null,
        status: 'missed',
        run: null,
        executor: item['missed_executor'] as String? ?? 'auto',
        text: null,
      );
    }
  }
  if (id is String) {
    // Running elsewhere with no run here (another device's "立即执行"): shown
    // as running for as long as a run may take, then left out.
    final current = now ?? DateTime.now();
    for (final MapEntry(key: slot, value: device)
        in space.running(id).entries) {
      final at = DateTime.tryParse(slot);
      if (at == null ||
          bySlot.containsKey(slot) ||
          current.difference(at) > const Duration(hours: 2)) {
        continue;
      }
      bySlot[slot] = (
        at: at,
        device: device,
        status: 'running',
        run: null,
        executor: null,
        text: null,
      );
    }
    for (final MapEntry(key: slot, value: r) in space.results(id).entries) {
      final at = DateTime.tryParse(slot);
      if (at == null) continue;
      final mine = r.device == space.self ? bySlot[slot]?.run : null;
      bySlot[slot] = (
        at: at,
        device: r.device,
        // Cancelled here after the log heard "unknown": the cancel stands.
        status: mine?['status'] == 'cancelled' ? 'cancelled' : r.status,
        run: mine,
        executor: bySlot[slot]?.executor,
        text: r.text,
      );
    }
  }
  final out = bySlot.values.toList()..sort((a, b) => b.at.compareTo(a.at));
  return out.take(limit).toList();
}

/// Whether this phone ran [entry] in place of the device that takes `auto`
/// tasks (T7): "补做", as recorded when this phone claimed the slot.
bool scheduleTookOver(ScheduleEntry entry, ScheduleSpaceView space) =>
    entry.device == space.self && entry.run?['took_over'] == true;

/// The latest run, when it went wrong: the list shows one line for it.
ScheduleEntry? scheduleProblem(
  Map<String, dynamic> item,
  List<Map<String, dynamic>> runs,
  ScheduleSpaceView space,
) {
  final latest = scheduleRecent(item, runs, space, limit: 1).firstOrNull;
  if (latest == null) return null;
  return const {
        'missed',
        'failed',
        'outcome_unknown',
        'waiting_approval',
        'deferred',
      }.contains(latest.status)
      ? latest
      : null;
}
