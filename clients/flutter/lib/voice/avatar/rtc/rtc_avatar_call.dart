// One TRTC avatar call: the phone publishes its microphone, the server bot
// listens, answers with the persona and memory it was dialled with, and its
// voice and picture come back through the room. Implements the call page's
// contract (avatar_contract.dart).
import 'dart:async';

import 'package:flutter/widgets.dart';

import '../avatar_availability.dart' show rtcFailureReason;
import '../avatar_contract.dart';
import 'rtc_call_api.dart';
import 'rtc_engine.dart';
import 'rtc_transcript.dart';

class RtcAvatarCall
    with WidgetsBindingObserver
    implements AvatarCallState, AvatarVideoSurface {
  RtcAvatarCall({
    required this.api,
    required this.engine,
    required this._look,
    required this.requestMicrophone,
    this.context,
    this.onTurn,
    this.onEnded,
    this.heartbeat = const Duration(seconds: 5),
    this.joinTimeout = const Duration(seconds: 25),
    String Function()? newKey,
  }) : _newKey = newKey ?? newIdempotencyKey;

  final RtcCallApi api;
  final Future<RtcEngine> Function() engine;
  final Future<bool> Function() requestMicrophone;

  /// Dial body: persona, memory and recent turns (see buildRtcCallContext).
  final Map<String, Object?>? context;

  /// Each final turn, for the phone's own conversation and memory.
  final void Function(RtcTranscriptTurn turn)? onTurn;

  /// Once, after the call has ended for any reason; [failure] is the code of
  /// what ended it, null for a hang-up.
  final void Function(String? failure)? onEnded;
  final Duration heartbeat, joinTimeout;
  final String Function() _newKey;
  final AvatarLook _look;

  /// The TRTC SDK is a singleton: one call at a time in this process.
  static RtcAvatarCall? _active;

  RtcEngine? _engine;
  StreamSubscription<RtcEngineEvent>? _events;
  RtcCallTicket? _ticket;
  String? _callId, _failure;
  Timer? _heartbeat, _expiry, _join, _clock;
  final _stopwatch = Stopwatch();
  final _transcript = RtcTranscriptAssembler();
  bool _entered = false, _botHeard = false, _botSeen = false;
  bool _videoOn = false, _started = false, _ended = false, _disposed = false;
  bool _starting = false, _deleteSent = false, _observing = false;
  int? _viewId, _boundView;
  Future<void>? _hangingUp;

  /// The code that ended the call, when it did not end by hanging up.
  String? get failure => _failure;
  String? get callId => _callId;
  int? get roomId => _ticket?.roomId;

  @override
  AvatarLook get look => _look;
  @override
  final ValueNotifier<AvatarCallPhase> phase = ValueNotifier(
    AvatarCallPhase.connecting,
  );
  @override
  final ValueNotifier<AvatarCallMode> mode = ValueNotifier((
    avatar: AvatarPerformanceRoute.relay,
    voice: AvatarVoiceRoute.realtime,
  ));
  @override
  final ValueNotifier<List<AvatarTurn>> turns = ValueNotifier(const []);
  @override
  final ValueNotifier<Duration> elapsed = ValueNotifier(Duration.zero);
  @override
  final ValueNotifier<bool> micMuted = ValueNotifier(false);
  @override
  final ValueNotifier<bool> userCameraOn = ValueNotifier(false);
  @override
  final ValueNotifier<bool> novaVideoOn = ValueNotifier(true);
  @override
  final ValueNotifier<AvatarMattingState> matting = ValueNotifier(
    const AvatarMattingState(),
  );
  @override
  final ValueNotifier<bool> mattingRequested = ValueNotifier(false);
  @override
  final ValueNotifier<AvatarSyncStats?> stats = ValueNotifier(null);
  @override
  final ValueNotifier<bool> videoReady = ValueNotifier(false);

  /// Dials and enters the room. Throws [RtcCallFailure] (or StateError
  /// 'microphone_denied' / 'rtc_busy') when the call cannot start, before any
  /// media is up, so the caller can fall back; later problems end the call.
  Future<void> start() async {
    if (_started) throw StateError('rtc_started');
    _started = true;
    if (_active != null) throw StateError('rtc_busy');
    _active = this;
    _starting = true;
    try {
      if (!await requestMicrophone()) throw StateError('microphone_denied');
      _check();
      final rtc = _engine = await engine();
      _check();
      final ticket = _ticket = await api.create(_newKey(), context: context);
      _callId = ticket.callId;
      _check();
      if (ticket.terminal) throw RtcCallFailure(ticket.state);
      final remaining = ticket.expiresAt.difference(DateTime.now());
      if (remaining <= Duration.zero) throw const RtcCallFailure('expired');
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
      _expiry = Timer(remaining, () => _fail('expired'));
      _scheduleHeartbeat();
      _events = rtc.events.listen(_onEvent);
      _join = Timer(joinTimeout, () => _fail('rtc_join_timeout'));
      rtc.enter(ticket);
    } catch (_) {
      // Also frees what arrived after a hang-up during the dial.
      await _release();
      rethrow;
    } finally {
      _starting = false;
      if (_ended && identical(_active, this)) _active = null;
    }
  }

  void _check() {
    if (_ended) throw const RtcCallFailure('cancelled');
  }

  void _onEvent(RtcEngineEvent event) {
    if (_ended) return;
    final bot = _ticket!.botId;
    switch (event) {
      case RtcEntered(:final result):
        _join?.cancel();
        if (result <= 0) return _fail('rtc_enter_$result');
        _entered = true;
        _engine!.startMicrophone();
        if (micMuted.value) _engine!.muteMicrophone(true);
      case RtcExited():
        _fail('rtc_exited');
      case RtcEngineError(:final code):
        _fail('rtc_error_$code');
      case RtcConnection(:final lost):
        if (lost && phase.value == AvatarCallPhase.live) {
          phase.value = AvatarCallPhase.recovering;
        } else if (!lost && phase.value == AvatarCallPhase.recovering) {
          phase.value = AvatarCallPhase.live;
        }
      case RtcRemoteMedia(:final user, :final video, :final on)
          when user == bot:
        if (video) {
          _videoOn = on;
          _bindVideo();
        } else {
          _engine!.receiveAudio(bot, on);
        }
        if (on) _botArrived(video: video);
      case RtcFirstFrame(:final user, :final video) when user == bot:
        _botArrived(video: video);
      case RtcCustomMessage(:final user, :final cmdId, :final message)
          when user == bot && cmdId == rtcTranscriptCmdId:
        final turn = _transcript.accept(message);
        if (turn != null) _onTranscript(turn);
      default:
        break;
    }
  }

  /// Connected only once the room is entered and the bot's media arrives.
  void _botArrived({required bool video}) {
    if (video) {
      _botSeen = true;
    } else {
      _botHeard = true;
    }
    if (!_entered || phase.value != AvatarCallPhase.connecting) return;
    if (!_botHeard && !_botSeen) return;
    phase.value = AvatarCallPhase.live;
    _stopwatch.start();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      elapsed.value = _stopwatch.elapsed;
    });
  }

  void _onTranscript(RtcTranscriptTurn turn) {
    final role = turn.role == 'user'
        ? AvatarTurnRole.user
        : AvatarTurnRole.nova;
    final list = [...turns.value];
    final index = list.indexWhere((t) => t.id == turn.turn && t.role == role);
    final next = AvatarTurn(
      id: turn.turn,
      role: role,
      text: turn.text,
      isFinal: turn.isFinal,
    );
    if (index < 0) {
      list.add(next);
    } else {
      list[index] = next;
    }
    if (list.length > 200) list.removeRange(0, list.length - 200);
    turns.value = List.unmodifiable(list);
    if (turn.isFinal && turn.text.trim().isNotEmpty) onTurn?.call(turn);
  }

  void _bindVideo() {
    final rtc = _engine, bot = _ticket?.botId;
    if (rtc == null || bot == null || _ended) return;
    final want = _videoOn && novaVideoOn.value ? _viewId : null;
    if (want == _boundView) return;
    rtc.bindVideo(bot, want);
    _boundView = want;
    videoReady.value = want != null;
  }

  void _scheduleHeartbeat() {
    _heartbeat = Timer(heartbeat, () async {
      final id = _callId;
      if (_ended || id == null) return;
      try {
        final status = await api.status(id);
        if (_ended) return;
        if (status.terminal) return _fail(status.state);
      } on RtcCallFailure catch (e) {
        if (_ended) return;
        // Told as a dial refusal would be: a 403 here is not an expired code.
        if (e.callGone || e.unauthorized) {
          return _fail(rtcFailureReason(e.code, e.status));
        }
        // 503 and the like: keep the room; the next beat tries again.
      } catch (_) {
        // A lost beat is not a lost call; the idle timeout is 90 s.
      }
      if (!_ended) _scheduleHeartbeat();
    });
  }

  @override
  Widget buildVideo() => switch (_engine) {
    final rtc? => _RtcVideoHost(
      onDispose: _onViewGone,
      child: rtc.videoView(_onView),
    ),
    null => const SizedBox(),
  };

  void _onView(int id) {
    if (_ended) return;
    _viewId = id;
    _boundView = null;
    _bindVideo();
  }

  /// The platform view went away (page closed, call minimised): the remote
  /// stream must stop drawing into a view that no longer exists.
  void _onViewGone() {
    if (_viewId == null) return;
    _viewId = null;
    _bindVideo();
  }

  @override
  void setMicMuted(bool muted) {
    if (_ended) return;
    micMuted.value = muted;
    if (_entered) _engine?.muteMicrophone(muted);
  }

  @override
  void setUserCamera(bool on) {
    // The bot only listens: no camera uplink on this route.
  }

  @override
  void setNovaVideo(bool on) {
    if (_ended || novaVideoOn.value == on) return;
    novaVideoOn.value = on;
    if (phase.value == AvatarCallPhase.live && !on) {
      phase.value = AvatarCallPhase.voiceOnly;
    } else if (phase.value == AvatarCallPhase.voiceOnly && on) {
      phase.value = AvatarCallPhase.live;
    }
    _bindVideo();
  }

  @override
  void setMattingEnabled(bool enabled) {}

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Foreground only for now: leaving the app hangs up and frees the mic.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _fail('call_paused_by_system');
    }
  }

  void _fail(String code) {
    if (_ended) return;
    _failure = code;
    unawaited(hangUp());
  }

  @override
  Future<void> hangUp() => _hangingUp ??= _hangUp();

  Future<void> _hangUp() async {
    if (!_ended && !_disposed) {
      phase.value = _failure != null
          ? AvatarCallPhase.failed
          : AvatarCallPhase.ended;
    }
    await _release();
    if (!_disposed) phase.value = AvatarCallPhase.ended;
    onEnded?.call(_failure);
  }

  /// Frees everything; the service is told even when the room never opened.
  /// Safe to repeat: each resource is released once.
  Future<void> _release() async {
    _ended = true;
    _heartbeat?.cancel();
    _expiry?.cancel();
    _join?.cancel();
    _clock?.cancel();
    _stopwatch.stop();
    if (_observing) {
      _observing = false;
      WidgetsBinding.instance.removeObserver(this);
    }
    final id = _callId;
    var deletion = Future<void>.value();
    if (id != null && !_deleteSent) {
      _deleteSent = true;
      deletion = api.end(id).then((_) {}, onError: (Object _) {});
    }
    final events = _events, rtc = _engine;
    _events = null;
    _engine = null;
    await events?.cancel();
    await rtc?.leave();
    if (!_disposed) videoReady.value = false;
    // Out of the room: a new call may start, and this one counts as ended,
    // while the service is told.
    if (!_starting && identical(_active, this)) _active = null;
    unawaited(deletion);
  }

  void dispose() {
    if (_disposed) return;
    unawaited(hangUp().catchError((Object _) {}));
    _disposed = true;
    for (final n in <ChangeNotifier>[
      phase,
      mode,
      turns,
      elapsed,
      micMuted,
      userCameraOn,
      novaVideoOn,
      matting,
      mattingRequested,
      stats,
      videoReady,
    ]) {
      n.dispose();
    }
  }
}

/// Tells the call when the video view leaves the tree.
class _RtcVideoHost extends StatefulWidget {
  const _RtcVideoHost({required this.child, required this.onDispose});
  final Widget child;
  final VoidCallback onDispose;

  @override
  State<_RtcVideoHost> createState() => _RtcVideoHostState();
}

class _RtcVideoHostState extends State<_RtcVideoHost> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
