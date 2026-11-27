const _preferredHosts = {'zh': 'modelscope.cn', 'en': 'huggingface.co'};

bool _isChineseLocale(String language) =>
    language.toLowerCase().startsWith('zh');

/// Chinese interfaces start at ModelScope (reachable from mainland China),
/// English/global ones at Hugging Face; the others stay as fallbacks in catalog order.
List<String> orderSources(List<String> sources, String language) {
  final host = _preferredHosts[_isChineseLocale(language) ? 'zh' : 'en']!;
  bool preferred(String source) {
    final name = Uri.parse(source).host;
    return name == host || name.endsWith('.$host');
  }

  return [
    ...sources.where(preferred),
    ...sources.where((source) => !preferred(source)),
  ];
}
