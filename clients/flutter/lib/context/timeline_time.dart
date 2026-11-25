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
// The patterns and rules mirror runtime timeline-time.ts `quoteDates`; the
// cases live in tests/fixtures/personal-agent/v1/contract/dates.json.
final _absolutePattern = RegExp(
  r'(?<![\d.vV])(?:(\d{4})[-/年])?(\d{1,2})[-/月](\d{1,2})日?(?!\d|\.\d)',
);
final _cnRelativePattern = RegExp(r'大前天|大后天|前天|昨天|昨日|今天|今日|明天|明日|后天');
const _weekPrefix = r'本|这个?|下下个?|下个?|上上个?|上个?';
final _cnWeekPattern = RegExp('($_weekPrefix)?(?:周|星期|礼拜)([一二三四五六日天])');
// 周一至周五 / 下周一到周五: a span of days, not one day. The end shares the
// start's week qualifier, so neither end is read on its own. An end without
// 周/星期 must come later in the week and not begin a name or a number:
// 周五到三楼开会 is a Friday meeting, not Friday to Wednesday.
final _cnWeekRangePattern = RegExp(
  '($_weekPrefix)?(?:周|星期|礼拜)([一二三四五六日天])\\s*(?:至|到|~|～|－|–|—|-)\\s*'
  '((?:$_weekPrefix)?(?:周|星期|礼拜))?([一二三四五六日天])'
  // The same list as the runtime's WEEK_RANGE: 周一到三次重试 names one day.
  '(?![楼层号点个次月年日天位名届期十百千万栋座室间组班批轮周时分区线门口人步处版\\d])',
);
// Mon–Fri / Monday to Friday: a span of days in English.
final _enWeekRangePattern = RegExp(
  r'\b(?:monday|mon|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)\s*(?:-|－|–|—|~|to|through)\s*(?:monday|mon|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)\b',
  caseSensitive: false,
);

int _cnWeekdayIndex(String day) => _weekdays.indexOf(day == '天' ? '日' : day);

// A bare 日 that begins a word (日本, 日程, 日报) is not Sunday.
final _sundayWord = RegExp('^[本期子常程记报历元语文志]');

bool _isCnWeekRange(RegExpMatch match) =>
    match[3] != null ||
    (_cnWeekdayIndex(match[4]!) > _cnWeekdayIndex(match[2]!) &&
        !(match[4] == '日' &&
            _sundayWord.hasMatch(match.input.substring(match.end))));
final _enRelativePattern = RegExp(
  r'\b(yesterday|today|tomorrow)\b',
  caseSensitive: false,
);
final _enWeekPattern = RegExp(
  r'\b(?:(next|this|last)\s+)?(monday|mon|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)\b',
  caseSensitive: false,
);
// N号 / N日, but not an ordinal or a name: 第12号, B3号, 3号线, 5号楼.
const _dayNameSuffix = r'线楼栋层室房车机床位门口窗台柜箱码';
final _dayOfMonthPattern = RegExp(
  '(?<![\\d月/\\-.年第A-Za-z])(\\d{1,2})\\s*[号日](?![\\d$_dayNameSuffix])',
);
// 3号至5号: a span of days.
final _dayRangePattern = RegExp(
  '(?<![\\d月/\\-.年第A-Za-z])(\\d{1,2})\\s*[号日]\\s*(?:至|到|~|～|－|–|—|-)\\s*'
  '(\\d{1,2})\\s*[号日]?(?![\\d$_dayNameSuffix])',
);

/// Whether the quote holds any date expression. A quote without one cannot
/// prove an occurrence on the message's own day: metadata grounds a report.
bool _hasDateExpression(String quote) => [
  _absolutePattern,
  _cnRelativePattern,
  _enRelativePattern,
  _cnWeekPattern,
  _enWeekPattern,
  _dayOfMonthPattern,
].any((pattern) => pattern.hasMatch(quote));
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

/// Half a year: a year-less month-day within this many days of the message
/// day in the previous or next year may name that year.
const _yearlessReachDays = 183;

const _weekdays = '一二三四五六日';
const _englishWeekdays = {
  'monday': 0,
  'mon': 0,
  'tuesday': 1,
  'tues': 1,
  'tue': 1,
  'wednesday': 2,
  'wed': 2,
  'thursday': 3,
  'thurs': 3,
  'thur': 3,
  'thu': 3,
  'friday': 4,
  'fri': 4,
  'saturday': 5,
  'sat': 5,
  'sunday': 6,
  'sun': 6,
};

/// Every calendar day the exact quote can mean, resolved against the
/// message's own local day [reported] (YYYY-MM-DD, already in the device
/// timezone); null for a source without a message day (files, memories).
/// The rules are those of the shared dates fixture: weeks start on Monday;
/// 本周X/这周X/this X stay in the message's week; 下周X/next X is the
/// following week, 下下周X the one after, and 上周X/last X the previous one;
/// a bare 周X/weekday is the message's week, and also the next week once that
/// day has passed; N号/N日 is day N of the message's month and of the months
/// either side, unless it is an ordinal or part of a name (第12号, 3号线); a
/// year-less month-day is the message year, and also the previous or next
/// year when that day lies within 183 days of the message day. A range of
/// weekdays or days (周一至周五, 3号到5号) names no single day. `M.D` is never
/// a date, so version numbers such as v1.2 or 10.15.2 resolve nothing.
///
/// [text] is the whole cited original the quote was cut from; without it the
/// quote is read as the whole text.
Set<String> supportedTimelineDates(
  String quote,
  String? reported, {
  String? text,
}) => _quotedDates(text ?? quote, quote, reported);

