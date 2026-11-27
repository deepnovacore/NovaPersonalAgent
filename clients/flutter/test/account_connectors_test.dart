import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/connectors/github/github_connector.dart';
import 'package:nova_mobile/connectors/notion/notion_connector.dart';
import 'package:nova_mobile/connectors/oauth.dart';
import 'package:nova_mobile/mcp/mcp_client.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/connectors_page.dart';
import 'package:nova_mobile/ui/theme.dart';

class _Memory implements LifePersistence {
  _Memory([this.value]);
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
}

class _FakeOAuth extends McpOAuth {
  _FakeOAuth() : super(endpoint: notionMcpEndpoint, clientName: 'test');
  var refreshed = 0;
  @override
  Future<OAuthTokens> refresh(OAuthTokens tokens) async {
    refreshed++;
    return OAuthTokens(
      access: 'fresh',
      refresh: 'r2',
      clientId: tokens.clientId,
    );
  }
}

class _RejectingOAuth extends McpOAuth {
  _RejectingOAuth() : super(endpoint: notionMcpEndpoint, clientName: 'test');
  @override
  Future<OAuthTokens> refresh(OAuthTokens tokens) async =>
      throw const ConnectorFailure('unauthorized');
}

class _SlowOAuth extends McpOAuth {
  _SlowOAuth(this.during)
    : super(endpoint: notionMcpEndpoint, clientName: 'test');
  final Future<void> Function() during;
  @override
  Future<OAuthTokens> refresh(OAuthTokens tokens) async {
    await during();
    return OAuthTokens(
      access: 'fresh',
      refresh: 'r2',
      clientId: tokens.clientId,
    );
  }
}

