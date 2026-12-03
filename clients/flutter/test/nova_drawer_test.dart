import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/nova_drawer.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/theme.dart';

void main() {
  testWidgets('every row closes the drawer first, then acts', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    final scaffold = GlobalKey<ScaffoldState>();
    final done = <String>[];
    void act(String id) => done.add(id);

    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          key: scaffold,
          drawer: NovaDrawer(
            avatar: avatar,
            title: 'NovaCore',
            subtitle: '独立运行',
            headerActions: [
              NovaDrawerItem(
                id: 'switch_space',
                icon: LucideIcons.arrowLeftRight,
                label: '切换空间',
                onTap: () => act('switch'),
              ),
            ],
            items: [
              NovaDrawerItem(
                id: 'new_task',
                icon: LucideIcons.squarePen,
                label: '新任务',
                onTap: () => act('new'),
              ),
              const NovaDrawerItem(
                id: 'off',
                icon: LucideIcons.ban,
                label: '不可用',
                onTap: null,
              ),
            ],
            recent: const [(id: 't1', title: '订明晚的位子')],
            onRecent: (id) => act('recent:$id'),
            trailingItems: [
              NovaDrawerItem(
                id: 'clear',
                icon: LucideIcons.trash2,
                label: '清空对话',
                destructive: true,
                onTap: () => act('clear'),
              ),
            ],
            onSettings: () => act('settings'),
          ),
          body: const SizedBox.expand(),
        ),
      ),
    );
    Future<void> open() async {
      scaffold.currentState!.openDrawer();
      await tester.pumpAndSettle();
    }

    await open();
    expect(
      tester.getSize(find.byKey(const ValueKey('nova.drawer'))).width,
      novaDrawerWidth(393),
    );
    expect(find.text('最近聊过'), findsOneWidget);
    for (final (key, id) in [
      ('drawer.new_task', 'new'),
      ('drawer.recent.t1', 'recent:t1'),
      ('drawer.clear', 'clear'),
      ('drawer.switch_space', 'switch'),
      ('drawer.settings', 'settings'),
    ]) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
      expect(done.last, id);
      expect(scaffold.currentState!.isDrawerOpen, isFalse);
      await open();
    }
    await tester.tap(find.byKey(const ValueKey('drawer.off')));
    await tester.pumpAndSettle();
    expect(scaffold.currentState!.isDrawerOpen, isTrue);
    expect(done, hasLength(5));
  });

  test('the drawer leaves the page in view on any phone', () {
    expect(novaDrawerWidth(320), closeTo(268.8, .01));
    expect(novaDrawerWidth(430), 320);
  });

  testWidgets('hued rows get a tinted well, the primary row the wash', (
    tester,
  ) async {
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    final scaffold = GlobalKey<ScaffoldState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          key: scaffold,
          drawer: NovaDrawer(
            avatar: avatar,
            title: 'Nova',
            subtitle: '在这台手机上',
            onDevice: true,
            items: [
              NovaDrawerItem(
                id: 'call',
                icon: LucideIcons.audioLines,
                label: '电话',
                hue: NovaHue.conversation,
                onTap: () {},
              ),
              const NovaDrawerItem(
                id: 'off',
                icon: LucideIcons.ban,
                label: '不可用',
                hue: Color(0xff000000),
                onTap: null,
              ),
            ],
            trailingItems: [
              NovaDrawerItem(
                id: 'new_task',
                icon: LucideIcons.squarePen,
                label: '开个新话题',
                primary: true,
                onTap: () {},
              ),
            ],
            onSettings: () {},
          ),
          body: const SizedBox.expand(),
        ),
      ),
    );
    scaffold.currentState!.openDrawer();
    await tester.pumpAndSettle();

    final wells = tester
        .widgetList<NovaIconTile>(find.byType(NovaIconTile))
        .map((t) => t.color)
        .toList();
    expect(wells, [NovaHue.conversation, Nova.tertiary]);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('drawer.card')),
        matching: find.text('电话'),
      ),
      findsOneWidget,
    );
    final material = tester.widget<Material>(
      find
          .ancestor(of: find.text('开个新话题'), matching: find.byType(Material))
          .first,
    );
    expect(material.color, Nova.wash);
    expect(find.byKey(const ValueKey('drawer.onDevice')), findsOneWidget);
    expect(find.text('在这台手机上 · 本地模型'), findsOneWidget);
  });
}
