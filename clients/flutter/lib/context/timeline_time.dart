const _kinds = {
  'event',
  'ongoing',
  'deadline',
  'scheduled',
  'synthesis',
  'background',
  'unknown',
};
const _roles = {'occurred', 'started', 'deadline', 'scheduled'};
final _datePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final _calendarPattern = RegExp(
  r'(?<!\d)(?:(\d{4})[-/年])?(\d{1,2})[-/月](\d{1,2})(?:日)?(?!\d)',
);
final _relativeDatePattern = RegExp(r'(?<!大)(?:大前天|大后天|前天|昨天|今天|今日|明天|后天)');
// 周X/星期X/礼拜X with an optional week qualifier; 上周X is never resolved.
final _weekdayPattern = RegExp(r'(上个?|下个?|本|这个?)?(?:周|星期|礼拜)([一二三四五六日天])');
final _dayOfMonthPattern = RegExp(r'(?<![\d月/\-.．])(\d{1,2})[号日](?!\d)');
final _englishRelativePattern = RegExp(
  r'\b(today|tomorrow|yesterday)\b',
  caseSensitive: false,
);
final _englishWeekdayPattern = RegExp(
  r'\b(?:(next|this|last)\s+)?(mon(?:day)?|tue(?:s|sday)?|wed(?:nesday)?|thu(?:r|rs|rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)\b',
  caseSensitive: false,
);
final _numericDate = RegExp(r'\d{1,4}[-/年月]\d{1,2}');

/// Whether the quote holds any date expression. A quote without one cannot
/// prove an occurrence on the message's own day: metadata grounds a report.
bool _hasDateExpression(String quote) =>
    _numericDate.hasMatch(quote) ||
    _relativeDatePattern.hasMatch(quote) ||
    _weekdayPattern.hasMatch(quote) ||
    _dayOfMonthPattern.hasMatch(quote) ||
    _englishRelativePattern.hasMatch(quote) ||
    _englishWeekdayPattern.hasMatch(quote);

bool _validDate(Object? value) {
  if (value is! String || !_datePattern.hasMatch(value)) return false;
  final parsed = DateTime.tryParse('${value}T00:00:00Z');
  return parsed != null && parsed.toIso8601String().substring(0, 10) == value;
}

String _day(DateTime value) => value.toIso8601String().substring(0, 10);

/// A real calendar day, or null for an overflow such as 2027-02-29.
String? _calendarDay(int year, int month, int day) {
  final value = DateTime.utc(year, month, day);
  return value.year == year && value.month == month && value.day == day
      ? _day(value)
      : null;
}

const _weekdays = '一二三四五六日';
const _englishWeekdays = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

