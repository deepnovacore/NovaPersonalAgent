import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../agent_core/background_execution.dart';
import '../context/profile_stage_events.dart';
import 'photo_index.dart';

/// The native photo tagger (`ios/Runner/PhotoInsight.swift`). Every answer
/// holds only dates, labels, place names and counts.
abstract interface class PhotoNative {
  Future<Map<String, dynamic>> status();

  /// Ids of the last [days] (newest first), ids edited since [token], and
  /// the token to pass next time.
  Future<Map<String, dynamic>> pending({String? token, int days = 90});

  /// [owner] names the indexer asking; place lookups follow only its own
  /// [setPlaces] switch.
  Future<Map<String, dynamic>> analyze(
    List<String> ids, {
    required bool places,
    required String language,
    String owner = '',
  });
  Future<bool> openPhotos();
  Future<bool> manageLimited();

  /// Calls [onChanged] when the library or the limited selection changes.
  void listen(void Function() onChanged);

  /// Stops (or allows) place lookups at once, even mid-batch, for [owner].
  Future<void> setPlaces(bool allowed, {String owner = ''});
}

class ChannelPhotoNative implements PhotoNative {
  const ChannelPhotoNative();
  static const _channel = MethodChannel('nova/photo_insight/v1');

  Future<Map<String, dynamic>> _call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    final value = await _channel.invokeMethod<Object?>(method, input);
    return value is Map ? Map<String, dynamic>.from(value) : const {};
  }

  @override
  Future<Map<String, dynamic>> status() => _call('status');
  @override
  Future<Map<String, dynamic>> pending({String? token, int days = 90}) =>
      _call('pending', {'token': ?token, 'days': days});
  @override
  Future<Map<String, dynamic>> analyze(
    List<String> ids, {
    required bool places,
    required String language,
    String owner = '',
  }) => _call('analyze', {
    'ids': ids,
    'places': places,
    'language': language,
    'owner': owner,
  });
  @override
  Future<bool> openPhotos() async =>
      await _channel.invokeMethod<bool>('openPhotos') ?? false;
  @override
  Future<bool> manageLimited() async =>
      await _channel.invokeMethod<bool>('manageLimited') ?? false;
  @override
  Future<void> setPlaces(bool allowed, {String owner = ''}) async {
    try {
      await _channel.invokeMethod<Object?>('places', {
        'allowed': allowed,
        'owner': owner,
      });
    } catch (_) {}
  }

  @override
  void listen(void Function() onChanged) =>
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'changed') onChanged();
      });
}

enum PhotoAccess {
  unavailable,
  notDetermined,
  granted,
  limited,
  denied,
  restricted,
}

PhotoAccess _access(Object? value) => switch (value) {
  'granted' => PhotoAccess.granted,
  'limited' => PhotoAccess.limited,
  'not_determined' => PhotoAccess.notDetermined,
  'denied' => PhotoAccess.denied,
  'restricted' => PhotoAccess.restricted,
  _ => PhotoAccess.unavailable,
};

/// Why indexing stopped before it was done.
enum PhotoPause { lowPower, thermal, background }

bool _onScreen() => const {
  AppLifecycleState.resumed,
  AppLifecycleState.inactive,
}.contains(WidgetsBinding.instance.lifecycleState);

/// Keeps the photo index current: the last [days] days, in small batches,
/// only while NearSide is on screen. Leaving the screen finishes the batch under
/// way (under a background lease) and stops; the next run picks up where
/// this one left off. Low power mode and a hot phone stop it too.
class PhotoIndexer extends ChangeNotifier {
  PhotoIndexer({
    required this.index,
    this.native = const ChannelPhotoNative(),
    this.language = 'zh',
    this.batch = 24,
    this.days = 90,
    bool Function()? isForeground,
    BackgroundExecution Function()? lease,
  }) : _isForeground = isForeground ?? _onScreen,
       _lease = lease ?? BackgroundExecution.new {
    native.listen(_libraryChanged);
  }

