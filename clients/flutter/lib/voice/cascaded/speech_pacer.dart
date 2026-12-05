import 'dart:async';
import 'dart:math' as math;

import 'ports.dart';

/// Rough length of [text] spoken: Han and kana about 200 ms each, Latin letters about 65 ms,
/// digits (read out in words) 250 ms, punctuation a short pause. Only ever compared with
/// itself: the pacer scales it by the audio each reply actually produced.
double estimateSpeechMs(String text) {
  var ms = 0.0;
  for (final rune in text.runes) {
    if ((rune >= 0x3040 && rune <= 0x30ff) ||
        (rune >= 0x3400 && rune <= 0x9fff) ||
        (rune >= 0xf900 && rune <= 0xfaff)) {
      ms += 200;
    } else if (rune >= 0x30 && rune <= 0x39) {
      ms += 250;
    } else if ((rune >= 0x41 && rune <= 0x5a) ||
        (rune >= 0x61 && rune <= 0x7a)) {
      ms += 65;
    } else if ('，。！？；：、,.!?;:'.runes.contains(rune)) {
      ms += 150;
    }
  }
  return ms;
}

/// Holds back on-device speech at the start of a reply, and again whenever playback runs dry,
/// until enough is buffered to play the rest without a gap at the pace synthesis actually runs.
///
/// The engine hands over whole clauses. Played the moment each one lands, a synthesis that runs
/// near or slower than real time leaves a silence before every next clause, and the reply comes
/// out a few words at a time. Started a little later from a buffer sized to the measured speed,
/// it plays through. A hold never lasts longer than [maxHold], so a slow phone trades at most
/// that much latency for smoothness.
class SpeechPacer {
  SpeechPacer(
    this._emit, {
    int Function()? nowMs,
    Timer Function(Duration, void Function())? timer,
    this.prior,
    this.maxHold = const Duration(seconds: 3),
    this.maxBufferMs = 8000,
  }) : _now = nowMs ?? _stopwatch(),
       _timer = timer ?? Timer.new;

  static int Function() _stopwatch() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }

  final void Function(CascadeAudio) _emit;
  final int Function() _now;
  final Timer Function(Duration, void Function()) _timer;

  /// Synthesis time per unit of audio seen on an earlier reply; used until this one has
  /// finished a segment of its own.
  final double? prior;
  final Duration maxHold;
  final double maxBufferMs;

  double _queuedEstimate = 0,
      _doneEstimate = 0,
      _doneAudioMs = 0,
      _doneSynthMs = 0;
  double _audioMs = 0, _segmentAudioMs = 0;
  int? _segmentSince;
  int _pending = 0;
  bool _holding = true, _textDone = false;
  final _held = <CascadeAudio>[];
  double _heldMs = 0;

  /// End of the audio released so far, on the [_now] timeline; playback is gapless until then.
  double _playEnd = 0;
  int? _holdSince;
  Timer? _holdTimer;

  /// Synthesis time per unit of audio over the segments finished in this reply, if any.
  double? get rho => _doneAudioMs > 0 ? _doneSynthMs / _doneAudioMs : null;

  /// [text] is now waiting for synthesis; its [begin] and [end] follow.
  void queued(String text) {
    _pending++;
    _queuedEstimate += estimateSpeechMs(text);
  }

  /// No more text will be queued in this reply.
  void textDone() {
    _textDone = true;
    _check();
  }

  /// Synthesis of one queued segment starts.
  void begin() {
    _segmentSince = _now();
    _segmentAudioMs = 0;
  }

  /// Synthesis of [text], started by [begin], ended.
  void end(String text) {
    final since = _segmentSince;
    if (since == null) return;
    _segmentSince = null;
    if (_pending > 0) _pending--;
    if (_segmentAudioMs > 0) {
      _doneSynthMs += _now() - since;
      _doneAudioMs += _segmentAudioMs;
      _doneEstimate += estimateSpeechMs(text);
    }
    _check();
  }

  void add(CascadeAudio audio) {
    final ms = audio.pcm.length / 2 / audio.sampleRate * 1000;
    _audioMs += ms;
    _segmentAudioMs += ms;
    final now = _now();
    if (!_holding && _playEnd <= now) {
      // Playback ran dry: build a buffer again rather than stutter clause by clause.
      _holding = true;
    }
    if (!_holding) {
      _release(audio, ms, now);
      return;
    }
    _held.add(audio);
    _heldMs += ms;
    if (_holdSince == null) {
      _holdSince = now;
      _holdTimer?.cancel();
      _holdTimer = _timer(maxHold, flush);
    }
    _check();
  }

  /// Releases everything held; called when the reply has no more audio, and on [maxHold].
  void flush() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _holdSince = null;
    _holding = false;
    final now = _now();
    final held = List.of(_held);
    _held.clear();
    _heldMs = 0;
    for (final audio in held) {
      _release(audio, audio.pcm.length / 2 / audio.sampleRate * 1000, now);
    }
  }

  void dispose() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _held.clear();
  }

  void _release(CascadeAudio audio, double ms, int now) {
    _playEnd = math.max(_playEnd, now.toDouble()) + ms;
    _emit(audio);
  }

  void _check() {
    if (!_holding || _held.isEmpty) return;
    final now = _now();
    final buffered = _heldMs + math.max(0, _playEnd - now);
    final finished = _textDone && _pending == 0 && _segmentSince == null;
    if (finished || buffered >= _need(now)) flush();
  }

  /// Audio that must be buffered before playing on, so that the rest arrives before it is due.
  double _need(int now) {
    // The slower of the pace so far and the segment in progress: a slowdown shows at once.
    final known = rho ?? prior, current = _currentRho(now);
    if (known == null && current == null) return maxBufferMs;
    final pace = math.max(known ?? 0, current ?? 0);
    final scale = _doneEstimate > 0 ? _doneAudioMs / _doneEstimate : 1.0;
    final remaining = math.max(0, _queuedEstimate * scale - _audioMs);
    // Starting with B buffered and R still to make at pace p, playback keeps up when B >= R(p-1).
    final deficit = math.max(0, remaining * (pace - 1)) * 1.1;
    // Clauses land whole: the next one takes p times its own length to appear.
    final clause = math.max(0, pace - 0.5) * 2500;
    return math.min(maxBufferMs, deficit + clause);
  }

  double? _currentRho(int now) {
    final since = _segmentSince;
    if (since == null || _segmentAudioMs <= 0) return null;
    final measured = (now - since) / _segmentAudioMs;
    // The first segment of a call may include loading the model; do not let that set the pace.
    return rho == null && prior == null ? math.min(measured, 1.6) : measured;
  }
}
