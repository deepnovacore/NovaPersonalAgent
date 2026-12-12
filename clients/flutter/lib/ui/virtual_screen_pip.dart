// Layout and interaction rules adapted from Mika (https://github.com/wangzan101/Mika,
// Apache-2.0, commit 5f630d9), Copyright 2026 wangzan101. Modified by NearSide:
// reimplemented in Flutter on the nova/phone/frames JPEG stream (AgentPip.kt:
// 96/220 widths, drag-and-snap to corners, state shown by border glow only,
// auto-expand on takeover, reduced motion); no Mika code or assets are copied.
import 'motion.dart';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../agent/phone_run.dart';
import 'theme.dart';
import 'reason_copy.dart';
import 'nova_notice.dart';

/// Width of the small picture and of the expanded one.
const pipCollapsedWidth = 96.0;
const pipExpandedWidth = 220.0;
const _controlsHeight = 48.0;
const _pipRadius = 14.0;
Color get pipWorkingColor => Nova.accent;
Color get pipNeedsYouColor => Nova.star;

String _takeoverPrompt(PhoneRun run, String language) {
  final zh = language == 'zh';
  // The model's own words say what to do here; only a bare code is mapped.
  final reason = humanReason(
    run.takeoverReason,
    language: language,
    fallback: zh ? '需要你处理后才能继续' : 'Your help is needed to continue',
  );
  final said = reason.replaceFirst(RegExp(r'[。．.！!]+$'), '');
  return '$said${zh ? '。点“我来”接管到主屏。' : '. Tap Take over to open it on your screen.'}';
}

/// The live frame; while the run waits for the user, [prompt] says why over
/// its lower edge instead of replacing the picture.
/// A live preview frame, decoded near the size it is shown at instead of the
/// captured screen's own. The width is rounded up to a coarse step so growing
/// or shrinking the window does not decode a new size on every frame.
Widget pipFrame(
  Uint8List frame, {
  Key? key,
  AlignmentGeometry alignment = Alignment.center,
}) => LayoutBuilder(
  builder: (context, box) {
    final wanted = box.maxWidth * MediaQuery.devicePixelRatioOf(context);
    return Image.memory(
      frame,
      key: key,
      fit: BoxFit.cover,
      alignment: alignment,
      cacheWidth: wanted.isFinite && wanted > 0
          ? (wanted / 256).ceil() * 256
          : null,
      gaplessPlayback: true,
      excludeFromSemantics: true,
    );
  },
);

Widget _previewFrame(Uint8List frame, String? prompt) => Stack(
  fit: StackFit.expand,
  children: [
    pipFrame(frame),
    if (prompt != null)
      Align(
        alignment: Alignment.bottomCenter,
        child: ColoredBox(
          key: const ValueKey('pip-takeover-prompt'),
          color: const Color(0xd91d2226),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              prompt,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
        ),
      ),
  ],
);

enum PipCorner { topLeft, topRight, bottomLeft, bottomRight }

/// Time for two springs at once: done when both are.
class _SnapClock extends Simulation {
  _SnapClock(this.x0, this.y0);
  final Simulation x0, y0;
  @override
  double x(double time) => time;
  @override
  double dx(double time) => 1;
  @override
  bool isDone(double time) => x0.isDone(time) && y0.isDone(time);
}

