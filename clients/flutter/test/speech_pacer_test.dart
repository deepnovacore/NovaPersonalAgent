import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/cascaded/speech_pacer.dart';

/// [ms] of 24 kHz mono PCM16.
CascadeAudio audio(int ms) =>
    CascadeAudio(Uint8List(48 * ms), sampleRate: 24000);

int lengthMs(CascadeAudio a) => a.pcm.length ~/ 48;

void main() {
  test('estimates Chinese slower than Latin text', () {
    expect(estimateSpeechMs('你好'), 400);
    expect(estimateSpeechMs('hi'), 130);
    expect(estimateSpeechMs('，'), 150);
    expect(estimateSpeechMs(' '), 0);
  });

  SpeechPacer pacer(FakeAsync async, List<CascadeAudio> out, {double? prior}) =>
      SpeechPacer(
        out.add,
        nowMs: () => async.elapsed.inMilliseconds,
        prior: prior,
      );

  test('fast synthesis plays the first clause at once', () {
    fakeAsync((async) {
      final out = <CascadeAudio>[];
      final p = pacer(async, out, prior: 0.3)
        ..queued('好呀，周末我们可以先去公园散散步。')
        ..begin();
      async.elapse(const Duration(milliseconds: 300));
      p.add(audio(1000));
      expect(out, hasLength(1));
      p.dispose();
    });
  });

  test('slow synthesis holds a long reply until enough is buffered', () {
    fakeAsync((async) {
      final out = <CascadeAudio>[];
      // Two clauses of a long reply at rho 1.2: the first alone is not enough.
      final p = pacer(async, out, prior: 1.2)
        ..queued('好呀，周末我们可以先去公园散散步，然后找一家安静的咖啡馆坐一会儿。')
        ..begin();
      async.elapse(const Duration(milliseconds: 1200));
      p.add(audio(1000));
      expect(out, isEmpty);
      async.elapse(const Duration(milliseconds: 1200));
      p.add(audio(1000));
      expect(out, isEmpty, reason: 'still short of the buffer it needs');
      // Never longer than maxHold (3 s) after the first held clause.
      async.elapse(const Duration(milliseconds: 1700));
      expect(out, isEmpty);
      async.elapse(const Duration(milliseconds: 100));
      expect(out.map(lengthMs), [1000, 1000]);
      p.dispose();
    });
  });

  test('a finished reply releases what is held at once', () {
    fakeAsync((async) {
      final out = <CascadeAudio>[];
      final p = pacer(async, out, prior: 1.5)
        ..queued('一二三四五六七八九十，一二三四五六七八九十。')
        ..begin();
      async.elapse(const Duration(milliseconds: 1500));
      p.add(audio(1000));
      expect(out, isEmpty);
      p
        ..textDone()
        ..end('一二三四五六七八九十，一二三四五六七八九十。');
      expect(out, hasLength(1));
      p.dispose();
    });
  });

  test('more queued segments keep the hold after textDone', () {
    fakeAsync((async) {
      final out = <CascadeAudio>[];
      final p = pacer(async, out, prior: 1.5)
        ..queued('第一句话说得很长很长很长。')
        ..queued('第二句话也说得很长很长很长。')
        ..begin();
      async.elapse(const Duration(milliseconds: 1500));
      p
        ..add(audio(1000))
        ..textDone()
        ..end('第一句话说得很长很长很长。');
      expect(out, isEmpty, reason: 'the second segment is still to come');
      p.begin();
      async.elapse(const Duration(milliseconds: 500));
      p
        ..add(audio(1000))
        ..end('第二句话也说得很长很长很长。');
      expect(out, hasLength(2));
      p.dispose();
    });
  });

  test('playback that runs dry builds a buffer again', () {
    fakeAsync((async) {
      final out = <CascadeAudio>[];
      final p = pacer(async, out, prior: 0.3)
        ..queued('好呀，周末我们可以先去公园散散步，然后找一家安静的咖啡馆坐一会儿，再去湖边。')
        ..begin();
      async.elapse(const Duration(milliseconds: 300));
      p.add(audio(500));
      expect(out, hasLength(1));
      p.end('好呀，');
      // The synthesis slows down: playback finishes long before the next clause lands.
      p.begin();
      async.elapse(const Duration(milliseconds: 3000));
      p.add(audio(1000));
      expect(out, hasLength(1), reason: 'held after running dry');
      async.elapse(const Duration(seconds: 3));
      expect(out, hasLength(2));
      p.dispose();
    });
  });

  test('dispose drops held audio and its timer', () {
    fakeAsync((async) {
      final out = <CascadeAudio>[];
      final p = pacer(async, out, prior: 1.5)
        ..queued('很长很长很长很长很长很长很长很长很长很长的一句话。')
        ..begin();
      p.add(audio(500));
      p.dispose();
      async.elapse(const Duration(seconds: 5));
      expect(out, isEmpty);
    });
  });
}
