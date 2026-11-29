/// Preferred hosts per interface language, best first; any host not listed keeps
/// its catalog order after them.
const _preferredHosts = {
  'zh': ['modelscope.cn'],
  // ModelScope is a mainland-China mirror: last outside Chinese, even for a
  // model whose sources lack Hugging Face (voice packs list GitHub instead).
  'en': ['huggingface.co', 'github.com'],
};
const _lastOutsideChinese = 'modelscope.cn';

bool _isChineseLocale(String language) =>
    language.toLowerCase().startsWith('zh');

bool _onHost(String source, String host) {
  final name = Uri.parse(source).host;
  return name == host || name.endsWith('.$host');
}

/// Chinese interfaces start at ModelScope (reachable from mainland China),
/// English/global ones at Hugging Face, then GitHub, with ModelScope last; the
/// others stay as fallbacks in catalog order.
List<String> orderSources(List<String> sources, String language) {
  final chinese = _isChineseLocale(language);
  final hosts = _preferredHosts[chinese ? 'zh' : 'en']!;
  int rank(String source) {
    final index = hosts.indexWhere((host) => _onHost(source, host));
    if (index >= 0) return index;
    if (!chinese && _onHost(source, _lastOutsideChinese)) {
      return hosts.length + 1;
    }
    return hosts.length;
  }

  final indexed = [for (var i = 0; i < sources.length; i++) (i, sources[i])];
  indexed.sort((a, b) {
    final byRank = rank(a.$2).compareTo(rank(b.$2));
    return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
  });
  return [for (final (_, source) in indexed) source];
}