/// The motion both floating pictures share: a window thrown into a corner on
/// a spring that keeps the release velocity, picked up again wherever it is
/// drawn, and arriving or leaving by a scale and a fade.
///
/// Wrap the window's [Stack] in [pipStackKey] and its positioned child in
/// [pipBodyKey]; feed [pipShow] the window's visibility outside of build.
mixin PipMotion<T extends StatefulWidget> on State<T>, TickerProvider {
  /// Runs the snap: its value is the time into the two springs.
  late final AnimationController _snap = AnimationController.unbounded(
    vsync: this,
  );
  late final AnimationController _presence = AnimationController(
    vsync: this,
    duration: NovaMotion.base,
    reverseDuration: NovaMotion.exit(NovaMotion.base),
    // The fade is the cue under Reduce Motion, so it keeps its length.
    animationBehavior: AnimationBehavior.preserve,
  )..addStatusListener(_presenceSettled);
  late final Animation<double> _shown = CurvedAnimation(
    parent: _presence,
    curve: NovaMotion.enter,
    reverseCurve: NovaMotion.leave.flipped,
  );
  SpringSimulation? _sx, _sy;
  final pipStackKey = GlobalKey();
  final pipBodyKey = GlobalKey();

  /// Keeps the window's content (its controls mid-animation, its picture)
  /// through a change of the glow's state key.
  final pipContentKey = GlobalKey();

  /// Listens to the snap, for whatever positions the window.
  Listenable get pipSnapping => _snap;

  /// Fully gone: nothing to draw.
  bool get pipGone => _presence.isDismissed;

  /// On its way out (or gone): a gesture begun before cannot move it.
  bool get pipLeaving =>
      _presence.status == AnimationStatus.reverse || _presence.isDismissed;

  void _presenceSettled(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(pipDidLeave);
    }
  }

  /// The window finished leaving; drop what was kept to draw it.
  void pipDidLeave() {}

  void pipShow(bool visible) {
    if (visible) {
      if (_presence.status != AnimationStatus.forward &&
          !_presence.isCompleted) {
        _presence.forward();
      }
    } else if (_presence.status != AnimationStatus.reverse &&
        !_presence.isDismissed) {
      _stopSnap();
      _presence.reverse();
    }
  }

  /// Where the snap has the window now, kept inside [area] for [size] (the
  /// spring may overshoot; the edge stops it).
  Offset? pipSnapTopLeft(Rect area, Size size) {
    final sx = _sx, sy = _sy;
    if (sx == null || sy == null) return null;
    final t = _snap.value;
    return Offset(
      sx.x(t).clamp(area.left, math.max(area.left, area.right - size.width)),
      sy.x(t).clamp(area.top, math.max(area.top, area.bottom - size.height)),
    );
  }

  /// Picks the window up where it is drawn now (mid-snap, mid-resize), not
  /// where it is headed; [fallback] when it has no layout yet.
  Offset pipGrab(Offset fallback) {
    Offset? here;
    final body = pipBodyKey.currentContext?.findRenderObject();
    final stack = pipStackKey.currentContext?.findRenderObject();
    if (body is RenderBox &&
        stack is RenderBox &&
        body.hasSize &&
        body.attached &&
        stack.attached) {
      here = body.localToGlobal(Offset.zero, ancestor: stack);
    }
    _stopSnap();
    return here ?? fallback;
  }

  void _stopSnap() {
    _snap.stop();
    _sx = _sy = null;
  }

  /// Lets go of the window: it springs from [from] into [to], x and y each
  /// keeping the release [velocity], and taps once as it lands.
  void pipSnapTo(Offset from, Offset to, Offset velocity, bool reduced) {
    _stopSnap();
    if (pipLeaving) return;
    if (reduced || from == to) {
      NovaHaptics.snap();
      return;
    }
    // A hard flick would carry it far past the corner; the edge clamp
    // flattens what is left.
    const cap = 2500.0;
    final sx = _sx = SpringSimulation(
      NovaMotion.release,
      from.dx,
      to.dx,
      velocity.dx.clamp(-cap, cap),
    );
    final sy = _sy = SpringSimulation(
      NovaMotion.release,
      from.dy,
      to.dy,
      velocity.dy.clamp(-cap, cap),
    );
    _snap.value = 0;
    _snap.animateWith(_SnapClock(sx, sy)).then((_) {
      // Only a snap that ran its course lands; a grab or a resize stops it
      // without completing this future.
      if (!mounted || _sx != sx) return;
      setState(() => _sx = _sy = null);
      NovaHaptics.snap();
    });
  }

  /// Forgets a snap in flight (the window was resized in Settings).
  void pipCancelSnap() => _stopSnap();

  /// The window arriving (scale from [NovaMotion.settleScale] and a fade) or
  /// leaving (faster, accelerating away); a fade alone under Reduce Motion.
  /// While leaving it takes no touches and says nothing.
  Widget pipPresence({required bool reduced, required Widget child}) =>
      AnimatedBuilder(
        animation: _shown,
        builder: (context, child) {
          final t = _shown.value.clamp(0.0, 1.0);
          final leaving = _presence.status == AnimationStatus.reverse;
          final scale = reduced
              ? 1.0
              : NovaMotion.settleScale + (1 - NovaMotion.settleScale) * t;
          return IgnorePointer(
            ignoring: leaving,
            child: ExcludeSemantics(
              excluding: leaving,
              child: ExcludeFocus(
                excluding: leaving,
                child: Opacity(
                  opacity: t,
                  alwaysIncludeSemantics: true,
                  child: Transform.scale(scale: scale, child: child),
                ),
              ),
            ),
          );
        },
        child: child,
      );

  @override
  void dispose() {
    _snap.dispose();
    _presence.dispose();
    super.dispose();
  }
}

