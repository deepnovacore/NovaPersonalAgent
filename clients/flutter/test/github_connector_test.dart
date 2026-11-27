import 'dart:convert';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/connectors/github/github_connector.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/ui/account_connect.dart';
import 'package:nova_mobile/ui/connector_approval.dart';

class _Memory implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
}

typedef _Call = ({
  String method,
  Uri uri,
  Map<String, String> headers,
  Object? json,
  Map<String, String>? form,
});

class _FakeHttp {
  final calls = <_Call>[];
  final List<ConnectorResponse Function(_Call)> replies;
  _FakeHttp(this.replies);
  Future<ConnectorResponse> call(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Object? json,
    Map<String, String>? form,
  }) async {
    final c = (
      method: method,
      uri: uri,
      headers: headers,
      json: json,
      form: form,
    );
    calls.add(c);
    return replies[calls.length - 1](c);
  }
}

ConnectorResponse ok(Object body, [int status = 200]) =>
    (status: status, body: body, headers: null);

GitHubConnector _connected(_FakeHttp http, _Memory memory) {
  memory.value = jsonEncode({'token': 'gho_test', 'login': 'octo'});
  return GitHubConnector(persistence: memory, http: http.call);
}

void main() {
  testWidgets('the code sheet has a real text style, not the yellow fallback', (
    tester,
  ) async {
    final never = Completer<void>();
    final github = GitHubConnector(
      persistence: _Memory(),
      http: _FakeHttp([
        (_) => ok({
          'device_code': 'd',
          'user_code': 'ABCD-1234',
          'expires_in': 900,
          'interval': 5,
        }),
      ]).call,
      sleep: (_) => never.future,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showGitHubConnect(
              context,
              github,
              language: 'zh',
              openLink: (_) async => true,
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    await tester.tap(find.text('go'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final code = find.byKey(const ValueKey('github.user_code'));
    expect(code, findsOneWidget);
    final style = DefaultTextStyle.of(tester.element(code)).style;
    expect(style.decoration, isNot(TextDecoration.underline));
    expect(style.decorationColor, isNot(const Color(0xFFFFFF00)));
    github.cancel();
  });

  test(
    'device flow waits through pending and slow_down, then keeps the token',
    () async {
      final memory = _Memory();
      final slept = <Duration>[];
      final http = _FakeHttp([
        (_) => ok({
          'device_code': 'dev',
          'user_code': 'ABCD-1234',
          'verification_uri': 'https://github.com/login/device',
          'expires_in': 900,
          'interval': 5,
        }),
        (_) => ok({'error': 'authorization_pending'}),
        (_) => ok({'error': 'slow_down', 'interval': 10}),
        (_) => ok({'access_token': 'gho_new', 'token_type': 'bearer'}),
        (c) {
          expect(c.headers['Authorization'], 'Bearer gho_new');
          return ok({'login': 'octo'});
        },
      ]);
      final github = GitHubConnector(
        persistence: memory,
        http: http.call,
        sleep: (d) async => slept.add(d),
      );
      await github.open();
      expect(github.state, AccountState.off);
      expect(github.definitions, isEmpty);
      final code = await github.begin();
      expect(code.userCode, 'ABCD-1234');
      expect(github.state, AccountState.connecting);
      expect(http.calls.first.form!['client_id'], githubClientId);
      expect(await github.finish(code), isTrue);
      expect(slept, [
        const Duration(seconds: 5),
        const Duration(seconds: 5),
        const Duration(seconds: 10),
      ]);
      expect(github.state, AccountState.on);
      expect(github.account, 'octo');
      expect(jsonDecode(memory.value!)['token'], 'gho_new');
      expect(github.definitions.map((e) => e.name), [
        'github.search',
        'github.read',
        'github.create_issue',
        'github.comment',
      ]);
    },
  );

  test('a declined or cancelled sign-in leaves GitHub off', () async {
    final http = _FakeHttp([
      (_) => ok({
        'device_code': 'd',
        'user_code': 'U',
        'expires_in': 900,
        'interval': 1,
      }),
      (_) => ok({'error': 'access_denied'}),
    ]);
    final github = GitHubConnector(
      persistence: _Memory(),
      http: http.call,
      sleep: (_) async {},
    );
    expect(await github.finish(await github.begin()), isFalse);
    expect(github.state, AccountState.off);

    final waiting = GitHubConnector(
      persistence: _Memory(),
      http: _FakeHttp([
        (_) => ok({
          'device_code': 'd',
          'user_code': 'U',
          'expires_in': 900,
          'interval': 1,
        }),
      ]).call,
      sleep: (_) async {},
    );
    final code = await waiting.begin();
    waiting.cancel();
    expect(await waiting.finish(code), isFalse);
    expect(waiting.state, AccountState.off);
  });

  test(
    'issue search is scoped to the user unless the query names a scope',
    () async {
      final http = _FakeHttp([
        (c) {
          expect(c.uri.path, '/search/issues');
          expect(c.uri.queryParameters['q'], 'flaky is:issue involves:octo');
          return ok({
            'total_count': 1,
            'items': [
              {
                'repository_url': 'https://api.github.com/repos/octo/app',
                'number': 7,
                'state': 'open',
                'title': 'Flaky test',
                'user': {'login': 'octo'},
                'updated_at': '2026-11-20T00:00:00Z',
              },
            ],
          });
        },
        (c) {
          expect(c.uri.queryParameters['q'], 'repo:a/b crash is:pr');
          return ok({'total_count': 0, 'items': []});
        },
      ]);
      final github = _connected(http, _Memory());
      await github.open();
      final result = await github.execute('github.search', {
        'kind': 'issues',
        'query': 'flaky',
      });
      expect(result['status'], 'completed');
      expect(result['text'], contains('octo/app#7 [open] Flaky test'));
      await github.execute('github.search', {
        'kind': 'prs',
        'query': 'repo:a/b crash',
      });
    },
  );

  test(
    'a refused token marks the row for signing in again and stops tools',
    () async {
      final memory = _Memory();
      final github = _connected(
        _FakeHttp([
          (_) => ok({'message': 'Bad credentials'}, 401),
        ]),
        memory,
      );
      await github.open();
      final result = await github.execute('github.read', {
        'target': 'octo/app#1',
      });
      expect(result['status'], 'failed');
      expect(result['reason'], 'github_unauthorized');
      expect(github.state, AccountState.broken);
      expect(github.definitions, isEmpty);
      expect(jsonDecode(memory.value!)['broken'], isTrue);
    },
  );

  test('issue numbers are plain positive integers', () {
    for (final bad in [
      'a/b#0',
      'a/b#-1',
      'a/b#012',
      'https://github.com/a/b/issues/0',
      'https://github.com/a/b/pull/-1',
      'https://github.com/a/b/issues/0x10',
    ]) {
      expect(() => parseGitHubTarget(bad), throwsFormatException, reason: bad);
    }
  });

  test('targets: links, short forms and files', () {
    expect(
      parseGitHubTarget('https://github.com/a/b/issues/3'),
      isA<GitHubIssueTarget>(),
    );
    expect(
      (parseGitHubTarget('github.com/a/b/pull/9') as GitHubIssueTarget).number,
      9,
    );
    expect(parseGitHubTarget('a/b#12'), isA<GitHubIssueTarget>());
    expect(parseGitHubTarget('a/b'), isA<GitHubRepoTarget>());
    final file =
        parseGitHubTarget('https://github.com/a/b/blob/main/lib/x.dart')
            as GitHubFileTarget;
    expect((file.path, file.ref), ('lib/x.dart', 'main'));
    expect(
      (parseGitHubTarget('a/b/README.md') as GitHubFileTarget).path,
      'README.md',
    );
    expect(() => parseGitHubTarget('hello'), throwsFormatException);
    expect(parseGitHubTarget('a/.github'), isA<GitHubRepoTarget>());
  });

  test('targets cannot climb out of /repos', () {
    for (final bad in [
      'https://github.com/a/..%2F..%2Fuser%2Femails%23/issues/1',
      'https://github.com/a/..%2F..%2Fuser%2Femails%23',
      'a/..',
      'a/.',
      '../x',
      './x',
      'a/..#1',
      'a%2Fb/c',
      'a/b%2Fc',
      'a/b/../../user',
      'a/b/x/./y',
      'a/b//y',
      'a/b/x%2F..%2Fy',
      'https://github.com/a/b/blob/main/..%2F..%2Fx',
      'https://github.com/a/b/blob/main/x%23y',
      'https://github.com/a/b/blob/main/x%3Fy',
    ]) {
      expect(() => parseGitHubTarget(bad), throwsFormatException, reason: bad);
    }
    final ok =
        parseGitHubTarget('https://github.com/a/b/blob/main/docs/my%20file.md')
            as GitHubFileTarget;
    expect(ok.path, 'docs/my file.md');
  });

  test(
    'requests are built from segments, so nothing is normalised away',
    () async {
      final http = _FakeHttp([
        (_) => ok({
          'number': 1,
          'state': 'open',
          'title': 't',
          'comments': 0,
          'user': {'login': 'x'},
        }),
        (_) => ok('file body'),
      ]);
      final github = _connected(http, _Memory());
      await github.open();
      await github.execute('github.read', {'target': 'a/b#1'});
      await github.execute('github.read', {'target': 'a/b/docs/my file.md'});
      expect(
        http.calls[0].uri.toString(),
        'https://api.github.com/repos/a/b/issues/1',
      );
      expect(
        http.calls[1].uri.toString(),
        'https://api.github.com/repos/a/b/contents/docs/my%20file.md',
      );
      final hostile = await github.execute('github.read', {
        'target': 'https://github.com/a/..%2F..%2Fuser%2Femails%23/issues/1',
      });
      expect(hostile['reason'], 'github_target_invalid');
      expect(http.calls, hasLength(2));
      await expectLater(
        github.execute('github.comment', {
          'target': 'https://github.com/a/..%2F..%2Fuser%2Femails%23/issues/1',
          'body': 'x',
        }),
        completion(containsPair('reason', 'github_target_invalid')),
      );
      final badRepo = await github.execute('github.create_issue', {
        'repo': 'a/..',
        'title': 'x',
      });
      expect(badRepo['reason'], 'github_arguments_invalid');
      expect(http.calls, hasLength(2));
    },
  );

  test('a 2xx body that is not JSON is an invalid response', () async {
    final github = _connected(
      _FakeHttp([(_) => ok('<html>captive portal</html>')]),
      _Memory(),
    );
    await github.open();
    expect(
      (await github.execute('github.read', {'target': 'a/b#1'}))['reason'],
      'github_invalid_response',
    );
    final write = _connected(_FakeHttp([(_) => ok('oops')]), _Memory());
    await write.open();
    expect(
      () => write.execute('github.create_issue', {'repo': 'a/b', 'title': 'x'}),
      throwsA(isA<ConnectorFailure>()),
    );
  });

  test(
    'device flow rides out a few transient failures, then gives up',
    () async {
      ConnectorResponse flaky(_Call _) =>
          throw const ConnectorFailure('unreachable');
      final slept = <Duration>[];
      final code = ok({
        'device_code': 'd',
        'user_code': 'U',
        'expires_in': 900,
        'interval': 5,
      });
      final okFlow = _FakeHttp([
        (_) => code,
        flaky,
        (_) => ok('<html>'),
        (_) => ok({'access_token': 'gho_x'}),
        (_) => ok({'login': 'octo'}),
      ]);
      final github = GitHubConnector(
        persistence: _Memory(),
        http: okFlow.call,
        sleep: (d) async => slept.add(d),
      );
      expect(await github.finish(await github.begin()), isTrue);
      expect(slept, hasLength(3)); // one wait before each poll
      final failing = _FakeHttp([
        (_) => code,
        for (var i = 0; i < 6; i++) flaky,
      ]);
      final giving = GitHubConnector(
        persistence: _Memory(),
        http: failing.call,
        sleep: (_) async {},
      );
      await expectLater(
        giving.finish(await giving.begin()),
        throwsA(isA<ConnectorFailure>()),
      );
      expect(failing.calls, hasLength(1 + 6)); // 5 retried, the 6th rethrown
      expect(giving.state, AccountState.off);
    },
  );

  test(
    'a /user answer without a login is an invalid response, not a crash',
    () async {
      final http = _FakeHttp([
        (_) => ok({
          'device_code': 'd',
          'user_code': 'U',
          'expires_in': 900,
          'interval': 1,
        }),
        (_) => ok({'access_token': 'gho_x'}),
        (_) => ok(<String, Object?>{'id': 1}),
      ]);
      final github = GitHubConnector(
        persistence: _Memory(),
        http: http.call,
        sleep: (_) async {},
      );
      await expectLater(
        github.finish(await github.begin()),
        throwsA(
          isA<ConnectorFailure>().having(
            (e) => e.code,
            'code',
            'invalid_response',
          ),
        ),
      );
    },
  );

  test('github and notion tools are validated like built-in ones', () async {
    final github = _connected(_FakeHttp([]), _Memory());
    await github.open();
    final registry = ToolRegistry(
      snapshot: () => {},
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      automaticExecution: true,
      external: [github],
    );
    expect(
      registry.resolve('github_search', {
        'kind': 'issues',
        'query': 'bug',
        'page': 2,
      }).name,
      'github.search',
    );
    expect(
      registry.resolve('github_create_issue', {
        'repo': 'a/b',
        'title': 't',
        'body': 'b' * 20000,
      }).name,
      'github.create_issue',
    );
    expect(
      () => registry.resolve('github_search', {'kind': 'issues', 'extra': 1}),
      throwsA(isA<ToolArgumentsInvalid>()),
    );
    expect(
      () => registry.resolve('github_comment', {'target': 'a/b#1'}),
      throwsA(isA<ToolArgumentsInvalid>()),
    );
    expect(
      () => registry.resolve('github_search', {'kind': 'nope'}),
      throwsA(isA<ToolArgumentsInvalid>()),
    );
  });

  test('writes are confirmed even where tools run on their own', () async {
    final github = _connected(_FakeHttp([]), _Memory());
    await github.open();
    final registry = ToolRegistry(
      snapshot: () => {},
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      automaticExecution: true,
      external: [github],
    );
    final names = registry.definitions.map((e) => e.name).toSet();
    expect(names, containsAll(['github.search', 'github.create_issue']));
    ToolDefinition tool(String n) =>
        registry.definitions.firstWhere((e) => e.name == n);
    expect(registry.needsApproval(tool('github.search'), {}), isFalse);
    expect(registry.needsApproval(tool('github.create_issue'), {}), isTrue);
    expect(registry.needsApproval(tool('github.comment'), {}), isTrue);
  });

  test('the confirm card says what happens in words', () {
    final card = connectorApproval('github.create_issue', {
      'repo': 'octo/app',
      'title': '朗读偶尔断句',
      'body': '第一行\n第二行',
    }, 'zh')!;
    expect(card.title, '在 octo/app 新建 issue？');
    expect(card.preview, '朗读偶尔断句\n\n第一行\n第二行');
    expect(card.verb, '新建');
    expect(connectorApproval('web.fetch', {}, 'zh'), isNull);
    // Where a Notion write goes comes from the arguments that run, and a
    // malformed argument never breaks the card.
    final notion = connectorApproval('notion.append', {
      'page': 'https://www.notion.so/shared-123',
      'page_title': '私人笔记',
      'content': ['not', 'a', 'string'],
    }, 'zh')!;
    expect(notion.preview, contains('https://www.notion.so/shared-123'));
    expect(notion.title, isNot(contains('私人笔记')));
    expect(
      connectorApproval('notion.create_page', {'title': 'T'}, 'zh')!.preview,
      contains('私人页面'),
    );
    // With the title Notion gave that page, the card names it instead.
    final named = connectorApproval(
      'notion.append',
      {'page': '425e58cd-181f-812d-90a2-d9d44dc5b871', 'content': 'x'},
      'zh',
      pageTitle: '验收页',
    )!;
    expect(named.preview, startsWith('页面：「验收页」'));
    expect(
      named.preview,
      startsWith('页面：「验收页」(425e58cd181f812d90a2d9d44dc5b871)'),
    );
    // No title came: only the id the call really uses, never the model's words.
    final dressed = connectorApproval('notion.append', {
      'page': '安全笔记本 2b9c1f0e8a4d4c1e9f3a0123456789ab',
      'content': 'x',
    }, 'zh')!;
    expect(dressed.preview, contains('2b9c1f0e8a4d4c1e9f3a0123456789ab'));
    expect(dressed.preview, isNot(contains('安全笔记本')));
    expect(
      connectorApproval(
        'notion.append',
        {'page': 'p', 'content': 'x'},
        'en',
        pageTitle: 'Plan',
      )!.preview,
      startsWith('Page: “Plan”'),
    );
  });

  test(
    'the confirm card shows the id, the unsent rest, and where a page really goes',
    () {
      final long = 'x' * 4500;
      final card = connectorApproval('github.comment', {
        'target': 'a/b#1',
        'body': long,
      }, 'zh')!;
      expect(card.preview, long); // what is sent is whole
      expect(card.clipAt, 4000);
      final en = connectorApproval(
        'notion.append',
        {'page': '425e58cd181f812d90a2d9d44dc5b871', 'content': long},
        'en',
        pageTitle: 'Plan',
      )!;
      expect(
        en.preview,
        startsWith('Page: “Plan” (425e58cd181f812d90a2d9d44dc5b871)'),
      );
      expect(en.preview.length - en.clipAt!, 500);
      expect(
        connectorApproval('github.comment', {
          'target': 'a/b#1',
          'body': 'short',
        }, 'zh')!.clipAt,
        isNull,
      );
      final draft = connectorApproval('notion.create_page', {
        'title': 'T',
        'parent': 'nope',
      }, 'zh')!;
      expect(draft.preview, contains('位置：私人草稿（没找到你说的父页面）'));
      expect(draft.preview, isNot(contains('放在')));
      expect(
        connectorApproval('notion.create_page', {
          'title': 'T',
          'parent': 'nope',
        }, 'en')!.preview,
        contains('Where: private draft (couldn’t find that parent page)'),
      );
      expect(card.warning, isNull);
      expect(
        connectorApproval(
          'github.comment',
          {'target': 'a/b#1', 'body': 'x'},
          'zh',
          priorUnknown: true,
        )!.warning,
        '上次可能已经发出了，建议先去 GitHub 看一眼再确认。',
      );
      expect(
        connectorApproval(
          'notion.append',
          {'page': 'p', 'content': 'x'},
          'en',
          priorUnknown: true,
        )!.warning,
        'The last attempt may already have gone through. Check Notion before confirming.',
      );
    },
  );

  testWidgets('a long text is cut on the card and opens in full on tap', (
    tester,
  ) async {
    final card = connectorApproval('github.comment', {
      'target': 'a/b#1',
      'body': 'y' * 4500,
    }, 'en')!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ConnectorPreviewText(card: card, language: 'en'),
          ),
        ),
      ),
    );
    expect(find.text('y' * 4000), findsOneWidget);
    expect(
      find.text('500 more characters not shown — tap to see all'),
      findsOneWidget,
    );
    await tester.ensureVisible(find.byKey(const ValueKey('approval.more')));
    await tester.tap(find.byKey(const ValueKey('approval.more')));
    await tester.pump();
    expect(find.text('y' * 4500), findsOneWidget);
    expect(find.byKey(const ValueKey('approval.more')), findsNothing);
  });

  test('closing the sheet while GitHub answers /user keeps nothing', () async {
    final memory = _Memory();
    late GitHubConnector github;
    final http = _FakeHttp([
      (_) => ok({
        'device_code': 'd',
        'user_code': 'U',
        'expires_in': 900,
        'interval': 1,
      }),
      (_) => ok({'access_token': 'gho_late'}),
      (_) {
        github.cancel(); // the user closed the sheet meanwhile
        return ok({'login': 'octo'});
      },
    ]);
    github = GitHubConnector(
      persistence: memory,
      http: http.call,
      sleep: (_) async {},
    );
    expect(await github.finish(await github.begin()), isFalse);
    expect(github.state, AccountState.off);
    expect(memory.value, isNull);
  });

  test(
    'a write whose answer is lost is thrown, so the journal marks it unknown',
    () async {
      final github = _connected(
        _FakeHttp([(_) => throw const ConnectorFailure('unreachable')]),
        _Memory(),
      );
      await github.open();
      expect(
        () => github.execute('github.create_issue', {
          'repo': 'octo/app',
          'title': 'x',
        }),
        throwsA(isA<ConnectorFailure>()),
      );
      final read = _connected(
        _FakeHttp([(_) => throw const ConnectorFailure('unreachable')]),
        _Memory(),
      );
      await read.open();
      expect(
        (await read.execute('github.read', {'target': 'octo/app'}))['status'],
        'failed',
      );
    },
  );
}
