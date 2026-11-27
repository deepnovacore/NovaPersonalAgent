import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/speech_player.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

import 'support/speech_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SpeechAudio audio;
  late AudioOwner owner;
  late FakeTts tts;
  late List<SpeechPlayer> players;
  VoiceConfiguration? config;

  SpeechPlayer make({
    Duration grace = const Duration(milliseconds: 30),
    int cache = 5,
  }) {
    final player = SpeechPlayer(
      audio: audio,
      owner: owner,
      readConfiguration: () async => config,
      createTts: (_) => tts,
      cacheClips: cache,
      endGrace: grace,
    );
    players.add(player);
    return player;
  }

  setUp(() {
    audio = SpeechAudio();
    owner = AudioOwner();
    tts = FakeTts(chunks: [pcm(4800)]);
    config = speakable();
    players = [];
  });
  tearDown(() {
    for (final player in players) {
      player.dispose();
    }
  });

  test(
    'a long script is synthesized in segments the adapters accept',
    () async {
      final spoken = <String>[];
      tts = FakeTts(chunks: [pcm(960)], onCall: spoken.add);
      final script = '这是一句话。' * 50 + '尾' * 100;
      final result = make().speak('m1', script);
      await pumpEventQueue();
      expect(spoken.length, greaterThan(1));
      expect(spoken.every((s) => s.length <= SpeechPlayer.maxSegment), true);
      expect(spoken.join(), script);
      expect((await result).outcome, SpeechOutcome.completed);
      final emoji = SpeechPlayer.segments('a${'😀' * 200}');
      expect(emoji.join(), 'a${'😀' * 200}');
      expect(
        emoji.every((s) => s.runes.every((r) => r < 0xD800 || r > 0xDFFF)),
        true,
      );
      expect(SpeechPlayer.segments('  '), isEmpty);
    },
  );

  test(
    'yielding audio also drops a clip queued behind the current one',
    () async {
      audio.stopGate = Completer<void>();
      final player = make(grace: const Duration(seconds: 30));
      final first = player.speak('a', 'hello');
      await pumpEventQueue();
      final second = player.speak('b', 'hello');
      final yielded = SpeechPlayer.yieldAudio();
      audio.stopGate!.complete();
      await yielded;
      expect((await first).outcome, SpeechOutcome.stopped);
      expect((await second).outcome, SpeechOutcome.stopped);
      expect(audio.starts, 1);
      expect(owner.busy, false);
      // Later taps are unaffected.
      final third = player.speak('c', 'hello');
      await pumpEventQueue();
      expect(audio.starts, 2);
      audio.control('playback.done');
      expect((await third).outcome, SpeechOutcome.completed);
    },
  );

  testWidgets('yielding audio gives up waiting for a stuck release', (
    tester,
  ) async {
    // Made here: futures from setUp complete outside this test's clock.
    owner = AudioOwner();
    audio = SpeechAudio()..stopGate = Completer<void>();
    tts = FakeTts(chunks: [pcm(4800)]);
    final player = make();
    unawaited(player.speak('a', 'hello'));
    await tester.pump();
    var yielded = false;
    unawaited(SpeechPlayer.yieldAudio().then((_) => yielded = true));
    await tester.pump(const Duration(seconds: 1));
    expect(yielded, false);
    await tester.pump(SpeechPlayer.yieldLimit);
    expect(yielded, true);
    expect(owner.busy, true, reason: 'the stuck clip still owns audio');
    audio.stopGate!.complete();
    await tester.pump();
  });

  test('a clip that is no longer wanted by the time it may start never '
      'does', () async {
    final spoken = <String>[];
    tts = FakeTts(chunks: [pcm(4800)], onCall: spoken.add);
    final player = make(grace: const Duration(seconds: 30));
    final first = player.speak('m1', 'first');
    await pumpEventQueue();
    expect(player.phase, SpeechPhase.playing);

    var wanted = true;
    final second = player.speak('m2', 'second', proceed: () => wanted);
    // Dropped while it waits for the first clip to let go.
    wanted = false;
    expect((await first).outcome, SpeechOutcome.stopped);
    expect((await second).outcome, SpeechOutcome.stopped);
    expect(spoken, ['first']);
    expect(player.phase, SpeechPhase.idle);
  });

  test('plays without capture and ends on the native done event', () async {
    final player = make(grace: const Duration(seconds: 30));
    final result = player.speak('m1', 'hello');
    await pumpEventQueue();
    expect(audio.lastCapture, false);
    expect(audio.bytes, 4800);
    expect(audio.terminals, 1);
    expect(player.phase, SpeechPhase.playing);
    expect(owner.busy, true);
    audio.control('playback.done');
    expect((await result).outcome, SpeechOutcome.completed);
    expect(audio.stops, 1);
    expect(owner.busy, false);
    expect(player.phase, SpeechPhase.idle);
  });

  test('falls back to the clip length when no native event arrives', () async {
    final player = make();
    final result = await player.speak('m1', 'hello');
    expect(result.outcome, SpeechOutcome.completed);
    expect(owner.busy, false);
  });

  test('a clip at another sample rate is converted to native 24 kHz', () async {
    // 0.1 s at 12 kHz is 2400 bytes; native needs twice the samples.
    tts = FakeTts(chunks: [pcm(2400, rate: 12000)]);
    final player = make();
    await player.speak('m1', 'hello');
    expect(audio.bytes, closeTo(4800, 4));
  });

  test('invalid or unsupported audio fails and releases', () async {
    tts = FakeTts(chunks: [pcm(4800, rate: 96000)]);
    final player = make();
    final result = await player.speak('m1', 'hello');
    expect(result.outcome, SpeechOutcome.failed);
    expect(audio.starts, 0);
    expect(owner.busy, false);
  });

  test('a synthesis error is a failure and audio stays free', () async {
    tts = FakeTts(error: const CascadeFailure('tts_http_failed'));
    final player = make();
    final result = await player.speak('m1', 'hello');
    expect(result.outcome, SpeechOutcome.failed);
    expect(result.code, 'tts_http_failed');
    expect(owner.busy, false);
  });

  test('no speech configuration is unavailable', () async {
    config = null;
    final player = make();
    expect((await player.speak('m1', 'x')).outcome, SpeechOutcome.unavailable);
    expect(tts.calls, 0);
  });

  test('audio held by a call or dictation is never taken over', () async {
    final call = Object();
    await owner.acquire(call, () async {});
    final player = make();
    final result = await player.speak('m1', 'hello');
    expect(result.outcome, SpeechOutcome.inUse);
    expect(tts.calls, 0, reason: 'no synthesis is paid for');
    expect(audio.starts, 0);
    expect(owner.owns(call), true);
  });

  test('audio taken during synthesis is reported in use', () async {
    final call = Object();
    tts = FakeTts(
      chunks: [pcm(4800)],
      onCall: (_) => owner.acquire(call, () async {}),
    );
    final player = make();
    final result = await player.speak('m1', 'hello');
    expect(result.outcome, SpeechOutcome.inUse);
    expect(owner.owns(call), true);
    expect(audio.stops, 0, reason: 'the other owner is not stopped');
  });

  test('stop cancels in-flight synthesis', () async {
    tts = FakeTts(hang: true);
    final player = make();
    final result = player.speak('m1', 'hello');
    await pumpEventQueue();
    expect(player.phase, SpeechPhase.loading);
    await player.stop();
    expect((await result).outcome, SpeechOutcome.stopped);
    expect(tts.cancelled, true);
    expect(audio.starts, 0);
    expect(player.phase, SpeechPhase.idle);
  });

  test('stop during playback releases audio so a call can start', () async {
    final player = make(grace: const Duration(seconds: 30));
    final result = player.speak('m1', 'hello');
    await pumpEventQueue();
    expect(owner.busy, true);
    await player.stop();
    expect((await result).outcome, SpeechOutcome.stopped);
    expect(owner.busy, false);
    expect(audio.stops, 1);
    final call = Object();
    await owner.acquire(call, () async {});
    expect(owner.owns(call), true);
  });

  test('a native stop is a failure and still releases', () async {
    final player = make(grace: const Duration(seconds: 30));
    final result = player.speak('m1', 'hello');
    await pumpEventQueue();
    audio.controller.add({
      'kind': 'stopped',
      'generation': audio.generation,
      'reason': 'route lost',
    });
    expect((await result).outcome, SpeechOutcome.failed);
    expect(owner.busy, false);
  });

  test('only one clip plays: a new one stops the old', () async {
    final player = make(grace: const Duration(seconds: 30));
    final first = player.speak('a', 'one');
    await pumpEventQueue();
    final second = player.speak('b', 'two');
    expect((await first).outcome, SpeechOutcome.stopped);
    await pumpEventQueue();
    expect(player.tag, 'b');
    await player.stop();
    expect((await second).outcome, SpeechOutcome.stopped);
    expect(audio.stops, 2);
  });

  test('only one clip plays across players', () async {
    final first = make(grace: const Duration(seconds: 30));
    final second = make(grace: const Duration(seconds: 30));
    final a = first.speak('a', 'one');
    await pumpEventQueue();
    final b = second.speak('b', 'two');
    expect((await a).outcome, SpeechOutcome.stopped);
    await pumpEventQueue();
    expect(second.phase, SpeechPhase.playing);
    await second.stop();
    await b;
  });

  test('clips are cached by message, script and voice, five at most', () async {
    final player = make();
    for (var i = 0; i < 6; i++) {
      await player.speak('t', 'script', id: 'm$i');
    }
    expect(tts.calls, 6);
    expect(player.cachedClips, 5);
    await player.speak('t', 'script', id: 'm5');
    expect(tts.calls, 6, reason: 'a cached clip is not synthesized again');
    await player.speak('t', 'script', id: 'm0');
    expect(tts.calls, 7, reason: 'the oldest clip was evicted');
    await player.speak('t', 'other script', id: 'm5');
    expect(tts.calls, 8, reason: 'a changed script is a different clip');
    config = speakable(voice: 'nova');
    await player.speak('t', 'script', id: 'm5');
    expect(tts.calls, 9, reason: 'a changed voice is a different clip');
    config = speakable(voice: 'nova', key: 'rotated');
    await player.speak('t', 'script', id: 'm5');
    expect(tts.calls, 9, reason: 'the key is not part of the clip identity');
  });

  test('a preview is never cached', () async {
    final player = make();
    await player.speak('preview', 'hi');
    await player.speak('preview', 'hi');
    expect(tts.calls, 2);
    expect(player.cachedClips, 0);
  });

  test('dispose stops playback and releases audio', () async {
    final player = make(grace: const Duration(seconds: 30));
    final result = player.speak('m1', 'hello');
    await pumpEventQueue();
    player.dispose();
    expect((await result).outcome, SpeechOutcome.stopped);
    expect(owner.busy, false);
  });
}
