import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'nova_notice.dart';

/// The [PendingDelete] key of clearing conversation [id].
String conversationClearKey(String id) => 'conversation:$id';

/// A delete takes effect on screen at once and is written only after the
/// undo window: when it times out, when the next delete starts, when the
/// app goes to the background, or when the owner goes away. Undo inside the
/// window writes nothing.
///
/// Everything that loses the user's data deletes this way, with
/// [showUndo] for the notice, so every delete looks and undoes alike.
class PendingDelete extends ChangeNotifier {
  PendingDelete({this.window = defaultWindow, this.onError}) {
    _Background.instance.add(this);
  }

  /// Writes every pending delete now: before a Space is left, whose stores
  /// the writes belong to.
  static Future<void> flushAll() => Future.wait([
    for (final pending in _Background.instance._all.toList()) pending.flush(),
  ]);

  /// How long a delete can be taken back; the notice stays as long.
  static const defaultWindow = Duration(seconds: 6);

  final Duration window;

  /// Called when a delayed write fails; the item shows again. Settable, so
  /// the page showing the items can take it over from whoever made this.
  void Function(Object error)? onError;

  final _hidden = <String>{};
  final _reveal = <String>{};

  /// Deletes of each key so far: only the latest one's write shows it again.
  final _generation = <String, int>{};
  String? _key;
  Future<void> Function()? _commit;
  Timer? _timer;
  bool _disposed = false;

  /// The undo notice on screen and the key it undoes.
  Object? _notice;
  String? _noticeKey;

  /// The write under way, so a flush that finds nothing pending still waits
  /// for it.
  Future<void>? _writing;

  /// Keys hidden right now: waiting to be written or already written.
  Set<String> get hidden => Set.unmodifiable(_hidden);

  bool isHidden(String key) => _hidden.contains(key);

  /// The key still inside its undo window, if any.
  String? get pending => _key;

  /// Hides [key] and schedules [commit]; an earlier pending delete is
  /// written first. With [reveal], [key] shows again once written: for a
  /// container (a conversation) that stays and fills up anew.
  void delete(
    String key,
    Future<void> Function() commit, {
    bool reveal = false,
  }) {
    unawaited(flush());
    _generation[key] = (_generation[key] ?? 0) + 1;
    if (reveal) _reveal.add(key);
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
    _reveal.remove(key);
    _hidden.remove(key);
    _changed();
  }

  /// Writes the pending delete now; returns once it (or one already under
  /// way) is written. Writes run one after another, in the order deleted.
  Future<void> flush() async {
    final key = _key, commit = _commit;
    _timer?.cancel();
    _timer = null;
    _key = null;
    _commit = null;
    final earlier = _writing;
    if (key == null || commit == null) return earlier;
    // Its undo can no longer be taken: the notice must not offer it.
    if (_noticeKey == key) {
      NovaFloatingNotice.dismissIf(_notice);
      _notice = _noticeKey = null;
    }
    final generation = _generation[key];
    Future<void> run() async {
      if (earlier != null) await earlier;
      await _write(key, commit, generation);
    }

    final writing = _writing = run();
    await writing;
    if (identical(_writing, writing)) _writing = null;
  }

  Future<void> _write(
    String key,
    Future<void> Function() commit,
    int? generation,
  ) async {
    // The same key deleted again meanwhile stays hidden for that delete.
    bool latest() => _generation[key] == generation;
    try {
      await commit();
      if (latest() && _reveal.remove(key)) {
        _hidden.remove(key);
        _changed();
      }
    } catch (error) {
      if (latest()) {
        _reveal.remove(key);
        _hidden.remove(key);
        _changed();
      }
      onError?.call(error);
    }
  }

  /// Deletes [key] and shows the one undo notice: "[title] · 撤销" for as
  /// long as the window lasts.
  void deleteWithUndo(
    BuildContext context, {
    required String key,
    required Future<void> Function() commit,
    required String title,
    required String language,
    String? detail,
    bool reveal = false,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    delete(key, () async {
      try {
        await commit();
      } catch (_) {
        // The item is back on screen; say so where the user still is.
        if (overlay != null && overlay.mounted) {
          NovaFloatingNotice.showIn(
            overlay,
            title: language == 'zh' ? '没删掉，已放回' : 'Not deleted; it’s back',
            detail: language == 'zh' ? '稍后再试一次' : 'Try again in a moment',
            tone: NovaNoticeTone.error,
          );
        }
        rethrow;
      }
    }, reveal: reveal);
    showUndo(
      context,
      key: key,
      title: title,
      language: language,
      detail: detail,
    );
  }

  /// The undo notice for the delete of [key] already under way.
  void showUndo(
    BuildContext context, {
    required String key,
    required String title,
    required String language,
    String? detail,
    IconData icon = LucideIcons.trash2,
  }) {
    _noticeKey = key;
    _notice = NovaFloatingNotice.show(
      context,
      title: title,
      detail: detail,
      actionLabel: language == 'zh' ? '撤销' : 'Undo',
      onAction: () => undo(key),
      duration: window,
      icon: icon,
    );
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _Background.instance.remove(this);
    unawaited(flush());
    _disposed = true;
    super.dispose();
  }
}

/// Writes every pending delete when the app leaves the foreground: a phone
/// may kill it there, and a delete the user saw happen must not come back.
final class _Background with WidgetsBindingObserver {
  _Background._();
  static final instance = _Background._();

  final _all = <PendingDelete>{};
  bool _observing = false;

  void add(PendingDelete pending) {
    _all.add(pending);
    if (_observing) return;
    // No binding (a plain Dart test): nothing to observe, nothing lost.
    try {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    } catch (_) {}
  }

  void remove(PendingDelete pending) => _all.remove(pending);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive) {
      return;
    }
    for (final pending in _all.toList()) {
      unawaited(pending.flush());
    }
  }
}
