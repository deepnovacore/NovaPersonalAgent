import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/avatar/avatar_contract.dart';
import 'package:nova_mobile/voice/avatar/avatar_synced_voice_provider.dart';
import 'package:nova_mobile/voice/voice_provider.dart';

class Inner implements VoiceProvider {
  final source = StreamController<VoiceEvent>.broadcast(sync: true);
  int connects = 0, closes = 0;
  bool failConnect = false;
  final delegated = <Object>[];
  final cancelled = <String>[];
  @override
  VoiceCapabilities get capabilities =>
      const VoiceCapabilities(automaticResponse: true, serverEndpointing: true);
  @override
  Stream<VoiceEvent> get events => source.stream;
  @override
  Future<void> connect({
    required int epoch,
    required String instructions,
    List<VoiceHistoryItem> history = const [],
    List<Map<String, dynamic>> tools = const [],
  }) async {
    connects++;
    if (failConnect) throw StateError('inner failed');
    source.add(VoiceEvent(VoiceEventKind.ready, epoch: epoch));
  }

  @override
  Future<void> close() async {
    closes++;
    await source.close();
  }

  @override
  Future<void> cancelResponse(String id) async {
    cancelled.add(id);
  }

  @override
  Future<void> sendAudio(Uint8List pcm) async {
    delegated.add(pcm);
  }

  @override
  Future<void> submitText(String text) async {
    delegated.add(text);
  }

  @override
  Future<void> injectHostItem(VoiceHostItem item) async {
    delegated.add(item);
  }

  @override
  Future<Set<String>> requestHostResponse(String itemId) async => {itemId};
  @override
  Future<void> reportPlayback(
    String responseId,
    int playedMs, {
    required bool interrupted,
  }) async {
    delegated.add('$responseId:$playedMs:$interrupted');
  }
}

class SessionInner extends Inner implements VoiceMemoryContext {
  String? instructions;
  @override
  Future<void> resetMemoryContext(String value) async => instructions = value;
}

class Relay implements AvatarRelay {
  final source = StreamController<AvatarRelayEvent>.broadcast(sync: true);
  final sent = <AvatarAudioChunk>[];
  final interrupts = <int>[];
  int closes = 0;
  bool fail = false;
  @override
  Stream<AvatarRelayEvent> get events => source.stream;
  @override
  Future<void> connect() async {
    if (fail) throw StateError('offline');
  }

  @override
  Future<void> close() async {
    closes++;
    await source.close();
  }

  @override
  void sendAudio(AvatarAudioChunk chunk) => sent.add(chunk);
  @override
  void interrupt(int epoch) => interrupts.add(epoch);
  @override
  void setAvatarEnabled(bool enabled) {}
}

VoiceEvent audio(String id, [int rate = 24000]) => VoiceEvent(
  VoiceEventKind.audio,
  epoch: 77,
  responseId: id,
  itemId: 'item',
  pcm: Uint8List(48000),
  sampleRate: rate,
  hostOrigin: true,
);
VoiceEvent event(
  VoiceEventKind kind, {
  String id = 'r',
  String? text,
  bool replace = false,
  bool isFinal = false,
}) => VoiceEvent(
  kind,
  epoch: 77,
  responseId: id,
  text: text,
  replace: replace,
  isFinal: isFinal,
);
AvatarRelayFrame frame(int t, [int epoch = 0]) => AvatarRelayFrame(
  AvatarFrame(
    epoch: epoch,
    tMs: t,
    width: 1,
    height: 1,
    jpeg: Uint8List.fromList([1]),
  ),
);

