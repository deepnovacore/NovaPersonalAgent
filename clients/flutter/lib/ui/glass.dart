import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'motion.dart';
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
    this.enabled = true,
  });
  final Widget child;

  /// False keeps [fallback] even on iOS 26, for a widget that is glass only
  /// where it floats.
  final bool enabled;
  final Decoration fallback;
  final double? radius;
  final Color? tint;
  final int keys, selected;

  @override
  Widget build(BuildContext context) {
    if (!enabled || !novaGlassAvailable) {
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

  /// What the native view was created with: a change that lands before the
  /// view exists has no channel to go to and is sent once it does.
  Map<String, Object?>? _created;

  Map<String, Object?> get _params => {
    'radius': widget.radius ?? -1.0,
    'tint': widget.tint?.toARGB32(),
    'count': widget.keys,
    'selected': widget.selected,
    'dark': widget.dark,
    'accent': widget.accent.toARGB32(),
    'spring': _spring,
  };

  /// One list for every call, so [mapEquals] sees an unchanged spring as
  /// equal (it compares nested lists by identity).
  static final List<double> _spring = () {
    final spring = springForUIKit(NovaMotion.glass);
    return List<double>.unmodifiable([spring.response, spring.bounce]);
  }();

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

  void _viewCreated(int id) {
    final channel = _channel = MethodChannel('nova/glass/$id');
    final now = _params;
    if (!mapEquals(now, _created)) {
      channel.invokeMethod<void>('update', now).ignore();
    }
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: UiKitView(
      viewType: 'nova/glass',
      creationParams: _created ??= _params,
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _viewCreated,
    ),
  );
}
