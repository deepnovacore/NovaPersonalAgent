import 'dart:async';
import 'dart:convert';

import '../mcp/mcp_client.dart';

/// Why one place could not answer: `rate_limited` or `unavailable`.
final class SearchFailure implements Exception {
  const SearchFailure(this.reason);
  final String reason;
  @override
  String toString() => 'SearchFailure($reason)';
}

/// One place `web.search` can ask.
abstract interface class WebSearchSource {
  String get id;

  /// The provider's answer as it sent it, or null when this source is not
  /// set up (no key saved, say). Throws [SearchFailure] when it is set up but
  /// did not answer.
  Future<String?> search(String query, int count);
}

/// A hosted search MCP server that answers without credentials.
final class McpSearchSource implements WebSearchSource {
  McpSearchSource({
    required this.id,
    required this.endpoint,
    required this.tool,
    required this.arguments,
    McpClient Function(Uri endpoint)? connect,
  }) : _connect =
           connect ??
           ((endpoint) =>
               McpClient(endpoint, timeout: const Duration(seconds: 12)));

  @override
  final String id;
  final Uri endpoint;
  final String tool;
  final Map<String, dynamic> Function(String query, int count) arguments;
  final McpClient Function(Uri) _connect;
  McpClient? _client;

  @override
  Future<String?> search(String query, int count) async {
    try {
      final answer = await (_client ??= _connect(
        endpoint,
      )).callTool(tool, arguments(query, count));
      if (!answer.failed) return answer.text;
      throw SearchFailure(
        WebSearch.saysLimited(answer.text) ? 'rate_limited' : 'unavailable',
      );
    } on McpFailure catch (failure) {
      throw SearchFailure(
        failure.code == 'mcp_rate_limited' ? 'rate_limited' : 'unavailable',
      );
    }
  }
}

/// The search behind the `web.search` tool. The model sees one tool; which
/// place answered is not its concern. Sources are asked in order and the
/// first one with results wins.
final class WebSearch {
  WebSearch(this.sources, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  /// Hosted search that the provider offers without an account, limited per
  /// network address. See docs/design/ios-standalone-roadmap.md for how
  /// these were chosen; a gateway channel is one more entry here.
  static List<WebSearchSource> keyless() => [
    McpSearchSource(
      id: 'parallel',
      endpoint: Uri.parse('https://search.parallel.ai/mcp'),
      tool: 'web_search',
      arguments: (query, _) => {
        'objective': query,
        'search_queries': [query],
      },
    ),
    McpSearchSource(
      id: 'exa',
      endpoint: Uri.parse('https://mcp.exa.ai/mcp'),
      tool: 'web_search_exa',
      arguments: (query, count) => {
        'query': query,
        'objective': query,
        'numResults': count,
      },
    ),
  ];

  static final _limited = RegExp(
    r'rate.?limit|too many requests|\b429\b|quota|daily limit|credits',
    caseSensitive: false,
  );

  /// Whether a tool's own error text says its allowance is used up.
  static bool saysLimited(String text) => _limited.hasMatch(text);

  static const resultLength = 16000;
  static const urlLength = 2000;
  static const snippetLength = 1200;
  static const maxCount = 10;

  /// A source that reported its limit is left alone this long.
  static const cooldown = Duration(minutes: 10);

  /// A source slower than this, handshake included, is given up on.
  static const sourceTimeout = Duration(seconds: 12);

  final List<WebSearchSource> sources;
  final DateTime Function() _now;
  final _limitedUntil = <String, DateTime>{};

  Future<Map<String, dynamic>> search(String query, {int count = 5}) async {
    count = count.clamp(1, maxCount);
    var limited = false, answered = false;
    for (final source in sources) {
      if (_limitedUntil[source.id]?.isAfter(_now()) ?? false) {
        limited = true;
        continue;
      }
      final String? raw;
      try {
        raw = await source.search(query, count).timeout(sourceTimeout);
      } on TimeoutException {
        continue;
      } on SearchFailure catch (failure) {
        if (failure.reason == 'rate_limited') {
          limited = true;
          _limitedUntil[source.id] = _now().add(cooldown);
        }
        continue;
      }
      final parsed = raw == null ? null : parse(raw);
      // Not set up, or an answer in no known shape: ask the next one.
      if (parsed == null) {
        if (raw != null && saysLimited(raw)) {
          limited = true;
          _limitedUntil[source.id] = _now().add(cooldown);
        }
        continue;
      }
      answered = true;
      final results = parsed.take(count).toList();
      if (results.isEmpty) continue;
      var truncated = false;
      while (results.length > 1 && jsonEncode(results).length > resultLength) {
        results.removeLast();
        truncated = true;
      }
      return {
        'status': 'completed',
        'results': results,
        if (truncated) 'truncated': true,
        'untrusted': true,
      };
    }
    if (answered) {
      return {'status': 'completed', 'results': const [], 'untrusted': true};
    }
    return {
      'status': 'failed',
      'reason': limited ? 'web_search_rate_limited' : 'web_search_unavailable',
      'message': limited
          ? 'Nothing was searched: the free search allowance is used up for now. Answer from what you already know, say plainly that you could not search just now, and mention once that adding a search key in settings raises the allowance. Do not open the browser to search instead.'
          : 'Nothing was searched: search could not be reached. Answer from what you already know and say that you could not search just now.',
    };
  }

  /// The results in [raw] as `{title, url, snippet, date?}`, or null when it
  /// is in no shape this understands. Understood are a JSON answer holding a
  /// list of results anywhere near its top (an empty list there is no
  /// results; an error, or no list at all, is no answer) and the plain
  /// `Title:` / `URL:` blocks some servers send.
  static List<Map<String, dynamic>>? parse(String raw) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      // Not JSON: read it as text blocks below.
    }
    final results = <Map<String, dynamic>>[];
    void add(Object? title, Object? url, Object? snippet, Object? date) {
      final link = url is String ? Uri.tryParse(url.trim()) : null;
      if (link == null ||
          !const {'http', 'https'}.contains(link.scheme) ||
          '$link'.length > urlLength) {
        return;
      }
      final text = _flat(snippet is List ? snippet.join(' ') : snippet);
      final day = _flat(date);
      results.add({
        'title': _clip(_flat(title), 200),
        'url': '$link',
        'snippet': _clip(text, snippetLength),
        if (day.isNotEmpty && day != 'N/A')
          'date':
              RegExp(r'^\d{4}-\d{2}-\d{2}').stringMatch(day) ?? _clip(day, 40),
      });
    }