class RetryRelay extends Relay implements ReconnectableAvatarRelay {
  int retries = 0;
  @override
  Future<void> reconnect() async {
    retries++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Avatar forwards a memory context reset to the session', () async {
    final inner = SessionInner(), relay = Relay();
    final provider = AvatarSyncedVoiceProvider(inner: inner, relay: relay);
    addTearDown(provider.close);
    await provider.connect(epoch: 77, instructions: 'old context');
    inner.source.add(audio('r'));
    await provider.resetMemoryContext('fresh context');
    expect(inner.instructions, 'fresh context');
    expect(relay.interrupts, isNotEmpty);
  });
  test('Avatar cannot silently retain unsupported memory context', () async {
    final provider = AvatarSyncedVoiceProvider(inner: Inner(), relay: Relay());
    addTearDown(provider.close);
    await expectLater(
      provider.resetMemoryContext('fresh'),
      throwsUnsupportedError,
    );
  });
  test(
    'mode confirms voice connect and renderer ready independently',
    () async {
      final inner = Inner();
      final relay = Relay();
      final p = AvatarSyncedVoiceProvider(
        inner: inner,
        relay: relay,
        voiceRoute: AvatarVoiceRoute.realtime,
      );
      addTearDown(p.close);
      expect(p.feed.mode.value, (avatar: null, voice: null));
      await p.connect(epoch: 77, instructions: 'test');
      expect(p.feed.mode.value, (
        avatar: null,
        voice: AvatarVoiceRoute.realtime,
      ));

      relay.source.add(const AvatarRelayReady());
      expect(p.feed.mode.value, (
        avatar: AvatarPerformanceRoute.relay,
        voice: AvatarVoiceRoute.realtime,
      ));
      relay.source.add(const AvatarRelayClosed('test_closed'));
      expect(p.feed.mode.value, (
        avatar: null,
        voice: AvatarVoiceRoute.realtime,
      ));
    },
  );

  test(
    'barge-in tells the decoder to invalidate unfinished old frames',
    () async {
      final inner = Inner();
      final relay = Relay();
      final provider = AvatarSyncedVoiceProvider(inner: inner, relay: relay);
      await provider.connect(epoch: 77, instructions: 'test');
      inner.source.add(audio('r'));
      relay.source.add(frame(0));
      expect(provider.feed.frame.value, isNotNull);
      inner.source.add(event(VoiceEventKind.speechStart));
      expect(provider.feed.frame.value, isNull);
      await provider.close();
    },
  );

  test('video reconnect backs off once, resets epoch and preserves voice', () {
    fakeAsync((async) {
      final inner = Inner();
      final relay = RetryRelay();
      final p = AvatarSyncedVoiceProvider(
        inner: inner,
        relay: relay,
        clock: () => async.elapsed.inMilliseconds,
      );
      final received = <VoiceEvent>[];
      p.events.listen(received.add);
      p.connect(epoch: 77, instructions: 'test');
      async.flushMicrotasks();
      relay.source.add(const AvatarRelayReady());
      inner.source.add(audio('old'));
      relay.source.add(frame(0));
      final shown = p.feed.frame.value;
      relay.source.add(const AvatarRelayClosed('private-server-reason'));
      relay.source.add(const AvatarRelayClosed('private-server-reason'));
      expect(p.feed.phase.value, AvatarCallPhase.recovering);
      expect(p.feed.frame.value, same(shown));
      inner.source.add(audio('during'));
      async.flushMicrotasks();
      expect(received.where((e) => e.responseId == 'during'), hasLength(1));
      expect(inner.closes, 0);
      async.elapse(const Duration(milliseconds: 999));
      expect(relay.retries, 0);
      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
      expect(relay.retries, 1);
      expect(relay.interrupts, [1]);
      relay.source.add(const AvatarRelayClosed('offline'));
      async.elapse(const Duration(seconds: 1));
      expect(relay.retries, 1);
      async.elapse(const Duration(seconds: 1));
      async.flushMicrotasks();
      expect(relay.retries, 2);
      relay.source.add(const AvatarRelayReady());
      relay.source.add(frame(0, 0));
      expect(p.feed.frame.value, isNull);
      inner.source.add(audio('new'));
      relay.source.add(frame(0, 2));
      expect(p.feed.phase.value, AvatarCallPhase.live);
      expect(p.feed.frame.value!.epoch, 2);
      p.close();
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 30));
      expect(relay.retries, 2);
      expect(async.periodicTimerCount, 0);
      expect(async.nonPeriodicTimerCount, 0);
    });
  });

  test('switching avatar off cancels recovery and does not restart video', () {
    fakeAsync((async) {
      final relay = RetryRelay();
      final p = AvatarSyncedVoiceProvider(inner: Inner(), relay: relay);
      p.connect(epoch: 77, instructions: 'test');
      async.flushMicrotasks();
      relay.source.add(const AvatarRelayClosed('offline'));
      p.setAvatarEnabled(false);
      async.elapse(const Duration(seconds: 30));
      async.flushMicrotasks();
      expect(relay.retries, 0);
      expect(p.feed.phase.value, AvatarCallPhase.voiceOnly);
      p.close();
      async.flushMicrotasks();
    });
  });

  test(
    'recovery backoff caps at fifteen seconds and invalid media stops it',
    () {
      fakeAsync((async) {
        final relay = RetryRelay();
        final p = AvatarSyncedVoiceProvider(inner: Inner(), relay: relay);
        p.connect(epoch: 77, instructions: 'test');
        async.flushMicrotasks();
        for (final seconds in [1, 2, 4, 8, 15, 15]) {
          final before = relay.retries;
          relay.source.add(const AvatarRelayClosed('offline'));
          async.elapse(Duration(milliseconds: seconds * 1000 - 1));
          expect(relay.retries, before);
          async.elapse(const Duration(milliseconds: 1));
          async.flushMicrotasks();
          expect(relay.retries, before + 1);
        }
        relay.source.add(const AvatarRelayClosed('relay_invalid_message'));
        async.elapse(const Duration(seconds: 60));
        expect(relay.retries, 6);
        expect(p.feed.phase.value, AvatarCallPhase.voiceOnly);
        p.close();
        async.flushMicrotasks();
      });
    },
  );

  test(
    'burst metadata preserved; end waits behind last released audio',
    () async {
      final inner = Inner();
      final relay = Relay();
      var now = 0;
      final provider = AvatarSyncedVoiceProvider(
        inner: inner,
        relay: relay,
        clock: () => now,
      );
      final received = <VoiceEvent>[];
      final feed = <AvatarFeedEvent>[];
      provider.events.listen(received.add);
      provider.feed.turns.listen(feed.add);
      await provider.connect(epoch: 77, instructions: 'test');
      inner.source.add(event(VoiceEventKind.responseStart));
      inner.source.add(event(VoiceEventKind.text, text: 'first'));
      final a = audio('r');
      final b = audio('r');
      inner.source.add(a);
      inner.source.add(event(VoiceEventKind.text, text: 'second'));
      inner.source.add(b);
      final end = event(VoiceEventKind.responseEnd);
      inner.source.add(end);
      await Future<void>.delayed(Duration.zero);
      expect(received.where((e) => e.kind == VoiceEventKind.audio), isEmpty);
      expect(received, isNot(contains(same(end))));
      expect(relay.sent.map((c) => c.offsetMs), [0, 1000]);
      relay.source.add(frame(1000));
      await Future<void>.delayed(Duration.zero);
      expect(received.where((e) => e.kind == VoiceEventKind.audio), [
        same(a),
        same(b),
      ]);
      expect(received.last, same(end));
      expect(feed.whereType<NovaText>().map((e) => e.delta), ['first']);
      now = 1000;
      relay.source.add(frame(1000));
      await Future<void>.delayed(Duration.zero);
      expect(feed.whereType<NovaText>().map((e) => e.delta), [
        'first',
        'second',
      ]);
      await provider.close();
    },
  );

  test(
    'interrupt once clears held audio, dead tails and stashed end',
    () async {
      final inner = Inner();
      final relay = Relay();
      var now = 0;
      final p = AvatarSyncedVoiceProvider(
        inner: inner,
        relay: relay,
        clock: () => now,
      );
      final received = <VoiceEvent>[];
      final feed = <AvatarFeedEvent>[];
      p.events.listen(received.add);
      p.feed.turns.listen(feed.add);
      await p.connect(epoch: 77, instructions: 'test');
      inner.source.add(event(VoiceEventKind.responseStart));
      inner.source.add(event(VoiceEventKind.text, text: 'abc'));
      inner.source.add(audio('r'));
      relay.source.add(frame(0));
      inner.source.add(event(VoiceEventKind.text, text: 'defghij'));
      inner.source.add(audio('r'));
      inner.source.add(event(VoiceEventKind.responseEnd));
      now = 500;
      await p.cancelResponse('r');
      inner.source.add(event(VoiceEventKind.cancelled));
      inner.source.add(const VoiceEvent(VoiceEventKind.cancelled, epoch: 77));
      inner.source.add(audio('r'));
      inner.source.add(event(VoiceEventKind.text, text: 'dead'));
      relay.source.add(frame(1000));
      await Future<void>.delayed(Duration.zero);
      expect(relay.interrupts, [1]);
      expect(
        received.where((e) => e.kind == VoiceEventKind.audio),
        hasLength(1),
      );
      expect(
        received.where((e) => e.kind == VoiceEventKind.responseEnd),
        isEmpty,
      );
      final ended = feed.whereType<NovaTurnEnded>().single;
      expect(ended.interrupted, true);
      expect(ended.spokenChars, 3);
      expect(ended.fullText, 'abcdefghij');
      expect(feed.whereType<NovaText>().map((e) => e.delta), ['abc']);
      expect(inner.cancelled, ['r']);
      await p.close();
    },
  );

  test(
    'avatar off passthrough, full transcript dedup and trailing text',
    () async {
      final inner = Inner();
      final relay = Relay();
      final p = AvatarSyncedVoiceProvider(
        inner: inner,
        relay: relay,
        avatarEnabled: false,
      );
      final received = <VoiceEvent>[];
      final feed = <AvatarFeedEvent>[];
      p.events.listen(received.add);
      p.feed.turns.listen(feed.add);
      await p.connect(epoch: 77, instructions: 'test');
      inner.source.add(event(VoiceEventKind.text, text: 'hello'));
      final a = audio('r');
      inner.source.add(a);
      inner.source.add(
        event(VoiceEventKind.text, text: 'hello world', replace: true),
      );
      inner.source.add(
        event(VoiceEventKind.text, text: 'hello world!', isFinal: true),
      );
      inner.source.add(event(VoiceEventKind.responseEnd));
      await Future<void>.delayed(Duration.zero);
      expect(
        received.where((e) => e.kind == VoiceEventKind.audio).single,
        same(a),
      );
      expect(relay.sent, isEmpty);
      expect(
        feed.whereType<NovaText>().map((e) => e.delta).join(),
        'hello world!',
      );
      expect(p.feed.phase.value, AvatarCallPhase.voiceOnly);
      expect(feed.whereType<NovaTurnEnded>().single.fullText, 'hello world!');
      await p.close();
    },
  );

  test(
    'relay failure does not fail call and nonaudio remains immediate',
    () async {
      final inner = Inner();
      final relay = Relay()..fail = true;
      final p = AvatarSyncedVoiceProvider(inner: inner, relay: relay);
      final received = <VoiceEvent>[];
      p.events.listen(received.add);
      await p.connect(epoch: 77, instructions: 'test');
      await Future<void>.delayed(Duration.zero);
      final tool = event(VoiceEventKind.toolCall);
      final otherRate = audio('r', 16000);
      inner.source.add(tool);
      inner.source.add(otherRate);
      await Future<void>.delayed(Duration.zero);
      expect(received.first.kind, VoiceEventKind.ready);
      expect(received, containsAllInOrder([same(tool), same(otherRate)]));
      expect(p.feed.phase.value, AvatarCallPhase.voiceOnly);
      await p.close();
    },
  );

  test('speechStart interrupts active playback; close leaves no timers', () {
    late Future<void> closing;
    late Inner inner;
    late Relay relay;
    fakeAsync((async) {
      inner = Inner();
      relay = Relay();
      final p = AvatarSyncedVoiceProvider(
        inner: inner,
        relay: relay,
        clock: () => async.elapsed.inMilliseconds,
      );
      p.connect(epoch: 77, instructions: 'test');
      async.flushMicrotasks();
      inner.source.add(event(VoiceEventKind.responseStart));
      inner.source.add(audio('r'));
      inner.source.add(event(VoiceEventKind.speechStart));
      inner.source.add(event(VoiceEventKind.speechStart));
      async.flushMicrotasks();
      expect(relay.interrupts, [1]);
      closing = p.close();
      expect(p.close(), same(closing));
      async.flushMicrotasks();
      async.elapse(Duration.zero);
      async.flushMicrotasks();

      expect(async.periodicTimerCount, 0);
      expect(async.nonPeriodicTimerCount, 0);
    });
    expect(inner.closes, 1);
    expect(relay.closes, 1);
  });
  test('completed old response never revives after timeline reset', () async {
    final inner = Inner();
    final relay = Relay();
    var now = 0;
    final p = AvatarSyncedVoiceProvider(
      inner: inner,
      relay: relay,
      clock: () => now,
    );
    final feed = <AvatarFeedEvent>[];
    p.feed.turns.listen(feed.add);
    await p.connect(epoch: 77, instructions: 'test');
    inner.source.add(audio('done'));
    relay.source.add(frame(0));
    inner.source.add(event(VoiceEventKind.responseEnd, id: 'done'));
    now = 1000;
    inner.source.add(audio('live'));
    inner.source.add(event(VoiceEventKind.speechStart));
    inner.source.add(event(VoiceEventKind.speechStart));
    await Future<void>.delayed(Duration.zero);
    expect(relay.interrupts, [1]);
    expect(
      feed
          .whereType<NovaTurnEnded>()
          .where((e) => e.interrupted)
          .map((e) => e.turnId),
      ['live'],
    );
    await p.close();
  });

  test(
    'malformed PCM cannot strand pending count or escape listener',
    () async {
      final inner = Inner();
      final relay = Relay();
      final p = AvatarSyncedVoiceProvider(inner: inner, relay: relay);
      final received = <VoiceEvent>[];
      p.events.listen(received.add);
      await p.connect(epoch: 77, instructions: 'test');
      inner.source.add(
        VoiceEvent(
          VoiceEventKind.audio,
          epoch: 77,
          responseId: 'bad',
          pcm: Uint8List(3),
        ),
      );
      inner.source.add(event(VoiceEventKind.responseEnd, id: 'bad'));
      await Future<void>.delayed(Duration.zero);
      expect(relay.sent, isEmpty);
      expect(
        received.where((e) => e.kind == VoiceEventKind.responseEnd),
        hasLength(1),
      );
      expect(
        received.where((e) => e.kind == VoiceEventKind.error),
        hasLength(1),
      );
      await p.close();
    },
  );
  test(
    'sample offsets accumulate without rounding loss or metadata collision',
    () async {
      final inner = Inner();
      final relay = Relay();
      final p = AvatarSyncedVoiceProvider(inner: inner, relay: relay);
      final received = <VoiceEvent>[];
      p.events.listen(received.add);
      await p.connect(epoch: 77, instructions: 'test');
      final originals = List.generate(
        50,
        (i) => VoiceEvent(
          VoiceEventKind.audio,
          epoch: 77,
          responseId: 'tiny',
          itemId: '$i',
          pcm: Uint8List(2),
        ),
      );
      for (final e in originals) {
        inner.source.add(e);
      }
      expect(
        relay.sent.map((c) => c.offsetMs),
        List.generate(50, (i) => i * 1000 ~/ 24000),
      );
      relay.source.add(frame(2));
      await Future<void>.delayed(Duration.zero);
      final actual = received
          .where((e) => e.kind == VoiceEventKind.audio)
          .toList();
      expect(actual, hasLength(50));
      for (var i = 0; i < 50; i++) {
        expect(actual[i], same(originals[i]));
      }
      await p.close();
    },
  );

  test('trailing text stays attached to last pending playhead chunk', () async {
    final inner = Inner();
    final relay = Relay();
    var now = 0;
    final p = AvatarSyncedVoiceProvider(
      inner: inner,
      relay: relay,
      clock: () => now,
    );
    final feed = <AvatarFeedEvent>[];
    p.feed.turns.listen(feed.add);
    await p.connect(epoch: 77, instructions: 'test');
    inner.source.add(event(VoiceEventKind.text, text: 'first'));
    inner.source.add(audio('r'));
    inner.source.add(event(VoiceEventKind.text, text: 'second'));
    inner.source.add(audio('r'));
    relay.source.add(frame(1000));
    inner.source.add(event(VoiceEventKind.text, text: ' tail'));
    inner.source.add(event(VoiceEventKind.responseEnd));
    await Future<void>.delayed(Duration.zero);
    expect(feed.whereType<NovaText>().map((e) => e.delta), ['first']);
    now = 1000;
    relay.source.add(frame(1000));
    await Future<void>.delayed(Duration.zero);
    expect(feed.whereType<NovaText>().map((e) => e.delta), [
      'first',
      'second tail',
    ]);
    await p.close();
  });

  test(
    'forwards provider methods and cleans up inner connect failure',
    () async {
      final inner = Inner();
      final relay = Relay();
      final p = AvatarSyncedVoiceProvider(inner: inner, relay: relay);
      final pcm = Uint8List(2);
      const host = VoiceHostItem(id: 'fact', text: 'test');
      await p.sendAudio(pcm);
      await p.submitText('hello');
      await p.injectHostItem(host);
      expect(await p.requestHostResponse('fact'), {'fact'});
      await p.reportPlayback('r', 250, interrupted: true);
      expect(inner.delegated, [same(pcm), 'hello', same(host), 'r:250:true']);
      expect(p.capabilities.automaticResponse, true);
      await p.close();
      final failed = Inner()..failConnect = true;
      final failedRelay = Relay();
      final wrapper = AvatarSyncedVoiceProvider(
        inner: failed,
        relay: failedRelay,
      );
      await expectLater(
        wrapper.connect(epoch: 1, instructions: 'test'),
        throwsStateError,
      );
      expect(failed.closes, 1);
      expect(failedRelay.closes, 1);
      expect(wrapper.feed.phase.value, AvatarCallPhase.failed);
      await wrapper.close();
    },
  );

  test(
    'ready/frame stats and degraded fallback are observable on feed',
    () async {
      final inner = Inner();
      final relay = Relay();
      final p = AvatarSyncedVoiceProvider(inner: inner, relay: relay);
      await p.connect(epoch: 77, instructions: 'test');
      expect(p.feed.phase.value, AvatarCallPhase.connecting);
      relay.source.add(const AvatarRelayReady());
      inner.source.add(audio('r'));
      relay.source.add(frame(0));
      expect(p.feed.phase.value, AvatarCallPhase.live);
      expect(p.feed.frame.value?.tMs, 0);
      expect(p.feed.stats.value?.fps, 1);
      expect(p.feed.stats.value?.receivedFrames, 1);
      expect(p.feed.stats.value?.submittedFrames, 1);
      expect(p.feed.stats.value?.firstFrameMs, isNonNegative);
      relay.source.add(const AvatarRelayDegraded('slow'));
      expect(p.feed.phase.value, AvatarCallPhase.voiceOnly);
      expect(p.feed.stats.value?.submittedFrames, 1);
      await p.close();
      expect(p.feed.stats.value, isNull);
    },
  );
  test('every fall back to voice only is logged with a fixed reason', () async {
    final logs = <String>[];
    final inner = Inner();
    final relay = Relay();
    final p = AvatarSyncedVoiceProvider(
      inner: inner,
      relay: relay,
      log: logs.add,
    );
    await p.connect(epoch: 77, instructions: 'test');
    relay.source.add(const AvatarRelayReady());
    expect(logs, contains('[NovaAvatar] phase=live'));
    relay.source.add(const AvatarRelayDegraded('secret-server-text-123'));
    expect(
      logs,
      contains('[NovaAvatar] phase=voiceOnly reason=relay_degraded'),
    );
    expect(logs.join('\n'), isNot(contains('secret-server-text-123')));
    await p.close();
  });

  test('the engine giving up on slow video is logged as such', () {
    final logs = <String>[];
    fakeAsync((async) {
      final inner = Inner();
      final relay = Relay();
      final p = AvatarSyncedVoiceProvider(
        inner: inner,
        relay: relay,
        clock: () => async.elapsed.inMilliseconds,
        log: logs.add,
      );
      p.connect(epoch: 77, instructions: 'test');
      async.flushMicrotasks();
      relay.source.add(const AvatarRelayReady());
      // Audio keeps arriving but no frame ever does: two chunks time out in a row.
      inner.source.add(audio('r'));
      async.elapse(const Duration(milliseconds: 1300));
      inner.source.add(audio('r'));
      async.elapse(const Duration(milliseconds: 1300));
      async.flushMicrotasks();
      expect(logs, contains('[NovaAvatar] phase=voiceOnly reason=video_late'));
      p.close();
      async.flushMicrotasks();
      async.elapse(Duration.zero);
    });
  });

  test(
    'text after stashed responseEnd attaches before audio release',
    () async {
      final inner = Inner();
      final relay = Relay();
      final p = AvatarSyncedVoiceProvider(inner: inner, relay: relay);
      final feed = <AvatarFeedEvent>[];
      p.feed.turns.listen(feed.add);
      await p.connect(epoch: 77, instructions: 'test');
      inner.source.add(audio('r'));
      inner.source.add(event(VoiceEventKind.responseEnd));
      inner.source.add(event(VoiceEventKind.text, text: 'late tail'));
      relay.source.add(frame(0));
      await Future<void>.delayed(Duration.zero);
      expect(feed.whereType<NovaText>().single.delta, 'late tail');
      await p.close();
    },
  );
}
