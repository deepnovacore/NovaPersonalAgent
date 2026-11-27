import 'package:flutter/material.dart';

import '../connectors/notion/notion_connector.dart' show notionPageId;

/// A write to the user's GitHub or Notion, put in words for the confirm
/// card: what happens where, the full text that will be sent, and the verb
/// on the button. Where it goes is always taken from the arguments that
/// will run, never from a label the model chose; [pageTitle] is the title
/// Notion itself gave that page, shown with the id it belongs to.
///
/// [clipAt] is where the card cuts a text longer than [connectorPreviewLimit]
/// (null when nothing is cut); [preview] always holds the whole text, which is
/// what will be sent. [warning] is an extra line above the text.
typedef ConnectorApproval = ({
  String title,
  String preview,
  String verb,
  int? clipAt,
  String? warning,
});

const connectorPreviewLimit = 4000;

ConnectorApproval? connectorApproval(
  String tool,
  Map<String, dynamic> args,
  String language, {
  String? pageTitle,
  bool priorUnknown = false,
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  String s(String key) {
    final value = args[key];
    return value is String ? value.trim() : '';
  }

  // A page by the name Notion gave it, with the id it belongs to; the raw
  // text only when no title came.
  String page(String raw) => pageTitle == null || pageTitle.isEmpty
      ? (notionPageId(raw) ?? raw)
      : t(
          '「$pageTitle」(${notionPageId(raw) ?? raw})',
          '“$pageTitle” (${notionPageId(raw) ?? raw})',
        );

  // [lead] lines, then the long text last; the card shows the first
  // [connectorPreviewLimit] characters of it and offers the rest.
  ConnectorApproval card(
    String title,
    List<String> lead,
    String long,
    String verb,
    String service,
  ) {
    final head = lead.join('\n\n');
    final preview = long.isEmpty
        ? head
        : head.isEmpty
        ? long
        : '$head\n\n$long';
    return (
      title: title,
      preview: preview,
      verb: verb,
      clipAt: long.length > connectorPreviewLimit
          ? preview.length - long.length + connectorPreviewLimit
          : null,
      warning: priorUnknown
          ? t(
              '上次可能已经发出了，建议先去 $service 看一眼再确认。',
              'The last attempt may already have gone through. Check $service before confirming.',
            )
          : null,
    );
  }

  return switch (tool) {
    'github.create_issue' => card(
      t('在 ${s('repo')} 新建 issue？', 'Open an issue in ${s('repo')}?'),
      [s('title')],
      s('body'),
      t('新建', 'Open'),
      'GitHub',
    ),
    'github.comment' => card(
      t('在 ${s('target')} 发表评论？', 'Comment on ${s('target')}?'),
      const [],
      s('body'),
      t('评论', 'Comment'),
      'GitHub',
    ),
    'notion.append' => card(
      t('追加到这个 Notion 页面？', 'Add to this Notion page?'),
      [t('页面：${page(s('page'))}', 'Page: ${page(s('page'))}')],
      s('content'),
      t('追加', 'Add'),
      'Notion',
    ),
    'notion.create_page' => card(
      t(
        '在 Notion 新建页面「${s('title')}」？',
        'Create the Notion page “${s('title')}”?',
      ),
      [
        if (s('parent').isEmpty)
          t('位置：你的私人页面', 'Where: your private pages')
        else if (notionPageId(s('parent')) == null)
          // The call will create a draft; the card must not name a parent.
          t(
            '位置：私人草稿（没找到你说的父页面）',
            'Where: private draft (couldn’t find that parent page)',
          )
        else
          t('放在：${page(s('parent'))}', 'Under: ${page(s('parent'))}'),
      ],
      s('content'),
      t('新建', 'Create'),
      'Notion',
    ),
    _ => null,
  };
}

/// The text a write will send, cut at [ConnectorApproval.clipAt] with a
/// tappable line for the rest.
class ConnectorPreviewText extends StatefulWidget {
  const ConnectorPreviewText({
    super.key,
    required this.card,
    required this.language,
  });
  final ConnectorApproval card;
  final String language;

  @override
  State<ConnectorPreviewText> createState() => _ConnectorPreviewTextState();
}

class _ConnectorPreviewTextState extends State<ConnectorPreviewText> {
  var _all = false;

  @override
  Widget build(BuildContext context) {
    final card = widget.card, clip = card.clipAt;
    final cut = clip != null && !_all;
    final hidden = clip == null ? 0 : card.preview.length - clip;
    final zh = widget.language == 'zh';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(cut ? card.preview.substring(0, clip) : card.preview),
        if (cut)
          InkWell(
            key: const ValueKey('approval.more'),
            onTap: () => setState(() => _all = true),
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                zh
                    ? '还有 $hidden 字未显示，点开看全文'
                    : '$hidden more characters not shown — tap to see all',
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          ),
      ],
    );
  }
}
