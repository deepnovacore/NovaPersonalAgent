import 'dart:async';

import 'package:flutter/services.dart';
import 'package:nova_mobile/call/call_platform.dart';
import 'package:nova_mobile/voice/voice_provider.dart';

/// Lets event-driven code run to quiescence.
Future<void> settle([int turns = 6]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class FakeCallPlatform implements CallPlatform {
  final _events = StreamController<Map<String, Object?>>.broadcast();
  final log = <String>[];
  final writes = <Uint8List>[];
  CallReadiness readiness = const CallReadiness(
    supported: true,
    helper: true,
    granted: true,
    phonePermission: true,
    phase: 'ready',
  );
  Object? startError, validateError;
  String? prepareError;
  bool permissionGranted = true;
  String callId = 'c1';
  final startModes = <CallMonitorMode>[];

  void push(String type, [Map<String, Object?> extra = const {}]) =>
      _events.add({'callId': callId, 'type': type, ...extra});

  Iterable<String> calls(String name) =>
      log.where((l) => l == name || l.startsWith('$name:'));

  @override
  Stream<Map<String, Object?>> get events => _events.stream;
  @override
  Future<CallReadiness> status() async => readiness;
  @override
  Future<String?> prepare() async {
    log.add('prepare');
    return prepareError;
  }

  @override
  Future<bool> requestPhonePermission() async {
    log.add('requestPhonePermission');
    return permissionGranted;
  }

  @override
  Future<String> validate(String number) async {
    log.add('validate:$number');
    final error = validateError;
    if (error != null) throw error;
    return number.replaceAll(' ', '');
  }

  @override
  Future<String> start(
    String number, {
    required int maxSeconds,
    required CallMonitorMode monitor,
  }) async {
    log.add('start:$number');
    startModes.add(monitor);
    final error = startError;
    if (error != null) throw error;
    return callId;
  }

  @override
  Future<void> setMonitor(String callId, CallMonitorMode mode) async =>
      log.add('setMonitor:${mode.wire}');
  @override
  Future<void> write(String callId, Uint8List pcm24k) async {
    log.add('write');
    writes.add(pcm24k);
  }

  @override
  Future<void> interrupt(String callId) async => log.add('interrupt');
  @override
  Future<void> dtmf(String callId, String digits) async =>
      log.add('dtmf:$digits');
  @override
  Future<void> hangup(String callId) async => log.add('hangup');
  @override
  Future<void> takeover(String callId) async => log.add('takeover');
}

class FakeVoiceProvider implements VoiceProvider {
  final _events = StreamController<VoiceEvent>.broadcast();
  final texts = <String>[];
  final audio = <Uint8List>[];
  final hostItems = <VoiceHostItem>[];
  String? instructions;
  List<Map<String, dynamic>> tools = const [];
  Object? connectError;
  bool closed = false;

  void push(VoiceEvent e) => _events.add(e);

  @override
  VoiceCapabilities get capabilities =>
      const VoiceCapabilities(automaticResponse: true, serverEndpointing: true);
  @override
  Stream<VoiceEvent> get events => _events.stream;
  @override
  Future<void> connect({
    required int epoch,
    required String instructions,
    List<VoiceHistoryItem> history = const [],
    List<Map<String, dynamic>> tools = const [],
  }) async {
    final error = connectError;
    if (error != null) throw error;
    this.instructions = instructions;
    this.tools = tools;
  }

  @override
  Future<void> sendAudio(Uint8List pcm16) async => audio.add(pcm16);
  @override
  Future<void> submitText(String text) async => texts.add(text);
  @override
  Future<void> cancelResponse(String responseId) async {}
  @override
  Future<void> injectHostItem(VoiceHostItem item) async => hostItems.add(item);
  @override
  Future<Set<String>> requestHostResponse(String itemId) async => {itemId};
  @override
  Future<void> reportPlayback(
    String responseId,
    int playedMs, {
    required bool interrupted,
  }) async {}
  @override
  Future<void> close() async => closed = true;
}

PlatformException busy() => PlatformException(code: 'busy');
