import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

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
    if (sized) {
      switcher = AnimatedSize(
        duration: motion.reduced ? Duration.zero : d,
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

/// Press feedback for custom tappable surfaces: dims and settles a little
/// while held, follows the finger, and springs back when let go or when the
/// finger slides off. Interrupting is free: it always eases from where it is.
class NovaPressable extends StatefulWidget {
  const NovaPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.97,
    this.behavior = HitTestBehavior.opaque,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  final HitTestBehavior behavior;

  @override
  State<NovaPressable> createState() => _NovaPressableState();
}

class _NovaPressableState extends State<NovaPressable> {
  bool _down = false;

  void _set(bool down) {
    if (_down != down) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final motion = NovaMotion.of(context);
    final enabled = widget.onTap != null || widget.onLongPress != null;
    final down = _down && enabled;
    // Pressing in is immediate so it follows the finger; letting go eases.
    final d = down ? const Duration(milliseconds: 60) : motion.base;
    return GestureDetector(
      behavior: widget.behavior,
      onTapDown: enabled ? (_) => _set(true) : null,
      onTapUp: enabled ? (_) => _set(false) : null,
      onTapCancel: () => _set(false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedOpacity(
        duration: d,
        curve: NovaMotion.standard,
        opacity: down ? 0.72 : 1,
        child: AnimatedScale(
          duration: d,
          curve: NovaMotion.enter,
          scale: down && !motion.reduced ? widget.scale : 1,
          child: widget.child,
        ),
      ),
    );
  }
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
    child: IndexedStack(index: widget.index, children: widget.children),
  );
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
