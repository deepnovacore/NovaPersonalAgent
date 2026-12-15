import 'motion.dart';
import 'package:flutter/material.dart';
import 'appear_once.dart';
import 'components.dart';
import 'home_tab_icons.dart';
import 'skeleton.dart';
import 'theme.dart';
import 'timeline_page.dart';
import 'timeline_palette.dart';
import '../context/evidence_source.dart';
import '../context/timeline_time.dart';
import '../persona/user_name.dart' show activeUserName, addressUser;
import 'date_words.dart';

String timelineSourceTime(String value, String language) {
  final date = DateTime.tryParse(value)?.toLocal();
  if (date == null) return '';
  final time =
      '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  return language == 'zh'
      ? '${date.year}年${date.month}月${date.day}日 $time'
      : '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} $time';
}

String _text(Object? value) => value is String ? value.trim() : '';

List<Map> _maps(Object? value) =>
    value is List ? value.whereType<Map>().toList() : const [];

int _evidenceCount(Map entry) =>
    entry['evidence_ids'] is List ? (entry['evidence_ids'] as List).length : 0;

/// True when every piece of evidence behind the card is a local calendar or
/// reminder record: its observed time is just the event time.
bool _calendarSourced(Map entry) {
  final ids = entry['evidence_ids'] is List
      ? (entry['evidence_ids'] as List).whereType<String>().toList()
      : const <String>[];
  return ids.isNotEmpty &&
      ids.every(
        (id) =>
            isLocalEvidence(id) &&
            id.substring(localEvidencePrefix.length).startsWith('calendar:'),
      );
}

/// `why_now` strings that only restate where a calendar card came from.
const _sourceOnlyWhyNow = {'来自你的日历。', 'From your calendar.'};

/// `2026-12-08 09:30–10:30 · place` / `2026-12-07 全天`, as the calendar
/// source writes its fact.
final _calendarFact = RegExp(
  r'^(\d{4}-\d{2}-\d{2})\s+(全天|all day|\d{2}:\d{2}(?:–\d{2}:\d{2})?)(?:\s*·\s*([\s\S]*))?$',
);

final _isoDay = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// The day a card sorts and groups by: its effective anchor date. Legacy rows
/// without any `time` fall back to when they were observed. Null means the
/// card has no date to sort by ("Date unclear").
DateTime? timelineEntryDay(Map entry) {
  final time = entry['time'];
  if (time is Map) {
    final anchor = effectiveTimelineAnchor(time)['anchor_date'];
    final day = anchor is String && _isoDay.hasMatch(anchor)
        ? DateTime.tryParse(anchor)
        : null;
    return day == null ? null : DateTime(day.year, day.month, day.day);
  }
  final observed = entry['observed_at'] is String
      ? DateTime.tryParse(entry['observed_at'] as String)?.toLocal()
      : null;
  return observed == null
      ? null
      : DateTime(observed.year, observed.month, observed.day);
}

DateTime _observed(Map entry) =>
    (entry['observed_at'] is String
        ? DateTime.tryParse(entry['observed_at'] as String)
        : null) ??
    DateTime.fromMillisecondsSinceEpoch(0);

/// The fade identity of a generated card, apart from the user's todos.
String timelineCardAppearId(Map entry) => 'card:${entry['key']}';

/// The fade identity of a todo shown among the cards.
String timelineTodoAppearId(Map row) => 'todo:${row['id']}';

/// The calendar day of a todo's `due`, or null.
DateTime? timelineTodoDue(Map row) {
  final due = row['due'] is String
      ? DateTime.tryParse(row['due'] as String)
      : null;
  return due == null ? null : DateTime(due.year, due.month, due.day);
}

/// Whole calendar days from [from] to [to], by year, month and day only, so
/// a daylight-saving change never shortens or lengthens a day.
int timelineDaysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

bool _openTodo(Map row) =>
    row['status'] != 'done' && row['status'] != 'cancelled';

/// Open todos past their due day that a card dated after that day cites
/// again: something new brought them back, so they are today's work. The
/// rest of the overdue stay on their own day (feedback 12-12 ③).
Set<String> timelineRevivedTodos(Iterable<Map> entries, Iterable<Map> rows) {
  final due = {
    for (final row in rows)
      if (_openTodo(row) && timelineTodoDue(row) != null)
        '${row['id']}': timelineTodoDue(row)!,
  };
  final revived = <String>{};
  for (final entry in entries) {
    final day = timelineEntryDay(entry);
    final refs = entry['evidence_ids'];
    if (day == null || refs is! List) continue;
    for (final ref in refs) {
      if (ref is! String || !ref.startsWith(timelineTodoEvidencePrefix)) {
        continue;
      }
      final id = ref.substring(timelineTodoEvidencePrefix.length);
      final at = due[id];
      if (at != null && day.isAfter(at)) revived.add(id);
    }
  }
  return revived;
}

