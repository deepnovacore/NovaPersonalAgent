import '../sync/reminder_misses.dart';
import 'reminder_marks.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../personal/personal_store.dart';
import 'alarm_views.dart';
import 'components.dart';
import 'home_tab_icons.dart';
import 'theme.dart';
import 'timeline_briefs.dart';
import 'timeline_palette.dart';
import 'motion.dart';
import 'date_words.dart';

/// Optional summary surface for the Days header.
///
/// The generated brief list implements this so the page can report how many
/// brief entries belong to today without reading profile storage itself.
abstract interface class TimelineBriefSummary {
  /// Number of generated brief entries dated today (local day).
  int todayBriefCount(DateTime now);
}

/// Optional opening line for the generated brief: one sentence that replaces
/// the section name above it. Null keeps the section name.
abstract interface class TimelineOpeningSource {
  String? timelineOpening();
}

/// Optional line said under the Days header while the generated brief is
/// being written (local results); null says nothing.
abstract interface class TimelineProgressSource {
  Widget? timelineProgress();
}

/// Optional ⓘ beside the Days header: on a device that does not own the
/// background work, it names the owner and when it last updated. Null shows
/// nothing.
abstract interface class TimelineOwnerInfoSource {
  Widget? timelineOwnerInfo();
}

/// A brief list that shows the user's own todos among its cards, in every
/// state it can be in. The page then lists no plans of its own.
abstract interface class TimelineTodoHost {
  bool get hostsTodos;
}

/// The user's todos for a brief list to show among its cards, straight from
/// life state, with the page's own way to show and act on each one.
class TimelineTodos extends InheritedWidget {
  const TimelineTodos({
    super.key,
    required this.rows,
    required this.card,
    required this.folded,
    this.now,
    required super.child,
  });

  /// "Today" for ordering and labels; defaults to the clock.
  final DateTime? now;

  /// Every todo that is not cancelled.
  final List<Map<String, dynamic>> rows;

  /// A todo as a card of its own; [past] when it is overdue and nothing new
  /// brought it back, so it sits on its due day as history.
  final Widget Function(
    BuildContext context,
    Map<String, dynamic> row, {
    bool past,
  })
  card;

  /// A todo inside the card that cites it: its title and its actions.
  final Widget Function(BuildContext context, Map<String, dynamic> row) folded;

  static TimelineTodos? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TimelineTodos>();

  @override
  bool updateShouldNotify(TimelineTodos oldWidget) =>
      !identical(rows, oldWidget.rows) || now != oldWidget.now;
}

/// Evidence id of a todo as the items source writes it.
const timelineTodoEvidencePrefix = 'local:items:todo:';

const _monthsEn = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

const _weekdayNamesZh = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];
const _weekdayNamesEn = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

class TimelinePage extends StatelessWidget {
  const TimelinePage({
    super.key,
    required this.store,
    required this.language,
    this.onDiscuss,
    this.onStartTask,
    this.sourceTimeline,
    this.now,
  });
  final PersonalStore store;
  final String language;
  final ValueChanged<String>? onDiscuss;
  final ValueChanged<Map<String, dynamic>>? onStartTask;
  final Widget? sourceTimeline;

