import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/mcp/didi_trips.dart';
import 'package:nova_mobile/ui/map_apps.dart';
import 'package:nova_mobile/ui/app_link_card.dart';
import 'package:nova_mobile/ui/assistant_text.dart';
import 'package:nova_mobile/ui/reply_bubble.dart';

void main() {
  testWidgets('raw Chinese DOCX links expose an encoded file action', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantText(
            '预览与下载：nova-file:///workspace/outputs/工作文档.docx',
            onArtifactLink: (value) async => opened.add(value),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.widgetWithText(TextButton, '工作文档.docx'));
    expect(opened, [
      'nova-file:///workspace/outputs/%E5%B7%A5%E4%BD%9C%E6%96%87%E6%A1%A3.docx',
    ]);
  });

  testWidgets('streamed DOCX URLs tolerate incomplete percent encoding', (
    tester,
  ) async {
    const url = 'nova-file:///workspace/outputs/%E9%98%85%E8%AF%BB100%25.docx';
    final opened = <String>[];
    for (var length = 1; length <= url.length; length++) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AssistantText(
              url.substring(0, length),
              onArtifactLink: (value) async => opened.add(value),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull, reason: url.substring(0, length));
    }
    await tester.tap(find.widgetWithText(TextButton, '阅读100%.docx'));
    expect(opened, [url]);
  });

  for (final text in [
    '`nova-file:///workspace/counter.html`',
    '打开：nova-file:///workspace/counter.html。',
    '(nova-file:///workspace/counter.html)',
    '网站已做好：**nova-file:///workspace/counter.html**',
    '_nova-file:///workspace/counter.html_',
    '~~nova-file:///workspace/counter.html~~',
    "'nova-file:///workspace/counter.html'",
    '是否打开 nova-file:///workspace/counter.html?',
  ]) {
    testWidgets('local HTML preview can be tapped from $text', (tester) async {
      final opened = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AssistantText(
              text,
              onArtifactLink: (value) async => opened.add(value),
            ),
          ),
        ),
      );
      await tester.tap(find.widgetWithText(TextButton, 'counter.html'));
      await tester.pump();
      expect(opened, ['nova-file:///workspace/counter.html']);
    });
  }

  testWidgets('a bold markdown link opens its preview once', (tester) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantText(
            '**[我的网站](nova-file:///workspace/index.html)**\n'
            '文件：nova-file:///workspace/my_site.html',
            onArtifactLink: (value) async => opened.add(value),
          ),
        ),
      ),
    );
    // The markdown link itself is tappable, so no duplicate chip appears.
    expect(find.widgetWithText(TextButton, 'index.html'), findsNothing);
    expect(find.textContaining('**'), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, 'my_site.html'));
    await tester.pump();
    expect(opened, ['nova-file:///workspace/my_site.html']);
  });

  testWidgets('preview actions preserve encoded names and deduplicate URLs', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantText(
            '`nova-file:///workspace/my%20game/index%20page.html`\n'
            'nova-file:///workspace/my%20game/index%20page.html\n'
            'nova-file:///workspace/second.htm',
            onArtifactLink: (value) async => opened.add(value),
          ),
        ),
      ),
    );
    expect(find.widgetWithText(TextButton, 'index page.html'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'index page.html'));
    await tester.tap(find.widgetWithText(TextButton, 'second.htm'));
    await tester.pump();
    expect(opened, [
      'nova-file:///workspace/my%20game/index%20page.html',
      'nova-file:///workspace/second.htm',
    ]);
  });

  testWidgets('unsupported and invalid URLs do not gain preview actions', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantText(
            '`https://example.com/game.html`\n'
            '`file:///workspace/game.html`\n'
            '`javascript:alert(1)`\n'
            '`nova-file://remote/workspace/game.html`\n'
            '`nova-file:///outside/game.html`\n'
            '`nova-file:///workspace/../../outside.html`\n'
            '`nova-file:///workspace/%2e%2e/outside.html`\n'
            '`nova-file:///workspace/outputs/子目录/../报告.docx`\n'
            '`nova-file:///workspace/game.html?remote=1`\n'
            '`nova-file:///workspace/game.html#remote`',
            onArtifactLink: (_) async => fail('unexpected preview'),
          ),
        ),
      ),
    );
    expect(find.byType(TextButton), findsNothing);
  });

  testWidgets('document links render deduplicated tappable file chips', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantText(
            '[Report](nova-file:///workspace/outputs/report.pdf)\n'
            '`nova-file:///workspace/outputs/report.pdf`\n'
            '`nova-file:///workspace/inbox/sales.xlsx`\n'
            '`nova-file:///workspace/outputs/%E6%91%98%E8%A6%81.txt`',
            onArtifactLink: (value) async => opened.add(value),
          ),
        ),
      ),
    );
    expect(find.widgetWithText(TextButton, 'report.pdf'), findsOneWidget);
    expect(find.byIcon(LucideIcons.file), findsNWidgets(3));
    for (final name in ['report.pdf', 'sales.xlsx', '摘要.txt']) {
      await tester.tap(find.widgetWithText(TextButton, name));
    }
    expect(opened, [
      'nova-file:///workspace/outputs/report.pdf',
      'nova-file:///workspace/inbox/sales.xlsx',
      'nova-file:///workspace/outputs/%E6%91%98%E8%A6%81.txt',
    ]);
  });

  testWidgets('preview action requires a local preview handler', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AssistantText('`nova-file:///workspace/counter.html`'),
      ),
    );
    expect(find.byType(TextButton), findsNothing);
  });

  testWidgets('workspace and legacy preview links stay inside NearSide', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantText(
            '[Open](nova-file:///workspace/my%20game/index.html)',
            onArtifactLink: (value) async => opened.add(value),
          ),
        ),
      ),
    );
    expect(find.byType(TextButton), findsNothing);
    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(opened, ['nova-file:///workspace/my%20game/index.html']);
    opened.clear();
    final markdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    markdown.onTapLink!(
      'Open',
      'nova-file:///workspace/my%20game/index.html',
      '',
    );
    await tester.pump();
    expect(opened, ['nova-file:///workspace/my%20game/index.html']);
    markdown.onTapLink!('Old', 'nova-artifact://legacy-id', '');
    await tester.pump();
    expect(opened.last, 'legacy-id');
    markdown.onTapLink!('Local', '/workspace/index.html', '');
    await tester.pump();
    expect(opened.last, '/workspace/index.html');
  });

  testWidgets('Amap links become one card each, and leave the words', (
    tester,
  ) async {
    const reply =
        '到那里开车约 25 分钟。\n'
        '[导航](https://uri.amap.com/navigation?to=120.21,30.25,%E5%A4%96%E5%A9%86%E5%AE%B6&mode=car&callnative=1)\n'
        'https://uri.amap.com/navigation?to=120.21,30.25,%E5%A4%96%E5%A9%86%E5%AE%B6&mode=car&callnative=1\n'
        '也可以看 https://uri.amap.com/marker?position=120.21,30.25&name=x。 别的链接 https://example.com/navigation?to=1';
    final links = const AssistantText(reply).links;
    expect(links.map((e) => e.uri.path), ['/navigation', '/marker']);
    expect(links.first.to, '外婆家');
    expect(links.first.place!.mode, TravelMode.drive);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AssistantText(reply))),
    );
    // The place is the title and the route's end; a route without a start
    // starts at the user's location.
    expect(find.text('外婆家'), findsNWidgets(2));
    expect(find.text('My location'), findsOneWidget);
    expect(find.text('Driving'), findsOneWidget);
    expect(find.text('x'), findsOneWidget);
    expect(find.textContaining('uri.amap.com'), findsNothing);
    expect(find.textContaining('example.com'), findsOneWidget);
    expect(const AssistantText('没有地图链接').links, isEmpty);
    final native = const AssistantText(
      '点这里：amapuri://navi?sourceApplication=amap_mcp&lon=120.15&lat=30.24&dev=1&style=2。',
    ).links.single;
    expect(native.uri.scheme, 'amapuri');
    expect(native.uri.queryParameters['style'], '2');
  });

  testWidgets('a DiDi ride link becomes a card with its route; the mini '
      'program link and the labels go', (tester) async {
    const reply =
        '快车约 29 元，在滴滴里确认下单就行。\n\n'
        '**DiDi App:**\n'
        'https://v.didi.cn/XvYQEWe?dlat=39.98399&dlng=116.31647#from=%E8%A5%BF%E4%BA%8C%E6%97%97%E5%9C%B0%E9%93%81%E7%AB%99&to=%E4%B8%AD%E5%85%B3%E6%9D%91%E5%9C%B0%E9%93%81%E7%AB%99&car=%E5%BF%AB%E8%BD%A6\n\n'
        '【小程序】\n'
        'https://v.didi.cn/p/Oqv8e3r?fromlat=40.05&source=dache_mcp\n\n'
        '**Mini Program (小程序):** https://v.didi.cn/p/Oqv8e3r?fromlat=40.05';
    final link = const AssistantText(reply).links.single;
    expect(link.kind, AppLinkKind.didi);
    expect(link.uri.hasFragment, isFalse);
    expect(link.uri.queryParameters['dlat'], '39.98399');
    expect((link.from, link.to, link.car), ('西二旗地铁站', '中关村地铁站', '快车'));
    expect(withoutAppLinks(reply), '快车约 29 元，在滴滴里确认下单就行。');
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: [Locale('zh'), Locale('en')],
        home: Scaffold(body: AssistantText(reply)),
      ),
    );
    expect(find.text('在滴滴里叫车'), findsOneWidget);
    expect(find.textContaining('Mini Program'), findsNothing);
    expect(find.text('快车'), findsOneWidget);
    expect(find.text('西二旗地铁站'), findsOneWidget);
    expect(find.text('中关村地铁站'), findsOneWidget);
    expect(find.text('打开'), findsOneWidget);
    expect(find.textContaining('v.didi.cn'), findsNothing);

    // Without NearSide's notes the card still says what the link holds.
    final bare = appLinks('https://v.didi.cn/XvYQEWe?dlat=1').single;
    expect((bare.from, bare.to, bare.car), (null, null, null));

    // Without notes, the places seen earlier in this run name the trip.
    DidiTrips().decorate('taxi_estimate', {
      'from_lat': '39.996675',
      'from_lng': '116.481078',
      'from_name': '望京SOHO',
      'to_lat': '39.934926',
      'to_lng': '116.451756',
      'to_name': '三里屯',
    }, '1. 快车 (product_category: 1)');
    final seen = appLinks(
      'https://v.didi.cn/XvYQEWe?dlat=39.934926&dlng=116.451756&estimate_params=%7B%22multi_require_product%22%3A%22%5B%7B%5C%22product_category%5C%22%3A%5C%221%5C%22%7D%5D%22%7D&slat=39.996675&slng=116.481078',
    ).single;
    expect((seen.from, seen.to, seen.car), ('望京SOHO', '三里屯', '快车'));

    // The chat draws the cards under its bubble instead.
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AssistantText(reply, showAppLinks: false)),
      ),
    );
    expect(find.byType(AppLinkCard), findsNothing);
    expect(find.textContaining('v.didi.cn'), findsNothing);
  });

  testWidgets('nested lists and code wrap: no sideways scroll in a reply', (
    tester,
  ) async {
    final reply =
        '安排如下：\n'
        '1. 上午\n'
        '    - 跑步 30 分钟\n'
        '        - 慢跑热身\n'
        '\tTab 缩进的一行\n'
        '```\n'
        'final veryLongLine = "${'x' * 200}";\n'
        '```\n'
        '```\n';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SizedBox(width: 320, child: AssistantText(reply))),
      ),
    );
    expect(tester.takeException(), isNull);
    final sideways = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
    );
    expect(sideways, findsNothing);
    expect(find.byType(Scrollbar), findsNothing);
    expect(find.textContaining('跑步 30 分钟'), findsOneWidget);
    expect(find.textContaining('veryLongLine'), findsOneWidget);
  });

  test('reply blocks keep nesting levels and whole fences', () {
    final blocks = replyBlocks(
      '- a\n  - b\n    - c\n- d\n```dart\nx\n\ny\n```\n# 标题',
    );
    expect([for (final b in blocks) b?.level], [0, 1, 2, 0, 0, 0]);
    expect(blocks[4]!.fenced, isTrue);
    expect(blocks[4]!.text, '```dart\nx\n\ny\n```');
    expect(blocks[5]!.text, '标题');
  });

  test('a line of inline triple backticks opens no fence', () {
    final blocks = replyBlocks('```foo``` is the flag\nNext line\nLast line');
    expect([for (final b in blocks) b!.fenced], [false, false, false]);
    expect(blocks.last!.text, 'Last line');
    // A tilde fence may carry backticks in its info string.
    expect(replyBlocks('~~~ `x`\ncode\n~~~\nAfter').first!.fenced, isTrue);
  });

  for (final fence in ['~~~', '```']) {
    testWidgets('lines after a $fence block keep the full card width', (
      tester,
    ) async {
      const after =
          'This sentence after the code block should use the card width.';
      final reply = 'Intro line\n$fence\ncode\n$fence\n$after';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: ReplyBubble(measure: reply, child: AssistantText(reply)),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.textContaining('after the code')).width,
        greaterThan(150),
      );
    });
  }

  group('tables', () {
    const table =
        '| 渠道 | 基础价 |\n|---|---|\n| 拼多多 | 约 687 元 |\n| 京东 | 764.15 元 |';

    test('a table is one whole piece between its paragraphs', () {
      final blocks = replyBlocks('其他渠道对照\n$table\n\n结论在这');
      expect(blocks, hasLength(4));
      expect(blocks[0]!.text, '其他渠道对照');
      expect(blocks[1]!.fenced, isTrue);
      expect(blocks[1]!.text, table);
      expect(blocks[2], isNull);
      expect(blocks[3]!.text, '结论在这');
    });

    test('a table without outer pipes is still one piece', () {
      final blocks = replyBlocks('a | b\n--- | :---:\n1 | 2\nAfter');
      expect(blocks.first!.fenced, isTrue);
      expect(blocks.first!.text, 'a | b\n--- | :---:\n1 | 2');
      expect(blocks.last!.text, 'After');
    });

    test('a one-column table with only trailing pipes is a table', () {
      final blocks = replyBlocks('Name |\n--- |\nAlice |');
      expect(blocks.single!.fenced, isTrue);
    });

    test('a fence right after a table keeps its code', () {
      final blocks = replyBlocks(
        '| a |\n|---|\n| 1 |\n~~~sh | x\nls\n~~~\nAfter',
      );
      expect(blocks[0]!.text, '| a |\n|---|\n| 1 |');
      expect(blocks[1]!.fenced, isTrue);
      expect(blocks[1]!.text, '~~~sh | x\nls\n~~~');
      expect(blocks.last!.text, 'After');
    });

    test('inline triple backticks in a row stay in the table', () {
      final blocks = replyBlocks(
        '| a | b |\n|---|---|\n```x``` | 1 |\n| y | 2 |',
      );
      expect(blocks.single!.fenced, isTrue);
    });

    test('a header alone (mid-stream) stays a plain line', () {
      final blocks = replyBlocks('| 渠道 | 基础价 |');
      expect(blocks.single!.fenced, isFalse);
    });

    test('a rule under a line with a pipe is not a table', () {
      final blocks = replyBlocks('a | b\n---');
      expect(blocks.every((b) => b == null || !b.fenced), isTrue);
    });

    testWidgets('renders as a table that slides sideways in the card', (
      tester,
    ) async {
      const reply = '对照\n$table';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: ReplyBubble(measure: reply, child: AssistantText(reply)),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(Table), findsOneWidget);
      expect(find.text('764.15 元', findRichText: true), findsOneWidget);
      expect(find.textContaining('|---'), findsNothing);
      final scroll = tester.widget<SingleChildScrollView>(
        find.ancestor(
          of: find.byType(Table),
          matching: find.byType(SingleChildScrollView),
        ),
      );
      expect(scroll.scrollDirection, Axis.horizontal);
    });
  });

  test('reply rhythm: headings get room, blank lines 12, list items 6', () {
    final rhythm = replyRhythm(
      replyBlocks('开头\n## 小标题\n\n正文一\n正文二\n\n- 甲\n- 乙\n### 再一个'),
    );
    expect(
      [for (final (b, _) in rhythm) b.heading],
      [
        false, true, false, false, false, false, true, //
      ],
    );
    expect([for (final (_, gap) in rhythm) gap], [0, 14, 4, 4, 12, 6, 14]);
  });

  testWidgets('a wide table scroll bar ignores the screen padding', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          // The chat page pads for the floating input and tab bars.
          data: const MediaQueryData(
            padding: EdgeInsets.only(top: 60, bottom: 220),
          ),
          child: Scaffold(
            body: SizedBox(
              width: 240,
              child: AssistantText(
                '| 车型 | 价格 | 品类代码 |\n|---|---|---|\n'
                '| 特惠快车 | 约 20 元，券后约 15 元 | 201 |\n'
                '| 专车 | 约 37 元，券后约 35 元 | 8 |',
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final table = find.byWidgetPredicate(
      (w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
    );
    expect(table, findsOneWidget);
    expect(MediaQuery.paddingOf(tester.element(table)), EdgeInsets.zero);
  });
}
