import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';
import '../agent_core/html_text.dart';
import 'local_life.dart';
import 'news_ranker.dart';
import '../sync/background_owner.dart';

part 'local_news_sources.g.dart';

class NewsSource {
  const NewsSource(this.id, this.name, this.url, this.language);
  final String id, name, url, language;
}

String _language(String value) =>
    value.toLowerCase().startsWith('zh') ? 'zh-CN' : 'en';
String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

String? newsArticleUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      value.length > 4096 ||
      !['http', 'https'].contains(uri.scheme) ||
      uri.userInfo.isNotEmpty ||
      uri.host.isEmpty ||
      !uri.host.contains('.') ||
      uri.host.endsWith('.') ||
      uri.host.toLowerCase() == 'localhost' ||
      uri.host.toLowerCase().endsWith('.localhost') ||
      uri.host.toLowerCase().endsWith('.local') ||
      InternetAddress.tryParse(uri.host) != null ||
      RegExp(r'^\d+(?:\.\d+)*$').hasMatch(uri.host)) {
    return null;
  }
  final query = <String, dynamic>{
    for (final entry in uri.queryParametersAll.entries)
      if (!entry.key.toLowerCase().startsWith('utm_')) entry.key: entry.value,
  };
  return uri
      .replace(
        queryParameters: query.isEmpty ? null : query,
        query: query.isEmpty ? '' : null,
        fragment: '',
      )
      .toString()
      .replaceFirst(RegExp(r'[?#]+$'), '');
}

String _plain(String value, int limit) =>
    String.fromCharCodes(htmlToText(value).runes.take(limit));

DateTime? _published(String raw, DateTime now) {
  // Public RSS feeds may pad the separator before their numeric UTC offset.
  raw = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  DateTime? date = DateTime.tryParse(raw);
  if (date == null) {
    try {
      date = HttpDate.parse(raw);
    } catch (_) {
      // RSS commonly uses numeric offsets, which HttpDate intentionally omits.
      final match = RegExp(
        r'^(?:[A-Za-z]{3},\s*)?(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+(\d{2}):(\d{2})(?::(\d{2}))?\s+([+-])(\d{2})(\d{2})$',
      ).firstMatch(raw.trim());
      if (match != null) {
        const months = [
          'jan',
          'feb',
          'mar',
          'apr',
          'may',
          'jun',
          'jul',
          'aug',
          'sep',
          'oct',
          'nov',
          'dec',
        ];
        final month = months.indexOf(match[2]!.toLowerCase()) + 1;
        if (month > 0) {
          final offset =
              (int.parse(match[8]!) * 60 + int.parse(match[9]!)) *
              (match[7] == '+' ? 1 : -1);
          date = DateTime.utc(
            int.parse(match[3]!),
            month,
            int.parse(match[1]!),
            int.parse(match[4]!),
            int.parse(match[5]!),
            int.parse(match[6] ?? '0'),
          ).subtract(Duration(minutes: offset));
        }
      }
    }
  }
  return date != null && !date.isAfter(now.add(const Duration(minutes: 5)))
      ? date.toUtc()
      : null;
}

List<Map<String, dynamic>> parseNewsFeed(
  String xml,
  NewsSource source,
  DateTime now,
) {
  if (utf8.encode(xml).length > 1024 * 1024) {
    throw const FormatException('feed_too_large');
  }
  try {
    var depth = 0;
    for (final event in parseEvents(xml)) {
      if (event is XmlDoctypeEvent) throw const FormatException('feed_doctype');
      if (event is XmlStartElementEvent &&
          !event.isSelfClosing &&
          ++depth > 32) {
        throw const FormatException('feed_depth');
      }
      if (event is XmlEndElementEvent) depth--;
    }
    final document = XmlDocument.parse(xml);
    if (![
      'rss',
      'feed',
      'rdf',
    ].contains(document.rootElement.name.local.toLowerCase())) {
      throw const FormatException('invalid_feed');
    }
    final rows = <String, Map<String, dynamic>>{};
    for (final element
        in document.descendants
            .whereType<XmlElement>()
            .where(
              (e) => ['item', 'entry'].contains(e.name.local.toLowerCase()),
            )
            .take(200)) {
      String field(List<String> keys) {
        for (final key in keys) {
          final found = element.childElements
              .where((e) => e.name.local.toLowerCase() == key)
              .firstOrNull;
          if (found != null) return found.innerText;
        }
        return '';
      }

      final links = element.childElements.where((e) => e.name.local == 'link');
      final link = links
          .where(
            (e) =>
                e.getAttribute('href') != null &&
                [null, '', 'alternate'].contains(e.getAttribute('rel')),
          )
          .firstOrNull;
      final url = newsArticleUrl(link?.getAttribute('href') ?? field(['link']));
      final title = _plain(field(['title']), 300);
      if (url == null || title.isEmpty) continue;
      final summary = _plain(
        field(['description', 'summary', 'encoded', 'content']),
        1500,
      );
      final id = _digest(url);
      rows[id] = {
        'id': id,
        'source_id': source.id,
        'source_name': source.name,
        'title': title,
        'summary': summary,
        'url': url,
        'published_at': _published(
          field(['pubdate', 'published', 'updated', 'date']),
          now,
        )?.toIso8601String(),
        'first_seen': now.toUtc().toIso8601String(),
        'content_hash': _digest('$title\n$summary'),
      };
    }
    return rows.values.toList();
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('invalid_feed');
  }
}

