import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../mcp/qq_docs_files.dart';
import 'components.dart';
import 'nova_notice.dart';
import 'motion.dart';
import 'theme.dart';

/// One Tencent Docs file a reply links to (board doc-link-card).
final class DocLink {
  const DocLink(this.uri, this.kind, {this.name, this.created = false});
  final Uri uri;

  /// The first path segment: doc, sheet, form, slide, ...
  final String kind;

  /// The file's name as a tool reported it (or the markdown link's words);
  /// null when neither said.
  final String? name;

  /// NearSide created it in this run.
  final bool created;
}

/// A file link: a known kind of document and an id, so the home page,
/// search or a space never count.
final docLinkPattern = RegExp(
  r'''https://docs\.qq\.com/([a-z]+)/(?:page/)?[A-Za-z0-9]{8,}[^\s`<>"\[\]，。；！？、（）)]*''',
);

/// The Tencent Docs files in [text], in order, each once.
List<DocLink> docLinks(String text) {
  final seen = <String>{};
  final links = <DocLink>[];
  for (final match in docLinkPattern.allMatches(text)) {
    final raw = match[0]!.replaceFirst(RegExp(r"[.,;:!?'*_~]+$"), '');
    final uri = Uri.tryParse(raw);
    if (uri == null || !seen.add(QqDocsFiles.key(uri))) continue;
    // [name](url): the words the reply gave the link, unless they are the
    // address again; else a bold name on its line or the line above.
    final titled =
        RegExp(
          r'\[([^\]\n]{1,120})\]\(<?' + RegExp.escape(match[0]!),
        ).firstMatch(text)?[1]?.trim() ??
        _boldNear(text, match.start);
    links.add(
      DocLink(
        uri,
        match[1]!,
        name:
            QqDocsFiles.nameOf(uri) ??
            (titled == null || titled.contains('://') ? null : titled),
        created: QqDocsFiles.createdNow(uri),
      ),
    );
  }
  return links;
}

String? _boldNear(String text, int at) {
  final lineStart = text.lastIndexOf('\n', at == 0 ? 0 : at - 1) + 1;
  final before = text.substring(lineStart, at);
  final above = lineStart == 0
      ? ''
      : text.substring(
          text.lastIndexOf('\n', lineStart - 2) + 1,
          lineStart - 1,
        );
  for (final line in [before, above]) {
    final bold = RegExp(
      r'\*\*([^*\n]{1,120})\*\*',
    ).firstMatch(line)?[1]?.trim();
    if (bold != null && bold.isNotEmpty && !bold.contains('://')) return bold;
  }
  return null;
}

({IconData icon, Color color, String zh, String en}) _kind(String kind) =>
    switch (kind) {
      'doc' => (
        icon: LucideIcons.fileText,
        color: const Color(0xff2f6bf5),
        zh: '文档',
        en: 'Doc',
      ),
      'sheet' => (
        icon: LucideIcons.sheet,
        color: const Color(0xff1fa35b),
        zh: '表格',
        en: 'Sheet',
      ),
      'smartsheet' => (
        icon: LucideIcons.layoutList,
        color: const Color(0xff0aa39a),
        zh: '智能表格',
        en: 'Smart sheet',
      ),
      'aio' || 'smartcanvas' => (
        icon: LucideIcons.notebookText,
        color: const Color(0xff0aa39a),
        zh: '智能文档',
        en: 'Smart doc',
      ),
      'form' => (
        icon: LucideIcons.clipboardCheck,
        color: const Color(0xff7a5af5),
        zh: '收集表',
        en: 'Form',
      ),
      'slide' => (
        icon: LucideIcons.presentation,
        color: const Color(0xfff2802e),
        zh: '幻灯片',
        en: 'Slides',
      ),
      'mind' => (
        icon: LucideIcons.network,
        color: const Color(0xffd84a8b),
        zh: '思维导图',
        en: 'Mind map',
      ),
      'flowchart' => (
        icon: LucideIcons.workflow,
        color: const Color(0xffd84a8b),
        zh: '流程图',
        en: 'Flowchart',
      ),
      _ => (
        icon: LucideIcons.fileText,
        color: const Color(0xff656e79),
        zh: '腾讯文档',
        en: 'Tencent Docs',
      ),
    };

/// The files under a reply: a small Tencent Docs mark, then one row each,
/// five at most until "N more" is pressed.
class DocLinksCard extends StatefulWidget {
  const DocLinksCard(this.links, {super.key});
  final List<DocLink> links;

