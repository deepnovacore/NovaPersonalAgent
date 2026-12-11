import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'glass.dart';
import 'motion.dart';
import 'strings.dart';
import 'theme.dart';

enum NovaNoticeTone { success, error, warning, info }

/// The one in-app notice: a floating card under the top bar. A new notice
/// replaces the current one; it dismisses itself, on swipe up, or on action.
/// A notice about something that can be opened takes [onTap]: a tap
/// anywhere on the card closes it and opens that thing.
abstract final class NovaFloatingNotice {
  static const key = ValueKey('nova.notice');
  static const actionKey = ValueKey('nova.notice.action');

  /// The notice on its way out (replaced, dismissed): still drawn while it
  /// fades, but no longer "the" notice.
  static const leavingKey = ValueKey('nova.notice.leaving');

  static OverlayEntry? _entry;
  static _NoticeCardState? _card;
  static void Function([VoidCallback?, bool])? _finish;

  /// Notices replaced and still fading out. A third notice in quick
  /// succession takes the oldest away at once, so at most two overlap.
  static final _retiring = <void Function([VoidCallback?, bool])>[];

  /// Shows a notice on the root overlay, so it works from any route or sheet.
  /// Returns a handle for [dismissIf], or null when there is no overlay.
  static Object? show(
    BuildContext context, {
    required String title,
    String? detail,
    NovaNoticeTone tone = NovaNoticeTone.info,
    String? actionLabel,
    VoidCallback? onAction,
    Duration? duration,
    Key? actionButtonKey,
    VoidCallback? onClosed,
    IconData? icon,
    VoidCallback? onTap,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return null;
    return showIn(
      overlay,
      title: title,
      detail: detail,
      tone: tone,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: duration,
      actionButtonKey: actionButtonKey,
      onClosed: onClosed,
      icon: icon,
      onTap: onTap,
    );
  }

  /// [show] for a caller that must outlive its widget (a closed sheet): keep
  /// `Overlay.maybeOf(context, rootOverlay: true)` and check `mounted`.
  static Object showIn(
    OverlayState overlay, {
    required String title,
    String? detail,
    NovaNoticeTone tone = NovaNoticeTone.info,
    String? actionLabel,
    VoidCallback? onAction,
    Duration? duration,
    Key? actionButtonKey,
    VoidCallback? onClosed,
    IconData? icon,
    VoidCallback? onTap,
  }) {
    _replaceCurrent();
    late final OverlayEntry entry;
    var gone = false, inserted = false;
    void finish([VoidCallback? between, bool torn = false]) {
      if (gone) return;
      gone = true;
      _retiring.remove(finish);
      if (_entry == entry) {
        _entry = null;
        _card = null;
        _finish = null;
      }
      // Inserted is enough: an entry replaced in the frame it was shown has
      // not mounted yet and still has to come out.
      // Torn down with its overlay: nothing left to take out.
      if (inserted && !torn) {
        inserted = false;
        entry.remove();
        entry.dispose();
      }
      between?.call();
      onClosed?.call();
    }

    entry = OverlayEntry(
      builder: (_) => _NoticeCard(
        title: title,
        detail: detail,
        tone: tone,
        icon: icon,
        actionLabel: actionLabel,
        onAction: onAction,
        onTap: onTap,
        actionButtonKey: actionButtonKey ?? actionKey,
        duration:
            duration ??
            (actionLabel == null
                ? const Duration(seconds: 4)
                : const Duration(seconds: 6)),
        onGone: finish,
      ),
    );
    _entry = entry;
    _finish = finish;
    overlay.insert(entry);
    inserted = true;
    return entry;
  }

  /// Dismisses the current notice, if any.
  static void dismiss() => _card?._dismiss();

  /// Dismisses the notice [show] returned [handle] for, if still showing.
  static void dismissIf(Object? handle) {
    if (handle == null || !identical(_entry, handle)) return;
    // Not drawn yet (shown this frame): it goes without its exit.
    if (_card == null) {
      _removeNow();
    } else {
      dismiss();
    }
  }

  /// The current notice makes way for a new one: it fades out upward while
  /// the new one arrives in the same place, with no gap and no stack.
  static void _replaceCurrent() {
    for (final old in List.of(_retiring)) {
      old();
    }
    final card = _card, finish = _finish;
    // Not drawn yet (shown this frame): nothing to see leave.
    if (card == null || finish == null || !card.mounted) {
      _removeNow();
      return;
    }
    _entry = null;
    _card = null;
    _finish = null;
    _retiring.add(finish);
    card._dismiss();
  }

  static void _removeNow() {
    final finish = _finish;
    _entry = null;
    _card = null;
    _finish = null;
    finish?.call();
  }
}

class _NoticeCard extends StatefulWidget {
  const _NoticeCard({
    required this.title,
    required this.detail,
    required this.tone,
    this.icon,
    required this.actionLabel,
    required this.onAction,
    this.onTap,
    required this.actionButtonKey,
    required this.duration,
    required this.onGone,
  });

