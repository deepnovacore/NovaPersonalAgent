import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/reply_bubble.dart';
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

  test('code blocks and tables keep the full width', () {
    for (final text in ['```\ncode\n```', '| a | b |\n|---|---|\n| 1 | 2 |']) {
      expect(width(text), isNull, reason: text);
    }
  });

  test('lists, quotes, links and inline code hug their visible words', () {
    // A bullet takes 26 before its words; a quote 34.
    expect(width('- 第一项'), 26 + 3 * 16 + 2);
    expect(width('1. 第一步'), 26 + 3 * 16 + 2);
    expect(width('> 引用'), 34 + 2 * 16 + 2);
    // A link is its label; inline code its words.
    expect(width('[网站](https://example.com/a/very/long/path)'), 2 * 16 + 2);
    expect(width('运行 `ls` 看看'), 8 * 16 + 2);
    // A bare address shows as written.
    expect(width('打开 nova-file:///w'), isNotNull);
    // An unpaired ** (mid-stream) is measured as written.
    expect(width('**未配对'), 5 * 16 + 2);
  });

  test('a reply with a list is as wide as its widest item', () {
    final tight = tightReply(
      '附近有两家：\n- 星巴克湖滨店\n- 一',
      style: style,
      scaler: TextScaler.noScaling,
      maxWidth: 320,
    )!;
    expect(tight.paragraphs, [6 * 16 + 2, 26 + 6 * 16 + 2, 26 + 16 + 2]);
    expect(tight.width, 26 + 6 * 16 + 2);
  });

  test('nested items count their nesting', () {
    final tight = tightReply(
      '- 一\n  - 二二二',
      style: style,
      scaler: TextScaler.noScaling,
      maxWidth: 320,
    )!;
    expect(tight.width, 20 + 26 + 3 * 16 + 2);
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

  testWidgets('a user bubble never leaves one character alone', (tester) async {
    // 18 glyphs at 17 a line would leave one alone at 272.
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topRight,
          child: SizedBox(
            width: 272,
            child: Align(
              alignment: Alignment.topRight,
              child: TightUserText('一' * 17 + '二', style: style),
            ),
          ),
        ),
      ),
    );
    final box = tester.getSize(find.byType(TightUserText));
    expect(box.width, lessThan(17 * 16));
    expect(box.width, greaterThanOrEqualTo(9 * 16));
  });

  testWidgets('a streaming reply only widens', (tester) async {
    Future<double> pump(String text, {bool streaming = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              child: Align(
                alignment: Alignment.topLeft,
                child: ReplyBubble(
                  measure: text,
                  style: style,
                  streaming: streaming,
                  child: Text(text, style: style),
                ),
              ),
            ),
          ),
        ),
      );
      return tester.getSize(find.byKey(const ValueKey('reply.bubble'))).width;
    }

    // 19 glyphs fill a line; a 20th alone would wrap the paragraph earlier.
    final wide = await pump('一' * 19);
    expect(await pump('一' * 20, streaming: false), lessThan(wide));
    await tester.pumpWidget(const SizedBox());
    await pump('一' * 19);
    expect(await pump('一' * 20), wide);
  });
}
