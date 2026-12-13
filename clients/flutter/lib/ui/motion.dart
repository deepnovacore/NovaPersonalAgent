import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'glass.dart';
import 'theme.dart';

/// The app's one motion language. Every state change picks the band that
/// matches what it is, never a duration of its own:
///
/// * [press]: press, hover and colour/border changes.
/// * [quick]: icon swaps, check marks, numbers, badges, menus appearing.
/// * [base]: content replaced (loading → content → error), expand and
///   collapse, notices, a new message arriving.
/// * [page]: pages, sheets and dialogs. Tab content uses [quick] as a pure
///   fade, the way iOS tabs never slide.
///
/// Leaving is faster than arriving ([exit]) and eases in, so what goes away
/// gets out of the way. Under Reduce Motion, [NovaMotion.of] keeps the fades
/// and drops every slide and scale, as the HIG asks.
abstract final class NovaMotion {
  static const press = Duration(milliseconds: 100);
  static const quick = Duration(milliseconds: 160);
  static const base = Duration(milliseconds: 240);
  static const page = Duration(milliseconds: 320);

  /// One cycle of a calm loop: breathing, an idle glow, a listening ring.
  static const loopCalm = Duration(milliseconds: 1600);

  /// One cycle of a busy loop: typing dots, a working shimmer, a spinner
  /// that says "still on it".
  static const loopBusy = Duration(milliseconds: 1200);

  /// Standard: things that change in place (colour, press).
  static const standard = Cubic(0.2, 0, 0, 1);

  /// Emphasized out: things that arrive or move into place.
  static const enter = Cubic(0.16, 1, 0.3, 1);

  /// Things that leave.
  static const leave = Cubic(0.4, 0, 1, 1);

  /// How long leaving takes for an arrival of [d].
  static Duration exit(Duration d) =>
      Duration(microseconds: (d.inMicroseconds * 0.7).round());

  /// The distance something travels when it arrives: small, so it reads as
  /// "came from here" without a trip across the screen.
  static const rise = 6.0;

  /// The smallest scale anything arrives from.
  static const settleScale = 0.96;

  /// Released after a drag: close to critically damped, a hint of bounce.
  static final release = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 380,
    ratio: 0.86,
  );

  /// Glass moving into place (the tab bar's droplet, a key budding out of the
  /// composer): springier than [release], a visible settle.
  static final glass = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 300,
    ratio: 0.72,
  );

  static NovaMotionScope of(BuildContext context) => NovaMotionScope(
    reduced: MediaQuery.maybeDisableAnimationsOf(context) ?? false,
  );
}

/// [NovaMotion] read against the current Reduce Motion setting.
@immutable
class NovaMotionScope {
  const NovaMotionScope({required this.reduced});

  /// Reduce Motion is on: fades stay, slides and scales go.
  final bool reduced;

  Duration get press => NovaMotion.press;
  Duration get quick => NovaMotion.quick;
  Duration get base => NovaMotion.base;
  Duration get page => NovaMotion.page;

  /// Slide distance, zero under Reduce Motion.
  double get rise => reduced ? 0 : NovaMotion.rise;

  /// Arrival scale, one under Reduce Motion.
  double get settleScale => reduced ? 1 : NovaMotion.settleScale;

  /// Loops (breathing, shimmer) hold still under Reduce Motion.
  bool get loops => !reduced;
}

/// Swaps one child for the next with a crossfade and, unless Reduce Motion
/// is on, a small rise or scale. Use it wherever content is replaced: a
/// loading state by its result, one icon by another, a number by the next.
///
/// Give each distinct child its own [Key]. Stacked children align to
/// [alignment] so a swap never shifts the layout; [sized] also animates the
/// size between them.
class NovaSwitcher extends StatelessWidget {
  const NovaSwitcher({
    super.key,
    required this.child,
    this.duration,
    this.style = NovaSwitch.rise,
    this.alignment = Alignment.center,
    this.sized = false,
  });

  final Widget child;
  final Duration? duration;
  final NovaSwitch style;
  final Alignment alignment;
  final bool sized;

  /// For an icon or a check mark: quick, settling from a little smaller.
  const NovaSwitcher.icon({super.key, required this.child})
    : duration = NovaMotion.quick,
      style = NovaSwitch.scale,
      alignment = Alignment.center,
      sized = false;

