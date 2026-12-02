// Deterministic alignment core. The owner drives tick() and the
// audio sink; no timers, sockets, or UI state are created here.
import 'dart:math' as math;

import 'avatar_contract.dart';

class AvatarSyncEngine {
  AvatarSyncEngine({
    required this.relay,
    required this.clock,
    required this.onAudio,
    this.onTranscript,
    this.onFrame,
    this.onDiscardedFrame,
    this.onPhase,
    this.nativePlayback = false,
  });

  final AvatarRelay relay;
  final int Function() clock;
  final void Function(AvatarAudioChunk) onAudio;
  final void Function(String turnId, String text)? onTranscript;
  final void Function(AvatarFrame?)? onFrame;
  final void Function(AvatarFrame)? onDiscardedFrame;
  final void Function(AvatarCallPhase)? onPhase;
  final bool nativePlayback;
  static const maxDelayMs = 1200;
  // The first frame on iPhone 13 Pro can take about 4.55s after preparation.
  static const _nativeFirstFrameMs = 7000;
  static const _nativeBlockMs = 2000;
  static const maxFrames = 900;

  /// Video this far ahead of the playhead is enough to let more audio queue
  /// behind audio that is already playing.
  static const leadGuardMs = 240;
  final _held = <_HeldAudio>[];
  final _pendingText = <_TranscriptChunk>[];
  final _latest = <String, _TranscriptChunk>{};
  final _interruptedTurns = <String>{};
  final _frames = <AvatarFrame>[];
  final _spoken = <String, int>{};
  int _epoch = 0, _delayMs = 700, _capHits = 0;
  int? _lastTick, _firstAudioAt, _matchedT;
  double _playhead = 0, _releasedEnd = 0;
  AvatarFrame? _shown;
  bool _continuous = false;
  int? _mediaOrigin, _lastFrameAt, _audioWaitSince;
  int receivedFrames = 0, displayedFrames = 0, droppedFrames = 0;
  int? _firstFrameMs, _nativeHeadWaitAt;
  bool _nativeCatchup = false;

  void setContinuous(bool value) {
    _continuous = value;
    _mediaOrigin = null;
  }

  bool _enabled = true, _measured = false, _closed = false, _ticking = false;

  int get epoch => _epoch;
  int get delayMs => _enabled ? _delayMs : 0;
  int get playheadMs => _playhead.floor();
  bool get avatarEnabled => _enabled;
  int get bufferedFrames => _frames.length;
  int? get firstFrameMs => _firstFrameMs;

  void reportPlayback(int mediaMs) {
    if (!nativePlayback || _closed) return;
    _playhead = math.max(_playhead, math.min(mediaMs.toDouble(), _releasedEnd));
    tick();
  }

  /// Text must be the transcript share associated with this chunk, not the
  /// entire response repeated for every chunk.
  void addAudio(
    AvatarAudioChunk chunk, {
    String turnId = '',
    String text = '',
  }) {
    if (_closed || chunk.epoch != _epoch) return;
    if (chunk.offsetMs < 0 ||
        chunk.sampleRate != 24000 ||
        chunk.pcm.isEmpty ||
        chunk.pcm.length.isOdd ||
        chunk.pcm.length > 1024 * 1024) {
      throw const FormatException('Invalid avatar audio');
    }
    tick();
    if (_closed || chunk.epoch != _epoch) return;
    final held = _HeldAudio(chunk, clock(), turnId, text);
    _latest[turnId] = held.transcript;
    _firstAudioAt ??= held.at;
    if (!_enabled) {
      _release(held);
      tick();
      return;
    }
    _held.add(held);
    relay.sendAudio(chunk);
    tick();
  }