/// Whether [item] is an open todo past its due day that nothing brought
/// back: it sits on its due day as history, not under today.
bool _past(Map item, DateTime today) {
  final todo = item[_todo];
  if (todo is! Map || !_openTodo(todo) || item[_revived] == true) return false;
  final due = timelineTodoDue(todo);
  return due != null && due.isBefore(today);
}

/// The day group an item sits in. An overdue open todo that something new
/// cites again is today's work, so it sits under [today]; any other stays
/// on its due day.
DateTime? _dayOf(Map item, DateTime today) {
  final todo = item[_todo];
  if (todo is! Map) return timelineEntryDay(item);
  final due = timelineTodoDue(todo);
  if (due != null && _openTodo(todo) && due.isBefore(today)) {
    return item[_revived] == true ? today : due;
  }
  return due;
}

/// The same dated brief cards for local publications and Host snapshots.
class TimelineBriefs extends StatefulWidget
    implements TimelineBriefSummary, TimelineOpeningSource, TimelineTodoHost {
  const TimelineBriefs({
    super.key,
    required this.entries,
    this.language = 'zh',
    this.availableEvidenceIds = const [],
    this.opening,
    this.historicalKeys = const [],
    this.onOpenSources,
    this.onAction,
    this.sourceCaption,
  });

  /// Where a card's material came from (「来自日历」), when known.
  final String? Function(Map entry)? sourceCaption;
  @override
  bool get hostsTodos => true;
  final List<Map> entries;
  final String language;
  final List availableEvidenceIds;

  /// One line said above the cards (Host `timeline_opening`, local `opening`).
  final Object? opening;

  /// Keys of cards carried over from an earlier run (local results): their
  /// questions get no answers. Host cards carry `historical` themselves.
  final List historicalKeys;
  final void Function(Map entry)? onOpenSources;

  /// Called with the text to put in the chat composer; it is never sent automatically.
  final void Function(String draft)? onAction;
  @override
  String? timelineOpening() => _text(opening).isEmpty ? null : _text(opening);
  @override
  int todayBriefCount(DateTime now) => entries.where((entry) {
    final day = timelineEntryDay(entry);
    return entry['brief'] is Map &&
        day != null &&
        DateUtils.isSameDay(day, now);
  }).length;

  /// The page order, before paging. Day groups: today, then the days ahead
  /// (nearest first), then the days behind (newest first), then undated.
  /// Within a day: open todos (overdue first), then the generated cards,
  /// then completed todos.
  static List<Map> order(Iterable<Map> items, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    int compareDays(DateTime? a, DateTime? b) {
      if (a == null || b == null) return a == b ? 0 : (a == null ? 1 : -1);
      int bucket(DateTime day) => DateUtils.isSameDay(day, today)
          ? 0
          : day.isAfter(today)
          ? 1
          : 2;
      final (ba, bb) = (bucket(a), bucket(b));
      if (ba != bb) return ba - bb;
      return ba == 1 ? a.compareTo(b) : b.compareTo(a);
    }

    int rank(Map item) {
      final todo = item[_todo];
      if (todo is! Map) return 2;
      if (!_openTodo(todo)) return 3;
      final due = timelineTodoDue(todo);
      return due != null && due.isBefore(today) && item[_revived] == true
          ? 0
          : 1;
    }

    final rows = [
      for (final item in items) (item, _dayOf(item, today), rank(item)),
    ];
    rows.sort((a, b) {
      final day = compareDays(a.$2, b.$2);
      if (day != 0) return day;
      if (a.$3 != b.$3) return a.$3 - b.$3;
      if (a.$1[_todo] is Map && b.$1[_todo] is Map) {
        final (ad, bd) = (
          timelineTodoDue(a.$1[_todo] as Map),
          timelineTodoDue(b.$1[_todo] as Map),
        );
        if (ad != null && bd != null && ad != bd) return ad.compareTo(bd);
        return 0;
      }
      return _observed(b.$1).compareTo(_observed(a.$1));
    });
    return [for (final row in rows) row.$1];
  }

  @override
  State<TimelineBriefs> createState() => _TimelineBriefsState();
}

class _TimelineBriefsState extends State<TimelineBriefs> {
  /// Cards shown; a refresh keeps what the user already expanded.
  int visible = 8;
  final _peopleOpen = <String>{};
  List<Map>? _addressedFrom, _addressed;
  String _addressedName = '';

