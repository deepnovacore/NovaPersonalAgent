import 'dart:convert';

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
          {'id': 'd', 'title': 'Late', 'status': 'waiting', 'due': '2026-12-01'},
          {'id': 'e', 'title': 'Gone', 'status': 'cancelled', 'due': '2026-12-04'},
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
          'key': 'k2',
          'title': 'Card bill',
          'kind': 'attention',
          'day': '2026-12-03',
        },
        {
          'key': 'k1',
          'title': 'Swift 6.2 is out',
          'detail': 'Strict concurrency on',
          'kind': 'insight',
          'day': '2026-12-04',
        },
      ]);
    });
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
    expect(sent, [jsonEncode({'v': 1})]);
    expect(await widgets.takeRoute(), HomeWidgetRoute.chat);
    widgets.dispose();
  });
}