/// Every calendar day the exact quote can mean, resolved against the
/// message's own local day [reported] (YYYY-MM-DD, already in the device
/// timezone). Weeks start on Monday:
/// - 本周X/这周X/这个星期X/this X: that day of the message's week;
/// - 下周X/下个礼拜X/next X: that day of the following calendar week
///   (runtime understanding-products `evidenceDate`);
/// - bare 周X/星期X/礼拜X/weekday: the message's week, and also the next
///   week when that day is already past; 上周X/last X resolve nothing;
/// - N号/N日: that day of the message's month, and also of the next month
///   once passed (or when the month has no such day);
/// - M月D日 without a year: the message's year, and also the next year when
///   that day lies more than half a year back.
/// `M.D` is never a date, so version numbers such as v1.2 or 10.15.2 resolve
/// nothing.
Set<String> supportedTimelineDates(String quote, String? reported) {
  final dates = <String>{};
  final base = reported != null && _validDate(reported)
      ? DateTime.parse('${reported}T00:00:00Z')
      : null;
  for (final match in _calendarPattern.allMatches(quote)) {
    final explicit = match[1];
    final year = explicit != null ? int.parse(explicit) : base?.year;
    if (year == null) continue;
    final month = int.parse(match[2]!), day = int.parse(match[3]!);
    final date = _calendarDay(year, month, day);
    if (date == null) continue;
    dates.add(date);
    if (explicit == null &&
        base != null &&
        base.difference(DateTime.parse('${date}T00:00:00Z')).inDays > 183) {
      final next = _calendarDay(year + 1, month, day);
      if (next != null) dates.add(next);
    }
  }
  if (base == null) return dates;
  String shift(int days) => _day(base.add(Duration(days: days)));
  const offsets = {
    '大前天': -3,
    '前天': -2,
    '昨天': -1,
    '今天': 0,
    '今日': 0,
    '明天': 1,
    '后天': 2,
    '大后天': 3,
  };
  for (final match in _relativeDatePattern.allMatches(quote)) {
    dates.add(shift(offsets[match[0]]!));
  }
  const english = {'yesterday': -1, 'today': 0, 'tomorrow': 1};
  for (final match in _englishRelativePattern.allMatches(quote)) {
    dates.add(shift(english[match[1]!.toLowerCase()]!));
  }
  // Offsets relative to the message day; Monday of its week is `monday`.
  final current = base.weekday - 1, monday = -current;
  void weekday(int index, String qualifier) {
    switch (qualifier) {
      case 'last':
        return;
      case 'this':
        dates.add(shift(monday + index));
      case 'next':
        dates.add(shift(monday + 7 + index));
      default:
        dates.add(shift(monday + index));
        if (index < current) dates.add(shift(monday + 7 + index));
    }
  }

  for (final match in _weekdayPattern.allMatches(quote)) {
    final prefix = match[1] ?? '';
    weekday(
      _weekdays.indexOf(match[2] == '天' ? '日' : match[2]!),
      prefix.startsWith('上')
          ? 'last'
          : prefix.startsWith('下')
          ? 'next'
          : prefix.isEmpty
          ? ''
          : 'this',
    );
  }
  for (final match in _englishWeekdayPattern.allMatches(quote)) {
    weekday(
      _englishWeekdays.indexOf(match[2]!.substring(0, 3).toLowerCase()),
      match[1]?.toLowerCase() ?? '',
    );
  }
  final nextYear = base.month == 12 ? base.year + 1 : base.year;
  final nextMonth = base.month == 12 ? 1 : base.month + 1;
  for (final match in _dayOfMonthPattern.allMatches(quote)) {
    final day = int.parse(match[1]!);
    final date = _calendarDay(base.year, base.month, day);
    if (date != null) dates.add(date);
    if (date == null || date.compareTo(reported!) < 0) {
      final next = _calendarDay(nextYear, nextMonth, day);
      if (next != null) dates.add(next);
    }
  }
  return dates;
}

/// Legacy cards retain stable placement against their saved reference day.
Map<String, dynamic> effectiveTimelineAnchor(Map? time) {
  final anchor = time?['anchor_date'],
      basis = time?['anchor_basis'] ?? 'unknown';
  final asOf = time?['as_of'], reported = time?['last_reported_on'];
  if ((basis == 'deadline' || basis == 'scheduled') &&
      anchor is String &&
      asOf is String &&
      anchor.compareTo(asOf) > 0 &&
      reported is String &&
      reported.isNotEmpty) {
    return {'anchor_date': reported, 'anchor_basis': 'reported'};
  }
  return {'anchor_date': anchor, 'anchor_basis': basis};
}

String? _reportedDate(Map<String, dynamic> record) =>
    _validDate(record['local_date']) ? record['local_date'] as String : null;