  void addFrame(AvatarFrame frame) {
    if (_closed || !_enabled || frame.epoch != _epoch) return;
    if (frame.tMs < 0 ||
        frame.width <= 0 ||
        frame.height <= 0 ||
        (frame.jpeg.isEmpty && frame.nativeTextureId == null) ||
        frame.jpeg.length > 1024 * 1024) {
      throw const FormatException('Invalid avatar frame');
    }
    receivedFrames++;
    if (nativePlayback && frame.mode == 'idle') {
      // The idle clock must never satisfy a speech chunk or advance its playhead.
      if (_held.isNotEmpty ||
          _frames.isNotEmpty ||
          playheadMs < _releasedEnd.floor()) {
        droppedFrames++;
        onDiscardedFrame?.call(frame);
      } else {
        displayedFrames++;
        onFrame?.call(frame);
      }
      return;
    }
    if (_continuous) {
      if (frame.mediaMs == null ||
          frame.sequence == null ||
          frame.mode == null) {
        throw const FormatException('Missing continuous media mapping');
      }
      if (_shown?.mediaMs != null && frame.mediaMs! <= _shown!.mediaMs!) {
        droppedFrames++;
        return;
      }
      if (frame.mode == 'speaking') _measureFirstFrame();
      _lastFrameAt = clock();
      _mediaOrigin ??= clock() - frame.mediaMs!;
      // Resume at fresh media after a network stall rather than discarding every arriving frame.
      if (clock() - _mediaOrigin! - frame.mediaMs! > 400) {
        _mediaOrigin = clock() - frame.mediaMs!;
      }
      _frames.add(frame);
      _frames.sort((a, b) => a.mediaMs!.compareTo(b.mediaMs!));
      if (_frames.length > 100) {
        droppedFrames += _frames.length - 100;
        _frames.removeRange(100, _frames.length);
      }
      tick();
      return;
    }
    tick();
    if (_closed || !_enabled || frame.epoch != _epoch) {
      droppedFrames++;
      return;
    }
    if (frame.tMs < _playhead - 120) {
      droppedFrames++;
      onDiscardedFrame?.call(frame);
      return;
    }
    _measureFirstFrame();
    if (!_measured && _firstAudioAt != null) {
      _delayMs = (clock() - _firstAudioAt!).clamp(
        0,
        nativePlayback ? _nativeFirstFrameMs : maxDelayMs,
      );
      _measured = true;
    }
    _matchedT = math.max(_matchedT ?? 0, frame.tMs);
    _frames.add(frame);
    _frames.sort((a, b) => a.tMs.compareTo(b.tMs));
    // Future frames are normal: rendering may run faster than playback.
    if (_frames.length > maxFrames) {
      // Thin the buffer instead of dropping the frames that are due next: the
      // picture keeps moving, at half the frame rate for the buffered part.
      final kept = <AvatarFrame>[
        for (var i = 0; i < _frames.length; i++)
          if (i.isEven) _frames[i],
      ];
      droppedFrames += _frames.length - kept.length;
      _frames
        ..clear()
        ..addAll(kept);
    }
    tick();
  }

  void _measureFirstFrame() {
    final firstAudioAt = _firstAudioAt;
    if (firstAudioAt != null) _firstFrameMs ??= clock() - firstAudioAt;
  }

