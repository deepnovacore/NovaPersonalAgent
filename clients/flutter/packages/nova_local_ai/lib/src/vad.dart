import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Silero VAD (the k2-fsa export bundled in assets/vad, MIT), run by sherpa-onnx on the calling
/// isolate. One 32 ms window costs well under a millisecond, so a call's microphone stream can
/// be judged as it arrives.
///
/// Unlike an energy threshold it tells a voice from a cough, a door or the hum of a room, so a
/// noise neither starts a turn nor cuts a reply off.
class SileroVad {
  SileroVad._(this._vad);

  /// 16 kHz mono; [accept] takes [windowSamples] at a time.
  static const sampleRate = 16000, windowSamples = 512;

  static const _asset = 'packages/nova_local_ai/assets/vad/silero_vad.onnx';
  static Future<String>? _model;

  /// [minSpeech] of voice opens a segment and [minSilence] of quiet closes it.
  static Future<SileroVad> open({
    double threshold = 0.5,
    Duration minSpeech = const Duration(milliseconds: 160),
    Duration minSilence = const Duration(milliseconds: 640),
  }) async {
    final pending = _model ??= _extract();
    final String model;
    try {
      model = await pending;
    } catch (_) {
      // A failed copy (a passing I/O error) is tried again on the next call.
      if (identical(_model, pending)) _model = null;
      rethrow;
    }
    sherpa.initBindings();
    return SileroVad._(
      sherpa.VoiceActivityDetector(
        config: sherpa.VadModelConfig(
          sileroVad: sherpa.SileroVadModelConfig(
            model: model,
            threshold: threshold,
            minSpeechDuration: minSpeech.inMilliseconds / 1000,
            minSilenceDuration: minSilence.inMilliseconds / 1000,
            windowSize: windowSamples,
            // Segments are dropped as they close; this only bounds one that never does.
            maxSpeechDuration: 60,
          ),
          sampleRate: sampleRate,
          numThreads: 1,
          debug: false,
        ),
        bufferSizeInSeconds: 70,
      ),
    );
  }

  /// The model is an asset; sherpa-onnx reads a file. Copied once per install.
  static Future<String> _extract() async {
    final data = await rootBundle.load(_asset);
    final file = File(
      '${Directory.systemTemp.path}/nova-silero-vad-${data.lengthInBytes}.onnx',
    );
    if (!file.existsSync() || file.lengthSync() != data.lengthInBytes) {
      final temp = File('${file.path}.part');
      await temp.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      await temp.rename(file.path);
    }
    return file.path;
  }

  final sherpa.VoiceActivityDetector _vad;
  bool _freed = false;

  /// Feeds one window of samples in [-1, 1]; whether a voice is being heard now.
  bool accept(Float32List window) {
    if (_freed) return false;
    _vad.acceptWaveform(window);
    // Only the live state is used; closed segments would pile up otherwise.
    while (!_vad.isEmpty()) {
      _vad.pop();
    }
    return _vad.isDetected();
  }

  void reset() {
    if (!_freed) _vad.reset();
  }

  void free() {
    if (_freed) return;
    _freed = true;
    _vad.free();
  }
}
