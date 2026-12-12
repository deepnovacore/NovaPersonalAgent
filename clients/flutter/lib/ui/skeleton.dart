import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'motion.dart';
import 'theme.dart';

/// A soft band of light sweeping across placeholder shapes, the way content
/// on its way in is shown everywhere in the app (profile, knowledge card,
/// timeline). Every shimmer on screen reads the same wall clock, so several
/// skeletons sweep in step instead of each on its own beat.
///
/// It never loops under Reduce Motion, nor in widget tests (where an endless
/// animation would make `pumpAndSettle` hang and results non-deterministic):
/// there the shapes simply hold still.
class NovaShimmer extends StatefulWidget {
  const NovaShimmer({super.key, required this.child});
  final Widget child;

  /// Off under `flutter test`; a test may turn it on to check the sweep.
  @visibleForTesting
  static bool enabled = !Platform.environment.containsKey('FLUTTER_TEST');

  /// One sweep, edge to edge, then a short rest: a busy loop, since the
  /// content is on its way.
  static const period = NovaMotion.loopBusy;

  @override
  State<NovaShimmer> createState() => _NovaShimmerState();
}

class _NovaShimmerState extends State<NovaShimmer>
    with SingleTickerProviderStateMixin {
  // Only a frame source; the phase comes from the clock, see [_phase].
  late final AnimationController _tick = AnimationController(
    vsync: this,
    duration: NovaShimmer.period,
  );

  bool get _runs => NovaShimmer.enabled && !NovaMotion.of(context).reduced;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (NovaShimmer.enabled) {
      _tick.loop(context);
    } else {
      _tick.stop();
    }
  }

  @override
  void dispose() {
    _tick.dispose();
    super.dispose();
  }

  static double _phase() {
    final ms = NovaShimmer.period.inMilliseconds;
    return (DateTime.now().millisecondsSinceEpoch % ms) / ms;
  }

  @override
  Widget build(BuildContext context) {
    if (!_runs) return widget.child;
    final light = Nova.dark
        ? Colors.white.withValues(alpha: .07)
        : Colors.white.withValues(alpha: .75);
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _tick,
        builder: (context, child) {
          // The band travels from well left of the box to well right of it,
          // so it enters and leaves fully rather than popping in.
          final x = -2.2 + 4.4 * _phase();
          return ShaderMask(
            blendMode: BlendMode.srcATop,
            shaderCallback: (rect) => LinearGradient(
              begin: Alignment(x - 1, -.3),
              end: Alignment(x + 1, .3),
              colors: [
                light.withValues(alpha: 0),
                light,
                light.withValues(alpha: 0),
              ],
              stops: const [.3, .5, .7],
            ).createShader(rect),
            child: child,
          );
        },
        child: widget.child,
      ),
    );
  }
}

/// A rounded placeholder block.
class NovaSkeletonBlock extends StatelessWidget {
  const NovaSkeletonBlock({
    super.key,
    this.width,
    required this.height,
    this.radius = 6,
    this.color,
  });
  final double? width;
  final double height, radius;
  final Color? color;
  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: color ?? Nova.cellPressed,
      borderRadius: BorderRadius.circular(radius),
    ),
  );
}

/// Lines of text still to come: bars of the given fractions of the width,
/// under one shimmer. Hidden from screen readers; pair it with a visible or
/// semantic busy label when the wait is the whole content.
class NovaSkeletonLines extends StatelessWidget {
  const NovaSkeletonLines({
    super.key,
    this.widths = const [1, .8, .55],
    this.height = 12,
    this.gap = 10,
    this.color,
  });
  final List<double> widths;
  final double height, gap;
  final Color? color;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: NovaShimmer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, width) in widths.indexed) ...[
            if (i > 0) SizedBox(height: gap),
            FractionallySizedBox(
              widthFactor: width,
              child: NovaSkeletonBlock(
                height: height,
                radius: height / 2,
                color: color,
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

/// 「NearSide 正在了解你」: a quiet status line for a profile that is still being
/// written. The sparkle breathes (scale and glow, a calm loop) unless Reduce
/// Motion is on or tests run; the words are what screen readers hear.
class NovaGettingToKnow extends StatefulWidget {
  const NovaGettingToKnow({super.key, required this.label});
  final String label;
  @override
  State<NovaGettingToKnow> createState() => _NovaGettingToKnowState();
}

class _NovaGettingToKnowState extends State<NovaGettingToKnow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: NovaMotion.loopCalm,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (NovaShimmer.enabled) {
      _breath.loop(context, reverse: true, rest: 1);
    } else {
      _breath
        ..stop()
        ..value = 1;
    }
  }

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = AnimatedBuilder(
      animation: _breath,
      builder: (context, child) {
        final v = NovaMotion.standard.transform(_breath.value);
        return Opacity(
          opacity: .55 + .45 * v,
          child: Transform.scale(
            scale: .86 + .14 * v,
            child: Transform.rotate(angle: .25 * (1 - v), child: child),
          ),
        );
      },
      child: Icon(LucideIcons.sparkles, size: 14, color: Nova.accent),
    );
    return Semantics(
      liveRegion: true,
      label: widget.label,
      child: ExcludeSemantics(
        child: Row(
          key: const ValueKey('nova-getting-to-know'),
          mainAxisSize: MainAxisSize.min,
          children: [
            RepaintBoundary(child: icon),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                widget.label,
                style: TextStyle(
                  color: Nova.accentInk,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
