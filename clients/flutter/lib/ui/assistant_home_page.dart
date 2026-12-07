import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../memory/local_memory_store.dart';
import '../memory/memory_page.dart';
import '../persona/user_name.dart' show UserNameStore, aboutUserTitle;
import 'components.dart';
import 'home_header.dart' show HeaderKey, assistantAvatarHeroTag;
import 'glass.dart';
import 'motion.dart';
import 'nova_notice.dart';
import 'profile/about_user_brief.dart';
import 'profile/pending_forget.dart';
import 'profile/profile_view.dart';
import 'theme.dart';

export 'home_header.dart' show assistantAvatarHeroTag;

/// Size of the portrait at the top of the assistant's page.
const assistantHomeAvatarSize = 116.0;

/// The three parts of the assistant's page: the user as it sees them, what
/// it remembers, and its diary.
enum AssistantHomeSegment { about, memory, diary }

/// Opens the assistant's own page (board mobile-ia-1205 ③): its portrait,
/// name and what it remembers and wrote. Returns once a forget still inside
/// its undo window is written too, so a count read right after is right.
Future<void> openAssistantHome(
  BuildContext context, {
  required Widget avatar,
  required String assistantName,
  required String language,
  LocalMemoryStore? memory,
  Widget? diary,
  int Function()? diaryCount,
  Listenable? diaryChanges,
  AssistantProfileScope? profile,
  VoidCallback? onEditUserName,
  VoidCallback? onEditPersona,
  AssistantHomeSegment initial = AssistantHomeSegment.memory,
}) async {
  // Written before this returns: the page is disposed only after its exit
  // animation, well after the caller has gone on. The page disposes it.
  final pending = PendingForget();
  try {
    await Navigator.of(context).push(
      novaRoute<void>(
        (_) => AssistantHomePage(
          avatar: avatar,
          assistantName: assistantName,
          language: language,
          memory: memory,
          diary: diary,
          diaryCount: diaryCount,
          diaryChanges: diaryChanges,
          profile: profile,
          onEditUserName: onEditUserName,
          onEditPersona: onEditPersona,
          initial: initial,
          pending: pending,
        ),
      ),
    );
  } finally {
    await pending.flush();
  }
}

/// Resolves the user's profile for the page and builds [child] with it;
/// [child] gets null while there is no profile on this device.
typedef AssistantProfileScope =
    Widget Function(
      BuildContext context,
      Widget Function(ProfileView? view) child,
    );

/// The assistant's page: back key, a large portrait with a ✎ badge to edit
/// the persona, its name, 「记得 N 件关于你的事」, then 关于阿哲 | 记忆 | 日记
/// as cards in a tray. The selected card rises on the release spring, the
/// content crossfades, and a horizontal swipe switches too.
class AssistantHomePage extends StatefulWidget {
  const AssistantHomePage({
    super.key,
    required this.avatar,
    required this.assistantName,
    required this.language,
    this.memory,
    this.diary,
    this.diaryCount,
    this.diaryChanges,
    this.profile,
    this.onEditUserName,
    this.onEditPersona,
    this.initial = AssistantHomeSegment.memory,
    this.pending,
  });

  /// The portrait, already [assistantHomeAvatarSize] square; it flies here
  /// from the header under [assistantAvatarHeroTag].
  final Widget avatar;
  final String assistantName, language;

  /// Null where this device keeps no memories of its own.
  final LocalMemoryStore? memory;

  /// Usually a [DiaryList]; null where there is no diary.
  final Widget? diary;

  /// How many entries [diary] holds, for its tab; no count when null.
  /// Read again whenever [diaryChanges] fires.
  final int Function()? diaryCount;
  final Listenable? diaryChanges;

  /// The user's profile for 「关于阿哲」; that tab says there is none
  /// without it.
  final AssistantProfileScope? profile;

  /// Changes what the assistant calls the user, from 「关于阿哲」.
  final VoidCallback? onEditUserName;

  /// ✎ on the portrait: the persona editor. No ✎ without it.
  final VoidCallback? onEditPersona;
  final AssistantHomeSegment initial;

  /// As [MemoryPage.pending]: the page disposes it.
  final PendingForget? pending;

  @override
  State<AssistantHomePage> createState() => _AssistantHomePageState();
}

