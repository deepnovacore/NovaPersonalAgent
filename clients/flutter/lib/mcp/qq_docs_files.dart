import 'dart:convert';

/// The names of Tencent Docs files seen in tool answers this run, by link,
/// and which of them NearSide created. The chat's document card reads them, so
/// a file shows by its real name whatever the reply's words say about it.
final class QqDocsFiles {
  static final _names = <String, String>{};
  static final _created = <String>{};

  /// The tools that make a new file; what they return is marked new.
  static const _creating = {
    'create_smartcanvas_by_mdx',
    'doc.create_with_markdown',
    'create_mind_by_markdown',
    'manage.create_file',
  };

  static final _url = RegExp(r'https://docs\.qq\.com/[^\s"\\<>)\]]+');

  /// A link without its query or fragment: how files are told apart.
  static String key(Uri uri) =>
      'https://docs.qq.com${uri.path.replaceFirst(RegExp(r'/+$'), '')}';

  static String? nameOf(Uri uri) => _names[key(uri)];
  static bool createdNow(Uri uri) => _created.contains(key(uri));

  void _note(String url, String? name, {bool created = false}) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host != 'docs.qq.com') return;
    final k = key(uri);
    final label = name?.trim() ?? '';
    if (label.isNotEmpty && label.length <= 120) _names[k] = label;
    if (created) _created.add(k);
  }

  void _walk(Object? node, bool created) {
    if (node is List) {
      for (final item in node) {
        _walk(item, created);
      }
    } else if (node is Map) {
      final url = node['file_url'] ?? node['url'] ?? node['doc_url'];
      if (url is String) {
        final name = node['file_name'] ?? node['title'] ?? node['name'];
        _note(url, name is String ? name : null, created: created);
      }
      for (final value in node.values) {
        if (value is Map || value is List) _walk(value, created);
      }
    }
  }

  /// Notes what [text] says about files; the text itself is left as is.
  String decorate(String tool, Map<String, dynamic> args, String text) {
    final created = _creating.contains(tool);
    try {
      _walk(jsonDecode(text), created);
    } catch (_) {
      // Not JSON: a created file is still named after what was asked for.
      if (created) {
        final title = args['title'] ?? args['file_name'] ?? args['name'];
        for (final m in _url.allMatches(text)) {
          _note(m[0]!, title is String ? title : null, created: true);
        }
      }
    }
    return text;
  }
}
