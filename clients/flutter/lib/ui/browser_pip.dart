// Layout and interaction rules follow lib/ui/virtual_screen_pip.dart, which
// adapts Mika (https://github.com/wangzan101/Mika, Apache-2.0), Copyright 2026
// wangzan101: 96/220 widths, drag-and-snap to corners, state shown by border
// glow only, auto-expand when the user is needed, reduced motion. No Mika code
// or assets are copied.
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../browser/browser_port.dart';
import '../browser/browser_view_state.dart';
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
    _ => zh ? 'Nova 正在浏览$host' : 'Nova is browsing$host',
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
    with SingleTickerProviderStateMixin {
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );
  PipCorner corner = PipCorner.bottomRight;
  Offset? dragTopLeft;
  bool expanded = false, dragging = false;
  bool _needs = false, _reduced = false, _started = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  BrowserViewState get state => widget.state;

  @override
  void initState() {
    super.initState();
    state.addListener(_sync);
    _sync();
    _started = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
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
    if (needs && !_needs) {
      // The user is needed: show the big picture and the buttons.
      if (_started && mounted) {
        setState(() => expanded = true);
      } else {
        expanded = true;
      }
    }
    if (phase == BrowserPhase.idle) expanded = false;
    _needs = needs;
    _syncBreath();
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
    _breath.dispose();
    super.dispose();
  }

  Size _size(Rect area, double aspect) {
    final controls = expanded ? _controlsHeight : 0.0;
    var width = math.min(
      expanded ? pipExpandedWidth : pipCollapsedWidth,
      area.width,
    );
    final maxPicture = math.max(40.0, area.height - controls);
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

  void _dragEnd(DragEndDetails details, Rect area, Size size) {
    final start = dragTopLeft ?? _cornerTopLeft(corner, area, size);
    final end = start + details.velocity.pixelsPerSecond * .12;
    final center = end + Offset(size.width / 2, size.height / 2);
    final right = center.dx > area.center.dx;
    final bottom = center.dy > area.center.dy;
    setState(() {
      corner = bottom
          ? (right ? PipCorner.bottomRight : PipCorner.bottomLeft)
          : (right ? PipCorner.topRight : PipCorner.topLeft);
      dragging = false;
      dragTopLeft = null;
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([state, state.frame]),
    builder: (context, _) {
      if (!widget.visible || !_drawn(state.phase)) {
        return const SizedBox.shrink();
      }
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
          final frame = state.frame.value;
          final size = _size(area, _frameAspect(frame, context));
          final topLeft = dragTopLeft ?? _cornerTopLeft(corner, area, size);
          final instant = dragging || _reduced;
          return Stack(
            children: [
              AnimatedPositioned(
                duration: instant
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                left: topLeft.dx,
                top: topLeft.dy,
                width: size.width,
                height: size.height,
                child: _body(frame, size, area),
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
      onTap: expanded ? null : () => setState(() => expanded = true),
      onPanStart: (_) => setState(() {
        dragging = true;
        dragTopLeft = _cornerTopLeft(corner, area, size);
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
      onPanCancel: () => setState(() {
        dragging = false;
        dragTopLeft = null;
      }),
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: _stateLabel(state, widget.language),
        hint: expanded ? null : t('点按放大网页', 'Tap to enlarge the page'),
        button: !expanded,
        onTap: expanded ? null : () => setState(() => expanded = true),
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
              if (expanded) _controls(),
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

/// The live page as a plain block (no dragging), for the voice call's visual
/// slot. Stop lives in the call's task strip; this offers Take over only while
/// Nova works, since the attention strip carries it when the user is needed.
class BrowserPictureView extends StatefulWidget {
  const BrowserPictureView({
    super.key,
    required this.state,
    this.language = 'zh',
    this.maxWidth = 200,
    this.maxHeight = 320,
  });
  final BrowserViewState state;
  final String language;
  final double maxWidth, maxHeight;

  @override
  State<BrowserPictureView> createState() => _BrowserPictureViewState();
}

class _BrowserPictureViewState extends State<BrowserPictureView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return ListenableBuilder(
      listenable: Listenable.merge([state, state.frame]),
      builder: (context, _) {
        if (!_drawn(state.phase)) {
          if (_breath.isAnimating) _breath.stop();
          return const SizedBox.shrink();
        }
        final needs = _needsYou(state.phase);
        final reduced = MediaQuery.disableAnimationsOf(context);
        if (needs && !reduced && !_breath.isAnimating) {
          _breath.repeat(reverse: true);
        } else if ((!needs || reduced) && _breath.isAnimating) {
          _breath.stop();
          _breath.value = 0;
        }
        final frame = state.frame.value;
        final aspect = (frame?.aspect ?? .5).clamp(.3, 3.0);
        var width = widget.maxWidth;
        var height = width / aspect;
        if (height > widget.maxHeight) {
          height = widget.maxHeight;
          width = height * aspect;
        }
        return Semantics(
          container: true,
          label: _stateLabel(state, widget.language),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _breath,
                builder: (context, child) => _glow(
                  key: ValueKey(
                    needs ? 'voice-browser-needs-you' : 'voice-browser-working',
                  ),
                  needs: needs,
                  pulse: needs && !reduced ? _breath.value : 0,
                  child: child!,
                ),
                child: SizedBox(
                  key: const ValueKey('voice-browser'),
                  width: width,
                  height: height,
                  child: _Picture(
                    state: state,
                    frame: frame,
                    small: width < 150,
                  ),
                ),
              ),
              // While Nova needs the user the attention strip carries the
              // action; one Take over on screen is enough.
              if (!needs)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: TextButton(
                    key: const ValueKey('voice-browser-take-over'),
                    onPressed: state.onTakeOver,
                    child: Text(t('我来', 'Take over')),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