/// Device-owned public news; it never reads or writes personal Profile data.
class LocalNews extends ChangeNotifier {
  LocalNews(
    this.persistence, {
    List<NewsSource>? sources,
    String language = 'zh-CN',
    this.fetcher,
    DateTime Function()? now,
  }) : sources = sources ?? publicNewsSources,
       _languageCode = _language(language),
       _now = now ?? DateTime.now;
  final LifePersistence persistence;
  final List<NewsSource> sources;
  final Future<String> Function(NewsSource)? fetcher;
  final DateTime Function() _now;
  static const refreshInterval = Duration(minutes: 15);
  String _languageCode;
  final _clients = <HttpClient>{};
  Map<String, dynamic> _state = {
    'version': 1,
    'items': <dynamic>[],
    'sources': <String, dynamic>{},
    'enabled': true,
    'explore': true,
    'interests': <dynamic>[],
    'profile_version': 0,
  };
  Future<void>? _run;
  Future<void> _tail = Future.value();
  Timer? _timer;
  bool ready = false, _disposed = false, _foreground = false;
  String? error;

  /// Scores new articles with a model; null, or failing, leaves the keyword
  /// match in charge. Set by the app once the model settings exist.
  NewsRanker? ranker;

  /// Why the last ranking round failed (runtime reason codes); null while it
  /// works or no model is set. The page still ranks by keywords meanwhile.
  String? rankError;

  static const _cacheLimit = 4 * 1024 * 1024;

  /// Completed when the profile being ranked changes, or on dispose: stops
  /// the model request in flight.
  Completer<void> _rankAbort = Completer<void>();
  void _abortRanking() {
    if (!_rankAbort.isCompleted) _rankAbort.complete();
    _rankAbort = Completer<void>();
  }

  List<NewsSource> get _sources =>
      sources.where((s) => s.language == _languageCode).toList();
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> open() async {
    if (ready) return;
    try {
      final raw = await persistence.read();
      if (raw != null) {
        // Writes stay under [_cacheLimit]; a larger cache from before that
        // bound is still read (and trimmed on the next write) up to twice it.
        if (utf8.encode(raw).length > 2 * _cacheLimit) {
          throw const FormatException('cache_too_large');
        }
        final parsed = jsonDecode(raw);
        if (parsed is! Map ||
            parsed['version'] != 1 ||
            parsed['items'] is! List ||
            parsed['sources'] is! Map ||
            (parsed['items'] as List).length > 500) {
          throw const FormatException('invalid_cache');
        }
        for (final item in parsed['items'] as List) {
          if (item is! Map ||
              [
                'id',
                'source_id',
                'title',
                'summary',
                'url',
                'first_seen',
                'content_hash',
              ].any((k) => item[k] is! String) ||
              newsArticleUrl(item['url']) == null ||
              item['saved'] is! bool ||
              item['read'] is! bool) {
            throw const FormatException('invalid_cache');
          }
        }
        final interests = parsed['interests'];
        if (parsed.containsKey('interests') &&
            (interests is! List ||
                interests.length > 8 ||
                interests.any(
                  (i) =>
                      i is! Map ||
                      i['text'] is! String ||
                      (i['text'] as String).trim().isEmpty ||
                      (i['text'] as String).length > 100 ||
                      i['weight'] is! num ||
                      i['weight'] < 0 ||
                      i['weight'] > 2,
                ))) {
          throw const FormatException('invalid_cache');
        }
        if ((parsed.containsKey('enabled') && parsed['enabled'] is! bool) ||
            (parsed.containsKey('explore') && parsed['explore'] is! bool) ||
            (parsed.containsKey('profile_version') &&
                (parsed['profile_version'] is! int ||
                    parsed['profile_version'] < 0))) {
          throw const FormatException('invalid_cache');
        }
        _state = {..._state, ...Map<String, dynamic>.from(parsed)};
      }
    } catch (_) {
      error = 'cache_unavailable';
    }
    if (_disposed) return;
    ready = true;
    _notify();
  }

