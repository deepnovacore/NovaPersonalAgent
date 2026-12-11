import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../agent_core/schedule_wake.dart';
import '../agent_core/tool_registry.dart' show LifeMutation;
import '../personal/life_reducer.dart' show lifeRow;
import '../protocol/request_id.dart';
import '../sync/schedule_reminders.dart' show reminderMoment;
import '../ui/reminder_time.dart';
import '../ui/motion.dart';
import '../ui/theme.dart';

/// A reminder set from the chat (`life_create` with `remind_at`): the todo
/// as it is now, with Change time and Undo; one line under it when this
/// device will not ring (notifications off) or may ring late. Undo takes
/// back the whole todo: "remind me" undone is as if never said.
class ReminderCard extends StatefulWidget {
  const ReminderCard({
    super.key,
    required this.todoId,
    required this.title,
    required this.remindAt,
    required this.snapshot,
    required this.mutate,
    required this.language,
    this.readiness = ScheduleWake.reminderReadiness,
    this.openSettings = ScheduleWake.openNotificationSettings,
  });

  final String todoId, title, language;

  /// As the call set it; the live todo wins once it can be read.
  final String remindAt;
  final Map<String, dynamic> Function() snapshot;
  final LifeMutation mutate;
  final Future<ReminderReadiness?> Function() readiness;
  final Future<void> Function() openSettings;

  @override
  State<ReminderCard> createState() => _ReminderCardState();
}

