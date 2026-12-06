import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';

import 'package:nova_mobile/dev/demo_seed.dart';
import 'package:nova_mobile/space/space_storage.dart';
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
      await tester.ensureVisible(shell);
      await tester.pumpAndSettle();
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
      await tester.ensureVisible(phone);
      await tester.pumpAndSettle();
      await tester.tap(phone);
      expect(ran, devCases.firstWhere((c) => c.id == 'phone-number').en);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('the seed tile opens a new Space from the picked file', (
    tester,
  ) async {
    SpaceRecord? opened;
    var prepared = false;
    pickDemoSeed = () async => jsonEncode({
      'pack_id': 'widget',
      'language': 'en',
      'conversations': [
        {
          'id': 'chat:main',
          'turns': [
            {
              'days_ago': -1,
              'clock': '08:00',
              'user': 'hi',
              'assistant': 'Hi.',
            },
          ],
        },
      ],
    });
    addTearDown(() => pickDemoSeed = () async => null);
    final scope = DemoSeedScope(
      open: (space, prepare) async {
        opened = space;
        prepared = true; // The files themselves are covered elsewhere.
        return true;
      },
      child: const SizedBox(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DevTestCasesPage(onRun: (_) {}, seeds: scope),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('dev-seed-import')));
    await tester.pumpAndSettle();
    expect(opened?.name, 'Demo EN');
    expect(opened?.mode, SpaceMode.standalone);
    expect(prepared, isTrue);
    expect(find.textContaining('Demo EN'), findsOneWidget);
  });

  testWidgets('a bundled seed opens with one tap', (tester) async {
    SpaceRecord? opened;
    bundledDemoSeeds = () async => ['assets/dev_seeds/ios-launch-en.json'];
    loadBundledDemoSeed = (asset) async {
      expect(asset, 'assets/dev_seeds/ios-launch-en.json');
      return jsonEncode({
        'pack_id': 'bundled',
        'language': 'en',
        'conversations': [
          {
            'id': 'chat:main',
            'turns': [
              {
                'days_ago': -1,
                'clock': '08:00',
                'user': 'hi',
                'assistant': 'Hi.',
              },
            ],
          },
        ],
      });
    };
    addTearDown(() {
      bundledDemoSeeds = () async => const [];
      loadBundledDemoSeed = (_) async => '{}';
    });
    final scope = DemoSeedScope(
      open: (space, prepare) async {
        opened = space;
        return true;
      },
      child: const SizedBox(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DevTestCasesPage(onRun: (_) {}, seeds: scope),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.byKey(
      const ValueKey('dev-seed-bundled-assets/dev_seeds/ios-launch-en.json'),
    );
    expect(find.text('灌入内置演示：ios-launch-en'), findsOneWidget);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(opened?.mode, SpaceMode.standalone);
  });

  testWidgets('without a scope there is no seed tile', (tester) async {
    await tester.pumpWidget(MaterialApp(home: DevTestCasesPage(onRun: (_) {})));
    expect(find.byKey(const ValueKey('dev-seed-import')), findsNothing);
  });

  testWidgets(
    'seed with calendar_events syncs phone calendar after Space open',
    (tester) async {
      List<DemoCalendarEvent>? synced;
      pickDemoSeed = () async => jsonEncode({
        'pack_id': 'cal',
        'language': 'zh',
        'conversations': [
          {
            'id': 'chat:main',
            'turns': [
              {
                'days_ago': -1,
                'clock': '09:00',
                'user': '晚上七点半上课',
                'assistant': '好。',
              },
            ],
          },
        ],
        'calendar_events': [
          {'title': '口语课', 'day_offset': 0, 'clock': '19:30'},
          {'title': '游泳', 'day_offset': 1, 'clock': '18:30'},
        ],
      });
      syncDemoCalendar = (events) async {
        synced = events;
        return (created: 1, skipped: 1, error: 'permission_denied');
      };
      addTearDown(() {
        pickDemoSeed = () async => null;
        syncDemoCalendar = syncDemoCalendarEvents;
      });
      final scope = DemoSeedScope(
        open: (_, _) async => true,
        child: const SizedBox(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DevTestCasesPage(onRun: (_) {}, seeds: scope),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('dev-seed-import')));
      await tester.pumpAndSettle();
      expect(synced?.map((e) => e.title), ['口语课', '游泳']);
      expect(find.textContaining('1 条手机日程'), findsOneWidget);
      expect(find.textContaining('1 条日程已存在跳过'), findsOneWidget);
      expect(find.textContaining('permission_denied'), findsOneWidget);
    },
  );
}
