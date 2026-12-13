import 'motion.dart';
import 'package:flutter/material.dart';
import 'home_header.dart' show novaPageBar, novaPageBody;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../personal/local_diary.dart';
import 'appear_once.dart';
import 'nova_menu.dart';
import 'nova_progress_line.dart';
import 'theme.dart';
import 'pending_delete.dart';
import 'profile/recency_group.dart';
import '../persona/persona.dart' show defaultAssistantName, named;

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
  String assistantName = defaultAssistantName,
}) {
  final zh = language == 'zh';
  if (!enabled) {
    return zh
        ? '每日日记已关闭，可在「设置」中开启。'
        : 'The daily diary is off. Turn it on in Settings.';
  }
  return switch (state) {
    'no_model' =>
      zh
          ? named('配置对话模型后，NearSide 将开始生成日记', assistantName)
          : 'Once a chat model is set up, $assistantName starts the diary',
    'timeout' || 'model_unavailable' =>
      zh
          ? '生成日记时无法连接模型，稍后重试。'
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
          ? '暂无日记。有对话记录的日期将在次日生成日记。'
          : 'No diary yet. Days with conversations get an entry the next day.',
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
    this.assistantName = defaultAssistantName,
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
  Widget build(BuildContext context) => DecoratedBox(
    // Its own ground, so the page beneath never shows through as it slides in.
    decoration: novaBackground,
    child: Scaffold(
      backgroundColor: Colors.transparent,
      appBar: novaPageBar(
        language: language,
        AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          title: Text(
            t(named('NearSide 的日记', assistantName), '$assistantName’s diary'),
          ),
        ),
      ),
      body: novaPageBody(
        DiaryList(
          changes: changes,
          entries: entries,
          emptyText: emptyText,
          onDelete: onDelete,
          language: language,
          assistantName: assistantName,
          writing: writing,
          avatar: avatar,
        ),
      ),
    ),
  );
}

/// The diary days themselves, without a page around them: grouped under
/// 今天 / 近 7 天 / 更早, the newest finished day open and the rest folded.
/// Shared by [DiaryPage] and the assistant's own page.
class DiaryList extends StatelessWidget {
  const DiaryList({
    super.key,
    required this.changes,
    required this.entries,
    required this.emptyText,
    this.onDelete,
    this.language = 'zh',
    this.assistantName = defaultAssistantName,
    this.writing,
    this.avatar,
    this.padding,
  });

  /// [LocalDiary] as the list shows it: an entry shown but not yet saved is
  /// still being written.
  factory DiaryList.local(
    LocalDiary diary, {
    Key? key,
    String language = 'zh',
    String assistantName = defaultAssistantName,
    Widget? avatar,
    EdgeInsetsGeometry? padding,
  }) => DiaryList(
    key: key,
    changes: diary,
    language: language,
    assistantName: assistantName,
    entries: () => diary.entries,
    writing: (entry) =>
        !diary.writtenEntries.any((written) => written.id == entry.id),
    avatar: avatar,
    emptyText: () => diaryEmptyText(
      diary.state,
      language,
      enabled: diary.enabled,
      assistantName: assistantName,
    ),
    onDelete: diary.delete,
    padding: padding,
  );

  final Listenable changes;
  final bool Function(DiaryEntry entry)? writing;
  final Widget? avatar;
  final String assistantName;
  final List<DiaryEntry> Function() entries;
  final String Function() emptyText;
  final Future<void> Function(String id)? onDelete;
  final String language;
  final EdgeInsetsGeometry? padding;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  /// A short line stays on one line, shrinking for a long name; a long
  /// explanation wraps.
  Widget _empty(String text) {
    final style = TextStyle(color: Nova.secondary, fontSize: 15, height: 1.6);
    if (text.length > 50) {
      return Text(text, textAlign: TextAlign.center, style: style);
    }
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(text, maxLines: 1, softWrap: false, style: style),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([changes, diaryDeletes]),
    builder: (context, _) {
      final rows = [
        for (final entry in entries())
          if (!diaryDeletes.isHidden(_deleteKey(entry))) entry,
      ];
      bool isWriting(DiaryEntry entry) => writing?.call(entry) ?? false;
      final live = rows.any(isWriting);
      // The newest finished day stays open; older days fold to a line.
      final newest = rows.where((entry) => !isWriting(entry)).firstOrNull;
      final groups = groupByRecency(rows, (e) => DateTime.tryParse(e.day));
      return NovaAppearScope(
        ids: [
          for (final entry in rows)
            for (final (index, _) in _paragraphs(entry).indexed)
              '${entry.id}:$index',
        ],
        live: live,
        child: ListView(
          padding:
              padding ??
              EdgeInsets.fromLTRB(
                18,
                0,
                18,
                28 + MediaQuery.paddingOf(context).bottom,
              ),
          children: [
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
                    _empty(emptyText()),
                  ],
                ),
              ),
            for (final (group, days) in groups) ...[
              RecencyHeading(group, language: language),
              for (final entry in days)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _DiaryDay(
                    key: ValueKey('diary:${entry.id}'),
                    entry: entry,
                    page: this,
                    writing: isWriting(entry),
                    openByDefault: isWriting(entry) || entry == newest,
                  ),
                ),
            ],
          ],
        ),
      );
    },
  );

  static List<String> _paragraphs(DiaryEntry entry) => [
    for (final paragraph in entry.text.split('\n\n'))
      if (paragraph.trim().isNotEmpty) paragraph.trim(),
  ];

  /// Day ids repeat across Spaces: the key names whose diary it is.
  String _deleteKey(DiaryEntry entry) =>
      '${identityHashCode(changes)}:${entry.id}';

  /// Gone from the list at once, written after the undo window.
  void _delete(BuildContext context, DiaryEntry entry) {
    final delete = onDelete!;
    final date = DateTime.tryParse(entry.day);
    diaryDeletes.deleteWithUndo(
      context,
      key: _deleteKey(entry),
      commit: () => delete(entry.id),
      title: date == null
          ? t('已删除这篇日记', 'Deleted this entry')
          : t(
              '已删除 ${date.month}月${date.day}日的日记',
              'Deleted the ${_monthName(date.month)} ${date.day} entry',
            ),
      language: language,
    );
  }
}