/// Keep only the date claims the cited originals support. An unsupported,
/// malformed, duplicated, future or out-of-order claim is dropped on its own;
/// the card keeps its facts and falls back to its report day. A deadline or
/// schedule left without its own date becomes `ongoing`. Returns null only for
/// a malformed structure or `background`.
Map<String, dynamic>? groundTimelineTemporal(
  Object? temporal,
  List<Map<String, dynamic>> records, {
  required String localDate,
}) {
  if (!_validDate(localDate) ||
      temporal is! Map ||
      temporal.length != 2 ||
      !temporal.containsKey('kind') ||
      !temporal.containsKey('dates') ||
      !_kinds.contains(temporal['kind'])) {
    return null;
  }
  var kind = temporal['kind'] as String;
  final claims = temporal['dates'];
  if (claims is! List || claims.length > 3 || kind == 'background') return null;
  final originals = {
    for (final record in records) record['evidence_id']: record,
  };
  final kept = <String, Map<String, dynamic>>{};
  for (final claim in claims) {
    if (claim is! Map ||
        claim.length != 4 ||
        !claim.keys.every({'role', 'date', 'ref', 'quote'}.contains) ||
        !_roles.contains(claim['role']) ||
        !_validDate(claim['date'])) {
      continue;
    }
    final ref = claim['ref'], quote = claim['quote'];
    if (ref is! String ||
        ref.isEmpty ||
        ref.length > 600 ||
        quote is! String ||
        quote.isEmpty ||
        quote.length > 600) {
      continue;
    }
    final record = originals[ref];
    if (record == null ||
        record['text'] is! String ||
        !(record['text'] as String).contains(quote)) {
      continue;
    }
    final role = claim['role'] as String, date = claim['date'] as String;
    final reported = _reportedDate(record);
    // A redundant metadata date may ground a report, never an occurrence.
    if (role == 'occurred' && date == reported && !_hasDateExpression(quote)) {
      continue;
    }
    if (kept.containsKey(role) ||
        !supportedTimelineDates(quote, reported).contains(date) ||
        ((role == 'occurred' || role == 'started') &&
            date.compareTo(localDate) > 0)) {
      continue;
    }
    kept[role] = {'role': role, 'date': date, 'ref': ref, 'quote': quote};
  }
  final last = _lastReported(records, localDate);
  final started = kept['started']?['date'] as String?;
  final occurred = kept['occurred']?['date'] as String?;
  if (started != null &&
      ((occurred != null && started.compareTo(occurred) > 0) ||
          (last != null && started.compareTo(last) > 0))) {
    kept.remove('started');
  }
  if ((kind == 'deadline' && !kept.containsKey('deadline')) ||
      (kind == 'scheduled' && !kept.containsKey('scheduled'))) {
    kind = 'ongoing';
  }
  // Insertion order keeps the surviving claims in their original order.
  return {'kind': kind, 'dates': kept.values.toList()};
}

String? _lastReported(List<Map<String, dynamic>> records, String localDate) {
  final observed =
      records
          .map(_reportedDate)
          .whereType<String>()
          .where((day) => day.compareTo(localDate) <= 0)
          .toList()
        ..sort();
  return observed.isEmpty ? null : observed.last;
}

/// Records must be the card's cited originals, with device-local local_date.
/// Mirrors desktop timeline-time; never infers occurrence from message metadata.
/// Unsupported date claims are dropped (see [groundTimelineTemporal]).
Map<String, dynamic>? resolveTimelineTime(
  Object? temporal,
  List<Map<String, dynamic>> records, {
  required String localDate,
}) {
  final grounded = groundTimelineTemporal(
    temporal,
    records,
    localDate: localDate,
  );
  if (grounded == null) return null;
  final kind = grounded['kind'] as String;
  final roles = {
    for (final claim in grounded['dates'] as List)
      claim['role'] as String: claim['date'] as String,
  };
  final occurred = roles['occurred'], started = roles['started'];
  final due = roles['deadline'], scheduled = roles['scheduled'];
  final observed =
      records
          .map(_reportedDate)
          .whereType<String>()
          .where((day) => day.compareTo(localDate) <= 0)
          .toList()
        ..sort();
  final last = observed.isEmpty ? null : observed.last;
  final basis = kind == 'unknown'
      ? 'unknown'
      : kind == 'deadline'
      ? 'deadline'
      : kind == 'scheduled'
      ? 'scheduled'
      : kind == 'event' && occurred != null
      ? 'occurred'
      : last != null
      ? 'reported'
      : occurred != null
      ? 'occurred'
      : 'unknown';
  final anchor = switch (basis) {
    'deadline' => due,
    'scheduled' => scheduled,
    'occurred' => occurred,
    'reported' => last,
    _ => null,
  };
  final time = <String, dynamic>{
    'kind': kind,
    'anchor_date': anchor,
    'anchor_basis': basis,
    'occurred_on': occurred,
    'started_on': started,
    'due_on': due,
    'scheduled_on': scheduled,
    'last_reported_on': last,
    'evidence_from': observed.isEmpty ? null : observed.first,
    'evidence_to': last,
    'as_of': localDate,
  };
  return {...time, ...effectiveTimelineAnchor(time)};
}

/// A card is outside the recent window only when its anchor, latest report,
/// deadline and schedule all fall before it (desktop timeline-brief rule).
bool timelineTimeOutsideWindow(Map<String, dynamic> time, String recentSince) {
  final anchor = time['anchor_date'];
  if (anchor is! String || anchor.compareTo(recentSince) >= 0) return false;
  return ![
    time['last_reported_on'],
    time['due_on'],
    time['scheduled_on'],
  ].any((day) => day is String && day.compareTo(recentSince) >= 0);
}