/// Fades the collapse button in as the window opens, so it never pops in
/// over a picture that is still growing.
class PipFadeIn extends StatelessWidget {
  const PipFadeIn({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: NovaMotion.base,
    curve: NovaMotion.enter,
    builder: (context, t, child) => Opacity(opacity: t, child: child),
    child: child,
  );
}

/// Holds [PhonePreview] open while something on screen wants the frames and
/// the app is in the foreground; otherwise frames and `setPreview` stop.
class PreviewLease with WidgetsBindingObserver {
  PreviewLease(this.preview) {
    WidgetsBinding.instance.addObserver(this);
  }
  final PhonePreview preview;
  bool _wanted = false, _foreground = true, _held = false;

  bool get held => _held;

  set wanted(bool value) {
    _wanted = value;
    _apply();
  }

  void _apply() {
    final next = _wanted && _foreground;
    if (next == _held) return;
    _held = next;
    if (next) {
      preview.retain();
    } else {
      preview.release();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _apply();
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _wanted = false;
    _apply();
  }
}

/// Floating picture of the virtual screen while a phone task runs on it.
///
/// Put it in a [Stack] that fills the area it may float over; it takes no
/// space and absorbs touches only on its own bounds. [topInset] and
/// [bottomInset] keep it off the top bar and the composer. Frames flow (and
/// `setPreview` is on) only while it is on screen: the run is active, [visible]
/// is true and the app is in the foreground.
class VirtualScreenPip extends StatefulWidget {
  const VirtualScreenPip({
    super.key,
    required this.tracker,
    this.language = 'zh',
    this.visible = true,
    this.onStop,
    this.topInset = 8,
    this.bottomInset = 8,
    this.sideInset = 8,
  });
  final PhoneRunTracker tracker;
  final String language;
  final bool visible;

  /// Stops the whole task.
  final VoidCallback? onStop;
  final double topInset, bottomInset, sideInset;

  @override
  State<VirtualScreenPip> createState() => _VirtualScreenPipState();
}

class _VirtualScreenPipState extends State<VirtualScreenPip>
    with TickerProviderStateMixin, PipMotion {
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: NovaMotion.loopCalm,
  );
  PipCorner corner = PipCorner.bottomRight;
  Offset? dragTopLeft;
  bool expanded = false, dragging = false;
  late PreviewLease _lease = PreviewLease(tracker.preview);
  bool _needsUser = false, _reduced = false, _started = false;
  // Set from TickerMode before the first build; false while a route above
  // hides this page.
  bool _onScreen = false;
  String? _taskId;

  /// The run last shown, kept to draw the window while it leaves.
  PhoneRun? _lastRun;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  PhoneRunTracker get tracker => widget.tracker;

  @override
  void initState() {
    super.initState();
    tracker.addListener(_sync);
    _sync();
    _started = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    // Turned on mid-snap: it lands at once.
    if (_reduced) pipCancelSnap();
    _onScreen = TickerMode.valuesOf(context).enabled;
    _lease.wanted = _leaseWanted(tracker.activeVirtual);
    _syncBreath();
  }

  bool _leaseWanted(PhoneRun? run) =>
      run != null && widget.visible && _onScreen;

  @override
  void didUpdateWidget(covariant VirtualScreenPip old) {
    super.didUpdateWidget(old);
    if (old.tracker != tracker) {
      old.tracker.removeListener(_sync);
      _lease.dispose();
      _lease = PreviewLease(tracker.preview);
      tracker.addListener(_sync);
    }
    _sync();
  }