  final String title;
  final String? detail, actionLabel;
  final NovaNoticeTone tone;

  /// Replaces the tone's glyph (a bin for a delete, say).
  final IconData? icon;
  final VoidCallback? onAction;

  /// Opens what the notice is about; the whole card is the target.
  final VoidCallback? onTap;
  final void Function([VoidCallback? between, bool torn])? onGone;
  final Key actionButtonKey;
  final Duration duration;

  @override
  State<_NoticeCard> createState() => _NoticeCardState();
}

class _NoticeCardState extends State<_NoticeCard>
    with TickerProviderStateMixin {
  /// Arrival (forward) and leaving (reverse). Under Reduce Motion the fade
  /// is the whole cue, so it keeps its length.
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: NovaMotion.base,
    reverseDuration: NovaMotion.exit(NovaMotion.base),
    animationBehavior: AnimationBehavior.preserve,
  );
  late final Animation<double> _shown = CurvedAnimation(
    parent: _anim,
    curve: NovaMotion.enter,
    // Leaving starts slowly and speeds away.
    reverseCurve: NovaMotion.leave.flipped,
  );

  /// The vertical drag offset: follows the finger, then springs back (or
  /// flies off) with the release velocity.
  late final AnimationController _drag = AnimationController.unbounded(
    vsync: this,
  );

  /// Where a flung notice flies to: clear of the top of the screen.
  static const _flyTo = -160.0;
  final _content = GlobalKey();
  Timer? _timer;
  bool _leaving = false;
  bool _reduce = false;