  /// The cards with their owner token swapped for the user's form of address.
  List<Map> get entries {
    if (!identical(_addressedFrom, widget.entries) ||
        _addressedName != activeUserName) {
      _addressedFrom = widget.entries;
      _addressedName = activeUserName;
      _addressed = [for (final entry in widget.entries) addressUser(entry)];
    }
    return _addressed!;
  }

  String get language => widget.language;
  List get availableEvidenceIds => widget.availableEvidenceIds;
  void Function(Map entry)? get onOpenSources => widget.onOpenSources;
  void Function(String draft)? get onAction => widget.onAction;

  String t(String zh, String en) => language == 'zh' ? zh : en;
  bool _sourceAvailable(Map entry) =>
      onOpenSources != null &&
      (entry['evidence_ids'] is List ? entry['evidence_ids'] as List : [])
          .every(availableEvidenceIds.contains);

  /// Todos folded into the card that cites them, by card key.
  var _folded = <String, List<Map<String, dynamic>>>{};

  /// Today, as the page sees it.
  DateTime _today = DateTime.now();

  DateTime? _itemDay(Map item) => _dayOf(item, _today);

  List<Map> _ordered(Iterable<Map> items) =>
      TimelineBriefs.order(items, _today);

  @override
  Widget build(BuildContext context) {
    final todos = TimelineTodos.maybeOf(context);
    final rows = todos?.rows ?? const <Map<String, dynamic>>[];
    if (entries.isEmpty && rows.isEmpty) {
      return EmptyNote(
        t('还没有近况', 'No updates yet'),
        glyph: DayArcIcon(color: Nova.tertiary, size: 34),
      );
    }
    final now = todos?.now ?? DateTime.now();
    _today = DateTime(now.year, now.month, now.day);
    // Only the cards on screen bring an overdue todo back, the same cards
    // that take in the todos they cite: one behind the page would move it
    // under today now and into that card once paging reaches it. Filled
    // after the window is known; until then an overdue todo is history on
    // its own day, which sits behind any card that could bring it back.
    final revived = <String>{};
    Map todoItem(Map<String, dynamic> row) => {
      'key': timelineTodoAppearId(row),
      _todo: row,
      if (revived.contains('${row['id']}')) _revived: true,
    };
    // Generated cards, completed todos and the overdue nothing brought back
    // share the pages; the other open todos are always shown and never take
    // a place on a page.
    final (open, paged) = _split(rows, todoItem);
    // Only a card on screen takes in the todos it cites, so nothing shows
    // twice and nothing hides behind a card that is not shown. When several
    // cards on screen cite one todo, the first one shown takes it.
    final byId = {for (final row in rows) '${row['id']}': row};
    var folded = <String, List<Map<String, dynamic>>>{};
    var taken = <String>{};
    bool standalone(Map item) =>
        item[_todo] is! Map || !taken.contains('${(item[_todo] as Map)['id']}');
    // A completed todo folded into a card takes no place: the window widens
    // until it holds [visible] items of its own.
    var window = visible;
    List<Map> shown;
    while (true) {
      shown = paged.take(window).toList();
      folded = {};
      taken = {};
      for (final entry in shown) {
        if (entry[_todo] is Map) continue;
        final refs = entry['evidence_ids'] is List
            ? entry['evidence_ids'] as List
            : const [];
        for (final ref in refs) {
          if (ref is! String || !ref.startsWith(timelineTodoEvidencePrefix)) {
            continue;
          }
          final id = ref.substring(timelineTodoEvidencePrefix.length);
          final row = byId[id];
          // An overdue todo goes only with a card dated after its due day:
          // an older one says nothing new and would show it again.
          final due = row == null ? null : timelineTodoDue(row);
          final day = timelineEntryDay(entry);
          final stale =
              row != null &&
              _openTodo(row) &&
              due != null &&
              due.isBefore(_today) &&
              (day == null || !day.isAfter(due));
          if (row != null && !stale && taken.add(id)) {
            folded.putIfAbsent('${entry['key']}', () => []).add(row);
          }
        }
      }
      final count = shown.where(standalone).length;
      if (count >= visible || window >= paged.length) break;
      window += visible - count;
    }
    _folded = folded;
    revived.addAll(
      timelineRevivedTodos(shown.where((item) => item[_todo] is! Map), rows),
    );
    final items = _ordered([
      ...shown.where(standalone),
      for (final row in open)
        if (!taken.contains('${row['id']}')) todoItem(row),
    ]);
    final rest = paged.skip(window).where(standalone).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _timeline(context, items),
        if (rest > 0)
          TextButton(
            onPressed: () => setState(() => visible += 8),
            child: Text(
              t('继续查看进展（还有 $rest 条）', 'Show more updates ($rest left)'),
            ),
          ),
      ],
    );
  }

  /// The open todos and the paged order, kept while the cards, the todos
  /// and the day are the same: a page rebuilds far more often than they
  /// change, and the order is the costly part.
  (List<Map<String, dynamic>>, List<Map>)? _splitKept;
  Object? _splitKey;

  (List<Map<String, dynamic>>, List<Map>) _split(
    List<Map<String, dynamic>> rows,
    Map Function(Map<String, dynamic>) todoItem,
  ) {
    final key = (entries, rows, _today);
    if (_splitKept case final kept? when _splitKey == key) return kept;
    final open = <Map<String, dynamic>>[], history = <Map>[];
    for (final row in rows) {
      final item = todoItem(row);
      if (_openTodo(row) && !_past(item, _today)) {
        open.add(row);
      } else {
        history.add(item);
      }
    }
    _splitKey = key;
    return _splitKept = (open, _ordered([...entries, ...history]));
  }

  String sourceTime(Object? value) =>
      value is String ? timelineSourceTime(value, language) : '';

  String _clockLabel(String value) {
    final date = DateTime.tryParse(value)?.toLocal();
    if (date == null) return '';
    return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  Widget _timeline(BuildContext context, List<Map> entries) {
    // Already ordered: today, the days ahead, the days behind, undated.
    final days = <DateTime?, List<Map>>{};
    for (final entry in entries) {
      days.putIfAbsent(_itemDay(entry), () => []).add(entry);
    }
    final today = _today;
    // No rail on the side: a phone has no width to spare, so each day opens
    // with a heading and its cards run edge to edge. Today's heading names
    // only the day; the page header above already carries its date.
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, day) in days.entries.indexed)
            _day(context, day.key, day.value, day.key == today, first: i == 0),
        ],
      ),
    );
  }

  String _dayDate(DateTime day) {
    final year = day.year == _today.year;
    return t(
      '${year ? '' : '${day.year}年'}${day.month}月${day.day}日',
      '${monthsEn[day.month - 1]} ${day.day}${year ? '' : ', ${day.year}'}',
    );
  }

  /// Weekday, then how far the day is from today.
  String _dayDetail(DateTime day) {
    final weekday = t(weekdaysZh[day.weekday - 1], weekdaysEn[day.weekday - 1]);
    final days = timelineDaysBetween(_today, day);
    final distance = switch (days) {
      0 => null,
      1 => t('明天', 'tomorrow'),
      -1 => t('昨天', 'yesterday'),
      > 1 => t('$days 天后', 'in $days days'),
      _ => t('${-days} 天前', '${-days} days ago'),
    };
    return distance == null ? weekday : '$weekday · $distance';
  }

  Widget _day(
    BuildContext context,
    DateTime? day,
    List<Map> cards,
    bool today, {
    bool first = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final id = day?.toIso8601String() ?? 'unclear';
    return Padding(
      // Keyed by its day, so a day inserted ahead takes no other day's state.
      key: ValueKey('brief-timeline-day-$id'),
      padding: EdgeInsets.only(top: first ? 0 : 10, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 2, 4, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (today)
                  Container(
                    key: ValueKey('brief-timeline-marker-$id'),
                    width: 7,
                    height: 7,
                    margin: const EdgeInsets.only(left: 2, right: 9),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: scheme.primary,
                      // The current day carries a halo, as on the desktop.
                      boxShadow: [BoxShadow(color: Nova.wash, spreadRadius: 3)],
                    ),
                  ),
                Text(
                  day == null
                      ? t('时间待明确', 'Date unclear')
                      : today
                      ? t('今天', 'Today')
                      : _dayDate(day),
                  key: ValueKey('brief-timeline-date-$id'),
                  style: TextStyle(
                    color: today ? scheme.primary : scheme.onSurfaceVariant,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
                if (day != null && !today)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        today
                            ? '${_dayDate(day)} · ${_dayDetail(day)}'
                            : _dayDetail(day),
                        key: ValueKey('brief-timeline-detail-$id'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (day == null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                t('以下事项尚无可用于排序的日期。', 'These items have no date to sort by.'),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          for (final entry in cards)
            Padding(
              // Keyed by identity: fade state follows the item, not its
              // place in the list.
              key: ValueKey('brief-item:${_appearId(entry)}'),
              padding: const EdgeInsets.only(bottom: 16),
              child: NovaAppear(
                id: _appearId(entry),
                child: entry[_todo] is Map<String, dynamic>
                    ? TimelineTodos.maybeOf(context)!.card(
                        context,
                        entry[_todo] as Map<String, dynamic>,
                        past: _past(entry, _today),
                      )
                    : TimelineCardFace(
                        key: ValueKey('timeline-card-${entry['key']}'),
                        level: timelineCardLevel(
                          entry,
                          historical: widget.historicalKeys.contains(
                            entry['key'],
                          ),
                        ),
                        tint: entry['brief'] is Map
                            ? timelineKindColors(
                                context,
                                timelineKind((entry['brief'] as Map)['kind']),
                              ).accent
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (entry['brief'] is Map)
                                _briefCard(context, entry)
                              else
                                TimelineSourceEntry(
                                  entry: entry,
                                  language: language,
                                  sourceAvailable: _sourceAvailable(entry),
                                  onOpenSources: onOpenSources == null
                                      ? null
                                      : () => onOpenSources!(entry),
                                ),
                              for (final row
                                  in _folded['${entry['key']}'] ??
                                      const <Map<String, dynamic>>[])
                                TimelineTodos.maybeOf(
                                  context,
                                )!.folded(context, row),
                              if (_folded.containsKey('${entry['key']}'))
                                const SizedBox(height: 8),
                            ],
                          ),
                        ),
                      ),
              ),
            ),
        ],
      ),
    );
  }

  static String _appearId(Map item) => item[_todo] is Map
      ? timelineTodoAppearId(item[_todo] as Map)
      : timelineCardAppearId(item);

  /// At most two: the date that matters, then how far off it is.
  List<String> _timeLabels(Object? value) {
    final time = value is Map ? value : const {};
    final labels = <String>[];
    DateTime? parse(Object? day) =>
        day is String && _isoDay.hasMatch(day) ? DateTime.tryParse(day) : null;
    // Cards sit under their day's heading, which carries the weekday.
    String dateLabel(DateTime date, String raw) =>
        t('${date.month}月${date.day}日', raw);

    final scheduled = parse(time['scheduled_on']), due = parse(time['due_on']);
    String? countdown;
    if (scheduled != null) {
      final raw = time['scheduled_on'] as String;
      labels.add(
        t(
          '安排于 ${dateLabel(scheduled, raw)}',
          'Scheduled for ${dateLabel(scheduled, raw)}',
        ),
      );
    }
    if (due != null) {
      final raw = time['due_on'] as String;
      labels.add(t('截止 ${dateLabel(due, raw)}', 'Due ${dateLabel(due, raw)}'));
      final days = timelineDaysBetween(_today, due);
      countdown = days > 0
          ? t('距截止 $days 天', 'Due in $days days')
          : days == 0
          ? t('今天截止', 'Due today')
          : t(
              '原截止日期已过 ${-days} 天，以最新记录为准',
              '${-days} days past the original deadline; check the latest record',
            );
    }
    final reported = parse(time['last_reported_on']);
    if ((scheduled != null || due != null) && reported != null) {
      final raw = time['last_reported_on'] as String;
      labels.add(
        t(
          '最近记录 ${dateLabel(reported, raw)}',
          'Last recorded ${dateLabel(reported, raw)}',
        ),
      );
    }
    // The countdown always takes the second place, after the first date.
    if (countdown != null) labels.insert(labels.isEmpty ? 0 : 1, countdown);
    return labels.take(2).toList();
  }

  Widget _tag(
    BuildContext context,
    String text, {
    Key? key,
    Color? color,
    Color? border,
    Color? background,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background ?? scheme.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border ?? scheme.outlineVariant),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color ?? scheme.onSurfaceVariant,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _briefCard(BuildContext context, Map entry) {
    final scheme = Theme.of(context).colorScheme;
    final brief = entry['brief'] as Map;
    final key = '${entry['key']}';
    final kind = timelineKind(brief['kind']);
    final colors = timelineKindColors(context, kind);
    final reason = timelineReasonLabels[kind]!;
    final title = _text(brief['title']).isNotEmpty
        ? _text(brief['title'])
        : _text(entry['text']);
    final category = _text(brief['category']);
    final status = _text(brief['status_label']);
    final calendar = _calendarSourced(entry);
    // A calendar fact's day and time move into the date line; only a place
    // or note stays as a fact.
    String? calendarDay, calendarTime;
    final facts = <(int, Map)>[];
    for (final (index, original) in _maps(brief['facts']).indexed) {
      var fact = original;
      var text = _text(original['text']);
      if (text.isEmpty) continue;
      if (calendar && calendarTime == null) {
        final match = _calendarFact.firstMatch(text);
        if (match != null) {
          calendarDay = match.group(1);
          calendarTime = const {'all day', '全天'}.contains(match.group(2))
              ? t('全天', 'All day')
              : match.group(2);
          text = (match.group(3) ?? '').trim();
          if (text.isEmpty) continue;
          fact = {...fact, 'text': text};
        }
      }
      facts.add((index, fact));
    }
    final steps = [
      for (final step in _maps(brief['next_steps']))
        if (_text(step['title']).isNotEmpty) step,
    ];
    final people = [
      for (final person in _maps(brief['people']))
        if (_text(person['name']).isNotEmpty) _text(person['name']),
    ];
    final shownPeople = _peopleOpen.contains(key) || people.length <= 3
        ? people
        : people.take(3).toList();
    final timeLabels = _timeLabels(entry['time']);
    if (calendarTime != null) {
      final prefixes = ['安排于 ', 'Scheduled for '];
      final at = timeLabels.indexWhere((l) => prefixes.any(l.startsWith));
      // A reminder's due date keeps its 截止 and gains the time.
      final due = timeLabels.indexWhere(
        (l) => l.startsWith('截止 ') || l.startsWith('Due '),
      );
      if (at >= 0) {
        timeLabels[at] =
            '${prefixes.fold(timeLabels[at], (l, p) => l.startsWith(p) ? l.substring(p.length) : l)} · $calendarTime';
      } else if (due >= 0) {
        timeLabels[due] = '${timeLabels[due]} · $calendarTime';
      } else {
        final day = DateTime.tryParse(calendarDay ?? '');
        timeLabels.insert(
          0,
          '${day == null ? calendarDay : t('${day.month}月${day.day}日', calendarDay!)} · $calendarTime',
        );
      }
    }
    var whyNow = _text(brief['why_now']);
    if (calendar || _sourceOnlyWhyNow.contains(whyNow)) whyNow = '';
    final uncertainty = _text(brief['uncertainty']);
    final closing = _text(brief['closing']);
    final actions = _maps(
      brief['actions'],
    ).where((a) => _text(a['label']).isNotEmpty).take(2).toList();
    final question = brief['question'] is Map ? brief['question'] as Map : null;
    final questionText = _text(question?['text']);
    final options = [
      for (final option in _maps(question?['options']))
        if (_text(option['label']).isNotEmpty) _text(option['label']),
    ];
    // Same degradation as the desktop card: the question text shows whenever
    // it exists; at most three options, offered only when two or more remain.
    final asks = questionText.isNotEmpty;
    final offered = options.length >= 2
        ? options.take(3).toList()
        : const <String>[];
    // Historical cards and cards whose sources are gone keep the question
    // but offer no answers.
    // The Host projection carries both flags inside `brief`.
    final actionable =
        onAction != null &&
        !widget.historicalKeys.contains(entry['key']) &&
        entry['historical'] != true &&
        brief['historical'] != true &&
        entry['sources_available'] != false &&
        brief['sources_available'] != false &&
        (onOpenSources == null || _sourceAvailable(entry));
    final answerable = asks && actionable && offered.isNotEmpty;
    var clock = entry['observed_at'] is String
        ? _clockLabel(entry['observed_at'] as String)
        : '';
    // A calendar time already in the date line, or a calendar midnight that
    // only marks a day, is not shown again.
    if (calendarTime != null || (calendar && clock == '00:00')) clock = '';
    final evidence = _evidenceCount(entry);
    final observedDate = DateTime.tryParse(
      entry['observed_at'] is String ? entry['observed_at'] as String : '',
    )?.toLocal();
    final observed = calendar || observedDate == null
        ? ''
        : t(
            // Under its day's heading, which carries the weekday.
            '${observedDate.month}月${observedDate.day}日',
            '${observedDate.month.toString().padLeft(2, '0')}-${observedDate.day.toString().padLeft(2, '0')}',
          );
    final caption = widget.sourceCaption?.call(entry);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                key: ValueKey('timeline-kind-$key-$kind'),
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: colors.wash,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  timelineKindIcons[kind],
                  size: 15,
                  color: colors.accent,
                ),
              ),
              if (category.isNotEmpty)
                Text(
                  category,
                  key: ValueKey('timeline-category-$key'),
                  style: TextStyle(
                    color: colors.accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (status.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: colors.wash,
                    border: Border.all(
                      color: colors.accent.withValues(alpha: .2),
                    ),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    status,
                    style: TextStyle(
                      color: colors.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              if (clock.isNotEmpty) _tag(context, clock),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            title,
            style: const TextStyle(
              fontSize: 18,
              height: 1.35,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (people.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              key: ValueKey('timeline-people-$key'),
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final name in shownPeople) _tag(context, name),
                if (shownPeople.length < people.length)
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => setState(() => _peopleOpen.add(key)),
                    child: Semantics(
                      button: true,
                      label: t(
                        '还有 ${people.length - shownPeople.length} 位：${people.skip(shownPeople.length).join('、')}',
                        '${people.length - shownPeople.length} more: ${people.skip(shownPeople.length).join(', ')}',
                      ),
                      excludeSemantics: true,
                      child: _tag(
                        context,
                        '+${people.length - shownPeople.length}',
                        color: scheme.primary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (timeLabels.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              key: ValueKey('timeline-time-$key'),
              spacing: 10,
              runSpacing: 4,
              children: [
                for (final label in timeLabels)
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          for (final (index, fact) in facts)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (timelineToneColor(context, fact['tone']) case final dot?)
                    Semantics(
                      label: t(
                        timelineToneLabels[fact['tone']]!.$1,
                        timelineToneLabels[fact['tone']]!.$2,
                      ),
                      child: Container(
                        key: ValueKey(
                          'timeline-tone-$key-$index-${fact['tone']}',
                        ),
                        margin: const EdgeInsets.only(top: 7, right: 8),
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: dot,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_text(fact['label']).isNotEmpty)
                          Text(
                            _text(fact['label']),
                            style: const TextStyle(
                              fontSize: 12,
                              height: 1.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        Text(
                          _text(fact['text']),
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.6,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          if (whyNow.isNotEmpty) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.wash,
                borderRadius: BorderRadius.circular(NovaRadius.panel),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t(reason.$1, reason.$2),
                    style: TextStyle(
                      fontSize: 11,
                      color: colors.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    whyNow,
                    style: const TextStyle(fontSize: 13, height: 1.6),
                  ),
                ],
              ),
            ),
          ],
          if (steps.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              t('下一步', 'Next steps'),
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
            for (final (index, step) in steps.indexed)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(NovaRadius.panel),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      (index + 1).toString().padLeft(2, '0'),
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.8,
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _text(step['title']),
                            style: const TextStyle(
                              fontSize: 13,
                              height: 1.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (_text(step['detail']).isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              _text(step['detail']),
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.6,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (asks) ...[
            const SizedBox(height: 14),
            Container(
              key: ValueKey('timeline-question-$key'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(NovaRadius.panel),
                border: Border.all(color: colors.accent.withValues(alpha: .3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    questionText,
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.55,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (answerable) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final option in offered)
                          OutlinedButton(
                            key: ValueKey('timeline-option-$key-$option'),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () =>
                                onAction!(_questionDraft(questionText, option)),
                            child: Text(option),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (actionable && actions.isNotEmpty) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                // The first action is the card's answer; a second stays quiet.
                for (final (index, action) in actions.indexed)
                  if (index == 0)
                    FilledButton(
                      key: ValueKey(
                        'timeline-action-${entry['key']}-${_text(action['label'])}',
                      ),
                      onPressed: () =>
                          onAction!(_actionDraft(action, title, t)),
                      child: Text(_text(action['label'])),
                    )
                  else
                    OutlinedButton(
                      key: ValueKey(
                        'timeline-action-${entry['key']}-${_text(action['label'])}',
                      ),
                      onPressed: () =>
                          onAction!(_actionDraft(action, title, t)),
                      child: Text(_text(action['label'])),
                    ),
              ],
            ),
          ],
          // The question already says what is unclear.
          if (uncertainty.isNotEmpty && !asks) ...[
            const SizedBox(height: 12),
            Text(
              uncertainty,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Builder(
            builder: (context) {
              final small = TextStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 12,
                height: 1.6,
              );
              final parts = <Widget>[
                if (caption != null)
                  Text(
                    caption,
                    key: ValueKey('timeline-source-$key'),
                    style: small,
                  ),
                if (observed.isNotEmpty) Text(observed, style: small),
                if (onOpenSources == null)
                  Text(
                    t('原文请在电脑上查看', 'View source messages on your computer'),
                    style: small.copyWith(fontSize: 11),
                  )
                else
                  InkWell(
                    key: ValueKey('timeline-open-sources-$key'),
                    borderRadius: BorderRadius.circular(4),
                    onTap: () => onOpenSources!(entry),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        evidence > 1
                            ? t(
                                '查看 $evidence 条原文 ›',
                                'View $evidence sources ›',
                              )
                            : t('查看原文 ›', 'View source ›'),
                        style: TextStyle(
                          color: Nova.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          height: 1.6,
                        ),
                      ),
                    ),
                  ),
              ];
              return Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final (i, part) in parts.indexed) ...[
                    if (i > 0) Text('·', style: small),
                    part,
                  ],
                ],
              );
            },
          ),
          if (closing.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              closing,
              key: ValueKey('timeline-closing-$key'),
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: colors.accent,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// The composer text for a chosen answer: the question and the option, so
  /// the conversation carries it as the user's own reply.
  String _questionDraft(String question, String option) => t(
    '关于「$question」，我的回答是：$option',
    'About "$question", my answer is: $option',
  );
}

/// Marks a todo row placed among the cards.
const _todo = '_todo';

/// Marks an overdue todo that a newer card cites again.
const _revived = '_revived';

/// The face every timeline card shares. Its [level] says how much it wants
/// the reader now: what is overdue or due lifts, tinted with its kind's
/// colour; what is done or past settles; the rest rests.
class TimelineCardFace extends StatelessWidget {
  const TimelineCardFace({
    super.key,
    required this.child,
    this.onTap,
    this.level = NovaLevel.resting,
    this.tint,
  });
  final Widget child;
  final VoidCallback? onTap;
  final NovaLevel level;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(switch (level) {
      NovaLevel.settled => 14,
      NovaLevel.resting => 20,
      NovaLevel.lifted => 22,
    });
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : NovaMotion.base,
      curve: NovaMotion.enter,
      decoration: novaSurface(
        context,
        level: level,
        tint: level == NovaLevel.lifted ? tint : null,
        radius: radius,
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: onTap == null ? child : InkWell(onTap: onTap, child: child),
      ),
    );
  }
}

/// How high a generated card sits: lifted when it flags a problem or a
/// deadline, settled once it is history, resting otherwise.
NovaLevel timelineCardLevel(Map entry, {bool historical = false}) {
  final brief = entry['brief'];
  if (historical ||
      entry['historical'] == true ||
      (brief is Map && brief['historical'] == true)) {
    return NovaLevel.settled;
  }
  final kind = brief is Map ? timelineKind(brief['kind']) : null;
  return kind == 'attention' || kind == 'deadline'
      ? NovaLevel.lifted
      : NovaLevel.resting;
}

/// The next card while it is still being written: bars under the shared
/// [NovaShimmer] (still under Reduce Motion and in tests).
class TimelineSkeletonCard extends StatelessWidget {
  const TimelineSkeletonCard({super.key});

  @override
  Widget build(BuildContext context) {
    Widget bar(double width, double height) => NovaSkeletonBlock(
      width: width,
      height: height,
      radius: 4,
      color: Nova.inset,
    );
    return ExcludeSemantics(
      child: TimelineCardFace(
        key: const ValueKey('timeline-skeleton'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
          child: NovaShimmer(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                bar(72, 10),
                const SizedBox(height: 9),
                FractionallySizedBox(widthFactor: .7, child: bar(210, 14)),
                const SizedBox(height: 9),
                bar(150, 10),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class TimelineSourceEntry extends StatelessWidget {
  const TimelineSourceEntry({
    super.key,
    required this.entry,
    this.language = 'zh',
    this.sourceAvailable = false,
    this.onOpenSources,
  });
  final Map entry;
  final String language;
  final bool sourceAvailable;
  final VoidCallback? onOpenSources;
  @override
  Widget build(BuildContext context) {
    final observed = entry['observed_at'] is String
        ? timelineSourceTime(entry['observed_at'] as String, language)
        : '';
    final evidence = _evidenceCount(entry);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 10),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (onOpenSources == null)
            Text(
              language == 'zh'
                  ? '原文请在电脑上查看'
                  : 'View source messages on your computer',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12,
              ),
            ),
          Text(
            '${entry['text'] ?? ''}',
            style: const TextStyle(fontSize: 16, height: 1.55),
          ),
        ],
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (observed.isNotEmpty)
              Text(
                language == 'zh'
                    ? '更新依据 · $observed'
                    : 'Based on messages · $observed',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 13,
                ),
              ),
            if (onOpenSources != null)
              Text(
                language == 'zh'
                    ? '查看 $evidence 条原文 ›'
                    : 'View $evidence source messages ›',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontSize: 12,
                ),
              ),
          ],
        ),
      ),
      onTap: onOpenSources,
    );
  }
}

/// The text a quick action puts in the composer. It only asks to discuss or draft; the user sends it.
/// [t] picks the interface language, as the question drafts do.
String _actionDraft(
  Map action,
  String title,
  String Function(String zh, String en) t,
) => action['kind'] == 'draft'
    ? t(
        '请根据「$title」帮我写一份草稿，并标明事实缺口。',
        'Please draft something based on "$title" and mark any gaps in the facts.',
      )
    : t('一起看看这件事：$title', 'Let us look at this together: $title');
