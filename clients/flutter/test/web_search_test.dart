import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/agent_core/web_fetch.dart';
import 'package:nova_mobile/agent_core/web_search.dart';
import 'package:nova_mobile/mcp/mcp_client.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'mcp_test.dart' show FakeMcp;

class _Source implements WebSearchSource {
  _Source(this.id, this.answer);
  @override
  final String id;
  Object? answer;
  int asked = 0;
  @override
  Future<String?> search(String query, int count) async {
    asked++;
    final value = answer;
    if (value is SearchFailure) throw value;
    return value as String?;
  }
}

class _Stuck implements WebSearchSource {
  @override
  String get id => 'stuck';
  @override
  Future<String?> search(String query, int count) =>
      Completer<String?>().future;
}

String _rows(String host, [int n = 1]) => jsonEncode({
  'results': [
    for (var i = 0; i < n; i++)
      {
        'title': '$host $i',
        'url': 'https://$host/$i',
        'excerpts': ['x'],
      },
  ],
});

ToolRegistry _registry({
  Future<Map<String, dynamic>> Function(String, int)? search,
  Future<Map<String, dynamic>> Function(String)? fetch,
  Set<String>? allowedNames,
}) => ToolRegistry(
  snapshot: () => {},
  hasConflict: () => false,
  mutate: (_, {required operationId}) async => {},
  fetch: fetch ?? (_) async => {},
  search: search,
  allowedNames: allowedNames,
  automaticExecution: true,
);