  @override
  void initState() {
    super.initState();
    NovaFloatingNotice._card = this;
    _anim.forward();
    _timer = Timer(widget.duration, _dismiss);
    if (widget.actionLabel != null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted || _leaving) return timer.cancel();
        final total = widget.duration.inMilliseconds;
        final gone = (timer.tick * 1000).clamp(0, total);
        setState(() => _left = total == 0 ? 0 : 1 - gone / total);
      });
    }
    if (widget.tone == NovaNoticeTone.error) NovaHaptics.error();
  }

  /// A notice with an action (an undo) keeps to the deadline of the work
  /// behind it, which a held finger does not move; a plain one waits.
  bool get _pausable => widget.actionLabel == null;

  /// Restarts the time until a plain notice goes by itself.
  void _startTimer() {
    if (!_pausable) return;
    _timer?.cancel();
    _timer = Timer(widget.duration, _dismiss);
  }

  void _pauseTimer() {
    if (_pausable) _timer?.cancel();
  }

  void _stopTimers() {
    _timer?.cancel();
    _tick?.cancel();
  }

  @override
  void dispose() {
    // The overlay itself went away (a test, or the app shutting down).
    if (NovaFloatingNotice._card == this) {
      NovaFloatingNotice._entry = null;
      NovaFloatingNotice._card = null;
      NovaFloatingNotice._finish = null;
    }
    // Still owes its close (no-op when it already went the usual way).
    widget.onGone?.call(null, true);
    _stopTimers();
    _anim.dispose();
    _drag.dispose();
    super.dispose();
  }

  Future<void> _dismiss() async {
    if (_leaving) return;
    _stopTimers();
    if (!mounted) return;
    _leaving = true;
    // Asked mid-frame (a page closing in its dispose): start leaving once
    // the frame is done, when the tree may be marked again.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    setState(() {});
    await _anim.reverse().orCancel.catchError((Object _) {});
    if (!mounted) return;
    widget.onGone?.call();
  }

  void _act() => _leave(widget.onAction);

  void _open() => _leave(widget.onTap);

  /// Goes at once and runs [then] once it is gone.
  void _leave(VoidCallback? then) {
    if (_leaving) return;
    _stopTimers();
    _leaving = true;
    widget.onGone?.call(then);
  }

  void _dragStart(DragStartDetails _) {
    if (_leaving) return;
    _drag.stop();
    _pauseTimer();
  }

  void _dragUpdate(DragUpdateDetails d) {
    if (_leaving) return;
    _drag.value = (_drag.value + d.delta.dy).clamp(-80.0, 0.0);
  }

  void _dragEnd(DragEndDetails d) {
    if (_leaving) return;
    final velocity = d.velocity.pixelsPerSecond.dy;
    final away = _drag.value < -24 || velocity < -300;
    if (_reduce) {
      // No travel under Reduce Motion: back in place, or a plain fade.
      _drag.value = 0;
    } else {
      _drag.animateWith(
        SpringSimulation(
          NovaMotion.release,
          _drag.value,
          away ? _flyTo : 0,
          // Thrown up, it keeps at least an upward push; let go, it keeps
          // whatever the finger had.
          away ? velocity.clamp(-4000.0, -600.0) : velocity,
        ),
      );
    }
    if (away) {
      _dismiss();
    } else {
      _startTimer();
    }
  }

  void _dragCancel() {
    if (_leaving) return;
    _drag.value = 0;
    _startTimer();
  }

  (IconData, Color, Color) get _look => switch (widget.tone) {
    NovaNoticeTone.success => (
      Icons.check_rounded,
      Nova.ok,
      Nova.ok.withValues(alpha: 0.14),
    ),
    NovaNoticeTone.error => (
      Icons.priority_high_rounded,
      Nova.red,
      Nova.red.withValues(alpha: 0.14),
    ),
    NovaNoticeTone.warning => (
      Icons.priority_high_rounded,
      Nova.amber,
      Nova.amber.withValues(alpha: 0.16),
    ),
    NovaNoticeTone.info => (
      Icons.info_outline_rounded,
      Nova.secondary,
      Nova.cell,
    ),
  };

  /// An undo notice shows the time left as a hairline along its foot. It
  /// steps once a second rather than running every frame, so the page is
  /// idle between steps; under Reduce Motion each step is a plain cut.
  Widget _countdown(bool reduce, Widget child) {
    if (widget.actionLabel == null) return child;
    return Stack(
      children: [
        child,
        Positioned(
          left: 20,
          right: 20,
          bottom: 2,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: AnimatedFractionallySizedBox(
              key: const ValueKey('nova.notice.countdown'),
              duration: reduce ? Duration.zero : NovaMotion.page,
              curve: NovaMotion.standard,
              widthFactor: _left,
              child: Container(
                height: 1.5,
                decoration: BoxDecoration(
                  color: Nova.accent.withValues(alpha: .28),
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Timer? _tick;
  double _left = 1;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final reduce = _reduce = media.disableAnimations;
    var (toneIcon, fg, wash) = _look;
    final icon = widget.icon ?? toneIcon;
    final detail = widget.detail;
    // iOS 26: regular glass, the one material of floating chrome; the action
    // stays monochrome, leaving tinted glass to a screen's primary action.
    final glass = novaGlassAvailable;
    // On glass a coloured disc reads as a sticker: plain notes go
    // monochrome, and only warnings and errors keep their colour.
    final calm =
        widget.tone == NovaNoticeTone.success ||
        widget.tone == NovaNoticeTone.info;
    if (glass && calm) {
      fg = Nova.text;
      wash = Nova.text.withValues(alpha: .08);
    }
    final card = NovaGlass(
      radius: 20,
      fallback: BoxDecoration(
        color: Nova.dark ? Nova.cell : Nova.page,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Nova.separator, width: 0.6),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: Nova.dark ? 0.4 : 0.12),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: _countdown(
        reduce,
        Padding(
          padding: widget.actionLabel == null
              ? const EdgeInsets.fromLTRB(12, 10, 14, 10)
              : const EdgeInsets.fromLTRB(12, 6, 6, 6),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: Nova.dark && widget.tone == NovaNoticeTone.info
                      ? Nova.inset
                      : wash,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 16, color: fg),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      maxLines: detail == null || detail.isEmpty ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Nova.text,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        height: 1.3,
                      ),
                    ),
                    if (detail != null && detail.isNotEmpty)
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.tertiary,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                  ],
                ),
              ),
              if (widget.onTap != null && widget.actionLabel == null) ...[
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right_rounded,
                  key: const ValueKey('nova.notice.chevron'),
                  size: 18,
                  color: Nova.tertiary,
                ),
              ],
              if (widget.actionLabel != null) ...[
                const SizedBox(width: 8),
                GestureDetector(
                  key: widget.actionButtonKey,
                  behavior: HitTestBehavior.opaque,
                  onTap: _act,
                  child: Container(
                    constraints: const BoxConstraints(
                      minHeight: 44,
                      minWidth: 44,
                    ),
                    alignment: Alignment.center,
                    padding: EdgeInsets.symmetric(horizontal: glass ? 2 : 8),
                    // On glass the action is a translucent capsule; the hit
                    // area stays 44 points either way.
                    child: Container(
                      padding: glass
                          ? const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            )
                          : EdgeInsets.zero,
                      decoration: glass
                          ? ShapeDecoration(
                              color: Nova.text.withValues(alpha: .07),
                              shape: const StadiumBorder(),
                            )
                          : null,
                      child: Text(
                        widget.actionLabel!,
                        style: TextStyle(
                          color: glass ? Nova.text : Nova.accent,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    // Leaving, it hands the notice's key to whatever replaced it; the
    // global key keeps this card's state through the swap.
    return KeyedSubtree(
      key: _leaving ? NovaFloatingNotice.leavingKey : NovaFloatingNotice.key,
      child: Positioned(
        top: media.padding.top + 52,
        left: 12,
        right: 12,
        child: KeyedSubtree(
          key: _content,
          child: IgnorePointer(
            ignoring: _leaving,
            child: AnimatedBuilder(
              animation: Listenable.merge([_shown, _drag]),
              builder: (context, child) {
                final t = _shown.value;
                // Reduce Motion: a fade, never a move.
                final dy = reduce ? 0.0 : (1 - t) * -24 + _drag.value;
                return Opacity(
                  opacity: t.clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(0, dy),
                    child: child,
                  ),
                );
              },
              child: Material(
                type: MaterialType.transparency,
                child: Semantics(
                  liveRegion: !_leaving,
                  container: true,
                  button: widget.onTap != null,
                  // Only the arriving notice is read out.
                  excludeSemantics: _leaving,
                  child: GestureDetector(
                    key: widget.onTap == null
                        ? null
                        : const ValueKey('nova.notice.open'),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onTap == null ? null : _open,
                    onVerticalDragStart: _dragStart,
                    onVerticalDragUpdate: _dragUpdate,
                    onVerticalDragEnd: _dragEnd,
                    onVerticalDragCancel: _dragCancel,
                    child: card,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The first line of [text] with its Markdown marks taken off, for a
/// notice's one-line detail (a heading's `##`, a quote's `>`, a bullet).
String noticeLine(String text) {
  final line = text
      .split('\n')
      .map((l) => l.trim())
      .firstWhere(
        (l) =>
            l.isNotEmpty &&
            !l.startsWith('```') &&
            !RegExp(r'^([-*_]\s*){3,}$').hasMatch(l) &&
            !RegExp(r'^\|?[\s:|-]+\|?$').hasMatch(l),
        orElse: () => '',
      );
  return line
      .replaceFirst(RegExp(r'^(#{1,6}\s+|>\s*|[-*+]\s+|\d+\.\s+)'), '')
      .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1)!)
      .replaceAll(RegExp(r'\*\*|`'), '')
      .trim();
}

/// Runs an undo from a notice that may outlive its page. When the item
/// changed elsewhere in the meantime, says so on [overlay] (the root overlay,
/// captured when the action started) instead of failing silently.
void undoOrSay(
  OverlayState? overlay,
  String language,
  Future<Object?> Function() undo,
) {
  unawaited(
    undo().then<void>(
      (_) {},
      onError: (Object _) {
        if (overlay == null || !overlay.mounted) return;
        NovaFloatingNotice.showIn(
          overlay,
          title: tr(language, "It changed elsewhere; couldn't undo"),
          tone: NovaNoticeTone.error,
        );
      },
    ),
  );
}
