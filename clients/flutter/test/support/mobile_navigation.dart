import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/goals_page.dart';
import 'package:nova_mobile/ui/my_overview.dart';
import 'package:nova_mobile/ui/app.dart' show BottomAppBarTabs;

/// The bar's key for [label].
Finder homeTab(String label) => find.descendant(
  of: find.byType(BottomAppBarTabs),
  matching: find.text(label),
);

/// Opens the left drawer from whichever root page is showing.
Future<void> openDrawer(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('home.menu')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// Opens the full-screen settings page through the drawer.
Future<void> openSettings(WidgetTester tester) async {
  await openDrawer(tester);
  await tester.tap(find.byKey(const ValueKey('drawer.settings')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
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
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  await tester.tap(
    find.descendant(
      of: find.byType(BottomAppBarTabs),
      matching: find.text('Me'),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await openSettings(tester);
  await scrollSettingsTo(tester, item);
  await tester.pump();
  await tester.tap(find.text(item));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  // Let the page cover settings so only its own back key is on stage.
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> openLibrary(WidgetTester tester, String page) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  final section = switch (page) {
    'Goals' => 'Goals',
    'Todos' => 'To-dos',
    'Ideas' => 'Ideas',
    _ => null,
  };
  await tester.tap(
    find.descendant(
      of: find.byType(BottomAppBarTabs),
      matching: find.text(section == null ? 'Me' : 'Goals'),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  if (section != null) {
    await tester.tap(
      find.descendant(of: find.byType(GoalsPage), matching: find.text(section)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    return;
  }
  final entry = find.descendant(
    of: find.byType(MyOverview),
    matching: find.text(switch (page) {
      'Profile' => 'About you',
      'Feeds' => 'News',
      _ => page,
    }),
  );
  await tester.ensureVisible(entry);
  // The compact profile card can push a library row below the fold; advance the
  // scroll started by ensureVisible before tapping its reveal position. Avoid
  // pumpAndSettle: the shell legitimately keeps a progress animation running.
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(entry);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}
