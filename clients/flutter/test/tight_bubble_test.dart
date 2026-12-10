import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/tight_bubble.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The test font draws every glyph as a 16 px square: 20 glyphs per line.
  const style = TextStyle(
    fontSize: 16,
    height: 1.45,
    fontFamily: 'FlutterTest',
  );
  double? width(String text) => tightReplyWidth(
    text,
    style: style,
    scaler: TextScaler.noScaling,
    maxWidth: 320,
  );

  test('a short reply hugs its words', () {
    expect(width('你好呀'), 3 * 16 + 2);
  });

  test('a wrapped reply hugs its longest line, not the row', () {
    // 30 glyphs: lines of 20 and 10 at full width, no lonely tail.
    final w = width('一' * 30)!;
    expect(w, lessThanOrEqualTo(320));
    expect(w, 320); // the full line, capped at the share
  });

  test('a paragraph never ends on one or two lonely characters', () {
    // 21 glyphs at full width leave one alone on the second line.
    final w = width('一' * 21)!;
    expect(w, lessThan(320));
    // Two lines still, the second carrying company.
    expect(w, inInclusiveRange(11 * 16, 19 * 16 + 2));
  });

  test('a long reply ending alone still finds a width', () {
    // 201 glyphs: 11 lines of 19 leave 12 on the last.
    final w = width('一' * 201)!;
    expect(w, lessThan(320));
    expect(w, greaterThan(15 * 16));
  });

  test('paragraphs sharing a width cure the tails they can', () {
    // 21 glyphs leave one alone; the 10-glyph paragraph fits any width tried.
    final w = width('${'一' * 21}\n\n${'二' * 10}')!;
    expect(w, lessThan(320));
  });

  test('a paragraph with a lonely tail wraps earlier inside the card', () {
    final tight = tightReply(
      '${'一' * 21}\n\n${'二' * 20}',
      style: style,
      scaler: TextScaler.noScaling,
      maxWidth: 320,
    )!;
    expect(tight.paragraphs, hasLength(2));
    expect(tight.paragraphs[0], lessThan(tight.paragraphs[1]));
    expect(tight.width, tight.paragraphs[1]);
  });

  test('code, lists, links and tables keep the full width', () {
    for (final text in [
      '运行 `ls` 看看',
      '- 第一项',
      '1. 第一步',
      '[网站](https://example.com)',
      '| a | b |',
      '> 引用',
      '打开 nova-file:///workspace/index.html',
      '导航 amapuri://route/plan/?dname=西湖',
      '    indented code',
      '**未配对的加粗',
    ]) {
      expect(width(text), isNull, reason: text);
    }
  });

  test('bold and headings are measured as rendered', () {
    // A heading is set a point larger.
    expect(width('## 标题'), 2 * 17 + 2);
    expect(width('**重点**内容'), isNotNull);
  });

  test('text shown as written is measured as written', () {
    double? literal(String text) => tightReplyWidth(
      text,
      style: style,
      scaler: TextScaler.noScaling,
      maxWidth: 320,
      literal: true,
    );
    expect(literal('## 标题'), 5 * 16 + 2);
    expect(literal('**重点**'), 6 * 16 + 2);
    // Nothing is rendered as markdown, so nothing keeps the full width.
    expect(literal('- 第一项'), 5 * 16 + 2);
  });

  test('a tilde fence leaves the reply unmeasured', () {
    expect(
      tightReply(
        'Intro\n~~~\ncode\n~~~\nAfter',
        style: const TextStyle(fontSize: 16),
        scaler: TextScaler.noScaling,
        maxWidth: 300,
      ),
      isNull,
    );
  });

  test('a table, with or without outer pipes, keeps the full card', () {
    expect(width('| a | b |\n|---|---|\n| 1 | 2 |'), isNull);
    expect(width('a | b\n--- | ---\n1 | 2'), isNull);
  });
}
