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

typedef _Call = ({String method, Uri uri, Map<String, String> headers, Object? json, Map<String, String>? form});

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
    final c = (method: method, uri: uri, headers: headers, json: json, form: form);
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
  testWidgets('the code sheet has a real text style, not the yellow fallback', (tester) async {
    final never = Completer<void>();
    final github = GitHubConnector(
      persistence: _Memory(),
      http: _FakeHttp([
        (_) => ok({'device_code': 'd', 'user_code': 'ABCD-1234', 'expires_in': 900, 'interval': 5}),
      ]).call,
      sleep: (_) => never.future,
    );
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showGitHubConnect(context, github, language: 'zh', openLink: (_) async => true),
          child: const Text('go'),
        ),
      ),
    ));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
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

  test('device flow waits through pending and slow_down, then keeps the token', () async {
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
  });

  test('a declined or cancelled sign-in leaves GitHub off', () async {
    final http = _FakeHttp([
      (_) => ok({'device_code': 'd', 'user_code': 'U', 'expires_in': 900, 'interval': 1}),
      (_) => ok({'error': 'access_denied'}),
    ]);
    final github = GitHubConnector(persistence: _Memory(), http: http.call, sleep: (_) async {});
    expect(await github.finish(await github.begin()), isFalse);
    expect(github.state, AccountState.off);

    final waiting = GitHubConnector(
      persistence: _Memory(),
      http: _FakeHttp([
        (_) => ok({'device_code': 'd', 'user_code': 'U', 'expires_in': 900, 'interval': 1}),
      ]).call,
      sleep: (_) async {},
    );
    final code = await waiting.begin();
    waiting.cancel();
    expect(await waiting.finish(code), isFalse);
    expect(waiting.state, AccountState.off);
  });

  test('issue search is scoped to the user unless the query names a scope', () async {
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
    final result = await github.execute('github.search', {'kind': 'issues', 'query': 'flaky'});
    expect(result['status'], 'completed');
    expect(result['text'], contains('octo/app#7 [open] Flaky test'));
    await github.execute('github.search', {'kind': 'prs', 'query': 'repo:a/b crash'});
  });

  test('a refused token marks the row for signing in again and stops tools', () async {
    final memory = _Memory();
    final github = _connected(_FakeHttp([(_) => ok({'message': 'Bad credentials'}, 401)]), memory);
    await github.open();
    final result = await github.execute('github.read', {'target': 'octo/app#1'});
    expect(result['status'], 'failed');
    expect(result['reason'], 'github_unauthorized');
    expect(github.state, AccountState.broken);
    expect(github.definitions, isEmpty);
    expect(jsonDecode(memory.value!)['broken'], isTrue);
  });

  test('targets: links, short forms and files', () {
    expect(parseGitHubTarget('https://github.com/a/b/issues/3'), isA<GitHubIssueTarget>());
    expect((parseGitHubTarget('github.com/a/b/pull/9') as GitHubIssueTarget).number, 9);
    expect(parseGitHubTarget('a/b#12'), isA<GitHubIssueTarget>());
    expect(parseGitHubTarget('a/b'), isA<GitHubRepoTarget>());
    final file = parseGitHubTarget('https://github.com/a/b/blob/main/lib/x.dart') as GitHubFileTarget;
    expect((file.path, file.ref), ('lib/x.dart', 'main'));
    expect((parseGitHubTarget('a/b/README.md') as GitHubFileTarget).path, 'README.md');
    expect(() => parseGitHubTarget('hello'), throwsFormatException);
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
    ToolDefinition tool(String n) => registry.definitions.firstWhere((e) => e.name == n);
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
    expect(named.preview, isNot(contains('425e58cd')));
    expect(
      connectorApproval('notion.append', {'page': 'p', 'content': 'x'}, 'en', pageTitle: 'Plan')!.preview,
      startsWith('Page: “Plan”'),
    );
  });

  test('closing the sheet while GitHub answers /user keeps nothing', () async {
    final memory = _Memory();
    late GitHubConnector github;
    final http = _FakeHttp([
      (_) => ok({'device_code': 'd', 'user_code': 'U', 'expires_in': 900, 'interval': 1}),
      (_) => ok({'access_token': 'gho_late'}),
      (_) {
        github.cancel(); // the user closed the sheet meanwhile
        return ok({'login': 'octo'});
      },
    ]);
    github = GitHubConnector(persistence: memory, http: http.call, sleep: (_) async {});
    expect(await github.finish(await github.begin()), isFalse);
    expect(github.state, AccountState.off);
    expect(memory.value, isNull);
  });

  test('a write whose answer is lost is thrown, so the journal marks it unknown', () async {
    final github = _connected(
      _FakeHttp([(_) => throw const ConnectorFailure('unreachable')]),
      _Memory(),
    );
    await github.open();
    expect(
      () => github.execute('github.create_issue', {'repo': 'octo/app', 'title': 'x'}),
      throwsA(isA<ConnectorFailure>()),
    );
    final read = _connected(
      _FakeHttp([(_) => throw const ConnectorFailure('unreachable')]),
      _Memory(),
    );
    await read.open();
    expect((await read.execute('github.read', {'target': 'octo/app'}))['status'], 'failed');
  });
}
