import 'dart:async';

import 'package:flutter/material.dart';

import 'glass.dart';
import 'motion.dart';
import 'strings.dart';
import 'theme.dart';

enum NovaNoticeTone { success, error, warning, info }

/// The one in-app notice: a floating card under the top bar. A new notice
/// replaces the current one; it dismisses itself, on swipe up, or on action.
abstract final class NovaFloatingNotice {
  static const key = ValueKey('nova.notice');
  static const actionKey = ValueKey('nova.notice.action');

  static OverlayEntry? _entry;
  static _NoticeCardState? _card;
  static void Function([VoidCallback?])? _finish;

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
  }) {
    _removeNow();
    late final OverlayEntry entry;
    var gone = false, inserted = false;
    void finish([VoidCallback? between]) {
      if (gone) return;
      gone = true;
      if (_entry == entry) {
        _entry = null;
        _card = null;
        _finish = null;
      }
      // Inserted is enough: an entry replaced in the frame it was shown has
      // not mounted yet and still has to come out.
      if (inserted) {
        inserted = false;
        entry.remove();
        entry.dispose();
      }
      between?.call();
      onClosed?.call();
    }

    entry = OverlayEntry(
      builder: (_) => _NoticeCard(
        key: key,
        title: title,
        detail: detail,
        tone: tone,
        icon: icon,
        actionLabel: actionLabel,
        onAction: onAction,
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
    super.key,
    required this.title,
    required this.detail,
    required this.tone,
    this.icon,
    required this.actionLabel,
    required this.onAction,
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
  final void Function([VoidCallback? between])? onGone;
  final Key actionButtonKey;
  final Duration duration;

  @override
  State<_NoticeCard> createState() => _NoticeCardState();
}

class _NoticeCardState extends State<_NoticeCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: NovaMotion.base,
    reverseDuration: NovaMotion.exit(NovaMotion.base),
  );
  Timer? _timer;
  double _drag = 0;
  bool _leaving = false;
  bool _reduce = false;

  @override
  void initState() {
    super.initState();
    NovaFloatingNotice._card = this;
    _anim.forward();
    _timer = Timer(widget.duration, _dismiss);
  }

  @override
  void dispose() {
    // The overlay itself went away (a test, or the app shutting down).
    if (NovaFloatingNotice._card == this) {
      NovaFloatingNotice._entry = null;
      NovaFloatingNotice._card = null;
      NovaFloatingNotice._finish = null;
    }
    _timer?.cancel();
    _tick?.cancel();
    _anim.dispose();
    super.dispose();
  }

  Future<void> _dismiss() async {
    if (_leaving) return;
    _leaving = true;
    _timer?.cancel();
    if (!mounted) return;
    if (_reduce) {
      widget.onGone?.call();
      return;
    }
    await _anim.reverse().orCancel.catchError((Object _) {});
    if (!mounted) return;
    widget.onGone?.call();
  }

  void _act() {
    _timer?.cancel();
    _leaving = true;
    widget.onGone?.call(widget.onAction);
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
  /// idle between steps.
  Widget _countdown(bool reduce, Widget child) {
    if (widget.actionLabel == null || reduce) return child;
    _tick ??= Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return timer.cancel();
      final total = widget.duration.inMilliseconds;
      final gone = (timer.tick * 1000).clamp(0, total);
      setState(() => _left = total == 0 ? 0 : 1 - gone / total);
    });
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
              duration: const Duration(milliseconds: 400),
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
    return Positioned(
      top: media.padding.top + 52,
      left: 12,
      right: 12,
      child: AnimatedBuilder(
        animation: _anim,
        builder: (context, child) {
          final t = reduce ? 1.0 : NovaMotion.enter.transform(_anim.value);
          return Opacity(
            opacity: t,
            child: Transform.translate(
              offset: Offset(0, (reduce ? 0 : (1 - t) * -24) + _drag),
              child: child,
            ),
          );
        },
        child: Material(
          type: MaterialType.transparency,
          child: Semantics(
            liveRegion: true,
            container: true,
            child: GestureDetector(
              onVerticalDragUpdate: (d) =>
                  setState(() => _drag = (_drag + d.delta.dy).clamp(-80, 0)),
              onVerticalDragEnd: (d) {
                if (_drag < -24 || d.velocity.pixelsPerSecond.dy < -300) {
                  _dismiss();
                } else {
                  setState(() => _drag = 0);
                }
              },
              child: card,
            ),
          ),
        ),
      ),
    );
  }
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
