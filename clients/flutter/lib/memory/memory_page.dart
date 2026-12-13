import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import '../ui/home_header.dart' show novaPageBar, novaPageBody;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/agent_workspace.dart' show AgentWorkspace;
import '../ui/components.dart';
import '../ui/motion.dart';
import '../ui/nova_menu.dart';
import '../ui/nova_notice.dart';
import '../ui/pending_delete.dart';
import '../ui/profile/recency_group.dart';
import '../ui/theme.dart';
import 'local_memory_store.dart';
import '../ui/date_words.dart';
import '../persona/persona.dart' show defaultAssistantName, named;

/// Opens the list of what the assistant remembers. Returns once a forget
/// still inside its undo window is written too, so a count read right after
/// is already right.
Future<void> openMemoryPage(
  BuildContext context, {
  required LocalMemoryStore store,
  required String language,
  String assistantName = defaultAssistantName,
}) async {
  // Created here so the forget is written before this returns: the page is
  // disposed only after its exit animation, well after the caller has gone
  // on. The page disposes it then.
  final pending = PendingDelete();
  try {
    await Navigator.of(context).push(
      novaRoute<void>(
        (_) => MemoryPage(
          store: store,
          language: language,
          assistantName: assistantName,
          pending: pending,
        ),
      ),
    );
  } finally {
    await pending.flush();
  }
}

/// Everything remembered, newest first: tap one to reword it, swipe it away
/// to forget it (with undo), + to write one, and export the lot as Markdown.
class MemoryPage extends StatefulWidget {
  const MemoryPage({
    super.key,
    required this.store,
    required this.language,
    this.assistantName = defaultAssistantName,
    this.pending,
  });
  final LocalMemoryStore store;
  final String language;
  final String assistantName;

  /// The forget waiting out its undo window, when whoever opened the page
  /// writes it on leaving; otherwise the page keeps its own. Either way the
  /// page disposes it.
  final PendingDelete? pending;

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage> {
  late final _pending = widget.pending ?? PendingDelete();

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _pending.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _pending.removeListener(_changed);
    NovaFloatingNotice.dismiss();
    // Handed in or not, it ends with the page; disposing writes what is
    // still pending.
    _pending.dispose();
    super.dispose();
  }

  List<LocalMemoryEntry> get _entries =>
      visibleMemories(widget.store, _pending);

  void _notice(String text) {
    if (!mounted) return;
    NovaFloatingNotice.show(
      context,
      title: text,
      tone: NovaNoticeTone.error,
      duration: _pending.window,
    );
  }

  Future<void> _add() async {
    final text = await editTextSheet(
      context,
      language: widget.language,
      title: t('记住一件事', 'Remember something'),
      hint: t('比如：回复尽量简短', 'For example: keep replies short'),
      lines: 3,
    );
    if (!mounted || text == null || text.trim().isEmpty) return;
    try {
      // A forget still inside its undo window frees its place first: at the
      // limit, adding right after forgetting must not say memory is full.
      await _pending.flush();
      await widget.store.addManual(text);
    } catch (error) {
      _notice(memoryFailureText(error, widget.language));
    }
    _changed();
  }

