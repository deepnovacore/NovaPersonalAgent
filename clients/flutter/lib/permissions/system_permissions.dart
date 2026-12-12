import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import '../agent/local_agent.dart';

/// OS permissions NearSide asks for on demand. `calendar` is the Calendar row and
/// asks for calendar only: Reminders is a separate grant, asked for the first
/// time a reminders tool needs it (see [PermissionPart.reminders]), never at
/// Connect.
enum SystemPermission {
  calendar([PermissionPart.calendar]),
  notifications([PermissionPart.notifications]),

  /// The photo library, read only to tag it on this phone. Limited access
  /// counts as granted here; [PhotoIndexer.access] tells the two apart.
  photos([PermissionPart.photos]),

  /// Approximate location while NearSide is in use, for the Weather connector.
  location([PermissionPart.location]),

  /// Apple Music (MusicKit): the library and the system player.
  music([PermissionPart.music]),

  /// AlarmKit, iOS 26 and later; reported unavailable below it.
  alarms([PermissionPart.alarms]);

  const SystemPermission(this.parts);

  /// The separate OS answers behind this row.
  final List<PermissionPart> parts;
}

/// One OS answer. Calendar and reminders are separate EventKit grants: the
/// Calendar row follows calendar alone; reminders is read for what the
/// profile can use and is asked for on first use.
enum PermissionPart {
  calendar,
  reminders,
  notifications,
  photos,
  location,
  music,
  alarms,
}

enum PermissionStatus {
  notDetermined,
  granted,
  denied,
  restricted,

  /// Calendar events can be added but not read (iOS "Add Events Only"). Not
  /// denied: NearSide can still write, and only Settings can grant full access.
  writeOnly,

  /// This platform or runtime has no such permission to manage here.
  unavailable,
}

PermissionStatus _parse(Object? value) => switch (value) {
  'not_determined' => PermissionStatus.notDetermined,
  'granted' => PermissionStatus.granted,
  'denied' => PermissionStatus.denied,
  'restricted' => PermissionStatus.restricted,
  'write_only' => PermissionStatus.writeOnly,
  _ => PermissionStatus.unavailable,
};

Map<PermissionPart, PermissionStatus> _parseAll(Object? reply) => {
  if (reply is Map)
    for (final part in PermissionPart.values)
      if (_parse(reply[part.name]) case final status
          when status != PermissionStatus.unavailable)
        part: status,
};

/// What one row amounts to, most actionable first: anything still undecided
/// can be asked right here; anything switched off can be switched on in
/// Settings; restricted cannot be changed by the user at all.
PermissionStatus _combine(Iterable<PermissionStatus> parts) {
  final all = parts.where((e) => e != PermissionStatus.unavailable).toSet();
  if (all.isEmpty) return PermissionStatus.unavailable;
  for (final status in const [
    PermissionStatus.notDetermined,
    PermissionStatus.denied,
    PermissionStatus.restricted,
    PermissionStatus.writeOnly,
  ]) {
    if (all.contains(status)) return status;
  }
  return PermissionStatus.granted;
}

void _log(String message) => debugPrint('[NovaPermission] $message');

/// Where statuses come from and where the OS dialog is shown. Both calls
/// answer with every part the platform manages.
abstract interface class PermissionBackend {
  Future<Map<PermissionPart, PermissionStatus>> statuses();
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  );
}

/// iOS and Android: the `nova/local_agent/v1` channel, which owns EventKit /
/// CalendarContract, notifications and location. Other platforms report
/// nothing to manage.
class NativePermissionBackend implements PermissionBackend {
  const NativePermissionBackend([this.agent = const NativeLocalAgent()]);
  final LocalAgent agent;

  bool get _supported =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async {
    if (!_supported) return const {};
    try {
      return _parseAll(await agent.call('permissionStatus'));
    } catch (error) {
      _log('permissionStatus failed: $error');
      return const {};
    }
  }

  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) async {
    if (!_supported) return const {};
    _log('requestPermission ${permission.name}');
    try {
      final reply = await agent.call('requestPermission', {
        'permission': permission.name,
      });
      _log('requestPermission ${permission.name} -> $reply');
      return _parseAll(reply);
    } catch (error) {
      // The error code says why (foreground_required, permission_request_failed);
      // the coordinator then re-reads the statuses and keeps the row retryable.
      _log('requestPermission ${permission.name} failed: $error');
      return const {};
    }
  }
}

bool _resumed() =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

/// A dismissed system dialog leaves the app inactive for a moment; a request
/// queued behind it may still go ahead, and the native side checks again.
bool _onScreen() => const {
  AppLifecycleState.resumed,
  AppLifecycleState.inactive,
}.contains(WidgetsBinding.instance.lifecycleState);