  /// Monotonic millisecond clock; call on frame arrivals and playback ticks.
  /// Silence never moves the epoch audio timeline beyond released audio.
  void tick() {
    if (_closed || _ticking) return;
    _ticking = true;
    try {
      final now = clock();
      if (!nativePlayback && _lastTick != null) {
        _playhead = math.min(
          _releasedEnd,
          _playhead + math.max(0, now - _lastTick!),
        );
      }
      _lastTick = now;
      if (_continuous && _enabled) {
        _tickContinuous(now);
        return;
      }
      while (_held.isNotEmpty) {
        final held = _held.first;
        final covered = (_matchedT ?? -1) >= held.chunk.offsetMs;
        // Providers send audio several times faster than it plays and the
        // renderer is faster than playback too, so audio queued behind audio
        // that is already playing starts much later than it arrives. It is
        // enough that the video is ahead of what is playing now; waiting for
        // frames of audio that is seconds away only makes later chunks time out.
        final ahead =
            _releasedEnd > _playhead &&
            (_matchedT ?? -1) >= _playhead + leadGuardMs;
        final fine = covered || ahead;
        if (nativePlayback) {
          if (fine) {
            _nativeHeadWaitAt = null;
            _nativeCatchup = false;
          } else if (!_nativeCatchup) {
            // A TTS burst may queue several blocks before the first frame. A
            // later block's budget starts when it reaches the head of the queue.
            final waitAt = _nativeHeadWaitAt ??= now;
            final limit = _matchedT == null
                ? _nativeFirstFrameMs
                : _nativeBlockMs;
            if (now - waitAt < limit) break;
            _nativeCatchup = true;
          }
        } else {
          if (!fine && now - held.at < maxDelayMs) break;
          _capHits = fine ? 0 : _capHits + 1;
        }
        _held.removeAt(0);
        final activeEpoch = _epoch;
        _release(held);
        _emitDueText();
        if (_epoch != activeEpoch || _closed) return;
        if (!nativePlayback && _capHits >= 2) {
          setAvatarEnabled(false, retainFrame: true);
          return;
        }
      }
      AvatarFrame? due;
      while (_frames.isNotEmpty && _frames.first.tMs <= _playhead) {
        if (due != null) droppedFrames++;
        due = _frames.removeAt(0);
      }
      if (due != null) {
        if (_shown == null || due.tMs >= _shown!.tMs) {
          _shown = due;
          displayedFrames++;
          onFrame?.call(due);
        } else {
          droppedFrames++;
        }
      }
    } finally {
      try {
        _emitDueText();
      } finally {
        _ticking = false;
      }
    }
  }

  void _tickContinuous(int now) {
    final mediaNow = _mediaOrigin == null ? -1 : now - _mediaOrigin!;
    AvatarFrame? due;
    while (_frames.isNotEmpty && _frames.first.mediaMs! <= mediaNow) {
      if (due != null) droppedFrames++;
      due = _frames.removeAt(0);
    }
    if (due != null) {
      _shown = due;
      displayedFrames++;
      final activeEpoch = _epoch;
      onFrame?.call(due);
      if (_closed || _epoch != activeEpoch || !_enabled) return;
      final transport = relay;
      if (transport is ContinuousAvatarRelay) {
        (transport as ContinuousAvatarRelay).played(_epoch, due.sequence!);
      }
    }
    final shown = _shown;
    if (shown?.mode == 'speaking') {
      final audioNow = shown!.tMs + math.max(0, mediaNow - shown.mediaMs!);
      final end = shown.audioEndMs ?? shown.tMs + 400;
      while (_held.isNotEmpty &&
          _held.first.chunk.offsetMs <= audioNow &&
          _held.first.chunk.offsetMs < end) {
        final activeEpoch = _epoch;
        _release(_held.removeAt(0));
        if (_closed || _epoch != activeEpoch || !_enabled) return;
      }
    }
    if (_held.isNotEmpty && _releasedEnd <= _playhead) {
      _audioWaitSince ??= now;
    } else {
      _audioWaitSince = null;
    }
    if (_held.isNotEmpty &&
        (now - (_lastFrameAt ?? _held.first.at) >= maxDelayMs ||
            (_audioWaitSince != null &&
                now - _audioWaitSince! >= maxDelayMs))) {
      setAvatarEnabled(false, retainFrame: true);
    }
  }

  void _release(_HeldAudio held) {
    if (held.chunk.epoch != _epoch || _closed) return;
    if (_releasedEnd <= _playhead) _playhead = held.chunk.offsetMs.toDouble();
    _releasedEnd = math.max(
      _releasedEnd,
      held.chunk.offsetMs +
          held.chunk.pcm.length / 2 * 1000 / held.chunk.sampleRate,
    );
    _lastTick = clock();
    _pendingText.add(held.transcript);
    onAudio(held.chunk);
  }