  @override
  Widget build(BuildContext context) {
    final motion = NovaMotion.of(context);
    final d = duration ?? motion.base;
    Widget switcher = AnimatedSwitcher(
      duration: d,
      reverseDuration: NovaMotion.exit(d),
      switchInCurve: NovaMotion.enter,
      switchOutCurve: NovaMotion.leave,
      layoutBuilder: (current, previous) =>
          Stack(alignment: alignment, children: [...previous, ?current]),
      transitionBuilder: (child, animation) {
        Widget out = FadeTransition(
          opacity: animation,
          child: _Inert(animation: animation, child: child),
        );
        if (motion.reduced || style == NovaSwitch.fade) return out;
        if (style == NovaSwitch.scale) {
          return ScaleTransition(
            scale: Tween(begin: 0.8, end: 1.0).animate(animation),
            child: out,
          );
        }
        return AnimatedBuilder(
          animation: animation,
          builder: (context, child) => Transform.translate(
            offset: Offset(0, motion.rise * (1 - animation.value)),
            child: child,
          ),
          child: out,
        );
      },
      child: child,
    );
    // Under Reduce Motion the size simply snaps: no AnimatedSize at all.
    if (sized && !motion.reduced) {
      switcher = AnimatedSize(
        duration: d,
        curve: NovaMotion.enter,
        alignment: alignment,
        child: switcher,
      );
    }
    return switcher;
  }
}

enum NovaSwitch { fade, rise, scale }

/// A child on its way out: it can no longer be tapped, focused or read
/// out while it fades, so only what is arriving answers.
class _Inert extends StatefulWidget {
  const _Inert({required this.animation, required this.child});
  final Animation<double> animation;
  final Widget child;

  @override
  State<_Inert> createState() => _InertState();
}

class _InertState extends State<_Inert> {
  bool _leaving = false;

  static bool _of(AnimationStatus s) =>
      s == AnimationStatus.reverse || s == AnimationStatus.dismissed;

  void _update(AnimationStatus status) {
    final leaving = _of(status);
    if (leaving != _leaving && mounted) setState(() => _leaving = leaving);
  }

  @override
  void initState() {
    super.initState();
    _leaving = _of(widget.animation.status) && widget.animation.value < 1;
    widget.animation.addStatusListener(_update);
  }

  @override
  void didUpdateWidget(covariant _Inert oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_update);
      widget.animation.addStatusListener(_update);
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_update);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: _leaving,
    child: ExcludeFocus(
      excluding: _leaving,
      child: ExcludeSemantics(excluding: _leaving, child: widget.child),
    ),
  );
}

/// An [IndexedStack] whose pages keep their state, and which fades the new
/// page in when [trigger] changes, so a tab switch is seen rather than cut.
/// Only the arriving page animates and the one leaving is gone at once,
/// which keeps a frequent action fast. At rest it is a plain stack: an
/// opacity of one adds no layer.
class NovaFadeIndexedStack extends StatefulWidget {
  const NovaFadeIndexedStack({
    super.key,
    required this.index,
    required this.trigger,
    required this.children,
  });
  final int index;

  /// What the user switched (a tab); two tabs may share one index.
  final Object trigger;
  final List<Widget> children;

  @override
  State<NovaFadeIndexedStack> createState() => _NovaFadeIndexedStackState();
}

class _NovaFadeIndexedStackState extends State<NovaFadeIndexedStack>
    with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(
    vsync: this,
    duration: NovaMotion.quick,
    value: 1,
    animationBehavior: AnimationBehavior.preserve,
  );

  @override
  void didUpdateWidget(covariant NovaFadeIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trigger != widget.trigger) _fade.forward(from: 0.35);
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _fade,
    builder: (context, child) => Opacity(
      opacity: NovaMotion.standard.transform(_fade.value),
      child: child,
    ),
    // IndexedStack keeps hidden children animating; only the page in view
    // may tick, so a loop on a hidden tab costs no frames.
    child: IndexedStack(
      index: widget.index,
      children: [
        for (final (i, child) in widget.children.indexed)
          TickerMode(
            enabled: i == widget.index,
            child: NovaHeldMedia(held: i != widget.index, child: child),
          ),
      ],
    ),
  );
}

