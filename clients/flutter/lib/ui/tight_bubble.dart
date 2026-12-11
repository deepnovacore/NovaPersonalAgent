import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'assistant_text.dart' show replyBlocks;

/// Share of the chat column a reply card may take; the gap it leaves on the
/// right mirrors the one user bubbles leave on the left.
const replyWidthShare = 0.84;

/// How wide a reply card and each of its paragraphs should be.
class TightReply {
  const TightReply(this.width, this.paragraphs);

  /// The card's text width: its widest paragraph.
  final double width;

  /// One text width per non-blank line of the reply, in order.
  final List<double> paragraphs;
}

/// Sizes a reply so its card hugs the longest line instead of filling the row
/// once the words wrap, and no paragraph ends on one or two lonely
/// characters: such a paragraph wraps a little earlier inside the card. Each
/// line is measured as it renders: list items and quotes by their words plus
/// the room their bullet or bar takes, links by their label. Null only when
/// the reply holds a fenced code block or a table: that card keeps the full
/// [maxWidth].
/// With [literal] the text shows as written (a plain [Text], not markdown):
/// every character is measured, `**` and `# ` included.
TightReply? tightReply(
  String markdown, {
  required TextStyle style,
  required TextScaler scaler,
  required double maxWidth,
  bool literal = false,
}) {
  if (maxWidth <= 0 || markdown.trim().isEmpty) return null;
  final painter = TextPainter(
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  );
  try {
    if (literal) {
      final widths = [
        for (final line in _rawLines(markdown))
          _paragraphWidth(
            painter,
            TextSpan(text: line, style: style),
            maxWidth,
          ),
      ];
      if (widths.isEmpty) return null;
      return TightReply(widths.reduce(math.max), widths);
    }
    final blocks = [for (final block in replyBlocks(markdown)) ?block];
    if (blocks.isEmpty || blocks.any((block) => block.fenced)) return null;
    var width = 0.0;
    final paragraphs = <double>[];
    for (final block in blocks) {
      final line = _visible(block.text);
      // The nesting padding sits outside the paragraph's own width.
      final nest = 20.0 * block.level;
      final room = math.max(maxWidth - nest - line.inset, 48.0);
      final words =
          line.inset +
          _paragraphWidth(
            painter,
            _span(line.text, block.heading ? replyHeadingStyle(style) : style),
            room,
          );
      paragraphs.add(words);
      width = math.max(width, nest + words);
    }
    return TightReply(math.min(width, maxWidth), paragraphs);
  } finally {
    painter.dispose();
  }
}

/// The card's text width alone; see [tightReply].
double? tightReplyWidth(
  String markdown, {
  required TextStyle style,
  required TextScaler scaler,
  required double maxWidth,
  bool literal = false,
}) => tightReply(
  markdown,
  style: style,
  scaler: scaler,
  maxWidth: maxWidth,
  literal: literal,
)?.width;

double _paragraphWidth(TextPainter painter, TextSpan span, double maxWidth) {
  painter.text = span;
  ({int lines, double longest, bool lonely}) layout(double width) {
    painter.layout(maxWidth: width);
    final metrics = painter.computeLineMetrics();
    var lonely = false;
    if (metrics.length > 1) {
      final last = metrics.last;
      final start = painter.getPositionForOffset(
        Offset(0, last.baseline - last.ascent / 2),
      );
      final range = painter.getLineBoundary(start);
      lonely = _lonely(span.toPlainText().substring(range.start, range.end));
    }
    return (
      lines: metrics.length,
      longest: metrics.fold(0.0, (w, line) => math.max(w, line.width)),
      lonely: lonely,
    );
  }

  final full = layout(maxWidth);
  var width = full.longest;
  if (full.lonely) {
    // Narrow from wide to narrow and keep the first width where the last
    // line takes company, with one more line at most. Fit is not monotonic
    // in width, so no bisection: at most 24 steps.
    final floor = maxWidth * 0.5;
    final step = math.max(4.0, (width - floor) / 24);
    for (var w = width - step; w >= floor; w -= step) {
      final next = layout(w);
      if (next.lines <= full.lines + 1 && !next.lonely) {
        width = next.longest;
        break;
      }
    }
  }
  // A hair of room so rounding never wraps the rendered text again.
  return math.min(maxWidth, width.ceilToDouble() + 2);
}

final _cjk = RegExp(r'[㐀-鿿豈-﫿぀-ヿ가-힯]');
final _word = RegExp(r'[A-Za-z0-9]+');

