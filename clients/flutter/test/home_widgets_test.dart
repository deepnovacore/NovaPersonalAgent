import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/home_widgets.dart';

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
        assistantName: 'Nova',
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
        assistantName: 'Nova',
        language: 'zh',
        now: DateTime(2026, 12, 4, 12),
      );
      final keys = [for (final b in snapshot['briefs'] as List) b['key']];
      expect(keys.take(2), ['urgent', 'today']);
      expect(keys, hasLength(6));
    });

    test('briefs dated ahead never crowd out today\'s', () {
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
        assistantName: 'Nova',
        language: 'zh',
        now: DateTime(2026, 12, 4, 12),
      );
      final keys = [for (final b in snapshot['briefs'] as List) b['key']];
      expect(keys.take(3), ['today', 'ahead5', 'ahead6']);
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
    expect(await widgets.takeRoute(), HomeWidgetRoute.chat);
    widgets.dispose();
  });

  test('a slower, older portrait never lands over a newer one', () async {
    const channel = MethodChannel('test/widget-avatar');
    final sent = <int>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'avatar') {
            sent.add((call.arguments as Uint8List).length);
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