  /// Keeps the preview lease, auto-expansion and breathing in step with the
  /// run. Called outside of build.
  void _sync() {
    final run = tracker.activeVirtual;
    _lease.wanted = _leaseWanted(run);
    final needs = run?.needsUser ?? false;
    if (run?.taskId != _taskId) {
      _taskId = run?.taskId;
      _needsUser = false;
    }
    if (needs && !_needsUser) {
      // The task needs the user: show the big picture and the buttons.
      if (_started && mounted) {
        setState(() => expanded = true);
      } else {
        expanded = true;
      }
    }
    _needsUser = needs;
    _syncBreath();
    if (run != null) _lastRun = run;
    pipShow(run != null && widget.visible);
  }

  @override
  void pipDidLeave() {
    _lastRun = null;
    _lastFrame = null;
  }

  /// The last frame shown, kept for the fade out: the preview stops (and
  /// clears its frame) as soon as the run ends.
  Uint8List? _lastFrame;

  void _syncBreath() {
    if (_needsUser && !_reduced && !_breath.isAnimating) {
      _breath.repeat(reverse: true);
    } else if ((!_needsUser || _reduced) && _breath.isAnimating) {
      _breath.stop();
      _breath.value = 0;
    }
  }

  @override
  void dispose() {
    tracker.removeListener(_sync);
    _lease.dispose();
    _breath.dispose();
    super.dispose();
  }

  double _aspect(BuildContext context) {
    final measured = tracker.preview.aspect.value;
    if (measured != null && measured.isFinite && measured > 0) {
      return measured.clamp(.3, 3.0);
    }
    final size = MediaQuery.sizeOf(context);
    return size.height > 0 ? (size.width / size.height).clamp(.3, 3.0) : .5;
  }

