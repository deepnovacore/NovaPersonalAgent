import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// The leading major version in an `operatingSystemVersion` string such as
/// `Version 26.1 (Build 23B74)`; 0 when there is none.
int osMajorVersion(String version) =>
    int.tryParse(RegExp(r'\d+').firstMatch(version)?.group(0) ?? '') ?? 0;

final bool _systemGlass =
    !kIsWeb &&
    Platform.isIOS &&
    osMajorVersion(Platform.operatingSystemVersion) >= 26;

/// Tests set this to force either material.
@visibleForTesting
bool? debugNovaGlass;

/// Whether floating chrome draws as iOS Liquid Glass: iOS 26 and later.
/// Everywhere else it keeps its opaque material. Reduce Transparency needs
/// no check here: iOS frosts its own glass for it.
bool get novaGlassAvailable => debugNovaGlass ?? _systemGlass;

/// The one material of Nova's floating chrome: native Liquid Glass behind
/// [child] on iOS 26, [fallback] everywhere else. Only controls that float
/// over scrolling content use it; content itself stays opaque.
///
/// [radius] null makes a capsule (a circle when square). [tint] gives the
/// coloured glass of a primary action. [keys] and [selected] add the tab
/// bar's selection droplet. Increase Contrast adds a hairline.
class NovaGlass extends StatelessWidget {
  const NovaGlass({
    super.key,
    required this.child,
    required this.fallback,
    this.radius,
    this.tint,
    this.keys = 0,
    this.selected = 0,
  });
  final Widget child;
  final Decoration fallback;
  final double? radius;
  final Color? tint;
  final int keys, selected;

  @override
  Widget build(BuildContext context) {
    if (!novaGlassAvailable) {
      return DecoratedBox(decoration: fallback, child: child);
    }
    final OutlinedBorder shape = radius == null
        ? const StadiumBorder()
        : RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(radius!),
          );
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: MediaQuery.highContrastOf(context)
            ? shape.copyWith(side: BorderSide(color: Nova.separator))
            : shape,
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: NovaGlassSurface(
              radius: radius,
              tint: tint,
              keys: keys,
              selected: selected,
              dark: Nova.dark,
              accent: Nova.accent,
            ),
          ),
          child,
        ],
      ),
    );
  }
}

/// The native view behind [NovaGlass]. It takes no touches: the Flutter
/// content above it answers them.
class NovaGlassSurface extends StatefulWidget {
  const NovaGlassSurface({
    super.key,
    required this.radius,
    required this.tint,
    required this.keys,
    required this.selected,
    required this.dark,
    required this.accent,
  });
  final double? radius;
  final Color? tint;
  final int keys, selected;
  final bool dark;
  final Color accent;

  @override
  State<NovaGlassSurface> createState() => _NovaGlassSurfaceState();
}

class _NovaGlassSurfaceState extends State<NovaGlassSurface> {
  MethodChannel? _channel;

  Map<String, Object?> get _params => {
    'radius': widget.radius ?? -1.0,
    'tint': widget.tint?.toARGB32(),
    'count': widget.keys,
    'selected': widget.selected,
    'dark': widget.dark,
    'accent': widget.accent.toARGB32(),
  };

  @override
  void didUpdateWidget(NovaGlassSurface old) {
    super.didUpdateWidget(old);
    if (old.radius != widget.radius ||
        old.tint != widget.tint ||
        old.keys != widget.keys ||
        old.selected != widget.selected ||
        old.dark != widget.dark ||
        old.accent != widget.accent) {
      _channel?.invokeMethod<void>('update', _params).ignore();
    }
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: UiKitView(
      viewType: 'nova/glass',
      creationParams: _params,
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: (id) => _channel = MethodChannel('nova/glass/$id'),
    ),
  );
}

/// A message bubble's material. On iOS 26 it takes the look of glass
/// without being glass: the same fill under a specular rim (bright along
/// the top edge, faint along the bottom) and a soft lift. Flutter paints it,
/// so a long conversation scrolls as before; elsewhere it is the flat bubble.
Decoration novaBubble({
  required Color color,
  required BorderRadius borderRadius,
}) => novaGlassAvailable
    ? _GlassLook(color: color, borderRadius: borderRadius, dark: Nova.dark)
    : BoxDecoration(color: color, borderRadius: borderRadius);

class _GlassLook extends Decoration {
  const _GlassLook({
    required this.color,
    required this.borderRadius,
    required this.dark,
  });
  final Color color;
  final BorderRadius borderRadius;
  final bool dark;

  @override
  bool operator ==(Object other) =>
      other is _GlassLook &&
      other.color == color &&
      other.borderRadius == borderRadius &&
      other.dark == dark;

  @override
  int get hashCode => Object.hash(color, borderRadius, dark);

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _GlassLookPainter(this);
}

class _GlassLookPainter extends BoxPainter {
  _GlassLookPainter(this.look);
  final _GlassLook look;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null || size.isEmpty) return;
    final rect = offset & size;
    final shape = look.borderRadius.toRRect(rect);
    canvas.drawRRect(
      shape.shift(const Offset(0, 2)),
      Paint()
        ..color = Colors.black.withValues(alpha: look.dark ? .28 : .06)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawRRect(shape, Paint()..color = look.color);
    // The rim: a hairline that keeps the edge on a page of the same tone,
    // then the highlight just inside it.
    canvas.drawRRect(
      shape.deflate(.3),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .6
        ..color = (look.dark ? Colors.white : Colors.black).withValues(
          alpha: look.dark ? .10 : .06,
        ),
    );
    canvas.drawRRect(
      shape.deflate(1.2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: look.dark ? .26 : .95),
            Colors.white.withValues(alpha: 0),
            Colors.white.withValues(alpha: look.dark ? .08 : .45),
          ],
          stops: const [0, .5, 1],
        ).createShader(rect),
    );
  }
}
