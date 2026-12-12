import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'app_link_card.dart';
import 'doc_link_card.dart';
import 'theme.dart';
import 'tight_bubble.dart';

/// The Swift client strips heading markers and renders each line separately;
/// reply cards measure each line's width the same way (see [tightReply]).
class AssistantText extends StatelessWidget {
  const AssistantText(
    this.text, {
    super.key,
    this.onArtifactLink,
    this.showFileLinks = true,
    this.showAppLinks = true,
  });
  final String text;

  /// Off in the chat, which shows [fileLinks] as cards under the bubble.
  final bool showFileLinks;

  /// Off in the chat, which shows [links] as cards under the bubble, where
  /// a folded long reply cannot hide them.
  final bool showAppLinks;

  /// Opens a workspace URL/path or a legacy artifact ID inside NearSide.
  final Future<void> Function(String pathOrId)? onArtifactLink;

  /// Workspace files the reply names; the chat gives each a card.
  Iterable<Uri> get fileLinks sync* {
    final seen = <String>{};
    for (final match in RegExp(
      r'''nova-file:///workspace/[^\s`<>"*\[\]，。；：！？、（）]+''',
    ).allMatches(text)) {
      // Markdown emphasis and quotes may hug a link; `_` stays legal inside
      // a name and is only trimmed at the end.
      final url = match[0]!.replaceFirst(RegExp(r"[)_~'.,;:!?]+$"), '');
      if (!seen.add(url)) continue;
      try {
        final uri = Uri.parse(url);
        if (uri.host.isEmpty &&
            !uri.hasQuery &&
            !uri.hasFragment &&
            uri.path.startsWith('/workspace/') &&
            !Uri.decodeComponent(uri.path).contains('\u0000') &&
            !Uri.decodeComponent(
              // Preserve raw escapes/dot segments while encoding Unicode.
              Uri.encodeFull(url).replaceAll('%25', '%'),
            ).split('/').any((part) => part == '..' || part == '.')) {
          final html = RegExp(
            r'\.html?$',
            caseSensitive: false,
          ).hasMatch(uri.path);
          if (html &&
              (text.contains(']($url)') ||
                  text.contains('](<$url>)') ||
                  text.contains('<$url>'))) {
            continue;
          }
          yield uri;
        }
      } on FormatException {
        // Malformed model output stays visible as text.
      } on ArgumentError {
        // Streaming may end in an incomplete percent escape or UTF-8 sequence.
      }
    }
  }

  /// Links in the reply that open another app (Amap, DiDi), each shown as
  /// a card under the words instead of as a raw address.
  List<AppLink> get links => appLinks(text);