  /// Outer size: picture at the wanted width, plus the button row when open.
  Size _size(BuildContext context, Rect area, double aspect) {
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
    if (pipLeaving) {
      setState(() {
        dragging = false;
        dragTopLeft = null;
      });
      return;
    }
    final start = dragTopLeft ?? _cornerTopLeft(corner, area, size);
    // Follow the finger 1:1, then let the release velocity decide the corner.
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

  Future<void> _command(Future<void> Function() command) async {
    await command();
    if (!mounted || !tracker.actionFailed) return;
    NovaFloatingNotice.show(
      context,
      title: t('操作没有成功，请重试。', 'That didn’t work. Try again.'),
      tone: NovaNoticeTone.error,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: tracker,
    builder: (context, _) {
      final run = tracker.activeVirtual ?? _lastRun;
      if (run == null || pipGone) return const SizedBox.shrink();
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
          final size = _size(context, area, _aspect(context));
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
                    child: _body(context, run, size, area),
                  ),
                ),
              ),
            ],
          );
        },
      );
    },
  );

  String _stateLabel(PhoneRun run) => run.takeoverActive
      ? t('你正在手机上操作', 'You are using the app')
      : run.needsUser
      ? t('需要你处理', 'Needs you')
      : t('正在手机上操作', 'Working on your phone');

  Widget _body(BuildContext context, PhoneRun run, Size size, Rect area) {
    final needs = run.needsUser;
    final color = needs ? pipNeedsYouColor : pipWorkingColor;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: expanded ? null : () => setState(() => expanded = true),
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
        label: _stateLabel(run),
        hint: expanded
            ? null
            : t('点按放大虚拟屏', 'Tap to enlarge the virtual screen'),
        button: !expanded,
        onTap: expanded ? null : () => setState(() => expanded = true),
        // The breathing glow repaints alone, not the page under the window.
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _breath,
            builder: (context, child) {
              final pulse = needs && !_reduced ? _breath.value : 0.0;
              return DecoratedBox(
                key: ValueKey(needs ? 'pip-needs-you' : 'pip-working'),
                decoration: BoxDecoration(
                  color: Nova.page,
                  borderRadius: BorderRadius.circular(_pipRadius),
                  border: Border.all(
                    color: color.withValues(
                      alpha: needs ? .55 + pulse * .45 : 1,
                    ),
                    width: needs ? 2 : 1.5,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: color.withValues(
                        alpha: needs ? .25 + pulse * .35 : .22,
                      ),
                      blurRadius: needs ? 10 + pulse * 8 : 8,
                    ),
                  ],
                ),
                child: child,
              );
            },
            child: ClipRRect(
              key: pipContentKey,
              borderRadius: BorderRadius.circular(_pipRadius - 1.5),
              child: Column(
                children: [
                  Expanded(child: _picture(run)),
                  // Opens with the window, so the picture is never
                  // squeezed by a row that is already full height.
                  NovaPresence(visible: expanded, child: _controls(run)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _picture(PhoneRun run) => Stack(
    fit: StackFit.expand,
    children: [
      ValueListenableBuilder<Uint8List?>(
        valueListenable: tracker.preview.frame,
        // A requested takeover leaves the app on its virtual display: keep
        // showing it, so the user sees what they are asked to handle.
        builder: (context, live, _) {
          if (live != null) _lastFrame = live;
          final frame = live ?? (pipLeaving ? _lastFrame : null);
          return frame == null || run.takeoverActive
              ? _placeholder(run)
              : _previewFrame(
                  frame,
                  expanded && run.needsUser
                      ? _takeoverPrompt(run, widget.language)
                      : null,
                );
        },
      ),
      if (expanded)
        Positioned(
          top: 0,
          right: 0,
          child: Semantics(
            container: true,
            button: true,
            label: t('收起', 'Collapse'),
            excludeSemantics: true,
            onTap: () => setState(() => expanded = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => expanded = false),
              child: const PipFadeIn(
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: EdgeInsets.all(6),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Color(0x99000000),
                          shape: BoxShape.circle,
                        ),
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: Icon(
                            LucideIcons.x,
                            size: 13,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );

  /// Before the first frame, while the user has the app, and for secure
  /// (black) pages the native side sends nothing.
  Widget _placeholder(PhoneRun run) => ColoredBox(
    color: const Color(0xff1d2226),
    child: Center(
      child: expanded && run.needsUser
          ? Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                run.takeoverActive
                    ? t('你正在手机上操作这个 App', 'You have the app on your phone')
                    : _takeoverPrompt(run, widget.language),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            )
          : const Icon(LucideIcons.smartphone, color: Colors.white38, size: 22),
    ),
  );

  Widget _controls(PhoneRun run) => SizedBox(
    height: _controlsHeight,
    child: ColoredBox(
      color: Nova.page,
      child: Row(
        children: [
          Expanded(
            child: run.takeoverActive
                ? TextButton(
                    key: const ValueKey('pip-hand-back'),
                    onPressed: () =>
                        _command(() => tracker.handBack(run.taskId)),
                    style: _buttonStyle(pipNeedsYouColor),
                    child: Text(t('处理好了', 'Done')),
                  )
                : TextButton(
                    key: const ValueKey('pip-take-over'),
                    onPressed: () =>
                        _command(() => tracker.takeover(run.taskId)),
                    style: _buttonStyle(Nova.accent),
                    child: Text(t('我来', 'Take over')),
                  ),
          ),
          if (widget.onStop != null)
            IconButton(
              key: const ValueKey('pip-stop'),
              tooltip: t('停止任务', 'Stop task'),
              onPressed: widget.onStop,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              style: IconButton.styleFrom(
                backgroundColor: Nova.red.withValues(alpha: 0.14),
                shape: const CircleBorder(),
              ),
              icon: Icon(LucideIcons.square, size: 18, color: Nova.red),
            ),
        ],
      ),
    ),
  );

  ButtonStyle _buttonStyle(Color color) => TextButton.styleFrom(
    foregroundColor: color,
    minimumSize: const Size(44, _controlsHeight),
    padding: const EdgeInsets.symmetric(horizontal: 8),
    tapTargetSize: MaterialTapTargetSize.padded,
    textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
  );
}

/// The live virtual screen as a plain block (no dragging), for the realtime
/// voice page. It holds the preview open for as long as it is on screen.
class VirtualScreenView extends StatefulWidget {
  const VirtualScreenView({
    super.key,
    required this.tracker,
    required this.run,
    this.language = 'zh',
    this.maxWidth = 200,
    this.maxHeight = 320,
  });
  final PhoneRunTracker tracker;
  final PhoneRun run;
  final String language;
  final double maxWidth, maxHeight;

  @override
  State<VirtualScreenView> createState() => _VirtualScreenViewState();
}

class _VirtualScreenViewState extends State<VirtualScreenView>
    with SingleTickerProviderStateMixin {
  late final PreviewLease _lease = PreviewLease(widget.tracker.preview);
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: NovaMotion.loopCalm,
  );
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A route above this page hides it: no frames for nobody.
    _lease.wanted = TickerMode.valuesOf(context).enabled;
  }

  @override
  void dispose() {
    _lease.dispose();
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final run = widget.run;
    final needs = run.needsUser;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (needs && !reduced && !_breath.isAnimating) {
      _breath.repeat(reverse: true);
    } else if ((!needs || reduced) && _breath.isAnimating) {
      _breath.stop();
      _breath.value = 0;
    }
    final color = needs ? pipNeedsYouColor : pipWorkingColor;
    final tracker = widget.tracker;
    return Semantics(
      container: true,
      label: run.takeoverActive
          ? t('你正在手机上操作', 'You are using the app')
          : needs
          ? t('需要你处理', 'Needs you')
          : t('正在手机上操作', 'Working on your phone'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder<double?>(
            valueListenable: tracker.preview.aspect,
            builder: (context, measured, _) {
              final aspect = (measured ?? .5).clamp(.3, 3.0);
              var width = widget.maxWidth;
              var height = width / aspect;
              if (height > widget.maxHeight) {
                height = widget.maxHeight;
                width = height * aspect;
              }
              return AnimatedBuilder(
                animation: _breath,
                builder: (context, child) {
                  final pulse = needs && !reduced ? _breath.value : 0.0;
                  return DecoratedBox(
                    key: ValueKey(
                      needs ? 'voice-screen-needs-you' : 'voice-screen-working',
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(_pipRadius),
                      border: Border.all(
                        color: color.withValues(
                          alpha: needs ? .55 + pulse * .45 : 1,
                        ),
                        width: needs ? 2 : 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: color.withValues(
                            alpha: needs ? .25 + pulse * .35 : .22,
                          ),
                          blurRadius: needs ? 10 + pulse * 8 : 8,
                        ),
                      ],
                    ),
                    child: child,
                  );
                },
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(_pipRadius - 1.5),
                  child: SizedBox(
                    key: const ValueKey('voice-screen'),
                    width: width,
                    height: height,
                    child: ValueListenableBuilder<Uint8List?>(
                      valueListenable: tracker.preview.frame,
                      builder: (context, frame, _) =>
                          frame == null || run.takeoverActive
                          ? ColoredBox(
                              color: const Color(0xff1d2226),
                              child: Center(
                                child: run.needsUser
                                    ? Padding(
                                        padding: const EdgeInsets.all(10),
                                        child: Text(
                                          run.takeoverActive
                                              ? t(
                                                  '你正在手机上操作这个 App',
                                                  'You have the app on your phone',
                                                )
                                              : _takeoverPrompt(
                                                  run,
                                                  widget.language,
                                                ),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 12,
                                          ),
                                        ),
                                      )
                                    : const Icon(
                                        LucideIcons.smartphone,
                                        color: Colors.white38,
                                        size: 22,
                                      ),
                              ),
                            )
                          : _previewFrame(
                              frame,
                              run.needsUser
                                  ? _takeoverPrompt(run, widget.language)
                                  : null,
                            ),
                    ),
                  ),
                ),
              );
            },
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: run.takeoverActive
                ? TextButton(
                    key: const ValueKey('voice-screen-hand-back'),
                    onPressed: () => tracker.handBack(run.taskId),
                    child: Text(t('处理好了', 'Done')),
                  )
                : TextButton(
                    key: const ValueKey('voice-screen-take-over'),
                    onPressed: () => tracker.takeover(run.taskId),
                    child: Text(t('我来', 'Take over')),
                  ),
          ),
        ],
      ),
    );
  }
}
