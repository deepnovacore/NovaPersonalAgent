import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/mcp/qq_docs_files.dart';
import 'package:nova_mobile/ui/app_link_card.dart';
import 'package:nova_mobile/ui/assistant_text.dart';
import 'package:nova_mobile/ui/doc_link_card.dart';

Widget _zh(Widget child) => MaterialApp(
  locale: const Locale('zh'),
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  supportedLocales: const [Locale('zh'), Locale('en')],
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  test('file names come from tool answers; created files are marked', () {
    final files = QqDocsFiles();
    files.decorate(
      'manage.recent_online_file',
      {},
      '{"files":[{"file_id":"a","file_name":"赛里木湖景区无人机信息登记报备","file_url":"https://docs.qq.com/form/page/DU1ZxT3ZzS25jdHJi"},'
          '{"file_name":"SQXH-0703","file_url":"https://docs.qq.com/sheet/DWVBXYXZTWExoaFRm"}]}',
    );
    files.decorate(
      'doc.create_with_markdown',
      {'title': 'NearSide acceptance test'},
      'created: https://docs.qq.com/doc/DWU9jYXVnTUhCZmZ1',
    );
    final form = Uri.parse(
      'https://docs.qq.com/form/page/DU1ZxT3ZzS25jdHJi?x=1',
    );
    expect(QqDocsFiles.nameOf(form), '赛里木湖景区无人机信息登记报备');
    expect(QqDocsFiles.createdNow(form), isFalse);
    final doc = Uri.parse('https://docs.qq.com/doc/DWU9jYXVnTUhCZmZ1');
    expect(QqDocsFiles.nameOf(doc), 'NearSide acceptance test');
    expect(QqDocsFiles.createdNow(doc), isTrue);
  });

  testWidgets('a reply listing files gets one card; the links leave the '
      'words', (tester) async {
    QqDocsFiles().decorate(
      'manage.recent_online_file',
      {},
      '{"files":[{"file_name":"赛里木湖景区无人机信息登记报备","file_url":"https://docs.qq.com/form/page/DU1ZxT3ZzS25jdHJi"}]}',
    );
    const reply =
        '你最近打开的文档：\n'
        '1. https://docs.qq.com/form/page/DU1ZxT3ZzS25jdHJi\n'
        '2. [周报](https://docs.qq.com/sheet/WEEKLYREPORT0001)\n'
        '3. https://docs.qq.com/slide/DQWERTYUIOPASDFG\n'
        '**季度复盘**\n'
        'https://docs.qq.com/doc/QUARTERREVIEW001\n'
        'Link: https://docs.qq.com/desktop\n'
        '也可以搜 https://docs.qq.com/search?x=1';
    final links = docLinks(reply);
    expect(links.map((l) => l.kind), ['form', 'sheet', 'slide', 'doc']);
    expect(links.map((l) => l.name), ['赛里木湖景区无人机信息登记报备', '周报', null, '季度复盘']);
    expect(
      withoutAppLinks(reply),
      '你最近打开的文档：\n'
      'Link: https://docs.qq.com/desktop\n'
      '也可以搜 https://docs.qq.com/search?x=1',
    );
    await tester.pumpWidget(_zh(const AssistantText(reply)));
    expect(find.byType(DocLinksCard), findsOneWidget);
    expect(find.text('腾讯文档'), findsOneWidget);
    expect(find.text('收集表'), findsOneWidget);
    expect(find.text('表格'), findsOneWidget);
    // An unknown name says what it is, and where, never a made-up title.
    expect(find.text('幻灯片'), findsOneWidget);
    expect(find.text('docs.qq.com'), findsOneWidget);
  });

  test('lines that only name a listed file go; other words stay', () {
    QqDocsFiles().decorate(
      'manage.recent_online_file',
      {},
      '{"files":[{"file_name":"SQXH-0703-视频-三方评论-外部","file_url":"https://docs.qq.com/sheet/DWVBXYXZTWExoaFRm"}]}',
    );
    const reply =
        'Here are your recent files:\n'
        '1. **SQXH-0703-视频-三方评论-外部** (Sheet)\n'
        '   https://docs.qq.com/sheet/DWVBXYXZTWExoaFRm\n'
        'SQXH-0703-视频-三方评论-外部 has 12 new comments.';
    expect(
      withoutAppLinks(reply),
      'Here are your recent files:\n'
      'SQXH-0703-视频-三方评论-外部 has 12 new comments.',
    );
  });

  testWidgets('a created file wears New; past five rows fold', (tester) async {
    final links = [
      DocLink(
        Uri.parse('https://docs.qq.com/doc/DWU9jYXVnTUhCZmZ1'),
        'doc',
        name: 'NearSide acceptance test',
        created: true,
      ),
      for (var i = 0; i < 6; i++)
        DocLink(
          Uri.parse('https://docs.qq.com/sheet/SHEETID0000$i'),
          'sheet',
          name: '表 $i',
        ),
    ];
    await tester.pumpWidget(_zh(DocLinksCard(links)));
    expect(find.text('新建'), findsOneWidget);
    expect(find.text('表 3'), findsOneWidget);
    expect(find.text('表 4'), findsNothing);
    await tester.tap(find.text('还有 2 篇'));
    await tester.pump();
    expect(find.text('表 5'), findsOneWidget);
    expect(find.text('还有 2 篇'), findsNothing);
  });
}
