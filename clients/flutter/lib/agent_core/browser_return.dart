import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Off iOS, a sign-in page opens in a Custom Tab (or the system browser) laid
/// over NearSide, which tells Dart nothing when the person backs out of it. NearSide
/// coming back to the foreground is that sign: if the redirect has still not
/// arrived a moment later, [onAbandoned] runs, the path iOS takes when its own
/// browser reports `closed`.
///
/// iOS is left alone: Safari View Controller keeps NearSide in the foreground and
/// says `closed` itself, so [watch] returns null there.
final class BrowserReturn with WidgetsBindingObserver {
  BrowserReturn._(this._onAbandoned);

  /// How long after coming back the redirect may still arrive: the browser
  /// shows the "return to NearSide" page only after the listener has answered,
  /// and a sign-in can hop out to the service's own app (Notion, ChatGPT)
  /// and back, or wait on a slow redirect, before it gets there.
  static const defaultGrace = Duration(seconds: 5);
  @visibleForTesting
  static Duration grace = defaultGrace;

  final VoidCallback _onAbandoned;
  bool _away = false;
  Timer? _timer;

  /// Starts watching; [stop] it once the sign-in has its answer.
  static BrowserReturn? watch(VoidCallback onAbandoned) {
    if (Platform.isIOS || defaultTargetPlatform == TargetPlatform.iOS) {
      return null;
    }
    final WidgetsBinding binding;
    try {
      binding = WidgetsBinding.instance;
    } catch (_) {
      return null; // No app around it (a plain Dart test).
    }
    return BrowserReturn._(onAbandoned).._start(binding);
  }

  void _start(WidgetsBinding binding) => binding.addObserver(this);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        // Only once the browser has really covered NearSide; opening it passes
        // through `inactive` first.
        _away = true;
        _timer?.cancel();
      case AppLifecycleState.resumed when _away:
        _away = false;
        _timer?.cancel();
        _timer = Timer(grace, _onAbandoned);
      default:
    }
  }

  void stop() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }
}
