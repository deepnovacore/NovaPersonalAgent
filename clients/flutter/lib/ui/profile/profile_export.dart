import 'dart:convert';

import 'profile_view.dart';

/// The profile as Markdown: what the page shows, in full. Forgotten items
/// and items still inside their undo window are already left out of [view].
String profileMarkdown(ProfileView view, {String language = 'zh'}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final lines = <String>['# ${t('关于我', 'About me')}'];
  void section(String title, Iterable<String> rows) {
    final list = rows.where((row) => row.trim().isNotEmpty).toList();
    if (list.isEmpty) return;
    lines
      ..add('')
      ..add('## $title')
      ..add('')
      ..addAll(list);
  }

  if (view.about case final about?) {
    lines
      ..add('')
      ..add(about.text);
  }
  section(t('工作', 'Work'), [
    for (final item in view.workItems)
      '- ${ProfileView.workLine(item, english: language != 'zh')}',
  ]);
  section(t('兴趣', 'Interests'), [
    for (final item in view.interests)
      item.text.isEmpty
          ? '- ${item.title}'
          : '- ${item.title}${t('：', ': ')}${item.text}',
  ]);
  // The same keywords the page shows, not the whole list behind them.
  section(t('关键词', 'Keywords'), [
    if (view.coreTags.isNotEmpty)
      view.coreTags.map((item) => item.title).join(t('、', ', ')),
  ]);
  for (final (kind, title) in [
    ('preference', t('偏好', 'Preferences')),
    ('fact', t('事实', 'Facts')),
  ]) {
    section(title, [
      for (final item in view.memory)
        if (item.kind == kind) '- ${item.text}',
    ]);
  }
  return '${lines.join('\n')}\n';
}

/// The profile as JSON, for tools and scripts.
String profileJson(ProfileView view) {
  Map<String, dynamic> item(ProfileItem item) => {
    'title': item.title,
    if (item.text.isNotEmpty) 'text': item.text,
    if (item.addedAt != null) 'added_at': item.addedAt,
  };
  return const JsonEncoder.withIndent('  ').convert({
    'about': view.about?.text,
    'about_author': view.about == null
        ? null
        : view.about!.author == ProfileAuthor.you
        ? 'you'
        : 'nova',
    'work': view.work == null ? <String>[] : view.work!.text.split('\n'),
    'interests': [for (final entry in view.interests) item(entry)],
    'keywords': [for (final entry in view.keywords) entry.title],
    'memory': [
      for (final entry in view.memory)
        {
          'kind': entry.kind,
          'text': entry.text,
          if (entry.addedAt != null) 'added_at': entry.addedAt,
        },
    ],
  });
}