  /// A change while a run is out is picked up by one more run after it.
  bool _again = false;

  /// Library changes seen, and the last one a run has reconciled. Until it
  /// catches up, deselected photos may still be in the index, so readers
  /// get nothing ([reconciled]). It starts one behind: the selection may
  /// have shrunk while NearSide was closed, so the index loaded from disk is
  /// unread until a run has checked it against the current access.
  int _changes = 1, _reconciledChanges = 0;
  bool get reconciled => _reconciledChanges >= _changes;

  /// Treats what the index holds as unchecked and starts (or queues) a run
  /// that checks it against the current access: back on screen, or access
  /// changed. Readers get nothing until that run has pruned.
  void recheck() => _libraryChanged();

  void _libraryChanged() {
    if (_disposed) return;
    _changes++;
    _notify();
    if (running) {
      _again = true;
    } else {
      unawaited(run());
    }
  }

  /// Names this indexer to the native side, whose place switch is per owner.
  final String _owner =
      'indexer-${++_owners}-${DateTime.now().microsecondsSinceEpoch}';
  static int _owners = 0;

  final PhotoIndex index;
  final PhotoNative native;
  final String language;
  final int batch, days;
  final bool Function() _isForeground;
  final BackgroundExecution Function() _lease;

  PhotoAccess access = PhotoAccess.unavailable;
  PhotoPause? paused;

  /// Photos and videos in the window, and how many of them are still to go.
  int total = 0, remaining = 0;
  int get seen => total - remaining;
  bool get done => total > 0 && remaining == 0;

  bool get running => _run != null;
  Future<void>? _run;
  bool _stop = false, _disposed = false;

  /// The latest batch, for the line NearSide says while indexing.
  ProfileStageEvent? last;

  bool get readable =>
      access == PhotoAccess.granted || access == PhotoAccess.limited;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<PhotoAccess> refreshAccess() async {
    try {
      access = _access((await native.status())['access']);
    } catch (_) {
      access = PhotoAccess.unavailable;
    }
    _notify();
    return access;
  }

  /// Starts a run unless one is under way; resolves when it ends.
  Future<void> run() => _run ??= _go().whenComplete(() {
    _run = null;
    _notify();
    if (_again && !_disposed) {
      _again = false;
      unawaited(run());
    }
  });

  /// Finishes the batch under way, then stops.
  void stop() => _stop = true;

