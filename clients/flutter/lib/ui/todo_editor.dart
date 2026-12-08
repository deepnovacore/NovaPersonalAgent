import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../sync/schedule_reminders.dart' show reminderDelivery, reminderMoment;
import 'components.dart';
import 'reminder_time.dart';
import 'local_dialog.dart';
import 'strings.dart';
import 'theme.dart';

class TodoEditor extends StatefulWidget {
  const TodoEditor({
    super.key,
    required this.row,
    required this.goals,
    required this.tasks,
    this.language = 'en',
  });
  final Map<String, dynamic> row;
  final List<Map<String, dynamic>> goals, tasks;
  final String language;
  @override
  State<TodoEditor> createState() => _TodoEditorState();
}

class _TodoEditorState extends State<TodoEditor> {
  late final title = TextEditingController(
    text: widget.row['title'] as String? ?? '',
  );
  late final note = TextEditingController(
    text: widget.row['note'] as String? ?? '',
  );
  late String? remindAt = widget.row['remind_at'] as String?;
  late String? due = widget.row['due'] as String?,
      goal = widget.goals.any((g) => g['id'] == widget.row['goal_id'])
          ? widget.row['goal_id'] as String?
          : null;
  late final bool Function() _dirty;
  String t(String text) => tr(widget.language, text);
  @override
  void initState() {
    super.initState();
    _dirty = editedSince([title, note], () => (due, goal, remindAt));
    title.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    title.dispose();
    note.dispose();
    super.dispose();
  }

  Future<void> _pickDue() async {
    var picked = DateTime.tryParse(due ?? '') ?? DateTime.now();
    final ok = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => Container(
        height: 300,
        color: Nova.sheet,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  CupertinoButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(
                      t('Done'),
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
                    mode: CupertinoDatePickerMode.date,
                    initialDateTime: picked,
                    minimumYear: 2020,
                    maximumYear: 2100,
                    onDateTimeChanged: (value) => picked = value,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (ok == true && mounted) {
      setState(() => due = picked.toIso8601String().substring(0, 10));
    }
  }

  void _save() => Navigator.pop(context, {
    'title': title.text.trim(),
    'note': note.text.trim(),
    'due': due,
    'goal_id': goal,
    if (remindAt != widget.row['remind_at']) 'remind_at': remindAt,
  });

  Future<void> _pickReminder() async {
    final current = DateTime.tryParse(remindAt ?? '')?.toLocal();
    final picked = await pickReminderTime(
      context,
      initial: current ?? defaultReminderTime(due),
      language: widget.language,
    );
    if (picked == null || !mounted) return;
    setState(() => remindAt = reminderMoment(picked));
    // Setting a reminder is when notifications are needed: asked now.
    if (current == null) unawaited(reminderDelivery());
  }

  Future<void> _pickGoal() async {
    final value = await showNovaActions(
      context,
      language: widget.language,
      title: t('Goal'),
      actions: [
        (value: '', label: t('No goal'), destructive: false),
        for (final g in widget.goals)
          if (g['status'] != 'archived' || g['id'] == goal)
            (
              value: g['id'] as String,
              label: '${g['title']}',
              destructive: false,
            ),
      ],
    );
    if (value != null && mounted) {
      setState(() => goal = value.isEmpty ? null : value);
    }
  }

  @override
  Widget build(BuildContext context) => UnsavedGuard(
    dirty: _dirty,
    language: widget.language,
    child: _editor(context),
  );

  Widget _editor(BuildContext context) {
    final goalTitle = widget.goals
        .where((g) => g['id'] == goal)
        .firstOrNull?['title'];
    final label = dueLabel(due, widget.language);
    final tasks = widget.tasks
        .where((task) => (task['todo_ref'] as Map?)?['id'] == widget.row['id'])
        .toList();
    const plain = InputDecoration(
      filled: false,
      border: InputBorder.none,
      isDense: true,
      counterText: '',
      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 13),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(
              title: t('Todo details'),
              cancel: t('Cancel'),
              done: t('Save'),
              onDone: title.text.trim().isEmpty
                  ? null
                  : () {
                      // Time passed while the sheet was open: pick again
                      // rather than save a reminder that cannot ring.
                      final at = DateTime.tryParse(remindAt ?? '');
                      if (remindAt != widget.row['remind_at'] &&
                          at != null &&
                          !at.isAfter(DateTime.now())) {
                        unawaited(_pickReminder());
                        return;
                      }
                      _save();
                    },
            ),
            const SizedBox(height: 8),
            _group([
              TextField(
                controller: title,
                maxLength: 200,
                style: const TextStyle(fontSize: 17),
                decoration: plain.copyWith(hintText: t('Title')),
              ),
              TextField(
                controller: note,
                maxLength: 4000,
                minLines: 3,
                maxLines: 6,
                style: const TextStyle(fontSize: 15, height: 1.4),
                decoration: plain.copyWith(hintText: t('Notes')),
              ),
            ]),
            _group([
              _row(
                LucideIcons.calendar,
                t('Due date'),
                label?.text ?? t('None'),
                urgent: label?.urgent == true,
                onTap: _pickDue,
                clear: due == null ? null : () => setState(() => due = null),
              ),
              _row(
                LucideIcons.bell,
                t('Reminder'),
                remindAt == null
                    ? t('No reminder')
                    : reminderLabel(DateTime.parse(remindAt!), widget.language),
                onTap: _pickReminder,
                clear: remindAt == null
                    ? null
                    : () => setState(() => remindAt = null),
              ),
              _row(
                LucideIcons.flag,
                t('Goal'),
                goalTitle == null ? t('None') : '$goalTitle',
                onTap: _pickGoal,
              ),
            ]),
            if (tasks.isNotEmpty)
              _group([
                for (final task in tasks)
                  _row(
                    LucideIcons.zap,
                    '${task['goal']}',
                    tr(widget.language, 'phase:${task['phase']}'),
                  ),
              ]),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _group(List<Widget> children) => Container(
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    decoration: BoxDecoration(
      color: Nova.sheetCell,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      children: [
        for (final (i, child) in children.indexed) ...[
          if (i > 0)
            Divider(
              height: 1,
              thickness: .5,
              indent: 16,
              color: Nova.separator,
            ),
          child,
        ],
      ],
    ),
  );

  Widget _row(
    IconData icon,
    String label,
    String value, {
    bool urgent = false,
    VoidCallback? onTap,
    VoidCallback? clear,
  }) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Row(
        children: [
          Icon(icon, size: 20, color: Nova.secondary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16),
            ),
          ),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                color: urgent ? Nova.amber : Nova.secondary,
              ),
            ),
          ),
          if (clear != null)
            // Its own 44pt target, so a tap beside it never opens the picker.
            Semantics(
              button: true,
              label: '${t('Clear')} $label',
              onTap: clear,
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: clear,
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Icon(
                    LucideIcons.circleX,
                    size: 18,
                    color: Nova.tertiary,
                  ),
                ),
              ),
            )
          else if (onTap != null)
            Padding(
              padding: EdgeInsets.only(left: 6),
              child: Icon(
                LucideIcons.chevronRight,
                size: 14,
                color: Nova.tertiary,
              ),
            ),
        ],
      ),
    ),
  );
}