  Future<void> _export() async {
    try {
      await AgentWorkspace.channel.invokeMethod<void>('shareFile', {
        'name': t('记忆.md', 'memories.md'),
        'bytes': Uint8List.fromList(
          utf8.encode(
            memoryMarkdown(
              _entries,
              language: widget.language,
              assistantName: widget.assistantName,
            ),
          ),
        ),
      });
    } catch (_) {
      _notice(t('没能导出，再试一次？', 'Couldn’t export. Try again?'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final available = widget.store.available;
    return Scaffold(
      backgroundColor: Nova.page,
      appBar: novaPageBar(
        language: widget.language,
        AppBar(
          title: Text(t('记忆', 'Memory')),
          actions: [
            IconButton(
              key: const ValueKey('memory.add'),
              tooltip: t('记住一件事', 'Remember something'),
              icon: const Icon(LucideIcons.plus),
              onPressed: available ? _add : null,
            ),
            Builder(
              builder: (anchor) => IconButton(
                key: const ValueKey('memory.more'),
                tooltip: t('更多', 'More'),
                icon: const Icon(LucideIcons.ellipsis),
                onPressed: entries.isEmpty
                    ? null
                    : () async {
                        final value = await showNovaMenu<String>(
                          anchor,
                          alignEnd: true,
                          keyPrefix: 'memory.more',
                          items: [
                            NovaMenuItem(
                              value: 'export',
                              title: t('导出为 Markdown', 'Export as Markdown'),
                              icon: LucideIcons.fileText,
                            ),
                          ],
                        );
                        if (value == 'export' && mounted) unawaited(_export());
                      },
              ),
            ),
          ],
        ),
      ),
      body: novaPageBody(
        MemoryList(
          store: widget.store,
          pending: _pending,
          language: widget.language,
          assistantName: widget.assistantName,
          onChanged: _changed,
          header: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Text(
              t(
                named(
                  'NearSide 记得的 ${entries.length} 件事，聊天时会参考。',
                  widget.assistantName,
                ),
                '${entries.length == 1 ? '1 thing' : '${entries.length} things'} ${widget.assistantName} remembers and uses in chats.',
              ),
              style: TextStyle(color: Nova.secondary, fontSize: 14),
            ),
          ),
        ),
      ),
    );
  }
}

/// What [store] remembers, newest first, less what waits out its undo
/// window in [pending].
List<LocalMemoryEntry> visibleMemories(
  LocalMemoryStore store,
  PendingDelete pending,
) => [
  for (final entry in store.active.reversed)
    if (!pending.hidden.contains(entry.id)) entry,
];

/// Why a memory could not be written, in a few words.
String memoryFailureText(Object error, String language) {
  final zh = language == 'zh';
  return switch (error) {
    LocalMemoryFailure(code: 'memory_full') =>
      zh ? '记忆已经满了，先忘掉几条再加。' : 'Memory is full. Forget a few first.',
    _ => zh ? '没能保存，再试一次？' : 'Couldn’t save that. Try again?',
  };
}

/// Which memories the chips above the list let through.
enum MemoryFilter { all, fact, preference }

/// The memories themselves, without a page around them (board persona-page
/// ② M1): 全部 / 事实 / 偏好 chips, then one card per memory under
/// 今天 / 近 7 天 / 更早, its kind shown by icon, hue and word. Tap one to
/// reword it, swipe it away to forget it with undo. Shared by [MemoryPage]
/// and the assistant's own page.
///
/// [pending] belongs to whoever shows the list, which writes and disposes it.
class MemoryList extends StatefulWidget {
  const MemoryList({
    super.key,
    required this.store,
    required this.pending,
    required this.language,
    this.assistantName = defaultAssistantName,
    this.header,
    this.trailing,
    this.emptyText,
    this.onChanged,
    this.padding,
  });
  final LocalMemoryStore store;
  final PendingDelete pending;
  final String language, assistantName;

  /// Above the first group, while there is something to show.
  final Widget? header;

  /// At the end of the chip row (「管理全部」).
  final Widget? trailing;

  /// What an empty list says; by default how to add one with +.
  final String? emptyText;

  /// After an edit, so whoever counts the memories counts again.
  final VoidCallback? onChanged;
  final EdgeInsetsGeometry? padding;

  @override
  State<MemoryList> createState() => _MemoryListState();
}

class _MemoryListState extends State<MemoryList> {
  PendingDelete get _pending => widget.pending;
  var _filter = MemoryFilter.all;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _attach(widget.pending);
  }

  @override
  void didUpdateWidget(MemoryList old) {
    super.didUpdateWidget(old);
    if (old.pending != widget.pending) {
      old.pending.removeListener(_changed);
      _attach(widget.pending);
    }
  }

  void _attach(PendingDelete pending) {
    pending.onError = (_) => _notice(
      t('没能忘掉，再试一次？', 'Couldn’t forget that. Try again?'),
      tone: NovaNoticeTone.error,
    );
    pending.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _pending.removeListener(_changed);
    super.dispose();
  }

  void _notice(
    String text, {
    NovaNoticeTone tone = NovaNoticeTone.info,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    if (!mounted) return;
    NovaFloatingNotice.show(
      context,
      title: text,
      tone: tone,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: _pending.window,
    );
  }

  Future<void> _edit(LocalMemoryEntry entry) async {
    final text = await editTextSheet(
      context,
      language: widget.language,
      title: t('编辑记忆', 'Edit memory'),
      value: entry.text,
      lines: 3,
    );
    if (!mounted || text == null) return;
    // Clearing the words is forgetting it, with the same undo.
    if (text.trim().isEmpty) return _forget(entry);
    try {
      await _pending.flush();
      await widget.store.update(entry.id, text);
    } catch (error) {
      _notice(
        memoryFailureText(error, widget.language),
        tone: NovaNoticeTone.error,
      );
    }
    _changed();
    widget.onChanged?.call();
  }

  void _forget(LocalMemoryEntry entry) {
    _pending.delete(entry.id, () => widget.store.forget(entry.id));
    final short = entry.text.runes.length > 18
        ? '${String.fromCharCodes(entry.text.runes.take(18))}…'
        : entry.text;
    _notice(
      t('已忘掉「$short」', 'Forgot “$short”'),
      actionLabel: t('撤销', 'Undo'),
      onAction: () => _pending.undo(entry.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.store.available) {
      return EmptyNote(
        t('记忆暂时打不开。', 'Memory can’t be opened right now.'),
        icon: LucideIcons.brain,
      );
    }
    final entries = visibleMemories(widget.store, _pending);
    if (entries.isEmpty) {
      final empty = EmptyNote(
        widget.emptyText ??
            t(
              '还没记住什么。聊天时说「记住……」，或者点右上角的 + 自己加一条。',
              'Nothing yet. Say “remember…” in a chat, or tap + to add one.',
            ),
        icon: LucideIcons.brain,
      );
      final trailing = widget.trailing;
      if (trailing == null) return empty;
      // The way to add one by hand stays reachable with nothing to list.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 6),
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: trailing,
            ),
          ),
          Expanded(child: empty),
        ],
      );
    }
    final facts = entries.where((e) => e.kind != 'preference').length;
    final shown = [
      for (final entry in entries)
        if (switch (_filter) {
          MemoryFilter.all => true,
          MemoryFilter.fact => entry.kind != 'preference',
          MemoryFilter.preference => entry.kind == 'preference',
        })
          entry,
    ];
    final groups = groupByRecency(shown, (e) => e.createdAt);
    return ListView(
      padding:
          widget.padding ??
          EdgeInsets.only(
            top: 4,
            bottom: 24 + MediaQuery.paddingOf(context).bottom,
          ),
      children: [
        ?widget.header,
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 6),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (filter, label, n) in [
                        (MemoryFilter.all, t('全部', 'All'), entries.length),
                        (MemoryFilter.fact, t('事实', 'Facts'), facts),
                        (
                          MemoryFilter.preference,
                          t('偏好', 'Preferences'),
                          entries.length - facts,
                        ),
                      ]) ...[
                        if (filter != MemoryFilter.all)
                          const SizedBox(width: 8),
                        _chip(filter, label, n),
                      ],
                    ],
                  ),
                ),
              ),
              if (widget.trailing case final trailing?)
                // At most 40% of the row, so large text wraps it instead
                // of pushing past the edge.
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * .4,
                  ),
                  child: trailing,
                ),
            ],
          ),
        ),
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
            child: Text(
              _filter == MemoryFilter.fact
                  ? t('还没有记下事实。', 'No facts yet.')
                  : t('还没有记下偏好。', 'No preferences yet.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: Nova.tertiary, fontSize: 14),
            ),
          ),
        for (final (group, rows) in groups) ...[
          Padding(
            key: ValueKey('memory.group.${group.name}'),
            padding: const EdgeInsetsDirectional.fromSTEB(20, 14, 20, 8),
            child: Semantics(
              header: true,
              child: Text(
                recencyGroupLabel(group, widget.language),
                style: TextStyle(
                  color: Nova.secondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          for (final entry in rows) _row(entry),
        ],
        if (shown.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text(
              t('点一条可以改，左滑忘掉。', 'Tap to edit. Swipe left to forget.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: Nova.tertiary, fontSize: 12),
            ),
          ),
      ],
    );
  }

  /// One filter: selected is solid ink, so it never competes with the
  /// kinds' own hues. 44 pt to tap around the 32 pt chip.
  Widget _chip(MemoryFilter filter, String label, int count) {
    final selected = filter == _filter;
    return Semantics(
      key: ValueKey('memory.filter.${filter.name}'),
      button: true,
      selected: selected,
      label: '$label $count',
      // Its own tap: the gesture below is hidden from assistive tech.
      onTap: () => setState(() => _filter = filter),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _filter = filter),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            child: AnimatedContainer(
              // A colour change only, so it stays under Reduce Motion.
              duration: NovaMotion.press,
              curve: NovaMotion.standard,
              constraints: const BoxConstraints(minHeight: 32),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
              decoration: BoxDecoration(
                color: selected ? Nova.text : Nova.cell,
                borderRadius: BorderRadius.circular(999),
              ),
              alignment: Alignment.center,
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: '$label '),
                    TextSpan(
                      text: '$count',
                      style: TextStyle(
                        color: selected
                            ? Nova.page.withValues(alpha: .7)
                            : Nova.tertiary,
                        fontSize: 13,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                style: TextStyle(
                  color: selected ? Nova.page : Nova.secondary,
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(LocalMemoryEntry entry) {
    final preference = entry.kind == 'preference';
    final hue = preference ? Nova.voice : NovaHue.outside;
    final kind = preference ? t('偏好', 'Preference') : t('事实', 'Fact');
    final radius = BorderRadius.circular(18);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Dismissible(
        key: ValueKey('memory.${entry.id}'),
        direction: DismissDirection.endToStart,
        background: Container(
          decoration: BoxDecoration(color: Nova.red, borderRadius: radius),
          alignment: AlignmentDirectional.centerEnd,
          padding: const EdgeInsetsDirectional.only(end: 20),
          child: Text(
            t('忘掉', 'Forget'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        onDismissed: (_) => _forget(entry),
        child: Semantics(
          customSemanticsActions: {
            CustomSemanticsAction(label: t('忘掉', 'Forget')): () =>
                _forget(entry),
          },
          child: DecoratedBox(
            decoration: novaSurface(
              context,
              level: NovaLevel.resting,
              radius: radius,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: radius,
                onTap: () => unawaited(_edit(entry)),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: hue.withValues(alpha: Nova.dark ? .18 : .12),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Icon(
                            preference
                                ? LucideIcons.heart
                                : LucideIcons.bookmark,
                            size: 17,
                            color: hue,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.text,
                              style: TextStyle(
                                color: Nova.text,
                                fontSize: 15,
                                height: 1.5,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: kind,
                                    style: TextStyle(
                                      color: hue,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  TextSpan(
                                    text: ' · ${_date(entry.createdAt)}',
                                  ),
                                ],
                              ),
                              style: TextStyle(
                                color: Nova.tertiary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _date(DateTime at) {
    final local = at.toLocal();
    final now = DateTime.now();
    if (widget.language == 'zh') {
      return dayLabel(local, 'zh', year: local.year != now.year);
    }
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }
}

/// [entries] as a Markdown document, grouped into preferences and facts.
String memoryMarkdown(
  List<LocalMemoryEntry> entries, {
  required String language,
  String assistantName = defaultAssistantName,
}) {
  final zh = language == 'zh';
  final out = StringBuffer(
    zh
        ? named('# NearSide 的记忆\n', assistantName)
        : '# What $assistantName remembers\n',
  );
  for (final (kind, zhTitle, enTitle) in const [
    ('preference', '偏好', 'Preferences'),
    ('fact', '事实', 'Facts'),
  ]) {
    final group = entries.where((e) => e.kind == kind).toList();
    if (group.isEmpty) continue;
    out.write('\n## ${zh ? zhTitle : enTitle}\n\n');
    for (final entry in group) {
      out.write('- ${entry.text.replaceAll('\n', ' ')}\n');
    }
  }
  return out.toString();
}
