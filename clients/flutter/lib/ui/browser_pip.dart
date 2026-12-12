// Layout and interaction rules follow lib/ui/virtual_screen_pip.dart, which
// adapts Mika (https://github.com/wangzan101/Mika, Apache-2.0), Copyright 2026
// wangzan101: 96/220 widths, drag-and-snap to corners, state shown by border
// glow only, auto-expand when the user is needed, reduced motion. No Mika code
// or assets are copied.
import 'motion.dart';
import 'dart:math' as math;
import '../persona/persona.dart' show named;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../browser/browser_port.dart';
import '../browser/browser_view_state.dart';
import 'appearance.dart';
import 'theme.dart';
import 'virtual_screen_pip.dart';

const _controlsHeight = 48.0;
const _pipRadius = 14.0;

bool _needsYou(BrowserPhase phase) =>
    phase == BrowserPhase.needsConfirm || phase == BrowserPhase.needsUser;

bool _drawn(BrowserPhase phase) =>
    phase != BrowserPhase.idle && phase != BrowserPhase.takenOver;

String _stateLabel(BrowserViewState state, String language) {
  final zh = language == 'zh';
  final host = state.host.isEmpty
      ? ''
      : (zh ? '：${state.host}' : ': ${state.host}');
  return switch (state.phase) {
    BrowserPhase.needsConfirm => zh ? '需要你确认$host' : 'Needs your OK$host',
    BrowserPhase.needsUser => zh ? '需要你处理$host' : 'Needs you$host',
    _ => zh ? named('NearSide 正在浏览$host') : named('NearSide is browsing$host'),
  };
}

/// Border glow only: the glow sits behind, the border is painted over the
/// clipped picture so it is never covered by the page.
Widget _glow({
  required Key key,
  required bool needs,
  required double pulse,
  required Widget child,
}) {
  final color = needs ? pipNeedsYouColor : pipWorkingColor;
  final radius = BorderRadius.circular(_pipRadius);
  // The breathing glow repaints alone, not the page under the window.
  return RepaintBoundary(
    child: DecoratedBox(
      key: key,
      decoration: BoxDecoration(
        color: Nova.page,
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: needs ? .25 + pulse * .35 : .22),
            blurRadius: needs ? 10 + pulse * 8 : 8,
          ),
        ],
      ),
      position: DecorationPosition.background,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(
            color: color.withValues(alpha: needs ? .55 + pulse * .45 : 1),
            width: needs ? 2 : 1.5,
          ),
        ),
        child: ClipRRect(borderRadius: radius, child: child),
      ),
    ),
  );
}

/// The page picture: the latest frame under a one-line site strip, or a quiet
/// placeholder before the first frame.
class _Picture extends StatelessWidget {
  const _Picture({
    required this.state,
    required this.frame,
    required this.small,
    this.stripEnd = 0,
  });
  final BrowserViewState state;
  final BrowserFrame? frame;
  final bool small;

