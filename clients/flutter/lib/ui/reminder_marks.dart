import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/schedule_wake.dart';
import '../sync/reminder_misses.dart';
import 'reminder_time.dart';
import 'theme.dart';

bool _open(Map row) =>
    const ['open', 'doing', 'waiting'].contains(row['status']);

/// The bell and time on the right of a todo with a reminder still ahead;
/// null otherwise.
Widget? reminderBadge(Map row, String language, {DateTime? now}) {
  final at = DateTime.tryParse(row['remind_at'] as String? ?? '');
  if (at == null || !_open(row) || !at.isAfter(now ?? DateTime.now())) {
    return null;
  }
  return Row(
    key: ValueKey('reminder-badge-${row['id']}'),
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(LucideIcons.bell, size: 14, color: Nova.accentInk),
      const SizedBox(width: 4),
      Text(
        reminderLabel(at, language, now: now),
        style: TextStyle(fontSize: 14, color: Nova.accentInk),
      ),
    ],
  );
}

/// One line on a todo whose reminder did not show here, with the fix when
/// there is one; null when nothing was missed.
Widget? reminderMissLine(
  Map row,
  String language, {
  ReminderMisses? misses,
  Future<void> Function() openSettings = ScheduleWake.openNotificationSettings,
}) {
  final id = row['id'];
  final miss = (misses ?? ReminderMisses.shared).of(row);
  if (miss == null || !_open(row)) return null;
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final when = reminderLabel(miss.at, language);
  final off = miss.reason == 'notifications_off';
  return Row(
    key: ValueKey('reminder-miss-$id'),
    children: [
      Expanded(
        child: Text(
          off
              ? t(
                  '$when 没响 · 这台手机的通知关着',
                  '$when didn’t ring · notifications are off',
                )
              : t('$when 没响 · 关机时错过', '$when didn’t ring · phone was off'),
          style: TextStyle(fontSize: 13, color: Nova.amber),
        ),
      ),
      if (off)
        TextButton(
          onPressed: openSettings,
          style: TextButton.styleFrom(
            minimumSize: const Size(44, 36),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            foregroundColor: Nova.accentInk,
          ),
          child: Text(
            t('打开通知', 'Turn on'),
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
        ),
    ],
  );
}
