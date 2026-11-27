/// A write to the user's GitHub or Notion, put in words for the confirm
/// card: what happens where, the full text that will be sent, and the verb
/// on the button. Where it goes is always taken from the arguments that
/// will run, never from a label the model chose; [pageTitle] is the title
/// Notion itself gave that page, shown with the id it belongs to.
typedef ConnectorApproval = ({String title, String preview, String verb});

ConnectorApproval? connectorApproval(
  String tool,
  Map<String, dynamic> args,
  String language, {
  String? pageTitle,
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  String s(String key) {
    final value = args[key];
    return value is String ? value.trim() : '';
  }

  // The whole text, scrollable in the dialog; only a runaway length is cut.
  // A page by the name Notion gave it; the bare id only when none came.
  String page(String raw) => pageTitle == null || pageTitle.isEmpty
      ? raw
      : t('「$pageTitle」', '“$pageTitle”');

  String full(String text) =>
      text.length > 4000 ? '${text.substring(0, 4000)}…' : text;

  return switch (tool) {
    'github.create_issue' => (
      title: t('在 ${s('repo')} 新建 issue？', 'Open an issue in ${s('repo')}?'),
      preview: [
        s('title'),
        if (s('body').isNotEmpty) full(s('body')),
      ].join('\n\n'),
      verb: t('新建', 'Open'),
    ),
    'github.comment' => (
      title: t('在 ${s('target')} 发表评论？', 'Comment on ${s('target')}?'),
      preview: full(s('body')),
      verb: t('评论', 'Comment'),
    ),
    'notion.append' => (
      title: t('追加到这个 Notion 页面？', 'Add to this Notion page?'),
      preview: [
        t('页面：${page(s('page'))}', 'Page: ${page(s('page'))}'),
        full(s('content')),
      ].join('\n\n'),
      verb: t('追加', 'Add'),
    ),
    'notion.create_page' => (
      title: t(
        '在 Notion 新建页面「${s('title')}」？',
        'Create the Notion page “${s('title')}”?',
      ),
      preview: [
        s('parent').isEmpty
            ? t('位置：你的私人页面', 'Where: your private pages')
            : t('放在：${page(s('parent'))}', 'Under: ${page(s('parent'))}'),
        if (s('content').isNotEmpty) full(s('content')),
      ].join('\n\n'),
      verb: t('新建', 'Create'),
    ),
    _ => null,
  };
}
