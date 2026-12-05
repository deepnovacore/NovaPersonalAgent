import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart'
    show ValueNotifier, Uint8List, debugPrint;

import '../voice_provider.dart';
import 'avatar_contract.dart';
import 'avatar_sync.dart';

sealed class AvatarFeedEvent {
  const AvatarFeedEvent();
}

final class UserText extends AvatarFeedEvent {
  const UserText({
    required this.itemId,
    required this.text,
    required this.isFinal,
  });
  final String itemId, text;
  final bool isFinal;
}

final class NovaText extends AvatarFeedEvent {
  const NovaText({required this.turnId, required this.delta});
  final String turnId, delta;
}

final class NovaTurnEnded extends AvatarFeedEvent {
  const NovaTurnEnded({
    required this.turnId,
    required this.interrupted,
    required this.fullText,
    this.spokenChars,
  });
  final String turnId, fullText;
  final bool interrupted;
  final int? spokenChars;
}

class AvatarCallFeed {
  AvatarCallFeed({required this.turns});
  final frame = ValueNotifier<AvatarFrame?>(null);
  final phase = ValueNotifier(AvatarCallPhase.connecting);
  final stats = ValueNotifier<AvatarSyncStats?>(null);
  final mode = ValueNotifier<AvatarCallMode>((avatar: null, voice: null));
  final matting = ValueNotifier(const AvatarMattingState());
  final mattingRequested = ValueNotifier(false);
  final character = ValueNotifier<String?>(null);
  final Stream<AvatarFeedEvent> turns;
}

