import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../apple/alarm_book.dart';
import '../persona/persona.dart';
import 'components.dart';
import 'date_words.dart';
import 'nova_notice.dart';
import 'motion.dart';
import 'theme.dart';

// NearSide's alarms in the three places that show them (board alarm-board v2):
// the chat card, 朝暮 and the Alarms connector page. One row, one sheet.
// The alarm's colour is the orange AlarmKit rings in on the lock screen;
// NearSide blue stays for what can be tapped.

String _t(String language, String zh, String en) => language == 'zh' ? zh : en;

/// Alarm text: the countdown and the times in 朝暮 (Nova.amber, 6.2:1 on
/// a cell in light, 8.7:1 in dark).
Color get alarmInk => Nova.amber;

/// The alarm glyph (the system orange).
Color get alarmGlyph => Nova.star;
Color get _alarmWash =>
    Nova.dark ? const Color(0xff2a2116) : const Color(0xfffcefdc);

const _tabular = [FontFeature.tabularFigures()];

const _greyscale = <double>[
  .2126, .7152, .0722, 0, 0, //
  .2126, .7152, .0722, 0, 0, //
  .2126, .7152, .0722, 0, 0, //
  0, 0, 0, 1, 0,
];

/// 「7:00」, 24-hour.
String alarmClock(DateTime time) =>
    '${time.hour}:${time.minute.toString().padLeft(2, '0')}';

