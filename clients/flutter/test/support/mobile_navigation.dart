import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/goals_page.dart';
import 'package:nova_mobile/ui/my_overview.dart';
import 'package:nova_mobile/ui/app.dart' show BottomAppBarTabs;

/// The bar's key for [label]; the pet in the middle carries no text.
Finder homeTab(String label) => label == 'Nova'
    ? find.byKey(const ValueKey('home-pet'))
    : find.descendant(
        of: find.byType(BottomAppBarTabs),
        matching: find.text(label),
      );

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
  await tester.tap(find.byTooltip('Settings'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.ensureVisible(find.text(item));
  await tester.pump();
  await tester.tap(find.text(item));
  await tester.pump();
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
    matching: find.text(page == 'Profile' ? 'What Nova knows about you' : page),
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