/// Passes the [MediaQuery] on while shown and holds the last one while
/// [held]. A page out of sight then sits out what changes on every frame of
/// an animation elsewhere (the header gliding to a new height moves the top
/// inset), and catches up in the build that shows it again.
class NovaHeldMedia extends StatefulWidget {
  const NovaHeldMedia({super.key, required this.held, required this.child});
  final bool held;
  final Widget child;

  @override
  State<NovaHeldMedia> createState() => _NovaHeldMediaState();
}

class _NovaHeldMediaState extends State<NovaHeldMedia> {
  MediaQueryData? _data;

  @override
  Widget build(BuildContext context) {
    final live = MediaQuery.of(context);
    final data = widget.held ? (_data ??= live) : (_data = live);
    return MediaQuery(data: data, child: widget.child);
  }
}

/// Arrives once: rises [NovaMotionScope.rise] and fades in over
/// [NovaMotion.base] when first built with [animate]. Rebuilds never replay
/// it, and with [animate] off it costs nothing but itself, so a list can
/// wrap every item and animate only the one that just came in.
class NovaEnter extends StatefulWidget {
  const NovaEnter({
    super.key,
    this.animate = false,
    this.claim,
    required this.child,
  });
  final bool animate;

  /// Asked once when the item mounts, instead of [animate]: lets a list
  /// hand out an arrival only once, even when a row scrolled away and back
  /// is mounted again from the same widget.
  final bool Function()? claim;
  final Widget child;

  @override
  State<NovaEnter> createState() => _NovaEnterState();
}