  /// Room kept free at the strip's end (for the collapse button).
  final double stripEnd;
  @override
  Widget build(BuildContext context) {
    final host = state.host;
    final strip = small ? 22.0 : 28.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (frame == null)
          ColoredBox(
            key: const ValueKey('browser-pip-placeholder'),
            color: Nova.cell,
            child: Center(
              child: Icon(
                LucideIcons.globe,
                size: small ? 20 : 26,
                color: Nova.tertiary,
              ),
            ),
          )
        else
          Padding(
            // Under the strip the page starts, as in a real browser.
            padding: EdgeInsets.only(top: strip),
            child: pipFrame(
              frame!.jpeg,
              key: const ValueKey('browser-pip-frame'),
              alignment: Alignment.topCenter,
            ),
          ),
        if (host.isNotEmpty)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: strip,
            child: ColoredBox(
              color: Nova.page.withValues(alpha: .92),
              child: Padding(
                padding: EdgeInsets.only(
                  left: small ? 7 : 10,
                  right: math.max(small ? 6 : 10, stripEnd),
                ),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.globe,
                      size: small ? 11 : 13,
                      color: Nova.secondary,
                    ),
                    SizedBox(width: small ? 3 : 5),
                    Expanded(
                      child: Text(
                        host,
                        key: const ValueKey('browser-pip-host'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.secondary,
                          fontSize: small ? 11 : 13,
                          height: 1.1,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (host.isNotEmpty)
          Positioned(
            top: strip - .5,
            left: 0,
            right: 0,
            child: ColoredBox(
              color: Nova.separator,
              child: SizedBox(height: .5),
            ),
          ),
      ],
    );
  }
}

double _frameAspect(BrowserFrame? frame, BuildContext context) {
  final measured = frame?.aspect;
  if (measured != null && measured.isFinite && measured > 0) {
    return measured.clamp(.3, 3.0);
  }
  final size = MediaQuery.sizeOf(context);
  return size.height > 0 ? (size.width / size.height).clamp(.3, 3.0) : .5;
}

/// Floating picture of the agent browser over the chat.
///
/// Put it in a [Stack] that fills the area it may float over; it takes no
/// space and absorbs touches only on its own bounds. Drawn only while a page
/// is open and the user does not hold it full screen.
class BrowserPip extends StatefulWidget {
  const BrowserPip({
    super.key,
    required this.state,
    this.language = 'zh',
    this.visible = true,
    this.topInset = 8,
    this.bottomInset = 8,
    this.sideInset = 8,
  });
  final BrowserViewState state;
  final String language;
  final bool visible;
  final double topInset, bottomInset, sideInset;

  @override
  State<BrowserPip> createState() => _BrowserPipState();
}

class _BrowserPipState extends State<BrowserPip>
    with TickerProviderStateMixin, PipMotion {
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: NovaMotion.loopCalm,
  );
  PipCorner corner = PipCorner.bottomRight;
  Offset? dragTopLeft;
  bool expanded = false, dragging = false;
  bool _needs = false, _reduced = false, _started = false;

  /// The picture grew by itself, so it shrinks back by itself.
  bool _grewForYou = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  BrowserViewState get state => widget.state;

  @override
  void initState() {
    super.initState();
    state.addListener(_sync);
    NovaAppearance.pip.addListener(_resize);
    _sync();
    _started = true;
  }

  /// A new size from Settings snaps the window back to its corner.
  void _resize() {
    if (!mounted) return;
    pipCancelSnap();
    setState(() => dragTopLeft = null);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    // Turned on mid-snap: it lands at once.
    if (_reduced) pipCancelSnap();
    _syncBreath();
  }

  @override
  void didUpdateWidget(covariant BrowserPip old) {
    super.didUpdateWidget(old);
    if (old.state != state) {
      old.state.removeListener(_sync);
      state.addListener(_sync);
    }
    _sync();
  }

  void _sync() {
    final phase = state.phase;
    final needs = _needsYou(phase);
    // Opening a new site has no page to look at yet; the strip asks alone.
    final worthSeeing =
        needs &&
        !(phase == BrowserPhase.needsConfirm &&
            state.confirm?.kind == 'new_site');
    void show(bool value) {
      if (expanded == value) return;
      if (_started && mounted) {
        setState(() => expanded = value);
      } else {
        expanded = value;
      }
    }

    if (worthSeeing && !_needs && !expanded) {
      // The user is needed: show the big picture and the buttons.
      _grewForYou = true;
      show(true);
    } else if (!needs && _needs && _grewForYou) {
      // Answered: step back out of the way.
      _grewForYou = false;
      show(false);
    }
    if (phase == BrowserPhase.idle) {
      // The window shrinks back once it has faded out, not while it fades.
      if (pipGone) expanded = false;
      _grewForYou = false;
    }
    _needs = needs;
    _syncBreath();
    pipShow(widget.visible && _drawn(phase));
  }

  @override
  void pipDidLeave() {
    _lastFrame = null;
    if (state.phase == BrowserPhase.idle) expanded = false;
  }

  void _syncBreath() {
    if (_needs && !_reduced && !_breath.isAnimating) {
      _breath.repeat(reverse: true);
    } else if ((!_needs || _reduced) && _breath.isAnimating) {
      _breath.stop();
      _breath.value = 0;
    }
  }

  @override
  void dispose() {
    state.removeListener(_sync);
    NovaAppearance.pip.removeListener(_resize);
    _breath.dispose();
    super.dispose();
  }

  /// The user's own choice stays until they collapse it.
  void _enlarge() => setState(() {
    expanded = true;
    _grewForYou = false;
  });

  Size _size(Rect area, double aspect) {
    final controls = expanded ? _controlsHeight : 0.0;
    final size = NovaAppearance.pip.value;
    var width = math.min(expanded ? size.expanded : size.collapsed, area.width);
    // Even enlarged, the picture leaves most of the conversation in view.
    final maxPicture = math.max(
      40.0,
      math.min(area.height - controls, area.height * size.heightShare),
    );
    var picture = width / aspect;
    if (picture > maxPicture) {
      picture = maxPicture;
      width = picture * aspect;
    }
    return Size(width, picture + controls);
  }

  Offset _cornerTopLeft(PipCorner c, Rect area, Size size) => Offset(
    c == PipCorner.topLeft || c == PipCorner.bottomLeft
        ? area.left
        : area.right - size.width,
    c == PipCorner.topLeft || c == PipCorner.topRight
        ? area.top
        : area.bottom - size.height,
  );

  /// The last frame shown, kept for the fade out: the page's frame is
  /// cleared as the browser rests.
  BrowserFrame? _lastFrame;

  void _dragEnd(DragEndDetails details, Rect area, Size size) {
    if (pipLeaving) {
      setState(() {
        dragging = false;
        dragTopLeft = null;
      });
      return;
    }
    final start = dragTopLeft ?? _cornerTopLeft(corner, area, size);
    final velocity = details.velocity.pixelsPerSecond;
    final end = start + velocity * .12;
    final center = end + Offset(size.width / 2, size.height / 2);
    final right = center.dx > area.center.dx;
    final bottom = center.dy > area.center.dy;
    final next = bottom
        ? (right ? PipCorner.bottomRight : PipCorner.bottomLeft)
        : (right ? PipCorner.topRight : PipCorner.topLeft);
    pipSnapTo(start, _cornerTopLeft(next, area, size), velocity, _reduced);
    setState(() {
      corner = next;
      dragging = false;
      dragTopLeft = null;
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([state, state.frame]),
    builder: (context, _) {
      // Hidden, it stays drawn while it fades out.
      if (pipGone) return const SizedBox.shrink();
      return LayoutBuilder(
        builder: (context, constraints) {
          final area = Rect.fromLTRB(
            widget.sideInset,
            widget.topInset,
            math.max(
              widget.sideInset + 40,
              constraints.maxWidth - widget.sideInset,
            ),
            math.max(
              widget.topInset + 40,
              constraints.maxHeight - widget.bottomInset,
            ),
          );
          final live = state.frame.value;
          if (live != null) _lastFrame = live;
          final frame = live ?? (pipLeaving ? _lastFrame : null);
          final size = _size(area, _frameAspect(frame, context));
          return Stack(
            key: pipStackKey,
            children: [
              AnimatedBuilder(
                animation: pipSnapping,
                builder: (context, child) {
                  final snapped = pipSnapTopLeft(area, size);
                  final topLeft =
                      dragTopLeft ??
                      snapped ??
                      _cornerTopLeft(corner, area, size);
                  // The finger and the snap spring place it themselves; a
                  // new size or corner glides.
                  final instant = dragging || snapped != null || _reduced;
                  return AnimatedPositioned(
                    duration: instant ? Duration.zero : NovaMotion.base,
                    curve: NovaMotion.enter,
                    left: topLeft.dx,
                    top: topLeft.dy,
                    width: size.width,
                    height: size.height,
                    child: child!,
                  );
                },
                child: KeyedSubtree(
                  key: pipBodyKey,
                  child: pipPresence(
                    reduced: _reduced,
                    child: _body(frame, size, area),
                  ),
                ),
              ),
            ],
          );
        },
      );
    },
  );

  Widget _body(BrowserFrame? frame, Size size, Rect area) {
    final needs = _needsYou(state.phase);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: expanded ? null : _enlarge,
      onPanStart: (_) => setState(() {
        dragging = true;
        dragTopLeft = pipGrab(_cornerTopLeft(corner, area, size));
      }),
      onPanUpdate: (details) => setState(() {
        final next = (dragTopLeft ?? Offset.zero) + details.delta;
        dragTopLeft = Offset(
          next.dx.clamp(
            area.left,
            math.max(area.left, area.right - size.width),
          ),
          next.dy.clamp(
            area.top,
            math.max(area.top, area.bottom - size.height),
          ),
        );
      }),
      onPanEnd: (details) => _dragEnd(details, area, size),
      onPanCancel: () {
        final from = dragTopLeft;
        if (from != null) {
          pipSnapTo(
            from,
            _cornerTopLeft(corner, area, size),
            Offset.zero,
            _reduced,
          );
        }
        setState(() {
          dragging = false;
          dragTopLeft = null;
        });
      },
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: _stateLabel(state, widget.language),
        hint: expanded ? null : t('点按放大网页', 'Tap to enlarge the page'),
        button: !expanded,
        onTap: expanded ? null : _enlarge,
        child: AnimatedBuilder(
          animation: _breath,
          builder: (context, child) => _glow(
            key: ValueKey(
              needs ? 'browser-pip-needs-you' : 'browser-pip-working',
            ),
            needs: needs,
            pulse: needs && !_reduced ? _breath.value : 0,
            child: child!,
          ),
          child: Column(
            key: pipContentKey,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _Picture(
                      state: state,
                      frame: frame,
                      small: !expanded,
                      stripEnd: expanded ? 40 : 0,
                    ),
                    if (expanded) _collapse(),
                  ],
                ),
              ),
              // Opens with the window, so the picture is never squeezed by
              // a row that is already full height.
              NovaPresence(visible: expanded, child: _controls()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _collapse() => Positioned(
    top: 0,
    right: 0,
    child: Semantics(
      container: true,
      button: true,
      label: t('收起', 'Collapse'),
      excludeSemantics: true,
      onTap: () => setState(() => expanded = false),
      child: GestureDetector(
        key: const ValueKey('browser-pip-collapse'),
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => expanded = false),
        child: PipFadeIn(
          child: SizedBox(
            width: 44,
            height: 44,
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: EdgeInsets.all(3),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Color(0x14000000),
                    shape: BoxShape.circle,
                  ),
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: Icon(LucideIcons.x, size: 11, color: Nova.secondary),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _controls() => SizedBox(
    height: _controlsHeight,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Nova.page,
        border: Border(top: BorderSide(color: Nova.separator, width: .5)),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextButton(
              key: const ValueKey('browser-pip-take-over'),
              onPressed: state.onTakeOver,
              style: TextButton.styleFrom(
                foregroundColor: Nova.accent,
                minimumSize: const Size(44, _controlsHeight),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.padded,
                textStyle: const TextStyle(
                  fontFamily: 'CupertinoSystemText',
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: Text(t('我来', 'Take over')),
            ),
          ),
          if (state.onStop != null)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: _StopButton(state: state, language: widget.language),
            ),
        ],
      ),
    ),
  );
}

class _StopButton extends StatelessWidget {
  const _StopButton({required this.state, required this.language});
  final BrowserViewState state;
  final String language;
  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey('browser-pip-stop'),
    tooltip: language == 'zh' ? '停止任务' : 'Stop task',
    onPressed: state.onStop,
    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
    style: IconButton.styleFrom(
      backgroundColor: Nova.red.withValues(alpha: 0.14),
      shape: const CircleBorder(),
    ),
    icon: Icon(LucideIcons.square, size: 18, color: Nova.red),
  );
}
