import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/cascaded/silence_endpointing.dart';
import 'package:nova_mobile/voice/cascaded/vad_endpointing.dart';

/// Hears a voice wherever the window's samples are non-zero.
class _FakeVad implements VoiceActivity {
  int resets = 0;
  bool disposed = false;
  @override
  bool accept(Float32List window) => window.any((s) => s != 0);
  @override
  void reset() => resets++;
  @override
  void dispose() => disposed = true;
}

Uint8List windows(int n, {bool voice = true}) {
  final data = ByteData(n * 1024);
  if (voice) {
    for (var i = 0; i < data.lengthInBytes; i += 2) {
      data.setInt16(i, 3000, Endian.little);
    }
  }
  return data.buffer.asUint8List();
}

List<String> kinds(List<EndpointEvent> events) =>
    events.map((e) => e.kind).toList();

void main() {
  test('starts with pre-roll and ends when the voice stops', () async {
    final e = VadEndpointing(Future.value(_FakeVad()), preRollMs: 64);
    await Future<void>.delayed(Duration.zero);
    expect(e.feed(windows(5, voice: false)), isEmpty);
    final start = e.feed(windows(1));
    expect(kinds(start), ['start']);
    // Two quiet windows kept before the voice, plus the voice window.
    expect(start.single.pcm!.length, 3 * 1024);
    expect(e.speaking, isTrue);
    expect(kinds(e.feed(windows(2))), ['audio', 'audio']);
    expect(kinds(e.feed(windows(1, voice: false))), ['end']);
    expect(e.speaking, isFalse);
  });

  test('a barge-in needs a longer voice than a new turn', () async {
    final e = VadEndpointing(Future.value(_FakeVad()))..strict = true;
    await Future<void>.delayed(Duration.zero);
    expect(e.feed(windows(4)), isEmpty);
    expect(e.speaking, isTrue);
    expect(kinds(e.feed(windows(4))), contains('start'));
  });

  test('a short sound under strict does not start and is forgotten', () async {
    final e = VadEndpointing(Future.value(_FakeVad()))..strict = true;
    await Future<void>.delayed(Duration.zero);
    expect(e.feed(windows(3)), isEmpty);
    expect(e.feed(windows(1, voice: false)), isEmpty);
    expect(e.speaking, isFalse);
  });

  test('loudness stands in until the model is loaded', () async {
    final ready = Completer<VoiceActivity>();
    final e = VadEndpointing(ready.future);
    expect(kinds(e.feed(windows(8))), contains('start'));
    ready.complete(_FakeVad());
    await Future<void>.delayed(Duration.zero);
    // Still mid-utterance on the fallback: no switch yet.
    expect(e.speaking, isTrue);
  });

  test('splits a long utterance at the cap', () async {
    final e = VadEndpointing(Future.value(_FakeVad()), maxUtteranceMs: 320);
    await Future<void>.delayed(Duration.zero);
    final events = kinds(e.feed(windows(12)));
    expect(events.first, 'start');
    expect(events, contains('end'));
  });

  test('a model that loads after dispose is freed', () async {
    final vad = _FakeVad();
    final ready = Completer<VoiceActivity>();
    VadEndpointing(ready.future).dispose();
    ready.complete(vad);
    await Future<void>.delayed(Duration.zero);
    expect(vad.disposed, isTrue);
  });
}