class _NovaEnterState extends State<NovaEnter>
    with SingleTickerProviderStateMixin {
  AnimationController? _in;
  bool _decided = false;
  double _rise = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) return;
    _decided = true;
    if (!(widget.claim?.call() ?? widget.animate)) return;
    _rise = NovaMotion.of(context).rise;
    // Preserve: under Reduce Motion the fade is the cue, so the platform
    // must not shrink it to a single frame.
    _in = AnimationController(
      vsync: this,
      duration: NovaMotion.base,
      animationBehavior: AnimationBehavior.preserve,
    )..forward();
  }

  @override
  void dispose() {
    _in?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _in;
    // The tree keeps one shape from first frame to last, so finishing never
    // remounts the child. At rest an opacity of one and a zero offset paint
    // the child directly, with no layer.
    return AnimatedBuilder(
      animation: controller ?? kAlwaysCompleteAnimation,
      builder: (context, child) {
        final t = controller == null
            ? 1.0
            : NovaMotion.enter.transform(controller.value);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, _rise * (1 - t)),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// A selection check mark: fades in place of an empty slot of its own size,
/// so choosing a row never shifts its title. Selection is frequent, so it
/// only fades; completions that deserve more use [NovaSwitcher.icon].
class NovaCheck extends StatelessWidget {
  const NovaCheck({
    super.key,
    required this.on,
    required this.icon,
    this.size = 18,
  });
  final bool on;
  final Widget icon;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    // The mark leaves the tree once faded out, so an unchecked row has no
    // check for assistive tech (or a test) to find.
    child: NovaSwitcher(
      duration: NovaMotion.quick,
      style: NovaSwitch.fade,
      child: on
          ? KeyedSubtree(key: const ValueKey(true), child: icon)
          : const SizedBox.shrink(key: ValueKey(false)),
    ),
  );
}

/// Runs a looping controller under the current Reduce Motion setting: it
/// repeats, or under Reduce Motion stops and holds still at [rest]. Call it
/// from `didChangeDependencies` (and wherever the loop is started), so
/// turning the setting on mid-loop freezes it at once.
extension NovaLoop on AnimationController {
  void loop(BuildContext context, {bool reverse = false, double rest = 0}) {
    if (NovaMotion.of(context).reduced) {
      if (isAnimating) stop();
      value = rest;
    } else if (!isAnimating) {
      repeat(reverse: reverse);
    }
  }
}

/// Press feedback for custom tappable surfaces: settles to [scale] within
/// [NovaMotion.press] of touching down and springs back with
/// [NovaMotion.release] when let go. Moving the finger past the touch slop
/// (a scroll or drag starting) cancels the press, so scrolling a list never
/// leaves a card pressed. Every change starts from where it is, so a quick
/// tap or a reversal mid-way is never a jump. Under Reduce Motion it dims to
/// 0.7 instead of scaling.
class NovaPressable extends StatefulWidget {
  const NovaPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = .97,
    this.semanticLabel,
    this.enabled = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  final String? semanticLabel;
  final bool enabled;

  @override
  State<NovaPressable> createState() => _NovaPressableState();
}

class _NovaPressableState extends State<NovaPressable>
    with SingleTickerProviderStateMixin {
  /// How far pressed: 0 at rest, 1 held. Unbounded so the release spring can
  /// overshoot a hair past rest.
  late final _press = AnimationController.unbounded(
    vsync: this,
    animationBehavior: AnimationBehavior.preserve,
  );
  int? _pointer;
  Offset _origin = Offset.zero;

  bool get _active =>
      widget.enabled && (widget.onTap != null || widget.onLongPress != null);

  void _down(PointerDownEvent event) {
    if (!_active || _pointer != null) return;
    _pointer = event.pointer;
    _origin = event.position;
    _press.animateTo(1, duration: NovaMotion.press, curve: NovaMotion.standard);
  }

  void _move(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    final slop = computeHitSlop(
      event.kind,
      MediaQuery.maybeGestureSettingsOf(context),
    );
    if ((event.position - _origin).distance > slop) _release();
  }

  void _up(PointerEvent event) {
    if (event.pointer == _pointer) _release();
  }

  void _release() {
    _pointer = null;
    if (!mounted) return;
    if (NovaMotion.of(context).reduced) {
      _press.animateTo(
        0,
        duration: NovaMotion.press,
        curve: NovaMotion.standard,
      );
      return;
    }
    _press.animateWith(
      SpringSimulation(NovaMotion.release, _press.value, 0, _press.velocity),
    );
  }

  @override
  void didUpdateWidget(covariant NovaPressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_active && _pointer != null) _release();
  }

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = NovaMotion.of(context).reduced;
    final active = _active;
    return Semantics(
      button: true,
      enabled: active,
      label: widget.semanticLabel,
      child: Listener(
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _up,
        onPointerCancel: _up,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: active ? widget.onTap : null,
          onLongPress: active ? widget.onLongPress : null,
          onTapCancel: _release,
          child: AnimatedBuilder(
            animation: _press,
            builder: (context, child) {
              final t = _press.value;
              if (reduced) {
                return Opacity(
                  opacity: (1 - .3 * t).clamp(0.0, 1.0),
                  child: child,
                );
              }
              return Transform.scale(
                scale: 1 - (1 - widget.scale) * t,
                child: child,
              );
            },
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Widens a small control's tap area to at least [min] square without
/// changing how it looks: a tap in the margin around [child] counts as
/// [onTap] too. The child keeps its own semantics and ink.
class NovaHitArea extends StatelessWidget {
  const NovaHitArea({
    super.key,
    required this.child,
    this.onTap,
    this.min = 44,
  });
  final Widget child;
  final VoidCallback? onTap;
  final double min;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    onTap: onTap,
    child: ConstrainedBox(
      constraints: BoxConstraints(minWidth: min, minHeight: min),
      child: Center(widthFactor: 1, heightFactor: 1, child: child),
    ),
  );
}

/// A small busy mark for a button or row. It spins, except under Reduce
/// Motion, where it is a still loader icon: nothing loops forever.
class NovaSpinner extends StatelessWidget {
  const NovaSpinner({
    super.key,
    this.size = 18,
    this.color,
    this.semanticLabel,
  });
  final double size;
  final Color? color;

  /// What is going on, e.g. 「正在提交」, for a screen reader.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final mark = NovaMotion.of(context).reduced
        ? Icon(
            LucideIcons.loader,
            key: const ValueKey('nova.spinner.still'),
            size: size,
            color: color,
          )
        : CircularProgressIndicator(strokeWidth: 2, color: color);
    return Semantics(
      label: semanticLabel,
      child: ExcludeSemantics(
        excluding: semanticLabel != null,
        child: SizedBox.square(
          dimension: size,
          child: Center(child: mark),
        ),
      ),
    );
  }
}

/// A number that rolls to its next value instead of flashing: tabular
/// figures so the width holds, the old value moving out vertically and the
/// new one in (up when it grows, down when it shrinks) over
/// [NovaMotion.base]. Under Reduce Motion it simply changes.
class NovaCount extends StatelessWidget {
  const NovaCount(this.value, {super.key, this.style, this.format});
  final num value;
  final TextStyle? style;
  final String Function(num)? format;

  @override
  Widget build(BuildContext context) {
    final style = (this.style ?? const TextStyle()).copyWith(
      fontFeatures: [
        ...?this.style?.fontFeatures,
        const FontFeature.tabularFigures(),
      ],
    );
    return _NovaCountRoll(
      value: value,
      style: style,
      format: format ?? (v) => '$v',
      reduced: NovaMotion.of(context).reduced,
    );
  }
}

class _NovaCountRoll extends StatefulWidget {
  const _NovaCountRoll({
    required this.value,
    required this.style,
    required this.format,
    required this.reduced,
  });
  final num value;
  final TextStyle style;
  final String Function(num) format;
  final bool reduced;

  @override
  State<_NovaCountRoll> createState() => _NovaCountRollState();
}

class _NovaCountRollState extends State<_NovaCountRoll>
    with SingleTickerProviderStateMixin {
  // Made in initState, not lazily: a count that never changed must not
  // create its controller while being disposed.
  late final AnimationController _roll;
  num? _from;

  @override
  void initState() {
    super.initState();
    _roll = AnimationController(
      vsync: this,
      duration: NovaMotion.base,
      value: 1,
    );
  }

  @override
  void didUpdateWidget(covariant _NovaCountRoll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value == widget.value) return;
    if (widget.reduced ||
        widget.format(oldWidget.value) == widget.format(widget.value)) {
      _from = null;
      _roll.value = 1;
      return;
    }
    _from = oldWidget.value;
    _roll.forward(from: 0);
  }

  @override
  void dispose() {
    _roll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Text(widget.format(widget.value), style: widget.style);
    final from = _from;
    if (from == null) return text;
    final up = widget.value > from ? 1.0 : -1.0;
    final old = ExcludeSemantics(
      child: Text(widget.format(from), style: widget.style),
    );
    return AnimatedBuilder(
      animation: _roll,
      builder: (context, _) {
        if (_roll.isCompleted) return text;
        final t = NovaMotion.standard.transform(_roll.value);
        return ClipRect(
          child: Stack(
            alignment: AlignmentDirectional.centerStart,
            children: [
              Opacity(
                opacity: 1 - t,
                child: FractionalTranslation(
                  translation: Offset(0, -up * t),
                  child: old,
                ),
              ),
              Opacity(
                opacity: t,
                child: FractionalTranslation(
                  translation: Offset(0, up * (1 - t)),
                  child: text,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Drives a [NovaShake]: [shake] plays one horizontal shake.
class NovaShakeController {
  _NovaShakeState? _state;

  /// Shakes once, about 360 ms. Under Reduce Motion nothing moves: an error
  /// always comes with words, so the shake is never the only cue.
  void shake() => _state?._shake();
}

/// Shakes its child sideways once when its [controller] asks: the "that's
/// not right" of a wrong code or a malformed email.
class NovaShake extends StatefulWidget {
  const NovaShake({
    super.key,
    required this.controller,
    required this.child,
    this.distance = 8,
  });
  final NovaShakeController controller;
  final Widget child;

  /// How far it travels each way.
  final double distance;

  static const duration = Duration(milliseconds: 360);

  @override
  State<NovaShake> createState() => _NovaShakeState();
}

class _NovaShakeState extends State<NovaShake>
    with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(
    vsync: this,
    duration: NovaShake.duration,
  );

  void _shake() {
    if (!mounted || NovaMotion.of(context).reduced) return;
    _anim.forward(from: 0);
  }

  @override
  void initState() {
    super.initState();
    widget.controller._state = this;
  }

  @override
  void didUpdateWidget(covariant NovaShake oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller._state == this) {
        oldWidget.controller._state = null;
      }
      widget.controller._state = this;
    }
  }

  @override
  void dispose() {
    if (widget.controller._state == this) widget.controller._state = null;
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _anim,
    builder: (context, child) => Transform.translate(
      // Two full swings that die out, so it settles rather than stops.
      offset: Offset(
        math.sin(_anim.value * math.pi * 4) *
            widget.distance *
            (1 - _anim.value),
        0,
      ),
      child: child,
    ),
    child: widget.child,
  );
}

/// The app's one page route: Cupertino's horizontal slide with an
/// edge-swipe back that follows the finger, on every platform.
/// [fullscreenDialog] rises from the bottom instead.
Route<T> novaRoute<T>(
  WidgetBuilder builder, {
  bool fullscreenDialog = false,
  RouteSettings? settings,
}) => CupertinoPageRoute<T>(
  builder: builder,
  fullscreenDialog: fullscreenDialog,
  settings: settings,
);

/// The app's one bottom sheet: [showModalBottomSheet] with the sheet's
/// rounded corners and surface, arriving over [NovaMotion.page] on
/// [NovaMotion.enter] and leaving faster ([NovaMotion.exit]) on
/// [NovaMotion.leave]. Parameters mirror [showModalBottomSheet], so a call
/// moves over unchanged.
///
/// On iOS 26 a sheet on the app's sheet surface floats as Liquid Glass inset
/// from the screen's edges with a grabber, and turns opaque edge to edge once
/// its content stands tall ([NovaGlassSheet]). A sheet with a colour of its
/// own (a call's dark sheet) keeps it.
Future<T?> showNovaSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = true,
  bool enableDrag = true,
  bool showDragHandle = false,
  bool isDismissible = true,
  bool useRootNavigator = false,
  Color? backgroundColor,
  Color? barrierColor,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  RouteSettings? routeSettings,
}) {
  final fill = backgroundColor ?? Nova.sheet;
  final glass =
      novaGlassAvailable && (fill == Nova.sheet || fill == Nova.sheetCell);
  return showModalBottomSheet<T>(
    context: context,
    builder: glass
        ? (context) => NovaGlassSheet(
            fill: fill,
            // Where the sheet asked for one, as on dev; a sheet drawing its
            // own (a draggable reader) is not given a second.
            grabber: showDragHandle,
            child: builder(context),
          )
        : builder,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    enableDrag: enableDrag,
    showDragHandle: !glass && showDragHandle,
    isDismissible: isDismissible,
    useRootNavigator: useRootNavigator,
    backgroundColor: glass ? Colors.transparent : fill,
    elevation: glass ? 0 : null,
    // Lighter over the page: a floating sheet leaves more of it in view.
    barrierColor:
        barrierColor ?? (glass ? Colors.black.withValues(alpha: .12) : null),
    shape: glass
        ? const RoundedRectangleBorder()
        : shape ??
              const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(NovaRadius.sheet),
                ),
              ),
    clipBehavior: glass ? Clip.none : clipBehavior,
    constraints: constraints,
    routeSettings: routeSettings,
    sheetAnimationStyle: AnimationStyle(
      duration: NovaMotion.page,
      reverseDuration: NovaMotion.exit(NovaMotion.page),
      curve: NovaMotion.enter,
      reverseCurve: NovaMotion.leave,
    ),
  );
}

/// [spring] from rest to rest as a [Curve] over [springDuration], for the
/// implicit animations (AnimatedSize, AnimatedScale) that take a curve and a
/// duration rather than a simulation.
class NovaSpringCurve extends Curve {
  NovaSpringCurve(SpringDescription spring)
    : _sim = SpringSimulation(spring, 0, 1, 0),
      _length = springDuration(spring).inMicroseconds / 1e6;
  final SpringSimulation _sim;
  final double _length;

  @override
  double transformInternal(double t) => _sim.x(t * _length);
}

/// How long [spring] takes to come within 0.2% of rest from a standstill.
Duration springDuration(SpringDescription spring) {
  final omega = math.sqrt(spring.stiffness / spring.mass);
  final zeta = spring.damping / (2 * math.sqrt(spring.stiffness * spring.mass));
  final seconds = math.log(500) / (zeta.clamp(.05, 1.0) * omega);
  return Duration(microseconds: (seconds * 1e6).round());
}

/// [spring] the way UIKit names one: the perceptual duration (the period
/// undamped, `response`) and the bounce (1 less the damping ratio), so the
/// native glass moves on the same spring as Flutter.
({double response, double bounce}) springForUIKit(SpringDescription spring) {
  final omega = math.sqrt(spring.stiffness / spring.mass);
  final zeta = spring.damping / (2 * math.sqrt(spring.stiffness * spring.mass));
  return (response: 2 * math.pi / omega, bounce: (1 - zeta).clamp(0.0, 1.0));
}

/// A glass key's answer to a finger: it swells a little as it is pressed
/// and springs back on [NovaMotion.release] when let go, the way system glass
/// controls do. It only watches the pointer; [child] still takes the tap.
/// Reduce Motion keeps it still.
class NovaPressScale extends StatefulWidget {
  const NovaPressScale({
    super.key,
    required this.child,
    this.scale = 1.1,
    this.enabled = true,
    this.highlight,
  });
  final Widget child;
  final double scale;
  final bool enabled;

  /// The key's outline: pressed, it also brightens inside it, as glass
  /// catching the light.
  final ShapeBorder? highlight;

  @override
  State<NovaPressScale> createState() => _NovaPressScaleState();
}

class _NovaPressScaleState extends State<NovaPressScale>
    with SingleTickerProviderStateMixin {
  late final _press = AnimationController.unbounded(vsync: this);

  void _down(PointerDownEvent _) {
    if (!widget.enabled || NovaMotion.of(context).reduced) return;
    _press.animateTo(1, duration: NovaMotion.press, curve: NovaMotion.standard);
  }

  void _up([PointerEvent? _]) {
    if (_press.value == 0 && !_press.isAnimating) return;
    _press.animateWith(
      SpringSimulation(NovaMotion.release, _press.value, 0, _press.velocity),
    );
  }

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _down,
    onPointerUp: _up,
    onPointerCancel: _up,
    child: AnimatedBuilder(
      animation: _press,
      builder: (context, child) {
        final t = _press.value.clamp(0.0, 1.5);
        final shape = widget.highlight;
        return Transform.scale(
          scale: 1 + (widget.scale - 1) * _press.value,
          // The same tree at rest and pressed, so the key under the finger
          // keeps its gesture.
          child: shape == null
              ? child
              : DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: ShapeDecoration(
                    shape: shape,
                    color: Colors.white.withValues(alpha: .22 * t),
                  ),
                  child: child,
                ),
        );
      },
      child: widget.child,
    ),
  );
}

/// Scrolls [controller] to [offset] the one way the app scrolls on its own:
/// [NovaMotion.base] on [NovaMotion.standard], or a jump under Reduce Motion.
/// The offset is clamped to the scroll extent.
Future<void> novaScrollTo(
  BuildContext context,
  ScrollController controller,
  double offset,
) {
  if (!controller.hasClients) return Future.value();
  final position = controller.position;
  final target = offset.clamp(
    position.minScrollExtent,
    position.maxScrollExtent,
  );
  if (NovaMotion.of(context).reduced) {
    controller.jumpTo(target);
    return Future.value();
  }
  return controller.animateTo(
    target,
    duration: NovaMotion.base,
    curve: NovaMotion.standard,
  );
}

/// [Scrollable.ensureVisible] on the app's scroll timing: [NovaMotion.base]
/// on [NovaMotion.standard], at once under Reduce Motion.
Future<void> novaEnsureVisible(BuildContext target, {double alignment = 0}) {
  final reduced = NovaMotion.of(target).reduced;
  return Scrollable.ensureVisible(
    target,
    alignment: alignment,
    duration: reduced ? Duration.zero : NovaMotion.base,
    curve: NovaMotion.standard,
  );
}

/// Something that comes and goes in a column: a row under a card, a line
/// above the composer, an attachment. Arriving, it opens its height and
/// fades in over [NovaMotion.base]; leaving, it fades out in the first half
/// and closes its height in the second, so what is left never shows a
/// half-faded row being squeezed and the content around it moves once. Once gone its child leaves the tree.
///
/// The tree keeps one shape at rest and moving, so a row that settles never
/// remounts. Under Reduce Motion the height snaps and only the fade stays.
class NovaPresence extends StatefulWidget {
  const NovaPresence({
    super.key,
    required this.visible,
    required this.child,
    this.animateIn = true,
    this.axisAlignment = -1,
  });

  final bool visible;
  final Widget child;

  /// Whether a child visible from the first build arrives or is simply
  /// there. Rows rebuilt from history pass false.
  final bool animateIn;

  /// Where the child sits while its height opens: -1 the top edge, 1 the
  /// bottom (for something that grows upward, above the composer).
  final double axisAlignment;

  @override
  State<NovaPresence> createState() => _NovaPresenceState();
}

class _NovaPresenceState extends State<NovaPresence>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: NovaMotion.base,
    value: widget.visible && !widget.animateIn ? 1 : 0,
    // The fade is the cue under Reduce Motion, so it keeps its length.
    animationBehavior: AnimationBehavior.preserve,
  );
  late final Animation<double> _size = CurvedAnimation(
    parent: _c,
    curve: NovaMotion.enter,
    // Leaving, the height holds until the fade is done, then closes.
    reverseCurve: const Interval(0, .5, curve: NovaMotion.leave),
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _c,
    curve: const Interval(.2, 1, curve: NovaMotion.enter),
    // Leaving, it is gone by halfway, before the height starts to close.
    reverseCurve: const Interval(.5, 1, curve: NovaMotion.leave),
  );
  late Widget _shown = widget.child;

  @override
  void initState() {
    super.initState();
    _c.addStatusListener(_settled);
    if (widget.visible && widget.animateIn) _c.forward();
  }

  void _settled(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant NovaPresence oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) {
      _shown = widget.child;
      if (!oldWidget.visible || _c.status == AnimationStatus.reverse) {
        _c.forward();
      }
    } else if (oldWidget.visible) {
      _c.reverse();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _c.isDismissed) return const SizedBox.shrink();
    final reduced = NovaMotion.of(context).reduced;
    return SizeTransition(
      sizeFactor: reduced ? kAlwaysCompleteAnimation : _size,
      alignment: AlignmentDirectional(-1, widget.axisAlignment),
      child: FadeTransition(
        opacity: _fade,
        child: _Inert(animation: _c, child: _shown),
      ),
    );
  }
}

