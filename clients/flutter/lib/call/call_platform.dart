import 'dart:async';
import 'package:flutter/services.dart';
import 'call_answering.dart';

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

/// Which side of the call this phone plays to its owner; fixed per call.
enum CallMonitorMode {
  farEnd,
  agent;

  String get wire => switch (this) {
    farEnd => 'far_end',
    agent => 'agent',
  };

  /// Unknown and retired values (`both`, `off`) fall back to the far end.
  static CallMonitorMode parse(String? wire) =>
      values.firstWhere((m) => m.wire == wire, orElse: () => farEnd);
}

/// Native side of a carrier call; see CallBridge.kt for the contract.
abstract interface class CallPlatform {
  Stream<Map<String, Object?>> get events;
  Future<CallReadiness> status();

  /// Returns a failure code, or null once NearSide may manage calls.
  Future<String?> prepare();
  Future<bool> requestPhonePermission();

  /// The dialable form, or throws [PlatformException] with the refusal code.
  Future<String> validate(String number);
  Future<String> start(
    String number, {
    required int maxSeconds,
    required CallMonitorMode monitor,
  });
  Future<void> write(String callId, Uint8List pcm24k);
  Future<void> interrupt(String callId);
  Future<void> dtmf(String callId, String digits);
  Future<void> hangup(String callId);
  Future<void> takeover(String callId);

  /// Incoming calls: native asks the owner, Dart answers only on `incoming_offer`.
  Future<void> configureAnswering(CallAnsweringConfig config);
  Future<CallAnsweringStatus> answeringStatus();
  Future<bool> requestContactsPermission();

  /// Returns the callId, or throws [PlatformException] (offer_gone, busy, ...).
  Future<String> answer(String offerId, {required int maxSeconds});
  Future<void> declineOffer(String offerId);
  Future<void> caption(String callId, String text);
  Future<void> notifyResult(String title, String text);
}

class ChannelCallPlatform implements CallPlatform {
  ChannelCallPlatform();
  static const _methods = MethodChannel('nova/calls');
  static const _events = EventChannel('nova/calls/events');
  late final Stream<Map<String, Object?>> _stream = _events
      .receiveBroadcastStream()
      .map((e) => Map<String, Object?>.from(e as Map));

  Future<Map<String, Object?>> _call(
    String method, [
    Map<String, Object?>? a,
  ]) async => Map<String, Object?>.from(
    await _methods.invokeMethod<Map>(method, a) ?? {},
  );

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
  Future<String?> prepare() async =>
      (await _call('prepare'))['error'] as String?;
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
  Future<String> start(
    String number, {
    required int maxSeconds,
    required CallMonitorMode monitor,
  }) async =>
      (await _call('start', {
            'number': number,
            'maxSeconds': maxSeconds,
            'monitor': monitor.wire,
          }))['callId']
          as String;
  @override
  Future<void> write(String callId, Uint8List pcm24k) =>
      _call('write', {'callId': callId, 'pcm': pcm24k});
  @override
  Future<void> interrupt(String callId) =>
      _call('interrupt', {'callId': callId});
  @override
  Future<void> dtmf(String callId, String digits) =>
      _call('dtmf', {'callId': callId, 'digits': digits});
  @override
  Future<void> hangup(String callId) => _call('hangup', {'callId': callId});
  @override
  Future<void> takeover(String callId) => _call('takeover', {'callId': callId});

  @override
  Future<void> configureAnswering(CallAnsweringConfig config) =>
      _call('configureAnswering', config.toNative());
  @override
  Future<CallAnsweringStatus> answeringStatus() async =>
      CallAnsweringStatus.fromMap(await _call('answeringStatus'));
  @override
  Future<bool> requestContactsPermission() async =>
      (await _call('requestContactsPermission'))['granted'] == true;
  @override
  Future<String> answer(String offerId, {required int maxSeconds}) async =>
      (await _call('answer', {
            'offerId': offerId,
            'maxSeconds': maxSeconds,
          }))['callId']
          as String;
  @override
  Future<void> declineOffer(String offerId) =>
      _call('declineOffer', {'offerId': offerId});
  @override
  Future<void> caption(String callId, String text) =>
      _call('caption', {'callId': callId, 'text': text});
  @override
  Future<void> notifyResult(String title, String text) =>
      _call('notifyResult', {'title': title, 'text': text});
}