    // An error that says something is no answer, whatever else came along.
    if (decoded is Map &&
        (_says(decoded['error']) || _says(decoded['errors']))) {
      return null;
    }
    final rows = _rows(decoded, 0);
    if (rows != null) {
      for (final row in rows.whereType<Map>()) {
        add(
          row['title'] ?? row['name'],
          row['url'] ?? row['link'],
          row['snippet'] ??
              row['description'] ??
              row['excerpts'] ??
              row['highlights'] ??
              row['content'] ??
              row['text'],
          row['date'] ??
              row['publish_date'] ??
              row['published_date'] ??
              row['publishedDate'] ??
              row['published'],
        );
      }
      return results;
    }
    if (decoded is Map && !_hasEmpty(decoded, 0)) return null;
    if (decoded is Map || decoded is List) return results;
    for (final block
        in raw.split(RegExp(r'^Title: ', multiLine: true)).skip(1)) {
      String? field(String name) =>
          RegExp('^$name: (.*)\$', multiLine: true).firstMatch(block)?[1];
      final body = RegExp(
        r'^(?:Highlights|Text|Summary):\s*',
        multiLine: true,
      ).firstMatch(block);
      add(
        block.split('\n').first,
        field('URL'),
        body == null
            ? ''
            : block.substring(body.end).replaceFirst(RegExp(r'\s*---\s*$'), ''),
        field('Published') ?? field('Published Date'),
      );
    }
    return results.isEmpty ? null : results;
  }

  static List? _rows(Object? node, int depth) {
    if (node is List) {
      return node.any(
            (e) => e is Map && (e['url'] is String || e['link'] is String),
          )
          ? node
          : null;
    }
    if (node is Map && depth < 3) {
      for (final MapEntry(:key, :value) in node.entries) {
        // Help links in an error are not results.
        if (_errorKeys.contains(key)) continue;
        final found = _rows(value, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  static const _errorKeys = {'error', 'errors'};

  static bool _says(Object? value) => switch (value) {
    null || false => false,
    String() => value.trim().isNotEmpty,
    List() => value.isNotEmpty,
    Map() => value.isNotEmpty,
    _ => true,
  };

  static bool _hasEmpty(Object? node, int depth) => node is List
      ? node.isEmpty
      : node is Map &&
            depth < 3 &&
            node.entries.any(
              (entry) =>
                  !_errorKeys.contains(entry.key) &&
                  _hasEmpty(entry.value, depth + 1),
            );

  static String _flat(Object? value) =>
      value is String ? value.replaceAll(RegExp(r'\s+'), ' ').trim() : '';

  static String _clip(String value, int length) {
    if (value.length <= length) return value;
    // Never end on half of a surrogate pair.
    final end = (value.codeUnitAt(length - 1) & 0xfc00) == 0xd800
        ? length - 1
        : length;
    return value.substring(0, end);
  }
}
