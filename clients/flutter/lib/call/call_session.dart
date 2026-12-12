import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import '../voice/providers/realtime_socket.dart' show StreamingPcm16Resampler;
import '../voice/voice_provider.dart';
import 'call_platform.dart';
import 'call_task.dart';
import '../persona/persona.dart' show named;

enum CallStage { connecting, dialing, talking, ended }

/// One agent-driven outgoing call. Far-end audio goes to the voice model and
/// its speech goes to the call; nothing the other party says can reach a tool
/// other than hanging up or pressing keys.
class CallSession extends ChangeNotifier {
  CallSession({
    required this.platform,
    required this.provider,
    required this.task,
    this.maxSeconds = 600,
    this.monitorMode = CallMonitorMode.farEnd,
    this.silenceLimit = const Duration(seconds: 30),
    this.captionInterval = const Duration(seconds: 1),
    this.begin,
    this.instructions,
    this.tools,
    this.connectedCue = callCueConnected,
    this.connectTimeout = const Duration(seconds: 20),
  });

  /// An incoming call the owner let NearSide take. There is no number or goal:
  /// [begin] answers the offer and the agent takes a message.
  CallSession.answering({
    required this.platform,
    required this.provider,
    required this.begin,
    required String ownerName,
    required String note,
    String greeting = '',
    String language = 'zh',
    this.maxSeconds = 180,
    this.silenceLimit = const Duration(seconds: 30),
    this.captionInterval = const Duration(seconds: 1),
    // Inside the phone's 10 s window to pick up an offered call.
    this.connectTimeout = const Duration(seconds: 8),
  }) : task = CallTask(number: '', goal: '', language: language),
       monitorMode = CallMonitorMode.farEnd,
       instructions = callAnswerInstructions(
         ownerName: ownerName,
         note: note,
         greeting: greeting,
         language: language,
       ),
       tools = callAnswerTools,
       connectedCue = callCueAnswered;
  final CallPlatform platform;
  final VoiceProvider provider;
  final CallTask task;
  final int maxSeconds;
  final Duration silenceLimit;

  /// Minimum gap between caption lines pushed to the native side.
  final Duration captionInterval;

  /// Starts the call and returns its id; defaults to dialing [task].
  final Future<String> Function(CallPlatform platform)? begin;
  final String? instructions;
  final List<Map<String, dynamic>>? tools;

  /// What the agent is told when audio is live.
  final String connectedCue;

  /// How long the voice service may take to connect before the call fails.
  final Duration connectTimeout;

  /// Fixed for the call; changing the choice applies from the next one.
  final CallMonitorMode monitorMode;

  static const _epoch = 1;
  static const closingLead = Duration(seconds: 15);

  CallStage stage = CallStage.connecting;
  final captions = <CallCaption>[];

  /// Whether this phone can play the call to its owner at all.
  bool monitorOn = true;
  String? _callId;
  final _done = Completer<CallOutcome>();
  StreamSubscription<Map<String, Object?>>? _platformEvents;
  StreamSubscription<VoiceEvent>? _providerEvents;
  Timer? _silence, _closing, _captionTimer;
  DateTime? _captionSent;
  final _resamplers = <int, StreamingPcm16Resampler>{};
  final _agentLines = <String, CallCaption>{};
  final _theirLines = <String, CallCaption>{};
  final _muted = <String>{};
  Future<void> _uplink = Future.value(), _capture = Future.value();
  int _queuedCapture = 0;
  bool _heardThem = false, _hangingUp = false, _drained = true;
  Completer<void>? _drain;
  String _result = '';
  bool? _achieved;
  String? _localReason;

  /// Completes exactly once, when the call is over or never started.
  Future<CallOutcome> run() async {
    try {
      _providerEvents = provider.events.listen(
        _onProvider,
        onError: (Object _) => _abort('voice_failed'),
        onDone: () => _abort('voice_disconnected'),
      );
      await provider
          .connect(
            epoch: _epoch,
            instructions: instructions ?? callAgentInstructions(task),
            tools: provider.capabilities.voiceTools
                ? tools ?? callAgentTools
                : const [],
          )
          .timeout(connectTimeout);
      if (_done.isCompleted) return _done.future;
      _platformEvents = platform.events.listen(_onPlatform);
      final start = begin;
      _callId = start != null
          ? await start(platform)
          : await platform.start(
              task.number,
              maxSeconds: maxSeconds,
              monitor: monitorMode,
            );
      // Hung up while the native side was still placing the call: release it.
      if (_done.isCompleted) {
        final id = _callId;
        if (id != null) unawaited(_quietly(() => platform.hangup(id)));
        return _done.future;
      }
      _stage(CallStage.dialing);
    } on PlatformException catch (e) {
      _finish(CallOutcome(CallStatus.failed, reason: e.code));
    } catch (_) {
      _finish(
        const CallOutcome(CallStatus.failed, reason: 'voice_unavailable'),
      );
    }
    return _done.future;
  }

