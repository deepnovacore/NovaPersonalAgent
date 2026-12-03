import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/local_models/local_speech.dart';
import 'package:nova_mobile/voice/cascaded/silence_endpointing.dart';
import 'package:nova_mobile/voice/cascaded/spoken_text.dart';

String run(List<String> deltas) {
  final f = ThinkFilter();
  return deltas.map(f.feed).join() + f.finish();
}

Uint8List sound(int windows, [int value = 4000]) {
  final data = ByteData(windows * 1024);
  for (var i = 0; i < data.lengthInBytes; i += 2) {
    data.setInt16(i, value, Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  group('ThinkFilter', () {
    test('drops a stray closing tag, as the local model sends it', () {
      expect(run(['嗯，睡吧~ 🌙\n', '</think>\n\n']), '嗯，睡吧~ 🌙\n\n\n');
    });
    test('drops a whole block and an unclosed one', () {
      expect(run(['<think>想一想</think>好的。']), '好的。');
      expect(run(['好的。<think>还没想完']), '好的。');
    });
    test('never shows a tag split across deltas', () {
      final f = ThinkFilter();
      expect(f.feed('你好<'), '你好');
      expect(f.feed('/thi'), '');
      expect(f.feed('nk>呀'), '呀');
      expect(f.finish(), '');
    });
    test('a lone < that is not a tag is shown once the stream moves on', () {
      expect(run(['1 <', ' 2']), '1 < 2');
      expect(run(['a<']), 'a<');
    });
  });

  test('filler utterances', () {
    for (final t in ['嗯', '啊。', '嗯嗯', '唉', '哦？', 'Um.', 'hmm', '', '  ']) {
      expect(isFillerUtterance(t), isTrue, reason: t);
    }
    for (final t in ['好', '饱啊', '喂', '跟我讲一个小故事', '嗯，好的', 'ok']) {
      expect(isFillerUtterance(t), isFalse, reason: t);
    }
  });

  test('Kokoro is not handed emoji or marks it cannot read', () {
    expect(kokoroSpeakable('快睡吧~ 🌙💤'), '快睡吧 ');
    expect(kokoroSpeakable('**重点**：今天25℃'), '重点：今天25度');
    expect(kokoroSpeakable('👍🏻'), '');
  });

  test('speech must last longer to interrupt while the assistant talks', () {
    final relaxed = SilenceEndpointing(),
        strict = SilenceEndpointing()..strict = true;
    // 6 windows of 32 ms: enough to start normally, too short to barge in.
    expect(relaxed.feed(sound(6)).map((e) => e.kind), contains('start'));
    expect(strict.feed(sound(6)).map((e) => e.kind), isNot(contains('start')));
    expect(strict.feed(sound(8)).map((e) => e.kind), contains('start'));
  });
}