  static const shown = 5;

  @override
  State<DocLinksCard> createState() => _DocLinksCardState();
}

class _DocLinksCardState extends State<DocLinksCard> {
  bool _all = false;

  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';
  String t(String zh, String en) => _zh ? zh : en;

  @override
  Widget build(BuildContext context) {
    final words = DefaultTextStyle.of(context).style.copyWith(letterSpacing: 0);
    final links = widget.links;
    final rest = links.length - DocLinksCard.shown;
    final shown = _all || rest <= 0
        ? links
        : links.take(DocLinksCard.shown).toList();
    return Container(
      key: const ValueKey('docLinks'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Nova.inset,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
            child: Row(
              children: [
                AppIconTile.appIcon('assets/connectors/qqdocs.png', size: 18),
                const SizedBox(width: 8),
                Text(
                  t('腾讯文档', 'Tencent Docs'),
                  style: words.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Nova.tertiary,
                  ),
                ),
              ],
            ),
          ),
          for (final (i, link) in shown.indexed) ...[
            if (i > 0)
              Divider(
                height: .5,
                thickness: .5,
                indent: 56,
                color: Nova.separator,
              ),
            _DocRow(link, words),
          ],
          if (!_all && rest > 0) ...[
            Divider(
              height: .5,
              thickness: .5,
              indent: 56,
              color: Nova.separator,
            ),
            _Pressable(
              key: const ValueKey('docLinks.more'),
              label: t('还有 $rest 篇', '$rest more'),
              onTap: () => setState(() => _all = true),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(56, 12, 12, 12),
                child: Text(
                  t('还有 $rest 篇', '$rest more'),
                  style: words.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Nova.accent,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DocRow extends StatelessWidget {
  const _DocRow(this.link, this.words);
  final DocLink link;
  final TextStyle words;

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    String t(String a, String b) => zh ? a : b;
    final kind = _kind(link.kind);
    final type = t(kind.zh, kind.en);
    final known = link.name != null;
    // The card's header already says Tencent Docs: an unknown name shows
    // as the kind of file alone.
    final title = link.name ?? type;
    final big = MediaQuery.textScalerOf(context).scale(15) > 20;
    return _Pressable(
      key: ValueKey('docLink.${QqDocsFiles.key(link.uri)}'),
      label: [
        title,
        type,
        if (link.created) t('新建', 'new'),
        t('在腾讯文档中打开', 'opens in Tencent Docs'),
      ].join(t('，', ', ')),
      onTap: () => _open(context, link.uri, zh),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 38),
          child: Row(
            children: [
              AppIconTile.symbol(kind.icon, color: kind.color, size: 32),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: title,
                        children: [
                          if (link.created)
                            WidgetSpan(
                              alignment: PlaceholderAlignment.middle,
                              child: Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  start: 6,
                                ),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Nova.ok.withValues(alpha: .14),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    t('新建', 'New'),
                                    style: words.copyWith(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: Nova.ok,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      maxLines: big ? null : 1,
                      overflow: big ? null : TextOverflow.ellipsis,
                      style: words.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                        color: Nova.text,
                      ),
                    ),
                    Text(
                      known ? type : 'docs.qq.com',
                      style: words.copyWith(
                        fontSize: 13,
                        height: 1.35,
                        color: Nova.tertiary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(LucideIcons.chevronRight, size: 18, color: Nova.tertiary),
            ],
          ),
        ),
      ),
    );
  }

  /// docs.qq.com links open the Tencent Docs app when it is installed and
  /// the web page otherwise.
  static Future<void> _open(BuildContext context, Uri uri, bool zh) async {
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (opened || !context.mounted) return;
    NovaFloatingNotice.show(
      context,
      title: zh ? '没能打开这篇腾讯文档。' : 'Couldn’t open this Tencent Docs file.',
      tone: NovaNoticeTone.error,
    );
  }
}

/// A row that darkens while pressed and reads as one button.
class _Pressable extends StatefulWidget {
  const _Pressable({
    super.key,
    required this.label,
    required this.onTap,
    required this.child,
  });
  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    excludeSemantics: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapCancel: () => setState(() => _pressed = false),
      onTapUp: (_) => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: NovaMotion.press,
        curve: NovaMotion.standard,
        color: _pressed
            ? Nova.text.withValues(alpha: .06)
            : const Color(0x00000000),
        child: widget.child,
      ),
    ),
  );
}
