import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../appear_once.dart';
import '../components.dart';
import '../nova_notice.dart';
import '../theme.dart';
import 'pending_forget.dart';
import 'photo_bubbles.dart';
import 'profile_detail_sheet.dart';
import 'profile_export.dart';
import 'profile_view.dart';
import '../../photos/photo_index.dart' show PhotoCount;
import '../../persona/user_name.dart' show aboutUserTitle;
import '../motion.dart';

/// 「关于你」: what Nova knows about the user, in one layout for both modes.
///
/// Every tappable part opens the same detail sheet. Forgetting takes effect
/// at once with an undo window; nothing asks for confirmation. Status shows
/// only when the user has to act.
class ProfilePage extends StatefulWidget {
  const ProfilePage({
    super.key,
    required this.view,
    this.language = 'zh',
    this.assistantName = 'Nova',
    this.avatar,
    this.sourcesFor,
    this.onForget,
    this.onEditAbout,
    this.onAction,
    this.onChat,
    this.onSources,
    this.seenScope,
    this.now,
    this.forgotten = const [],
    this.onRestore,
    this.progress,
    this.photoProgress,
    this.onOpenPhotos,
  });

  /// Nova's line while it tags photos, apart from [progress]: that one's
  /// pause button is the profile's.
  final Widget? photoProgress;

  /// Opens the system Photos app.
  final VoidCallback? onOpenPhotos;

  final ProfileView view;

  /// Nova's progress line, shown above everything while it organizes.
  final Widget? progress;
  final String language;
  final String assistantName;

  /// The pet portrait shown in the hero and the empty state.
  final Widget? avatar;

  /// Readable source lines of an item; null where sources cannot be read.
  final List<ProfileSourceRow> Function(ProfileItem item)? sourcesFor;

  /// Writes a forget for good; called once the undo window has passed.
  final Future<void> Function(ProfileItem item)? onForget;

  /// Saves the user's own introduction ('' clears it).
  final Future<void> Function(String text)? onEditAbout;
  final void Function(ProfileAction action)? onAction;

  /// Empty state: start a conversation so Nova can get to know the user.
  final VoidCallback? onChat;

  /// The data sources Nova reads (connectors).
  final VoidCallback? onSources;

  /// Keeps the "new" marks per profile; null marks nothing new.
  final String? seenScope;
  final DateTime Function()? now;

  /// What the user asked Nova to forget, newest first, for bringing back.
  final List<({String section, String name})> forgotten;

  /// Lets one forgotten item show again; null hides the list.
  final Future<void> Function(String section, String name)? onRestore;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  late final _pending = PendingForget(
    onError: (_) => _toast(_failedText, tone: NovaNoticeTone.error),
  );
  int? _seenBefore;
  bool _visited = false;

  /// The open photo days sheet, closed as soon as the photos are hidden
  /// (access revoked, or the selection changed and is not checked yet).
  BuildContext? _photoSheet;
  PhotoCount? _photoSheetCount;
  bool _photoSheetPlace = false;

  /// Whether the page still shows [shown] exactly as it was when its sheet
  /// was asked for: same kind (label or place), name, count and days.
  bool _stillShown(PhotoCount shown, {required bool place}) {
    final photos = widget.view.photos;
    if (photos == null || !photos.hasContent) return false;
    return (place ? photos.places : photos.labels).any(
      (c) =>
          c.name == shown.name &&
          c.count == shown.count &&
          listEquals(c.days, shown.days),
    );
  }

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  String get _failedText => t('没能忘掉，再试一次？', 'Couldn’t forget that. Try again?');

