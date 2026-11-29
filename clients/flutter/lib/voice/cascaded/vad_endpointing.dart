import 'dart:math';
import 'dart:typed_data';

import 'ports.dart';
import 'silence_endpointing.dart';

/// A voice activity model judging 32 ms windows (512 samples at 16 kHz), such as Silero VAD.
abstract interface class VoiceActivity {
  /// Whether a voice is being heard as of [window]; the model applies its own minimum speech
  /// and silence durations.
  bool accept(Float32List window);
  void reset();
  void dispose();
}

/// Endpointing by a voice activity model instead of loudness: a cough, a door or a hum is not a
/// voice, so it neither starts a turn nor interrupts a reply. Same events as
/// [SilenceEndpointing]; until [detector] is ready (loading takes a moment) that one stands in.
class VadEndpointing implements Endpointing {
  VadEndpointing(
    Future<VoiceActivity> detector, {
    this.preRollMs = 480,
    this.maxUtteranceMs = 30000,
    SilenceEndpointing? fallback,
  }) : _fallback = fallback ?? SilenceEndpointing() {
    detector.then(
      (value) => _disposed ? value.dispose() : _ready = value,
      onError: (Object _) {},
    );
  }

  /// Audio kept from before the model said "voice": it decides some 200 ms into a word.
  final int preRollMs;
  final int maxUtteranceMs;
  final SilenceEndpointing _fallback;
  VoiceActivity? _ready, _detector;
  bool _disposed = false;

  Uint8List _partial = Uint8List(0);
  final _pre = <Uint8List>[], _candidate = <Uint8List>[];
  int _elapsed = 0;
  bool _active = false;

  @override
  bool strict = false;

  @override
  bool get speaking =>
      _detector == null ? _fallback.speaking : _active || _candidate.isNotEmpty;

  @override
  List<EndpointEvent> feed(Uint8List pcm) {
    if (pcm.length.isOdd || pcm.length > 64000) {
      throw const CascadeFailure('invalid_input_audio');
    }
    // Switch to the model between utterances only.
    if (_detector == null && _ready != null && !_fallback.speaking) {
      _detector = _ready;
      _fallback.reset();
    }
    final detector = _detector;
    if (detector == null) {
      _fallback.strict = strict;
      return _fallback.feed(pcm);
    }
    final all = Uint8List.fromList([..._partial, ...pcm]);
    final events = <EndpointEvent>[];
    var offset = 0;
    while (offset + 1024 <= all.length) {
      final window = Uint8List.fromList(all.sublist(offset, offset + 1024));
      offset += 1024;
      final voice = detector.accept(_float(window));
      if (!_active) {
        if (!voice) {
          _keep([..._candidate, window]);
          _candidate.clear();
          continue;
        }
        _candidate.add(window);
        // Interrupting takes a longer voice than starting a turn.
        final needMs = strict ? SilenceEndpointing.bargeInMs - 160 : 0;
        if (_candidate.length * 32 < max(32, needMs)) continue;
        _active = true;
        _elapsed = 0;
        events.add(EndpointEvent('start', _join([..._pre, ..._candidate])));
        _pre.clear();
        _candidate.clear();
        continue;
      }
      _elapsed += 32;
      if (voice) {
        events.add(EndpointEvent('audio', window));
      }
      // The model reports silence only after its minimum silence: the turn ends here.
      if (!voice || _elapsed >= maxUtteranceMs) {
        events.add(const EndpointEvent('end'));
        _active = false;
        _elapsed = 0;
        if (!voice) _keep([window]);
      }
    }
    _partial = Uint8List.fromList(all.sublist(offset));
    return events;
  }

  void _keep(List<Uint8List> windows) {
    _pre.addAll(windows);
    final keep = preRollMs ~/ 32;
    if (_pre.length > keep) _pre.removeRange(0, _pre.length - keep);
  }

  static Uint8List _join(List<Uint8List> windows) {
    final out = BytesBuilder(copy: false);
    for (final w in windows) {
      out.add(w);
    }
    return out.takeBytes();
  }

  static Float32List _float(Uint8List window) {
    final data = ByteData.sublistView(window);
    final out = Float32List(window.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = data.getInt16(i * 2, Endian.little) / 32768;
    }
    return out;
  }

  @override
  void reset() {
    _fallback.reset();
    _partial = Uint8List(0);
    _pre.clear();
    _candidate.clear();
    _elapsed = 0;
    _active = false;
    _detector?.reset();
  }

  @override
  void dispose() {
    _disposed = true;
    (_detector ?? _ready)?.dispose();
    _detector = _ready = null;
  }
}