  /// Overrides "today" for deterministic rendering; defaults to the clock.
  final DateTime? now;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, ReminderMisses.shared]),
    builder: (context, _) {
      final current = (now ?? DateTime.now()).toLocal();
      final life = store.snapshot?.object('life') ?? <String, dynamic>{};
      final todos = [
        for (final value in life['todos'] as List? ?? const [])
          if (value is Map && value['status'] != 'cancelled')
            Map<String, dynamic>.from(value),
      ];
      final briefs = sourceTimeline is TimelineBriefSummary
          ? (sourceTimeline! as TimelineBriefSummary).todayBriefCount(current)
          : 0;
      final source = sourceTimeline;
      final hosted =
          source is TimelineTodoHost && (source as TimelineTodoHost).hostsTodos;
      final progress = source is TimelineProgressSource
          ? (source as TimelineProgressSource).timelineProgress()
          : null;
      final ownerInfo = source is TimelineOwnerInfoSource
          ? (source as TimelineOwnerInfoSource).timelineOwnerInfo()
          : null;
      Widget withTodos(Widget child) => TimelineTodos(
        rows: todos,
        card: (context, row, {past = false}) =>
            _todoCard(context, row, current, past: past),
        folded: _foldedTodo,
        now: current,
        child: child,
      );
      final children = <Widget>[
        _todayHeader(context, current, life, briefs, ownerInfo),
        // Alarms still to ring, by day; nothing when there are none.
        TimelineAlarms(language: language),
        ?progress,
        if (source != null) ...[
          if (source is TimelineOpeningSource &&
              (source as TimelineOpeningSource).timelineOpening() != null)
            _opening(
              context,
              (source as TimelineOpeningSource).timelineOpening()!,
            )
          else
            _sectionLabel(
              context,
              t('近期', 'Recent'),
              labelKey: const ValueKey('timeline-morning-brief-label'),
              color: Theme.of(context).colorScheme.primary,
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 26),
            child: hosted ? withTodos(source) : source,
          ),
        ],
        if (!hosted) ...[
          _sectionLabel(
            context,
            t('我的安排', 'My plans'),
            labelKey: const ValueKey('timeline-plans-label'),
          ),
          if (todos.isEmpty)
            EmptyNote(
              t(
                '今日暂无日程。在对话中描述计划即可加入时间线。',
                'Nothing scheduled today. Describe your plans in chat to add them to the timeline.',
              ),
              glyph: DayArcIcon(color: Nova.tertiary, size: 34),
            )
          else
            withTodos(TimelineBriefs(entries: const [], language: language)),
        ],
      ];
      // The header floats over the top of the page; content starts below it
      // and scrolls on underneath. Only this reads the inset, which glides
      // on every frame of the header changing height: the rows above are
      // not built again for it.
      return Builder(
        builder: (context) => ListView(
          padding: EdgeInsets.fromLTRB(
            20,
            12 + MediaQuery.paddingOf(context).top,
            20,
            24 + MediaQuery.paddingOf(context).bottom,
          ),
          children: children,
        ),
      );
    },
  );

  String _dayKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  int _todayPlans(Map<String, dynamic> life, DateTime now) {
    final today = _dayKey(now);
    var count = 0;
    for (final value in life['todos'] as List? ?? []) {
      if (value is! Map) continue;
      if (value['status'] == 'done' || value['status'] == 'cancelled') {
        continue;
      }
      if (value['due'] == today) count++;
    }
    return count;
  }

  String _todayDateLabel(DateTime date) => t(
    '${date.month}月${date.day}日 · ${_weekdayNamesZh[date.weekday - 1]}',
    '${_monthsEn[date.month - 1]} ${date.day} · ${_weekdayNamesEn[date.weekday - 1]}',
  );

  String _todaySummary(Map<String, dynamic> life, DateTime now, int briefs) {
    final plans = _todayPlans(life, now);
    final parts = <String>[
      if (plans > 0) t('$plans 个安排', '$plans ${plans == 1 ? 'plan' : 'plans'}'),
      if (briefs > 0)
        t(
          '$briefs 条晨间简报',
          '$briefs ${briefs == 1 ? 'morning brief' : 'morning briefs'}',
        ),
    ];
    if (parts.isEmpty) {
      return t('今日无日程', 'Nothing scheduled today');
    }
    return parts.join(' · ');
  }

  Widget _todayHeader(
    BuildContext context,
    DateTime current,
    Map<String, dynamic> life,
    int briefs, [
    Widget? ownerInfo,
  ]) => Padding(
    key: const ValueKey('timeline-today-header'),
    padding: const EdgeInsets.only(top: 6, bottom: 22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t('今天', 'Today'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.primary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: .4,
          ),
        ),
        // The date line is always at least 44 high, so the ⓘ's whole 44×44
        // target takes taps and nothing moves when it comes or goes; the
        // gaps above and below are folded into that height.
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  _todayDateLabel(current),
                  key: const ValueKey('timeline-today-date'),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 26,
                    height: 1.25,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.2,
                  ),
                ),
              ),
              if (ownerInfo != null)
                SizedBox(width: 44, height: 44, child: ownerInfo),
            ],
          ),
        ),
        const SizedBox(height: 1.5),
        Text(
          _todaySummary(life, current, briefs),
          key: const ValueKey('timeline-today-summary'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 13,
            height: 1.45,
          ),
        ),
      ],
    ),
  );

  /// The brief's opening sentence, in place of its section name.
  Widget _opening(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          margin: const EdgeInsets.only(top: 4),
          width: 3,
          height: 14,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.primary,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            key: const ValueKey('timeline-opening'),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 15,
              height: 1.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  /// Small section heading shared by the generated brief and the local plans.
  Widget _sectionLabel(
    BuildContext context,
    String label, {
    required Key labelKey,
    Color? color,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Container(
          width: 3,
          height: 12,
          decoration: BoxDecoration(
            color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            key: labelKey,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: .2,
            ),
          ),
        ),
      ],
    ),
  );

  /// Kind and label line of a todo card: the same kinds the generated
  /// cards use.
  (String, String) _todoKind(
    Map<String, dynamic> row,
    DateTime now, {
    bool past = false,
  }) {
    final due = row['due'] is String
        ? DateTime.tryParse(row['due'] as String)
        : null;
    if (row['status'] == 'done') return ('progress', t('已完成', 'Done'));
    if (due == null) {
      return (
        'insight',
        row['status'] == 'waiting' ? t('等待中', 'Waiting') : t('待办', 'To-do'),
      );
    }
    final date = t(dayLabel(due, 'zh'), dayLabel(due, 'en'));
    // Calendar days, not hours: a daylight-saving day is still one day.
    final away = timelineDaysBetween(now, due);
    // Overdue and not brought back: a plain record on its own day.
    if (away < 0 && past) {
      return ('insight', t('已过期 · $date', 'Expired · $date'));
    }
    if (away < 0) {
      return ('attention', t('已逾期 · $date', 'Past due · $date'));
    }
    return (
      'deadline',
      away == 0
          ? t('今天', 'Today')
          : away == 1
          ? t('明天', 'Tomorrow')
          : date,
    );
  }

  bool _open(Map<String, dynamic> row) =>
      !['done', 'cancelled'].contains(row['status']);

  Widget? _startButton(BuildContext context, Map<String, dynamic> row) =>
      onStartTask != null && _open(row)
      ? IconButton(
          tooltip: t('处理', 'Work on this'),
          onPressed: () => onStartTask!(row),
          icon: Icon(
            LucideIcons.squareArrowOutUpRight,
            color: Theme.of(context).colorScheme.primary,
            size: 20,
          ),
        )
      : null;

  /// A todo in the same card as the generated ones, with its own actions.
  Widget _todoCard(
    BuildContext context,
    Map<String, dynamic> row,
    DateTime now, {
    bool past = false,
  }) {
    final (kind, label) = _todoKind(row, now, past: past);
    final colors = timelineKindColors(context, kind);
    // Done settles; overdue or due today lifts in its kind's colour.
    final due = row['due'] is String
        ? DateTime.tryParse(row['due'] as String)
        : null;
    final level = !_open(row)
        ? NovaLevel.settled
        : kind == 'attention' ||
              (due != null && timelineDaysBetween(now, due) == 0)
        ? NovaLevel.lifted
        : NovaLevel.resting;
    final note = (row['note'] as String? ?? '').trim();
    final scheme = Theme.of(context).colorScheme;
    return TimelineCardFace(
      key: ValueKey('todo-card-${row['id']}'),
      level: level,
      tint: colors.accent,
      onTap: () => _openTodo(context, row),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 13, 4, 13),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        timelineKindIcons[kind],
                        size: 14,
                        color: colors.accent,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          label,
                          key: ValueKey('todo-kind-${row['id']}-$kind'),
                          style: TextStyle(
                            color: colors.accent,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (reminderBadge(row, language, now: now)
                          case final badge?) ...[
                        const Spacer(),
                        badge,
                        const SizedBox(width: 10),
                      ],
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    row['title'] as String? ?? '',
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontSize: 17,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  ?reminderMissLine(row, language),
                  if (note.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      note,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontSize: 15,
                        height: 1.45,
                      ),
                    ),
                  ],
                  const SizedBox(height: 5),
                  Text(
                    t('来自事项', 'From your items'),
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            ?_startButton(context, row),
          ],
        ),
      ),
    );
  }

  /// A todo inside the generated card that cites it.
  Widget _foldedTodo(BuildContext context, Map<String, dynamic> row) {
    final scheme = Theme.of(context).colorScheme;
    final done = row['status'] == 'done';
    return InkWell(
      key: ValueKey('todo-folded-${row['id']}'),
      onTap: () => _openTodo(context, row),
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          children: [
            Icon(
              done ? LucideIcons.circleCheck : LucideIcons.circle,
              size: 16,
              color: done ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                row['title'] as String? ?? '',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: scheme.onSurface,
                  fontSize: 14,
                  height: 1.4,
                ),
              ),
            ),
            ?_startButton(context, row),
          ],
        ),
      ),
    );
  }

  Future<void> _openTodo(BuildContext context, Map<String, dynamic> row) =>
      showNovaSheet<void>(
        context,
        useSafeArea: true,
        isScrollControlled: true,
        builder: (sheet) => ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheet).height * .85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row['title'] as String? ?? '',
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                if ((row['note'] as String? ?? '').isNotEmpty)
                  SelectableText(row['note'] as String),
                if (onStartTask != null && _open(row))
                  Padding(
                    padding: const EdgeInsets.only(top: 20),
                    child: FilledButton(
                      onPressed: () {
                        Navigator.pop(sheet);
                        onStartTask!(row);
                      },
                      child: Text(t('处理', 'Work on this')),
                    ),
                  ),
                if (onDiscuss != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 20),
                    child: TextButton(
                      onPressed: () {
                        Navigator.pop(sheet);
                        onDiscuss!(
                          t('请协助处理这项安排：', 'Please help with this plan: ') +
                              (row['title'] as String? ?? ''),
                        );
                      },
                      child: Text(t('在对话中讨论', 'Discuss in chat')),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
}
