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
    this.corners,
    this.tint,
    this.keys = 0,
    this.selected = 0,
  });
  final Widget child;
  final Decoration fallback;
  final double? radius;

  /// Different radii per corner, as a message bubble's tail; overrides
  /// [radius].
  final BorderRadius? corners;
  final Color? tint;
  final int keys, selected;

  @override
  Widget build(BuildContext context) {
    if (!novaGlassAvailable) {
      return DecoratedBox(decoration: fallback, child: child);
    }
    final OutlinedBorder shape = corners != null
        ? RoundedSuperellipseBorder(borderRadius: corners!)
        : radius == null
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
              corners: corners,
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
    this.corners,
    required this.tint,
    required this.keys,
    required this.selected,
    required this.dark,
    required this.accent,
  });
  final double? radius;
  final BorderRadius? corners;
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
    'corners': switch (widget.corners) {
      final c? => [c.topLeft.x, c.topRight.x, c.bottomLeft.x, c.bottomRight.x],
      null => null,
    },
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
        old.corners != widget.corners ||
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

/// The user's bubble: rounded, with its tail at the bottom right.
const novaUserBubbleRadius = BorderRadius.only(
  topLeft: Radius.circular(NovaRadius.bubble),
  topRight: Radius.circular(NovaRadius.bubble),
  bottomLeft: Radius.circular(NovaRadius.bubble),
  bottomRight: Radius.circular(6),
);

/// The tint of the user's glass bubble: a breath of the accent.
Color get novaUserGlass => Nova.accent.withValues(alpha: Nova.dark ? .22 : .14);

/// A message bubble. On iOS 26 it is real Liquid Glass with the bubble's
/// tail corner, [tint] colouring it (the user's own words); elsewhere the
/// flat [color] bubble.
class NovaBubble extends StatelessWidget {
  const NovaBubble({
    super.key,
    required this.color,
    required this.borderRadius,
    required this.child,
    this.tint,
  });
  final Color color;
  final BorderRadius borderRadius;
  final Color? tint;
  final Widget child;

  @override
  Widget build(BuildContext context) => NovaGlass(
    fallback: BoxDecoration(color: color, borderRadius: borderRadius),
    corners: borderRadius,
    tint: tint,
    child: child,
  );
}