  Future<void> hangup() => _end('local_hangup');

  /// The owner speaks from here on; the agent leaves and does not return.
  Future<void> takeover() async {
    final id = _callId;
    if (id == null || stage == CallStage.ended || _hangingUp) return;
    _hangingUp = true;
    _localReason = 'takeover';
    notifyListeners();
    // Like hanging up: a lost `ended` event or reply must not hold the sheet
    // open, so the deadline starts before the native call.
    _leaving?.cancel();
    final deadline = _leaving = Timer(
      const Duration(seconds: 8),
      () => _finish(_outcome('takeover', _talkedMs)),
    );
    try {
      await platform.takeover(id);
    } catch (_) {
      // The handover did not happen: the agent stays on the call.
      deadline.cancel();
      if (stage == CallStage.ended) return;
      _hangingUp = false;
      _localReason = null;
      notifyListeners();
    }
  }

  DateTime? _talkingSince;

  /// When the other side's audio became live; null before that.
  DateTime? get talkingSince => _talkingSince;

  /// The deadline for leaving the call (hang up or handover); a confirmed
  /// end cancels it.
  Timer? _leaving;
  int get _talkedMs => _talkingSince == null
      ? 0
      : DateTime.now().difference(_talkingSince!).inMilliseconds;

  /// The owner asked to take the call and the agent is leaving.
  bool get handingOver => _hangingUp && _localReason == 'takeover';

  void _stage(CallStage next) {
    if (stage == CallStage.ended) return;
    stage = next;
    notifyListeners();
  }

  void _onPlatform(Map<String, Object?> e) {
    if (e['callId'] != _callId || stage == CallStage.ended) return;
    switch (e['type']) {
      case 'audio_ready':
        _talkingSince ??= DateTime.now();
        _stage(CallStage.talking);
        _silence = Timer(silenceLimit, () {
          if (!_heardThem) unawaited(_end('no_voice'));
        });
        final lead = Duration(seconds: maxSeconds) - closingLead;
        _closing = Timer(lead.isNegative ? Duration.zero : lead, _cue);
        unawaited(_quietly(() => provider.submitText(connectedCue)));
      case 'pcm':
        final pcm = e['pcm'];
        if (pcm is Uint8List && stage == CallStage.talking) _sendCapture(pcm);
      case 'played':
        _drained = e['drained'] == true;
        if (_drained && _drain?.isCompleted == false) _drain!.complete();
      case 'monitor_off':
        monitorOn = false;
        notifyListeners();
      case 'ended':
        _finish(
          _outcome(
            _localReason ?? e['reason'] as String? ?? 'failed',
            (e['connectedMs'] as num?)?.toInt() ?? 0,
          ),
        );
    }
  }

  /// The newest line goes to the native side (call notification), at most once
  /// per [captionInterval]; a burst collapses to its latest state.
  void _pushCaption() {
    final id = _callId;
    if (id == null || stage == CallStage.ended || _captionTimer != null) return;
    final last = _captionSent;
    final wait = last == null
        ? Duration.zero
        : captionInterval - DateTime.now().difference(last);
    void send() {
      _captionTimer = null;
      final line = captions.cast<CallCaption?>().lastWhere(
        (c) => c!.text.trim().isNotEmpty,
        orElse: () => null,
      );
      if (line == null || stage == CallStage.ended) return;
      _captionSent = DateTime.now();
      final zh = task.language == 'zh';
      final who = line.agent ? named('NearSide: ') : (zh ? '对方: ' : 'Caller: ');
      unawaited(
        _quietly(() => platform.caption(id, '$who${line.text.trim()}')),
      );
    }

    if (wait <= Duration.zero) {
      send();
    } else {
      _captionTimer = Timer(wait, send);
    }
  }

  void _cue() {
    if (stage == CallStage.talking) {
      unawaited(_quietly(() => provider.submitText(callCueClosing)));
    }
  }

  void _sendCapture(Uint8List pcm) {
    // A stalled model connection must not turn into a backlog of old speech.
    if (_queuedCapture > 32000) return;
    _queuedCapture += pcm.length;
    _capture = _capture
        .then(
          (_) => provider.sendAudio(pcm).timeout(const Duration(seconds: 1)),
        )
        .catchError((Object _) {})
        .whenComplete(() => _queuedCapture -= pcm.length);
  }

