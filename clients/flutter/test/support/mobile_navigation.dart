import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/my_overview.dart';
import 'package:nova_mobile/ui/app.dart' show BottomAppBarTabs;

/// The bar's key for [label].
Finder homeTab(String label) => find.descendant(
  of: find.byType(BottomAppBarTabs),
  matching: find.text(label),
);

/// Opens the full-screen settings page from the header's settings key. Only
/// the chat and 我的 tabs carry it; from any other tab, go to 我的 first.
Future<void> openSettings(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  final key = find.byKey(const ValueKey('home.settings'));
  if (key.evaluate().isEmpty) {
    await tester.tap(homeTab('Me'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }
  await tester.tap(key);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

/// Settings builds its rows lazily: scroll until [item] is built, then fully
/// on screen.
Future<void> scrollSettingsTo(WidgetTester tester, String item) async {
  await tester.scrollUntilVisible(
    find.text(item),
    200,
    scrollable: find
        .descendant(
          of: find.byKey(const ValueKey('settings.list')),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.ensureVisible(find.text(item));
  await tester.pump();
}

Future<void> openSettingsItem(WidgetTester tester, String item) async {
  await openSettings(tester);
  await scrollSettingsTo(tester, item);
  await tester.pump();
  await tester.tap(find.text(item));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  // Let the page cover settings so only its own back key is on stage.
  await tester.pump(const Duration(milliseconds: 500));
}

/// Opens a library page from where the shell keeps it now: Goals is its own
/// tab; About you (the knowledge card) and News sit on 我的.
Future<void> openLibrary(WidgetTester tester, String page) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  if (page == 'Goals') {
    await tester.tap(homeTab('Goals'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    return;
  }
  await tester.tap(homeTab('Me'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  final entry = find.descendant(
    of: find.byType(MyOverview),
    matching: find.byKey(
      ValueKey(switch (page) {
        'Profile' => 'knowledge-card',
        'Feeds' => 'my-overview.news',
        _ => throw ArgumentError.value(page, 'page', 'no library entry'),
      }),
    ),
  );
  // 我的 builds its rows lazily: scroll until the entry is built, then fully
  // on screen. Avoid pumpAndSettle: the shell legitimately keeps a progress
  // animation running.
  await tester.scrollUntilVisible(
    entry,
    200,
    scrollable: find
        .descendant(
          of: find.byType(MyOverview),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.ensureVisible(entry);
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(entry);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}
