import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/diary_page.dart';
import 'package:nova_mobile/ui/my_overview.dart';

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
                life: const {
                  'profile': {'about': 'I build useful tools.', 'version': 1},
                },
                // No generated profile yet: the introduction typed before
                // manual editing was removed is still shown.
                draft: const {},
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
    expect(find.text('Written by you'), findsOneWidget);
    expect(find.text('Tue, Oct 27'), findsOneWidget);
    await tester.tap(find.text('You sounded relieved today.'));
    expect(diary, 1);
    await tester.tap(find.text('Feeds'));
    expect(opened, 1);
    // Goals, to-dos and ideas have their own tab.
    for (final label in ['Goals', 'To-dos', 'Ideas']) {
      expect(find.text(label), findsNothing);
    }
    await pump(onDiary: () => diary++);
    expect(find.text('Nothing yet'), findsOneWidget);
    await pump();
    expect(find.text('Nova’s diary'), findsNothing);
  });
  testWidgets('cleared profile stays cleared and compact large text fits', (
    tester,
  ) async {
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
            life: const {
              'profile': {'about': '', 'version': 2},
            },
            draft: const {'about': 'Generated intro'},
            generatedProfile: const Text('Generated profile'),
            onOpen: (_) {},
          ),
        ),
      ),
    );
    // A profile once edited by hand (version > 0) no longer hides what Nova
    // wrote: there is no editor left to lift that state.
    expect(find.text('Generated intro'), findsOneWidget);
    expect(find.text('Generated profile'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView), const Offset(0, -800));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a generated profile replaces the typed introduction', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MyOverview(
            life: const {
              'profile': {'about': 'Typed long ago', 'version': 3},
            },
            draft: const {
              'about': '',
              'keywords': [
                {'id': 'k1', 'text': 'Planning'},
              ],
            },
            generatedProfile: const Text('Generated profile'),
            language: 'en',
            onOpen: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('Typed long ago'), findsNothing);
    expect(find.text('Generated profile'), findsOneWidget);
  });

  testWidgets(
    'a paired phone tells a typed introduction from a generated one',
    (tester) async {
      Future<void> pump(Map<String, dynamic> draft) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MyOverview(
              key: UniqueKey(),
              life: const {
                'profile': {'about': 'Old role', 'version': 1},
              },
              draft: draft,
              language: 'en',
              onOpen: (_) {},
            ),
          ),
        ),
      );
      // Before a profile exists the Host projects the typed text itself.
      await pump(const {'about': 'Old role', 'source': 'empty'});
      expect(find.text('Old role'), findsOneWidget);
      expect(find.text('Written by you'), findsOneWidget);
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
      expect(find.text('Drafted by Nova'), findsOneWidget);
      // Interests alone are still a profile; topics are short names.
      await pump(const {
        'about': '',
        'source': 'current',
        'interests': ['Running: runs on weekends'],
        'interest_items': [
          {'id': 'i1', 'label': 'Running', 'detail': 'runs on weekends'},
        ],
        'work': [
          {'id': 'w1', 'title': 'Orchard', 'text': 'Keeps building Orchard.'},
        ],
      });
      expect(find.text('Running · Orchard'), findsOneWidget);
      expect(find.text('Drafted by Nova'), findsOneWidget);
      await pump(const {
        'about': '',
        'source': 'current',
        'interests': ['Running'],
      });
      expect(find.text('Running'), findsOneWidget);
    },
  );
}