  Future<void> _go() async {
    _stop = false;
    await index.open();
    if (!index.enabled) return;
    // Access may have changed in Settings since the last run.
    await refreshAccess();
    if (!readable || !_isForeground()) return;
    final changesSeen = _changes;
    final refillSeen = index.refillRequests;
    final Map<String, dynamic> pending;
    try {
      pending = await native.pending(token: index.token, days: days);
    } catch (_) {
      return;
    }
    final ids = [
      for (final id in pending['ids'] as List? ?? const [])
        if (id is String) id,
    ];
    final inWindow = ids.toSet();
    final updated = {
      for (final id in pending['updated'] as List? ?? const [])
        if (id is String && inWindow.contains(id)) id,
    };
    final removed = index.ids.where((id) => !inWindow.contains(id)).toList();
    // Without a complete change history, or after place names were turned
    // back on, every photo is tagged again.
    final reset = pending['reset'] == true || index.refill;
    final todo = [
      for (final id in ids)
        if (reset || !index.contains(id) || updated.contains(id)) id,
    ];
    total = ids.length;
    remaining = todo.length;
    paused = null;
    // The first run keeps the token it started from, so an edit to a photo
    // tagged before an interruption is reported to the next run.
    await index.apply(
      removed: removed,
      token: index.token == null ? pending['token'] as String? : null,
    );
    if (changesSeen > _reconciledChanges) _reconciledChanges = changesSeen;
    _notify();
    if (todo.isEmpty) {
      await index.apply(
        token: pending['token'] as String?,
        refilledAt: refillSeen,
      );
      if (index.refill) _again = true;
      return;
    }
    final lease = _lease();
    var leaseLost = false;
    await lease.begin(() => leaseLost = true);
    var finished = false;
    try {
      for (var start = 0; start < todo.length; start += batch) {
        if (_disposed || _stop || leaseLost || !_isForeground()) {
          paused = _stop ? null : PhotoPause.background;
          break;
        }
        final chunk = todo.sublist(
          start,
          start + batch > todo.length ? todo.length : start + batch,
        );
        final Map<String, dynamic> result;
        try {
          result = await native.analyze(
            chunk,
            places: index.usePlaces,
            language: language,
            owner: _owner,
          );
        } catch (_) {
          break;
        }
        final (records, gone) = _parse(result['items']);
        if (_disposed) break;
        await index.apply(records: records, removed: gone);
        remaining = (remaining - records.length - gone.length).clamp(0, total);
        unawaited(lease.progress(seen, 'photos'));
        last = _event(records.values);
        _notify();
        final stopped = switch (result['stopped']) {
          'low_power' => PhotoPause.lowPower,
          'thermal' => PhotoPause.thermal,
          _ => null,
        };
        if (stopped != null) {
          paused = stopped;
          break;
        }
        // An answer that tagged nothing would loop forever.
        if (records.isEmpty && gone.isEmpty) break;
      }
      finished = remaining == 0;
      // The token moves on only once everything edited before it is tagged.
      if (finished) {
        await index.apply(
          token: pending['token'] as String?,
          refilledAt: refillSeen,
        );
        // Place names turned back on mid-run: the photos already done (and
        // the batch under way) are looked up again by one more run.
        if (index.refill && !_stop && !_disposed) _again = true;
      }
    } finally {
      await lease.end(success: finished);
      if (finished) last = null;
      _notify();
    }
  }

  static (Map<String, PhotoRecord>, List<String>) _parse(Object? items) {
    final records = <String, PhotoRecord>{};
    final gone = <String>[];
    for (final item in items is List ? items : const []) {
      if (item is! Map || item['id'] is! String) continue;
      final id = item['id'] as String;
      if (item['missing'] == true || item['at'] is! int) {
        gone.add(id);
        continue;
      }
      final place = item['place'];
      records[id] = PhotoRecord(
        at: DateTime.fromMillisecondsSinceEpoch(item['at'] as int),
        labels: [
          for (final label in item['labels'] as List? ?? const [])
            if (label is String) label,
        ],
        place: place is String && place.trim().isNotEmpty ? place.trim() : null,
        faces: item['faces'] is int ? item['faces'] as int : 0,
        pets: item['pets'] is int ? item['pets'] as int : 0,
      );
    }
    return (records, gone);
  }

  /// The newest day the batch reached, with how many photos that day has.
  ProfileStageEvent? _event(Iterable<PhotoRecord> batch) {
    if (batch.isEmpty) return null;
    final day = batch
        .map((r) => r.day)
        .reduce((a, b) => a.compareTo(b) < 0 ? a : b);
    final count = index.records.where((r) => r.day == day).length;
    return ProfileStageEvent('indexing', date: day, count: count);
  }

  /// Connects again after a disconnect and starts a run.
  Future<void> enable() async {
    await index.open();
    await index.enable();
    unawaited(run());
  }

  /// Turns place names on or off, stopping lookups at once.
  Future<void> setUsePlaces(bool value) async {
    await native.setPlaces(value, owner: _owner);
    await index.setUsePlaces(value);
    // Turned back on: look the names up now, not on the next launch.
    if (value && index.refill && !_disposed) {
      if (running) {
        _again = true;
      } else {
        unawaited(run());
      }
    }
  }

  /// Forgets the index and stops tagging (disconnect).
  Future<void> clear() async {
    stop();
    _again = false;
    // A queued follow-up run must not save anything after the clear.
    for (var run = _run; run != null; run = _run) {
      await run;
    }
    await index.clear();
    total = remaining = 0;
    last = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _stop = true;
    super.dispose();
  }
}
