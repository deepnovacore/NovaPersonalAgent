/// Scheduled-task shapes shared with the Host
/// (`runtime/src/space-host/contracts.ts`). Both sides are tested against
/// `tests/fixtures/personal-agent/v1/contract/space-schedules`.
library;

const scheduleSnapshotItems = 64;

/// Recent runs the Host keeps per rule in a snapshot.
const scheduleSnapshotRuns = 3;

const _scopes = {'todos', 'goals', 'tasks', 'memory', 'knowledge', 'search'};
final _time = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$');
final _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');

bool _text(Object? value, int max) =>
    value is String && value.isNotEmpty && value.length <= max;

/// The Host trims before it measures.
bool _trimmed(Object? value, int max) =>
    value is String && _text(value.trim(), max);

bool _keys(Map value, Set<String> required, [Set<String> optional = const {}]) {
  final keys = value.keys.toSet();
  return keys.containsAll(required) &&
      keys.every((key) => required.contains(key) || optional.contains(key));
}

bool _count(Object? value, {int min = 0}) => value is int && value >= min;

/// A calendar rule as the Host accepts it. Whether the zone exists and the
/// local time is real is left to `ScheduleClock` and to the Host.
bool scheduleRuleValid(Object? rule) {
  if (rule is! Map) return false;
  final kind = rule['kind'];
  if (!const ['once', 'daily', 'weekly'].contains(kind) ||
      !_keys(rule, {
        'kind',
        'timezone',
        'time',
        if (kind == 'once') 'date',
        if (kind == 'weekly') 'weekdays',
      }) ||
      !_text(rule['timezone'], 100) ||
      rule['time'] is! String ||
      !_time.hasMatch(rule['time'] as String)) {
    return false;
  }
  if (kind == 'once') {
    final day = rule['date'];
    if (day is! String || !_date.hasMatch(day)) return false;
    final parsed = DateTime.tryParse('${day}T00:00:00Z');
    return parsed != null && parsed.toIso8601String().substring(0, 10) == day;
  }
  if (kind == 'weekly') {
    final days = rule['weekdays'];
    return days is List &&
        days.isNotEmpty &&
        days.toSet().length == days.length &&
        days.every((day) => day is int && day >= 1 && day <= 7);
  }
  return true;
}

/// What a rule is made of: title, goal, success criteria, calendar and scope.
bool scheduleInputValid(Object? input) {
  if (input is! Map ||
      !_keys(input, {'title', 'goal', 'acceptance', 'rule', 'context'}) ||
      !_trimmed(input['title'], 200) ||
      !_trimmed(input['goal'], 16000) ||
      !scheduleRuleValid(input['rule'])) {
    return false;
  }
  final acceptance = input['acceptance'], context = input['context'];
  return acceptance is List &&
      acceptance.isNotEmpty &&
      acceptance.length <= 64 &&
      acceptance.every((line) => _trimmed(line, 2000)) &&
      context is Map &&
      _keys(context, _scopes) &&
      context.values.every((value) => value is bool);
}

/// Whether [input] is a well-formed body for one of the two schedule intents.
bool scheduleIntentValid(String kind, Object? input) {
  if (input is! Map) return false;
  if (kind == 'schedule.adopt_result') {
    return _keys(
          input,
          {'run_id', 'kind', 'title', 'note'},
          {'goal_id', 'goal_version'},
        ) &&
        _text(input['run_id'], 128) &&
        const ['todo', 'idea'].contains(input['kind']) &&
        _trimmed(input['title'], 200) &&
        input['note'] is String &&
        (input['note'] as String).length <= 4000 &&
        (input['goal_id'] == null || _text(input['goal_id'], 512)) &&
        (!input.containsKey('goal_version') || _count(input['goal_version']));
  }
  if (kind != 'schedule.mutate') return false;
  final op = input['op'];
  if (op == 'create') {
    return _keys(input, {'op', 'input'}) && scheduleInputValid(input['input']);
  }
  final target =
      _text(input['id'], 512) && _count(input['expected_revision'], min: 1);
  if (op == 'update') {
    return _keys(input, {'op', 'id', 'expected_revision', 'input'}) &&
        target &&
        scheduleInputValid(input['input']);
  }
  return const ['pause', 'resume', 'delete', 'run_now'].contains(op) &&
      _keys(input, {'op', 'id', 'expected_revision'}) &&
      target;
}

Never _invalid(String what) => throw FormatException('Invalid schedules.$what');

/// The `schedules` object of a Host snapshot, checked before any page reads
/// it. Unknown keys are tolerated so a newer Host stays readable, except the
/// ones that must never leave the Host.
Map<String, dynamic> parseSpaceSchedules(Object? value) {
  if (value is! Map) _invalid('object');
  if (!_text(value['timezone'], 100)) _invalid('timezone');
  final items = value['items'],
      presets = value['presets'],
      runs = value['runs'];
  if (items is! List || items.length > scheduleSnapshotItems) _invalid('items');
  for (final item in items) {
    final slot = item is Map ? item['next_slot'] : null;
    if (item is! Map ||
        const ['authority', 'cursor', 'processing'].any(item.containsKey) ||
        !_text(item['id'], 512) ||
        !_text(item['title'], 200) ||
        !_text(item['goal'], 16000) ||
        item['acceptance'] is! List ||
        (item['acceptance'] as List).isEmpty ||
        !(item['acceptance'] as List).every((line) => line is String) ||
        !scheduleRuleValid(item['rule']) ||
        item['context'] is! Map ||
        !_count(item['revision'], min: 1) ||
        item['enabled'] is! bool ||
        (slot != null &&
            (slot is! Map ||
                slot['scheduled_at'] is! String ||
                slot['local_date'] is! String ||
                slot['local_time'] is! String))) {
      _invalid('items');
    }
  }
  if (presets is! List ||
      presets.length > 8 ||
      !presets.every(
        (preset) =>
            preset is Map &&
            _text(preset['id'], 512) &&
            preset['description'] is String &&
            scheduleInputValid(preset['input']),
      )) {
    _invalid('presets');
  }
  if (runs is! Map) _invalid('runs');
  for (final entry in runs.entries) {
    final rows = entry.value;
    if (entry.key is! String ||
        rows is! List ||
        rows.length > scheduleSnapshotRuns) {
      _invalid('runs');
    }
    for (final run in rows) {
      final summary = run is Map ? run['summary'] : null;
      if (run is! Map ||
          (run['slot'] != null && run['slot'] is! Map) ||
          !_text(run['run_id'], 512) ||
          !_text(run['schedule_id'], 512) ||
          run['claimed_at'] is! String ||
          !const [
            'claimed',
            'bound',
            'prepared',
            'terminal',
          ].contains(run['stage']) ||
          (summary != null &&
              (summary is! Map ||
                  summary['text'] is! String ||
                  !const [
                    'completed',
                    'cancelled',
                    'missed',
                    'skipped',
                    'failed',
                  ].contains(summary['outcome'])))) {
        _invalid('runs');
      }
    }
  }
  return Map<String, dynamic>.from(value);
}
