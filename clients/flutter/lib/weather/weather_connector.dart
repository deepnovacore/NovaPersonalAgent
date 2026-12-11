import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/local_agent.dart';
import '../permissions/system_permissions.dart';
import '../space/space_storage.dart';

/// The Weather connector: off until the user taps Connect (on the
/// Connectors page, or under a reply that needed it). Only then is location
/// asked for, while in use. The phone looks up its rough position once and
/// asks WeatherKit; the native side keeps the answer for an hour.
class WeatherConnector extends ChangeNotifier {
  WeatherConnector({
    required this.permissions,
    this.agent = const NativeLocalAgent(),
    Future<SharedPreferences> Function()? preferences,
  }) : _preferences = preferences ?? SharedPreferences.getInstance {
    permissions.addListener(notifyListeners);
  }

  final PermissionCoordinator permissions;
  final LocalAgent agent;
  final Future<SharedPreferences> Function() _preferences;
  bool _wanted = false, _disposed = false;

  /// Bumped by every disconnect: a lookup started before it is dropped.
  int _generation = 0;

  static String get _key => SpaceStorage.secureKey('weather_connected_v1');

  /// The user connected Weather and has not disconnected it.
  bool get wanted => _wanted;

  PermissionStatus get location =>
      permissions.status(SystemPermission.location);

  /// Connected and allowed by iOS: exactly when [now] can answer.
  bool get connected => _wanted && location == PermissionStatus.granted;

  Future<void> load() async {
    try {
      final value = (await _preferences()).getBool(_key) ?? false;
      if (_disposed || value == _wanted) return;
      _wanted = value;
      notifyListeners();
    } catch (error) {
      debugPrint('weather: could not read the connector state: $error');
    }
  }

  Future<void> _save(bool value) async {
    _wanted = value;
    if (!_disposed) notifyListeners();
    try {
      await (await _preferences()).setBool(_key, value);
    } catch (error) {
      debugPrint('weather: could not save the connector state: $error');
    }
  }

  /// Connects, asking for location only now and only if iOS has not been
  /// answered yet, then for notifications the same way (the morning brief
  /// rings with them). Returns where location stands afterwards.
  Future<PermissionStatus> connect() async {
    final mine = ++_generation;
    await _save(true);
    final location = await permissions.request(SystemPermission.location);
    // The morning brief rings on rainy days: notifications are asked for
    // here, where their purpose is plain, rather than first on some rainy
    // evening. Already decided either way, nothing is asked.
    if (location == PermissionStatus.granted &&
        _wanted &&
        mine == _generation) {
      await permissions.request(SystemPermission.notifications);
    }
    return location;
  }

  /// Disconnects and forgets the cached forecast. Location stays as the user
  /// set it in iOS.
  Future<void> disconnect() async {
    final mine = ++_generation;
    _wanted = false;
    if (!_disposed) notifyListeners();
    // The native side first: a lookup waiting for a position stops before
    // the position leaves the phone.
    try {
      await agent.call('weatherClear');
    } catch (error) {
      debugPrint('weather: could not clear the cache: $error');
    }
    // Connected again meanwhile: that newer choice stands.
    if (mine == _generation) await _save(false);
  }

  /// The `weather_now` tool: current weather and today's forecast here.
  /// Never asks for anything; a connector that is off says so, and the chat
  /// offers to connect it.
  /// [lastKnown]: with no new position fix (in the background, say), the
  /// last one the system has will do; the morning brief uses it.
  Future<Map<String, dynamic>> now({bool lastKnown = false}) async {
    if (!_wanted) {
      return {'available': false, 'reason': 'weather_not_connected'};
    }
    const off = {'available': false, 'reason': 'weather_not_connected'};
    final started = _generation;
    await permissions.refresh();
    if (!_wanted || started != _generation) return off;
    if (location != PermissionStatus.granted) {
      return {'available': false, 'reason': 'location_off'};
    }
    try {
      final reply = await agent.call('weatherNow', {
        if (lastKnown) 'last_known': true,
      });
      // Disconnected meanwhile: what came back is not used.
      if (!_wanted || started != _generation) return off;
      return {'available': true, ...Map<String, dynamic>.from(reply as Map)};
    } catch (error) {
      if (!_wanted || started != _generation) return off;
      // No position fix, no network, or WeatherKit refused: nothing to show,
      // and nothing changed. The model says it could not look it up.
      debugPrint('weather: lookup failed: $error');
      return {'available': false, 'reason': 'weather_unavailable'};
    }
  }

  @override
  void dispose() {
    _disposed = true;
    permissions.removeListener(notifyListeners);
    super.dispose();
  }
}
