import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/avatar/avatar_contract.dart';
import 'package:nova_mobile/voice/avatar/avatar_sync.dart';
import 'package:nova_mobile/voice/avatar/avatar_wire.dart';

class Relay implements AvatarRelay, ContinuousAvatarRelay {
  final acks = <int>[];
  @override
  Stream<AvatarRelayEvent> get events => const Stream.empty();
  @override
  Future<void> connect() async {}
  @override
  Future<void> close() async {}
  @override
  void sendAudio(AvatarAudioChunk chunk) {}
  @override
  void interrupt(int epoch) {}
  @override
  void setAvatarEnabled(bool enabled) {}
  @override
  void sendMicrophone(Uint8List pcm) {}
  @override
  void sendCamera(Uint8List jpeg, int width, int height) {}
  @override
  void setCameraEnabled(bool enabled) {}
  @override
  void played(int epoch, int sequence) => acks.add(sequence);
}

AvatarFrame frame(
  int media, {
  int t = 0,
  String mode = 'listening',
  int epoch = 0,
}) => AvatarFrame(
  epoch: epoch,
  tMs: t,
  mediaMs: media,
  mode: mode,
  sequence: media ~/ 40,
  width: 2,
  height: 2,
  jpeg: Uint8List.fromList([1]),
);
void main() {
  test('continuous frame round trip preserves media clock and mode', () {
    final result =
        AvatarWire.decodeEvent(AvatarWire.encodeFrame(frame(400)))
            as AvatarRelayFrame;
    expect(result.frame.mediaMs, 400);
    expect(result.frame.mode, 'listening');
    expect(result.frame.sequence, 10);
  });
  test('idle advances without audio and reports displayed sequences', () {
    var now = 0;
    final relay = Relay();
    final shown = <AvatarFrame?>[];
    final engine = AvatarSyncEngine(
      relay: relay,
      clock: () => now,
      onAudio: (_) {},
      onFrame: shown.add,
    );
    engine.setContinuous(true);
    engine.addFrame(frame(0));
    engine.addFrame(frame(40));
    engine.addFrame(frame(80));
    expect(shown.whereType<AvatarFrame>().map((f) => f.mediaMs), [0]);
    now = 40;
    engine.tick();
    now = 80;
    engine.tick();
    expect(shown.whereType<AvatarFrame>().map((f) => f.mediaMs), [0, 40, 80]);
    expect(engine.playheadMs, 0);
    expect(relay.acks, [0, 1, 2]);
  });
  test('idle cannot release speech, speaking mapping releases when due', () {
    var now = 0;
    final played = <AvatarAudioChunk>[];
    final relay = Relay();
    final engine = AvatarSyncEngine(
      relay: relay,
      clock: () => now,
      onAudio: played.add,
    );
    engine.setContinuous(true);
    engine.addFrame(frame(0));
    engine.addAudio(
      AvatarAudioChunk(
        epoch: 0,
        offsetMs: 0,
        sampleRate: 24000,
        pcm: Uint8List(19200),
      ),
    );
    engine.addFrame(frame(400, mode: 'speaking'));
    expect(played, isEmpty);
    now = 400;
    engine.tick();
    expect(played, hasLength(1));
    now = 600;
    engine.tick();
    expect(engine.playheadMs, 200);
    engine.interrupt();
    engine.addFrame(frame(640, epoch: 0));
    expect(engine.bufferedFrames, 0);
  });
  test(
    'continuous buffer is bounded and old media cannot replace shown frame',
    () {
      var now = 0;
      final shown = <AvatarFrame?>[];
      final engine = AvatarSyncEngine(
        relay: Relay(),
        clock: () => now,
        onAudio: (_) {},
        onFrame: shown.add,
      );
      engine.setContinuous(true);
      engine.addFrame(frame(0));
      for (var i = 1; i <= 150; i++) {
        engine.addFrame(frame(i * 40));
      }
      expect(engine.bufferedFrames, 100);
      now = 80;
      engine.tick();
      engine.addFrame(frame(40));
      expect(shown.last?.mediaMs, 80);
      expect(engine.droppedFrames, greaterThan(0));
    },
  );
  test('missing frames flush held speech into voice fallback', () {
    var now = 0;
    final phases = <AvatarCallPhase>[];
    final played = <AvatarAudioChunk>[];
    final engine = AvatarSyncEngine(
      relay: Relay(),
      clock: () => now,
      onAudio: played.add,
      onPhase: phases.add,
    );
    engine.setContinuous(true);
    engine.addAudio(
      AvatarAudioChunk(
        epoch: 0,
        offsetMs: 0,
        sampleRate: 24000,
        pcm: Uint8List(19200),
      ),
    );
    now = 1200;
    engine.tick();
    expect(phases, [AvatarCallPhase.voiceOnly]);
    expect(played, hasLength(1));
    expect(engine.avatarEnabled, isFalse);
  });
  test('healthy idle without speaking mapping cannot hold speech forever', () {
    var now = 0;
    final phases = <AvatarCallPhase>[];
    final engine = AvatarSyncEngine(
      relay: Relay(),
      clock: () => now,
      onAudio: (_) {},
      onPhase: phases.add,
    );
    engine.setContinuous(true);
    engine.addFrame(frame(0));
    engine.addAudio(
      AvatarAudioChunk(
        epoch: 0,
        offsetMs: 0,
        sampleRate: 24000,
        pcm: Uint8List(19200),
      ),
    );
    for (var t = 40; t <= 1240; t += 40) {
      now = t;
      engine.addFrame(frame(t));
    }
    expect(phases, contains(AvatarCallPhase.voiceOnly));
  });
}
