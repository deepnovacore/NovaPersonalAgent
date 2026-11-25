import 'dart:async';
import 'package:flutter/services.dart';

class CallReadiness {
  const CallReadiness({
    required this.supported,
    required this.helper,
    required this.granted,
    required this.phonePermission,
    required this.phase,
  });
  final bool supported, helper, granted, phonePermission;
  final String phase;
  bool get ready => supported && helper && granted && phonePermission;
}

/// What the phone owner hears of the call; switchable while it runs.
enum CallMonitorMode {
  both,
  farEnd,
  agent,
  off;

  String get wire => switch (this) {
    both => 'both',
    farEnd => 'far_end',
    agent => 'agent',
    off => 'off',
  };

  static CallMonitorMode parse(String? wire) => values.firstWhere(
    (m) => m.wire == wire,
    orElse: () => both,
  );
}

/// Native side of a carrier call; see CallBridge.kt for the contract.
abstract interface class CallPlatform {
  Stream<Map<String, Object?>> get events;
  Future<CallReadiness> status();

  /// Returns a failure code, or null once Nova may manage calls.
  Future<String?> prepare();
  Future<bool> requestPhonePermission();

  /// The dialable form, or throws [PlatformException] with the refusal code.
  Future<String> validate(String number);
  Future<String> start(String number, {required int maxSeconds, required CallMonitorMode monitor});
  Future<void> setMonitor(String callId, CallMonitorMode mode);
  Future<void> write(String callId, Uint8List pcm24k);
  Future<void> interrupt(String callId);
  Future<void> dtmf(String callId, String digits);
  Future<void> hangup(String callId);
  Future<void> takeover(String callId);
}

class ChannelCallPlatform implements CallPlatform {
  ChannelCallPlatform();
  static const _methods = MethodChannel('nova/calls');
  static const _events = EventChannel('nova/calls/events');
  late final Stream<Map<String, Object?>> _stream = _events
      .receiveBroadcastStream()
      .map((e) => Map<String, Object?>.from(e as Map));

  Future<Map<String, Object?>> _call(String method, [Map<String, Object?>? a]) async =>
      Map<String, Object?>.from(await _methods.invokeMethod<Map>(method, a) ?? {});

  @override
  Stream<Map<String, Object?>> get events => _stream;
  @override
  Future<CallReadiness> status() async {
    final s = await _call('status');
    return CallReadiness(
      supported: s['supported'] == true,
      helper: s['helper'] == true,
      granted: s['granted'] == true,
      phonePermission: s['phonePermission'] == true,
      phase: s['phase'] as String? ?? 'none',
    );
  }

  @override
  Future<String?> prepare() async => (await _call('prepare'))['error'] as String?;
  @override
  Future<bool> requestPhonePermission() async =>
      (await _call('requestPhonePermission'))['granted'] == true;
  @override
  Future<String> validate(String number) async {
    final r = await _call('validate', {'number': number});
    final valid = r['number'];
    if (valid is String) return valid;
    throw PlatformException(code: r['error'] as String? ?? 'invalid_number');
  }

  @override
  Future<String> start(String number, {required int maxSeconds, required CallMonitorMode monitor}) async =>
      (await _call('start', {'number': number, 'maxSeconds': maxSeconds, 'monitor': monitor.wire}))['callId'] as String;
  @override
  Future<void> setMonitor(String callId, CallMonitorMode mode) =>
      _call('setMonitor', {'callId': callId, 'mode': mode.wire});
  @override
  Future<void> write(String callId, Uint8List pcm24k) => _call('write', {'callId': callId, 'pcm': pcm24k});
  @override
  Future<void> interrupt(String callId) => _call('interrupt', {'callId': callId});
  @override
  Future<void> dtmf(String callId, String digits) => _call('dtmf', {'callId': callId, 'digits': digits});
  @override
  Future<void> hangup(String callId) => _call('hangup', {'callId': callId});
  @override
  Future<void> takeover(String callId) => _call('takeover', {'callId': callId});
}