/// The days [quote] supports where it stands in [text]: only expressions
/// found in the whole original and lying entirely inside one occurrence of
/// the quote count, so a fragment (下周一 cut from 下下周一, 周五 from
/// 下周一至周五, 3号 from 13号线) supports nothing.
Set<String> _quotedDates(String text, String quote, String? reported) {
  final spans = _dateSpans(text, reported);
  final dates = <String>{};
  for (
    var start = text.indexOf(quote);
    start >= 0;
    start = text.indexOf(quote, start + 1)
  ) {
    final end = start + quote.length;
    for (final span in spans) {
      if (span.start >= start && span.end <= end) dates.addAll(span.dates);
    }
  }
  return dates;
}

List<({int start, int end, Set<String> dates})> _dateSpans(
  String text,
  String? reported,
) {
  final spans = <({int start, int end, Set<String> dates})>[];
  final base = reported != null && _validDate(reported)
      ? DateTime.parse('${reported}T00:00:00Z')
      : null;
  // Ranges first: an expression overlapping one is not read on its own.
  final ranges = [
    for (final match in _cnWeekRangePattern.allMatches(text))
      if (_isCnWeekRange(match)) (match.start, match.end),
    for (final pattern in [_enWeekRangePattern, _dayRangePattern])
      for (final match in pattern.allMatches(text)) (match.start, match.end),
  ];
  void add(RegExpMatch match, Iterable<String?> values) {
    if (ranges.any((r) => match.start < r.$2 && r.$1 < match.end)) return;
    spans.add((
      start: match.start,
      end: match.end,
      dates: values.whereType<String>().toSet(),
    ));
  }

  for (final match in _absolutePattern.allMatches(text)) {
    final month = int.parse(match[2]!), day = int.parse(match[3]!);
    if (match[1] != null) {
      add(match, [_calendarDay(int.parse(match[1]!), month, day)]);
      continue;
    }
    if (base == null) continue;
    add(match, [
      _calendarDay(base.year, month, day),
      for (final year in [base.year - 1, base.year + 1])
        if (_calendarDay(year, month, day) case final other?)
          if (DateTime.parse(
                '${other}T00:00:00Z',
              ).difference(base).inDays.abs() <=
              _yearlessReachDays)
            other,
    ]);
  }
  if (base == null) return spans;
  String shift(int days) => _day(base.add(Duration(days: days)));
  const offsets = {
    '大前天': -3,
    '前天': -2,
    '昨天': -1,
    '昨日': -1,
    '今天': 0,
    '今日': 0,
    '明天': 1,
    '明日': 1,
    '后天': 2,
    '大后天': 3,
  };
  for (final match in _cnRelativePattern.allMatches(text)) {
    add(match, [shift(offsets[match[0]]!)]);
  }
  const english = {'yesterday': -1, 'today': 0, 'tomorrow': 1};
  for (final match in _enRelativePattern.allMatches(text)) {
    add(match, [shift(english[match[1]!.toLowerCase()]!)]);
  }
  // Offsets relative to the message day; Monday of its week is `monday`.
  final current = base.weekday - 1, monday = -current;
  List<String> weekday(int index, int? weeks) => weeks != null
      ? [shift(monday + 7 * weeks + index)]
      : [shift(monday + index), if (index < current) shift(monday + 7 + index)];

  for (final match in _cnWeekPattern.allMatches(text)) {
    final prefix = match[1] ?? '';
    add(
      match,
      weekday(
        _weekdays.indexOf(match[2] == '天' ? '日' : match[2]!),
        prefix.startsWith('上上')
            ? -2
            : prefix.startsWith('上')
            ? -1
            : prefix.startsWith('下下')
            ? 2
            : prefix.startsWith('下')
            ? 1
            : prefix.isEmpty
            ? null
            : 0,
      ),
    );
  }
  for (final match in _enWeekPattern.allMatches(text)) {
    add(
      match,
      weekday(_englishWeekdays[match[2]!.toLowerCase()]!, switch (match[1]
          ?.toLowerCase()) {
        'last' => -1,
        'this' => 0,
        'next' => 1,
        _ => null,
      }),
    );
  }
  for (final match in _dayOfMonthPattern.allMatches(text)) {
    final day = int.parse(match[1]!);
    if (day < 1 || day > 31) continue;
    add(match, [
      for (final offset in [-1, 0, 1])
        (() {
          final month = DateTime.utc(base.year, base.month + offset, 1);
          return _calendarDay(month.year, month.month, day);
        })(),
    ]);
  }
  return spans;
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
        !_quotedDates(
          record['text'] as String,
          quote,
          reported,
        ).contains(date) ||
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

/// A card is outside the recent window when it has at least one of anchor,
/// latest report, deadline and schedule, and every one it has falls before
/// [recentSince] (desktop timeline-brief `outsideWindow`). A card without any
/// of these dates has nothing to age by and stays.
bool timelineTimeOutsideWindow(Map<String, dynamic> time, String recentSince) {
  final dates = [
    time['anchor_date'],
    time['last_reported_on'],
    time['due_on'],
    time['scheduled_on'],
  ].whereType<String>().where((day) => day.isNotEmpty).toList();
  return dates.isNotEmpty &&
      dates.every((day) => day.compareTo(recentSince) < 0);
}