  void _emitDueText() {
    while (!_closed &&
        _pendingText.isNotEmpty &&
        _pendingText.first.offsetMs <= _playhead) {
      final chunk = _pendingText.removeAt(0);
      if (chunk.epoch != _epoch) continue;
      chunk.emitted = true;
      _emitText(chunk.turnId, chunk.text);
    }
  }

  void _emitText(String turnId, String text) {
    if (_closed || text.isEmpty) return;
    _spoken.update(turnId, (n) => n + text.length, ifAbsent: () => text.length);
    onTranscript?.call(turnId, text);
  }

  /// Late deltas belong to the latest chunk, even after its audio was queued.
  void appendText(String turnId, String text) {
    if (_closed || _interruptedTurns.contains(turnId) || text.isEmpty) return;
    final chunk = _latest[turnId];
    if (chunk == null || chunk.emitted) {
      _emitText(turnId, text);
    } else {
      chunk.text += text;
    }
  }

  void setAvatarEnabled(bool enabled, {bool retainFrame = false}) {
    tick();
    if (_closed || enabled == _enabled) return;
    _enabled = enabled;
    _frames.clear();
    _mediaOrigin = _lastFrameAt = _audioWaitSince = null;
    _shown = null;
    _matchedT = null;
    _capHits = 0;
    _nativeHeadWaitAt = null;
    _nativeCatchup = false;
    _measured = false;
    _firstAudioAt = null;
    _delayMs = 700;
    relay.setAvatarEnabled(enabled);
    final activeEpoch = _epoch;
    if (!retainFrame) onFrame?.call(null);
    if (_closed || _epoch != activeEpoch || _enabled != enabled) return;
    onPhase?.call(enabled ? AvatarCallPhase.live : AvatarCallPhase.voiceOnly);
    while (!_enabled && !_closed && _epoch == activeEpoch && _held.isNotEmpty) {
      _release(_held.removeAt(0));
    }
    tick();
  }

  /// Returned counts are frozen playhead-emitted shares for interrupted turns. The caller uses them for AvatarTurn.spokenChars.
  Map<String, int> interrupt({bool markInterrupted = true}) {
    final spoken = Map<String, int>.of(_spoken);
    if (_closed) return spoken;
    _epoch++;
    if (markInterrupted) {
      _interruptedTurns.addAll(_latest.keys);
      _interruptedTurns.addAll(_spoken.keys);
    } else {
      // The old audio already passed through to voice playback during recovery.
      for (final chunk in _pendingText) {
        _emitText(chunk.turnId, chunk.text);
      }
    }
    _latest.clear();
    _pendingText.clear();
    _held.clear();
    _frames.clear();
    if (markInterrupted) _spoken.clear();
    _shown = null;
    _matchedT = null;
    _lastTick = null;
    _firstAudioAt = null;
    _playhead = _releasedEnd = 0;
    _mediaOrigin = _lastFrameAt = _audioWaitSince = null;
    _measured = false;
    _capHits = 0;
    _nativeHeadWaitAt = null;
    _nativeCatchup = false;
    onFrame?.call(null);
    relay.interrupt(_epoch);
    return spoken;
  }

  /// The relay lifecycle is owned by the caller, so close only cancels work.
  void close() {
    if (_closed) return;
    _closed = true;
    _pendingText.clear();
    _latest.clear();
    _held.clear();
    _frames.clear();
    _spoken.clear();
    _shown = null;
  }
}

class _HeldAudio {
  _HeldAudio(this.chunk, this.at, String turnId, String text)
    : transcript = _TranscriptChunk(chunk.epoch, chunk.offsetMs, turnId, text);
  final AvatarAudioChunk chunk;
  final int at;
  final _TranscriptChunk transcript;
}

class _TranscriptChunk {
  _TranscriptChunk(this.epoch, this.offsetMs, this.turnId, this.text);
  final int epoch, offsetMs;
  final String turnId;
  String text;
  bool emitted = false;
}
