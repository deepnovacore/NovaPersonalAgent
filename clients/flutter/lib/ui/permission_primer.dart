import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'components.dart';
import 'theme.dart';

/// Explains the three system prompts that follow on first launch, so they do
/// not arrive back to back with no context. It has a single button: iOS asks
/// apps not to offer a way to skip the system prompt from a pre-prompt.
Future<void> showPermissionPrimer(BuildContext context, String language) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final rows = [
    (
      LucideIcons.bell,
      t('通知', 'Notifications'),
      t(
        '定时任务完成，或需要你确认时提醒你。',
        'Hear back when a scheduled task finishes or needs you.',
      ),
    ),
    (
      LucideIcons.calendar,
      t('日历', 'Calendar'),
      t(
        '你问到日程时读取；改动前先问你。',
        'Read when you ask about your schedule. Nova asks before changing it.',
      ),
    ),
    (
      LucideIcons.listTodo,
      t('提醒事项', 'Reminders'),
      t(
        '你问到提醒时读取；改动前先问你。',
        'Read when you ask about reminders. Nova asks before changing them.',
      ),
    ),
  ];
  return showModalBottomSheet<void>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t('接下来系统会问你三件事', 'iOS will ask about three things next'),
                style: NovaText.title,
              ),
              const SizedBox(height: 8),
              Text(
                t(
                  '都可以拒绝，之后在系统设置里随时改。',
                  'You can decline any of them and change it later in Settings.',
                ),
                style: NovaText.caption,
              ),
              const SizedBox(height: 20),
              for (final (icon, title, detail) in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      NovaIconTile(icon),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, style: NovaText.heading),
                            const SizedBox(height: 2),
                            Text(detail, style: NovaText.caption),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(t('继续', 'Continue')),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
