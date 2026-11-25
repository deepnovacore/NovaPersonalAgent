import 'package:flutter/foundation.dart';
import 'browser_port.dart';

/// What the browser surface is doing, as the user sees it.
enum BrowserPhase {
  /// No page is open; nothing is drawn.
  idle,

  /// The agent is reading or acting. Mint border.
  working,

  /// One action waits for "Allow once" or "Deny". Breathing orange border.
  needsConfirm,

  /// The page is handed to the user (sign-in, verification, payment).
  needsUser,

  /// The user holds the page full screen.
  takenOver,
}

/// An action the agent may not take until the user allows it once.
class BrowserConfirm {
  const BrowserConfirm({
    required this.kind,
    required this.host,
    required this.label,
  });

  /// `submit`, `new_site` or `long_query`; drives the sentence shown.
  final String kind;

  /// The site the action applies to, such as `example.com`.
  final String host;

  /// The control name or the destination, already clipped for display.
  final String label;
}

/// Everything the browser UI renders and every control it may press.
/// BrowserSession drives it; widgets only listen and call the callbacks.
class BrowserViewState extends ChangeNotifier {
  BrowserPhase _phase = BrowserPhase.idle;
  String _host = '', _title = '';
  String? _handoverReason;
  BrowserConfirm? _confirm;

  BrowserPhase get phase => _phase;

  /// Host of the current page without `www.`; empty before the first load.
  String get host => _host;
  String get title => _title;

  /// Reason code or plain sentence for [BrowserPhase.needsUser]; shown
  /// through `reasonCopy`.
  String? get handoverReason => _handoverReason;
  BrowserConfirm? get confirm => _confirm;

  /// Latest frame for the small picture; null until one arrives.
  final ValueNotifier<BrowserFrame?> frame = ValueNotifier(null);

  /// Set by BrowserSession. Null means the control is not available now.
  VoidCallback? onAllowOnce, onDeny, onTakeOver, onFinishTakeover, onStop;

  void update({
    BrowserPhase? phase,
    String? host,
    String? title,
    String? handoverReason,
    BrowserConfirm? confirm,
    bool clearConfirm = false,
    bool clearHandover = false,
  }) {
    _phase = phase ?? _phase;
    _host = host ?? _host;
    _title = title ?? _title;
    _handoverReason = clearHandover ? null : handoverReason ?? _handoverReason;
    _confirm = clearConfirm ? null : confirm ?? _confirm;
    notifyListeners();
  }

  @override
  void dispose() {
    frame.dispose();
    super.dispose();
  }
}
