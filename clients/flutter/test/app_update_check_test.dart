import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/services/app_update_check.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, Object?> release(
  String tag, {
  List<String> assets = const ['nearside-X-android-arm64.apk'],
  bool prerelease = false,
  String body = '# NearSide\n\nSteadier voice. Better reminders.\n\n- item',
}) => {
  'tag_name': tag,
  'prerelease': prerelease,
  'draft': false,
  'html_url': 'https://github.com/o/r/releases/tag/$tag',
  'published_at': '2026-12-30T08:00:00Z',
  'body': body,
  'assets': [
    for (final name in assets)
      {
        'name': name,
        'size': 132443339,
        'browser_download_url':
            'https://github.com/o/r/releases/download/$tag/$name',
      },
  ],
};

void main() {
  group('compareVersions', () {
    test('orders dotted numbers, ignoring v and suffixes', () {
      expect(compareVersions('1.3.0', '1.2.1'), 1);
      expect(compareVersions('v1.2.1', '1.2.1'), 0);
      expect(compareVersions('1.2.1', 'v1.10.0'), -1);
      expect(compareVersions('1.2', '1.2.0'), 0);
      expect(compareVersions('1.2.1+10', '1.2.1'), 0);
      expect(compareVersions('2.0.0-rc.1', '1.9.9'), 1);
      expect(compareVersions('latest', '1.2.1'), isNull);
    });
  });

  group('updateFromRelease', () {
    test('a newer release with an APK is an update', () {
      final update = updateFromRelease(release('v1.3.0'), '1.2.1')!;
      expect(update.version, '1.3.0');
      expect(update.apkUrl, endsWith('-android-arm64.apk'));
      expect(update.sizeBytes, 132443339);
      expect(update.notes, 'Steadier voice. Better reminders.');
      expect(update.summary, 'Steadier voice.');
    });

    test('the same or an older version is not', () {
      expect(updateFromRelease(release('v1.2.1'), '1.2.1'), isNull);
      expect(updateFromRelease(release('v1.1.0'), '1.2.1'), isNull);
    });

    test('a release without an Android APK is not', () {
      expect(
        updateFromRelease(
          release('v1.3.0', assets: ['nearside-1.3.0-macos-arm64.dmg']),
          '1.2.1',
        ),
        isNull,
      );
    });

    test('a prerelease is not', () {
      expect(
        updateFromRelease(release('v1.3.0', prerelease: true), '1.2.1'),
        isNull,
      );
    });

    test('the older asset naming counts too', () {
      expect(
        updateFromRelease(
          release(
            'v1.3.0',
            assets: ['nova-personal-agent-1.3.0-android-arm64.apk'],
          ),
          '1.2.1',
        ),
        isNotNull,
      );
    });
  });

  test('releaseNotesLead strips Markdown and stops at the first list', () {
    expect(
      releaseNotesLead(
        '# NearSide v1.3.0\n\nA **better** [voice](x.md) and `push`.\nSecond line.\n\n- one\n',
      ),
      'A better voice and push. Second line.',
    );
  });

  group('AppUpdateChecker', () {
    late DateTime now;
    late int fetches;
    late Future<Map<String, Object?>> Function() reply;

    AppUpdateChecker checker({bool enabled = true}) => AppUpdateChecker(
      enabled: enabled,
      current: '1.2.1',
      now: () => now,
      fetch: () {
        fetches++;
        return reply();
      },
    );

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      now = DateTime(2026, 12, 30, 9);
      fetches = 0;
      reply = () async => release('v1.3.0');
    });

    test('finds an update and shows the strip', () async {
      final c = checker();
      final result = await c.checkNow();
      expect(result, isA<UpdateAvailable>());
      expect(c.update?.version, '1.3.0');
      expect(c.showsStrip, isTrue);
    });

    test('up to date clears a stored update', () async {
      final c = checker();
      await c.checkNow();
      reply = () async => release('v1.2.1');
      expect(await c.checkNow(), isA<UpToDate>());
      expect(c.update, isNull);
      expect(c.showsStrip, isFalse);
    });

    test('a failed check is unavailable and keeps what was known', () async {
      final c = checker();
      await c.checkNow();
      reply = () async => throw const SocketException('down');
      final result = await c.checkNow();
      expect(result, isA<UpdateUnavailable>());
      expect((result as UpdateUnavailable).reason, 'offline');
      expect(c.update?.version, '1.3.0');
    });

    test('autoCheck looks at most once a day', () async {
      final c = checker();
      await c.autoCheck();
      await c.autoCheck();
      expect(fetches, 1);
      now = now.add(const Duration(hours: 23));
      await c.autoCheck();
      expect(fetches, 1);
      now = now.add(const Duration(hours: 2));
      await c.autoCheck();
      expect(fetches, 2);
    });

    test('a failed autoCheck tries again next time', () async {
      final c = checker();
      reply = () async => throw const HttpException('http_403');
      await c.autoCheck();
      reply = () async => release('v1.3.0');
      await c.autoCheck();
      expect(fetches, 2);
      expect(c.update?.version, '1.3.0');
    });

    test('later hides the strip for a day', () async {
      final c = checker();
      await c.checkNow();
      await c.later();
      expect(c.showsStrip, isFalse);
      expect(c.update, isNotNull, reason: 'Settings still offers it');
      now = now.add(AppUpdateChecker.interval);
      expect(c.showsStrip, isTrue);
    });

    test('skip hides this version only, across launches', () async {
      final c = checker();
      await c.checkNow();
      await c.skip();
      expect(c.showsStrip, isFalse);

      final relaunched = checker();
      await relaunched.autoCheck(); // within the day: no fetch, loads state
      expect(fetches, 1);
      expect(relaunched.update?.version, '1.3.0');
      expect(relaunched.showsStrip, isFalse);

      reply = () async => release('v1.4.0');
      await relaunched.checkNow();
      expect(relaunched.showsStrip, isTrue);
    });

    test('a stored update is dropped once installed', () async {
      await checker().checkNow();
      final upgraded = AppUpdateChecker(
        enabled: true,
        current: '1.3.0',
        now: () => now,
        fetch: () async => release('v1.3.0'),
      );
      await upgraded.autoCheck(); // within the day: only loads
      expect(upgraded.update, isNull);
    });

    test('disabled (iOS) never fetches', () async {
      final c = checker(enabled: false);
      await c.autoCheck();
      expect(await c.checkNow(), isA<UpToDate>());
      expect(fetches, 0);
    });

    test('concurrent checks share one fetch', () async {
      final c = checker();
      await Future.wait([c.checkNow(), c.checkNow()]);
      expect(fetches, 1);
    });
  });
}
