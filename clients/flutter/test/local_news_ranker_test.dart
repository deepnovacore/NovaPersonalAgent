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
    news.ranker = (interests, articles) async => [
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
      news.ranker = (_, _) async =>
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
}
