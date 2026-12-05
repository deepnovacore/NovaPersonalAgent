// Live acceptance for the GitHub connector against real github.com.
//   NOVA_GITHUB_LIVE_TOKEN=$(gh auth token) \
//   NOVA_GITHUB_LIVE_REPO=<owner>/npa-live-acceptance \
//   flutter test test/github_live_test.dart
// Skipped without both. Opens one issue in that repo, comments on it and
// closes it again; the fixture issue #1 must stay open.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/connectors/github/github_connector.dart';
import 'package:nova_mobile/personal/local_life.dart';

class _Memory implements LifePersistence {
  _Memory(this.value);
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
}

void main() {
  final token = Platform.environment['NOVA_GITHUB_LIVE_TOKEN'] ?? '';
  final repo = Platform.environment['NOVA_GITHUB_LIVE_REPO'] ?? '';
  final skip = token.isEmpty || repo.isEmpty
      ? 'set NOVA_GITHUB_LIVE_TOKEN and NOVA_GITHUB_LIVE_REPO'
      : null;
  final owner = repo.split('/').first;

  late GitHubConnector github;
  setUpAll(() async {
    if (skip != null) return;
    github = GitHubConnector(
      persistence: _Memory(jsonEncode({'token': token, 'login': owner})),
    );
    await github.open();
  });

  Future<String> text(String tool, Map<String, dynamic> args) async {
    final result = await github.execute(tool, args);
    expect(result['status'], 'completed', reason: '$tool → $result');
    return result['text'] as String;
  }

  test('repos lists the acceptance repository', () async {
    expect(
      await text('github.search', {'kind': 'repos', 'query': 'npa-live'}),
      contains(repo),
    );
  }, skip: skip);

  test('issue search finds the fixture', () async {
    expect(
      await text('github.search', {
        'kind': 'issues',
        'query': 'repo:$repo is:open Fixture',
      }),
      contains('$repo#1'),
    );
    // Unscoped search is narrowed to the user and still finds it.
    expect(
      await text('github.search', {'kind': 'issues', 'query': '验收夹具'}),
      contains('$repo#1'),
    );
  }, skip: skip);

  test('read: repo overview with README, the fixture issue, a file', () async {
    expect(await text('github.read', {'target': repo}), contains('README'));
    expect(
      await text('github.read', {
        'target': 'https://github.com/$repo/issues/1',
      }),
      contains('Fixture'),
    );
    expect(
      await text('github.read', {'target': '$repo/README.md'}),
      contains('npa-live-acceptance'),
    );
  }, skip: skip);

  test('create an issue, comment, then close it', () async {
    final stamp = DateTime.now().toUtc().toIso8601String();
    final opened = await text('github.create_issue', {
      'repo': repo,
      'title': 'Live acceptance $stamp',
      'body': 'Opened by github_live_test.dart',
    });
    final number = int.parse(RegExp(r'#(\d+)').firstMatch(opened)![1]!);
    expect(
      await text('github.comment', {
        'target': '$repo#$number',
        'body': 'Comment from live test',
      }),
      contains('Commented on $repo#$number'),
    );
    final read = await text('github.read', {'target': '$repo#$number'});
    expect(read, contains('Comment from live test'));
    // Clean up with the API directly; the connector offers no close tool.
    final response = await connectorHttp(
      'PATCH',
      Uri.parse('https://api.github.com/repos/$repo/issues/$number'),
      headers: {
        'Authorization': 'Bearer $token',
        'Accept': 'application/vnd.github+json',
      },
      json: {'state': 'closed', 'state_reason': 'completed'},
    );
    expect(response.status, 200);
  }, skip: skip);

  test('a bad token turns the row amber instead of failing silently', () async {
    final bad = GitHubConnector(
      persistence: _Memory(
        jsonEncode({'token': 'gho_invalid', 'login': owner}),
      ),
    );
    await bad.open();
    final result = await bad.execute('github.read', {'target': repo});
    expect(result['reason'], 'github_unauthorized');
    expect(bad.state, AccountState.broken);
  }, skip: skip);
}
