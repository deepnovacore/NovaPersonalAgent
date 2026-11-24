import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/my_overview.dart';

void main() {
  testWidgets(
    'overview shows saved content, filters completed goals and routes previews',
    (tester) async {
      var opened = -1;
      final life = <String, dynamic>{
        'profile': {'about': 'I build useful tools.', 'version': 1},
        'goals': [
          {'title': 'Done goal', 'status': 'done'},
          {
            'title': 'Ship a useful prototype',
            'status': 'active',
            'note': 'Start with the core experience',
          },
        ],
        'ideas': [
          {
            'title': 'Older thought',
            'status': 'active',
            'updated_at': '2026-01-01',
          },
          {
            'title': 'Latest thought',
            'status': 'active',
            'updated_at': '2026-02-01',
          },
          {'title': 'Archived thought', 'status': 'archived'},
        ],
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MyOverview(
              life: life,
              // No generated profile yet: the introduction typed before
              // manual editing was removed is still shown.
              draft: const {},
              language: 'en',
              onOpen: (id) => opened = id,
            ),
          ),
        ),
      );
      expect(find.text('I build useful tools.'), findsOneWidget);
      expect(find.text('Written by you'), findsOneWidget);
      expect(find.text('Done goal'), findsNothing);
      await tester.tap(find.text('Ship a useful prototype'));
      expect(opened, 4);
      await tester.scrollUntilVisible(find.text('Latest thought'), 150);
      expect(find.text('Archived thought'), findsNothing);
      await tester.tap(find.text('Latest thought'));
      expect(opened, 3);
      await tester.scrollUntilVisible(find.text('Feeds'), 150);
      await tester.tap(find.text('Feeds'));
      expect(opened, 1);
      expect(find.text('Briefs and recommendations'), findsOneWidget);
      // Each collection previews only its newest entry beside the count.
      expect(find.text('Older thought'), findsNothing);
      expect(find.text('2'), findsOneWidget);
    },
  );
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
