import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import '../voice/voice_provider.dart';
import 'call_platform.dart';
import 'call_session.dart';
import 'call_task.dart';

/// A call waiting for the owner's decision. Editable until confirmed.
class CallProposal {
  CallProposal(this.task, this.readiness, this.voice);
  CallTask task;
  CallReadiness readiness;

  /// Whether a voice service is configured for the agent to speak with.
  bool voice;
  bool get ready => readiness.ready && voice;
  final decision = Completer<CallTask?>();
}

/// Entry point for "call this number about this". Every call needs the owner
/// to confirm the exact number and purpose on screen; nothing dials without it.
class CallController extends ChangeNotifier {
  CallController({
    required this.platform,
    required this.createProvider,
    required this.present,
    this.voiceReady,
    this.openVoiceSettings,
    this.beforeCall,
    this.afterCall,
    this.loadMonitor,
    this.saveMonitor,
    this.language = _zh,
    this.confirmWindow = const Duration(minutes: 2),
  });
  static String _zh() => 'zh';
  final CallPlatform platform;

  /// The owner's configured voice service, or null when none is set up.
  final Future<VoiceProvider?> Function() createProvider;

  /// Cheap check that a voice service is configured; assumed true when absent.
  final Future<bool> Function()? voiceReady;
  final Future<void> Function()? openVoiceSettings;

  /// Shows the call surface, which follows this controller until it is idle.
  final void Function() present;

  /// Releases the microphone and speaker held by a live voice chat, and
  /// restores them afterwards.
  final Future<void> Function()? beforeCall;
  final Future<void> Function(CallOutcome outcome)? afterCall;
  final String Function() language;
  final Duration confirmWindow;

  /// The owner's saved listening choice, kept across calls.
  final Future<CallMonitorMode?> Function()? loadMonitor;
  final Future<void> Function(CallMonitorMode mode)? saveMonitor;
  CallMonitorMode monitorMode = CallMonitorMode.farEnd;
  bool _monitorLoaded = false;

  CallProposal? proposal;
  CallSession? session;
  CallOutcome? outcome;
  bool get idle => proposal == null && session == null;

  /// Tool entry. Returns a result for the model; never throws to it.
  Future<Map<String, dynamic>> request(Map<String, dynamic> arguments) async {
    if (!idle) return {'status': 'refused', 'reason': 'call_in_progress'};
    final CallTask task;
    try {
      final parsed = CallTask.fromArguments(arguments, language: language());
      task = parsed.copyWith(number: await platform.validate(parsed.number));
    } on FormatException catch (e) {
      return {'status': 'refused', 'reason': 'invalid_${e.message}'};
    } on PlatformException catch (e) {
      return {'status': 'refused', 'reason': e.code};
    } catch (_) {
      return {'status': 'refused', 'reason': 'calls_unavailable'};
    }
    final CallReadiness readiness;
    try {
      readiness = await platform.status();
    } catch (_) {
      return {'status': 'refused', 'reason': 'calls_unavailable'};
    }
    if (!readiness.supported) {
      return {'status': 'refused', 'reason': 'unsupported'};
    }
    await ensureMonitorLoaded();
    final pending = proposal = CallProposal(task, readiness, await _voice());
    outcome = null;
    notifyListeners();
    present();
    final confirmed = await pending.decision.future.timeout(
      confirmWindow,
      onTimeout: () => null,
    );
    if (!pending.decision.isCompleted) pending.decision.complete(null);
    if (confirmed == null) {
      proposal = null;
      notifyListeners();
      return const CallOutcome(
        CallStatus.declined,
        reason: 'owner_declined',
      ).toToolResult();
    }
    final result = await _run(confirmed);
    return result.toToolResult();
  }

  /// Reads the saved choice once; later changes go through [setMonitor].
  Future<void> ensureMonitorLoaded() async {
    if (_monitorLoaded) return;
    _monitorLoaded = true;
    try {
      monitorMode = await loadMonitor?.call() ?? monitorMode;
    } catch (_) {}
  }

  /// Saved for the next call; a call already in progress keeps its mode.
  Future<void> setMonitor(CallMonitorMode mode) async {
    monitorMode = mode;
    _monitorLoaded = true;
    notifyListeners();
    try {
      await saveMonitor?.call(mode);
    } catch (_) {}
  }

  Future<void> refreshReadiness() async {
    final pending = proposal;
    if (pending == null) return;
    try {
      pending.readiness = await platform.status();
    } catch (_) {}
    pending.voice = await _voice();
    notifyListeners();
  }

  Future<bool> _voice() async {
    try {
      return await voiceReady?.call() ?? true;
    } catch (_) {
      return false;
    }
  }

  Future<void> setUpVoice() async {
    try {
      await openVoiceSettings?.call();
    } catch (_) {}
    await refreshReadiness();
  }

  /// One-time setup from the confirmation card. Returns a failure code or null.
  Future<String?> setUp() async {
    String? error;
    try {
      error = await platform.prepare();
      if (error == null && !await platform.requestPhonePermission()) {
        error = 'phone_permission_denied';
      }
    } catch (_) {
      error = 'calls_unavailable';
    }
    await refreshReadiness();
    return error;
  }

  void confirm(CallTask edited) {
    final pending = proposal;
    if (pending == null || pending.decision.isCompleted) return;
    if (!pending.ready) return;
    pending.decision.complete(edited);
  }

  void decline() {
    final pending = proposal;
    if (pending != null && !pending.decision.isCompleted) {
      pending.decision.complete(null);
    }
  }

  void dismissOutcome() {
    outcome = null;
    notifyListeners();
  }

  Future<CallOutcome> _run(CallTask task) async {
    CallOutcome result;
    try {
      // The number may have been edited on the card.
      final number = await platform.validate(task.number);
      final provider = await createProvider();
      if (provider == null) {
        result = const CallOutcome(
          CallStatus.failed,
          reason: 'voice_not_configured',
        );
      } else {
        await beforeCall?.call();
        final live = session = CallSession(
          platform: platform,
          provider: provider,
          task: task.copyWith(number: number),
          monitorMode: monitorMode,
        )..addListener(notifyListeners);
        proposal = null;
        notifyListeners();
        result = await live.run();
        live.removeListener(notifyListeners);
      }
    } on PlatformException catch (e) {
      result = CallOutcome(CallStatus.failed, reason: e.code);
    } catch (_) {
      result = const CallOutcome(
        CallStatus.failed,
        reason: 'calls_unavailable',
      );
    }
    // Codes and durations only: never the number or what was said.
    debugPrint(
      '[NovaCall] ended status=${result.status.name} reason=${result.reason} '
      'connected_ms=${result.connectedMs} lines=${result.transcript.length}',
    );
    proposal = null;
    session = null;
    outcome = result;
    notifyListeners();
    try {
      await afterCall?.call(result);
    } catch (_) {}
    return result;
  }
}
