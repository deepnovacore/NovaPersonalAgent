import 'package:flutter/cupertino.dart';

import 'theme.dart';

/// A todo's reminder time as people say it: `15:00` today, `明天 15:00`,
/// else the date (`12月10日 15:00`, `Dec 10 15:00`).
String reminderLabel(DateTime time, String language, {DateTime? now}) {
  final local = time.toLocal(), today = (now ?? DateTime.now()).toLocal();
  final clock =
      '${local.hour.toString().padLeft(2, '0')}:'
      '${local.minute.toString().padLeft(2, '0')}';
  // Calendar days, as UTC dates: a daylight-saving night is still one day.
  final day = DateTime.utc(local.year, local.month, local.day);
  final base = DateTime.utc(today.year, today.month, today.day);
  final zh = language == 'zh';
  final days = day.difference(base).inDays;
  if (days == 0) return clock;
  if (days == 1) return '${zh ? '明天' : 'Tomorrow'} $clock';
  if (days == -1) return '${zh ? '昨天' : 'Yesterday'} $clock';
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return zh
      ? '${local.month}月${local.day}日 $clock'
      : '${months[local.month - 1]} ${local.day} $clock';
}

/// The default a new reminder starts from: 9:00 on [due] when the todo has
/// a date ahead, else the next whole hour.
DateTime defaultReminderTime(String? due, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final day = due == null ? null : DateTime.tryParse(due);
  if (day != null) {
    final morning = DateTime(day.year, day.month, day.day, 9);
    if (morning.isAfter(current)) return morning;
  }
  return DateTime(
    current.year,
    current.month,
    current.day,
    current.hour,
  ).add(const Duration(hours: 1));
}

/// Date and time wheel with Cancel and Done, like every other picker here;
/// null when cancelled.
Future<DateTime?> pickReminderTime(
  BuildContext context, {
  required DateTime initial,
  required String language,
}) async {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  // A reminder rings ahead: the wheel starts no earlier than the next minute.
  final now = DateTime.now();
  final earliest = DateTime(
    now.year,
    now.month,
    now.day,
    now.hour,
    now.minute,
  ).add(const Duration(minutes: 1));
  if (initial.isBefore(earliest)) initial = earliest;
  var picked = initial;
  final ok = await showCupertinoModalPopup<bool>(
    context: context,
    builder: (context) => Container(
      height: 320,
      color: Nova.sheet,
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Row(
              children: [
                CupertinoButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(
                    t('取消', 'Cancel'),
                    style: TextStyle(color: Nova.secondary),
                  ),
                ),
                const Spacer(),
                CupertinoButton(
                  key: const ValueKey('reminder.time.done'),
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(
                    t('完成', 'Done'),
                    style: TextStyle(
                      color: Nova.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            Expanded(
              child: CupertinoTheme(
                data: CupertinoThemeData(
                  brightness: Nova.dark ? Brightness.dark : Brightness.light,
                ),
                child: CupertinoDatePicker(
                  mode: CupertinoDatePickerMode.dateAndTime,
                  initialDateTime: initial,
                  minimumDate: earliest,
                  use24hFormat: true,
                  onDateTimeChanged: (value) => picked = value,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  // The clock may have passed the choice while the wheel was open.
  if (ok != true) return null;
  return picked.isAfter(DateTime.now()) ? picked : null;
}
