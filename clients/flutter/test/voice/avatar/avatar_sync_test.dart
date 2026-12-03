import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/avatar/avatar_contract.dart';
import 'package:nova_mobile/voice/avatar/avatar_sync.dart';

class Relay implements AvatarRelay {
  final sent = <AvatarAudioChunk>[];
  final interrupts = <int>[];
  final enabled = <bool>[];
  @override
  Stream<AvatarRelayEvent> get events => const Stream.empty();
  @override
  Future<void> connect() async {}
  @override
  Future<void> close() async {}
  @override
  void sendAudio(AvatarAudioChunk chunk) => sent.add(chunk);
  @override
  void interrupt(int newEpoch) => interrupts.add(newEpoch);
  @override
  void setAvatarEnabled(bool value) => enabled.add(value);
}

AvatarAudioChunk audio([int epoch = 0, int offset = 0]) => AvatarAudioChunk(
  epoch: epoch,
  offsetMs: offset,
  sampleRate: 24000,
  pcm: Uint8List(4800),
);
AvatarFrame frame([int epoch = 0, int time = 0]) => AvatarFrame(
  epoch: epoch,
  tMs: time,
  width: 2,
  height: 2,
  jpeg: Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]),
);

void main() {
  late Relay relay;
  late AvatarSyncEngine engine;
  late List<AvatarAudioChunk> played;
  late List<String> texts;
  late List<AvatarFrame?> frames;
  late List<AvatarCallPhase> phases;
  var now = 0;
  setUp(() {
    now = 0;
    relay = Relay();
    played = [];
    texts = [];
    frames = [];
    phases = [];
    engine = AvatarSyncEngine(
      relay: relay,
      clock: () => now,
      onAudio: played.add,
      onTranscript: (id, text) => texts.add('$id:$text'),
      onFrame: frames.add,
      onPhase: phases.add,
    );
  });

  test(
    'interrupt invalidates the displayed epoch before new frames arrive',
    () {
      engine.addFrame(frame());
      expect(frames.last, isNotNull);
      engine.interrupt();
      expect(frames.last, isNull);
      engine.addFrame(frame(0, 40));
      expect(frames.last, isNull);
      engine.addFrame(frame(1));
      expect(frames.last?.epoch, 1);
    },
  );

  test('holds audio/text until matching frame, adapts initial delay', () {
    expect(engine.delayMs, 700);
    engine.addAudio(audio(), turnId: 'a', text: 'hello');
    expect(played, isEmpty);
    expect(texts, isEmpty);
    expect(relay.sent, hasLength(1));
    now = 400;
    engine.addFrame(frame());
    expect(played, hasLength(1));
    expect(texts, ['a:hello']);
    expect(engine.delayMs, 400);
    expect(frames.last?.tMs, 0);
  });

  test('timeout at hard cap twice consecutively switches to voice only', () {
    engine.addAudio(audio());
    now = 1199;
    engine.tick();
    expect(played, isEmpty);
    now = 1200;
    engine.tick();
    expect(played, hasLength(1));
    engine.addAudio(audio(0, 100));
    now = 2400;
    engine.tick();
    expect(phases.last, AvatarCallPhase.voiceOnly);
    expect(relay.enabled.last, false);
    engine.addAudio(audio(0, 200));
    expect(played, hasLength(3));
    expect(relay.sent, hasLength(2));
  });

  test(
    'native first frame waits past 4.5s and later frames follow actual playback',
    () {
      engine = AvatarSyncEngine(
        relay: relay,
        clock: () => now,
        onAudio: played.add,
        onFrame: frames.add,
        onPhase: phases.add,
        nativePlayback: true,
      );
      engine.addAudio(audio());
      engine.addAudio(audio(0, 100));
      now = 4550;
      engine.tick();
      expect(played, isEmpty);
      expect(engine.avatarEnabled, isTrue);
      engine.addFrame(frame());
      expect(played.map((chunk) => chunk.offsetMs), [0]);
      expect(frames.single?.tMs, 0);
      engine.addFrame(frame(0, 40));
      engine.addFrame(frame(0, 100));
      expect(played.map((chunk) => chunk.offsetMs), [0, 100]);
      expect(frames.single?.tMs, 0);
      engine.reportPlayback(40);
      expect(frames.last?.tMs, 40);
      engine.reportPlayback(100);
      expect(frames.last?.tMs, 100);
    },
  );

  test('native late turn releases audio and the next epoch still renders', () {
    final discarded = <AvatarFrame>[];
    engine = AvatarSyncEngine(
      relay: relay,
      clock: () => now,
      onAudio: played.add,
      onFrame: frames.add,
      onPhase: phases.add,
      nativePlayback: true,
      onDiscardedFrame: discarded.add,
    );
    engine.addAudio(audio());
    engine.addAudio(audio(0, 100));
    now = 6999;
    engine.tick();
    expect(played, isEmpty);
    now = 7000;
    engine.tick();
    expect(played.map((chunk) => chunk.offsetMs), [0, 100]);
    expect(engine.avatarEnabled, isTrue);
    engine.reportPlayback(200);
    final late = frame();
    engine.addFrame(late);
    expect(discarded, [late]);
    engine.interrupt();
    engine.addFrame(frame(0, 200));
    expect(frames.last, isNull);
    engine.addAudio(audio(1));
    now = 11550;
    engine.addFrame(frame(1));
    expect(played.last.epoch, 1);
    expect(frames.last?.epoch, 1);
  });

  test('a matching frame resets consecutive cap hits', () {
    engine.addAudio(audio());
    now = 1200;
    engine.tick();
    engine.addAudio(audio(0, 100));
    engine.addFrame(frame(0, 100));
    engine.addAudio(audio(0, 200));
    now = 2400;
    engine.tick();
    expect(played, hasLength(3));
    expect(phases, isNot(contains(AvatarCallPhase.voiceOnly)));
  });

  test('avatar off flushes and passes through without relay or buffering', () {
    engine.addAudio(audio(), turnId: 'a', text: 'first');
    engine.setAvatarEnabled(false);
    engine.addAudio(audio(0, 100), turnId: 'a', text: 'second');
    expect(played, hasLength(2));
    expect(texts, ['a:first']);
    now = 100;
    engine.tick();
    expect(texts, ['a:first', 'a:second']);
    expect(relay.sent, hasLength(1));
    expect(engine.delayMs, 0);
    expect(frames.last, isNull);
  });

  test('interrupt clears queues and invalidates unfinished frame work', () {
    engine.addAudio(audio(), turnId: 'a', text: 'yes');
    engine.addFrame(frame());
    engine.addAudio(audio(0, 100), turnId: 'a', text: 'not spoken');
    expect(engine.interrupt(), {'a': 3});
    expect(engine.epoch, 1);
    expect(relay.interrupts, [1]);
    engine.addFrame(frame());
    engine.addAudio(audio());
    now = 5000;
    engine.tick();
    expect(played, hasLength(1));
    expect(texts, ['a:yes']);
    expect(frames.last, isNull);
    expect(frames.whereType<AvatarFrame>().single.epoch, 0);
    engine.addAudio(audio(1));
    engine.addFrame(frame(1));
    expect(played, hasLength(2));
  });

  test(
    'audio callback interrupt cannot release old transcript or more audio',
    () {
      engine = AvatarSyncEngine(
        relay: relay,
        clock: () => now,
        onAudio: (chunk) {
          played.add(chunk);
          engine.interrupt();
        },
        onTranscript: (id, text) => texts.add(text),
      );
      engine.addAudio(audio(), text: 'stale');
      engine.addAudio(audio(0, 100), text: 'also stale');
      engine.addFrame(frame());
      expect(played, hasLength(1));
      expect(texts, isEmpty);
      now = 2000;
      engine.tick();
      expect(played, hasLength(1));
    },
  );

  test('newest due frame only; future frames wait and late frames drop', () {
    engine.addAudio(audio());
    engine.addFrame(frame());
    engine.addFrame(frame(0, 50));
    engine.addFrame(frame(0, 40));
    engine.addFrame(frame(0, 121));
    expect(frames.last?.tMs, 0);
    now = 50;
    engine.tick();
    expect(frames.last?.tMs, 50);
    now = 1000;
    engine.tick();
    engine.addFrame(frame(0, 0));
    expect(frames.last?.tMs, 50);
    expect(engine.playheadMs, 100); // silence does not advance audio time
  });

  test(
    'playhead resumes at next audio offset rather than counting silence',
    () {
      engine.addAudio(audio());
      engine.addFrame(frame());
      now = 1000;
      engine.tick();
      expect(engine.playheadMs, 100);
      engine.addAudio(audio(0, 100));
      engine.addFrame(frame(0, 100));
      now = 1050;
      engine.tick();
      expect(engine.playheadMs, 150);
    },
  );

  test('bad chunk and frame rejected before touching relay', () {
    expect(
      () => engine.addAudio(
        AvatarAudioChunk(
          epoch: 0,
          offsetMs: 0,
          sampleRate: 0,
          pcm: Uint8List(2),
        ),
      ),
      throwsFormatException,
    );
    expect(
      () => engine.addAudio(
        AvatarAudioChunk(
          epoch: 0,
          offsetMs: 0,
          sampleRate: 24000,
          pcm: Uint8List(3),
        ),
      ),
      throwsFormatException,
    );
    expect(
      () => engine.addFrame(
        AvatarFrame(epoch: 0, tMs: -1, width: 1, height: 1, jpeg: Uint8List(1)),
      ),
      throwsFormatException,
    );
    expect(relay.sent, isEmpty);
  });
  test(
    'future frames are bounded, thinned rather than dropped from the front',
    () {
      engine.addAudio(audio());
      engine.addFrame(frame());
      // More frames than the buffer holds, all ahead of the playhead.
      for (var t = 100; t < 100 + AvatarSyncEngine.maxFrames + 300; t++) {
        engine.addFrame(frame(0, t));
      }
      expect(
        engine.bufferedFrames,
        lessThanOrEqualTo(AvatarSyncEngine.maxFrames),
      );
      expect(
        engine.bufferedFrames,
        greaterThan(AvatarSyncEngine.maxFrames ~/ 3),
      );
      expect(frames.last?.tMs, 0);
      // The frames due next are still there: the picture keeps following the
      // playhead instead of freezing until the playhead catches up with a gap.
      engine.addAudio(audio(0, 100));
      now = 200;
      engine.tick();
      expect(frames.last?.tMs, closeTo(200, 3));
    },
  );

  test('exact late boundary accepted; older than 120ms rejected', () {
    engine.addAudio(audio());
    engine.addAudio(audio(0, 100));
    engine.addAudio(audio(0, 200));
    engine.addFrame(frame(0, 300));
    now = 200;
    engine.tick();
    expect(engine.playheadMs, 200);
    engine.addFrame(frame(0, 79));
    expect(frames, isEmpty);
    engine.addFrame(frame(0, 80));
    expect(frames.last?.tMs, 80);
  });

  test('only matching current epoch frames release FIFO audio', () {
    engine.addAudio(audio());
    engine.addAudio(audio(0, 100));
    engine.addFrame(frame(1, 200));
    expect(played, isEmpty);
    now = 1100;
    engine.addFrame(frame(0, 100));
    expect(played.map((c) => c.offsetMs), [0, 100]);
    expect(engine.delayMs, 1100);
  });

  test('close cancels deadlines and ignores future arrivals', () {
    engine.addAudio(audio(), text: 'held');
    engine.close();
    engine.close();
    now = 5000;
    engine.tick();
    engine.addFrame(frame());
    engine.addAudio(audio());
    engine.setAvatarEnabled(false);
    expect(played, isEmpty);
    expect(texts, isEmpty);
    expect(relay.sent, hasLength(1));
    expect(relay.enabled, isEmpty);
  });

  test(
    'interrupt in transcript callback cannot release remaining old chunks',
    () {
      engine = AvatarSyncEngine(
        relay: relay,
        clock: () => now,
        onAudio: played.add,
        onTranscript: (id, text) {
          texts.add(text);
          engine.interrupt();
        },
      );
      engine.addAudio(audio(), text: 'first');
      engine.addAudio(audio(0, 100), text: 'second');
      engine.addFrame(frame(0, 100));
      expect(played, hasLength(1));
      expect(texts, ['first']);
      now = 2000;
      engine.tick();
      expect(played, hasLength(1));
    },
  );
  test('disabling after silence advances playhead before flushing', () {
    engine.addAudio(audio());
    engine.addFrame(frame());
    engine.addAudio(audio(0, 100));
    now = 1000;
    engine.setAvatarEnabled(false);
    now = 1050;
    engine.tick();
    expect(engine.playheadMs, 150);
  });

  test(
    'frame arrival cannot enqueue after a timeout callback closes engine',
    () {
      engine = AvatarSyncEngine(
        relay: relay,
        clock: () => now,
        onAudio: (chunk) => engine.close(),
      );
      engine.addAudio(audio());
      now = 1200;
      engine.addFrame(frame());
      expect(engine.bufferedFrames, 0);
    },
  );
  AvatarAudioChunk second(int offset, [int epoch = 0]) => AvatarAudioChunk(
    epoch: epoch,
    offsetMs: offset,
    sampleRate: 24000,
    pcm: Uint8List(48000),
  );

  void burst({bool video = true}) {
    if (!video) engine.setAvatarEnabled(false);
    for (var i = 0; i < 3; i++) {
      engine.addAudio(second(i * 1000), turnId: 'burst', text: '$i');
    }
    if (video) engine.addFrame(frame(0, 2000));
  }

  for (final video in [true, false]) {
    test('burst transcript follows playhead (video=$video)', () {
      burst(video: video);
      expect(played, hasLength(3));
      expect(texts, ['burst:0']);
      now = 999;
      engine.tick();
      expect(texts, ['burst:0']);
      now = 1000;
      engine.tick();
      engine.tick();
      expect(texts, ['burst:0', 'burst:1']);
      now = 2000;
      engine.tick();
      expect(texts, ['burst:0', 'burst:1', 'burst:2']);
    });

    test('interrupt counts only emitted burst text (video=$video)', () {
      burst(video: video);
      now = 500;
      engine.tick();
      expect(engine.interrupt(), {'burst': 1});
      now = 5000;
      engine.tick();
      expect(texts, ['burst:0']);
      engine.addAudio(second(0, 1), turnId: 'fresh', text: 'new');
      if (video) engine.addFrame(frame(1));
      expect(texts, ['burst:0', 'fresh:new']);
    });
  }

  test('close cancels released but not-yet-emitted transcript', () {
    burst();
    engine.close();
    now = 3000;
    engine.tick();
    expect(texts, ['burst:0']);
  });
  test('appendText joins held chunk text before release', () {
    engine.addAudio(second(0), turnId: 'a', text: 'start');
    engine.appendText('a', ' tail');
    expect(texts, isEmpty);
    engine.addFrame(frame());
    expect(texts, ['a:start tail']);
    expect(engine.interrupt(), {'a': 10});
  });

  test('appendText joins latest released chunk until its playhead is due', () {
    burst();
    engine.appendText('burst', 'tail');
    expect(texts, ['burst:0']);
    now = 2000;
    engine.tick();
    expect(texts, ['burst:0', 'burst:1', 'burst:2tail']);
  });

  test('appendText emits ordered deltas immediately after chunk emitted', () {
    engine.addAudio(second(0), turnId: 'a', text: 'start');
    engine.addFrame(frame());
    engine.appendText('a', ' one');
    engine.appendText('a', ' two');
    expect(texts, ['a:start', 'a: one', 'a: two']);
    expect(engine.interrupt(), {'a': 13});
  });

  test('appendText without audio emits immediately and is counted', () {
    engine.appendText('text-only', 'hello');
    expect(texts, ['text-only:hello']);
    expect(engine.interrupt(), {'text-only': 5});
    engine.appendText('text-only', 'stale');
    expect(texts, ['text-only:hello']);
  });

  test('appendText ignores closed engine', () {
    burst();
    engine.close();
    engine.appendText('burst', 'stale');
    engine.appendText('never-seen', 'stale');
    now = 4000;
    engine.tick();
    expect(texts, ['burst:0']);
  });

  test('interrupt rejects trailing text for held and released turns', () {
    engine.addAudio(second(0), turnId: 'held', text: 'held');
    engine.interrupt();
    engine.appendText('held', 'stale');
    engine.addAudio(second(0, 1), turnId: 'released', text: 'now');
    engine.addFrame(frame(1));
    engine.interrupt();
    engine.appendText('released', 'stale');
    engine.appendText('held', 'still stale');
    engine.appendText('fresh-text-only', 'fresh');
    expect(texts, ['released:now', 'fresh-text-only:fresh']);
  });
  test('audio callback disabling avatar preserves transcript order', () {
    engine = AvatarSyncEngine(
      relay: relay,
      clock: () => now,
      onAudio: (chunk) {
        played.add(chunk);
        if (chunk.offsetMs == 0) engine.setAvatarEnabled(false);
      },
      onTranscript: (id, text) => texts.add(text),
    );
    engine.addAudio(second(0), text: 'first');
    engine.addAudio(second(1000), text: 'second');
    engine.addFrame(frame(0, 1000));
    expect(played, hasLength(2));
    expect(texts, ['first']);
    now = 1000;
    engine.tick();
    expect(texts, ['first', 'second']);
  });
}
