import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../personal/local_diary.dart';
import 'appear_once.dart';
import 'local_dialog.dart';
import 'nova_progress_line.dart';
import 'theme.dart';

export '../personal/local_diary.dart' show DiaryEntry;

/// A diary day as the user would say it.
String diaryDate(String day, String language) {
  final date = DateTime.tryParse(day);
  if (date == null) return day;
  if (language == 'zh') {
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    return '${date.month}月${date.day}日 周${weekdays[date.weekday - 1]}';
  }
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${weekdays[date.weekday - 1]}, ${months[date.month - 1]} ${date.day}';
}

/// Why there is no diary yet, from a content-free state.
String diaryEmptyText(
  String? state,
  String language, {
  bool enabled = true,
  String assistantName = 'Nova',
}) {
  final zh = language == 'zh';
  if (!enabled) {
    return zh
        ? '每日日记已关闭，可以在设置里打开。'
        : 'The daily diary is off. Turn it on in Settings.';
  }
  return switch (state) {
    'no_model' =>
      zh
          ? '还没有配置对话模型，配置好之后 $assistantName 就会开始写日记。'
          : 'Set up a chat model and $assistantName will start its diary.',
    'timeout' || 'model_unavailable' =>
      zh
          ? '写日记时没连上模型，稍后会再试。'
          : 'The model was unreachable. $assistantName will try again later.',
    'store_failed' =>
      zh
          ? '日记写好了但没能保存，稍后会再试。'
          : 'The entry could not be saved. $assistantName will try again later.',
    'invalid_output' || 'fact_mismatch' =>
      zh
          ? '写出的日记和记录对不上，已丢弃，稍后会再试。'
          : 'The draft did not match the records and was discarded. $assistantName will try again later.',
    _ =>
      zh
          ? '还没有日记。聊过天之后，$assistantName 会在第二天写下那一天。'
          : 'No diary yet. After you chat, $assistantName writes about that day the next day.',
  };
}

/// The assistant's diary, one entry per day.
class DiaryPage extends StatelessWidget {
  const DiaryPage({
    super.key,
    required this.changes,
    required this.entries,
    required this.emptyText,
    this.onDelete,
    this.language = 'zh',
    this.assistantName = 'Nova',
    this.writing,
    this.avatar,
  });
  final Listenable changes;

  /// Whether an entry is still being written: its paragraphs show as they
  /// arrive. Null where nothing is written on this device.
  final bool Function(DiaryEntry entry)? writing;

  /// The pet portrait beside the writing line.
  final Widget? avatar;
  final String assistantName;
  final List<DiaryEntry> Function() entries;
  final String Function() emptyText;

  /// Null where the entries belong to a paired computer.
  final Future<void> Function(String id)? onDelete;
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Nova.page,
    appBar: AppBar(
      title: Text(t('$assistantName 的日记', '$assistantName’s diary')),
    ),
    body: ListenableBuilder(
      listenable: changes,
      builder: (context, _) {
        final rows = entries();
        final live = rows.any((entry) => writing?.call(entry) ?? false);
        return NovaAppearScope(
          ids: [
            for (final entry in rows)
              for (final (index, _) in _paragraphs(entry).indexed)
                '${entry.id}:$index',
          ],
          live: live,
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              20,
              8,
              20,
              28 + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              Text(
                t(
                  '由 $assistantName 整理，可能不完整；只给你看，不会作为新的事实输入模型。',
                  'Written by $assistantName and may be incomplete. For your eyes only; it never becomes model memory.',
                ),
                style: TextStyle(
                  color: Nova.tertiary,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
              if (rows.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 80),
                  child: Column(
                    children: [
                      Icon(
                        LucideIcons.notebookPen,
                        size: 30,
                        color: Nova.tertiary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        emptyText(),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Nova.secondary,
                          fontSize: 15,
                          height: 1.6,
                        ),
                      ),
                    ],
                  ),
                ),
              for (final (index, entry) in rows.indexed) ...[
                if (index > 0) Divider(color: Nova.separator, height: 1),
                _entry(context, entry),
              ],
            ],
          ),
        );
      },
    ),
  );

  static List<String> _paragraphs(DiaryEntry entry) => [
    for (final paragraph in entry.text.split('\n\n'))
      if (paragraph.trim().isNotEmpty) paragraph.trim(),
  ];

  Widget _entry(BuildContext context, DiaryEntry entry) => Padding(
    key: ValueKey('diary:${entry.id}'),
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                diaryDate(entry.day, language),
                style: NovaText.heading,
              ),
            ),
            if (onDelete != null && !(writing?.call(entry) ?? false))
              IconButton(
                tooltip: t('删除日记', 'Delete entry'),
                icon: Icon(LucideIcons.trash2, size: 18, color: Nova.tertiary),
                onPressed: () => _delete(context, entry),
              ),
          ],
        ),
        const SizedBox(height: 6),
        for (final (index, paragraph) in _paragraphs(entry).indexed)
          Padding(
            padding: EdgeInsets.only(top: index == 0 ? 0 : 12),
            child: NovaAppear(
              id: '${entry.id}:$index',
              child: SelectableText(
                paragraph,
                style: TextStyle(color: Nova.text, fontSize: 16, height: 1.75),
              ),
            ),
          ),
        if (writing?.call(entry) ?? false)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: NovaSaying(
              t('还在写这一天…', 'Still writing about this day…'),
              key: ValueKey('diary-writing:${entry.id}'),
              avatar: avatar,
            ),
          ),
      ],
    ),
  );

  Future<void> _delete(BuildContext context, DiaryEntry entry) async {
    final confirmed = await showLocalDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('删除这篇日记？', 'Delete this entry?')),
        content: Text(
          t(
            '删除后无法恢复，$assistantName 也不会重写这一天。',
            'This cannot be undone, and $assistantName will not write about this day again.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(t('取消', 'Cancel')),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Nova.red),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t('删除', 'Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await onDelete!(entry.id);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(t('删除失败，请重试', 'Could not delete. Please retry.')),
          ),
        );
      }
    }
  }
}