/// A last line too short to stand alone: at most two CJK characters, or a
/// single Latin word; punctuation alone counts as nothing.
bool _lonely(String line) {
  final cjk = _cjk.allMatches(line).length;
  final words = _word.allMatches(line).length;
  final units = cjk + words;
  return cjk > 0 ? units <= 2 : units <= 1;
}

/// A list item's bullet column: the indent and the gap to its words, as
/// the reply renders them (see AssistantText).
const _bulletRoom = 18.0 + 8.0;

/// A quote's bar and padding.
const _quoteRoom = 34.0;

final _quoteMark = RegExp(r'^(>\s?)+');
final _listMark = RegExp(r'^([-*+]|\d+[.)])\s+');

/// One line as the reader sees it: its words without markdown marks, and
/// the room a quote bar or a bullet takes before them.
({String text, double inset}) _visible(String line) {
  var inset = 0.0;
  var text = line;
  if (_quoteMark.firstMatch(text) case final quote?) {
    inset += _quoteRoom;
    text = text.substring(quote.end);
  }
  if (_listMark.firstMatch(text) case final bullet?) {
    inset += _bulletRoom;
    text = text.substring(bullet.end);
  }
  text = text
      .replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
      .replaceAllMapped(RegExp(r'<((?:https?|mailto):[^>]+)>'), (m) => m[1]!)
      .replaceAll('`', '')
      .replaceAll('~~', '')
      .replaceAllMapped(
        RegExp(r'(^|[^*\w])[*_](?=\S)([^*_\n]+?)(?<=\S)[*_](?![*\w])'),
        (m) => '${m[1]}${m[2]}',
      )
      .replaceAllMapped(RegExp(r'\\([\\`*_{}\[\]()#+\-.!>~|])'), (m) => m[1]!);
  return (text: text, inset: inset);
}

/// A reply heading: a point larger than the reply's words, and semibold.
TextStyle replyHeadingStyle(TextStyle words) => words.copyWith(
  fontSize: (words.fontSize ?? 16) + 1,
  fontWeight: FontWeight.w600,
);

/// The text's paragraphs as a plain [Text] shows them: one per non-blank line.
List<String> _rawLines(String text) => [
  for (final line in text.split('\n'))
    if (line.trim().isNotEmpty) line,
];

/// One paragraph with `**bold**` set bold. An unpaired `**` (mid-stream,
/// say) shows as written, so it is measured as written.
TextSpan _span(String line, TextStyle style) {
  if ('**'.allMatches(line).length.isOdd) {
    return TextSpan(text: line, style: style);
  }
  final bold = style.copyWith(fontWeight: FontWeight.w700);
  final parts = line.split('**');
  return TextSpan(
    style: style,
    children: [
      for (var i = 0; i < parts.length; i++)
        if (parts[i].isNotEmpty)
          TextSpan(text: parts[i], style: i.isOdd ? bold : null),
    ],
  );
}

/// Paragraph widths a reply card hands to the text inside it; each non-blank
/// line of the reply takes the width at its index.
class ReplyParagraphWidths extends InheritedWidget {
  const ReplyParagraphWidths({
    super.key,
    required this.widths,
    required super.child,
  });
  final List<double> widths;

  static List<double>? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ReplyParagraphWidths>()
      ?.widths;

  @override
  bool updateShouldNotify(ReplyParagraphWidths old) =>
      !_same(old.widths, widths);

  static bool _same(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// The person's own words in their bubble: each paragraph as wide as its
/// longest line, wrapping a little earlier where its last line would hold
/// one or two lonely characters. A blank line keeps its height.
class TightUserText extends StatelessWidget {
  const TightUserText(this.text, {super.key, required this.style});
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      Widget plain() =>
          Text(text, style: style, textWidthBasis: TextWidthBasis.longestLine);
      if (!constraints.hasBoundedWidth) return plain();
      final tight = tightReply(
        text,
        style: DefaultTextStyle.of(context).style.merge(style),
        scaler: MediaQuery.textScalerOf(context),
        maxWidth: constraints.maxWidth,
        literal: true,
      );
      if (tight == null) return plain();
      var at = 0;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final line in text.split('\n'))
            if (line.trim().isEmpty)
              Text('', style: style)
            else
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: tight.paragraphs[at++]),
                child: Text(
                  line,
                  style: style,
                  textWidthBasis: TextWidthBasis.longestLine,
                ),
              ),
        ],
      );
    },
  );
}