  @override
  void initState() {
    super.initState();
    _pending.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(ProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sheet = _photoSheet, shown = _photoSheetCount;
    if (sheet == null || !sheet.mounted || shown == null) return;
    // The sheet shows the label or place as it was when opened; any change
    // to it (photos deselected, access revoked) closes it rather than keep
    // stale days and counts on screen.
    if (!_stillShown(shown, place: _photoSheetPlace)) {
      _photoSheet = null;
      _photoSheetCount = null;
      Navigator.of(sheet).pop();
    }
  }

  @override
  void dispose() {
    _pending.removeListener(_changed);
    NovaFloatingNotice.dismiss();
    _pending.dispose();
    super.dispose();
  }

  /// Items added since the previous visit carry a "new" mark; the first
  /// visit marks nothing. Shares the visit time with the old tag view.
  void _visit() {
    final scope = widget.seenScope;
    final items = [...widget.view.interests, ...widget.view.keywords];
    if (_visited || scope == null || items.isEmpty) return;
    _visited = true;
    unawaited(() async {
      try {
        final storage = await SharedPreferences.getInstance();
        final key = 'profile_seen_at.$scope';
        final previous = storage.getInt(key);
        final now =
            (widget.now?.call() ?? DateTime.now()).millisecondsSinceEpoch;
        final latest = [
          now,
          for (final item in items) ?_at(item),
        ].reduce((a, b) => a > b ? a : b);
        await storage.setInt(key, latest);
        if (mounted && previous != null) setState(() => _seenBefore = previous);
      } catch (_) {
        // Without storage nothing is marked new.
      }
    }());
  }

  static int? _at(ProfileItem item) =>
      DateTime.tryParse(item.addedAt ?? '')?.millisecondsSinceEpoch;

  bool _isNew(ProfileItem item) {
    final at = _at(item), seen = _seenBefore;
    return seen != null && at != null && at > seen;
  }

  ProfileView get _view => widget.view.without(_pending.hidden);

  void _toast(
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

  String _title(ProfileItem item) => switch (item.section) {
    'about' => t(
      '${widget.assistantName} 眼中的你',
      'You, as ${widget.assistantName} sees you',
    ),
    'work' => t('工作', 'Work'),
    'memory' => () {
      final group = profileMemoryKinds.firstWhere(
        (group) => group.$1 == profileMemoryGroup(item.kind),
      );
      return t(group.$2, group.$3);
    }(),
    _ => item.title,
  };

  Future<void> _open(ProfileItem? item) async {
    final view = _view;
    final about =
        item ?? const ProfileItem(section: 'about', title: '', text: '');
    final ownAbout =
        about.section == 'about' && about.author == ProfileAuthor.you;
    final sources = !view.canSeeSources
        ? null
        : about.section == 'memory'
        ? [
            if ((about.quote ?? '').trim().isNotEmpty)
              (meta: t('你说过', 'You said'), text: about.quote!.trim()),
          ]
        : widget.sourcesFor?.call(about);
    final action = await showProfileDetail(
      context,
      item: about,
      title: _title(about),
      language: widget.language,
      assistantName: widget.assistantName,
      sources: sources,
      canEdit:
          about.section == 'about' &&
          view.canEditAbout &&
          widget.onEditAbout != null,
      canForget:
          item != null &&
          !ownAbout &&
          (about.section == 'memory'
              ? view.canForgetMemory && about.editable
              : view.canForget && about.names.isNotEmpty) &&
          widget.onForget != null,
    );
    if (!mounted || action == null) return;
    switch (action) {
      case ProfileDetailAction.edit:
        await _editAbout(about);
      case ProfileDetailAction.forget:
        _forget(about);
    }
  }

  void _forget(ProfileItem item) {
    final commit = widget.onForget;
    if (commit == null) return;
    _pending.forget(item.key, () => commit(item));
    final label =
        item.section == 'interests' ||
            item.section == 'keywords' ||
            item.section == 'work'
        ? item.title
        : item.text.split('\n').first;
    final short = label.length > 18 ? '${label.substring(0, 18)}…' : label;
    _toast(
      t('已忘掉“$short”', 'Forgot “$short”'),
      actionLabel: t('撤销', 'Undo'),
      onAction: () => _pending.undo(item.key),
    );
  }

  Future<void> _editAbout(ProfileItem about) async {
    final save = widget.onEditAbout;
    if (save == null) return;
    final previous = about.author == ProfileAuthor.you ? about.text : '';
    final text = await editTextSheet(
      context,
      language: widget.language,
      title: t('介绍', 'Introduction'),
      value: about.text,
      limit: 500,
      lines: 4,
    );
    if (!mounted || text == null) return;
    // Clearing what Nova wrote is forgetting it, with the same undo.
    if (about.author == ProfileAuthor.nova && text.trim().isEmpty) {
      if (about.names.isNotEmpty) _forget(about);
      return;
    }
    if (text == previous) return;
    try {
      await save(text);
    } catch (_) {
      _toast(
        t('没能保存，再试一次？', 'Couldn’t save. Try again?'),
        tone: NovaNoticeTone.error,
      );
      return;
    }
    _toast(
      t('已更新', 'Updated'),
      tone: NovaNoticeTone.success,
      actionLabel: t('撤销', 'Undo'),
      onAction: () => unawaited(
        save(previous).catchError(
          (Object _) =>
              _toast(t('没能撤销', 'Couldn’t undo'), tone: NovaNoticeTone.error),
        ),
      ),
    );
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    _toast(t('已复制', 'Copied'), tone: NovaNoticeTone.success);
  }

  Future<void> _showAll(String title, List<ProfileItem> Function() items) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => ListenableBuilder(
            listenable: _pending,
            builder: (context, _) => _ProfileListPage(
              title: title,
              items: items(),
              isNew: _isNew,
              language: widget.language,
              onOpen: _open,
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    _visit();
    final view = _view;
    return Scaffold(
      backgroundColor: Nova.page,
      appBar: AppBar(
        backgroundColor: Nova.page,
        surfaceTintColor: Colors.transparent,
        centerTitle: true,
        title: Text(aboutUserTitle(widget.language)),
        actions: [_menu(view)],
      ),
      // One scope for both states, so what the first round writes into an
      // empty page still counts as new.
      body: NovaAppearScope(
        ids: [
          for (final item in [
            ...view.coreTags,
            ...view.workItems,
            ...view.interests,
            ...view.memory.take(ProfileView.shownMemory),
          ])
            item.key,
        ],
        live: view.fillingIn,
        child: view.isEmpty ? _empty() : _content(view),
      ),
    );
  }

  Widget _menu(ProfileView view) {
    final items = [
      if (view.hasContent) ...[
        (
          'markdown',
          LucideIcons.fileText,
          t('复制为 Markdown', 'Copy as Markdown'),
        ),
        ('json', LucideIcons.braces, t('复制为 JSON', 'Copy as JSON')),
      ],
      if (widget.onSources != null)
        (
          'sources',
          LucideIcons.database,
          t(
            '${widget.assistantName} 读过的数据源',
            'Sources ${widget.assistantName} reads',
          ),
        ),
    ];
    if (items.isEmpty) return const SizedBox(width: 48);
    return PopupMenuButton<String>(
      key: const ValueKey('profile-menu'),
      tooltip: t('更多', 'More'),
      icon: const Icon(LucideIcons.ellipsis),
      color: Nova.page,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Nova.separator, width: .6),
      ),
      onSelected: (value) {
        final current = _view;
        switch (value) {
          case 'markdown':
            unawaited(
              _copy(profileMarkdown(current, language: widget.language)),
            );
          case 'json':
            unawaited(_copy(profileJson(current)));
          case 'sources':
            widget.onSources?.call();
        }
      },
      itemBuilder: (_) => [
        for (final (value, icon, label) in items)
          PopupMenuItem(
            value: value,
            child: Row(
              children: [
                Icon(icon, size: 18, color: Nova.text),
                const SizedBox(width: 12),
                Text(label, style: TextStyle(color: Nova.text, fontSize: 15)),
              ],
            ),
          ),
      ],
    );
  }

  /// Leads to what was forgotten; also on the empty page, where forgetting
  /// the last item would otherwise leave no way back.
  Widget? _forgottenEntry() =>
      widget.onRestore == null || widget.forgotten.isEmpty
      ? null
      : Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: TextButton(
            onPressed: _showForgotten,
            child: Text(
              t(
                '已忘掉的内容（${widget.forgotten.length}）',
                'Forgotten (${widget.forgotten.length})',
              ),
              style: TextStyle(color: Nova.secondary),
            ),
          ),
        );

