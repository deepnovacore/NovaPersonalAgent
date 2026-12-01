import 'dart:async';

import 'package:flutter/foundation.dart';

/// Forgetting takes effect on screen at once and is written only after the
/// undo window: when it times out, when the next forget starts, or when the
/// page goes away. Undo inside the window writes nothing.
class PendingForget extends ChangeNotifier {
  PendingForget({this.window = const Duration(seconds: 5), this.onError});

  final Duration window;

  /// Called when a delayed write fails; the item shows again.
  final void Function(Object error)? onError;

  final _hidden = <String>{};
  String? _key;
  Future<void> Function()? _commit;
  Timer? _timer;
  bool _disposed = false;

  /// Keys hidden right now: waiting to be written or already written.
  Set<String> get hidden => Set.unmodifiable(_hidden);

  /// The key still inside its undo window, if any.
  String? get pending => _key;

  /// Hides [key] and schedules [commit]; an earlier pending forget is
  /// written first.
  void forget(String key, Future<void> Function() commit) {
    unawaited(flush());
    _hidden.add(key);
    _key = key;
    _commit = commit;
    _timer = Timer(window, () => unawaited(flush()));
    _changed();
  }

  /// Brings [key] back without writing anything.
  void undo(String key) {
    if (_key != key) return;
    _timer?.cancel();
    _timer = null;
    _key = null;
    _commit = null;
    _hidden.remove(key);
    _changed();
  }

  /// Writes the pending forget now.
  Future<void> flush() async {
    final key = _key, commit = _commit;
    _timer?.cancel();
    _timer = null;
    _key = null;
    _commit = null;
    if (key == null || commit == null) return;
    try {
      await commit();
    } catch (error) {
      _hidden.remove(key);
      _changed();
      onError?.call(error);
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    unawaited(flush());
    _disposed = true;
    super.dispose();
  }
}