/// 「今天」「明天」「后天」 or 「12月14日 周一」.
String alarmDay(DateTime fire, DateTime now, String language) {
  // Calendar days, counted in UTC so a daylight-saving night (23 or 25
  // hours) is still one day.
  final days = DateTime.utc(
    fire.year,
    fire.month,
    fire.day,
  ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
  return switch (days) {
    0 => _t(language, '今天', 'Today'),
    1 => _t(language, '明天', 'Tomorrow'),
    2 when language == 'zh' => '后天',
    _ => dayLabel(fire, language),
  };
}

/// How long until it rings, as the Clock app says it: 「9 小时 12 分后」.
String alarmCountdown(DateTime fire, DateTime now, String language) {
  final left = fire.difference(now);
  if (left.inMinutes < 1) return _t(language, '即将响铃', 'in under a minute');
  final days = left.inDays, hours = left.inHours % 24;
  final minutes = left.inMinutes % 60;
  if (days > 0) {
    return hours == 0
        ? _t(language, '$days 天后', 'in $days d')
        : _t(language, '$days 天 $hours 小时后', 'in $days d $hours h');
  }
  if (left.inHours == 0) return _t(language, '$minutes 分钟后', 'in $minutes min');
  return minutes == 0
      ? _t(language, '${left.inHours} 小时后', 'in ${left.inHours} h')
      : _t(
          language,
          '${left.inHours} 小时 $minutes 分后',
          'in ${left.inHours} h $minutes min',
        );
}

/// Rebuilds on every minute so countdowns stay true.
class _EachMinute extends StatefulWidget {
  const _EachMinute({required this.builder});
  final WidgetBuilder builder;
  @override
  State<_EachMinute> createState() => _EachMinuteState();
}

class _EachMinuteState extends State<_EachMinute> {
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _schedule();
  }

  void _schedule() {
    final now = DateTime.now();
    _timer = Timer(Duration(seconds: 60 - now.second), () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// The small orange alarm glyph on its warm ground.
class AlarmGlyph extends StatelessWidget {
  const AlarmGlyph({super.key, this.size = 22});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: _alarmWash,
      borderRadius: BorderRadius.circular(size * .3),
    ),
    child: Icon(LucideIcons.alarmClock, size: size * .6, color: alarmGlyph),
  );
}

/// Deletes at once and offers Undo for a few seconds (no confirm dialog):
/// undo sets the same title and time again.
Future<void> deleteAlarmWithUndo(
  BuildContext context,
  NovaAlarm alarm,
  String language, {
  AlarmBook? book,
}) async {
  final alarms = book ?? AlarmBook.shared;
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  final failed = await alarms.cancel(alarm.id);
  if (overlay == null || !overlay.mounted) return;
  if (failed != null) {
    NovaFloatingNotice.showIn(
      overlay,
      title: _t(language, '没能删除闹钟', 'Couldn’t delete the alarm'),
      tone: NovaNoticeTone.warning,
    );
    return;
  }
  NovaFloatingNotice.showIn(
    overlay,
    title: _t(
      language,
      '已删除 ${alarmClock(alarm.fire)}「${alarm.title}」',
      'Deleted ${alarmClock(alarm.fire)} “${alarm.title}”',
    ),
    actionLabel: _t(language, '撤销', 'Undo'),
    actionButtonKey: const ValueKey('alarm.undo'),
    duration: const Duration(seconds: 5),
    onAction: () => unawaited(() async {
      if (!alarm.fire.isAfter(alarms.now)) return;
      final again = await alarms.restore(alarm);
      if (again != null && overlay.mounted) {
        NovaFloatingNotice.showIn(
          overlay,
          title: _t(language, '没能恢复闹钟', 'Couldn’t restore the alarm'),
          tone: NovaNoticeTone.warning,
        );
      }
    }()),
  );
}

/// The adjust sheet: date-and-time wheels, the name, Delete. Done is the
/// only thing that reschedules; Cancel or a swipe down drop the change.
Future<void> showAlarmSheet(
  BuildContext context,
  NovaAlarm alarm,
  String language, {
  AlarmBook? book,
}) => showCupertinoModalPopup<void>(
  context: context,
  builder: (_) => _AlarmSheet(
    alarm: alarm,
    language: language,
    book: book ?? AlarmBook.shared,
  ),
);

class _AlarmSheet extends StatefulWidget {
  const _AlarmSheet({
    required this.alarm,
    required this.language,
    required this.book,
  });
  final NovaAlarm alarm;
  final String language;
  final AlarmBook book;
  @override
  State<_AlarmSheet> createState() => _AlarmSheetState();
}

class _AlarmSheetState extends State<_AlarmSheet> {
  late DateTime _fire = widget.alarm.fire;
  late final _name = TextEditingController(text: widget.alarm.title);
  bool _saving = false;

  String t(String zh, String en) => _t(widget.language, zh, en);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    final title = _name.text.trim();
    final moved = !_fire.isAtSameMomentAs(widget.alarm.fire);
    final renamed = title.isNotEmpty && title != widget.alarm.title;
    if (!moved && !renamed) return Navigator.of(context).pop();
    setState(() => _saving = true);
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final failed = await widget.book.update(
      widget.alarm.id,
      fire: moved ? _fire : null,
      title: renamed ? title : null,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (failed == null) return Navigator.of(context).pop();
    if (overlay != null) {
      NovaFloatingNotice.showIn(
        overlay,
        title: failed == 'fire_date_in_past'
            ? t('这个时间已经过了', 'That time has passed')
            : t('没能改好闹钟', 'Couldn’t change the alarm'),
        tone: NovaNoticeTone.warning,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final header = TextStyle(fontSize: 16, color: Nova.accentInk);
    // Lifted over the keyboard while the name is edited, and scrollable
    // when that leaves too little room.
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(
        key: const ValueKey('alarm.sheet'),
        decoration: BoxDecoration(
          color: Nova.sheet,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          16 + MediaQuery.paddingOf(context).bottom,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Nova.separator,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                SizedBox(
                  height: 44,
                  child: Row(
                    children: [
                      CupertinoButton(
                        key: const ValueKey('alarm.sheet.cancel'),
                        padding: EdgeInsets.zero,
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(t('取消', 'Cancel'), style: header),
                      ),
                      Expanded(
                        child: Text(
                          t('闹钟', 'Alarm'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: Nova.text,
                          ),
                        ),
                      ),
                      CupertinoButton(
                        key: const ValueKey('alarm.sheet.done'),
                        padding: EdgeInsets.zero,
                        onPressed: _saving ? null : () => unawaited(_done()),
                        child: Text(
                          t('完成', 'Done'),
                          style: header.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  _fire.isAfter(now)
                      ? t(
                          '${alarmCountdown(_fire, now, 'zh')}响',
                          'Rings ${alarmCountdown(_fire, now, 'en')}',
                        )
                      : t('这个时间已经过了', 'That time has passed'),
                  key: const ValueKey('alarm.sheet.countdown'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _fire.isAfter(now) ? alarmInk : Nova.red,
                  ),
                ),
                SizedBox(
                  height: 180,
                  child: CupertinoDatePicker(
                    key: const ValueKey('alarm.sheet.picker'),
                    mode: CupertinoDatePickerMode.dateAndTime,
                    use24hFormat: true,
                    initialDateTime: widget.alarm.fire,
                    onDateTimeChanged: (value) => setState(() => _fire = value),
                  ),
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: ColoredBox(
                    color: Nova.sheetCell,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        children: [
                          Text(
                            t('名称', 'Label'),
                            style: TextStyle(fontSize: 16, color: Nova.text),
                          ),
                          Expanded(
                            child: CupertinoTextField(
                              key: const ValueKey('alarm.sheet.name'),
                              controller: _name,
                              maxLength: 100,
                              textAlign: TextAlign.end,
                              decoration: null,
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              style: TextStyle(
                                fontSize: 16,
                                color: Nova.secondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: CupertinoButton(
                    key: const ValueKey('alarm.sheet.delete'),
                    color: Nova.sheetCell,
                    borderRadius: BorderRadius.circular(12),
                    onPressed: _saving
                        ? null
                        : () {
                            Navigator.of(context).pop();
                            unawaited(
                              deleteAlarmWithUndo(
                                context,
                                widget.alarm,
                                widget.language,
                                book: widget.book,
                              ),
                            );
                          },
                    child: Text(
                      t('删除闹钟', 'Delete Alarm'),
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                        color: Nova.red,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The card under a reply that set an alarm. Its time is the headline;
/// it follows the alarm: moved, renamed, rung or deleted.
class AlarmChatCard extends StatelessWidget {
  const AlarmChatCard({
    super.key,
    required this.alarmId,
    required this.title,
    required this.fire,
    required this.language,
    this.book,
  });

  final String alarmId, title, language;

  /// As the tool set it; the live alarm wins once it is read.
  final DateTime fire;
  final AlarmBook? book;

  @override
  Widget build(BuildContext context) {
    final alarms = book ?? AlarmBook.shared;
    return ListenableBuilder(
      listenable: alarms,
      builder: (context, _) => _EachMinute(
        builder: (context) {
          final now = alarms.now;
          final live = alarms.byId(alarmId);
          final at = live?.fire ?? fire, name = live?.title ?? title;
          final gone = live?.state == AlarmState.cancelled;
          final rang =
              !gone && (live?.state == AlarmState.done || !at.isAfter(now));
          final canAdjust = live != null && live.upcoming(now);
          final day = alarmDay(at, now, language);
          final meta = gone
              ? _t(language, '已删除', 'Deleted')
              : rang
              ? _t(language, '$name · 已响过', '$name · Rang')
              : '$name · $day · ';
          return Semantics(
            container: true,
            label: _t(language, '闹钟', 'Alarm'),
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ClipRRect(
                key: ValueKey('alarm.card.$alarmId'),
                borderRadius: BorderRadius.circular(NovaRadius.panel),
                child: ColoredBox(
                  color: Nova.cell,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
                    child: Row(
                      children: [
                        // Grey once it has rung or is gone, as its time is.
                        Opacity(
                          opacity: gone || rang ? .45 : 1,
                          child: ColorFiltered(
                            colorFilter: gone || rang
                                ? const ColorFilter.matrix(_greyscale)
                                : const ColorFilter.mode(
                                    Color(0x00000000),
                                    BlendMode.dst,
                                  ),
                            child: const AlarmGlyph(
                              key: ValueKey('alarm.card.glyph'),
                              size: 32,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // Moved: the new time rises in over the old;
                              // rung or deleted: it greys in place.
                              AnimatedDefaultTextStyle(
                                duration: NovaMotion.quick,
                                curve: NovaMotion.standard,
                                style: TextStyle(
                                  fontSize: 28,
                                  height: 1.1,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: _tabular,
                                  color: gone || rang
                                      ? Nova.tertiary
                                      : Nova.text,
                                  decoration: gone
                                      ? TextDecoration.lineThrough
                                      : null,
                                ),
                                child: NovaSwitcher(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    alarmClock(at),
                                    key: ValueKey(alarmClock(at)),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              NovaSwitcher(
                                duration: NovaMotion.quick,
                                style: NovaSwitch.fade,
                                alignment: Alignment.centerLeft,
                                child: KeyedSubtree(
                                  key: ValueKey(
                                    '$meta${gone || rang ? '' : alarmCountdown(at, now, language)}',
                                  ),
                                  child: Text.rich(
                                    TextSpan(
                                      text: meta,
                                      children: [
                                        if (!gone && !rang)
                                          TextSpan(
                                            text: alarmCountdown(
                                              at,
                                              now,
                                              language,
                                            ),
                                            style: TextStyle(
                                              color: alarmInk,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                      ],
                                    ),
                                    key: const ValueKey('alarm.card.meta'),
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: Nova.secondary,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (canAdjust)
                          TextButton(
                            key: const ValueKey('alarm.card.adjust'),
                            onPressed: () => unawaited(
                              showAlarmSheet(
                                context,
                                live,
                                language,
                                book: alarms,
                              ),
                            ),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(44, 44),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              foregroundColor: Nova.accentInk,
                            ),
                            child: Text(
                              _t(language, '调整', 'Adjust'),
                              style: const TextStyle(fontSize: 15),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// One alarm in a list (朝暮, the Alarms page): time first in orange, the
/// glyph, the name. Tap adjusts; swipe left deletes with Undo.
class AlarmRow extends StatelessWidget {
  const AlarmRow({
    super.key,
    required this.alarm,
    required this.language,
    this.detail,
    this.large = false,
    this.book,
  });

  final NovaAlarm alarm;
  final String language;

  /// Under the name: the day or the countdown; null for none.
  final InlineSpan? detail;

  /// The Alarms page: a 34-point time over the name, as in Clock.
  final bool large;
  final AlarmBook? book;

  @override
  Widget build(BuildContext context) {
    final alarms = book ?? AlarmBook.shared;
    final time = Text(
      alarmClock(alarm.fire),
      style: TextStyle(
        fontSize: large ? 34 : 15,
        height: large ? 1.1 : null,
        fontWeight: large ? FontWeight.w500 : FontWeight.w600,
        fontFeatures: _tabular,
        color: large ? Nova.text : alarmInk,
      ),
    );
    final name = Text(
      alarm.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: large ? 13 : 15,
        color: large ? Nova.secondary : Nova.text,
      ),
    );
    final body = large
        ? Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    time,
                    const SizedBox(height: 2),
                    Text.rich(
                      TextSpan(
                        text: alarm.title,
                        children: [
                          if (detail case final detail?) ...[
                            const TextSpan(text: ' · '),
                            detail,
                          ],
                        ],
                      ),
                      style: TextStyle(fontSize: 13, color: Nova.secondary),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: ValueKey('alarm.row.delete.${alarm.id}'),
                tooltip: _t(language, '删除', 'Delete'),
                onPressed: () => unawaited(
                  deleteAlarmWithUndo(context, alarm, language, book: alarms),
                ),
                icon: Icon(LucideIcons.trash2, size: 19, color: Nova.tertiary),
              ),
            ],
          )
        : Row(
            children: [
              SizedBox(width: 44, child: time),
              const SizedBox(width: 8),
              const AlarmGlyph(),
              const SizedBox(width: 10),
              Expanded(child: name),
              if (detail case final detail?)
                Text.rich(
                  detail,
                  style: TextStyle(fontSize: 12, color: Nova.tertiary),
                ),
            ],
          );
    return Dismissible(
      key: ValueKey(('alarm.row', alarm.id, alarms.deletes(alarm.id))),
      direction: DismissDirection.endToStart,
      background: ColoredBox(
        color: Nova.red,
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 20),
            child: Text(
              _t(language, '删除', 'Delete'),
              style: TextStyle(
                color: Nova.onAccent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
      onDismissed: (_) => unawaited(
        deleteAlarmWithUndo(context, alarm, language, book: alarms),
      ),
      child: Semantics(
        button: true,
        label: _t(
          language,
          '闹钟，${alarm.title}，${alarmDay(alarm.fire, alarms.now, 'zh')} ${alarmClock(alarm.fire)}',
          'Alarm, ${alarm.title}, ${alarmDay(alarm.fire, alarms.now, 'en')} ${alarmClock(alarm.fire)}',
        ),
        excludeSemantics: true,
        child: InkWell(
          key: ValueKey('alarm.row.${alarm.id}'),
          onTap: () =>
              unawaited(showAlarmSheet(context, alarm, language, book: alarms)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                large ? 12 : 11,
                large ? 4 : 14,
                large ? 12 : 11,
              ),
              child: body,
            ),
          ),
        ),
      ),
    );
  }
}

/// A grouped list of rows on [Nova.cell], hairlines between them.
class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(14),
    child: ColoredBox(
      color: Nova.cell,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: Nova.separator),
            children[i],
          ],
        ],
      ),
    ),
  );
}

/// Days on which alarms ring, in order, each with its alarms.
List<(DateTime, List<NovaAlarm>)> _byDay(List<NovaAlarm> alarms) {
  final days = <DateTime, List<NovaAlarm>>{};
  for (final alarm in alarms) {
    final day = DateTime(alarm.fire.year, alarm.fire.month, alarm.fire.day);
    (days[day] ??= []).add(alarm);
  }
  return [for (final entry in days.entries) (entry.key, entry.value)];
}

Widget _dayHeading(String text) => Padding(
  padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
  child: Text(
    text,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: Nova.tertiary,
    ),
  ),
);

/// 「明天 · 12月11日 周五」; a far day by its date alone.
String _dayWords(DateTime day, DateTime now, String language) {
  final word = alarmDay(day, now, language), label = dayLabel(day, language);
  return word == label ? label : '$word · $label';
}

/// 朝暮's alarms: what is still to ring, by day. Nothing at all when there
/// is none, or when Alarms is not connected.
class TimelineAlarms extends StatelessWidget {
  const TimelineAlarms({super.key, required this.language, this.book});
  final String language;
  final AlarmBook? book;

  @override
  Widget build(BuildContext context) {
    final alarms = book ?? AlarmBook.shared;
    return ListenableBuilder(
      listenable: alarms,
      builder: (context, _) => _EachMinute(
        builder: (context) {
          final upcoming = alarms.upcoming;
          if (upcoming.isEmpty) return const SizedBox.shrink();
          final now = alarms.now;
          return Padding(
            key: const ValueKey('timeline-alarms'),
            padding: const EdgeInsets.only(bottom: 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (day, rows) in _byDay(upcoming)) ...[
                  _dayHeading(_dayWords(day, now, language)),
                  _Group(
                    children: [
                      for (final alarm in rows)
                        AlarmRow(
                          alarm: alarm,
                          language: language,
                          book: alarms,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Connectors → 闹钟: every alarm still to ring, by day, as in Clock; the
/// soonest one says how long until it rings.
class AlarmsPage extends StatelessWidget {
  const AlarmsPage({
    super.key,
    required this.language,
    this.onDisconnect,
    this.book,
  });
  final String language;
  final VoidCallback? onDisconnect;
  final AlarmBook? book;

  @override
  Widget build(BuildContext context) {
    final alarms = book ?? AlarmBook.shared;
    return NovaPage(
      title: _t(language, '闹钟', 'Alarms'),
      actions: [
        if (onDisconnect case final disconnect?)
          IconButton(
            key: const ValueKey('alarms.disconnect'),
            tooltip: _t(language, '断开闹钟', 'Disconnect Alarms'),
            icon: Icon(LucideIcons.unplug, color: Nova.accent),
            onPressed: () => unawaited(_disconnect(context, disconnect)),
          ),
      ],
      body: ListenableBuilder(
        listenable: alarms,
        builder: (context, _) => _EachMinute(
          builder: (context) {
            final upcoming = alarms.upcoming;
            final now = alarms.now;
            final soonest = upcoming.firstOrNull;
            return ListView(
              key: const ValueKey('alarms.page'),
              padding: EdgeInsets.fromLTRB(
                16,
                4,
                16,
                28 + MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                if (upcoming.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 48, bottom: 24),
                    child: Column(
                      key: const ValueKey('alarms.empty'),
                      children: [
                        const AlarmGlyph(size: 48),
                        const SizedBox(height: 12),
                        Text(
                          _t(language, '没有待响的闹钟', 'No alarms set'),
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: Nova.text,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          named(
                            _t(
                              language,
                              '跟 NearSide 说「明早 7 点叫我」就能设',
                              'Tell NearSide “wake me at 7 tomorrow” to set one',
                            ),
                          ),
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 14, color: Nova.secondary),
                        ),
                      ],
                    ),
                  )
                else
                  for (final (day, rows) in _byDay(upcoming)) ...[
                    _dayHeading(alarmDay(day, now, language)),
                    _Group(
                      children: [
                        for (final alarm in rows)
                          AlarmRow(
                            alarm: alarm,
                            language: language,
                            large: true,
                            book: alarms,
                            detail: identical(alarm, soonest)
                                ? TextSpan(
                                    text: alarmCountdown(
                                      alarm.fire,
                                      now,
                                      language,
                                    ),
                                    style: TextStyle(
                                      color: alarmInk,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 10, 4, 24),
                  child: Text(
                    named(
                      _t(
                        language,
                        '只显示 NearSide 设的闹钟，「时钟」App 里的不在这里。',
                        'Only alarms NearSide set. Alarms from the Clock app aren’t here.',
                      ),
                    ),
                    style: TextStyle(fontSize: 13, color: Nova.tertiary),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Asks once, in an action sheet, then disconnects and leaves the page.
  Future<void> _disconnect(
    BuildContext context,
    VoidCallback disconnect,
  ) async {
    final choice = await showNovaActions(
      context,
      language: language,
      title: named(
        _t(
          language,
          '断开后 NearSide 不能再设、改闹钟；已设的闹钟照常会响。',
          'NearSide won’t set or change alarms once disconnected. Alarms already set still ring.',
        ),
      ),
      actions: [
        (
          value: 'disconnect',
          label: _t(language, '断开闹钟', 'Disconnect Alarms'),
          destructive: true,
        ),
      ],
    );
    if (choice != 'disconnect' || !context.mounted) return;
    disconnect();
    unawaited(Navigator.of(context).maybePop());
  }
}

/// 「3 个待响」 for the connector row.
String? alarmsGlance(AlarmBook book, String language) {
  final count = book.upcoming.length;
  if (count == 0) return null;
  return _t(language, '$count 个待响', '$count set');
}
