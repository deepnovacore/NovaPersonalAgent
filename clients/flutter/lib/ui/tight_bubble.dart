import 'dart:math' as math;

import 'package:flutter/widgets.dart';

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
/// characters: such a paragraph wraps a little earlier inside the card. Null
/// when the reply holds anything measured differently from plain paragraphs
/// (code, lists, tables, links, quotes): that card keeps the full [maxWidth].
/// With [literal] the text shows as written (a plain [Text], not markdown):
/// every character is measured, `**` and `# ` included.
TightReply? tightReply(
  String markdown, {
  required TextStyle style,
  required TextScaler scaler,
  required double maxWidth,
  bool literal = false,
}) {
  if (maxWidth <= 0 ||
      (literal ? markdown.trim().isEmpty : !_plain(markdown))) {
    return null;
  }
  final painter = TextPainter(
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  );
  try {
    final widths = [
      if (literal)
        for (final line in _rawLines(markdown))
          _paragraphWidth(painter, TextSpan(text: line, style: style), maxWidth)
      else
        for (final (line, heading) in _lines(markdown))
          _paragraphWidth(
            painter,
            _span(line, heading ? replyHeadingStyle(style) : style),
            maxWidth,
          ),
    ];
    if (widths.isEmpty) return null;
    return TightReply(widths.reduce(math.max), widths);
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

final _block = RegExp(
  r'^( {4}|\t)|^\s*([-*+]\s|\d+[.)]\s|>|\||```|~~~|!\[)|^\s*:?-+:?\s*\||`|\]\(|https?://|nova-file:|amapuri:',
  multiLine: true,
);

// An unpaired `**` (say, mid-stream) may render literally; leave it unmeasured.
bool _plain(String markdown) =>
    markdown.trim().isNotEmpty &&
    !_block.hasMatch(markdown) &&
    markdown.split('\n').every((line) => '**'.allMatches(line).length.isEven);

/// The reply's paragraphs as it renders them: one per non-blank line, with
/// heading marks dropped and whether the line was a heading.
List<(String, bool)> _lines(String markdown) => [
  for (final line in markdown.split('\n'))
    if (line.trim().isNotEmpty)
      (line.replaceFirst(_heading, ''), _heading.hasMatch(line)),
];

final _heading = RegExp(r'^#{1,6} +');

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

/// One paragraph with `**bold**` set bold.
TextSpan _span(String line, TextStyle style) {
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
