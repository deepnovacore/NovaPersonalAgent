import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/settings_page.dart';
import 'package:nova_mobile/ui/theme.dart';

void main() {
  testWidgets('a setting opens over the settings page and returns to it', (
    tester,
  ) async {
    var language = 'zh';
    final opened = <String>[];
    late BuildContext home;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) {
            home = context;
            return const Scaffold(body: Text('home'));
          },
        ),
      ),
    );
    unawaited(
      showSettingsPage(
        home,
        language: () => language,
        sections: () => [
          SettingsSection(
            language == 'zh' ? '对话' : 'Chat',
            [
              (
                'language',
                language == 'zh' ? '语言' : 'Language',
                LucideIcons.languages,
              ),
              ('locked', '锁定', LucideIcons.lock),
            ],
            disabled: const {'locked'},
          ),
          const SettingsSection('空', []),
        ],
        onOpen: (id) async {
          opened.add(id);
          final navigator = Navigator.of(home);
          await navigator.push<void>(
            CupertinoPageRoute(
              builder: (_) => const Scaffold(body: Text('child page')),
            ),
          );
          language = 'en';
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('空'), findsNothing);
    await tester.tap(find.text('语言'));
    await tester.tap(find.text('语言'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('child page'), findsOneWidget);
    expect(opened, ['language'], reason: 'a double tap opens it once');
    Navigator.of(tester.element(find.text('child page'))).pop();
    await tester.pumpAndSettle();
    // Back on settings, retitled by the change made in the child page.
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Language'), findsOneWidget);
    await tester.tap(find.text('锁定'));
    await tester.pumpAndSettle();
    expect(opened, ['language']);
  });

  testWidgets('groups tint their icons and the identity card leads', (
    tester,
  ) async {
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    var looks = 0;
    late BuildContext home;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) {
            home = context;
            return const Scaffold(body: Text('home'));
          },
        ),
      ),
    );
    unawaited(
      showSettingsPage(
        home,
        language: () => 'zh',
        header: () => SettingsIdentityCard(
          avatar: avatar,
          name: 'NearSide',
          where: '在这台手机上',
          language: 'zh',
          onDevice: true,
          onTap: () => looks++,
        ),
        sections: () => [
          SettingsSection('对话', [
            ('language', '语言', LucideIcons.globe),
          ], hue: NovaHue.conversation),
          SettingsSection('数据', [('sync', '本机事项', LucideIcons.refreshCw)]),
        ],
        onOpen: (_) async {},
      ),
    );
    await tester.pumpAndSettle();

    final tiles = tester
        .widgetList<NovaIconTile>(find.byType(NovaIconTile))
        .toList();
    expect(tiles.map((t) => t.color), [NovaHue.conversation, null]);

    expect(find.text('在这台手机上 · 本地模型'), findsOneWidget);
    final card = tester.getRect(
      find.byKey(const ValueKey('settings.identity')),
    );
    expect(card.top, lessThan(tester.getRect(find.text('对话')).top));
    await tester.tap(find.text('NearSide'));
    await tester.pump();
    expect(looks, 1);
  });
}