/// One OS dialog at a time. Concurrent requests for the same permission share
/// one prompt; different permissions wait their turn in order. Nothing is
/// asked while the app is not in the foreground, checked again right before
/// each dialog ([stillOnScreen], which tolerates the inactive moment after an
/// earlier dialog): the caller gets the current status and can say why the
/// tool could not run.
class PermissionCoordinator extends ChangeNotifier with WidgetsBindingObserver {
  PermissionCoordinator({
    this.backend = const NativePermissionBackend(),
    bool Function()? isForeground,
    bool Function()? stillOnScreen,
    this.requestTimeout = const Duration(minutes: 2),
  }) : _isForeground = isForeground ?? _resumed,
       _stillOnScreen = stillOnScreen ?? isForeground ?? _onScreen;

  final PermissionBackend backend;

  /// How long one request may hold the queue. A system dialog can stay up a
  /// while, but a backend that never answers (a host released mid-call) must
  /// not block every later request.
  final Duration requestTimeout;
  final bool Function() _isForeground, _stillOnScreen;
  final Map<PermissionPart, PermissionStatus> _statuses = {};
  final Map<SystemPermission, Future<PermissionStatus>> _pending = {};
  final Set<SystemPermission> _failed = {};
  Future<void> _tail = Future.value();
  bool _observing = false, _disposed = false;

  /// The row as a whole; see [part] for each OS answer behind it.
  PermissionStatus status(SystemPermission permission) =>
      _combine(permission.parts.map(part));

  PermissionStatus part(PermissionPart part) =>
      _statuses[part] ?? PermissionStatus.unavailable;

  /// The last ask got no answer from the OS (the app was not active, the
  /// request errored or timed out) and the row is still undecided: it is
  /// worth another Connect, and the row says so rather than looking untouched.
  bool failed(SystemPermission permission) =>
      _failed.contains(permission) &&
      status(permission) == PermissionStatus.notDetermined;

  /// Re-reads statuses whenever the app comes back, e.g. from system Settings.
  void observeLifecycle() {
    if (_observing) return;
    _observing = true;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<void> refresh() async {
    final next = await backend.statuses();
    // A read that failed says nothing: keep what was known.
    if (_disposed || next.isEmpty) return;
    if (mapEquals(next, _statuses)) return;
    _statuses
      ..clear()
      ..addAll(next);
    notifyListeners();
  }

  void _merge(Map<PermissionPart, PermissionStatus> answer) {
    if (_disposed || answer.isEmpty) return;
    var changed = false;
    answer.forEach((part, status) {
      if (_statuses[part] != status) {
        _statuses[part] = status;
        changed = true;
      }
    });
    if (changed) notifyListeners();
  }

  Future<PermissionStatus> request(SystemPermission permission) {
    final shared = _pending[permission];
    if (shared != null) return shared;
    final known = status(permission);
    // Only something still undecided can be asked; a change made in Settings
    // arrives through refresh(). Before the first refresh nothing is known
    // and the backend decides.
    if (known != PermissionStatus.notDetermined &&
        known != PermissionStatus.unavailable) {
      return Future.value(known);
    }
    if (!_isForeground()) return Future.value(known);
    final result = _tail.then((_) async {
      // The app may have left the foreground, or this owner gone away, while
      // an earlier dialog was up.
      if (_disposed) return status(permission);
      if (!_stillOnScreen()) {
        // The tap is dropped, not lost without a trace: the row says to retry.
        if (_failed.add(permission)) notifyListeners();
        return status(permission);
      }
      if (_failed.remove(permission)) notifyListeners();
      Map<PermissionPart, PermissionStatus> answer;
      try {
        answer = await backend
            .request(permission)
            .timeout(requestTimeout, onTimeout: () => const {});
      } catch (error) {
        _log('request ${permission.name} threw: $error');
        await _failedRequest(permission);
        rethrow;
      }
      _merge(answer);
      if (answer.isEmpty ||
          status(permission) == PermissionStatus.notDetermined) {
        // Asked, yet nothing was decided: the dialog never came up or the
        // answer was lost. Re-read the OS and leave the row retryable.
        _log('request ${permission.name} left ${status(permission).name}');
        await _failedRequest(permission);
      }
      return status(permission);
    });
    _pending[permission] = result;
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result.whenComplete(() {
      if (identical(_pending[permission], result)) _pending.remove(permission);
    });
  }

  Future<void> _failedRequest(SystemPermission permission) async {
    if (_disposed) return;
    // Say so first: the re-read below must not hold back the hint (or the
    // queue) if the host is just as unresponsive as the request was.
    _failed.add(permission);
    notifyListeners();
    await refresh().timeout(const Duration(seconds: 5), onTimeout: () {});
  }

  @override
  void dispose() {
    _disposed = true;
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// Opens NearSide's own page in system Settings.
Future<bool> openAppSystemSettings() async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    // Android has no `app-settings:` URL: the native side opens App info.
    try {
      await const NativeLocalAgent().call('openAppSettings');
      return true;
    } catch (_) {
      return false;
    }
  }
  try {
    return await launchUrl(Uri.parse('app-settings:'));
  } catch (_) {
    return false;
  }
}
