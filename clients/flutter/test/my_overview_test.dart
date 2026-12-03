import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/diary_page.dart';
import 'package:nova_mobile/ui/my_overview.dart';
import 'package:nova_mobile/ui/profile/profile_page.dart';
import 'package:nova_mobile/ui/profile/profile_view.dart';

void main() {
  testWidgets('overview puts the impression and the diary first', (
    tester,
  ) async {
    var opened = -1, diary = 0;
    Future<void> pump({DiaryEntry? entry, VoidCallback? onDiary}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MyOverview(
                profile: ProfileSummary(
                  view: ProfileView.space(const {
                    'source': 'empty',
                  }, written: 'I build useful tools.'),
                  language: 'en',
                ),
                language: 'en',
                diary: entry,
                diaryHint: 'Nothing yet',
                onDiary: onDiary,
                onOpen: (id) => opened = id,
              ),
            ),
          ),
        );
    await pump(
      entry: const DiaryEntry(
        id: 'd',
        day: '2026-10-27',
        text: 'You sounded relieved today.',
      ),
      onDiary: () => diary++,
    );
    expect(find.text('I build useful tools.'), findsOneWidget);
    // Who wrote it lives in the detail sheet, not on the card.
    expect(find.text('Written by you'), findsNothing);
    expect(find.text('Tue, Oct 27'), findsOneWidget);
    await tester.tap(find.text('You sounded relieved today.'));
    expect(diary, 1);
    await tester.tap(find.text('News'));
    expect(opened, 1);
    // The whole card opens the profile, not just a link in its corner.
    await tester.tap(find.text('I build useful tools.'));
    expect(opened, 5);
    // Goals, to-dos and ideas have their own tab.
    for (final label in ['Goals', 'To-dos', 'Ideas']) {
      expect(find.text(label), findsNothing);
    }
    await pump(onDiary: () => diary++);
    expect(find.text('Nothing yet'), findsOneWidget);
    await pump();
    expect(find.text('Nova’s diary'), findsNothing);
  });

  testWidgets('Nova is one card on top that opens 「Nova 的样子」', (tester) async {
    var nova = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MyOverview(
            language: 'zh',
            assistantName: '阿简',
            personaSummary: '简短、务实',
            avatar: const SizedBox.square(dimension: 64),
            onNova: () => nova++,
            onOpen: (_) {},
          ),
        ),
      ),
    );
    final card = find.byKey(const ValueKey('my-overview-nova'));
    expect(
      tester.getTopLeft(card).dy,
      lessThan(tester.getTopLeft(find.text('关于你')).dy),
    );
    expect(find.text('阿简'), findsOneWidget);
    expect(find.text('简短、务实'), findsOneWidget);
    // One entry only: no separate avatar row underneath.
    for (final label in ['我的样子', '头像', '头像与人设']) {
      expect(find.text(label), findsNothing);
    }
    await tester.tap(card);
    expect(nova, 1);
  });

  testWidgets('with memory the Nova card splits into persona and memory', (
    tester,
  ) async {
    var nova = 0, memory = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MyOverview(
            language: 'zh',
            onOpen: (_) {},
            personaSummary: '温和 · 说话直接',
            onNova: () => nova++,
            onMemory: () => memory++,
            memoryCount: 23,
          ),
        ),
      ),
    );
    expect(find.text('人设'), findsOneWidget);
    expect(find.text('温和 · 说话直接'), findsOneWidget);
    expect(find.text('记得 23 件事'), findsOneWidget);
    // The name alone opens nothing: each card is its own way in.
    await tester.tap(find.text('Nova'));
    expect(nova + memory, 0);
    await tester.tap(find.text('人设'));
    expect(nova, 1);
    await tester.tap(find.text('记忆'));
    expect(memory, 1);
  });

  testWidgets('compact large text fits', (tester) async {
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
            profile: ProfileSummary(
              view: ProfileView.space(const {'about': 'Generated intro'}),
            ),
            onOpen: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('Generated intro'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView), const Offset(0, -800));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a profile without an introduction says what it holds', (
    tester,
  ) async {
    Future<void> pump(Map<String, dynamic> draft) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MyOverview(
            key: UniqueKey(),
            profile: ProfileSummary(
              view: ProfileView.space(draft, written: 'Old role'),
              language: 'en',
            ),
            language: 'en',
            onOpen: (_) {},
          ),
        ),
      ),
    );
    // Before a profile exists the Host projects the typed text itself.
    await pump(const {'about': 'Old role', 'source': 'empty'});
    expect(find.text('Old role'), findsOneWidget);
    // A generated profile without an introduction replaces it all the same.
    await pump(const {
      'about': '',
      'source': 'current',
      'keywords': [
        {'id': 'k1', 'text': 'Planning'},
      ],
    });
    expect(find.text('Old role'), findsNothing);
    expect(find.text('Planning'), findsOneWidget);
    // Interests alone are still a profile; topics are short names.
    await pump(const {
      'about': '',
      'source': 'current',
      'interest_items': [
        {'id': 'i1', 'label': 'Running', 'detail': 'runs on weekends'},
      ],
      'work': [
        {'id': 'w1', 'title': 'Orchard', 'text': 'Keeps building Orchard.'},
      ],
    });
    expect(
      find.text('Running · Orchard: Keeps building Orchard.'),
      findsOneWidget,
    );
  });
}
