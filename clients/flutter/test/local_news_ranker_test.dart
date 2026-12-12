import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/personal/local_news.dart';
import 'package:nova_mobile/personal/news_ranker.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

const source = NewsSource(
  'fixture',
  'Public feed',
  'https://example.com/rss',
  'en',
);
const rss =
    '<rss><channel>'
    '<item><title>Voice models get faster</title><link>https://example.com/a</link><description>Latency halves</description><pubDate>Mon, 19 Oct 2026 10:00:00 GMT</pubDate></item>'
    '<item><title>Local football results</title><link>https://example.com/b</link><description>Scores</description><pubDate>Mon, 19 Oct 2026 11:00:00 GMT</pubDate></item>'
    '</channel></rss>';
final now = DateTime.utc(2026, 10, 19, 12);

void main() {
  LocalNews make() => LocalNews(
    MemoryLifePersistence(),
    sources: const [source],
    language: 'en',
    fetcher: (_) async => rss,
    now: () => now,
  );

  test('a model score orders the page where no keyword matches', () async {
    final news = make();
    await news.open();
    // "AI" appears in neither article: keywords alone rank nothing.
    await news.configure({
      'enabled': true,
      'explore': false,
      'interests': ['AI'],
    });
    news.ranker = (interests, articles, _) async => [
      for (final a in articles)
        {
          'id': a['id'],
          'matches': [
            if ('${a['title']}'.startsWith('Voice'))
              {'interest_id': interests.single['id'], 'score': 0.9},
          ],
          'reason': '',
        },
    ];
    await news.refresh();
    final items = (news.snapshot()['items'] as List).cast<Map>();
    expect(items.first['title'], 'Voice models get faster');
    expect(news.snapshot()['rank_error'], isNull);
    news.dispose();
  });

  test(
    'a failing model leaves the keyword ranking and a reason code',
    () async {
      final news = make();
      await news.open();
      await news.configure({
        'enabled': true,
        'explore': false,
        'interests': ['football'],
      });
      news.ranker = (_, _, _) async =>
          throw const ModelRequestFailure('http', status: 401);
      await news.refresh();
      expect(news.snapshot()['rank_error'], 'key_rejected');
      final items = (news.snapshot()['items'] as List).cast<Map>();
      expect(
        items.first['title'],
        'Local football results',
        reason: 'keywords still rank',
      );
      news.dispose();
    },
  );

  test('model answers are checked against the excerpt and the interests', () {
    final interests = [
      {'id': 'i1', 'text': 'AI'},
    ];
    final articles = [
      {'id': 'a', 'title': 'Voice models', 'summary': 'Faster'},
    ];
    expect(
      validateNewsScores(
        '{"scores":[{"id":"a","matches":[{"interest_id":"i1","score":0.8,"quote":"Voice models"}],"reason":"相关"}]}',
        interests,
        articles,
      ).single['matches'],
      [
        {'interest_id': 'i1', 'score': 0.8},
      ],
    );
    for (final bad in [
      '{"scores":[{"id":"a","matches":[{"interest_id":"i1","score":0.8,"quote":"not in text"}]}]}',
      '{"scores":[{"id":"a","matches":[{"interest_id":"zz","score":0.8,"quote":"Voice"}]}]}',
      '{"scores":[]}',
      'no json',
    ]) {
      expect(
        () => validateNewsScores(bad, interests, articles),
        throwsFormatException,
        reason: bad,
      );
    }
    expect(newsRankReason(const FormatException('x')), 'invalid_response');
    expect(
      newsRankReason(const ModelRequestFailure('http', status: 402)),
      'quota_exhausted',
    );
  });

  test('a profile change mid-request aborts it and reports nothing', () async {
    final news = make();
    await news.open();
    await news.configure({
      'enabled': true,
      'explore': false,
      'interests': ['AI'],
    });
    final started = Completer<void>();
    var aborted = false;
    news.ranker = (interests, articles, scope) async {
      started.complete();
      await scope.aborted;
      aborted = true;
      expect(scope.current(), isFalse);
      throw const ModelRequestFailure('http', status: 401);
    };
    final run = news.refresh();
    await started.future;
    await news.configure({'enabled': false, 'explore': false, 'interests': []});
    await run;
    expect(aborted, isTrue);
    expect(
      news.snapshot()['rank_error'],
      isNull,
      reason: 'an obsolete profile reports nothing',
    );
    news.dispose();
  });

  test(
    'turning news off while feeds load sends nothing to the model',
    () async {
      final gate = Completer<String>();
      final news = LocalNews(
        MemoryLifePersistence(),
        sources: const [source],
        language: 'en',
        fetcher: (_) => gate.future,
        now: () => now,
      );
      await news.open();
      await news.configure({
        'enabled': true,
        'explore': false,
        'interests': ['AI'],
      });
      var calls = 0;
      news.ranker = (_, a, _) async {
        calls++;
        return [];
      };
      final run = news.refresh();
      await Future<void>.delayed(Duration.zero);
      await news.configure({
        'enabled': false,
        'explore': false,
        'interests': ['AI'],
      });
      gate.complete(rss);
      await run;
      expect(calls, 0);
      news.dispose();
    },
  );

  test('writes stay under the size the cache is read back at', () async {
    final store = MemoryLifePersistence();
    final feed =
        '<rss><channel>${[for (var n = 0; n < 400; n++) '<item><title>Item $n</title><link>https://example.com/$n</link><pubDate>Mon, 19 Oct 2026 10:00:00 GMT</pubDate></item>'].join()}</channel></rss>';
    final first = LocalNews(
      store,
      sources: const [source],
      language: 'en',
      fetcher: (_) async => feed,
      now: () => now,
    );
    await first.open();
    await first.refresh();
    final id = ((first.snapshot()['items'] as List).first as Map)['id'];
    await first.action({'action': 'save', 'id': id, 'value': true});
    first.dispose();
    // Grown past the bound by an older build.
    final state = jsonDecode((await store.read())!) as Map;
    for (final item in (state['items'] as List).cast<Map>()) {
      item['summary'] = 'z' * 30000;
    }
    await store.write(jsonEncode(state));
    expect(
      utf8.encode((await store.read())!).length,
      greaterThan(4 * 1024 * 1024),
    );
    final news = LocalNews(
      store,
      sources: const [source],
      language: 'en',
      now: () => now,
    );
    await news.open();
    expect(news.error, isNull, reason: 'still read');
    await news.action({'action': 'read', 'id': id, 'value': true});
    final raw = (await store.read())!;
    expect(utf8.encode(raw).length, lessThanOrEqualTo(4 * 1024 * 1024));
    final saved = ((jsonDecode(raw) as Map)['items'] as List).where(
      (a) => a['saved'] == true,
    );
    expect(saved.map((a) => a['id']), [id], reason: 'saved articles are kept');
    news.dispose();
  });

  test('a quote must come from the title or the summary themselves', () {
    expect(
      () => validateNewsScores(
        '{"scores":[{"id":"a","matches":[{"interest_id":"i1","score":0.8,"quote":"\\n"}]}]}',
        [
          {'id': 'i1', 'text': 'AI'},
        ],
        [
          {'id': 'a', 'title': 'Voice models', 'summary': 'Faster'},
        ],
      ),
      throwsFormatException,
    );
    expect(
      newsRankReason(const AgentFailure('model_output_limit')),
      'invalid_response',
    );
  });

  test('a truncated Responses answer skips only its batch', () {
    expect(
      newsRankReason(
        const ModelRequestFailure(
          'model_response_failed',
          body: '{"type":"response.incomplete"}',
        ),
      ),
      'invalid_response',
    );
  });

  test('turning news off clears an earlier ranking failure', () async {
    final news = make();
    await news.open();
    await news.configure({
      'enabled': true,
      'explore': false,
      'interests': ['AI'],
    });
    news.ranker = (_, _, _) async =>
        throw const ModelRequestFailure('http', status: 401);
    await news.refresh();
    expect(news.snapshot()['rank_error'], 'key_rejected');
    await news.configure({'enabled': false, 'explore': false, 'interests': []});
    expect(news.snapshot()['rank_error'], isNull);
    news.dispose();
  });
}
