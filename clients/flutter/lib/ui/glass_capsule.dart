import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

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
/// Everywhere else it keeps the opaque `novaFloating` material. Reduce
/// Transparency needs no check here: iOS frosts its own glass for it.
bool get novaGlassAvailable => debugNovaGlass ?? _systemGlass;

/// The native glass capsule behind the home bar's keys, with the selection
/// droplet under key [selected] of [count]. It takes no touches: the Flutter
/// keys above it answer them.
class NovaGlassCapsule extends StatefulWidget {
  const NovaGlassCapsule({
    super.key,
    required this.count,
    required this.selected,
    required this.dark,
    required this.accent,
  });
  final int count, selected;
  final bool dark;
  final Color accent;

  @override
  State<NovaGlassCapsule> createState() => _NovaGlassCapsuleState();
}

class _NovaGlassCapsuleState extends State<NovaGlassCapsule> {
  MethodChannel? _channel;

  Map<String, Object> get _params => {
    'count': widget.count,
    'selected': widget.selected,
    'dark': widget.dark,
    'accent': widget.accent.toARGB32(),
  };

  @override
  void didUpdateWidget(NovaGlassCapsule old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected ||
        old.count != widget.count ||
        old.dark != widget.dark ||
        old.accent != widget.accent) {
      _channel?.invokeMethod<void>('update', _params).ignore();
    }
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: UiKitView(
      viewType: 'nova/glass/capsule',
      creationParams: _params,
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: (id) =>
          _channel = MethodChannel('nova/glass/capsule/$id'),
    ),
  );
}