  Future<void> _change(void Function(Map<String, dynamic>) change) {
    final next = _tail.then((_) async {
      if (_disposed) return;
      final state = jsonDecode(jsonEncode(_state)) as Map<String, dynamic>;
      change(state);
      var encoded = jsonEncode(state);
      // Stay under what open() accepts, or the next launch would discard the
      // whole cache (saved articles included): the oldest unsaved go first.
      while (utf8.encode(encoded).length > _cacheLimit) {
        final items = (state['items'] as List).cast<Map>();
        final drop = items.lastIndexWhere((a) => a['saved'] != true);
        if (drop < 0) break;
        items.removeAt(drop);
        encoded = jsonEncode(state);
      }
      await persistence.write(encoded);
      if (_disposed) return;
      _state = state;
      _notify();
    });
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<String> _fetch(NewsSource source) async {
    if (fetcher != null) {
      return fetcher!(source).timeout(const Duration(seconds: 20));
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    _clients.add(client);
    try {
      return await (() async {
        var uri = Uri.parse(source.url);
        HttpClientResponse response;
        for (var hops = 0; ; hops++) {
          final request = await client.getUrl(uri);
          request.followRedirects = false;
          request.headers.set(
            'Accept',
            'application/rss+xml, application/atom+xml, application/xml, text/xml',
          );
          request.headers.set('User-Agent', 'NovaPersonalAgent-News/0.3');
          response = await request.close();
          if (!response.isRedirect) break;
          // A feed that moved within its own site is still that feed; a
          // redirect anywhere else, or too many, stays unavailable.
          final location = response.headers.value(HttpHeaders.locationHeader);
          final next = location == null ? null : uri.resolve(location);
          if (hops >= 3 || next == null || !sameNewsSite(uri, next)) {
            // Not followed: the body is never read; closing the client in
            // `finally` drops the connection.
            throw const FormatException('source_unavailable');
          }
          // A redirect body is a few bytes; a long one is not a feed moving.
          var skipped = 0;
          await for (final chunk in response) {
            skipped += chunk.length;
            if (skipped > 64 * 1024) {
              throw const FormatException('source_unavailable');
            }
          }
          uri = next;
        }
        if (response.statusCode != 200 ||
            response.headers.contentType?.mimeType == 'text/html') {
          throw const FormatException('source_unavailable');
        }
        if (response.contentLength > 1024 * 1024) {
          throw const FormatException('feed_too_large');
        }
        final bytes = <int>[];
        await for (final chunk in response) {
          bytes.addAll(chunk);
          if (bytes.length > 1024 * 1024) {
            throw const FormatException('feed_too_large');
          }
        }
        return utf8.decode(bytes);
      })().timeout(const Duration(seconds: 20));
    } finally {
      client.close(force: true);
      _clients.remove(client);
    }
  }

  Future<void> setLanguage(String value) async {
    final next = _language(value);
    if (next == _languageCode) return;
    _languageCode = next;
    _notify();
    if (_foreground) {
      await _run;
      await _refreshIfStale();
    }
  }

  Future<void> setForeground(bool value) async {
    if (_disposed) return;
    _foreground = value;
    _timer?.cancel();
    _timer = null;
    if (!value) return;
    _timer = Timer.periodic(refreshInterval, (_) {
      unawaited(_refreshIfStale());
    });
    await _refreshIfStale();
  }

  Future<void> _refreshIfStale() async {
    if (_disposed || !_foreground || !ready) return;
    if (!BackgroundGate.allows(BackgroundWork.all)) return;
    final statuses = _state['sources'] as Map;
    if (_sources.any((s) {
      final status = statuses[s.id];
      final attempted = status is Map
          ? DateTime.tryParse('${status['last_attempt']}')
          : null;
      return attempted == null ||
          _now().difference(attempted) >= refreshInterval;
    })) {
      await refresh();
    }
  }

  Future<void> refresh() {
    if (_disposed || !ready || _state['enabled'] == false) {
      return Future.value();
    }
    return _run ??= _refresh().whenComplete(() {
      _run = null;
      _notify();
    });
  }

  Future<void> _refresh() async {
    // Yield so the single-flight Future is installed before notifying listeners.
    await Future<void>.delayed(Duration.zero);
    if (_disposed) return;
    _notify();
    error = null;
    // Ranking serves the profile this refresh began with; a change meanwhile
    // (news turned off included) leaves it to the next refresh.
    final version = _state['profile_version'];
    await Future.wait(
      _sources.map((source) async {
        List<Map<String, dynamic>>? rows;
        String? failure;
        try {
          rows = parseNewsFeed(await _fetch(source), source, _now());
        } catch (_) {
          failure = 'source_unavailable';
        }
        if (_disposed) return;
        try {
          await _change((state) {
            final statuses = state['sources'] as Map;
            final prior = statuses[source.id] as Map? ?? {};
            statuses[source.id] = {
              'last_attempt': _now().toUtc().toIso8601String(),
              'last_success': failure == null
                  ? _now().toUtc().toIso8601String()
                  : prior['last_success'],
              'error': failure,
              'count': rows?.length ?? 0,
            };
            if (rows == null) return;
            final items = (state['items'] as List).cast<Map>();
            for (final row in rows) {
              final old = items
                  .where((item) => item['id'] == row['id'])
                  .firstOrNull;
              if (old != null) {
                final changed = old['content_hash'] != row['content_hash'];
                old.addAll(<String, dynamic>{
                  ...row,
                  'first_seen': old['first_seen'],
                  if (changed) 'ranking': null,
                });
              } else {
                items.add({
                  ...row,
                  'saved': false,
                  'read': false,
                  'ranking': null,
                });
              }
            }
            items.sort(_compare);
            final saved = items.where((a) => a['saved'] == true).toList();
            state['items'] = [
              ...saved,
              ...items
                  .where((a) => a['saved'] != true)
                  .take(500 - saved.length),
            ];
          });
        } catch (_) {
          error = 'cache_unavailable';
          _notify();
        }
      }),
    );
    await _rank(version);
  }

  /// Model scores for the newest unranked articles of the current interests:
  /// at most 24 a refresh, 8 to a request. An unusable answer skips its batch;
  /// a provider failure ends the round. Either way the keyword match remains.
  Future<void> _rank(Object? version) async {
    bool current() =>
        !_disposed &&
        _state['enabled'] != false &&
        _state['profile_version'] == version;
    final rank = ranker;
    final interests = (_state['interests'] as List)
        .cast<Map>()
        .where((i) => i['id'] is String)
        .map((i) => {'id': i['id'], 'text': i['text']})
        .toList();
    if (!current()) return;
    if (rank == null || interests.isEmpty) {
      if (rankError != null) {
        rankError = null;
        _notify();
      }
      return;
    }
    final scope = NewsRankScope(current, _rankAbort.future);
    final allowed = _sources.map((s) => s.id).toSet();
    final pending =
        (_state['items'] as List)
            .cast<Map>()
            .where(
              (a) =>
                  allowed.contains(a['source_id']) &&
                  (a['ranking'] as Map?)?['profile_version'] != version &&
                  _now()
                          .difference(
                            DateTime.tryParse(
                                  '${a['published_at'] ?? a['first_seen']}',
                                ) ??
                                _now(),
                          )
                          .inDays <
                      7,
            )
            .toList()
          ..sort(_compare);
    var ranked = false;
    String? failure;
    for (var start = 0; start < pending.length && start < 24; start += 8) {
      if (!current()) return;
      final batch = pending
          .skip(start)
          .take(8)
          .map(
            (a) => <String, dynamic>{
              'id': a['id'],
              'title': a['title'],
              'summary': a['summary'],
              'content_hash': a['content_hash'],
            },
          )
          .toList();
      List<Map<String, dynamic>> scores;
      try {
        scores = await rank(
          interests.cast<Map<String, dynamic>>(),
          batch,
          scope,
        ).timeout(const Duration(seconds: 60));
      } catch (e) {
        if (!current()) return;
        failure = e is TimeoutException
            ? 'provider_unavailable'
            : newsRankReason(e);
        if (failure == 'invalid_response') continue;
        break;
      }
      ranked = true;
      try {
        await _change((state) {
          if (state['profile_version'] != version ||
              state['enabled'] == false) {
            return;
          }
          final items = (state['items'] as List).cast<Map>();
          for (final score in scores) {
            final sent = batch.firstWhere((a) => a['id'] == score['id']);
            final row = items.where((a) => a['id'] == score['id']).firstOrNull;
            if (row == null || row['content_hash'] != sent['content_hash']) {
              continue;
            }
            row['ranking'] = {...score, 'profile_version': version};
          }
        });
      } catch (_) {
        return;
      }
    }
    // Only the profile it ran for may report on ranking.
    if (!current()) return;
    rankError = ranked ? null : failure;
    _notify();
  }

  static int _compare(Map a, Map b) {
    final order = '${b['published_at'] ?? b['first_seen']}'.compareTo(
      '${a['published_at'] ?? a['first_seen']}',
    );
    return order != 0 ? order : '${a['id']}'.compareTo('${b['id']}');
  }

  Future<void> configure(Map<String, dynamic> params) async {
    final raw = params['interests'];
    if (params['enabled'] is! bool ||
        params['explore'] is! bool ||
        raw is! List ||
        raw.length > 8 ||
        raw.any(
          (i) => i is! String || i.trim().isEmpty || i.trim().length > 100,
        )) {
      throw const FormatException('invalid_news_preferences');
    }
    await _change((state) {
      if (params['expected_version'] != null &&
          params['expected_version'] != state['profile_version']) {
        throw StateError('version_conflict');
      }
      final previous = (state['interests'] as List).cast<Map>();
      state['interests'] = raw
          .cast<String>()
          .map((i) => i.trim())
          .toSet()
          .map(
            (text) => {
              'id': _digest(text).substring(0, 16),
              'text': text,
              'weight':
                  previous
                      .where((i) => i['text'] == text)
                      .firstOrNull?['weight'] ??
                  1,
            },
          )
          .toList();
      state['enabled'] = params['enabled'];
      state['explore'] = params['explore'];
      state['profile_version'] = (state['profile_version'] as int) + 1;
    });
    _abortRanking();
    // A failure belongs to the profile it ranked for.
    if (rankError != null) {
      rankError = null;
      _notify();
    }
  }

  Future<void> action(Map<String, dynamic> params) async {
    if (!['read', 'save'].contains(params['action']) ||
        params['id'] is! String ||
        params['value'] is! bool) {
      throw const FormatException('invalid_news_action');
    }
    await _change((state) {
      final items = state['items'] as List;
      final row = items
          .cast<Map>()
          .where((item) => item['id'] == params['id'])
          .firstOrNull;
      if (row == null) throw StateError('article_not_found');
      final key = params['action'] == 'save' ? 'saved' : 'read';
      if (key == 'saved' &&
          params['value'] == true &&
          row[key] != true &&
          items.where((item) => item['saved'] == true).length >= 100) {
        throw StateError('saved_limit_100');
      }
      row[key] = params['value'];
    });
  }

  Map<String, dynamic> snapshot() {
    final allowed = _sources.map((s) => s.id).toSet();
    final items =
        (_state['items'] as List)
            .cast<Map>()
            .where((a) => allowed.contains(a['source_id']))
            .toList()
          ..sort(_compare);
    final interests = (_state['interests'] as List).cast<Map>();
    final version = _state['profile_version'];
    double weight(Map item) {
      final ranking = item['ranking'] as Map?;
      var best = 0.0;
      // A model score for these interests replaces the keyword match.
      if (ranking?['profile_version'] == version) {
        for (final match in (ranking!['matches'] as List? ?? []).cast<Map>()) {
          final interest = interests
              .where((i) => i['id'] == match['interest_id'])
              .firstOrNull;
          if (interest == null) continue;
          final score =
              (match['score'] as num).toDouble() *
              (interest['weight'] as num).toDouble();
          if (score > best) best = score;
        }
        return best;
      }
      for (final interest in interests) {
        final score =
            newsInterestScore(item, '${interest['text']}') *
            (interest['weight'] as num).toDouble();
        if (score > best) best = score;
      }
      return best;
    }

    final fresh = items
        .where(
          (a) =>
              _now()
                  .difference(
                    DateTime.tryParse(
                          '${a['published_at'] ?? a['first_seen']}',
                        ) ??
                        _now(),
                  )
                  .inDays <
              7,
        )
        .toList();
    final ranked = fresh.where((a) => weight(a) > 0).toList()
      ..sort((a, b) {
        double score(Map item) =>
            weight(item) /
            (1 +
                _now()
                        .difference(
                          DateTime.tryParse(
                                '${item['published_at'] ?? item['first_seen']}',
                              ) ??
                              _now(),
                        )
                        .inHours
                        .clamp(0, 168) /
                    24);
        final order = score(b).compareTo(score(a));
        return order != 0 ? order : _compare(a, b);
      });
    final selected = <Map>[],
        counts = <String, int>{},
        exploration = <String>{};
    final sourceCount = fresh.map((a) => a['source_id']).toSet().length;
    final cap = (12 / (sourceCount == 0 ? 1 : sourceCount)).ceil().clamp(2, 5);
    bool add(Map item) {
      final source = '${item['source_id']}';
      if (selected.contains(item) || (counts[source] ?? 0) >= cap) return false;
      selected.add(item);
      counts[source] = (counts[source] ?? 0) + 1;
      return true;
    }

    final slots = _state['explore'] == true && interests.isNotEmpty ? 2 : 0;
    for (final item in ranked) {
      if (selected.length >= 12 - slots) break;
      add(item);
    }
    final queues =
        _sources
            .map(
              (s) =>
                  fresh
                      .where((a) => a['source_id'] == s.id && weight(a) == 0)
                      .toList()
                    ..sort(_compare),
            )
            .where((q) => q.isNotEmpty)
            .toList()
          ..sort((a, b) => _compare(a.first, b.first));
    while (selected.length < 12 && queues.any((q) => q.isNotEmpty)) {
      for (final queue in queues) {
        if (queue.isEmpty || selected.length >= 12) continue;
        final item = queue.removeAt(0);
        if (add(item) && exploration.length < slots) {
          exploration.add('${item['id']}');
        }
      }
    }
    for (final item in ranked) {
      if (selected.length >= 12) break;
      add(item);
    }
    final statuses = _state['sources'] as Map;
    return jsonDecode(
          jsonEncode({
            'enabled': _state['enabled'],
            'explore': _state['explore'],
            'interests': interests,
            'profile_version': _state['profile_version'],
            'mode': interests.isEmpty ? 'timeline' : 'personalized',
            'refreshing': _run != null,
            'error': error,
            'rank_error': rankError,
            'total': items.length,
            'items': selected
                .map(
                  (a) => {
                    ...a,
                    'ranking':
                        (a['ranking'] as Map?)?['profile_version'] ==
                            _state['profile_version']
                        ? a['ranking']
                        : null,
                    'exploration': exploration.contains(a['id']),
                  },
                )
                .toList(),
            'saved':
                (_state['items'] as List)
                    .where((a) => a['saved'] == true)
                    .toList()
                  ..sort((a, b) => _compare(a as Map, b as Map)),
            'sources': _sources
                .map(
                  (s) => {
                    'id': s.id,
                    'name': s.name,
                    'url': s.url,
                    ...?(statuses[s.id] as Map?),
                  },
                )
                .toList(),
          }),
        )
        as Map<String, dynamic>;
  }

  @override
  void dispose() {
    _disposed = true;
    _abortRanking();
    _timer?.cancel();
    for (final client in _clients.toList()) {
      client.close(force: true);
    }
    _clients.clear();
    super.dispose();
  }
}

/// Whether a feed redirect from [from] to [to] stays on the same site: the
/// same host give or take a leading `www.` and the same port, never
/// downgraded from https. An `http` feed may move to `https` on its default
/// port, the usual upgrade.
@visibleForTesting
bool sameNewsSite(Uri from, Uri to) {
  String bare(String host) {
    final lower = host.toLowerCase();
    return lower.startsWith('www.') ? lower.substring(4) : lower;
  }

  final fromScheme = from.scheme.toLowerCase(),
      toScheme = to.scheme.toLowerCase();
  if (bare(from.host) != bare(to.host)) return false;
  // `Uri.port` is the effective port: an absent one reads as the scheme's own.
  if (toScheme == fromScheme) {
    return (toScheme == 'https' || toScheme == 'http') && from.port == to.port;
  }
  return fromScheme == 'http' &&
      toScheme == 'https' &&
      from.port == 80 &&
      to.port == 443;
}

/// How well [item] matches one interest [phrase], from 0 to 1: the whole
/// phrase in the title or summary counts fully, otherwise the share of its
/// words that appear. Ranking and the topic chips use the same measure.
double newsInterestScore(Map item, String phrase) {
  final text = '${item['title']} ${item['summary']}'.toLowerCase();
  final lower = phrase.toLowerCase();
  if (text.contains(lower)) return 1;
  final words = lower
      .split(RegExp(r'[^a-z0-9\u3400-\u9fff]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  return words.isEmpty ? 0 : words.where(text.contains).length / words.length;
}