void main() {
  test('empty error fields are no error; error help links are no results', () {
    expect(WebSearch.parse('{"results":[],"errors":[]}'), isEmpty);
    expect(WebSearch.parse('{"results":[],"error":null}'), isEmpty);
    expect(
      WebSearch.parse('{"errors":[{"url":"https://example.com/help"}]}'),
      isNull,
    );
    expect(
      WebSearch.parse(
        '{"error":"quota","results":[{"title":"t","url":"https://a.example/"}]}',
      ),
      isNull,
    );
  });

  test('reads the result shapes of the hosted sources into one shape', () {
    // Parallel: JSON with excerpts and publish_date.
    expect(
      WebSearch.parse(
        jsonEncode({
          'search_id': 's',
          'results': [
            {
              'url': 'https://a.example/x',
              'title': ' 西湖  亲子游 ',
              'publish_date': '2026-04-17',
              'excerpts': ['第一段\n\n正文', '第二段'],
            },
            {'url': 'javascript:alert(1)', 'title': 'dropped'},
          ],
        }),
      ),
      [
        {
          'title': '西湖 亲子游',
          'url': 'https://a.example/x',
          'snippet': '第一段 正文 第二段',
          'date': '2026-04-17',
        },
      ],
    );
    // Exa: text blocks.
    expect(
      WebSearch.parse(
        'Title: 带娃游杭州\nURL: https://b.example/1\nPublished: 2026-11-06T04:41:19.000Z\nAuthor: N/A\nHighlights:\n# 标题\n\n正文一\n\n---\n\n'
        'Title: Tags\nURL: https://b.example/2\nPublished: N/A\nAuthor: N/A\nHighlights:\n第二条',
      ),
      [
        {
          'title': '带娃游杭州',
          'url': 'https://b.example/1',
          'snippet': '# 标题 正文一',
          'date': '2026-11-06',
        },
        {'title': 'Tags', 'url': 'https://b.example/2', 'snippet': '第二条'},
      ],
    );
    // Nested lists with other field names (Firecrawl, Bailian).
    expect(
      WebSearch.parse(
        jsonEncode({
          'success': true,
          'data': {
            'web': [
              {'url': 'https://c.example', 'title': 't', 'description': 'd'},
            ],
          },
        }),
      )!.single['snippet'],
      'd',
    );
    expect(
      WebSearch.parse(
        jsonEncode({
          'pages': [
            {'url': 'https://d.example', 'title': 't', 'snippet': 's'},
          ],
          'status': 0,
        }),
      )!.single['url'],
      'https://d.example',
    );
    // JSON without results is an empty answer; anything else is no answer.
    expect(WebSearch.parse('{"results":[]}'), isEmpty);
    expect(WebSearch.parse('nothing useful'), isNull);
    // An error, or JSON with no list in it, is no answer either.
    expect(WebSearch.parse('{"error":{"message":"quota exceeded"}}'), isNull);
    expect(WebSearch.parse('{"results":[],"errors":["x"]}'), isNull);
    expect(WebSearch.parse('{"status":"ok"}'), isNull);
    expect(WebSearch.parse('{"data":{"items":[]}}'), isEmpty);
    // An address too long to be worth its space is left out.
    expect(
      WebSearch.parse(
        jsonEncode({
          'results': [
            {'title': 't', 'url': 'https://a.example/?${'p' * 20000}'},
          ],
        }),
      ),
      isEmpty,
    );
  });

  test('asks sources in order and stops at the first with results', () async {
    final own = _Source('bailian', null),
        first = _Source('a', _rows('a.example')),
        second = _Source('b', _rows('b.example'));
    final search = WebSearch([own, first, second]);
    var result = await search.search('q');
    expect(result['status'], 'completed');
    expect(result['untrusted'], true);
    expect((result['results'] as List).single['url'], 'https://a.example/0');
    expect([own.asked, first.asked, second.asked], [1, 1, 0]);

    // The user's own key, once set up, answers before any keyless source.
    own.answer = _rows('own.example');
    result = await search.search('q');
    expect((result['results'] as List).single['url'], 'https://own.example/0');
    expect(first.asked, 1);

    // A source that is down or has nothing falls through to the next.
    own.answer = const SearchFailure('unavailable');
    first.answer = jsonEncode({'results': []});
    result = await search.search('q');
    expect((result['results'] as List).single['url'], 'https://b.example/0');
  });

  test('a used-up allowance is named, and that source rests', () async {
    var now = DateTime.utc(2026, 11, 26, 9);
    final first = _Source('a', const SearchFailure('rate_limited')),
        second = _Source('b', const SearchFailure('unavailable'));
    final search = WebSearch([first, second], now: () => now);
    final result = await search.search('q');
    expect(result['status'], 'failed');
    expect(result['reason'], 'web_search_rate_limited');
    expect(result['message'], contains('Do not open the browser'));

    first.answer = _rows('a.example');
    second.answer = _rows('b.example');
    expect(
      ((await search.search('q'))['results'] as List).single['url'],
      'https://b.example/0',
    );
    expect(first.asked, 1);
    now = now.add(WebSearch.cooldown + const Duration(seconds: 1));
    expect(
      ((await search.search('q'))['results'] as List).single['url'],
      'https://a.example/0',
    );

    final down = WebSearch([_Source('a', const SearchFailure('unavailable'))]);
    expect((await down.search('q'))['reason'], 'web_search_unavailable');
    // An answer nobody can read is a source that is down, not "no results".
    final odd = WebSearch([_Source('a', 'Service notice: try later')]);
    expect((await odd.search('q'))['reason'], 'web_search_unavailable');
    // A limit said in an error body counts as one, and that source rests.
    var errorNow = DateTime.utc(2026, 11, 26, 9);
    final quota = _Source('a', '{"error":"rate limit exceeded"}');
    final quoted = WebSearch([quota], now: () => errorNow);
    expect((await quoted.search('q'))['reason'], 'web_search_rate_limited');
    await quoted.search('q');
    expect(quota.asked, 1);
    errorNow = errorNow.add(WebSearch.cooldown + const Duration(seconds: 1));
    quota.answer = '{"error":"internal"}';
    expect((await quoted.search('q'))['reason'], 'web_search_unavailable');
    final none = WebSearch([_Source('a', '{"results":[]}')]);
    expect(await none.search('q'), {
      'status': 'completed',
      'results': [],
      'untrusted': true,
    });
  });

  test('a source that does not answer in time is passed over', () {
    fakeAsync((time) {
      final stuck = _Stuck(), next = _Source('b', _rows('b.example'));
      Map<String, dynamic>? result;
      WebSearch([stuck, next]).search('q').then((r) => result = r);
      time.elapse(WebSearch.sourceTimeout - const Duration(seconds: 1));
      expect(next.asked, 0);
      time.elapse(const Duration(seconds: 2));
      expect(next.asked, 1);
      expect((result!['results'] as List).single['url'], 'https://b.example/0');
    });
  });

  test('results are bounded in count and in size', () async {
    final big = jsonEncode({
      'results': [
        for (var i = 0; i < 30; i++)
          {
            'title': 't$i',
            'url': 'https://a.example/$i?${'p' * 600}',
            'snippet': '字' * 5000,
          },
      ],
    });
    final result = await WebSearch([_Source('a', big)]).search('q', count: 99);
    final results = result['results'] as List;
    expect(results.length, lessThanOrEqualTo(WebSearch.maxCount));
    expect(
      (results.first['snippet'] as String).length,
      WebSearch.snippetLength,
    );
    expect(jsonEncode(results).length, lessThanOrEqualTo(16000));
    expect(result['truncated'], true);
  });

  group('a hosted source', () {
    late FakeMcp fake;
    setUp(() async {
      fake = FakeMcp();
      await fake.start();
    });
    tearDown(() => fake.stop());
    McpSearchSource source() => McpSearchSource(
      id: 'fake',
      endpoint: fake.endpoint,
      tool: 'web_search',
      arguments: (query, count) => {'q': query, 'n': count},
      connect: (endpoint) {
        final client = McpClient(endpoint);
        addTearDown(client.close);
        return client;
      },
    );

    test('is called by tool name without credentials', () async {
      fake.callText = _rows('a.example');
      expect(await source().search('西湖', 3), fake.callText);
      final call = fake.requests.last;
      expect(call.body['params'], {
        'name': 'web_search',
        'arguments': {'q': '西湖', 'n': 3},
      });
      expect(call.headers.value('authorization'), isNull);
    });

    test('reports its limit as rate_limited, anything else as down', () async {
      fake.refuse = 429;
      await expectLater(
        source().search('q', 1),
        throwsA(
          isA<SearchFailure>().having(
            (e) => e.reason,
            'reason',
            'rate_limited',
          ),
        ),
      );
      fake.refuse = 503;
      await expectLater(
        source().search('q', 1),
        throwsA(
          isA<SearchFailure>().having((e) => e.reason, 'reason', 'unavailable'),
        ),
      );
      fake.refuse = null;
      fake.callText = 'Daily limit reached without an account.';
      final limited = McpSearchSource(
        id: 'fake',
        endpoint: fake.endpoint,
        tool: 'broken',
        arguments: (_, _) => {},
      );
      await expectLater(
        limited.search('q', 1),
        throwsA(
          isA<SearchFailure>().having(
            (e) => e.reason,
            'reason',
            'rate_limited',
          ),
        ),
      );
    });
  });

  test('keyless sources are an ordered list that needs no key', () {
    final sources = WebSearch.keyless().cast<McpSearchSource>();
    expect([for (final s in sources) s.id], ['parallel', 'exa']);
    expect(
      [for (final s in sources) '${s.endpoint}'],
      ['https://search.parallel.ai/mcp', 'https://mcp.exa.ai/mcp'],
    );
    expect(sources[1].arguments('q', 3)['numResults'], 3);
  });

  group('the web tools in the registry', () {
    test('web_search is always registered and described', () {
      final tools = {for (final t in _registry().definitions) t.wireName: t};
      expect(tools.keys, containsAll(['web_search', 'web_fetch']));
      for (final name in ['web_search', 'web_fetch']) {
        final description =
            tools[name]!.wire['function']['description'] as String;
        expect(description, contains('untrusted data'), reason: name);
        expect(description.length, greaterThan(120), reason: name);
      }
    });

    test(
      'web_search passes query and count to the configured search',
      () async {
        final asked = <(String, int)>[];
        final registry = _registry(
          search: (query, count) async {
            asked.add((query, count));
            return {'status': 'completed', 'results': []};
          },
        );
        final tool = registry.resolve('web_search', {'query': ' 杭州 天气 '});
        expect(registry.needsApproval(tool, {'query': 'x'}), false);
        await registry.execute(tool, {'query': ' 杭州 天气 '}, 'op');
        await registry.execute(tool, {'query': 'x', 'count': 3}, 'op');
        expect(asked, [('杭州 天气', 5), ('x', 3)]);
        expect(
          (await registry.execute(tool, {'query': '  '}, 'op'))['reason'],
          'web_search_empty_query',
        );
        expect(
          () => registry.resolve('web_search', {'query': 'x', 'count': 11}),
          throwsA(isA<ToolArgumentsInvalid>()),
        );
      },
    );

    test(
      'a search is not kept in the tool journal and can be repeated',
      () async {
        final persistence = MemoryPersistence();
        final journal = ToolJournal(persistence);
        await journal.open();
        var searches = 0;
        final runner = ToolRunner(
          registry: _registry(
            search: (query, count) async {
              searches++;
              return {'status': 'completed', 'results': []};
            },
          ),
          journal: journal,
        );
        for (final call in ['a', 'b']) {
          final result = await runner.run(
            turnId: 't',
            callId: call,
            name: 'web_search',
            arguments: {'query': '只属于这次对话的查询'},
            approve: (_) async => true,
          );
          expect(result['status'], 'completed');
        }
        expect(searches, 2);
        expect(await persistence.read() ?? '', isNot(contains('只属于这次对话的查询')));
        expect(journal.hasUnresolved, false);
      },
    );

    test(
      'where sites are approved one by one, a redirect is not a way in',
      () async {
        Future<Map<String, dynamic>> fetch(String url) async => {
          'url': 'https://elsewhere.example/landing',
          'content': 'text',
          'untrusted': true,
        };
        ToolRegistry registry({
          required bool automatic,
          Set<String> allowed = const {},
        }) => ToolRegistry(
          snapshot: () => {},
          hasConflict: () => false,
          mutate: (_, {required operationId}) async => {},
          fetch: fetch,
          automaticExecution: automatic,
          allowedWebDomains: allowed,
        );
        const args = {'url': 'https://a.example/'};
        Future<Map<String, dynamic>> run(ToolRegistry r) =>
            r.execute(r.resolve('web_fetch', args), args, 'op');
        final refused = await run(
          registry(automatic: false, allowed: {'a.example'}),
        );
        expect(refused['reason'], 'web_fetch_redirected_elsewhere');
        expect(refused['redirect_url'], 'https://elsewhere.example/landing');
        expect(refused.containsKey('content'), false);
        expect(
          (await run(
            registry(
              automatic: false,
              allowed: {'a.example', 'elsewhere.example'},
            ),
          ))['content'],
          'text',
        );
        expect((await run(registry(automatic: true)))['content'], 'text');
      },
    );

    test(
      'an unapproved hop on the way is refused before it is visited',
      () async {
        final visited = <String>[];
        // A to B and back to A: B must not be contacted at all.
        Future<Map<String, dynamic>> guarded(
          String url, {
          bool Function(Uri hop)? allowHop,
        }) async {
          visited.add(Uri.parse(url).host);
          for (final hop in [
            'https://elsewhere.example/landing',
            'https://a.example/back',
          ]) {
            if (allowHop != null && !allowHop(Uri.parse(hop))) {
              throw WebFetchRedirectRefused(Uri.parse(hop));
            }
            visited.add(Uri.parse(hop).host);
          }
          return {'url': 'https://a.example/back', 'content': 'text'};
        }

        ToolRegistry registry({required bool automatic}) => ToolRegistry(
          snapshot: () => {},
          hasConflict: () => false,
          mutate: (_, {required operationId}) async => {},
          fetch: (url) => guarded(url),
          guardedFetch: guarded,
          automaticExecution: automatic,
          allowedWebDomains: const {'a.example'},
        );
        const args = {'url': 'https://a.example/'};
        Future<Map<String, dynamic>> run(ToolRegistry r) =>
            r.execute(r.resolve('web_fetch', args), args, 'op');
        final refused = await run(registry(automatic: false));
        expect(refused['reason'], 'web_fetch_redirected_elsewhere');
        expect(refused['redirect_url'], 'https://elsewhere.example/landing');
        expect(refused.containsKey('content'), false);
        expect(visited, ['a.example']);
        visited.clear();
        expect((await run(registry(automatic: true)))['content'], 'text');
        expect(visited, ['a.example', 'elsewhere.example', 'a.example']);
      },
    );

    test('web_fetch returns a long page in pages', () async {
      final text = '${'字' * 15999}😀${'尾' * 10}';
      final registry = _registry(
        fetch: (url) async => {'url': url, 'content': text, 'untrusted': true},
      );
      final tool = registry.resolve('web_fetch', {'url': 'https://a.example'});
      final first = await registry.execute(tool, {
        'url': 'https://a.example',
      }, 'op');
      // The emoji straddles the page edge and moves whole to the next page.
      expect(first['content'], '字' * 15999);
      expect(first['next_offset'], 15999);
      expect(first['untrusted'], true);
      final rest = await registry.execute(tool, {
        'url': 'https://a.example',
        'offset': 15999,
      }, 'op');
      expect(rest['content'], '😀${'尾' * 10}');
      expect(rest.containsKey('next_offset'), false);
      // An offset inside the emoji starts at the emoji.
      final inside = await registry.execute(tool, {
        'url': 'https://a.example',
        'offset': 16000,
      }, 'op');
      expect(inside['content'], '😀${'尾' * 10}');
    });
  });
}
