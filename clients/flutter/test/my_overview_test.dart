import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/connector_row.dart';
import 'package:nova_mobile/ui/connectors_page.dart';
import 'package:nova_mobile/ui/my_overview.dart';
import 'package:nova_mobile/ui/profile/knowledge_card.dart';
import 'package:nova_mobile/ui/profile/profile_view.dart';

Widget _app(Widget child, {double width = 390}) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(width: width, child: child),
    ),
  ),
);

void main() {
  group('MyDeviceCard', () {
    final now = DateTime(2026, 12, 5, 12);
    Future<void> pump(WidgetTester tester, MyDeviceStatus status) =>
        tester.pumpWidget(
          _app(
            MyDeviceCard(
              status: status,
              language: 'zh',
              assistantName: 'NearSide',
              now: now,
              onTap: () {},
              onConnect: () {},
            ),
          ),
        );

    testWidgets('online, offline and no computer', (tester) async {
      await pump(
        tester,
        const MyDeviceStatus(name: '阿哲的 MacBook Pro', online: true),
      );
      expect(find.text('阿哲的 MacBook Pro'), findsOneWidget);
      expect(find.text('在线'), findsOneWidget);
      expect(find.text('NearSide 可在此电脑上读写文件、运行浏览器。'), findsOneWidget);

      await pump(
        tester,
        MyDeviceStatus(
          name: '阿哲的 MacBook Pro',
          online: false,
          lastSeen: now.subtract(const Duration(hours: 3)),
        ),
      );
      expect(find.text('离线 · 上次连接 3 小时前'), findsOneWidget);
      expect(find.text('在线'), findsNothing);
      expect(find.textContaining('读写文件'), findsNothing);

      await pump(tester, const MyDeviceStatus.none());
      expect(find.text('未连接电脑'), findsOneWidget);
      expect(find.text('连接后可执行长时间任务'), findsOneWidget);
      expect(find.text('连接电脑'), findsOneWidget);
    });

    testWidgets('no computer: the card connects one', (tester) async {
      var connect = 0, open = 0;
      await tester.pumpWidget(
        _app(
          MyDeviceCard(
            status: const MyDeviceStatus.none(),
            onTap: () => open++,
            onConnect: () => connect++,
          ),
        ),
      );
      await tester.tap(find.text('连接电脑'));
      expect((connect, open), (1, 0));
    });
  });

  group('KnowledgeCard', () {
    testWidgets('title, update time and short text without 查看更多', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          KnowledgeCard(
            language: 'zh',
            name: '阿哲',
            text: '你在一家初创公司做 AI 产品和研发。',
            updatedAt: DateTime(2026, 12, 5, 9, 59),
            onOpen: () {},
          ),
        ),
      );
      expect(find.text('我对阿哲的了解'), findsOneWidget);
      expect(find.text('更新于 2026-12-05 09:59'), findsOneWidget);
      expect(find.text('查看更多'), findsNothing);
      expect(find.byKey(const ValueKey('knowledge-card.fade')), findsNothing);
    });

    testWidgets('only text that runs past six lines fades and offers more', (
      tester,
    ) async {
      var opened = 0;
      await tester.pumpWidget(
        _app(
          KnowledgeCard(
            language: 'zh',
            name: '阿哲',
            text: List.filled(40, '你喜欢先看结论再看细节。').join(),
            onOpen: () => opened++,
          ),
        ),
      );
      expect(find.byKey(const ValueKey('knowledge-card.fade')), findsOneWidget);
      await tester.tap(find.text('查看更多'));
      expect(opened, 1);
    });

    testWidgets('empty keeps the title', (tester) async {
      await tester.pumpWidget(
        _app(const KnowledgeCard(language: 'zh', name: '阿哲', text: '')),
      );
      expect(find.text('我对阿哲的了解'), findsOneWidget);
      expect(find.text('还没有内容，多聊几句我就记住了。'), findsOneWidget);
      expect(find.textContaining('更新于'), findsNothing);
    });

    test('from a view: newest addedAt and the summary text', () {
      final card = KnowledgeCard.fromView(
        const ProfileView(
          about: ProfileItem(
            section: 'about',
            title: '',
            text: 'I build tools.',
            addedAt: '2026-12-01T01:00:00Z',
          ),
          interests: [
            ProfileItem(
              section: 'interests',
              title: 'Running',
              text: '',
              addedAt: '2026-12-04T08:30:00Z',
            ),
          ],
        ),
        language: 'en',
        name: 'Zhe',
      );
      expect(card.text, 'I build tools.');
      expect(card.updatedAt, DateTime.utc(2026, 12, 4, 8, 30).toLocal());
      expect(card.title, 'What I know about Zhe');
    });
  });

  group('MyOverview', () {
    ConnectorItem item(
      String id,
      ConnectorAccess access, {
      String? glance,
      VoidCallback? connect,
    }) => ConnectorItem(
      id: id,
      title: id,
      icon: const SizedBox.square(dimension: 30),
      access: access,
      purpose: connectorPurpose(id, 'zh'),
      glance: glance,
      end: access == ConnectorAccess.connected
          ? const ConnectorState('已连接')
          : ConnectorConnect(connect),
    );

    testWidgets('connected and available groups', (tester) async {
      var manage = 0, connect = 0;
      await tester.pumpWidget(
        _app(
          MyOverview(
            language: 'zh',
            onOpen: (_) {},
            onConnectors: () => manage++,
            connectors: [
              item(
                'calendar',
                ConnectorAccess.connected,
                glance: '下一个：今晚 19:30 演讲彩排',
              ),
              item('photos', ConnectorAccess.connected),
              item(
                'feishu',
                ConnectorAccess.notRequested,
                connect: () => connect++,
              ),
              item('github', ConnectorAccess.notRequested),
              // Nothing to tap: not shown.
              item('notifications', ConnectorAccess.askLater),
            ],
          ),
        ),
      );
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('可连接'), findsOneWidget);
      expect(find.text('连上后我能更懂你'), findsNothing);
      // A glance where there is one, the purpose otherwise.
      expect(find.text('下一个：今晚 19:30 演讲彩排'), findsOneWidget);
      expect(find.text('识别照片内容，用于回顾与整理'), findsOneWidget);
      expect(find.text('读取消息并生成周报'), findsOneWidget);
      expect(find.text('跟踪 PR 与 issue 的变更'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('connector.notifications')),
        findsNothing,
      );
      // Connected rows above the available ones.
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('connector.photos'))).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('connector.feishu'))).dy,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('connector.connect.feishu')));
      expect(connect, 1);
      await tester.tap(find.text('管理'));
      await tester.tap(find.byKey(const ValueKey('connector.calendar')));
      expect(manage, 2);
      // The one with nothing to tap still counts on the way to every one.
      expect(find.text('查看全部 5 个连接器'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('my-overview.all-connectors')),
      );
      expect(manage, 3);
    });

    testWidgets('available shows the first few, then every connector', (
      tester,
    ) async {
      var all = 0;
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: SizedBox(
              height: 1400,
              child: MyOverview(
                language: 'zh',
                onOpen: (_) {},
                onConnectors: () => all++,
                connectors: [
                  item('calendar', ConnectorAccess.connected),
                  for (final id in [
                    'photos',
                    'weather',
                    'location',
                    'maps',
                    'music',
                    'alarms',
                  ])
                    item(id, ConnectorAccess.notRequested),
                ],
              ),
            ),
          ),
        ),
      );
      // The one connected; of the rest the first three.
      expect(find.byKey(const ValueKey('connector.calendar')), findsOneWidget);
      for (final id in ['photos', 'weather', 'location']) {
        expect(find.byKey(ValueKey('connector.$id')), findsOneWidget);
      }
      for (final id in ['maps', 'music', 'alarms']) {
        expect(find.byKey(ValueKey('connector.$id')), findsNothing);
      }
      expect(find.text('查看全部 7 个连接器'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('my-overview.all-connectors')),
      );
      expect(all, 1);

      // Nowhere to go: no row.
      await tester.pumpWidget(
        _app(
          MyOverview(
            language: 'zh',
            onOpen: (_) {},
            connectors: [item('photos', ConnectorAccess.notRequested)],
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('my-overview.all-connectors')),
        findsNothing,
      );
    });

    testWidgets('more than three connected: a row to see every one', (
      tester,
    ) async {
      var all = 0;
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: SizedBox(
              height: 1400,
              child: MyOverview(
                language: 'zh',
                onOpen: (_) {},
                onConnectors: () => all++,
                connectors: [
                  for (final id in ['calendar', 'photos', 'weather', 'maps'])
                    item(id, ConnectorAccess.connected),
                  item('github', ConnectorAccess.notRequested),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('connector.maps')), findsNothing);
      expect(find.text('查看全部 4 个已连接'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('my-overview.all-connected')));
      expect(all, 1);
      // The available group still closes on every connector.
      expect(find.text('查看全部 5 个连接器'), findsOneWidget);
    });

    testWidgets('nothing left to connect: no 可连接 title, still every one', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          MyOverview(
            language: 'zh',
            onOpen: (_) {},
            onConnectors: () {},
            connectors: [
              item('calendar', ConnectorAccess.connected),
              item('notifications', ConnectorAccess.askLater),
            ],
          ),
        ),
      );
      expect(find.text('可连接'), findsNothing);
      expect(find.text('查看全部 2 个连接器'), findsOneWidget);
    });

    testWidgets('connected shows three, those with a glance first, and the '
        'rest go to the same 查看全部 (board 1212 ④)', (tester) async {
      var all = 0;
      Future<void> pump(List<ConnectorItem> connectors) => tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: SizedBox(
              height: 1400,
              child: MyOverview(
                language: 'zh',
                onOpen: (_) {},
                onConnectors: () => all++,
                connectors: connectors,
              ),
            ),
          ),
        ),
      );
      final connected = [
        item('music', ConnectorAccess.connected),
        item('calendar', ConnectorAccess.connected, glance: '今天 3 个日程'),
        item('photos', ConnectorAccess.connected),
        item('reminders', ConnectorAccess.connected, glance: '2 项今天到期'),
        item('weather', ConnectorAccess.connected, glance: '晴 12°'),
        item('location', ConnectorAccess.connected),
      ];
      await pump([
        ...connected,
        item('feishu', ConnectorAccess.notRequested),
        item('github', ConnectorAccess.notRequested),
      ]);
      double top(String id) =>
          tester.getTopLeft(find.byKey(ValueKey('connector.$id'))).dy;
      for (final id in ['calendar', 'reminders', 'weather']) {
        expect(find.byKey(ValueKey('connector.$id')), findsOneWidget);
      }
      for (final id in ['music', 'photos', 'location']) {
        expect(find.byKey(ValueKey('connector.$id')), findsNothing);
      }
      expect(top('calendar'), lessThan(top('reminders')));
      expect(top('reminders'), lessThan(top('weather')));
      // Both available ones, then the one way to every connector; 管理 stays.
      expect(top('weather'), lessThan(top('feishu')));
      expect(find.byKey(const ValueKey('connector.github')), findsOneWidget);
      expect(find.text('管理'), findsOneWidget);
      expect(find.text('查看全部 8 个连接器'), findsOneWidget);
      expect(
        tester
            .getTopLeft(
              find.byKey(const ValueKey('my-overview.all-connectors')),
            )
            .dy,
        greaterThan(top('github')),
      );

      // Nothing to connect: the row closes 已连接, with no 可连接 title.
      await pump(connected);
      expect(find.text('可连接'), findsNothing);
      expect(find.text('查看全部 6 个连接器'), findsOneWidget);
      expect(
        tester
            .getTopLeft(
              find.byKey(const ValueKey('my-overview.all-connectors')),
            )
            .dy,
        greaterThan(top('weather')),
      );
      await tester.tap(
        find.byKey(const ValueKey('my-overview.all-connectors')),
      );
      expect(all, 1);
    });

    testWidgets('device card, knowledge, news and the experience code', (
      tester,
    ) async {
      var devices = 0, opened = -1, code = 0;
      await tester.pumpWidget(
        _app(
          MyOverview(
            language: 'zh',
            onOpen: (id) => opened = id,
            device: const MyDeviceStatus(name: 'MacBook', online: true),
            onDevices: () => devices++,
            onExperienceCode: () => code++,
            experienceActive: true,
            experienceDaysLeft: 23,
          ),
        ),
      );
      expect(find.text('我的设备'), findsOneWidget);
      await tester.tap(find.text('全部'));
      expect(devices, 1);
      // The default knowledge card is the empty one.
      expect(find.text('我对你的了解'), findsOneWidget);
      expect(find.text('已开通 · 剩 23 天'), findsOneWidget);
      await tester.tap(find.text('资讯'));
      expect(opened, 1);
      await tester.tap(find.text('体验码'));
      expect(code, 1);
      // What moved to the assistant's page and the header is gone.
      for (final label in ['人设', '记忆', '设置', '关于你']) {
        expect(find.text(label), findsNothing);
      }
    });

    testWidgets('no device card without a status; compact large text fits', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MyOverview(
              language: 'en',
              onOpen: (_) {},
              knowledge: const KnowledgeCard(
                language: 'en',
                text: 'Generated intro',
              ),
              connectors: [item('weather', ConnectorAccess.notRequested)],
            ),
          ),
        ),
      );
      expect(find.text('My devices'), findsNothing);
      expect(find.text('Generated intro'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(ListView), const Offset(0, -800));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  test('Feishu sorts into connected or available by its status', () {
    ConnectorItem feishu(NovaTone tone, bool connect) => feishuConnectorItem((
      label: '已连接',
      tone: tone,
      connect: connect,
    ), language: 'zh');
    expect(feishu(NovaTone.success, false).connected, isTrue);
    expect(feishu(NovaTone.neutral, true).connectable, isTrue);
    final again = feishu(NovaTone.warning, false);
    expect(again.connectable, isTrue);
    expect(again.end, isA<ConnectorFix>());
  });
}