  /// Nothing to show. The progress line still sits on top: a round paused
  /// or cut short before it wrote anything keeps its Continue or Retry.
  Widget _empty() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.progress case final progress?)
        Padding(padding: const EdgeInsets.only(top: 6), child: progress),
      Expanded(
        child: Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [_emptyNote(), ?_forgottenEntry()],
            ),
          ),
        ),
      ),
    ],
  );

  Widget _emptyNote() => EmptyNote(
    t(
      '我们聊几句，我会把听到的整理在这里。',
      'Chat with me a little and I’ll keep what I learn here.',
    ),
    key: const ValueKey('profile-empty'),
    title: t('我还不太了解你', 'I don’t know you well yet'),
    glyph: widget.avatar == null
        ? null
        : SizedBox.square(dimension: 64, child: widget.avatar),
    icon: widget.avatar == null ? LucideIcons.messageCircle : null,
    actions: [
      if (widget.onChat != null)
        (
          label: t(
            '和 ${widget.assistantName} 聊聊',
            'Chat with ${widget.assistantName}',
          ),
          onPressed: widget.onChat,
        ),
      if (widget.onSources != null)
        (
          label: t('或者连接数据源', 'Or connect a data source'),
          onPressed: widget.onSources,
        ),
    ],
  );

  Widget _content(ProfileView view) {
    final memory = view.memory.take(ProfileView.shownMemory).toList();
    return ListView(
      padding: EdgeInsets.fromLTRB(
        0,
        6,
        0,
        32 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        ?widget.progress,
        if (view.action case final action?) _actionCard(action),
        _hero(view),
        if (view.work case final work?)
          _card(
            icon: LucideIcons.briefcase,
            tint: Nova.accent,
            title: t('工作', 'Work'),
            onTap: () => _open(
              view.workItems.length == 1 ? view.workItems.single : work,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Each line opens on its own, so one can be forgotten alone.
                for (final item in view.workItems.take(
                  _allWork ? view.workItems.length : 3,
                ))
                  NovaAppear.keyed(
                    id: item.key,
                    child: InkWell(
                      onTap: view.workItems.length == 1
                          ? null
                          : () => _open(item),
                      child: Text(
                        ProfileView.workLine(
                          item,
                          english: widget.language != 'zh',
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 15,
                          height: 1.6,
                        ),
                      ),
                    ),
                  ),
                if (view.workItems.length > 3 && !_allWork)
                  TextButton(
                    style: TextButton.styleFrom(
                      alignment: Alignment.centerLeft,
                      padding: EdgeInsets.zero,
                    ),
                    // Each item stays its own line, so any one can be forgotten.
                    onPressed: () => setState(() => _allWork = true),
                    child: Text(
                      t(
                        '还有 ${view.workItems.length - 3} 项',
                        '${view.workItems.length - 3} more',
                      ),
                    ),
                  ),
              ],
            ),
          )
        else if (view.fillingIn)
          const ProfileSkeleton(lines: 2),
        if (view.interests.isNotEmpty)
          _interests(view)
        else if (view.fillingIn)
          const ProfileSkeleton(chips: true),
        if (view.photos case final photos? when !photos.isEmpty) ...[
          ?widget.photoProgress,
          _photos(photos),
        ],
        if (memory.isNotEmpty) _memory(view, memory),
        ?_forgottenEntry(),
      ],
    );
  }

  bool _allWork = false;

  Future<void> _showForgotten() => showNovaSheet<void>(
    context,
    useSafeArea: false,
    showDragHandle: true,
    builder: (sheet) {
      // One restore at a time: a second tap must not pop the page under it.
      var restoring = false;
      return SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                t(
                  '这些内容不会再出现在画像里。恢复后，下次整理时可能重新写回。',
                  'These stay out of your profile. Restored items may come back the next time Nova updates it.',
                ),
                style: TextStyle(color: Nova.secondary, fontSize: 13),
              ),
            ),
            for (final row in widget.forgotten)
              ListTile(
                title: Text(
                  row.section == 'about' ? t('介绍', 'Introduction') : row.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(_sectionName(row.section)),
                trailing: TextButton(
                  onPressed: () async {
                    if (restoring) return;
                    restoring = true;
                    try {
                      await widget.onRestore!(row.section, row.name);
                      if (sheet.mounted) Navigator.of(sheet).pop();
                      _toast(
                        t('已恢复', 'Restored'),
                        tone: NovaNoticeTone.success,
                      );
                    } catch (_) {
                      restoring = false;
                      _toast(
                        t('没能恢复，再试一次？', 'Couldn’t restore. Try again?'),
                        tone: NovaNoticeTone.error,
                      );
                    }
                  },
                  child: Text(t('恢复', 'Restore')),
                ),
              ),
          ],
        ),
      );
    },
  );

  String _sectionName(String section) => switch (section) {
    'about' => t('介绍', 'Introduction'),
    'work' => t('工作', 'Work'),
    'interests' => t('兴趣', 'Interests'),
    'keywords' => t('关键词', 'Keywords'),
    _ => section,
  };

  Widget _actionCard(ProfileAction action) {
    final (title, body, label) = switch (action) {
      ProfileAction.authorize => (
        t('需要你的授权', 'Nova needs your permission'),
        t('授权后，工作和兴趣会继续更新', 'Allow it and your profile keeps updating'),
        t('去授权', 'Allow'),
      ),
      ProfileAction.model => (
        t('还没有可用的模型', 'No model is set up'),
        t('设置模型后，工作和兴趣会继续更新', 'Set one up and your profile keeps updating'),
        t('去设置模型', 'Set up model'),
      ),
      ProfileAction.connectors => (
        t('数据源连接断开了', 'A source got disconnected'),
        t('重新连接后，工作和兴趣会继续更新', 'Reconnect and your profile keeps updating'),
        t('去连接器', 'Reconnect'),
      ),
      ProfileAction.settings => (
        t('手机存储空间不足', 'Phone storage is full'),
        t(
          '腾出一些空间后，资料会继续更新',
          'Free up some space and your profile keeps updating',
        ),
        t('去设置', 'Open settings'),
      ),
    };
    return Container(
      key: const ValueKey('profile-action'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      decoration: BoxDecoration(
        color: Nova.amber.withValues(alpha: Nova.dark ? .14 : .12),
        borderRadius: BorderRadius.circular(NovaRadius.panel),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: Nova.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    body,
                    style: TextStyle(
                      color: Nova.secondary,
                      fontSize: 13,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Nova.text,
              foregroundColor: Nova.page,
              minimumSize: const Size(0, 40),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: widget.onAction == null
                ? null
                : () => widget.onAction!(action),
            child: Text(label),
          ),
        ],
      ),
    );
  }

  Widget _hero(ProfileView view) {
    final about = view.about;
    // Nothing to read and nothing to write: the hero is not a button.
    final opens =
        about != null || view.canEditAbout && widget.onEditAbout != null;
    return _tappable(
      key: const ValueKey('profile-hero'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 18),
      radius: 16,
      label: t(
        '${widget.assistantName} 眼中的你',
        'You, as ${widget.assistantName} sees you',
      ),
      onTap: opens ? () => _open(about) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 20, 14, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ClipOval(
                  child: SizedBox.square(
                    dimension: 52,
                    child:
                        widget.avatar ??
                        ColoredBox(
                          color: Nova.voice.withValues(alpha: .14),
                          child: Icon(
                            LucideIcons.userRound,
                            color: Nova.voice,
                            size: 26,
                          ),
                        ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    t(
                      '${widget.assistantName} 眼中的你',
                      'You, as ${widget.assistantName} sees you',
                    ),
                    style: TextStyle(color: Nova.secondary, fontSize: 13),
                  ),
                ),
                if (opens)
                  Icon(
                    LucideIcons.chevronRight,
                    size: 18,
                    color: Nova.tertiary,
                  ),
              ],
            ),
            const SizedBox(height: 14),
            if (view.remark case final remark?) ...[
              Text(
                remark,
                key: const ValueKey('profile-remark'),
                style: TextStyle(
                  color: Nova.text,
                  fontSize: 16,
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
            ],
            if (about != null)
              Text(
                about.text,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Nova.text, fontSize: 15, height: 1.65),
              )
            else if (view.fillingIn)
              const _Bars(widths: [1, .8, .55])
            else
              Text(
                opens
                    ? t('还没有介绍，点一下写一段', 'No introduction yet. Tap to write one')
                    : t('还没有介绍', 'No introduction yet'),
                style: TextStyle(
                  color: Nova.tertiary,
                  fontSize: 15,
                  height: 1.65,
                ),
              ),
            if (view.coreTags.isNotEmpty || view.fillingIn) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final tag in view.coreTags)
                    NovaAppear.keyed(
                      id: tag.key,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Nova.wash,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          child: Text(
                            tag.title,
                            style: TextStyle(
                              color: Nova.accentInk,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  // More keywords may still come.
                  if (view.fillingIn)
                    ExcludeSemantics(
                      child: Container(
                        key: const ValueKey('profile-tag-skeleton'),
                        width: 62,
                        height: 29,
                        decoration: BoxDecoration(
                          color: Nova.cellPressed,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _interests(ProfileView view) {
    final shown = view.interests.take(ProfileView.shownInterests);
    return _section(
      icon: LucideIcons.sparkles,
      tint: Nova.voice,
      title: t('兴趣', 'Interests'),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final item in shown)
            NovaAppear.keyed(
              id: item.key,
              child: _chip(
                label: item.title,
                fresh: _isNew(item),
                onTap: () => _open(item),
              ),
            ),
          if (view.interests.length > ProfileView.shownInterests)
            _chip(
              key: const ValueKey('profile-interests-all'),
              label: t('全部', 'All'),
              link: true,
              onTap: () =>
                  _showAll(t('兴趣', 'Interests'), () => _view.interests),
            ),
        ],
      ),
    );
  }

  static String _number(int value) => value.toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );

  /// 「照片里的你」: packed bubbles, then places and people and pet counts.
  Widget _photos(ProfilePhotos photos) {
    final secondary = TextStyle(color: Nova.secondary, fontSize: 13);
    final tertiary = TextStyle(color: Nova.tertiary, fontSize: 12);
    final extras = [
      if (photos.people > 0)
        t(
          '有人的 ${_number(photos.people)} 张',
          '${_number(photos.people)} with people',
        ),
      if (photos.pets > 0)
        t(
          '有宠物的 ${_number(photos.pets)} 张',
          '${_number(photos.pets)} with pets',
        ),
    ];
    return Column(
      key: const ValueKey('profile-photos'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 7),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  t('照片里的你', 'You in photos'),
                  style: secondary.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              if (photos.total > 0 &&
                  (photos.indexing || photos.seen < photos.total))
                Text(
                  t(
                    '已看 ${_number(photos.seen)} / ${_number(photos.total)} 张',
                    '${_number(photos.seen)} of ${_number(photos.total)} seen',
                  ),
                  style: tertiary,
                )
              else if (photos.limited)
                Text(t('仅部分照片', 'Selected photos only'), style: tertiary),
            ],
          ),
        ),
        Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 14),
          decoration: BoxDecoration(
            color: Nova.cell,
            borderRadius: BorderRadius.circular(NovaRadius.panel),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PhotoBubbles(
                language: widget.language,
                bubbles: [
                  for (final label in photos.labels)
                    (name: label.name, count: label.count),
                ],
                onTap: (bubble) => _photoDays(
                  photos.labels.firstWhere((l) => l.name == bubble.name),
                ),
              ),
              if (photos.places.isNotEmpty || extras.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                  child: Divider(
                    height: 1,
                    thickness: .6,
                    color: Nova.separator,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final (i, place) in photos.places.take(3).indexed)
                        InkWell(
                          onTap: () => _photoDays(place, place: true),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (i == 0) ...[
                                Icon(
                                  LucideIcons.mapPin,
                                  size: 14,
                                  color: Nova.secondary,
                                ),
                                const SizedBox(width: 5),
                              ],
                              Text(
                                place.name,
                                style: TextStyle(
                                  color: Nova.text,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(' ${place.count}', style: secondary),
                            ],
                          ),
                        ),
                      if (extras.isNotEmpty)
                        Text(
                          '${photos.places.isEmpty ? '' : '· '}${extras.join(' · ')}',
                          style: TextStyle(color: Nova.tertiary, fontSize: 13),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Text(
            t(
              '照片只在这台手机上分析，不会上传。',
              'Photos are analyzed on this phone and never uploaded.',
            ),
            style: TextStyle(color: Nova.tertiary, fontSize: 13, height: 1.5),
          ),
        ),
      ],
    );
  }

  /// The days a label or place shows up on, newest first.
  Future<void> _photoDays(PhotoCount count, {bool place = false}) async {
    _photoSheetCount = count;
    _photoSheetPlace = place;
    await showNovaSheet<void>(
      context,
      useSafeArea: false,
      showDragHandle: true,
      builder: (sheet) {
        _photoSheet = sheet;
        // The page may have changed between the tap and this first build;
        // a sheet for what is no longer shown closes before it shows.
        if (!_stillShown(count, place: place)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (sheet.mounted && _photoSheet == sheet) {
              _photoSheet = null;
              Navigator.of(sheet).pop();
            }
          });
          return const SizedBox.shrink();
        }
        return _photoDaysSheet(sheet, count);
      },
    );
    _photoSheet = null;
    _photoSheetCount = null;
  }

  Widget _photoDaysSheet(BuildContext sheet, PhotoCount count) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 12),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Text(
            count.name,
            style: TextStyle(
              color: Nova.text,
              fontSize: 22,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text(
            t(
              '近 90 天 ${_number(count.count)} 张，在 ${count.days.length} 天里',
              '${_number(count.count)} photos on ${count.days.length} days in the last 90',
            ),
            style: TextStyle(color: Nova.secondary, fontSize: 15),
          ),
        ),
        for (final day in count.days.take(10))
          ListTile(
            dense: true,
            title: Text(_photoDate(day.day)),
            trailing: Text(
              t('${day.count} 张', '${day.count}'),
              style: TextStyle(color: Nova.secondary, fontSize: 13),
            ),
          ),
        if (widget.onOpenPhotos != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: TextButton(
              key: const ValueKey('profile-photos-open'),
              onPressed: () {
                Navigator.of(sheet).pop();
                widget.onOpenPhotos!();
              },
              child: Text(t('在系统相册里看这些照片', 'See these in Photos')),
            ),
          ),
      ],
    ),
  );

  String _photoDate(String day) {
    final date = DateTime.tryParse(day);
    if (date == null) return day;
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return t(
      '${date.month}月${date.day}日',
      '${months[date.month - 1]} ${date.day}',
    );
  }

  Widget _memory(ProfileView view, List<ProfileItem> shown) {
    final groups = [
      for (final (kind, zh, en) in profileMemoryKinds) (kind, t(zh, en)),
    ];
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      decoration: BoxDecoration(
        color: Nova.cell,
        borderRadius: BorderRadius.circular(NovaRadius.panel),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: _heading(
              LucideIcons.bookmark,
              Nova.amber,
              t(
                '${widget.assistantName} 记得的事',
                'What ${widget.assistantName} remembers',
              ),
            ),
          ),
          for (final (kind, label) in groups)
            if (shown.any((item) => profileMemoryGroup(item.kind) == kind)) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
                child: Text(
                  label,
                  style: TextStyle(
                    color: Nova.secondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (final (index, item)
                  in shown
                      .where((item) => profileMemoryGroup(item.kind) == kind)
                      .indexed) ...[
                if (index > 0)
                  Divider(
                    height: .6,
                    thickness: .6,
                    indent: 16,
                    color: Nova.separator,
                  ),
                _row(item),
              ],
            ],
          if (view.memory.length > ProfileView.shownMemory) ...[
            Divider(height: .6, thickness: .6, color: Nova.separator),
            InkWell(
              key: const ValueKey('profile-memory-all'),
              onTap: () => _showAll(
                t(
                  '${widget.assistantName} 记得的事',
                  'What ${widget.assistantName} remembers',
                ),
                () => _view.memory,
              ),
              child: SizedBox(
                height: 48,
                child: Center(
                  child: Text(
                    t('全部', 'All'),
                    style: TextStyle(color: Nova.accent, fontSize: 14),
                  ),
                ),
              ),
            ),
          ] else
            const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _row(ProfileItem item) => Semantics(
    button: true,
    child: InkWell(
      onTap: () => _open(item),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  item.text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Nova.text, fontSize: 15, height: 1.5),
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 16, color: Nova.tertiary),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _heading(
    IconData icon,
    Color tint,
    String title, {
    bool chevron = false,
  }) => Row(
    children: [
      NovaIconTile(icon, color: tint),
      const SizedBox(width: 10),
      Expanded(
        child: Text(
          title,
          style: TextStyle(
            color: Nova.text,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      if (chevron)
        Icon(LucideIcons.chevronRight, size: 18, color: Nova.tertiary),
    ],
  );

  /// A whole card that opens the detail sheet.
  Widget _card({
    required IconData icon,
    required Color tint,
    required String title,
    required VoidCallback onTap,
    required Widget child,
  }) => _tappable(
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    label: title,
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 14, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _heading(icon, tint, title, chevron: true),
          const SizedBox(height: 10),
          child,
        ],
      ),
    ),
  );

  /// A card whose parts are tappable on their own.
  Widget _section({
    required IconData icon,
    required Color tint,
    required String title,
    required Widget child,
  }) => Container(
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Nova.cell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(icon, tint, title),
        const SizedBox(height: 12),
        child,
      ],
    ),
  );

  Widget _tappable({
    Key? key,
    required EdgeInsets margin,
    required String label,
    required VoidCallback? onTap,
    required Widget child,
    double radius = NovaRadius.panel,
  }) => Padding(
    key: key,
    padding: margin,
    child: Semantics(
      button: onTap != null,
      label: label,
      child: Material(
        color: Nova.cell,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onTap, child: child),
      ),
    ),
  );

  Widget _chip({
    Key? key,
    required String label,
    required VoidCallback onTap,
    bool fresh = false,
    bool link = false,
  }) => Semantics(
    key: key,
    button: true,
    child: Material(
      color: link ? Colors.transparent : Nova.page,
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: link ? Nova.accent : Nova.text,
                  fontSize: 14,
                ),
              ),
              if (fresh) ...[
                const SizedBox(width: 6),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Nova.voice.withValues(alpha: .14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    child: Text(
                      t('新', 'New'),
                      style: TextStyle(
                        color: Nova.voice,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

/// What the profile says in prose: the introduction, or what it holds
/// (interests, keywords, work) when there is none yet. Empty when it holds
/// nothing.
String profileSummaryText(ProfileView view) {
  final about = view.about?.text.trim() ?? '';
  if (about.isNotEmpty) return about;
  return [
    for (final item in [...view.coreTags, ...view.interests]) item.title,
    if (view.work case final work?) work.text.split('\n').first,
  ].where((text) => text.trim().isNotEmpty).take(6).join(' · ');
}

/// When the profile last changed: the newest `addedAt` of anything in it,
/// in local time. Null when nothing says.
DateTime? profileUpdatedAt(ProfileView view) {
  DateTime? newest;
  for (final item in [
    ?view.about,
    ...view.workItems,
    ...view.interests,
    ...view.keywords,
    ...view.memory,
  ]) {
    final at = DateTime.tryParse(item.addedAt ?? '');
    if (at != null && (newest == null || at.isAfter(newest))) newest = at;
  }
  return newest?.toLocal();
}

/// The profile in a few lines, for the 「我的」 card: the introduction, or
/// what the profile holds when there is none yet.
class ProfileSummary extends StatelessWidget {
  const ProfileSummary({super.key, required this.view, this.language = 'zh'});
  final ProfileView view;
  final String language;
  @override
  Widget build(BuildContext context) {
    String t(String zh, String en) => language == 'zh' ? zh : en;
    final text = profileSummaryText(view);
    if (text.isEmpty && view.fillingIn) {
      return const _Bars(widths: [1, .8, .55]);
    }
    if (text.isEmpty) {
      return FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          t('还在认识你，多聊几次就有了', 'Still getting to know you. Chat a bit more.'),
          maxLines: 1,
          softWrap: false,
          style: TextStyle(color: Nova.secondary, fontSize: 14, height: 1.5),
        ),
      );
    }
    return Text(
      text,
      maxLines: 4,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: Nova.text, fontSize: 15, height: 1.6),
    );
  }
}

/// Static placeholder for a section Nova has not written yet: grey blocks,
/// no shimmer, so it never animates forever and tests stay deterministic.
class ProfileSkeleton extends StatelessWidget {
  const ProfileSkeleton({super.key, this.lines = 3, this.chips = false});
  final int lines;
  final bool chips;
  @override
  Widget build(BuildContext context) {
    final fill = Nova.cellPressed;
    return ExcludeSemantics(
      child: Container(
        key: const ValueKey('profile-skeleton'),
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Nova.cell,
          borderRadius: BorderRadius.circular(NovaRadius.panel),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _block(fill, 30, 30, 8),
                const SizedBox(width: 10),
                _block(fill, 64, 14, 7),
              ],
            ),
            const SizedBox(height: 14),
            if (chips)
              Wrap(
                spacing: 8,
                children: [
                  for (final width in const [88.0, 72.0, 80.0])
                    _block(fill, width, 36, 18),
                ],
              )
            else
              _Bars(
                widths: [for (var i = 0; i < lines; i++) i.isEven ? 1 : .7],
              ),
          ],
        ),
      ),
    );
  }

  static Widget _block(Color color, double width, double height, double r) =>
      Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(r),
        ),
      );
}