class _AssistantHomePageState extends State<AssistantHomePage> {
  late final _pending = widget.pending ?? PendingForget();
  late var _segment = widget.initial;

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
    _pending.dispose();
    super.dispose();
  }

  /// 「11 条」 / "11 memories"; null for nothing unless [zero].
  String? _items(
    int n,
    String zh,
    String one,
    String many, {
    bool zero = false,
  }) => n == 0 && !zero ? null : t('$n $zh', '$n ${n == 1 ? one : many}');

  void _select(AssistantHomeSegment segment) {
    if (segment != _segment) setState(() => _segment = segment);
  }

  /// A swipe toward the next half switches to it.
  Widget _memory() {
    final store = widget.memory;
    if (store == null) {
      return EmptyNote(
        t('这台设备上没有记忆。', 'No memories on this device.'),
        icon: LucideIcons.brain,
      );
    }
    return MemoryList(
      store: store,
      pending: _pending,
      language: widget.language,
      assistantName: widget.assistantName,
      onChanged: _changed,
      trailing: TextButton(
        key: const ValueKey('assistant-home.manage-memory'),
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          foregroundColor: Nova.accentInk,
        ),
        onPressed: () => unawaited(_manageMemory(store)),
        child: Text(t('管理全部', 'Manage all')),
      ),
      emptyText: t(
        '还没记住什么。聊天时说「记住……」，我就会记下来。',
        'Nothing yet. Say “remember…” in a chat and I’ll keep it.',
      ),
    );
  }

  /// The full memory page, with adding one by hand and exporting; what it
  /// changed shows here on the way back.
  Future<void> _manageMemory(LocalMemoryStore store) async {
    // A forget still in its undo window is written first, so the full page
    // does not show it again.
    await _pending.flush();
    if (!mounted) return;
    await openMemoryPage(
      context,
      store: store,
      language: widget.language,
      assistantName: widget.assistantName,
    );
    _changed();
  }

  Widget _diary() =>
      widget.diary ??
      EmptyNote(t('还没有日记。', 'No diary yet.'), icon: LucideIcons.notebookPen);

  Widget _about(ProfileView? view) => view == null
      ? EmptyNote(
          t('还没有关于你的画像。', 'No profile yet.'),
          icon: LucideIcons.userRound,
        )
      : AboutUserBrief(
          view: view,
          language: widget.language,
          assistantName: widget.assistantName,
          onEditName: widget.onEditUserName,
        );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // The tab is titled with the user's name, which 「关于阿哲」 can change.
    // The diary's count moves as entries are written or deleted.
    listenable: Listenable.merge([UserNameStore.shared, ?widget.diaryChanges]),
    builder: (context, _) =>
        widget.profile?.call(context, _page) ?? _page(null),
  );

  Widget _page(ProfileView? view) {
    final store = widget.memory;
    final count = store == null || !store.available
        ? null
        : visibleMemories(store, _pending).length;
    final subtitle = TextStyle(color: Nova.secondary, fontSize: 15);
    return Scaffold(
      backgroundColor: Nova.page,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (novaGlassAvailable)
              // iOS 26: the bar every pushed page has, back as a glass key;
              // the pencil stays on the portrait as everywhere else.
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: Row(
                  children: [
                    HeaderKey(
                      key: const ValueKey('assistant-home.back'),
                      icon: LucideIcons.chevronLeft,
                      tooltip: t('返回', 'Back'),
                      mirror: Directionality.of(context) == TextDirection.rtl,
                      onPressed: () => Navigator.maybePop(context),
                    ),
                  ],
                ),
              )
            else
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 4, top: 2),
                  child: IconButton(
                    key: const ValueKey('assistant-home.back'),
                    tooltip: t('返回', 'Back'),
                    icon: Icon(LucideIcons.chevronLeft, color: Nova.text),
                    onPressed: () => Navigator.maybePop(context),
                  ),
                ),
              ),
            Center(child: _portrait()),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                widget.assistantName,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Nova.text,
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (count != null) ...[
              const SizedBox(height: 4),
              Semantics(
                label: t(
                  '记得 $count 件关于你的事',
                  'Remembers $count things about you',
                ),
                child: ExcludeSemantics(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    // One sentence that wraps when the text is large.
                    child: Text.rich(
                      key: const ValueKey('assistant-home.count'),
                      textAlign: TextAlign.center,
                      style: subtitle,
                      TextSpan(
                        children: [
                          TextSpan(text: t('记得 ', 'Remembers ')),
                          WidgetSpan(
                            alignment: PlaceholderAlignment.baseline,
                            baseline: TextBaseline.alphabetic,
                            child: NovaCount(count, style: subtitle),
                          ),
                          TextSpan(text: t(' 件关于你的事', ' things about you')),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: NovaCardSegments(
                key: const ValueKey('assistant-home.segments'),
                index: _segment.index,
                keyPrefix: 'assistant-home.segment',
                names: [for (final s in AssistantHomeSegment.values) s.name],
                segments: [
                  NovaCardSegment(
                    icon: LucideIcons.userRound,
                    label: aboutUserTitle(widget.language),
                    hue: Nova.accent,
                    count: _items(
                      view == null ? 0 : aboutUserCount(view),
                      '项',
                      'item',
                      'items',
                    ),
                  ),
                  NovaCardSegment(
                    icon: LucideIcons.brain,
                    label: t('记忆', 'Memory'),
                    hue: Nova.amber,
                    count: count == null
                        ? null
                        : _items(count, '条', 'memory', 'memories', zero: true),
                  ),
                  NovaCardSegment(
                    icon: LucideIcons.notebookPen,
                    label: t('日记', 'Diary'),
                    hue: Nova.voice,
                    count: switch (widget.diaryCount?.call()) {
                      final n? => _items(
                        n,
                        '篇',
                        'entry',
                        'entries',
                        zero: true,
                      ),
                      null => null,
                    },
                  ),
                ],
                onChanged: (i) => _select(AssistantHomeSegment.values[i]),
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: NovaFadeIndexedStack(
                key: const ValueKey('assistant-home.content'),
                index: _segment.index,
                trigger: _segment,
                children: [_about(view), _memory(), _diary()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 16 more than the portrait: room for the ✎ badge's 44 pt tap area,
  // whose 32 pt circle sits on the portrait's lower trailing edge.
  Widget _portrait() => SizedBox.square(
    dimension: assistantHomeAvatarSize + 16,
    child: Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        Hero(
          tag: assistantAvatarHeroTag,
          child: SizedBox.square(
            dimension: assistantHomeAvatarSize,
            child: widget.avatar,
          ),
        ),
        if (widget.onEditPersona case final edit?)
          PositionedDirectional(
            end: 0,
            bottom: 0,
            child: Tooltip(
              message: t('编辑人设', 'Edit persona'),
              excludeFromSemantics: true,
              child: NovaPressable(
                key: const ValueKey('assistant-home.edit'),
                onTap: edit,
                semanticLabel: t('编辑人设', 'Edit persona'),
                child: SizedBox.square(
                  dimension: 44,
                  child: Center(
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: Nova.accent,
                        shape: BoxShape.circle,
                        // A ring of the page lifts it off the portrait.
                        border: Border.all(color: Nova.page, width: 3),
                        boxShadow: [
                          BoxShadow(
                            color: Nova.accent.withValues(
                              alpha: Nova.dark ? .35 : .28,
                            ),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Icon(
                        LucideIcons.pencil,
                        size: 14,
                        color: Nova.onAccent,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// One card of [NovaCardSegments]: an icon, a label and, when known, how
/// many things are behind it; [hue] marks the icon only while selected.
class NovaCardSegment {
  const NovaCardSegment({
    required this.icon,
    required this.label,
    required this.hue,
    this.count,
    this.semanticCount,
  });
  final IconData icon;
  final String label;
  final Color hue;

  /// The line under the label (「11 条」); none when null.
  final String? count;

  /// What a screen reader says for [count]; [count] itself by default.
  final String? semanticCount;
}

/// Page tabs as cards in a tray (board persona-page ① B): the selected card
/// rises out of the [Nova.cell] tray on the release spring, its icon takes
/// its hue, and the thumb can be dragged like [NovaPillSegments].
class NovaCardSegments extends StatefulWidget {
  const NovaCardSegments({
    super.key,
    required this.index,
    required this.segments,
    required this.onChanged,
    this.keyPrefix,
    this.names,
  });
  final int index;
  final List<NovaCardSegment> segments;
  final ValueChanged<int> onChanged;

  /// Each card gets the key `[keyPrefix].[names[i]]` (or its index).
  final String? keyPrefix;
  final List<String>? names;

  @override
  State<NovaCardSegments> createState() => _NovaCardSegmentsState();
}

class _NovaCardSegmentsState extends State<NovaCardSegments>
    with SingleTickerProviderStateMixin {
  static const _pad = 4.0, _gap = 4.0;
  late final _thumb = AnimationController.unbounded(
    vsync: this,
    value: widget.index.toDouble(),
  );

  @override
  void didUpdateWidget(NovaCardSegments old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) _settle(widget.index);
  }

  void _settle(int index) {
    if (NovaMotion.of(context).reduced) {
      _thumb.value = index.toDouble();
      return;
    }
    _thumb.animateWith(
      SpringSimulation(
        NovaMotion.release,
        _thumb.value,
        index.toDouble(),
        _thumb.velocity,
      ),
    );
  }

  @override
  void dispose() {
    _thumb.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.segments.length;
    final contrast = MediaQuery.highContrastOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // One card and the gap after it; the last card has no gap.
        final step = (constraints.maxWidth - 2 * _pad + _gap) / n;
        final width = step - _gap;
        final rtl = Directionality.of(context) == TextDirection.rtl;
        double lead(Offset p) => rtl ? constraints.maxWidth - p.dx : p.dx;
        int at(double dx) => ((dx - _pad) / step).floor().clamp(0, n - 1);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => widget.onChanged(at(lead(d.localPosition))),
          onHorizontalDragUpdate: (d) =>
              _thumb.value = ((lead(d.localPosition) - _pad - width / 2) / step)
                  .clamp(0.0, n - 1.0),
          onHorizontalDragCancel: () => _settle(widget.index),
          onHorizontalDragEnd: (_) {
            final target = _thumb.value.round();
            if (target == widget.index) {
              _settle(target);
            } else {
              widget.onChanged(target);
            }
          },
          child: Container(
            constraints: const BoxConstraints(minHeight: 64),
            padding: const EdgeInsets.all(_pad),
            decoration: BoxDecoration(
              color: Nova.cell,
              borderRadius: BorderRadius.circular(18),
              border: contrast ? Border.all(color: Nova.separator) : null,
            ),
            child: Stack(
              children: [
                Positioned.fill(
                  child: AnimatedBuilder(
                    animation: _thumb,
                    builder: (context, _) => Stack(
                      children: [
                        PositionedDirectional(
                          start: _thumb.value * step,
                          top: 0,
                          bottom: 0,
                          width: width,
                          child: DecoratedBox(
                            // In dark the resting surface is the tray's own
                            // colour; a step lighter keeps the card raised.
                            decoration: novaSurface(
                              context,
                              level: NovaLevel.resting,
                              radius: BorderRadius.circular(14),
                            ).copyWith(color: Nova.dark ? Nova.inset : null),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, segment) in widget.segments.indexed) ...[
                        if (i > 0) const SizedBox(width: _gap),
                        Expanded(
                          key: widget.keyPrefix == null
                              ? null
                              : ValueKey(
                                  '${widget.keyPrefix}.${widget.names?[i] ?? i}',
                                ),
                          child: _card(
                            segment,
                            selected: i == widget.index,
                            onTap: () => widget.onChanged(i),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _card(
    NovaCardSegment segment, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    final count = segment.count;
    final stacked = MediaQuery.textScalerOf(context).scale(14) > 19;
    return Semantics(
      button: true,
      selected: selected,
      onTap: onTap,
      label: [segment.label, ?(segment.semanticCount ?? count)].join('，'),
      excludeSemantics: true,
      // Large text stacks the icon over the words, so nothing is cut off.
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Flex(
          direction: stacked ? Axis.vertical : Axis.horizontal,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              segment.icon,
              size: 18,
              color: selected ? segment.hue : Nova.tertiary,
            ),
            SizedBox(width: stacked ? 0 : 7, height: stacked ? 4 : 0),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: stacked
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  Text(
                    segment.label,
                    maxLines: stacked ? 2 : 1,
                    textAlign: stacked ? TextAlign.center : null,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? Nova.text : Nova.secondary,
                      fontSize: 14,
                      height: 1.25,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  if (count != null)
                    Text(
                      count,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Nova.tertiary,
                        fontSize: 12,
                        height: 1.25,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A two-or-more-way segmented control: the selected thumb slides from
/// where it is to the new segment on [NovaMotion.release] (straight there
/// under Reduce Motion), and can be dragged.
class NovaPillSegments extends StatefulWidget {
  const NovaPillSegments({
    super.key,
    required this.index,
    required this.labels,
    required this.onChanged,
    this.keyPrefix,
    this.names,
    this.glass = false,
  });
  final int index;
  final List<String> labels;

  /// Floating over scrolling content (a header's segments): the track is
  /// Liquid Glass on iOS 26. In content it stays an opaque track.
  final bool glass;

  /// Each segment gets the key `[keyPrefix].[names[i]]` (or its index).
  final String? keyPrefix;
  final List<String>? names;
  final ValueChanged<int> onChanged;

  @override
  State<NovaPillSegments> createState() => _NovaPillSegmentsState();
}

class _NovaPillSegmentsState extends State<NovaPillSegments>
    with SingleTickerProviderStateMixin {
  late final _thumb = AnimationController.unbounded(
    vsync: this,
    value: widget.index.toDouble(),
  );

  @override
  void didUpdateWidget(NovaPillSegments old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) _settle(widget.index);
  }

  void _settle(int index) {
    if (NovaMotion.of(context).reduced) {
      _thumb.value = index.toDouble();
      return;
    }
    _thumb.animateWith(
      SpringSimulation(
        NovaMotion.release,
        _thumb.value,
        index.toDouble(),
        _thumb.velocity,
      ),
    );
  }

  @override
  void dispose() {
    _thumb.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.labels.length;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Inside the track's 2 pt padding.
        final width = (constraints.maxWidth - 4) / n;
        // Measured from the leading edge, as the thumb is placed.
        final rtl = Directionality.of(context) == TextDirection.rtl;
        double lead(Offset p) => rtl ? constraints.maxWidth - p.dx : p.dx;
        int at(double dx) => ((dx - 2) / width).floor().clamp(0, n - 1);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => widget.onChanged(at(lead(d.localPosition))),
          // Held and dragged, the thumb follows; let go, it springs to the
          // segment under it.
          onHorizontalDragUpdate: (d) =>
              _thumb.value = ((lead(d.localPosition) - 2 - width / 2) / width)
                  .clamp(0.0, n - 1.0),
          // Taken by the system mid-drag: back to the selected segment.
          onHorizontalDragCancel: () => _settle(widget.index),
          onHorizontalDragEnd: (_) {
            final target = _thumb.value.round();
            if (target == widget.index) {
              _settle(target);
            } else {
              widget.onChanged(target);
            }
          },
          // 44 pt to tap; the 36 pt track sits in the middle.
          child: SizedBox(
            height: 44,
            child: Center(
              child: NovaGlass(
                fallback: BoxDecoration(
                  color: Nova.cell,
                  borderRadius: BorderRadius.circular(10),
                ),
                radius: 10,
                enabled: widget.glass,
                child: Container(
                  height: 36,
                  padding: const EdgeInsets.all(2),
                  child: Stack(
                    children: [
                      AnimatedBuilder(
                        animation: _thumb,
                        builder: (context, _) => PositionedDirectional(
                          start: _thumb.value * width,
                          top: 0,
                          bottom: 0,
                          width: width,
                          child: Container(
                            decoration: BoxDecoration(
                              color: Nova.page,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: Nova.separator,
                                width: .5,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          for (final (i, label) in widget.labels.indexed)
                            Expanded(
                              key: widget.keyPrefix == null
                                  ? null
                                  : ValueKey(
                                      '${widget.keyPrefix}.${widget.names?[i] ?? i}',
                                    ),
                              child: Semantics(
                                button: true,
                                selected: i == widget.index,
                                onTap: () => widget.onChanged(i),
                                child: Center(
                                  child: Text(
                                    label,
                                    style: TextStyle(
                                      color: i == widget.index
                                          ? Nova.text
                                          : Nova.secondary,
                                      fontSize: 14,
                                      fontWeight: i == widget.index
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
