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

/// The one material of NearSide's floating chrome: native Liquid Glass behind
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
    // Only the topmost page keeps native glass. On iOS, Flutter content
    // painted after a native view goes into an overlay bounded by all it
    // overlaps, and that area is cut out of the base layer for every later
    // layer (flow/view_slicer.cc). With one page's glass under another page
    // that has glass of its own, the upper page lost everything painted after
    // its own glass to a blank sheet for the whole transition. A page with a
    // route above it (sliding away under a push, or popping off) shows an
    // opaque stand-in of the same shape instead.
    //
    // Only the layer behind [child] changes: the tree keeps one shape, so a
    // push or pop never remounts the child (a composer keeps its field, a
    // key its state) and costs the transition's first frame nothing.
    final contrast = MediaQuery.highContrastOf(context);
    return _TopmostRoute(
      builder: (context, topmost) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: topmost && contrast
              ? shape.copyWith(side: BorderSide(color: Nova.separator))
              : shape,
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: topmost
                  ? NovaGlassSurface(
                      radius: radius,
                      tint: tint,
                      keys: keys,
                      selected: selected,
                      dark: Nova.dark,
                      accent: Nova.accent,
                    )
                  : DecoratedBox(
                      decoration: ShapeDecoration(
                        color: tint ?? Nova.cell,
                        shape: shape.copyWith(
                          side: BorderSide(color: Nova.separator, width: .6),
                        ),
                      ),
                    ),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

/// Whether the enclosing route is the topmost one and not on its way out:
/// a covered route reports it through [ModalRoute.isCurrent], a popping one
/// only through its animation running in reverse.
class _TopmostRoute extends StatefulWidget {
  const _TopmostRoute({required this.builder});
  final Widget Function(BuildContext context, bool topmost) builder;

  @override
  State<_TopmostRoute> createState() => _TopmostRouteState();
}

class _TopmostRouteState extends State<_TopmostRoute> {
  Animation<double>? _animation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (animation == _animation) return;
    _animation?.removeStatusListener(_changed);
    _animation = animation?..addStatusListener(_changed);
  }

  /// What the last build showed: a status change that leaves it alone
  /// rebuilds nothing.
  bool? _shown;

  bool _topmost() {
    final route = ModalRoute.of(context);
    return route == null ||
        (route.isCurrent && _animation?.status != AnimationStatus.reverse);
  }

  void _changed(AnimationStatus _) {
    if (_topmost() != _shown) setState(() {});
  }

  @override
  void dispose() {
    _animation?.removeStatusListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final topmost = _shown = _topmost();
    return widget.builder(context, topmost);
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

/// A screen's primary action floating over its content on iOS 26: a 56 pt
/// circle of NearSide-blue glass that swells under the finger, the one tinted
/// glass on its screen. Faint while [onPressed] is null.
class GlassFab extends StatelessWidget {
  const GlassFab({
    super.key,
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });
  final String tooltip;
  final VoidCallback? onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: NovaPressScale(
          enabled: enabled,
          highlight: const CircleBorder(),
          child: NovaGlass(
            fallback: const BoxDecoration(),
            tint: enabled ? Nova.accent : Nova.accent.withValues(alpha: .25),
            child: Material(
              type: MaterialType.transparency,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onPressed,
                splashFactory: NoSplash.splashFactory,
                highlightColor: Colors.transparent,
                child: SizedBox.square(
                  dimension: 56,
                  child: ExcludeSemantics(
                    child: Icon(icon, size: 26, color: Nova.onAccent),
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

/// A bottom sheet's frame on iOS 26. Short, it floats: Liquid Glass inset
/// 8 pt from the screen's edges, corners following the screen's, a grabber
/// on top, the page showing through. Once its content stands taller than
/// about three fifths of the screen it is read rather than glanced at, so it
/// settles to the screen's edges as the opaque [fill] on the release spring
/// (under Reduce Motion it just changes). Rows inside stay opaque either way:
/// content on glass is never glass itself.
class NovaGlassSheet extends StatefulWidget {
  const NovaGlassSheet({
    super.key,
    required this.child,
    required this.fill,
    this.grabber = true,
  });
  final Widget child;
  final Color fill;
  final bool grabber;

  /// The screen's corner less the inset, so the sheet's corner runs parallel.
  static const radius = 38.0;
  static const inset = 8.0;

  @override
  State<NovaGlassSheet> createState() => _NovaGlassSheetState();
}

class _NovaGlassSheetState extends State<NovaGlassSheet> {
  final _content = GlobalKey();
  bool _tall = false;

  /// Measures the content, not the frame (whose inset changes with
  /// [_tall]), and only flips past a band so a sheet resting near the line,
  /// or a drag across it, settles instead of toggling back and forth.
  void _measure() {
    if (!mounted) return;
    final height = _content.currentContext?.size?.height;
    if (height == null) return;
    final screen = MediaQuery.sizeOf(context).height;
    final tall = _tall ? height > screen * .55 : height > screen * .6;
    if (tall != _tall) setState(() => _tall = tall);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final reduced = NovaMotion.of(context).reduced;
    final duration = reduced
        ? NovaMotion.press
        : springDuration(NovaMotion.release);
    final curve = reduced
        ? NovaMotion.standard
        : NovaSpringCurve(NovaMotion.release);
    final inset = _tall ? 0.0 : NovaGlassSheet.inset;
    final media = MediaQuery.of(context);
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.grabber)
          // Flutter's own handle is a dismiss action for VoiceOver; this one
          // keeps that.
          Semantics(
            button: true,
            label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
            onTap: () => Navigator.maybePop(context),
            child: Center(
              child: Container(
                width: 36,
                height: 5,
                margin: const EdgeInsets.only(top: 6, bottom: 6),
                decoration: BoxDecoration(
                  color: Nova.tertiary.withValues(alpha: .45),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
        Flexible(
          key: _content,
          // The frame already lifts the sheet clear of the bottom edge.
          child: MediaQuery(
            data: media.copyWith(
              padding: media.padding.copyWith(
                bottom: (media.padding.bottom - inset).clamp(
                  0,
                  double.infinity,
                ),
              ),
            ),
            child: widget.child,
          ),
        ),
      ],
    );
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
        return false;
      },
      child: SizeChangedLayoutNotifier(
        child: AnimatedPadding(
          duration: duration,
          curve: curve,
          padding: EdgeInsets.fromLTRB(inset, 0, inset, inset),
          child: Stack(
            children: [
              Positioned.fill(
                child: NovaGlass(
                  fallback: const BoxDecoration(),
                  radius: NovaGlassSheet.radius,
                  child: const SizedBox.expand(),
                ),
              ),
              // Opaque once tall: drawn over the glass, so the switch is a
              // fade rather than a jump.
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: _tall ? 1 : 0,
                  duration: duration,
                  curve: NovaMotion.standard,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: widget.fill,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(NovaRadius.sheet),
                      ),
                    ),
                  ),
                ),
              ),
              ClipRRect(
                borderRadius: _tall
                    ? const BorderRadius.vertical(
                        top: Radius.circular(NovaRadius.sheet),
                      )
                    : BorderRadius.circular(NovaGlassSheet.radius),
                child: body,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
