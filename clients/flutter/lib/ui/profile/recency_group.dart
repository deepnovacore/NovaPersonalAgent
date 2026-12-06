import 'package:flutter/widgets.dart';

import '../theme.dart';

/// How long ago something happened, as the assistant's page groups it:
/// 今天 / 近 7 天 / 更早.
enum RecencyGroup { today, week, earlier }

/// The group of [at] (any zone) seen from [now], by local calendar day.
RecencyGroup recencyGroupOf(DateTime at, {DateTime? now}) {
  final days = calendarDaysBetween(at, now ?? DateTime.now());
  if (days <= 0) return RecencyGroup.today;
  if (days < 7) return RecencyGroup.week;
  return RecencyGroup.earlier;
}

/// Whole local calendar days from [from] to [to]. Counted on the local
/// year, month and day placed in UTC, so a day that is 23 or 25 hours long
/// (a daylight-saving switch) is still one day.
int calendarDaysBetween(DateTime from, DateTime to) {
  final a = from.toLocal(), b = to.toLocal();
  return DateTime.utc(
    b.year,
    b.month,
    b.day,
  ).difference(DateTime.utc(a.year, a.month, a.day)).inDays;
}

String recencyGroupLabel(RecencyGroup group, String language) {
  final zh = language == 'zh';
  return switch (group) {
    RecencyGroup.today => zh ? '今天' : 'Today',
    RecencyGroup.week => zh ? '近 7 天' : 'Past 7 days',
    RecencyGroup.earlier => zh ? '更早' : 'Earlier',
  };
}

/// [items] in their groups, in order, empty groups left out. [items] keep
/// their order inside a group.
List<(RecencyGroup, List<T>)> groupByRecency<T>(
  Iterable<T> items,
  DateTime? Function(T) at, {
  DateTime? now,
}) {
  final groups = {for (final g in RecencyGroup.values) g: <T>[]};
  for (final item in items) {
    final time = at(item);
    groups[time == null
            ? RecencyGroup.earlier
            : recencyGroupOf(time, now: now)]!
        .add(item);
  }
  return [
    for (final g in RecencyGroup.values)
      if (groups[g]!.isNotEmpty) (g, groups[g]!),
  ];
}

/// The small heading above a group's card.
class RecencyHeading extends StatelessWidget {
  const RecencyHeading(this.group, {super.key, required this.language});
  final RecencyGroup group;
  final String language;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(4, 16, 4, 8),
    child: Semantics(
      header: true,
      child: Text(recencyGroupLabel(group, language), style: NovaText.group),
    ),
  );
}
