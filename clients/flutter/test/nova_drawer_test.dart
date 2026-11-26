import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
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
                label: '切换 Space',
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
}
