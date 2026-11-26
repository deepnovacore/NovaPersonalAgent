import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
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
}
