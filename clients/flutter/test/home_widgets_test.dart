import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/space/native_scope.dart';
import 'package:nova_mobile/space/space_root.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/ui/home_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_space_persistence.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('homeWidgetSnapshot', () {
    test('keeps open todos, soonest first, undated last', () {
      final snapshot = homeWidgetSnapshot(
        todos: [
          {'id': 'a', 'title': 'Undated', 'status': 'open'},
          {'id': 'b', 'title': 'Friday', 'status': 'open', 'due': '2026-12-11'},
          {'id': 'c', 'title': 'Done', 'status': 'done', 'due': '2026-12-01'},
          {
            'id': 'd',
            'title': 'Late',
            'status': 'waiting',
            'due': '2026-12-01',
          },
          {
            'id': 'e',
            'title': 'Gone',
            'status': 'cancelled',
            'due': '2026-12-04',
          },
          {'id': 'f', 'title': '  ', 'status': 'open'},
          {'id': 'g', 'title': 'Bad date', 'status': 'open', 'due': 'soon'},
        ],
        assistantName: 'NearSide',
        language: 'zh',
      );
      expect(snapshot['todos'], [
        {'id': 'd', 'title': 'Late', 'due': '2026-12-01'},
        {'id': 'b', 'title': 'Friday', 'due': '2026-12-11'},
        {'id': 'a', 'title': 'Undated'},
        {'id': 'g', 'title': 'Bad date'},
      ]);
      expect(snapshot['lang'], 'zh');
      expect(snapshot.containsKey('opening'), isFalse);
    });

    test('carries the opening with its day and today-dated briefs', () {
      final snapshot = homeWidgetSnapshot(
        todos: const [],
        timeline: {
          'opening': ' Report due today. ',
          'generated_at': DateTime(2026, 12, 4, 7, 30).toIso8601String(),
          'entries': [
            {
              'key': 'k1',
              'kind': 'timeline',
              'observed_at': DateTime(2026, 12, 4, 8).toIso8601String(),
              'brief': {
                'title': 'Swift 6.2 is out',
                'kind': 'insight',
                'facts': [
                  {'text': ''},
                  {'text': 'Strict concurrency on'},
                ],
              },
            },
            {
              'key': 'k2',
              'kind': 'timeline',
              'observed_at': DateTime(2026, 12, 3, 8).toIso8601String(),
              'brief': {'title': 'Card bill', 'kind': 'attention'},
            },
            {'key': 'p', 'kind': 'profile', 'text': 'Not a card'},
          ],
        },
        assistantName: '芽芽',
        language: 'en',
        now: DateTime(2026, 12, 4, 12),
      );
      expect(snapshot['opening'], {
        'text': 'Report due today.',
        'day': '2026-12-04',
      });
      expect(snapshot['assistant'], '芽芽');
      expect(snapshot['briefs'], [
        {
          'key': 'k1',
          'title': 'Swift 6.2 is out',
          'detail': 'Strict concurrency on',
          'kind': 'insight',
          'day': '2026-12-04',
        },
        {
          'key': 'k2',
          'title': 'Card bill',
          'kind': 'attention',
          'day': '2026-12-03',
        },
      ]);
    });

    test('older attention briefs never crowd out today\'s', () {
      Map<String, dynamic> entry(String key, DateTime at, String kind) => {
        'key': key,
        'kind': 'timeline',
        'observed_at': at.toIso8601String(),
        'brief': {'title': key, 'kind': kind},
      };
      final snapshot = homeWidgetSnapshot(
        todos: const [],
        timeline: {
          'entries': [
            for (var d = 1; d <= 8; d++)
              entry('old$d', DateTime(2026, 11, d, 9), 'attention'),
            entry('today', DateTime(2026, 12, 4, 9), 'insight'),
            entry('urgent', DateTime(2026, 12, 4, 8), 'attention'),
          ],
        },
        assistantName: 'NearSide',
        language: 'zh',
        now: DateTime(2026, 12, 4, 12),
      );
      final keys = [for (final b in snapshot['briefs'] as List) b['key']];
      expect(keys.take(2), ['urgent', 'today']);
      // Of earlier days only the latest is kept: an empty day falls back
      // to it alone.
      expect(keys, hasLength(3));
    });

    test('briefs dated ahead never crowd out today\'s or yesterday\'s', () {
      Map<String, dynamic> entry(String key, DateTime at) => {
        'key': key,
        'kind': 'timeline',
        'observed_at': at.toIso8601String(),
        'brief': {'title': key, 'kind': 'insight'},
      };
      final snapshot = homeWidgetSnapshot(
        todos: const [],
        timeline: {
          'entries': [
            for (var d = 5; d <= 12; d++)
              entry('ahead$d', DateTime(2026, 12, d, 9)),
            entry('today', DateTime(2026, 12, 4, 9)),
            entry('yesterday', DateTime(2026, 12, 3, 9)),
          ],
        },
        assistantName: 'NearSide',
        language: 'zh',
        now: DateTime(2026, 12, 4, 12),
      );
      final keys = [for (final b in snapshot['briefs'] as List) b['key']];
      // Yesterday's is what an empty day falls back to.
      expect(keys.take(3), ['today', 'yesterday', 'ahead5']);
    });

    test('earlier briefs never crowd out tomorrow\'s', () {
      Map<String, dynamic> entry(String key, DateTime at) => {
        'key': key,
        'kind': 'timeline',
        'observed_at': at.toIso8601String(),
        'brief': {'title': key, 'kind': 'insight'},
      };
      final snapshot = homeWidgetSnapshot(
        todos: const [],
        timeline: {
          'entries': [
            for (var h = 8; h < 16; h++)
              entry('yesterday$h', DateTime(2026, 12, 3, h)),
            entry('older', DateTime(2026, 12, 1, 9)),
            entry('tomorrow', DateTime(2026, 12, 5, 9)),
          ],
        },
        assistantName: 'NearSide',
        language: 'zh',
        now: DateTime(2026, 12, 4, 23),
      );
      final keys = [for (final b in snapshot['briefs'] as List) b['key']];
      expect(keys, contains('tomorrow'));
      expect(keys.where((k) => '$k'.startsWith('yesterday')), hasLength(3));
      expect(keys, isNot(contains('older')));
    });

    test('carries the fallbacks: next task, goals under way, top news', () {
      final now = DateTime(2026, 12, 15, 9);
      final snapshot = homeWidgetSnapshot(
        todos: [
          {
            'id': 't1',
            'title': 'Report',
            'status': 'open',
            'remind_at': DateTime(2026, 12, 15, 15).toIso8601String(),
          },
          {'id': 's1', 'title': 'Run 10 km', 'status': 'done', 'goal_id': 'g1'},
          {
            'id': 's2',
            'title': 'Run 15 km',
            'status': 'open',
            'goal_id': 'g1',
            'due': '2026-12-20',
          },
          {'id': 's3', 'title': 'Old', 'status': 'cancelled', 'goal_id': 'g1'},
        ],
        goals: [
          {'id': 'g1', 'title': 'Half marathon', 'status': 'active'},
          {'id': 'g2', 'title': 'Paused', 'status': 'paused'},
          {
            'id': 'g3',
            'title': 'Books',
            'progress': {'done': 9, 'total': 12},
          },
          {'id': 'g4', 'title': 'Third', 'status': 'active'},
        ],
        schedules: [
          {
            'title': 'Later',
            'enabled': true,
            'next_slot': {'scheduled_at': '2026-12-17T00:00:00Z'},
          },
          {
            'title': 'Paused',
            'enabled': false,
            'next_slot': {'scheduled_at': '2026-12-15T10:00:00Z'},
          },
          {
            'title': 'Morning news',
            'enabled': true,
            'next_slot': {'scheduled_at': '2026-12-16T00:00:00Z'},
          },
          {
            'title': 'Past',
            'enabled': true,
            'next_slot': {'scheduled_at': '2026-12-14T00:00:00Z'},
          },
        ],
        news: [
          {
            'title': ' Benchmarks ',
            'source_name': 'Feed',
            'published_at': '2026-12-15T07:00:00Z',
          },
          {'title': ''},
          {'title': 'Training'},
          {'title': 'Third'},
        ],
        assistantName: 'NearSide',
        language: 'en',
        now: now,
      );
      expect(snapshot['v'], 2);
      expect(
        (snapshot['todos'] as List).firstWhere(
          (t) => t['id'] == 't1',
        )['remind'],
        DateTime(2026, 12, 15, 15).millisecondsSinceEpoch,
      );
      expect(snapshot['schedules'], [
        {
          'title': 'Morning news',
          'at': DateTime.utc(2026, 12, 16).millisecondsSinceEpoch,
        },
        {
          'title': 'Later',
          'at': DateTime.utc(2026, 12, 17).millisecondsSinceEpoch,
        },
      ]);
      expect(snapshot['goals'], [
        {'title': 'Half marathon', 'done': 1, 'total': 2, 'next': 'Run 15 km'},
        {'title': 'Books', 'done': 9, 'total': 12},
      ]);
      expect(snapshot['news'], [
        {
          'title': 'Benchmarks',
          'source': 'Feed',
          'at': DateTime.utc(2026, 12, 15, 7).millisecondsSinceEpoch,
        },
        {'title': 'Training'},
      ]);
    });

    test('leaves the fallbacks empty when there are none', () {
      final snapshot = homeWidgetSnapshot(
        todos: const [],
        assistantName: 'NearSide',
        language: 'en',
      );
      expect(snapshot['schedules'], isEmpty);
      expect(snapshot['goals'], isEmpty);
      expect(snapshot['news'], isEmpty);
    });
  });

  test(
    'a shell disposed after its successor keeps the successor\'s handler',
    () async {
      const channel = MethodChannel('test/widget/owner');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Future<void> tap() => messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('route')),
        (_) {},
      );
      var older = 0, newer = 0;
      final a = HomeWidgets(channel: channel)..onRoute(() => older++);
      final b = HomeWidgets(channel: channel)..onRoute(() => newer++);
      a.dispose();
      await tap();
      expect((older, newer), (0, 1));
      b.dispose();
      await tap();
      expect((older, newer), (0, 1));
    },
  );

  test('widget layouts use only views RemoteViews can inflate', () {
    // RemoteViews refuses any other class (a bare <View> included) and the
    // widget then shows "Can't load widget".
    const allowed = {
      'FrameLayout',
      'LinearLayout',
      'RelativeLayout',
      'GridLayout',
      'AnalogClock',
      'Button',
      'Chronometer',
      'ImageButton',
      'ImageView',
      'ProgressBar',
      'TextView',
      'ViewFlipper',
      'ListView',
      'GridView',
      'StackView',
      'AdapterViewFlipper',
      'ViewStub',
      'TextClock',
      'CheckBox',
      'Switch',
      'RadioButton',
      'RadioGroup',
    };
    final layouts = Directory('android/app/src/main/res/layout')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('nova_widget_'));
    expect(layouts, isNotEmpty);
    for (final file in layouts) {
      final tags = RegExp(r'<([A-Za-z][\w.]*)')
          .allMatches(file.readAsStringSync())
          .map((m) => m[1]!)
          .where((t) => t != 'xml');
      for (final tag in tags) {
        expect(allowed, contains(tag), reason: '${file.path}: <$tag>');
      }
    }
  });

  test('HomeWidgetRoute parses names and links', () {
    expect(HomeWidgetRoute.parse('timeline'), HomeWidgetRoute.timeline);
    expect(
      HomeWidgetRoute.parse('com.nova.novamobile.dev://voice'),
      HomeWidgetRoute.voice,
    );
    expect(HomeWidgetRoute.parse('settings'), isNull);
    expect(HomeWidgetRoute.parse(null), isNull);
  });

  test('a tap carries the Space its widget showed', () {
    expect(parseHomeWidgetTap('chat'), (
      route: HomeWidgetRoute.chat,
      space: null,
    ));
    expect(parseHomeWidgetTap({'route': 'voice', 'space': 'work_1-a'}), (
      route: HomeWidgetRoute.voice,
      space: 'work_1-a',
    ));
    // A malformed Space is dropped; the tap still goes to its route.
    for (final bad in ['../x', '', 'a b', 'x' * 201, 7]) {
      expect(parseHomeWidgetTap({'route': 'timeline', 'space': bad}), (
        route: HomeWidgetRoute.timeline,
        space: null,
      ));
    }
    expect(parseHomeWidgetTap({'route': 'settings', 'space': 'a'}), isNull);
    expect(parseHomeWidgetTap({'space': 'a'}), isNull);
  });

  group('follow', () {
    setUp(HomeWidgets.debugResetHeld);

    test('a tap from the open Space, or none, is followed here', () async {
      var opens = 0;
      Future<bool> open(String _) async {
        opens++;
        return true;
      }

      const here = (route: HomeWidgetRoute.chat, space: 'a');
      expect(await HomeWidgets.follow(here, current: 'a', open: open), here);
      const unpinned = (route: HomeWidgetRoute.chat, space: null);
      expect(
        await HomeWidgets.follow(unpinned, current: 'a', open: open),
        unpinned,
      );
      expect(opens, 0);
    });

    test('another Space opens and its shell takes the tap', () async {
      final opened = <String>[];
      const tap = (route: HomeWidgetRoute.voice, space: 'b');
      expect(
        await HomeWidgets.follow(
          tap,
          current: 'a',
          open: (id) async {
            opened.add(id);
            return true;
          },
        ),
        isNull,
      );
      expect(opened, ['b']);
      const channel = MethodChannel('test/widget-held');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => null);
      final widgets = HomeWidgets(channel: channel);
      // Only the shell of the Space it came from gets it, once.
      expect(await widgets.takeRoute(space: 'a'), isNull);
      expect(await widgets.takeRoute(space: 'b'), tap);
      expect(await widgets.takeRoute(space: 'b'), isNull);
      widgets.dispose();
    });

    test('a Space that cannot open leaves the tap in the open one', () async {
      const tap = (route: HomeWidgetRoute.timeline, space: 'gone');
      expect(
        await HomeWidgets.follow(tap, current: 'a', open: (_) async => false),
        tap,
      );
      expect(
        await HomeWidgets.follow(
          tap,
          current: 'a',
          open: (_) async => throw StateError('x'),
        ),
        tap,
      );
      // Nothing is left held for a later shell.
      const channel = MethodChannel('test/widget-held');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => null);
      final widgets = HomeWidgets(channel: channel);
      expect(await widgets.takeRoute(space: 'gone'), isNull);
      widgets.dispose();
    });
  });

  testWidgets(
    'SpaceRoot opens a widget\'s Space only while it is the user\'s',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'language': 'en',
        'nova.get_started_done': true,
      });
      SpaceNativeScope.resetForTesting();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            SpaceNativeScope.channel,
            (_) async => null,
          );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => Directory.systemTemp.path,
          );
      addTearDown(() => SpaceStorage.active = null);
      final catalog = SpaceCatalog(persistence: MemorySpacePersistence());
      await catalog.open();
      await catalog.add(
        const SpaceRecord(id: 'home', name: 'Home', mode: SpaceMode.standalone),
      );
      await catalog.add(
        const SpaceRecord(id: 'work', name: 'Work', mode: SpaceMode.standalone),
      );
      OpenWidgetSpace? open;
      await tester.pumpWidget(
        MaterialApp(
          home: SpaceRoot(
            catalog: catalog,
            standalonePageBuilder: (space, _) => Builder(
              builder: (context) {
                open = HomeWidgetSpaces.of(context);
                return Text('open ${space.id}');
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('open work'), findsOneWidget);

      late bool result;
      unawaited(open!('home').then((v) => result = v));
      await tester.pumpAndSettle();
      expect(result, isTrue);
      expect(find.text('open home'), findsOneWidget);

      unawaited(open!('gone').then((v) => result = v));
      await tester.pumpAndSettle();
      expect(result, isFalse);
      expect(find.text('open home'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      catalog.dispose();
    },
  );

  test('publish sends once per change, built when sent', () async {
    const channel = MethodChannel('test/widget');
    final sent = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'update') sent.add(call.arguments as String);
          if (call.method == 'takeRoute') return 'chat';
          return null;
        });
    final widgets = HomeWidgets(channel: channel, delay: Duration.zero);
    var builds = 0;
    Map<String, dynamic> build() {
      builds++;
      return {'v': 1};
    }

    widgets.publish(build);
    widgets.publish(build);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    widgets.publish(build);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(builds, 2);
    expect(sent, [
      jsonEncode({'v': 1}),
    ]);
    expect((await widgets.takeRoute())?.route, HomeWidgetRoute.chat);
    widgets.dispose();
  });

  test(
    'each Space writes its own snapshot and the widgets learn the Spaces',
    () async {
      expect(
        homeWidgetSnapshot(
          todos: const [],
          assistantName: 'NearSide',
          language: 'en',
          space: 'work',
        )['space'],
        'work',
      );
      expect(
        homeWidgetSnapshot(
          todos: const [],
          assistantName: 'NearSide',
          language: 'en',
        ).containsKey('space'),
        isFalse,
      );
      const channel = MethodChannel('test/widget-spaces');
      final sent = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'spaces') sent.add(call.arguments as String);
            return null;
          });
      HomeWidgets.debugResetSpaces();
      const work = (id: 'work', name: '工作');
      await HomeWidgets.syncSpaces(const [work], channel: channel);
      await HomeWidgets.syncSpaces(const [work], channel: channel);
      await HomeWidgets.syncSpaces(const [], channel: channel);
      expect(sent, [
        jsonEncode([
          {'id': 'work', 'name': '工作'},
        ]),
        '[]',
      ]);
    },
  );

  test('a slower, older portrait never lands over a newer one', () async {
    const channel = MethodChannel('test/widget-avatar');
    final sent = <int>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'avatar') {
            sent.add(((call.arguments as Map)['png'] as Uint8List).length);
          }
          return null;
        });
    final widgets = HomeWidgets(channel: channel, delay: Duration.zero);
    final sprig = File('assets/personas/sprig.webp').readAsBytesSync();
    final mallow = File('assets/personas/mallow.webp').readAsBytesSync();
    final older = Completer<ByteData>();
    Future<ByteData> load(String asset) => asset.contains('sprig')
        ? older.future
        : Future.value(ByteData.sublistView(mallow));
    {
      final first = widgets.setAvatar(
        space: 's1',
        key: 'sprig',
        asset: 'sprig',
        loadAsset: load,
      );
      await widgets.setAvatar(key: 'mallow', asset: 'mallow', loadAsset: load);
      expect(sent, hasLength(1));
      older.complete(ByteData.sublistView(sprig));
      await first;
      expect(sent, hasLength(1));
      // A file that can't be read shows the default instead.
      await widgets.setAvatar(
        key: 'gone',
        file: '/nonexistent/portrait.png',
        asset: 'mallow',
        loadAsset: load,
      );
      expect(sent, hasLength(2));
    }
    widgets.dispose();
  });
}