class _Bars extends StatelessWidget {
  const _Bars({required this.widths});
  final List<double> widths;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, width) in widths.indexed) ...[
          if (index > 0) const SizedBox(height: 10),
          FractionallySizedBox(
            widthFactor: width,
            child: Container(
              height: 12,
              decoration: BoxDecoration(
                color: Nova.cellPressed,
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// 「全部」: every interest or memory, each row opening the same sheet.
class _ProfileListPage extends StatelessWidget {
  const _ProfileListPage({
    required this.title,
    required this.items,
    required this.isNew,
    required this.language,
    required this.onOpen,
  });
  final String title, language;
  final List<ProfileItem> items;
  final bool Function(ProfileItem) isNew;
  final void Function(ProfileItem) onOpen;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Nova.page,
    appBar: AppBar(
      backgroundColor: Nova.page,
      surfaceTintColor: Colors.transparent,
      centerTitle: true,
      title: Text(title),
    ),
    body: ListView(
      padding: EdgeInsets.fromLTRB(
        0,
        6,
        0,
        32 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        NovaSection(
          children: [
            for (final item in items)
              NovaTile(
                title: item.section == 'memory' ? item.text : item.title,
                titleLines: 2,
                subtitle: item.section == 'interests' && item.text.isNotEmpty
                    ? Text(item.text)
                    : null,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isNew(item))
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Text(
                          language == 'zh' ? '新' : 'New',
                          style: TextStyle(
                            color: Nova.voice,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    Icon(
                      LucideIcons.chevronRight,
                      size: 16,
                      color: Nova.tertiary,
                    ),
                  ],
                ),
                onTap: () => onOpen(item),
              ),
          ],
        ),
      ],
    ),
  );
}