String _monthName(int month) => const [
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
][month - 1];

/// Diary days deleted and still inside their undo window, shared by every
/// list that shows them.
final diaryDeletes = PendingDelete();

/// The colour a day's mood lends its date, the one place it shows. No
/// mood is plain text.
Color diaryMoodInk(DiaryMood? mood) => switch (mood) {
  DiaryMood.bright => Nova.amber,
  DiaryMood.warm => Nova.voice,
  DiaryMood.calm => Nova.accent,
  DiaryMood.low => Nova.tertiary,
  null => Nova.text,
};

/// One day. Being written it is lifted; finished and open it rests; folded
/// it settles to one line. The day's mood colours only its date. A tap on a
/// folded day opens it.
class _DiaryDay extends StatefulWidget {
  const _DiaryDay({
    super.key,
    required this.entry,
    required this.page,
    required this.writing,
    required this.openByDefault,
  });
  final DiaryEntry entry;
  final DiaryList page;
  final bool writing, openByDefault;

  @override
  State<_DiaryDay> createState() => _DiaryDayState();
}

class _DiaryDayState extends State<_DiaryDay> {
  /// The reader's own choice, kept over the default once made.
  bool? opened;

  String t(String zh, String en) => widget.page.t(zh, en);

  ({String day, String month, String weekday}) _date() {
    final date = DateTime.tryParse(widget.entry.day);
    if (date == null) return (day: widget.entry.day, month: '', weekday: '');
    final zh = widget.page.language == 'zh';
    const zhWeek = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    const enWeek = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const enMonth = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return (
      day: '${date.day}',
      month: zh ? '${date.month}月' : enMonth[date.month - 1],
      weekday: (zh ? zhWeek : enWeek)[date.weekday - 1],
    );
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final open = widget.writing || (opened ?? widget.openByDefault);
    final ink = diaryMoodInk(entry.mood);
    final date = _date();
    final animate = !MediaQuery.disableAnimationsOf(context);
    final paragraphs = DiaryList._paragraphs(entry);
    final Widget body;
    if (!open) {
      body = Semantics(
        button: true,
        expanded: false,
        label: diaryDate(entry.day, widget.page.language),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() => opened = true),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  SizedBox(
                    width: 32,
                    child: Text(
                      date.day,
                      style: TextStyle(
                        color: ink,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  Text(
                    date.weekday,
                    style: TextStyle(color: Nova.tertiary, fontSize: 13),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      paragraphs.firstOrNull ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Nova.secondary, fontSize: 14),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } else {
      body = Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  date.day,
                  style: TextStyle(
                    color: widget.writing ? Nova.text : ink,
                    fontSize: 44,
                    height: .95,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -1.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          date.month,
                          style: TextStyle(
                            color: Nova.text,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          date.weekday,
                          style: TextStyle(color: Nova.tertiary, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ),
                if (widget.page.onDelete != null && !widget.writing)
                  Builder(
                    builder: (anchor) => IconButton(
                      tooltip: t('更多', 'More'),
                      icon: Icon(
                        LucideIcons.ellipsis,
                        size: 18,
                        color: Nova.tertiary,
                      ),
                      onPressed: () async {
                        final value = await showNovaMenu<String>(
                          anchor,
                          alignEnd: true,
                          keyPrefix: 'diary.more',
                          items: [
                            NovaMenuItem(
                              value: 'delete',
                              title: t('删除日记', 'Delete entry'),
                              icon: LucideIcons.trash2,
                              destructive: true,
                            ),
                          ],
                        );
                        if (value == 'delete' && context.mounted) {
                          widget.page._delete(context, entry);
                        }
                      },
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            for (final (index, paragraph) in paragraphs.indexed)
              Padding(
                padding: EdgeInsets.only(top: index == 0 ? 0 : 12),
                child: NovaAppear(
                  id: '${entry.id}:$index',
                  child: SelectableText(
                    paragraph,
                    style: TextStyle(
                      color: Nova.text,
                      fontSize: 16,
                      height: 1.75,
                    ),
                  ),
                ),
              ),
            if (widget.writing)
              Padding(
                padding: EdgeInsets.only(top: paragraphs.isEmpty ? 0 : 12),
                child: NovaSaying(
                  t('正在生成…', 'Writing…'),
                  key: ValueKey('diary-writing:${entry.id}'),
                  avatar: widget.page.avatar,
                ),
              ),
          ],
        ),
      );
    }
    return AnimatedContainer(
      duration: animate ? NovaMotion.base : Duration.zero,
      curve: NovaMotion.enter,
      decoration: novaSurface(
        context,
        level: widget.writing
            ? NovaLevel.lifted
            : open
            ? NovaLevel.resting
            : NovaLevel.settled,
        tint: widget.writing ? Nova.accent : null,
      ),
      child: Material(type: MaterialType.transparency, child: body),
    );
  }
}