/// A disclosure chevron: it turns, it never swaps for another icon. Points
/// down when closed and up when [open], over [NovaMotion.quick].
class NovaChevron extends StatelessWidget {
  const NovaChevron({
    super.key,
    required this.open,
    this.size = 16,
    this.color,
    this.closedTurns = 0,
    this.openTurns = .5,
  });
  final bool open;
  final double size;
  final Color? color;

  /// Turns when closed and when open: the defaults point down, then up; a
  /// row that opens sideways passes -.25 and 0.
  final double closedTurns;
  final double openTurns;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: open ? openTurns : closedTurns,
    duration: NovaMotion.of(context).reduced ? Duration.zero : NovaMotion.quick,
    curve: NovaMotion.standard,
    child: Icon(LucideIcons.chevronDown, size: size, color: color),
  );
}

/// The app's haptics, each with one meaning (HIG, Playing haptics), so a
/// feel always says the same thing:
///
/// * [selection]: picking, toggling, a copy that worked.
/// * [snap]: something settling into place (a window into its corner, a
///   sheet onto its detent) and a decision pressed (allow, deny).
/// * [error]: a send that failed, an error notice.
/// * [success]: work that finished while you watched.
///
/// Streaming, scrolling, tab switches and ordinary presses play none.
abstract final class NovaHaptics {
  static const _channel = MethodChannel('nova/haptics');

