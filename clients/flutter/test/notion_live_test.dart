// Live acceptance for the Notion connector against mcp.notion.com.
//
// First run signs in: the consent URL is written to
// $NOVA_NOTION_LIVE_DIR/authorize-url.txt; open it in a browser on this
// machine and approve. Tokens are kept in $NOVA_NOTION_LIVE_DIR/tokens.json
// (outside the repository, mode 600) for later runs.
//   NOVA_NOTION_LIVE_DIR=~/.config/npa-live/notion \
//   NOVA_NOTION_LIVE_PAGE="NPA Live Acceptance" \
//   flutter test test/notion_live_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/connectors/notion/notion_connector.dart';
import 'package:nova_mobile/connectors/oauth.dart';
import 'package:nova_mobile/mcp/mcp_client.dart';
import 'package:nova_mobile/personal/local_life.dart';

class _FilePersistence implements LifePersistence {
  _FilePersistence(this.file);
  final File file;
  @override
  Future<String?> read() async =>
      file.existsSync() ? file.readAsStringSync() : null;
  @override
  Future<void> write(String value) async {
    file.writeAsStringSync(value);
    Process.runSync('chmod', ['600', file.path]);
  }
}

void main() {
  final dir = Platform.environment['NOVA_NOTION_LIVE_DIR'] ?? '';
  final pageTitle =
      Platform.environment['NOVA_NOTION_LIVE_PAGE'] ?? 'NPA Live Acceptance';
  final skip = dir.isEmpty ? 'set NOVA_NOTION_LIVE_DIR' : null;

  late NotionConnector notion;
  late Directory home;

  setUpAll(() async {
    if (skip != null) return;
    home = Directory(dir)..createSync(recursive: true);
    final oauth = McpOAuth(
      endpoint: notionMcpEndpoint,
      clientName: 'Nova Personal Agent (live test)',
      openBrowser: (uri) async {
        File(
          '${home.path}/authorize-url.txt',
        ).writeAsStringSync(uri.toString());
        stdout.writeln('NOTION-AUTHORIZE-URL-WRITTEN');
        return true;
      },
      closeBrowser: () async {},
      timeout: const Duration(minutes: 10),
    );
    notion = NotionConnector(
      persistence: _FilePersistence(File('${home.path}/tokens.json')),
      oauth: oauth,
    );
    await notion.open();
    if (notion.state != AccountState.on) {
      expect(await notion.signIn(), isTrue);
    }
  });

  test(
    'the server still offers the four tools Nova maps, with the shapes it expects',
    () async {
      final tokens = OAuthTokens.fromJson(
        (jsonDecode(File('${home.path}/tokens.json').readAsStringSync())
                as Map)['tokens']
            as Map,
      );
      final client = McpClient(
        notionMcpEndpoint,
        headers: {'Authorization': 'Bearer ${tokens.access}'},
      );
      final tools = await client.listTools();
      File(
        '${home.path}/tools.json',
      ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(tools));
      final names = tools.map((t) => t['name']).toSet();
      expect(
        names,
        containsAll([
          'notion-search',
          'notion-fetch',
          'notion-update-page',
          'notion-create-pages',
        ]),
      );
    },
    skip: skip,
  );

  late String pageUrl;

  test('create_page makes the acceptance page, fetch reads it back', () async {
    final saved = File('${home.path}/page-url.txt');
    if (saved.existsSync()) {
      pageUrl = saved.readAsStringSync().trim();
    } else {
      final made = await notion.execute('notion.create_page', {
        'title': pageTitle,
        'content': 'Nova Personal Agent 的 Notion 连接器验收页。可以删除。',
      });
      expect(made['status'], 'completed', reason: '$made');
      final link = RegExp(
        r'https://(?:www\.|app\.)?notion\.(?:so|com)/[^\s"\)\]]+',
      ).firstMatch(made['text'] as String);
      expect(link, isNotNull, reason: made['text'] as String);
      pageUrl = link![0]!;
      saved.writeAsStringSync(pageUrl);
    }
    final page = await notion.execute('notion.fetch', {'page': pageUrl});
    expect(page['status'], 'completed', reason: '$page');
    expect(page['text'], contains(pageTitle));
  }, skip: skip);

  test(
    'search reaches the workspace (indexing may lag for new pages)',
    () async {
      final found = await notion.execute('notion.search', {'query': 'Nova'});
      expect(found['status'], 'completed', reason: '$found');
      // ignore: avoid_print
      print(
        'SEARCH-FOUND-PAGE ${(found['text'] as String).contains(pageTitle)}',
      );
    },
    skip: skip,
  );

  test('append adds a line that fetch then shows', () async {
    final stamp = 'live-check ${DateTime.now().toUtc().toIso8601String()}';
    final added = await notion.execute('notion.append', {
      'page': pageUrl,
      'page_title': pageTitle,
      'content': stamp,
    });
    expect(added['status'], 'completed', reason: '$added');
    final page = await notion.execute('notion.fetch', {'page': pageUrl});
    expect(page['text'], contains(stamp));
  }, skip: skip);

  test('an expired access token is refreshed without the user', () async {
    final file = File('${home.path}/tokens.json');
    final saved = jsonDecode(file.readAsStringSync()) as Map;
    final tokens = Map<String, dynamic>.from(saved['tokens'] as Map)
      ..['access'] = 'expired-on-purpose'
      ..['expires_at'] = DateTime.now()
          .subtract(const Duration(hours: 1))
          .toIso8601String();
    file.writeAsStringSync(jsonEncode({...saved, 'tokens': tokens}));
    final again = NotionConnector(persistence: _FilePersistence(file));
    await again.open();
    final found = await again.execute('notion.search', {'query': pageTitle});
    expect(found['status'], 'completed', reason: '$found');
    expect(again.state, AccountState.on);
    final kept = jsonDecode(file.readAsStringSync()) as Map;
    expect((kept['tokens'] as Map)['access'], isNot('expired-on-purpose'));
  }, skip: skip);
}