  void _onProvider(VoiceEvent e) {
    if (e.epoch != _epoch || stage == CallStage.ended) return;
    final id = _callId;
    switch (e.kind) {
      case VoiceEventKind.error:
        _abort(e.code ?? 'voice_failed');
      case VoiceEventKind.speechStart:
        _heardThem = true;
        // Barge-in: whatever the agent was saying stops now.
        _muted.addAll(_agentLines.keys);
        _drained = true;
        if (id != null) unawaited(_quietly(() => platform.interrupt(id)));
      case VoiceEventKind.transcript:
        final text = e.text ?? '';
        if (text.trim().isEmpty || text.startsWith('[')) break;
        _heardThem = true;
        final key = e.itemId ?? 'turn';
        final line = _theirLines[key];
        if (line == null) {
          captions.add(
            _theirLines[key] = CallCaption(
              false,
              text,
              at: Duration(milliseconds: _talkedMs),
            ),
          );
        } else {
          line.text = e.replace || e.isFinal ? text : line.text + text;
        }
        notifyListeners();
        _pushCaption();
      case VoiceEventKind.text:
        final key = e.responseId ?? 'response';
        final line = _agentLines[key];
        if (line == null) {
          captions.add(
            _agentLines[key] = CallCaption(
              true,
              e.text ?? '',
              at: Duration(milliseconds: _talkedMs),
            ),
          );
        } else {
          line.text = e.replace ? e.text ?? '' : line.text + (e.text ?? '');
        }
        notifyListeners();
        _pushCaption();
      case VoiceEventKind.audio:
        final pcm = e.pcm;
        if (pcm == null || id == null || stage != CallStage.talking) break;
        if (_muted.contains(e.responseId ?? 'response') || _hangingUp) break;
        final out = e.sampleRate == 24000
            ? pcm
            : _resamplers
                  .putIfAbsent(
                    e.sampleRate,
                    () => StreamingPcm16Resampler(e.sampleRate, 24000),
                  )
                  .convert(pcm);
        _drained = false;
        _uplink = _uplink
            .then((_) => platform.write(id, out))
            .catchError((Object _) {});
      case VoiceEventKind.toolCall:
        unawaited(_tool(e));
      default:
        break;
    }
  }

  Future<void> _tool(VoiceEvent e) async {
    final id = _callId, args = e.arguments ?? const {};
    if (id == null) return;
    if (e.name == 'end_call') {
      final result = args['result'];
      if (result is String) {
        _result = result.length > 600 ? result.substring(0, 600) : result;
      }
      if (args['achieved'] is bool) _achieved = args['achieved'] as bool;
      // Let the goodbye reach the other party before the line drops.
      await _uplink;
      if (!_drained) {
        await (_drain = Completer<void>()).future.timeout(
          const Duration(seconds: 6),
          onTimeout: () {},
        );
      }
      await _end('agent_hangup');
    } else if (e.name == 'send_dtmf') {
      final digits = args['digits'];
      final ok =
          digits is String && RegExp(r'^[0-9*#]{1,32}$').hasMatch(digits);
      if (ok) await _quietly(() => platform.dtmf(id, digits));
      final call = e.callId;
      if (call == null) return;
      final item = 'dtmf:$call';
      await _quietly(() async {
        await provider.injectHostItem(
          VoiceHostItem(
            id: item,
            callId: call,
            text: ok ? 'Keys pressed.' : 'Invalid keys; nothing was pressed.',
          ),
        );
        await provider.requestHostResponse(item);
      });
    }
  }

  Future<void> _end(String reason) async {
    final id = _callId;
    if (stage == CallStage.ended || _hangingUp) return;
    _hangingUp = true;
    _localReason = reason;
    if (id == null) {
      _finish(_outcome(reason, 0));
      return;
    }
    await _quietly(() => platform.hangup(id));
    // The native `ended` event completes the run; do not wait on it forever.
    _leaving?.cancel();
    _leaving = Timer(
      const Duration(seconds: 8),
      () => _finish(_outcome(reason, _talkedMs)),
    );
  }

  void _abort(String reason) {
    if (stage == CallStage.ended) return;
    if (_callId == null) {
      _finish(CallOutcome(CallStatus.failed, reason: reason));
    } else {
      unawaited(_end(reason));
    }
  }

  CallOutcome _outcome(String reason, int connectedMs) => CallOutcome(
    switch (reason) {
      'agent_hangup' || 'remote_hangup' || 'local_hangup' =>
        connectedMs > 0 || reason != 'remote_hangup'
            ? CallStatus.completed
            : CallStatus.unanswered,
      'unanswered' || 'rejected' || 'canceled' => CallStatus.unanswered,
      'busy' => CallStatus.busy,
      'no_voice' => CallStatus.noVoice,
      'takeover' => CallStatus.takenOver,
      'time_limit' => CallStatus.timeLimit,
      _ => CallStatus.failed,
    },
    reason: reason,
    connectedMs: connectedMs,
    result: _result,
    achieved: _achieved,
    transcript: List.unmodifiable(
      captions.where((c) => c.text.trim().isNotEmpty),
    ),
  );

  void _finish(CallOutcome outcome) {
    if (_done.isCompleted) return;
    stage = CallStage.ended;
    _leaving?.cancel();
    _silence?.cancel();
    _closing?.cancel();
    _captionTimer?.cancel();
    unawaited(_platformEvents?.cancel());
    unawaited(_providerEvents?.cancel());
    unawaited(_quietly(provider.close));
    _done.complete(outcome);
    notifyListeners();
  }

  static Future<void> _quietly(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {}
  }
}
