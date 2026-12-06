import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../memory/local_memory_store.dart';
import '../memory/memory_page.dart';
import 'components.dart';
import 'home_header.dart' show HeaderKey, assistantAvatarHeroTag;
import 'glass.dart';
import 'motion.dart';
import 'nova_notice.dart';
import 'profile/pending_forget.dart';
import 'theme.dart';

export 'home_header.dart' show assistantAvatarHeroTag;

/// Size of the portrait at the top of the assistant's page.
const assistantHomeAvatarSize = 116.0;

/// The two halves of the assistant's page.
enum AssistantHomeSegment { memory, diary }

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

/// The assistant's page: back key, a large portrait with ✎ to edit the
/// persona, its name, 「记得 N 件关于你的事」, then 记忆 | 日记. The selected
/// segment's thumb slides on the release spring, the content crossfades,
/// and a horizontal swipe switches too.
class AssistantHomePage extends StatefulWidget {
  const AssistantHomePage({
    super.key,
    required this.avatar,
    required this.assistantName,
    required this.language,
    this.memory,
    this.diary,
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: TextButton(
              key: const ValueKey('assistant-home.manage-memory'),
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 44),
                foregroundColor: Nova.accentInk,
              ),
              onPressed: () => unawaited(_manageMemory(store)),
              child: Text(t('管理全部', 'Manage all')),
            ),
          ),
        ),
        Expanded(
          child: MemoryList(
            store: store,
            pending: _pending,
            language: widget.language,
            assistantName: widget.assistantName,
            onChanged: _changed,
            emptyText: t(
              '还没记住什么。聊天时说「记住……」，我就会记下来。',
              'Nothing yet. Say “remember…” in a chat and I’ll keep it.',
            ),
          ),
        ),
      ],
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

  @override
  Widget build(BuildContext context) {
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
              // iOS 26: the bar every pushed page has, back and the one
              // action as glass keys; the pencil leaves the portrait for it.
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
                    const Spacer(),
                    if (widget.onEditPersona case final edit?)
                      HeaderKey(
                        key: const ValueKey('assistant-home.edit'),
                        icon: LucideIcons.pencil,
                        tooltip: t('编辑人设', 'Edit persona'),
                        onPressed: edit,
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
            Center(
              child: SizedBox(
                width: 220,
                child: NovaPillSegments(
                  key: const ValueKey('assistant-home.segments'),
                  index: _segment.index,
                  labels: [t('记忆', 'Memory'), t('日记', 'Diary')],
                  onChanged: (i) => _select(AssistantHomeSegment.values[i]),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: NovaFadeIndexedStack(
                key: const ValueKey('assistant-home.content'),
                index: _segment.index,
                trigger: _segment,
                children: [_memory(), _diary()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 16 more than the portrait: room for the ✎'s 44 pt tap area, whose
  // 36 pt circle sits where it always did.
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
        if (!novaGlassAvailable && widget.onEditPersona != null)
          PositionedDirectional(
            end: 0,
            bottom: 0,
            child: Tooltip(
              message: t('编辑人设', 'Edit persona'),
              excludeFromSemantics: true,
              child: NovaPressable(
                key: const ValueKey('assistant-home.edit'),
                onTap: widget.onEditPersona!,
                semanticLabel: t('编辑人设', 'Edit persona'),
                child: SizedBox.square(
                  dimension: 44,
                  child: Center(
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: Nova.cell,
                        shape: BoxShape.circle,
                        border: Border.all(color: Nova.page, width: 2),
                      ),
                      child: Icon(
                        LucideIcons.pencil,
                        size: 16,
                        color: Nova.text,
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