  @override
  Widget build(BuildContext context) {
    // The words take the caller's text style (the reply card sets 16 pt),
    // never Material's default body size or its extra letter spacing.
    final words = DefaultTextStyle.of(context).style.copyWith(letterSpacing: 0);
    // Set by a reply card that measured its paragraphs (see ReplyBubble).
    final blocks = replyBlocks(withoutAppLinks(text));
    var widths = ReplyParagraphWidths.of(context);
    // Widths are measured one per plain line; when the card counted the
    // reply differently (a fence it did not know), none of them line up.
    if (widths != null &&
        widths.length != blocks.where((b) => b != null && !b.fenced).length) {
      widths = null;
    }
    var paragraph = 0;
    Widget sized(Widget body) {
      final at = paragraph++;
      if (widths == null || at >= widths.length) return body;
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widths[at]),
        child: body,
      );
    }

    Widget markdownBody(String data, {bool heading = false}) => MarkdownBody(
      data: data,
      // Code stands out from the reply card around it.
      styleSheet: MarkdownStyleSheet(
        p: heading ? replyHeadingStyle(words) : words,
        listBullet: words.copyWith(
          color: Nova.secondary,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
        // A bullet column of 18 and 8 to the words (board ui-polish-1209).
        listIndent: 18,
        listBulletPadding: const EdgeInsets.only(right: 8),
        code: TextStyle(
          backgroundColor: Nova.inset,
          color: Nova.text,
          fontFamily: 'Menlo',
          fontSize: 14,
        ),
        codeblockDecoration: BoxDecoration(
          color: Nova.inset,
          borderRadius: BorderRadius.circular(NovaRadius.control),
        ),
        // Columns as wide as their cells; a wide table slides sideways
        // inside the card instead of squeezing every cell.
        tableColumnWidth: const IntrinsicColumnWidth(),
        tableHead: words.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
        tableBody: words.copyWith(fontSize: 15),
        tableBorder: TableBorder.all(color: Nova.separator, width: .5),
        tableCellsPadding: const EdgeInsets.symmetric(
          horizontal: 8,
          vertical: 6,
        ),
        tableScrollbarThumbVisibility: false,
      ),
      // Code wraps inside the card: no sideways scroll bar in a bubble.
      builders: {'pre': _WrappedCode()},
      bulletBuilder: (bullet) => bullet.style == BulletStyle.unorderedList
          ? _Dot(words)
          : Text(
              '${bullet.index + 1}.',
              textAlign: TextAlign.right,
              style: words.copyWith(
                color: Nova.secondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
      // Holding the message copies it whole (see MessageHold); word
      // selection would take that gesture.
      selectable: false,
      imageBuilder: (_, title, alt) => Text(alt ?? title ?? ''),
      onTapLink: (_, href, _) async {
        final uri = Uri.tryParse(href ?? '');
        if (uri?.scheme == 'nova-artifact' &&
            uri!.host.isNotEmpty &&
            onArtifactLink != null) {
          await onArtifactLink!(uri.host);
          return;
        }
        if (uri != null &&
            (uri.scheme == 'nova-file' ||
                (uri.scheme.isEmpty && uri.path.startsWith('/workspace/'))) &&
            onArtifactLink != null) {
          await onArtifactLink!(href!);
          return;
        }
        if (uri != null && ['https', 'http', 'mailto'].contains(uri.scheme)) {
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        }
      },
    );

    // A table's sideways scroll bar insets itself by the screen's padding;
    // inside a reply card that lifted it off the table's bottom edge onto a
    // middle row, so the card's words see none.
    Widget markdown(String data, {bool heading = false}) =>
        MediaQuery.removePadding(
          context: context,
          removeLeft: true,
          removeTop: true,
          removeRight: true,
          removeBottom: true,
          child: markdownBody(data, heading: heading),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (block, gap) in replyRhythm(blocks)) ...[
          if (gap > 0) SizedBox(height: gap),
          if (block.fenced)
            markdown(block.text)
          else
            Padding(
              padding: EdgeInsetsDirectional.only(start: 20.0 * block.level),
              child: sized(markdown(block.text, heading: block.heading)),
            ),
        ],
        if (showAppLinks) ...[
          for (final link in links)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: AppLinkCard(link),
            ),
          if (docLinks(text) case final docs when docs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: DocLinksCard(docs),
            ),
        ],
        if (showFileLinks && onArtifactLink != null)
          for (final uri in fileLinks)
            TextButton.icon(
              onPressed: () => onArtifactLink!(uri.toString()),
              icon: Icon(
                RegExp(r'\.html?$', caseSensitive: false).hasMatch(uri.path)
                    ? LucideIcons.externalLink
                    : LucideIcons.file,
                size: 18,
              ),
              label: Text(uri.pathSegments.last),
            ),
      ],
    );
  }
}

/// One piece of a reply as [AssistantText] renders it. [fenced] pieces (a
/// fenced code block, a table) render whole and are not measured; a
/// [heading] piece is set larger, with room around it.
typedef ReplyBlock = ({String text, int level, bool fenced, bool heading});

final _listItem = RegExp(r'^([-*+]|\d+[.)])\s');

/// The reply's pieces, blank lines dropped, each with the space above it
/// (board ui-polish-1209): none above the first; 14 above a heading and 4
/// under it; 12 for a blank line; 6 between list items; 4 between lines the
/// reply only broke.
List<(ReplyBlock, double)> replyRhythm(List<ReplyBlock?> blocks) {
  final out = <(ReplyBlock, double)>[];
  ReplyBlock? previous;
  var blank = false;
  for (final block in blocks) {
    if (block == null) {
      blank = true;
      continue;
    }
    final double gap;
    if (previous == null) {
      gap = 0;
    } else if (block.heading) {
      gap = 14;
    } else if (previous.heading) {
      gap = 4;
    } else if (blank) {
      gap = 12;
    } else if (_listItem.hasMatch(block.text) &&
        _listItem.hasMatch(previous.text)) {
      gap = 6;
    } else {
      gap = 4;
    }
    out.add((block, gap));
    previous = block;
    blank = false;
  }
  return out;
}