  static void selection() => HapticFeedback.selectionClick();
  static void snap() => HapticFeedback.lightImpact();
  static void success() => _notify('success');
  static void error() => _notify('error');

  static void _notify(String type) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      HapticFeedback.mediumImpact();
      return;
    }
    _channel.invokeMethod<void>(type).then((_) {}, onError: (_) {});
  }
}

/// Carries iOS's Reduce Motion into [MediaQueryData.disableAnimations].
///
/// iOS reports the setting as [AccessibilityFeatures.reduceMotion], while
/// [MediaQuery] (and so [NovaMotion.of] and every
/// `MediaQuery.disableAnimationsOf` in the app) reads only
/// [AccessibilityFeatures.disableAnimations], which iOS never sets. Placed
/// once at the app's root, it makes the whole motion language honour the
/// setting, and follows it when it changes while the app runs. The tree
/// keeps one shape either way, so turning it on remounts nothing.
class NovaReduceMotion extends StatefulWidget {
  const NovaReduceMotion({super.key, required this.child});
  final Widget child;

  @override
  State<NovaReduceMotion> createState() => _NovaReduceMotionState();
}

class _NovaReduceMotionState extends State<NovaReduceMotion>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    final reduce = View.of(
      context,
    ).platformDispatcher.accessibilityFeatures.reduceMotion;
    return MediaQuery(
      data: data.copyWith(disableAnimations: data.disableAnimations || reduce),
      child: widget.child,
    );
  }
}
