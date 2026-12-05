import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/agent_workspace.dart' show AgentWorkspace;
import '../ui/components.dart';
import '../ui/nova_notice.dart';
import '../ui/profile/pending_forget.dart';
import '../ui/theme.dart';
import 'local_memory_store.dart';

/// Opens the list of what the assistant remembers. Returns once a forget
/// still inside its undo window is written too, so a count read right after
/// is already right.
Future<void> openMemoryPage(
  BuildContext context, {
  required LocalMemoryStore store,
  required String language,
  String assistantName = 'Nova',
}) async {
  // Created here so the forget is written before this returns: the page is
  // disposed only after its exit animation, well after the caller has gone
  // on. The page disposes it then.
  final pending = PendingForget();
  try {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MemoryPage(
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
    this.assistantName = 'Nova',
    this.pending,
  });
  final LocalMemoryStore store;
  final String language;
  final String assistantName;

  /// The forget waiting out its undo window, when whoever opened the page
  /// writes it on leaving; otherwise the page keeps its own. Either way the
  /// page disposes it.
  final PendingForget? pending;

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage> {
  late final _pending = widget.pending ?? PendingForget();

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _pending.onError = (_) => _notice(
      t('没能忘掉，再试一次？', 'Couldn’t forget that. Try again?'),
      tone: NovaNoticeTone.error,
    );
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

  List<LocalMemoryEntry> get _entries => [
    for (final entry in widget.store.active.reversed)
      if (!_pending.hidden.contains(entry.id)) entry,
  ];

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

  String _failure(Object error) => switch (error) {
    LocalMemoryFailure(code: 'memory_full') => t(
      '记忆已经满了，先忘掉几条再加。',
      'Memory is full. Forget a few first.',
    ),
    _ => t('没能保存，再试一次？', 'Couldn’t save that. Try again?'),
  };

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
      _notice(_failure(error), tone: NovaNoticeTone.error);
    }
    _changed();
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
      _notice(_failure(error), tone: NovaNoticeTone.error);
    }
    _changed();
  }

  void _forget(LocalMemoryEntry entry) {
    _pending.forget(entry.id, () => widget.store.forget(entry.id));
    final short = entry.text.runes.length > 18
        ? '${String.fromCharCodes(entry.text.runes.take(18))}…'
        : entry.text;
    _notice(
      t('已忘掉「$short」', 'Forgot “$short”'),
      actionLabel: t('撤销', 'Undo'),
      onAction: () => _pending.undo(entry.id),
    );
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
      _notice(
        t('没能导出，再试一次？', 'Couldn’t export. Try again?'),
        tone: NovaNoticeTone.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final available = widget.store.available;
    return Scaffold(
      backgroundColor: Nova.page,
      appBar: AppBar(
        title: Text(t('记忆', 'Memory')),
        actions: [
          IconButton(
            key: const ValueKey('memory.add'),
            tooltip: t('记住一件事', 'Remember something'),
            icon: const Icon(LucideIcons.plus),
            onPressed: available ? _add : null,
          ),
          PopupMenuButton<void>(
            key: const ValueKey('memory.more'),
            tooltip: t('更多', 'More'),
            icon: const Icon(LucideIcons.ellipsis),
            enabled: entries.isNotEmpty,
            itemBuilder: (_) => [
              PopupMenuItem(
                onTap: () => unawaited(_export()),
                child: Text(t('导出为 Markdown', 'Export as Markdown')),
              ),
            ],
          ),
        ],
      ),
      body: !available
          ? EmptyNote(
              t('记忆暂时打不开。', 'Memory can’t be opened right now.'),
              icon: LucideIcons.brain,
            )
          : entries.isEmpty
          ? EmptyNote(
              t(
                '还没记住什么。聊天时说「记住……」，或者点右上角的 + 自己加一条。',
                'Nothing yet. Say “remember…” in a chat, or tap + to add one.',
              ),
              icon: LucideIcons.brain,
            )
          : ListView(
              padding: EdgeInsets.only(
                top: 4,
                bottom: 24 + MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                  child: Text(
                    t(
                      '${widget.assistantName} 记得的 ${entries.length} 件事，聊天时会参考。',
                      '${entries.length == 1 ? '1 thing' : '${entries.length} things'} ${widget.assistantName} remembers and uses in chats.',
                    ),
                    style: TextStyle(color: Nova.secondary, fontSize: 14),
                  ),
                ),
                NovaSection(
                  footer: t(
                    '点一条可以改，左滑忘掉。',
                    'Tap to edit. Swipe left to forget.',
                  ),
                  children: [for (final entry in entries) _row(entry)],
                ),
              ],
            ),
    );
  }

  Widget _row(LocalMemoryEntry entry) => Dismissible(
    key: ValueKey('memory.${entry.id}'),
    direction: DismissDirection.endToStart,
    background: Container(
      color: Nova.red,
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
        CustomSemanticsAction(label: t('忘掉', 'Forget')): () => _forget(entry),
      },
      child: NovaTile(
        title: entry.text,
        subtitle: Text(
          [
            entry.kind == 'preference'
                ? t('偏好', 'Preference')
                : t('事实', 'Fact'),
            _date(entry.createdAt),
          ].join(' · '),
          style: TextStyle(color: Nova.tertiary, fontSize: 13),
        ),
        onTap: () => unawaited(_edit(entry)),
      ),
    ),
  );

  String _date(DateTime at) {
    final local = at.toLocal();
    final now = DateTime.now();
    if (widget.language == 'zh') {
      return local.year == now.year
          ? '${local.month}月${local.day}日'
          : '${local.year}年${local.month}月${local.day}日';
    }
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }
}

/// [entries] as a Markdown document, grouped into preferences and facts.
String memoryMarkdown(
  List<LocalMemoryEntry> entries, {
  required String language,
  String assistantName = 'Nova',
}) {
  final zh = language == 'zh';
  final out = StringBuffer(
    zh ? '# $assistantName 的记忆\n' : '# What $assistantName remembers\n',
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
