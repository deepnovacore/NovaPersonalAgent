import 'dart:async';

import 'package:flutter/foundation.dart';

/// Forgetting takes effect on screen at once and is written only after the
/// undo window: when it times out, when the next forget starts, or when the
/// page goes away. Undo inside the window writes nothing.
class PendingForget extends ChangeNotifier {
  PendingForget({this.window = const Duration(seconds: 5), this.onError});

  final Duration window;

  /// Called when a delayed write fails; the item shows again. Settable, so
  /// the page showing the items can take it over from whoever made this.
  void Function(Object error)? onError;

  final _hidden = <String>{};
  String? _key;
  Future<void> Function()? _commit;
  Timer? _timer;
  bool _disposed = false;

  /// The write under way, so a flush that finds nothing pending still waits
  /// for it.
  Future<void>? _writing;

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

  /// Writes the pending forget now; returns once it (or one already under
  /// way) is written.
  Future<void> flush() async {
    final key = _key, commit = _commit;
    _timer?.cancel();
    _timer = null;
    _key = null;
    _commit = null;
    final earlier = _writing;
    if (key == null || commit == null) return earlier;
    // Waits for every write still under way, not only this one.
    final writing = _writing = Future.wait([
      ?earlier,
      _write(key, commit),
    ]).then((_) {});
    await writing;
    if (identical(_writing, writing)) _writing = null;
  }

  Future<void> _write(String key, Future<void> Function() commit) async {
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
