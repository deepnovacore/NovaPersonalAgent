import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:nova_audio/nova_audio.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

/// Native audio that records what a clip does and lets a test end it.
class SpeechAudio implements AudioPort {
  final controller = StreamController<Map<String, Object?>>.broadcast(
    sync: true,
  );
  int starts = 0, stops = 0, enqueued = 0, terminals = 0, clears = 0;
  bool? lastCapture;
  int? generation;
  String? utterance;
  int? epoch;
  int bytes = 0;

  /// Holds the release of the audio until a test completes it.
  Completer<void>? stopGate;
  @override
  Stream<Map<String, Object?>> get events => controller.stream;
  @override
  Future<Map<String, Object?>> capabilities() async => {'relay': true};
  @override
  Future<void> startRelay({
    required int generation,
    required bool capture,
    required double threshold,
    bool recordingCompatible = false,
    bool echoCancellation = true,
  }) async {
    starts++;
    lastCapture = capture;
    this.generation = generation;
  }

  @override
  Future<void> enqueue(Uint8List frame) async {
    final length = ByteData.sublistView(frame).getUint16(4);
    final header = jsonDecode(utf8.decode(frame.sublist(6, 6 + length))) as Map;
    utterance = header['utterance_id'] as String;
    epoch = header['generation_epoch'] as int;
    bytes += frame.length - 6 - length;
    enqueued++;
  }

  @override
  Future<void> terminal(String u, int e) async => terminals++;
  @override
  Future<void> clear(String u, int e) async => clears++;
  @override
  Future<void> mute(bool v) async {}
  @override
  Future<void> setSpeaker(bool v) async {}
  @override
  Future<void> stop() async {
    stops++;
    await stopGate?.future;
  }

  @override
  Future<void> disconnect() async => stops++;

  void control(String type) => controller.add({
    'kind': 'control',
    'generation': generation,
    'control': {
      'type': type,
      'utterance_id': utterance,
      'generation_epoch': epoch,
    },
  });
}

/// A speech service that returns the given chunks, or waits until cancelled.
class FakeTts implements CascadeTts {
  FakeTts({this.chunks = const [], this.hang = false, this.error, this.onCall});
  final List<CascadeAudio> chunks;
  final bool hang;
  final Object? error;
  final void Function(String text)? onCall;
  int calls = 0;
  bool cancelled = false;
  @override
  Stream<CascadeAudio> synthesize(
    String text,
    CascadeCancellation cancel,
  ) async* {
    calls++;
    onCall?.call(text);
    final gate = Completer<void>();
    cancel.onCancel(() {
      cancelled = true;
      if (!gate.isCompleted) gate.complete();
    });
    if (error != null) throw error!;
    if (hang) {
      await gate.future;
      cancel.check();
    }
    for (final chunk in chunks) {
      cancel.check();
      yield chunk;
    }
  }
}

CascadeAudio pcm(int bytes, {int rate = 24000}) =>
    CascadeAudio(Uint8List(bytes), sampleRate: rate);

/// A configuration the speech factory accepts offline.
VoiceConfiguration speakable({
  String endpoint = 'https://tts.example.com/v1/audio/speech',
  String voice = 'alloy',
  String key = 'tts-key',
}) {
  const base = VoiceConfiguration();
  return base.copyWith(
    ttsProvider: SpeechProvider.openaiCompatible,
    tts: VoiceServiceConfiguration(
      endpoint: endpoint,
      model: 'tts-1',
      voice: voice,
      key: key,
    ),
  );
}
