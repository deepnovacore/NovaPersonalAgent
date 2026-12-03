import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'theme.dart';
import 'tight_bubble.dart';
import 'nova_notice.dart';

/// The Swift client strips heading markers and renders each line separately.
class AssistantText extends StatelessWidget {
  const AssistantText(
    this.text, {
    super.key,
    this.onArtifactLink,
    this.showFileLinks = true,
  });
  final String text;

  /// Off in the chat, which shows [fileLinks] as cards under the bubble.
  final bool showFileLinks;

  /// Opens a workspace URL/path or a legacy artifact ID inside Nova.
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

  /// Amap links in the reply, each offered as one tap into the Amap app: its
  /// web links (which fall back to a web page without the app) and the
  /// `amapuri://` links Amap's own navigation tool returns.
  List<Uri> get mapLinks {
    final links = <String, Uri>{};
    for (final match in RegExp(
      // Only Amap's map actions: never its web view or mini programs.
      r'''(https://uri\.amap\.com/(navigation|marker)|amapuri://(route/plan|route|navi|poi/detail|viewMap)/?)\?[^\s`<>"\[\]，。；！？、（）)]+''',
    ).allMatches(text)) {
      final uri = Uri.tryParse(match[0]!);
      if (uri != null) links.putIfAbsent(match[0]!, () => uri);
    }
    return links.values.take(3).toList();
  }

  @override
  Widget build(BuildContext context) {
    // The words take the caller's text style (the reply card sets 16 pt),
    // never Material's default body size or its extra letter spacing.
    final words = DefaultTextStyle.of(context).style.copyWith(letterSpacing: 0);
    // Set by a reply card that measured its paragraphs (see ReplyBubble).
    final widths = ReplyParagraphWidths.of(context);
    var paragraph = 0;
    Widget sized(Widget body) {
      final at = paragraph++;
      if (widths == null || at >= widths.length) return body;
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widths[at]),
        child: body,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in text.split('\n'))
          if (line.trim().isEmpty)
            // A blank line is a paragraph break.
            const SizedBox(height: 6)
          else
            sized(
              MarkdownBody(
                data: line.replaceFirst(RegExp(r'^#{1,6} +'), ''),
                // Code stands out from the reply card around it.
                styleSheet: MarkdownStyleSheet(
                  p: words,
                  listBullet: words,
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
                          (uri.scheme.isEmpty &&
                              uri.path.startsWith('/workspace/'))) &&
                      onArtifactLink != null) {
                    await onArtifactLink!(href!);
                    return;
                  }
                  if (uri != null &&
                      ['https', 'http', 'mailto'].contains(uri.scheme)) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                },
              ),
            ),
        for (final uri in mapLinks)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: FilledButton.tonalIcon(
              onPressed: () => _openMap(context, uri),
              icon: const Icon(LucideIcons.navigation, size: 18),
              label: Text(
                uri.path == '/navigation' || uri.host == 'navi'
                    ? (Localizations.localeOf(context).languageCode == 'zh'
                          ? '用高德导航'
                          : 'Navigate with Amap')
                    : (Localizations.localeOf(context).languageCode == 'zh'
                          ? '在高德地图中查看'
                          : 'Open in Amap'),
              ),
            ),
          ),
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

/// Opens a map link; says so when nothing on the phone could open it.
Future<void> _openMap(BuildContext context, Uri uri) async {
  var opened = false;
  try {
    opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {}
  if (opened || !context.mounted) return;
  final zh = Localizations.localeOf(context).languageCode == 'zh';
  NovaFloatingNotice.show(
    context,
    title: zh
        ? '没能打开高德地图。装好高德后再点一次。'
        : 'Couldn’t open Amap. Install it and tap again.',
    tone: NovaNoticeTone.error,
  );
}
