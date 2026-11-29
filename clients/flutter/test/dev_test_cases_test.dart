import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/dev_test_cases.dart';

void main() {
  test('every case has a known category and expected tools', () {
    final ids = <String>{};
    for (final c in devCases) {
      expect(devCaseCategories, contains(c.category), reason: c.id);
      expect(c.tools, isNotEmpty, reason: c.id);
      expect(ids.add(c.id), isTrue, reason: 'duplicate ${c.id}');
    }
  });

  test('cases that build on an earlier one say so', () {
    for (final id in [
      'file-edit',
      'schedule-list-delete',
      'memory-recall',
      'memory-forget',
    ]) {
      expect(
        devCases.firstWhere((c) => c.id == id).needs,
        isNotNull,
        reason: id,
      );
    }
  });

  test('the flag is off unless compiled in', () {
    expect(devToolsEnabled, isFalse);
  });

  testWidgets(
    'tapping a case hands over its prompt; Android-only cases stay hidden',
    (tester) async {
      String? ran;
      await tester.pumpWidget(
        MaterialApp(home: DevTestCasesPage(onRun: (p) => ran = p)),
      );
      expect(find.text('开发者测试'), findsOneWidget);
      expect(find.byKey(const ValueKey('dev-case-phone-number')), findsNothing);

      final shell = find.byKey(const ValueKey('dev-case-shell-uname'));
      await tester.scrollUntilVisible(shell, 200);
      await tester.tap(shell);
      expect(ran, devCases.firstWhere((c) => c.id == 'shell-uname').zh);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'English shows the English prompt and Android shows phone cases',
    (tester) async {
      String? ran;
      await tester.pumpWidget(
        MaterialApp(
          home: DevTestCasesPage(language: 'en', onRun: (p) => ran = p),
        ),
      );
      final phone = find.byKey(const ValueKey('dev-case-phone-number'));
      await tester.scrollUntilVisible(phone, 300);
      await tester.tap(phone);
      expect(ran, devCases.firstWhere((c) => c.id == 'phone-number').en);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
