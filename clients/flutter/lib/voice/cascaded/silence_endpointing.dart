import 'dart:math';
import 'dart:typed_data';
import 'ports.dart';

class EndpointEvent {
  const EndpointEvent(this.kind, [this.pcm, this.voiced = 0]);
  final String kind;
  final Uint8List? pcm;

  /// Bytes of [pcm] judged to be voice: not the pre-roll before a turn, nor the quiet inside
  /// or after it. What an interruption is measured by.
  final int voiced;
}

/// Splits a call's 16 kHz microphone stream into utterances: `start` (with the audio just before
/// it), `audio` and `end` events.
abstract interface class Endpointing {
  List<EndpointEvent> feed(Uint8List pcm);

  /// Whether an utterance is in progress or may be starting.
  bool get speaking;

  /// Set while the assistant is audible: an utterance must then be long enough to interrupt.
  bool strict = false;
  void reset();
  void dispose();
}

/// Fixed 32 ms windows make decisions independent of microphone chunk sizes.
/// Energy endpointing is deliberately not advertised as semantic VAD.
class SilenceEndpointing implements Endpointing {
  SilenceEndpointing({
    this.preRollMs = 192,
    // Long enough to skip a tap or a click, short enough for a quick 「停」.
    this.minSpeechMs = 192,
    this.silenceEndMs = 640,
    this.speechPadMs = 96,
    this.maxUtteranceMs = 30000,
  }) {
    if (preRollMs < 0 ||
        preRollMs > 2000 ||
        minSpeechMs < 1 ||
        minSpeechMs > 10000 ||
        silenceEndMs < 1 ||
        silenceEndMs > 10000 ||
        speechPadMs < 0 ||
        speechPadMs > 2000 ||
        maxUtteranceMs < minSpeechMs ||
        maxUtteranceMs > 60000) {
      throw const CascadeFailure('invalid_endpointing');
    }
  }
  final int preRollMs, minSpeechMs, silenceEndMs, speechPadMs, maxUtteranceMs;

  /// Speech needed to start a turn while the assistant is talking: a click or a breath is
  /// shorter, a quick 「停」 is not. Whether it then interrupts is decided above (by its length
  /// or its words), counting this part too.
  static const bargeInMs = 256;

  /// Set while the assistant is audible; speech must then last [bargeInMs] to start.
  @override
  bool strict = false;
  Uint8List _partial = Uint8List(0), _pre = Uint8List(0);
  final List<int> _candidate = [], _tail = [];
  int _elapsed = 0;
  bool _active = false;
  @override
  bool get speaking => _active || _candidate.isNotEmpty;
  @override
  List<EndpointEvent> feed(Uint8List pcm) {
    if (pcm.length.isOdd || pcm.length > 64000) {
      throw const CascadeFailure('invalid_input_audio');
    }
    final all = Uint8List.fromList([..._partial, ...pcm]);
    final events = <EndpointEvent>[];
    var offset = 0;
    while (offset + 1024 <= all.length) {
      final window = Uint8List.sublistView(all, offset, offset + 1024);
      offset += 1024;
      final data = ByteData.sublistView(window);
      var squares = 0.0;
      for (var i = 0; i < 1024; i += 2) {
        final s = data.getInt16(i, Endian.little);
        squares += s * s;
      }
      final rms = sqrt(squares / 512) / 32768;
      if (!_active) {
        if (rms < (_candidate.isEmpty ? .035 : .020)) {
          _addPre([..._candidate, ...window]);
          _candidate.clear();
          _elapsed = 0;
          continue;
        }
        _candidate.addAll(window);
        _elapsed += 32;
        if (_elapsed < (strict ? max(minSpeechMs, bargeInMs) : minSpeechMs)) {
          continue;
        }
        _active = true;
        events.add(
          EndpointEvent(
            'start',
            Uint8List.fromList([..._pre, ..._candidate]),
            _candidate.length,
          ),
        );
        _pre = Uint8List(0);
        _candidate.clear();
      } else {
        _elapsed += 32;
        if (rms >= .020) {
          events.add(
            EndpointEvent(
              'audio',
              Uint8List.fromList([..._tail, ...window]),
              window.length,
            ),
          );
          _tail.clear();
        } else {
          _tail.addAll(window);
        }
      }
      if (_elapsed >= maxUtteranceMs || _tail.length >= silenceEndMs * 32) {
        final pad = min(_tail.length, speechPadMs * 32);
        if (pad > 0) {
          events.add(
            EndpointEvent(
              'audio',
              Uint8List.fromList(_tail.take(pad).toList()),
            ),
          );
        }
        _addPre(_tail.skip(pad).toList());
        events.add(const EndpointEvent('end'));
        _tail.clear();
        _elapsed = 0;
        _active = false;
      }
    }
    _partial = Uint8List.fromList(all.sublist(offset));
    return events;
  }

  void _addPre(List<int> bytes) {
    final all = [..._pre, ...bytes];
    _pre = Uint8List.fromList(all.sublist(max(0, all.length - preRollMs * 32)));
  }

  @override
  void dispose() {}

  @override
  void reset() {
    _partial = Uint8List(0);
    _pre = Uint8List(0);
    _candidate.clear();
    _tail.clear();
    _elapsed = 0;
    _active = false;
  }
}