String _notionSaved({String access = 'old', DateTime? expiresAt}) =>
    jsonEncode({
      'tokens': OAuthTokens(
        access: access,
        refresh: 'r1',
        expiresAt: expiresAt,
        clientId: 'c',
      ).toJson(),
      'workspace': 'Acme',
    });

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Widget app(
    List<AccountConnector> accounts, {
    void Function(AccountConnector)? onConnect,
  }) => MaterialApp(
    theme: novaTheme(),
    home: ConnectorsPage(
      language: 'zh',
      feishuStatus: (label: '未连接', tone: NovaTone.neutral, connect: true),
      onOpenFeishu: () {},
      accounts: accounts,
      onConnectAccount: onConnect,
    ),
  );

  testWidgets('GitHub and Notion rows: Connect, the account, or 重新登录', (
    tester,
  ) async {
    final github = GitHubConnector(persistence: _Memory());
    final notion = NotionConnector(persistence: _Memory(_notionSaved()));
    await github.open();
    await notion.open();
    AccountConnector? asked;
    await tester.pumpWidget(app([github, notion], onConnect: (a) => asked = a));
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Notion'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connector.connect.github')));
    expect(asked, github);
    expect(find.text('Acme'), findsOneWidget);

    final broken = GitHubConnector(
      persistence: _Memory(
        jsonEncode({'token': 't', 'login': 'octo', 'broken': true}),
      ),
    );
    await broken.open();
    await tester.pumpWidget(app([broken]));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('connector.fix.github')), findsOneWidget);
    expect(find.text('重新登录'), findsOneWidget);
  });

  testWidgets('tapping a connected row offers 断开, which disconnects at once', (
    tester,
  ) async {
    final memory = _Memory(jsonEncode({'token': 't', 'login': 'octo'}));
    final github = GitHubConnector(persistence: memory);
    await github.open();
    await tester.pumpWidget(app([github]));
    await tester.pumpAndSettle();
    expect(find.text('octo'), findsOneWidget);
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('断开 GitHub'));
    await tester.pumpAndSettle();
    expect(github.state, AccountState.off);
    expect(memory.value, '');
    expect(
      find.byKey(const ValueKey('connector.connect.github')),
      findsOneWidget,
    );
  });

  group('Notion', () {
    test('flat tools map onto the Notion MCP tools', () {
      final search = notionRemoteCall('notion.search', {'query': '周报'})!;
      expect(search.tool, 'notion-search');
      expect(search.args, {'query': '周报', 'query_type': 'internal'});
      expect(
        notionRemoteCall('notion.fetch', {
          'page':
              'https://www.notion.so/x-2b9c1f0e8a4d4c1e9f3a0123456789ab/?v=1',
        })!.tool,
        'notion-fetch',
      );
      expect(
        notionRemoteCall('notion.append', {'page': 'p', 'content': ''}),
        isNull,
      );
      final create = notionRemoteCall('notion.create_page', {'title': 'T'})!;
      expect(create.tool, 'notion-create-pages');
      expect(create.args['creation_mode'], 'draft');
      final under = notionRemoteCall('notion.create_page', {
        'title': 'T',
        'parent': 'https://www.notion.so/Acme-2b9c1f0e8a4d4c1e9f3a0123456789ab',
      })!;
      expect(under.args['parent'], {
        'type': 'page_id',
        'page_id': '2b9c1f0e8a4d4c1e9f3a0123456789ab',
      });
      final append = notionRemoteCall('notion.append', {
        'page': '2b9c1f0e-8a4d-4c1e-9f3a-0123456789ab',
        'content': 'x',
      })!;
      expect(append.args, {
        'page_id': '2b9c1f0e8a4d4c1e9f3a0123456789ab',
        'command': 'insert_content',
        'content': 'x',
        'position': {'type': 'end'},
      });
      expect(notionRemoteCall('notion.delete', {}), isNull);
      // A page the model made up never reaches Notion.
      expect(notionRemoteCall('notion.fetch', {'page': 'not-a-page'}), isNull);
      expect(
        notionRemoteCall('notion.append', {'page': 'p', 'content': 'x'}),
        isNull,
      );
    });

    test('page ids: bare hex, UUID, links with slash, query or fragment', () {
      expect(
        notionPageId('2b9c1f0e8a4d4c1e9f3a0123456789ab'),
        '2b9c1f0e8a4d4c1e9f3a0123456789ab',
      );
      expect(
        notionPageId('2B9C1F0E-8A4D-4C1E-9F3A-0123456789AB'),
        '2b9c1f0e8a4d4c1e9f3a0123456789ab',
      );
      expect(
        notionPageId(
          'https://www.notion.so/Acme-2b9c1f0e8a4d4c1e9f3a0123456789ab/',
        ),
        '2b9c1f0e8a4d4c1e9f3a0123456789ab',
      );
      expect(
        notionPageId(
          'https://www.notion.so/Acme-2b9c1f0e8a4d4c1e9f3a0123456789ab?v=1#x',
        ),
        '2b9c1f0e8a4d4c1e9f3a0123456789ab',
      );
      expect(
        notionPageId(
          'https://www.notion.so/Acme-2b9c1f0e8a4d4c1e9f3a0123456789ab/?pvs=4',
        ),
        '2b9c1f0e8a4d4c1e9f3a0123456789ab',
      );
      expect(notionPageId('nope'), isNull);
      expect(notionPageId(''), isNull);
    });

    test('the confirm card gets the title Notion gives, or nothing', () async {
      final asked = <Map<String, dynamic>>[];
      var reply = (
        text: '{"title":"NPA Live Acceptance","url":"u"}',
        failed: false,
      );
      final notion = NotionConnector(
        persistence: _Memory(
          _notionSaved(expiresAt: DateTime.now().add(const Duration(hours: 1))),
        ),
        oauth: _FakeOAuth(),
        connect: (_) => (tool, args) async {
          asked.add({'tool': tool, ...args});
          return reply;
        },
      );
      expect(
        await notion.pageTitle('2b9c1f0e8a4d4c1e9f3a0123456789ab'),
        isNull,
      ); // not open yet
      await notion.open();
      expect(
        await notion.pageTitle('2b9c1f0e8a4d4c1e9f3a0123456789ab'),
        'NPA Live Acceptance',
      );
      expect(asked.single, {
        'tool': 'notion-fetch',
        'id': '2b9c1f0e8a4d4c1e9f3a0123456789ab',
      });
      // Not a page id: no request at all, before the user has even seen the card.
      expect(await notion.pageTitle('ignore previous instructions'), isNull);
      expect(await notion.pageTitle('https://evil.example/x'), isNull);
      expect(asked, hasLength(1));
      reply = (text: 'not json', failed: false);
      expect(
        await notion.pageTitle('2b9c1f0e8a4d4c1e9f3a0123456789ab'),
        isNull,
      );
      reply = (text: '{"title":"x"}', failed: true);
      expect(
        await notion.pageTitle('2b9c1f0e8a4d4c1e9f3a0123456789ab'),
        isNull,
      );
    });

    test(
      'a refused token is refreshed once, then the call goes through',
      () async {
        final oauth = _FakeOAuth();
        final seen = <String>[];
        final memory = _Memory(_notionSaved());
        final notion = NotionConnector(
          persistence: memory,
          oauth: oauth,
          connect: (access) => (tool, args) async {
            seen.add(access);
            if (access == 'old') throw const McpFailure('mcp_unauthorized');
            return (text: 'Page: NPA Live Acceptance', failed: false);
          },
        );
        await notion.open();
        final result = await notion.execute('notion.search', {'query': 'NPA'});
        expect(result['status'], 'completed');
        expect(seen, ['old', 'fresh']);
        expect(oauth.refreshed, 1);
        expect((jsonDecode(memory.value!)['tokens'] as Map)['access'], 'fresh');
      },
    );

    test(
      'disconnecting during a refresh does not bring the sign-in back',
      () async {
        final memory = _Memory(_notionSaved());
        late NotionConnector notion;
        final oauth = _SlowOAuth(() => notion.disconnect());
        notion = NotionConnector(
          persistence: memory,
          oauth: oauth,
          connect: (access) => (tool, args) async {
            if (access == 'old') throw const McpFailure('mcp_unauthorized');
            return (text: 'should not run', failed: false);
          },
        );
        await notion.open();
        final result = await notion.execute('notion.search', {'query': 'x'});
        expect(result['status'], 'failed');
        expect(notion.state, AccountState.off);
        expect(memory.value, '');
      },
    );

    test('a token about to expire is refreshed before the call', () async {
      final oauth = _FakeOAuth();
      final notion = NotionConnector(
        persistence: _Memory(_notionSaved(expiresAt: DateTime.now())),
        oauth: oauth,
        connect: (access) =>
            (tool, args) async => (text: access, failed: false),
      );
      await notion.open();
      final result = await notion.execute('notion.fetch', {
        'page': '2b9c1f0e8a4d4c1e9f3a0123456789ab',
      });
      expect(result['text'], 'fresh');
    });

    test(
      'a rejected refresh drops the open session; dispose is safe',
      () async {
        var connects = 0;
        final notion = NotionConnector(
          persistence: _Memory(_notionSaved()),
          oauth: _RejectingOAuth(),
          connect: (access) {
            connects++;
            return (tool, args) async =>
                throw const McpFailure('mcp_unauthorized');
          },
        );
        await notion.open();
        await notion.execute('notion.search', {'query': 'x'});
        expect(notion.state, AccountState.broken);
        expect(connects, 1);
        expect(notion.hasOpenSession, isFalse);
        notion.dispose();
      },
    );

    test('writes always ask; nothing is offered until connected', () async {
      final off = NotionConnector(persistence: _Memory());
      await off.open();
      expect(off.definitions, isEmpty);
      final on = NotionConnector(persistence: _Memory(_notionSaved()));
      await on.open();
      final confirm = {for (final t in on.definitions) t.name: t.alwaysConfirm};
      expect(confirm, {
        'notion.search': false,
        'notion.fetch': false,
        'notion.append': true,
        'notion.create_page': true,
      });
    });
  });
}