/// Decorates playback without changing the phone session or provider epochs.
class AvatarSyncedVoiceProvider
    implements VoiceProvider, VoiceProviderDecorator, VoiceMemoryContext {
  AvatarSyncedVoiceProvider({
    required this.inner,
    required this.relay,
    this.voiceRoute = AvatarVoiceRoute.realtime,
    int Function()? clock,
    this.tickEvery = const Duration(milliseconds: 40),
    bool avatarEnabled = true,
    bool mattingEnabled = false,
    this.sendMicrophoneToAvatar = true,
    this.onClosed,
    void Function(String line)? log,
  }) : _log = log ?? debugPrint,
       _avatarRequested = avatarEnabled {
    if (tickEvery <= Duration.zero) {
      throw ArgumentError.value(tickEvery, 'tickEvery');
    }
    final stopwatch = Stopwatch()..start();
    _clock = clock ?? () => stopwatch.elapsedMilliseconds;
    feed = AvatarCallFeed(turns: _turns.stream);
    _engine = AvatarSyncEngine(
      relay: relay,
      clock: _clock,
      onAudio: _releaseAudio,
      onTranscript: (id, text) {
        if (!_closed && !_dead.contains(id)) {
          _turns.add(NovaText(turnId: id, delta: text));
        }
      },
      onFrame: (value) {
        if (_closed) return;
        feed.frame.value = value;
        if (value != null) {
          _shownAt.add(_clock());
          _lastVideoAt = _clock();
          _retryAttempt = 0;
          _recovering = false;
          _retryTimer?.cancel();
          _retryTimer = null;
          _retryAgain = false;
          feed.phase.value = AvatarCallPhase.live;
        }
      },
      onPhase: (phase) {
        if (_closed) return;
        feed.phase.value = phase == AvatarCallPhase.live && _recovering
            ? AvatarCallPhase.recovering
            : phase;
        _log(
          phase == AvatarCallPhase.voiceOnly
              ? '[NovaAvatar] phase=voiceOnly reason=$_voiceOnlyReason'
              : '[NovaAvatar] phase=${feed.phase.value.name}',
        );
        _voiceOnlyReason = 'video_late';
        if (phase == AvatarCallPhase.voiceOnly && _avatarRequested) {
          _scheduleReconnect();
        }
      },
    );
    if (!avatarEnabled) _engine.setAvatarEnabled(false);
    setMattingEnabled(mattingEnabled);
  }

  @override
  final VoiceProvider inner;
  final AvatarRelay relay;
  final AvatarVoiceRoute voiceRoute;
  final bool sendMicrophoneToAvatar;

  /// Runs once the call has closed, e.g. to release the avatar lease.
  final Future<void> Function()? onClosed;

  AvatarPerformanceRoute get _avatarRoute => AvatarPerformanceRoute.relay;

  /// Why the next switch to voice only happens. The engine itself switches
  /// only when frames arrive too late, which is the default.
  String _voiceOnlyReason = 'video_late';

  /// Status lines only: fixed words, never server text, tokens or content.
  final void Function(String line) _log;
  final Duration tickEvery;
  late final AvatarCallFeed feed;
  late final AvatarSyncEngine _engine;
  late final int Function() _clock;
  final _events = StreamController<VoiceEvent>.broadcast();
  final _turns = StreamController<AvatarFeedEvent>.broadcast();
  final _responses = <String, _Response>{};
  final _dead = <String>{};
  final _audio = <int, Queue<VoiceEvent>>{};
  final _shownAt = Queue<int>();
  StreamSubscription<VoiceEvent>? _innerSub;
  StreamSubscription<AvatarRelayEvent>? _relaySub;
  Timer? _timer, _retryTimer;
  int _retryAttempt = 0;
  int? _lastVideoAt;
  bool _avatarRequested, _recovering = false, _retryAllowed = true;
  bool _reconnecting = false, _retryAgain = false;
  Future<void>? _connecting, _closing;
  int _samples = 0, _lastStatsAt = 0;
  int? _lastProfileAt;
  bool _closed = false;

  @override
  VoiceCapabilities get capabilities => inner.capabilities;
  @override
  Stream<VoiceEvent> get events => _events.stream;

  @override
  Future<void> connect({
    required int epoch,
    required String instructions,
    List<VoiceHistoryItem> history = const [],
    List<Map<String, dynamic>> tools = const [],
  }) {
    if (_closed) return Future.value();
    return _connecting ??= _connect(epoch, instructions, history, tools);
  }

  Future<void> _connect(
    int epoch,
    String instructions,
    List<VoiceHistoryItem> history,
    List<Map<String, dynamic>> tools,
  ) async {
    _innerSub = inner.events.listen(
      _receive,
      onError: (Object error, StackTrace stack) {
        if (!_closed) _events.addError(error, stack);
      },
    );
    _relaySub = relay.events.listen(
      _relayEvent,
      onError: (Object _) => _fallback('relay_error'),
      onDone: () => _fallback('relay_closed'),
    );
    _timer = Timer.periodic(tickEvery, (_) => _tick());
    // Relay readiness is independent of the voice provider's connection.
    unawaited(
      Future<void>.sync(
        relay.connect,
      ).catchError((Object _) => _fallback('relay_unreachable')),
    );
    try {
      await inner.connect(
        epoch: epoch,
        instructions: instructions,
        history: history,
        tools: tools,
      );
      if (!_closed) {
        feed.mode.value = (avatar: feed.mode.value.avatar, voice: voiceRoute);
      }
    } catch (_) {
      await close();
      rethrow;
    }
  }

  void _fallback(String reason) {
    if (_closed) return;
    _voiceOnlyReason = reason;
    feed.mode.value = (avatar: null, voice: feed.mode.value.voice);
    if (reason == 'bad_frame' ||
        reason == 'invalid_audio' ||
        reason == 'relay_invalid_message' ||
        reason == 'relay_auth_failed') {
      _retryAllowed = false;
      _recovering = false;
      _retryAgain = false;
      _retryTimer?.cancel();
      _retryTimer = null;
    }
    _engine.setAvatarEnabled(false, retainFrame: true);
    feed.phase.value = AvatarCallPhase.voiceOnly;
    _lastVideoAt = null;
    _updateStats(force: true);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_closed ||
        !_avatarRequested ||
        !_retryAllowed ||
        relay is! ReconnectableAvatarRelay) {
      return;
    }
    _recovering = true;
    feed.phase.value = AvatarCallPhase.recovering;
    if (_retryTimer != null) return;
    if (_reconnecting) {
      _retryAgain = true;
      return;
    }
    const seconds = [1, 2, 4, 8, 15];
    final delay = seconds[_retryAttempt.clamp(0, seconds.length - 1)];
    _retryAttempt++;
    _retryTimer = Timer(Duration(seconds: delay), () async {
      _retryTimer = null;
      if (_closed || !_avatarRequested) return;
      // Fallback flushes held audio first; the new video session never replays it.
      _engine.interrupt(markInterrupted: false);
      _samples = 0;
      for (final response in _responses.values) {
        response.endMs = 0;
      }
      _reconnecting = true;
      try {
        await (relay as ReconnectableAvatarRelay).reconnect();
      } catch (_) {
        _fallback('relay_reconnect_failed');
      } finally {
        _reconnecting = false;
        if (_retryAgain) {
          _retryAgain = false;
          _scheduleReconnect();
        }
      }
    });
  }

  void _relayEvent(AvatarRelayEvent event) {
    if (_closed) return;
    switch (event) {
      case AvatarRelayFrame(:final frame):
        try {
          _engine.addFrame(frame);
        } on FormatException {
          _fallback('bad_frame');
        }
      case AvatarRelayMatting(:final state):
        feed.matting.value = state;
      case AvatarRelayReady(
        :final continuous,
        :final alpha,
        :final mattingControl,
        :final character,
      ):
        if (character != null) feed.character.value = character;
        feed.matting.value = AvatarMattingState(
          available: alpha && mattingControl,
        );
        feed.mode.value = (avatar: _avatarRoute, voice: feed.mode.value.voice);
        _engine.setContinuous(continuous);
        if (_recovering && _avatarRequested) {
          _engine.setAvatarEnabled(true, retainFrame: true);
        }
        _lastVideoAt = continuous ? _clock() : null;
        feed.phase.value = _recovering
            ? AvatarCallPhase.recovering
            : _engine.avatarEnabled
            ? AvatarCallPhase.live
            : AvatarCallPhase.voiceOnly;
        _log('[NovaAvatar] phase=${feed.phase.value.name}');
      case AvatarRelayDegraded():
        _fallback('relay_degraded');
      case AvatarRelayClosed(:final reason):
        _fallback(
          reason == 'relay_invalid_message' || reason == 'relay_auth_failed'
              ? reason
              : 'relay_closed',
        );
    }
    _updateStats();
  }

  void _tick() {
    if (_closed) return;
    _engine.tick();
    // The local renderer manages its own backpressure and reports failure.
    if (!_engine.nativePlayback &&
        _avatarRequested &&
        _engine.avatarEnabled &&
        _lastVideoAt != null &&
        _clock() - _lastVideoAt! >= 5000) {
      _fallback('video_stalled');
    }
    _updateStats();
  }

  void _updateStats({bool force = false}) {
    final now = _clock();
    if (now - _lastStatsAt >= 5000) {
      _lastStatsAt = now;
      _log(
        '[NovaAvatar] received=${_engine.receivedFrames} displayed=${_engine.displayedFrames} dropped=${_engine.droppedFrames} buffered=${_engine.bufferedFrames}',
      );
    }
    final previous = feed.stats.value;
    final firstFrameArrived =
        previous?.receivedFrames == 0 && _engine.receivedFrames > 0;
    final lastProfileAt = _lastProfileAt;
    if (!force &&
        !firstFrameArrived &&
        previous?.firstFrameMs == _engine.firstFrameMs &&
        lastProfileAt != null &&
        now - lastProfileAt < 500) {
      return;
    }
    _lastProfileAt = now;
    final cutoff = now - 1000;
    while (_shownAt.isNotEmpty && _shownAt.first <= cutoff) {
      _shownAt.removeFirst();
    }
    feed.stats.value = AvatarSyncStats(
      delayMs: _engine.delayMs,
      fps: _shownAt.length.toDouble(),
      route: _avatarRoute,
      firstFrameMs: _engine.firstFrameMs,
      bufferedFrames: _engine.bufferedFrames,
      receivedFrames: _engine.receivedFrames,
      submittedFrames: _engine.displayedFrames,
      droppedFrames: _engine.droppedFrames,
    );
  }

  void _receive(VoiceEvent event) {
    if (_closed) return;
    if (event.kind == VoiceEventKind.audio &&
        event.sampleRate == 24000 &&
        event.pcm != null &&
        event.pcm!.length.isEven &&
        event.pcm!.length > 19200 &&
        event.pcm!.length <= 1024 * 1024 &&
        relay is ContinuousAvatarRelay) {
      final pcm = event.pcm!;
      for (var start = 0; start < pcm.length; start += 19200) {
        final end = (start + 19200).clamp(0, pcm.length);
        _receive(
          VoiceEvent(
            VoiceEventKind.audio,
            epoch: event.epoch,
            responseId: event.responseId,
            itemId: event.itemId,
            pcm: Uint8List.sublistView(pcm, start, end),
            sampleRate: event.sampleRate,
            hostOrigin: event.hostOrigin,
          ),
        );
      }
      return;
    }
    final id = event.responseId ?? '';
    if (_dead.contains(id) &&
        (event.kind == VoiceEventKind.audio ||
            event.kind == VoiceEventKind.text ||
            event.kind == VoiceEventKind.responseEnd)) {
      return;
    }
    if (event.kind == VoiceEventKind.cancelled) _interrupt(event.responseId);
    if (event.kind == VoiceEventKind.speechStart && _hasLiveResponse) {
      _interrupt();
    }
    if (event.kind == VoiceEventKind.audio) {
      if (event.sampleRate != 24000 ||
          event.pcm == null ||
          event.pcm!.isEmpty) {
        _events.add(event);
        return;
      }
      if (event.pcm!.length.isOdd || event.pcm!.length > 1024 * 1024) {
        _fallback('invalid_audio');
        _events.add(
          VoiceEvent(
            VoiceEventKind.error,
            epoch: event.epoch,
            responseId: event.responseId,
            code: 'avatar_invalid_audio',
          ),
        );
        return;
      }
      final response = _responses.putIfAbsent(id, _Response.new);
      final offset = _samples * 1000 ~/ 24000;
      response.startMs ??= offset;
      final chunk = AvatarAudioChunk(
        epoch: _engine.epoch,
        offsetMs: offset,
        sampleRate: event.sampleRate,
        pcm: event.pcm!,
      );
      _samples += event.pcm!.length ~/ 2;
      response.endMs = _samples * 1000 ~/ 24000;
      response.pending++;
      (_audio[offset] ??= Queue()).add(event);
      final text = response.text;
      response.sentChars += text.length;
      response.text = '';
      _engine.addAudio(chunk, turnId: id, text: text);
      _updateStats();
      return;
    }
    if (event.kind == VoiceEventKind.responseEnd) {
      final response = _responses.putIfAbsent(id, _Response.new);
      _flushText(id, response);
      if (response.pending > 0) {
        response.end = event;
      } else {
        _end(id, response, event);
      }
      return;
    }
    _events.add(event);
    switch (event.kind) {
      case VoiceEventKind.responseStart:
        _responses.putIfAbsent(id, _Response.new);
      case VoiceEventKind.text:
        final response = _responses.putIfAbsent(id, _Response.new);
        final text = event.text ?? '';
        response.fullText = event.replace || event.isFinal
            ? text
            : response.fullText + text;
        response.text = event.replace || event.isFinal
            ? text.substring(response.sentChars.clamp(0, text.length))
            : response.text + text;
        if (response.ended || response.end != null) _flushText(id, response);
      case VoiceEventKind.transcript:
        _turns.add(
          UserText(
            itemId: event.itemId ?? id,
            text: event.text ?? '',
            isFinal: event.isFinal,
          ),
        );
      default:
        break;
    }
  }

  void _flushText(String id, _Response response) {
    if (response.text.isEmpty) return;
    final text = response.text;
    response.text = '';
    response.sentChars += text.length;
    _engine.appendText(id, text);
  }

  void _releaseAudio(AvatarAudioChunk chunk) {
    if (_closed) return;
    final queue = _audio[chunk.offsetMs];
    if (queue == null || queue.isEmpty) return;
    final event = queue.removeFirst();
    if (queue.isEmpty) _audio.remove(chunk.offsetMs);
    final id = event.responseId ?? '';
    if (_dead.contains(id)) return;
    _events.add(event);
    final response = _responses[id]!;
    response.pending--;
    if (response.pending == 0 && response.end != null) {
      _end(id, response, response.end!);
    }
  }

  void _end(String id, _Response response, VoiceEvent event) {
    response.end = null;
    response.ended = true;
    _events.add(event);
    _turns.add(
      NovaTurnEnded(
        turnId: id,
        interrupted: false,
        fullText: response.fullText,
      ),
    );
  }

  bool get _hasLiveResponse => _responses.entries.any(
    (entry) =>
        !_dead.contains(entry.key) &&
        (!entry.value.ended ||
            entry.value.pending > 0 ||
            entry.value.endMs > _engine.playheadMs),
  );

  void _interrupt([String? target]) {
    if (_closed || (target != null && _dead.contains(target))) return;
    if (!_hasLiveResponse && target == null) return;
    final live = _responses.entries
        .where(
          (entry) =>
              !_dead.contains(entry.key) &&
              (!entry.value.ended ||
                  entry.value.pending > 0 ||
                  entry.value.endMs > _engine.playheadMs),
        )
        .map((e) => e.key)
        .toSet();
    if (target != null) live.add(target);
    if (live.isEmpty) return;
    final spoken = _engine.interrupt();
    _samples = 0;
    _audio.clear();
    _dead.addAll(_responses.keys);
    _dead.addAll(live);
    for (final id in live) {
      final response = _responses[id];
      if (response != null) {
        response.end = null;
        response.text = '';
        response.pending = 0;
      }
      _turns.add(
        NovaTurnEnded(
          turnId: id,
          interrupted: true,
          fullText: response?.fullText ?? '',
          spokenChars: spoken[id] ?? 0,
        ),
      );
    }
    _responses.clear();
  }

  void setMattingEnabled(bool enabled) {
    if (_closed) return;
    feed.mattingRequested.value = enabled;
    final transport = relay;
    if (transport is MattingAvatarRelay) {
      (transport as MattingAvatarRelay).setMattingEnabled(enabled);
    }
  }

  void setAvatarEnabled(bool enabled) {
    if (_closed) return;
    _avatarRequested = enabled;
    _retryTimer?.cancel();
    _retryTimer = null;
    if (!enabled) {
      _voiceOnlyReason = 'switched_off';
      _recovering = false;
      _retryAgain = false;
      _lastVideoAt = null;
      feed.frame.value = null;
      feed.phase.value = AvatarCallPhase.voiceOnly;
    } else {
      _retryAllowed = true;
      _retryAttempt = 0;
      if (relay is ReconnectableAvatarRelay &&
          (_recovering || feed.phase.value == AvatarCallPhase.voiceOnly)) {
        _fallback('video_resumed');
        return;
      }
    }
    _engine.setAvatarEnabled(enabled);
    _updateStats();
  }

  @override
  Future<void> sendAudio(Uint8List pcm16) {
    _sendMicrophone(pcm16);
    return inner.sendAudio(pcm16);
  }

  @override
  Future<void> resetMemoryContext(String instructions) async {
    _interrupt();
    if (inner is VoiceMemoryContext) {
      await (inner as VoiceMemoryContext).resetMemoryContext(instructions);
    } else {
      throw UnsupportedError('memory_context_reset_unavailable');
    }
  }

  void _sendMicrophone(Uint8List pcm16) {
    if (!sendMicrophoneToAvatar) return;
    final transport = relay;
    if (!_closed &&
        _engine.avatarEnabled &&
        transport is ContinuousAvatarRelay) {
      (transport as ContinuousAvatarRelay).sendMicrophone(pcm16);
    }
  }

  @override
  Future<void> submitText(String text) => inner.submitText(text);
  @override
  Future<void> cancelResponse(String responseId) {
    _interrupt(responseId);
    return inner.cancelResponse(responseId);
  }

  @override
  Future<void> injectHostItem(VoiceHostItem item) => inner.injectHostItem(item);
  @override
  Future<Set<String>> requestHostResponse(String itemId) =>
      inner.requestHostResponse(itemId);
  @override
  Future<void> reportPlayback(
    String responseId,
    int playedMs, {
    required bool interrupted,
  }) => inner.reportPlayback(responseId, playedMs, interrupted: interrupted);

  @override
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    _timer?.cancel();
    _retryTimer?.cancel();
    _engine.close();
    _audio.clear();
    _responses.clear();
    _shownAt.clear();
    feed.phase.value = AvatarCallPhase.failed;
    feed.stats.value = null;
    try {
      await Future.wait<void>([
        if (_innerSub != null) _innerSub!.cancel(),
        if (_relaySub != null) _relaySub!.cancel(),
        Future<void>.sync(relay.close),
        Future<void>.sync(inner.close),
      ]);
    } finally {
      await _events.close();
      await _turns.close();
      try {
        await onClosed?.call();
      } catch (_) {}
    }
  }
}

class _Response {
  String text = '', fullText = '';
  int sentChars = 0, pending = 0, endMs = 0;
  int? startMs;
  bool ended = false;
  VoiceEvent? end;
}
