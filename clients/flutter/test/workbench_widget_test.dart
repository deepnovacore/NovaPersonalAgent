import 'dart:convert';

import 'package:flutter/cupertino.dart'
    show CupertinoActionSheetAction, CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/goal_card.dart';
import 'package:nova_mobile/ui/workbench_page.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/task_details.dart';

void main() {
  testWidgets('Feeds renders ranked and saved desktop news from cache', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => false);
    addTearDown(store.dispose);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'news': {
        'items': [
          {
            'id': 'n',
            'title': 'Desktop article',
            'summary': 'Cached summary',
            'url': 'https://example.com',
          },
        ],
        'saved': [
          {
            'id': 's',
            'title': 'Saved desktop article',
            'summary': 'Saved summary',
          },
        ],
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(store: store, page: 1, onSettings: () {}),
      ),
    );
    expect(find.text('Desktop article'), findsOneWidget);
    expect(find.text('Cached summary'), findsOneWidget);
    await tester.tap(find.text('Desktop article'));
    await tester.pumpAndSettle();
    expect(find.text('Cached summary'), findsNWidgets(2));
    expect(find.text('Open original'), findsOneWidget);
    Navigator.of(tester.element(find.text('Open original'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved'));
    await tester.pumpAndSettle();
    expect(find.text('Saved desktop article'), findsOneWidget);
  });

  testWidgets('news narrows to a topic and keeps sources in the menu', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => false);
    addTearDown(store.dispose);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'news': {
        'interests': [
          {'text': 'running'},
          {'text': 'machine learning'},
        ],
        'sources': [
          {'id': 'a', 'name': 'Source A', 'last_success': null},
          {'id': 'c', 'name': 'Source C', 'error': 'source_unavailable'},
        ],
        'items': [
          {'id': '1', 'title': 'Marathon running season opens'},
          {'id': '2', 'title': 'A new riverside walk'},
          {'id': '3', 'title': 'New approaches to learning'},
        ],
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(store: store, page: 1, onSettings: () {}),
      ),
    );
    // Source health is not in the list while some sources still work.
    expect(find.text('Source C'), findsNothing);
    expect(find.textContaining('Some sources'), findsNothing);
    expect(find.text('A new riverside walk'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('news.topic.running')));
    await tester.pump();
    expect(find.text('Marathon running season opens'), findsOneWidget);
    expect(find.text('A new riverside walk'), findsNothing);
    // Partial matches count, as they do for the ranking.
    await tester.tap(find.byKey(const ValueKey('news.topic.machine learning')));
    await tester.pump();
    expect(find.text('New approaches to learning'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('news.menu')));
    await tester.pumpAndSettle();
    expect(find.text('Source C'), findsOneWidget);
    expect(find.text('Temporarily unavailable'), findsOneWidget);
  });

  testWidgets('news filters sit in one row; the app bar opens the sources', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => false);
    final menu = ValueNotifier(0);
    addTearDown(store.dispose);
    addTearDown(menu.dispose);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'news': {
        'interests': [
          {'text': 'running'},
        ],
        'sources': [
          {'id': 'a', 'name': 'Source A', 'last_success': null},
        ],
        'items': [
          {'id': '1', 'title': 'Marathon running season opens'},
          {'id': '2', 'title': 'A new riverside walk'},
        ],
        'saved': [
          {'id': '3', 'title': 'Kept for later', 'saved': true},
        ],
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(
          store: store,
          page: 1,
          showHeading: false,
          newsMenuRequests: menu,
          onSettings: () {},
        ),
      ),
    );
    // No header row of its own: the host's app bar has the menu button.
    expect(find.byKey(const ValueKey('news.menu')), findsNothing);
    expect(find.byType(CupertinoSlidingSegmentedControl<bool>), findsNothing);
    await tester.tap(find.byKey(const ValueKey('news.saved')));
    await tester.pumpAndSettle();
    expect(find.text('Kept for later'), findsOneWidget);
    expect(find.text('A new riverside walk'), findsNothing);
    // Picking a topic leaves Saved.
    await tester.tap(find.byKey(const ValueKey('news.topic.running')));
    await tester.pumpAndSettle();
    expect(find.text('Marathon running season opens'), findsOneWidget);
    expect(find.text('Kept for later'), findsNothing);
    menu.value++;
    await tester.pumpAndSettle();
    expect(find.text('Source A'), findsOneWidget);
  });

  testWidgets('news says so only when every source fails', (tester) async {
    final store = PersonalStore(send: (_) => false);
    addTearDown(store.dispose);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'news': {
        'interests': [],
        'sources': [
          {'id': 'c', 'name': 'Source C', 'error': 'source_unavailable'},
        ],
        'items': [],
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(store: store, page: 1, onSettings: () {}),
      ),
    );
    expect(
      find.text('Sources are unreachable right now. Try again in a moment.'),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('Todos edits use the item version', (tester) async {
    final sent = <Map<String, dynamic>>[];
    final store = PersonalStore(
      send: (v) {
        sent.add(v);
        return true;
      },
    );
    addTearDown(store.dispose);
    store.setConnected(true, instance: 'one');
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [
          {
            'kind': 'todo',
            'id': 't',
            'title': 'Write report',
            'note': '',
            'status': 'open',
            'version': 3,
          },
        ],
        'ideas': [],
        'goals': [],
        'profile': {'about': '', 'version': 0},
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkbenchPage(store: store, page: 2, onSettings: () {}),
        ),
      ),
    );
    expect(find.text('Write report'), findsOneWidget);
    expect(find.text('Other todos'), findsOneWidget);
    await tester.tap(find.byType(RoundCheck));
    await tester.pump();
    expect(sent.last['method'], 'life.mutate');
    expect(sent.last['params'], containsPair('expected_version', 3));
    final id = sent.last['request_id'];
    store.receive({
      'type': 'personal.result',
      'request_id': id,
      'ok': false,
      'error': 'version_conflict',
    });
    await tester.pump();
    expect(find.textContaining('another device'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });
  testWidgets('Feeds show the offline snapshot without enabling writes', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => false);
    addTearDown(store.dispose);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [],
        'ideas': [],
        'goals': [],
        'profile': {'about': 'Engineer', 'version': 2},
      },
      'memory': {'entries': []},
      'tasks': [],
      'feed': [],
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkbenchPage(store: store, page: 1, onSettings: () {}),
        ),
      ),
    );
    expect(find.textContaining('Offline'), findsWidgets);
    expect(find.text('Feeds'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });
  testWidgets('Todos groups each item once and collapses completed items', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => false);
    addTearDown(store.dispose);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [
          for (final pair in [
            ('Due item', 'open'),
            ('Doing item', 'doing'),
            ('Waiting item', 'waiting'),
            ('Done item', 'done'),
          ])
            {
              'id': pair.$1,
              'kind': 'todo',
              'title': pair.$1,
              'status': pair.$2,
              'due': '2020-01-01',
            },
        ],
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(store: store, page: 2, onSettings: () {}),
      ),
    );
    expect(find.text('Due item'), findsOneWidget);
    expect(find.text('Doing item'), findsOneWidget);
    expect(find.text('Waiting item'), findsOneWidget);
    expect(find.text('Done item'), findsNothing);
    await tester.scrollUntilVisible(find.text('Completed (1)'), 150);
    await tester.tap(find.text('Completed (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Done item'), findsOneWidget);
  });

  testWidgets(
    'Reminders sort cards and Discuss opens its topic before switching',
    (tester) async {
      final sent = <Map<String, dynamic>>[];
      final store = PersonalStore(
        send: (value) {
          sent.add(value);
          return true;
        },
      );
      addTearDown(store.dispose);
      store.setConnected(true);
      store.receive({
        'type': 'personal.state',
        'revision': 1,
        'feed': [
          for (final pair in [('Low', 1), ('High', 10)])
            {
              'id': pair.$1,
              'title': pair.$1,
              'priority': pair.$2,
              'lifecycle': 'active',
              'user_state': 'new',
              'delivery': {'presented_at': 'already'},
            },
        ],
      });
      var opened = false;
      await tester.pumpWidget(
        MaterialApp(
          home: WorkbenchPage(
            store: store,
            page: 0,
            onSettings: () {},
            onOpenConversation: () => opened = true,
          ),
        ),
      );
      expect(
        tester.getTopLeft(find.text('High')).dy,
        lessThan(tester.getTopLeft(find.text('Low')).dy),
      );
      await tester.tap(find.text('Discuss').first);
      await tester.pump();
      expect(sent.last['method'], 'conversations.open_feed');
      expect(sent.last['params'], {'feed_id': 'High'});
      expect(opened, false);
      store.receive({
        'type': 'personal.result',
        'request_id': sent.last['request_id'],
        'ok': true,
        'data': {},
      });
      await tester.pump();
      expect(opened, true);
      await tester.pumpWidget(const SizedBox());
      store.setConnected(false);
      await tester.pump();
    },
  );

  testWidgets('Ideas keep their + key; the Goals page has none', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => true);
    addTearDown(store.dispose);
    store.setConnected(true);
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(store: store, page: 3, onSettings: () {}),
      ),
    );
    expect(find.byTooltip('New idea'), findsOneWidget);
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(
          key: const ValueKey('goals'),
          store: store,
          page: 4,
          onSettings: () {},
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('New goal'), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });

  testWidgets('a goal card shows its next step; the circle ticks it off', (
    tester,
  ) async {
    final sent = <Map<String, dynamic>>[];
    final store = PersonalStore(
      send: (v) {
        sent.add(v);
        return true;
      },
    );
    addTearDown(store.dispose);
    store.setConnected(true, instance: 'one');
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [
          {
            'kind': 'todo',
            'id': 'later',
            'title': 'Book a race',
            'goal_id': 'g',
            'status': 'open',
            'version': 1,
            'created_at': '2026-11-02T08:00:00Z',
          },
          {
            'kind': 'todo',
            'id': 'first',
            'title': 'Run 5 km',
            'goal_id': 'g',
            'status': 'open',
            'version': 4,
            'created_at': '2026-11-01T08:00:00Z',
          },
        ],
        'ideas': [],
        'goals': [
          {
            'kind': 'goal',
            'id': 'g',
            'title': 'Run a half marathon',
            'status': 'active',
            'version': 2,
          },
          {
            'kind': 'goal',
            'id': 'p',
            'title': 'Learn piano',
            'status': 'paused',
            'version': 1,
          },
        ],
        'profile': {'about': '', 'version': 0},
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkbenchPage(store: store, page: 4, onSettings: () {}),
        ),
      ),
    );
    final active = find.byKey(const ValueKey('goal.g'));
    expect(
      find.descendant(of: active, matching: find.text('Next: Run 5 km')),
      findsOneWidget,
    );
    // A paused goal says how to pick it up, and has nothing to tick.
    final paused = find.byKey(const ValueKey('goal.p'));
    expect(
      find.descendant(
        of: paused,
        matching: find.text('Paused. Tap to pick it up again'),
      ),
      findsOneWidget,
    );
    expect(tester.widget<GoalCard>(paused).onCheck, isNull);
    // Ticking the circle marks that step done, at its own version.
    final before = sent.length;
    tester.widget<GoalCard>(active).onCheck!();
    // A second tap while the first is on its way sends nothing more.
    tester.widget<GoalCard>(active).onCheck!();
    await tester.pump();
    expect(sent.length, before + 1);
    expect(tester.widget<GoalCard>(active).checkBusy, isTrue);
    expect(sent.last['method'], 'life.mutate');
    expect(sent.last['params'], containsPair('id', 'first'));
    expect(sent.last['params'], containsPair('expected_version', 4));
    expect(jsonEncode(sent.last['params']), contains('"done"'));
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });

  testWidgets('a swipe archives a goal only after the user confirms', (
    tester,
  ) async {
    final sent = <Map<String, dynamic>>[];
    final store = PersonalStore(
      send: (v) {
        sent.add(v);
        return true;
      },
    );
    addTearDown(store.dispose);
    store.setConnected(true, instance: 'one');
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [],
        'ideas': [],
        'goals': [
          {
            'kind': 'goal',
            'id': 'g',
            'title': 'Run a half marathon',
            'status': 'active',
            'version': 2,
          },
        ],
        'profile': {'about': '', 'version': 0},
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkbenchPage(store: store, page: 4, onSettings: () {}),
        ),
      ),
    );
    final before = sent.length;
    await tester.drag(find.text('Run a half marathon'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Archive the goal “Run a half marathon”? It will no longer show on '
        'the Goals page.',
      ),
      findsOneWidget,
    );
    // Cancel sends nothing.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(sent.length, before);
    await tester.drag(find.text('Run a half marathon'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CupertinoActionSheetAction, 'Archive'),
    );
    await tester.pump();
    expect(sent.length, before + 1);
    expect(sent.last['params'], containsPair('id', 'g'));
    expect(jsonEncode(sent.last['params']), contains('"archived"'));
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });

  testWidgets('a goal card opens the whole goal: criteria, progress, every '
      'step, and its actions', (tester) async {
    final sent = <Map<String, dynamic>>[];
    final store = PersonalStore(
      send: (v) {
        sent.add(v);
        return true;
      },
    );
    addTearDown(store.dispose);
    store.setConnected(true, instance: 'one');
    Map<String, dynamic> todo(String id, String title, String status) => {
      'kind': 'todo',
      'id': id,
      'title': title,
      'goal_id': 'g',
      'status': status,
      'version': 1,
      'created_at': '2026-11-0${id.length}T08:00:00Z',
    };
    void state(int revision, List<Map<String, dynamic>> todos) => store.receive(
      {
        'type': 'personal.state',
        'revision': revision,
        'life': {
          'todos': todos,
          'ideas': [],
          'goals': [
            {
              'kind': 'goal',
              'id': 'g',
              'title': 'Run a half marathon',
              'status': 'active',
              'success_criteria': 'Finish under 2 hours',
              'progress': {
                'done': todos.where((t) => t['status'] == 'done').length,
                'total': todos.where((t) => t['status'] != 'cancelled').length,
              },
              'version': 2,
            },
          ],
          'profile': {'about': '', 'version': 0},
        },
      },
    );
    state(1, [
      todo('a', 'Buy shoes', 'done'),
      todo('bb', 'Run 5 km', 'open'),
      todo('ccc', 'Book a race', 'open'),
      todo('dddd', 'Skipped', 'cancelled'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkbenchPage(store: store, page: 4, onSettings: () {}),
        ),
      ),
    );
    await tester.tap(find.text('Run a half marathon'));
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('goal.detail.g'));
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('Finish under 2 hours')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('1/3 steps')),
      findsOneWidget,
    );
    // Open steps first, done ones after; cancelled ones stay out.
    final titles = [
      for (final tile in tester.widgetList<NovaTile>(
        find.descendant(of: sheet, matching: find.byType(NovaTile)),
      ))
        tile.title,
    ];
    expect(titles, ['Run 5 km', 'Book a race', 'Buy shoes']);
    // Any step can be ticked from here, not just the next one.
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('Book a race'),
          matching: find.byType(NovaTile),
        ),
        matching: find.byType(RoundCheck),
      ),
    );
    await tester.pump();
    expect(sent.last['params'], containsPair('id', 'ccc'));
    expect(jsonEncode(sent.last['params']), contains('"done"'));
    // The sheet follows the store.
    state(2, [
      todo('a', 'Buy shoes', 'done'),
      todo('bb', 'Run 5 km', 'open'),
      todo('ccc', 'Book a race', 'done'),
    ]);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: sheet, matching: find.text('2/3 steps')),
      findsOneWidget,
    );
    // The goal's own actions come from the same menu as before.
    await tester.tap(find.byKey(const ValueKey('goal.detail.more')));
    await tester.pumpAndSettle();
    expect(find.text('Pause'), findsOneWidget);
    expect(find.text('Complete'), findsOneWidget);
    expect(find.text('Archive'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });

  testWidgets('an empty Goals page offers five directions and one of your own', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => true);
    addTearDown(store.dispose);
    store.setConnected(true);
    final delegated = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(
          store: store,
          page: 4,
          onSettings: () {},
          onDelegate: delegated.add,
        ),
      ),
    );
    await tester.pump();
    for (final area in [
      'Health',
      'Relationships',
      'Money',
      'Work and study',
      'Hobbies',
    ]) {
      final card = find.byKey(ValueKey('goals.starter.$area'));
      expect(card, findsOneWidget, reason: area);
      expect(tester.widget(card), isA<GoalCard>());
    }
    expect(find.byKey(const ValueKey('goals.starter.own')), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is GoalCard &&
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('goals.starter.'),
      ),
      findsNWidgets(6),
    );
    await tester.tap(find.byKey(const ValueKey('goals.starter.Money')));
    expect(
      delegated.single,
      'I want to set a money goal: save 20,000 within six months. Every Sunday go over what I spent that week with me',
    );
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });

  testWidgets('with goals set, the directions stay a swipe away', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => true);
    addTearDown(store.dispose);
    store.setConnected(true);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [],
        'goals': [
          {
            'kind': 'goal',
            'id': 'g',
            'title': 'Run three times a week',
            'status': 'active',
            'version': 1,
          },
        ],
      },
    });
    final delegated = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(
          store: store,
          page: 4,
          onSettings: () {},
          onDelegate: delegated.add,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('goals.starters')), findsNothing);
    expect(find.text('Add another direction'), findsOneWidget);
    final keys = [
      for (final w in tester.widgetList(
        find.descendant(
          of: find.byKey(const ValueKey('goals.more')),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Material &&
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('goals.more.'),
          ),
        ),
      ))
        (w.key! as ValueKey<String>).value,
    ];
    // The running goal covers Health: it goes quiet and last.
    expect(keys, [
      'goals.more.Relationships',
      'goals.more.Money',
      'goals.more.Work and study',
      'goals.more.Hobbies',
      'goals.more.Health',
      'goals.more.own',
    ]);
    expect(
      tester
          .widget<Opacity>(
            find
                .ancestor(
                  of: find.byKey(const ValueKey('goals.more.Health')),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity,
      .5,
    );
    await tester.tap(find.byKey(const ValueKey('goals.more.Relationships')));
    expect(
      delegated.single,
      'I want to set a relationships goal: call my parents every week. Remind me on Saturday evening and ask afterwards how they are',
    );
    // The screen reader can start one too.
    final semantics = tester.ensureSemantics();
    await tester.pump();
    final money = find.bySemanticsLabel(RegExp('Add another direction.*Money'));
    expect(
      tester
          .getSemantics(money)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
    tester.semantics.tap(
      find.semantics.byLabel(RegExp('Add another direction.*Money')),
    );
    expect(
      delegated.last,
      'I want to set a money goal: save 20,000 within six months. Every Sunday go over what I spent that week with me',
    );
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });

  testWidgets('Todo details save retains the version and closes cleanly', (
    tester,
  ) async {
    final sent = <Map<String, dynamic>>[];
    final store = PersonalStore(
      send: (v) {
        sent.add(v);
        return true;
      },
    );
    addTearDown(store.dispose);
    store.setConnected(true);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [
          {
            'kind': 'todo',
            'id': 't',
            'title': 'Original',
            'status': 'open',
            'version': 7,
            'note': '',
          },
        ],
        'goals': [],
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(store: store, page: 2, onSettings: () {}),
      ),
    );
    await tester.tap(find.text('Original'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Updated');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(sent.last['params'], containsPair('expected_version', 7));
    expect(sent.last['params'], containsPair('title', 'Updated'));
    store.receive({
      'type': 'personal.result',
      'request_id': sent.last['request_id'],
      'ok': true,
      'data': {},
    });
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });

  testWidgets(
    'Dismissing task details before discussion reply keeps the page',
    (tester) async {
      final sent = <Map<String, dynamic>>[];
      final store = PersonalStore(
        send: (v) {
          sent.add(v);
          return true;
        },
      );
      addTearDown(store.dispose);
      store.setConnected(true);
      store.receive({
        'type': 'personal.state',
        'revision': 1,
        'tasks': [
          {
            'id': 'task',
            'goal': 'Review task',
            'phase': 'running',
            'conversation_id': 'chat',
          },
        ],
      });
      var opened = false;
      await tester.pumpWidget(
        MaterialApp(
          home: WorkbenchPage(
            store: store,
            page: 0,
            onSettings: () {},
            onOpenConversation: () => opened = true,
          ),
        ),
      );
      await tester.tap(find.text('Review task'));
      await tester.pump();
      store.receive({
        'type': 'personal.result',
        'request_id': sent.last['request_id'],
        'ok': true,
        'data': {
          'id': 'task',
          'goal': 'Review task',
          'phase': 'running',
          'events': {'items': [], 'next': 0},
        },
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discuss / add input in NearSide'));
      await tester.pump();
      final request = sent.last['request_id'];
      Navigator.of(
        tester.element(find.text('Discuss / add input in NearSide')),
      ).pop();
      await tester.pumpAndSettle();
      store.receive({
        'type': 'personal.result',
        'request_id': request,
        'ok': true,
        'data': {},
      });
      await tester.pumpAndSettle();
      expect(find.text('Reminders'), findsOneWidget);
      expect(opened, false);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      store.setConnected(false);
      await tester.pump();
    },
  );
  testWidgets(
    'Task cancel receipt stays current until a newer snapshot arrives',
    (tester) async {
      final sent = <Map<String, dynamic>>[];
      final store = PersonalStore(
        send: (v) {
          sent.add(v);
          return true;
        },
      );
      addTearDown(store.dispose);
      store.setConnected(true);
      final task = <String, dynamic>{
        'id': 'task',
        'goal': 'Run check',
        'phase': 'running',
        'control_revision': 1,
        'goal_revision': 1,
      };
      store.receive({
        'type': 'personal.state',
        'revision': 1,
        'tasks': [task],
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TaskDetails(store: store, task: task, onDiscuss: () async {}),
          ),
        ),
      );
      store.receive({
        'type': 'personal.result',
        'request_id': sent.last['request_id'],
        'ok': true,
        'data': {
          ...task,
          'events': {'items': [], 'next': 0},
        },
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel task'));
      await tester.pump();
      expect(sent.last['method'], 'tasks.cancel');
      store.receive({
        'type': 'personal.result',
        'request_id': sent.last['request_id'],
        'ok': true,
        'data': {...task, 'phase': 'cancelled', 'control_revision': 2},
      });
      await tester.pumpAndSettle();
      expect(find.text('Cancel task'), findsNothing);
      expect(find.textContaining('Cancelled'), findsOneWidget);
      store.receive({
        'type': 'personal.state',
        'revision': 2,
        'tasks': [
          {...task, 'phase': 'completed', 'control_revision': 3},
        ],
      });
      await tester.pump();
      expect(find.textContaining('Completed'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      store.setConnected(false);
      await tester.pump();
    },
  );

  testWidgets('Life tabs show desktop suggestions and send context commands', (
    tester,
  ) async {
    final sent = <Map<String, dynamic>>[];
    final store = PersonalStore(
      send: (v) {
        sent.add(v);
        return true;
      },
    );
    addTearDown(store.dispose);
    store.setConnected(true);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {'todos': [], 'ideas': [], 'goals': []},
      'workbench_context': {
        'status': 'ready',
        'recap': {
          'text': 'Busy with the workbench',
          'projects': [
            {'name': 'NearSide', 'line': 'Polish mobile'},
          ],
        },
        'cards': [
          {
            'id': 't1',
            'tab': 'todos',
            'title': 'Verify a task',
            'why': 'Acceptance matters',
            'next': 'Open the workbench',
            'source_count': 2,
          },
          {
            'id': 'g1',
            'tab': 'goals',
            'title': 'Daily assistant',
            'body': 'Use NearSide every day',
            'source_count': 1,
          },
        ],
      },
    });
    String? delegated;
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(
          store: store,
          page: 2,
          onSettings: () {},
          onDelegate: (text) => delegated = text,
        ),
      ),
    );
    expect(find.text('Busy with the workbench'), findsOneWidget);
    expect(find.text('Verify a task'), findsOneWidget);
    expect(find.text('Daily assistant'), findsNothing);
    expect(find.text('Based on 2 sources'), findsOneWidget);
    await tester.tap(find.text('Help me do it'));
    expect(delegated, contains('Open the workbench'));
    await tester.tap(find.text('Hide'));
    await tester.pump();
    expect(sent.last['method'], 'context.dismiss');
    expect(sent.last['params'], {'id': 't1'});
    await tester.pumpWidget(
      MaterialApp(
        home: WorkbenchPage(store: store, page: 4, onSettings: () {}),
      ),
    );
    expect(find.text('Daily assistant'), findsOneWidget);
    // Drawn as the goal it would become; its plus sets it.
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('goals.suggestion.g1')),
        matching: find.byType(GoalCardPlus),
      ),
    );
    await tester.pump();
    expect(sent.last['method'], 'context.adopt');
    expect(sent.last['params'], {'id': 'g1'});
    await tester.pumpWidget(const SizedBox());
    store.setConnected(false);
    await tester.pump();
  });

  testWidgets('text editor sheet fits a short screen with the keyboard open', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => editTextSheet(
              context,
              language: 'en',
              title: 'Notes',
              value: List.filled(20, 'line').join('\n'),
              limit: 4000,
              lines: 4,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Save'), findsOneWidget);
  });
}