class _ReminderCardState extends State<ReminderCard>
    with WidgetsBindingObserver {
  ReminderReadiness? _readiness;
  bool _busy = false;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_check());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from the system's settings: the line goes once it is fixed.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check());
  }

  Future<void> _check() async {
    final readiness = await widget.readiness();
    if (mounted) setState(() => _readiness = readiness);
  }

  Map<String, dynamic>? get _row {
    try {
      return lifeRow(widget.snapshot(), widget.todoId);
    } catch (_) {
      return null;
    }
  }

  Future<void> _change(Map<String, dynamic> row) async {
    final current = DateTime.tryParse(
      row['remind_at'] as String? ?? widget.remindAt,
    );
    final picked = await pickReminderTime(
      context,
      initial: (current ?? DateTime.now()).toLocal(),
      language: widget.language,
    );
    if (picked == null || !mounted) return;
    await _write({
      'op': 'update',
      'kind': 'todo',
      'id': widget.todoId,
      'expected_version': row['version'],
      'remind_at': reminderMoment(picked),
    });
  }

  /// Untouched since it was made, Undo takes the todo back; once it was
  /// changed (here or elsewhere) only its reminder goes, keeping the rest.
  Future<void> _undo(Map<String, dynamic> row) => _write(
    row['version'] == 1
        ? {
            'op': 'undo_create',
            'kind': 'todo',
            'id': widget.todoId,
            'expected_version': 1,
          }
        : {
            'op': 'update',
            'kind': 'todo',
            'id': widget.todoId,
            'expected_version': row['version'],
            'remind_at': null,
          },
  );

  Future<void> _write(Map<String, dynamic> input) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.mutate(input, operationId: requestId());
    } catch (_) {
      // Changed elsewhere meanwhile: the card shows the todo as it is.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = _row;
    final open =
        row != null &&
        const ['open', 'doing', 'waiting'].contains(row['status']);
    final at = DateTime.tryParse(
      row == null ? widget.remindAt : row['remind_at'] as String? ?? '',
    );
    final title = (row?['title'] as String?) ?? widget.title;
    final String status;
    if (row == null) {
      status = t('已撤销', 'Undone');
    } else if (row['status'] == 'done') {
      status = t('已完成', 'Done');
    } else if (!open) {
      status = t('已取消', 'Cancelled');
    } else if (at == null) {
      status = t('不提醒', 'No reminder');
    } else {
      status = reminderLabel(at, widget.language);
    }
    final ahead = open && at != null && at.isAfter(DateTime.now());
    final readiness = _readiness;
    final off = ahead && readiness?.notifications == 'denied';
    final late = ahead && !off && readiness?.exact == false;
    Widget button(String label, VoidCallback? onTap, {Key? key}) => TextButton(
      key: key,
      onPressed: _busy ? null : onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        foregroundColor: Nova.accentInk,
      ),
      child: Text(label, style: const TextStyle(fontSize: 14)),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(NovaRadius.panel),
        child: ColoredBox(
          color: Nova.cell,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                child: Row(
                  children: [
                    // Done, undone or moved: the card eases into its new
                    // state in place, nothing swapped.
                    AnimatedContainer(
                      duration: NovaMotion.quick,
                      curve: NovaMotion.standard,
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: open ? Nova.wash : Nova.inset,
                        borderRadius: BorderRadius.circular(NovaRadius.control),
                      ),
                      child: TweenAnimationBuilder<Color?>(
                        tween: ColorTween(
                          end: open ? Nova.accentInk : Nova.tertiary,
                        ),
                        duration: NovaMotion.quick,
                        curve: NovaMotion.standard,
                        builder: (context, color, _) =>
                            Icon(LucideIcons.bell, size: 16, color: color),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AnimatedDefaultTextStyle(
                            duration: NovaMotion.quick,
                            curve: NovaMotion.standard,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: open ? Nova.text : Nova.secondary,
                              decoration: row?['status'] == 'done'
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                            child: Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(height: 2),
                          NovaSwitcher(
                            duration: NovaMotion.quick,
                            style: NovaSwitch.fade,
                            alignment: Alignment.centerLeft,
                            child: KeyedSubtree(
                              key: ValueKey(status),
                              child: Text(
                                status,
                                key: const ValueKey('reminder.card.status'),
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
                    if (open)
                      button(
                        t('改时间', 'Change'),
                        () => _change(row),
                        key: const ValueKey('reminder.card.change'),
                      ),
                    if (open && (row['version'] == 1 || at != null))
                      button(
                        row['version'] == 1
                            ? t('撤销', 'Undo')
                            : t('取消提醒', 'Remove'),
                        () => _undo(row),
                        key: const ValueKey('reminder.card.undo'),
                      ),
                  ],
                ),
              ),
              NovaPresence(
                visible: off || late,
                animateIn: false,
                child: ColoredBox(
                  color: off ? Nova.groundWarm : Nova.inset,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
                    child: Row(
                      children: [
                        Icon(
                          off ? LucideIcons.bellOff : LucideIcons.clock,
                          size: 16,
                          color: off ? Nova.amber : Nova.secondary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            off
                                ? t(
                                    '通知关着，到点不会响',
                                    'Notifications are off; it won’t ring',
                                  )
                                : t('可能晚几分钟', 'May ring a few minutes late'),
                            style: TextStyle(
                              fontSize: 13,
                              color: off ? Nova.amber : Nova.secondary,
                            ),
                          ),
                        ),
                        if (off)
                          button(
                            t('打开通知', 'Turn on'),
                            widget.openSettings,
                            key: const ValueKey('reminder.card.settings'),
                          ),
                        if (!off) const SizedBox(height: 44),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A reminder the chat wrote to the iPhone's Reminders app
/// (`reminders_save` that completed): what was saved and where, with a way
/// to open it there. The Reminders app owns it from then on.
class SystemReminderCard extends StatelessWidget {
  const SystemReminderCard({
    super.key,
    required this.title,
    required this.due,
    required this.language,
    this.openReminders = openRemindersApp,
  });

  final String title, language;

  /// As read back from Reminders; null for a reminder with no time.
  final DateTime? due;
  final Future<void> Function() openReminders;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final due = this.due;
    final status = due == null
        ? t('已加入「提醒事项」', 'Added to Reminders')
        : '${reminderLabel(due, language)} · ${t('提醒事项', 'Reminders')}';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(NovaRadius.panel),
        child: ColoredBox(
          color: Nova.cell,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: Nova.wash,
                    borderRadius: BorderRadius.circular(NovaRadius.control),
                  ),
                  child: Icon(
                    LucideIcons.bell,
                    size: 16,
                    color: Nova.accentInk,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Nova.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        status,
                        key: const ValueKey('system_reminder.card.status'),
                        style: TextStyle(fontSize: 13, color: Nova.secondary),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  key: const ValueKey('system_reminder.card.open'),
                  onPressed: () => unawaited(openReminders()),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    foregroundColor: Nova.accentInk,
                  ),
                  child: Text(
                    t('打开', 'Open'),
                    style: const TextStyle(fontSize: 14),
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

/// Opens the Reminders app.
Future<void> openRemindersApp() async {
  try {
    await launchUrl(
      Uri.parse('x-apple-reminderkit://'),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {}
}
