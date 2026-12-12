import '../motion.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';

/// One bubble to place: a name and how often it shows up.
typedef PhotoBubble = ({String name, int count});

/// Where a bubble sits: its center and radius inside the field.
typedef PlacedBubble = ({String name, int count, Offset center, double radius});

/// Packs [bubbles] (most frequent first) into a [size] field: the area of
/// each circle follows its count, the most frequent sits in the middle and
/// the rest spiral out around it. Deterministic, so a rebuild with the same
/// counts lays out the same way; one that does not fit is left out.
List<PlacedBubble> packBubbles(
  List<PhotoBubble> bubbles,
  Size size, {
  double gap = 4,
}) {
  if (bubbles.isEmpty || size.isEmpty) return const [];
  final top = bubbles.map((b) => b.count).reduce(math.max).clamp(1, 1 << 30);
  const minRadius = 18.0;
  // Areas follow counts; the whole set is scaled to fill about half the
  // field, and the largest never takes more than a fifth of its width.
  final shares = [
    for (final b in bubbles) math.sqrt(b.count.clamp(0, top) / top),
  ];
  final fill = math.sqrt(
    .5 *
        size.width *
        size.height /
        (math.pi * shares.fold<double>(0, (sum, s) => sum + s * s)),
  );
  final scale = math.min(fill, math.min(size.width, size.height) * .21);
  final center = size.center(Offset.zero);
  final placed = <PlacedBubble>[];
  for (final (i, bubble) in bubbles.indexed) {
    final radius = math.max(minRadius, scale * shares[i]);
    Offset? spot;
    // An Archimedean spiral out from the middle, a little flatter than round
    // so the cloud fills a wide card.
    for (var step = 0; step < 1600 && spot == null; step++) {
      final angle = step * .32;
      final distance = step * .9;
      final candidate =
          center +
          Offset(math.cos(angle) * distance, math.sin(angle) * distance * .78);
      if (candidate.dx < radius ||
          candidate.dy < radius ||
          candidate.dx > size.width - radius ||
          candidate.dy > size.height - radius) {
        continue;
      }
      if (placed.every(
        (other) =>
            (other.center - candidate).distance >= other.radius + radius + gap,
      )) {
        spot = candidate;
      }
    }
    if (spot != null) {
      placed.add((
        name: bubble.name,
        count: bubble.count,
        center: spot,
        radius: radius,
      ));
    }
  }
  return placed;
}

/// 「照片里的你」: labels as packed bubbles. The most frequent is solid NearSide
/// blue, the next few a light blue, the rest grey. A label that appears while
/// indexing runs grows in with a blue ring; the others grow with each batch.
class PhotoBubbles extends StatefulWidget {
  const PhotoBubbles({
    super.key,
    required this.bubbles,
    required this.onTap,
    this.language = 'zh',
    this.height = 292,
  });
  final List<PhotoBubble> bubbles;
  final void Function(PhotoBubble bubble) onTap;
  final String language;
  final double height;

  static const shown = 14;

  @override
  State<PhotoBubbles> createState() => _PhotoBubblesState();
}

class _PhotoBubblesState extends State<PhotoBubbles> {
  /// Names first seen after the first build, ringed until the next change.
  Set<String> _fresh = const {};
  Set<String>? _known;

  @override
  void didUpdateWidget(PhotoBubbles old) {
    super.didUpdateWidget(old);
    final names = {for (final b in widget.bubbles) b.name};
    final known = _known ?? names;
    final added = names.difference(known);
    if (added.isNotEmpty || names.length != known.length) {
      _fresh = added;
    }
    _known = names;
  }

  @override
  Widget build(BuildContext context) {
    _known ??= {for (final b in widget.bubbles) b.name};
    final zh = widget.language == 'zh';
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, widget.height);
        final placed = packBubbles(
          widget.bubbles.take(PhotoBubbles.shown).toList(),
          size,
        );
        final reduced = NovaMotion.of(context).reduced;
        return SizedBox(
          height: widget.height,
          child: Stack(
            children: [
              for (final (rank, bubble) in placed.indexed)
                AnimatedPositioned(
                  key: ValueKey('photo-bubble-${bubble.name}'),
                  duration: reduced ? Duration.zero : NovaMotion.page,
                  curve: NovaMotion.enter,
                  left: bubble.center.dx - bubble.radius,
                  top: bubble.center.dy - bubble.radius,
                  width: bubble.radius * 2,
                  height: bubble.radius * 2,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: reduced ? 1 : 0.6, end: 1),
                    duration: reduced ? Duration.zero : NovaMotion.page,
                    curve: NovaMotion.enter,
                    builder: (context, value, child) =>
                        Transform.scale(scale: value, child: child),
                    child: _bubble(
                      bubble,
                      rank,
                      placed.length,
                      fresh: _fresh.contains(bubble.name),
                      zh: zh,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _bubble(
    PlacedBubble bubble,
    int rank,
    int count, {
    required bool fresh,
    required bool zh,
  }) {
    final (background, foreground) = switch (rank) {
      0 => (Nova.accent, Nova.onAccent),
      < 4 => (Nova.wash, Nova.accentInk),
      _ when rank >= count * 2 ~/ 3 => (Nova.inset, Nova.tertiary),
      _ => (Nova.inset, Nova.secondary),
    };
    final radius = bubble.radius;
    final fontSize = (radius * .46).clamp(12.0, 30.0);
    final weight = rank == 0
        ? FontWeight.w700
        : rank < 4
        ? FontWeight.w600
        : radius > 28
        ? FontWeight.w500
        : FontWeight.w400;
    final label = bubble.name;
    final showCount = radius >= 26;
    return Semantics(
      button: true,
      label: zh ? '$label，${bubble.count} 张' : '$label, ${bubble.count} photos',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: fresh
              ? [
                  BoxShadow(color: Nova.page, spreadRadius: 2),
                  BoxShadow(color: Nova.accent, spreadRadius: 4),
                ]
              : null,
        ),
        child: Material(
          color: background,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => widget.onTap((name: bubble.name, count: bubble.count)),
            child: Padding(
              padding: EdgeInsets.all(radius * .14),
              // Large text sizes, or a bubble mid-resize, shrink the label
              // and count together instead of overflowing the circle.
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          maxLines: 1,
                          style: TextStyle(
                            color: foreground,
                            fontSize: fontSize,
                            fontWeight: weight,
                            height: 1.15,
                          ),
                        ),
                      ),
                      if (showCount)
                        Text(
                          rank == 0 && zh
                              ? '${bubble.count} 张'
                              : '${bubble.count}',
                          style: TextStyle(
                            color: foreground.withValues(alpha: .75),
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            height: 1.2,
                          ),
                        ),
                    ],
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
