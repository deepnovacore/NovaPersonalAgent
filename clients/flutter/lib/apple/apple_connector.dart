import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/local_agent.dart';
import '../permissions/system_permissions.dart';
import '../space/space_storage.dart';

/// The three Apple system apps NearSide can use on iOS.
enum AppleConnectorKind {
  /// Apple Maps: search, geocoding, routes and handing a place to Maps.
  /// MapKit needs no permission.
  maps(null, 'appleMaps'),

  /// Apple Music: the user's library, catalog search and the system player.
  music(SystemPermission.music, 'appleMusic'),

  /// One-time alarms NearSide schedules itself (AlarmKit, iOS 26).
  alarms(SystemPermission.alarms, 'appleAlarms');

  const AppleConnectorKind(this.permission, this.command);

  /// What iOS must allow, or null when nothing is asked.
  final SystemPermission? permission;

  /// The `nova/local_agent/v1` method that runs this connector's tools.
  final String command;
}

/// One Apple connector: off until the user connects it (Connectors page).
/// Only then is its permission asked for. Tools never prompt: a connector
/// that is off, or refused in iOS, answers with a reason the model can say.
class AppleConnector extends ChangeNotifier {
  AppleConnector({
    required this.kind,
    required this.permissions,
    this.agent = const NativeLocalAgent(),
    Future<SharedPreferences> Function()? preferences,
  }) : _preferences = preferences ?? SharedPreferences.getInstance {
    permissions.addListener(notifyListeners);
  }

  final AppleConnectorKind kind;
  final PermissionCoordinator permissions;
  final LocalAgent agent;
  final Future<SharedPreferences> Function() _preferences;
  bool _wanted = false, _disposed = false;

  /// Bumped by every disconnect: a call started before it is dropped.
  int _generation = 0;

  String get _key => SpaceStorage.secureKey('apple_${kind.name}_connected_v1');

  /// The user connected it and has not disconnected it.
  bool get wanted => _wanted;

  PermissionStatus get permission {
    final needed = kind.permission;
    return needed == null
        ? PermissionStatus.granted
        : permissions.status(needed);
  }

  /// Alarms need iOS 26; the native side reports "unsupported" below it.
  bool get supported => permission != PermissionStatus.unavailable;

  /// Connected and allowed by iOS: exactly when tools can answer.
  bool get connected =>
      _wanted && supported && permission == PermissionStatus.granted;

  String get _notConnected => '${kind.name}_not_connected';

  Future<void> load() async {
    try {
      final value = (await _preferences()).getBool(_key) ?? false;
      if (_disposed || value == _wanted) return;
      _wanted = value;
      notifyListeners();
    } catch (error) {
      debugPrint('${kind.name}: could not read the connector state: $error');
    }
  }

  Future<void> _save(bool value) async {
    _wanted = value;
    if (!_disposed) notifyListeners();
    try {
      await (await _preferences()).setBool(_key, value);
    } catch (error) {
      debugPrint('${kind.name}: could not save the connector state: $error');
    }
  }

  /// Connects, asking iOS only now and only if it has not been answered yet.
  /// Returns where the permission stands afterwards.
  Future<PermissionStatus> connect() async {
    _generation++;
    if (!supported) return PermissionStatus.unavailable;
    await _save(true);
    final needed = kind.permission;
    return needed == null
        ? PermissionStatus.granted
        : permissions.request(needed);
  }

  /// Disconnects. The iOS permission stays as the user set it.
  Future<void> disconnect() async {
    _generation++;
    await _save(false);
  }

  /// Runs one tool (`search`, `play`, `create`, ...). Never asks for
  /// anything. A reply with `available: false` carries a `reason`; a write
  /// that iOS or MapKit refused comes back as `status: failed`.
  Future<Map<String, dynamic>> call(
    String tool,
    Map<String, dynamic> args,
  ) async {
    final off = {'available': false, 'reason': _notConnected};
    if (!_wanted) return off;
    final started = _generation;
    await permissions.refresh();
    if (!_wanted || started != _generation) return off;
    if (!supported) {
      return {'available': false, 'reason': '${kind.name}_unsupported'};
    }
    if (permission != PermissionStatus.granted) {
      return {'available': false, 'reason': '${kind.name}_permission_off'};
    }
    try {
      final reply = await agent.call(kind.command, {
        'tool': tool,
        'args': args,
      });
      if (!_wanted || started != _generation) return off;
      return {'available': true, ...Map<String, dynamic>.from(reply as Map)};
    } on PlatformException catch (error) {
      if (!_wanted || started != _generation) return off;
      debugPrint('${kind.name}.$tool failed: ${error.code} ${error.details}');
      // The system's own words (a MusicKit error, say), so the model can
      // tell the user the real cause.
      final detail = error.details;
      return {
        'available': true,
        'status': 'failed',
        'reason': error.code,
        if (detail is String && detail.isNotEmpty) 'detail': detail,
      };
    } catch (error) {
      debugPrint('${kind.name}.$tool failed: $error');
      return {'available': true, 'status': 'failed', 'reason': 'unavailable'};
    }
  }

  @override
  void dispose() {
    _disposed = true;
    permissions.removeListener(notifyListeners);
    super.dispose();
  }
}