/// An unordered list's bullet: a 6 pt dot centred on the first line.
class _Dot extends StatelessWidget {
  const _Dot(this.words);
  final TextStyle words;

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      children: [
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: (words.color ?? Nova.text).withValues(alpha: .72),
              shape: BoxShape.circle,
            ),
          ),
        ),
      ],
    ),
    textAlign: TextAlign.center,
    style: words,
  );
}

/// The reply's lines as rendered pieces: null for a blank line, a whole
/// fenced code block or table as one piece, and every other line on its own with its
/// heading mark and indentation dropped. Rendered alone, an indented line
/// would read as a code block; its indentation becomes a nesting [level]
/// instead.
List<ReplyBlock?> replyBlocks(String text) {
  final blocks = <ReplyBlock?>[];
  final lines = text.split('\n');
  // Indents of the open list items, outermost first.
  final indents = <int>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    // A backtick fence's info string holds no backtick (CommonMark): a line
    // like ```foo``` is inline code, not an opening fence.
    final fence = _fenceOpen.firstMatch(line);
    if (fence != null) {
      // An unclosed fence (mid-stream, say) runs to the end of the reply.
      var end = i + 1;
      while (end < lines.length &&
          !RegExp(
            '^ {0,3}${RegExp.escape(fence[1]![0])}{${fence[1]!.length},}\\s*\$',
          ).hasMatch(lines[end])) {
        end++;
      }
      final last = end < lines.length ? end : lines.length - 1;
      blocks.add((
        text: lines.sublist(i, last + 1).join('\n'),
        level: 0,
        fenced: true,
        heading: false,
      ));
      i = last;
      continue;
    }
    // A table (a row of cells, then its delimiter row) renders whole, up to
    // the first line without a cell break.
    if (i + 1 < lines.length &&
        line.contains('|') &&
        _tableDelimiter.hasMatch(lines[i + 1])) {
      var end = i + 2;
      while (end < lines.length &&
          lines[end].trim().isNotEmpty &&
          lines[end].contains('|') &&
          !_fenceOpen.hasMatch(lines[end])) {
        end++;
      }
      blocks.add((
        text: lines.sublist(i, end).join('\n'),
        level: 0,
        fenced: true,
        heading: false,
      ));
      indents.clear();
      i = end - 1;
      continue;
    }
    if (line.trim().isEmpty) {
      blocks.add(null);
      continue;
    }
    final indent = line
        .substring(0, line.length - line.trimLeft().length)
        .replaceAll('\t', '    ')
        .length;
    final body = line.trimLeft();
    while (indents.isNotEmpty && indents.last > indent) {
      indents.removeLast();
    }
    if (RegExp(r'^([-*+]|\d+[.)])\s').hasMatch(body)) {
      if (indents.isEmpty || indents.last < indent) indents.add(indent);
    } else if (indent == 0) {
      indents.clear();
    }
    final heading = RegExp(r'^#{1,6} +').hasMatch(body);
    blocks.add((
      text: body.replaceFirst(RegExp(r'^#{1,6} +'), ''),
      level: indent == 0 || indents.isEmpty ? 0 : indents.length - 1,
      fenced: false,
      heading: heading,
    ));
  }
  return blocks;
}

/// A line opening a fenced code block. A backtick fence's info string holds
/// no backtick (CommonMark): a line like ```foo``` is inline code.
final _fenceOpen = RegExp(r'^ {0,3}(`{3,}(?=[^`]*$)|~{3,})');

/// A GFM table's delimiter row: `---`, `:--`, `--:` cells split by `|`.
final _tableDelimiter = RegExp(
  r'^ {0,3}(?=[^|]*\|)\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$',
);

/// Code that wraps in the reply card instead of scrolling sideways.
class _WrappedCode extends MarkdownElementBuilder {
  @override
  // Typed wider than markdown's own Text node: that package is not a direct
  // dependency here.
  Widget? visitText(Object text, TextStyle? preferredStyle) => Padding(
    padding: const EdgeInsets.all(8),
    child: Text(
      ((text as dynamic).text as String).replaceFirst(RegExp(r'\n$'), ''),
      style: preferredStyle,
      softWrap: true,
    ),
  );
}
