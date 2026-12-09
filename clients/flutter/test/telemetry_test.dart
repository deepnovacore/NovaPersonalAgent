import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/services/app_version.dart';
import 'package:nova_mobile/telemetry/telemetry.dart';
import 'package:nova_mobile/telemetry/telemetry_schema.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late List<(Uri, Map<String, dynamic>)> posts;
  late DateTime now;
  var accept = true;
  var refuse = false;
  Future<void> Function()? onPost;

  Future<Telemetry> open({
    String url = 'https://example.org/t',
    Map<String, Object> prefs = const {},
  }) async {
    SharedPreferences.setMockInitialValues(prefs);
    final t = Telemetry(
      url: url,
      now: () => now,
      post: (uri, body) async {
        posts.add((uri, jsonDecode(body) as Map<String, dynamic>));
        await onPost?.call();
        if (refuse) throw const TelemetryRefused(413);
        return accept;
      },
    );
    await t.open(
      prefs: await SharedPreferences.getInstance(),
      directory: dir,
      language: 'zh',
    );
    return t;
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('telemetry');
    posts = [];
    now = DateTime(2026, 12, 7, 10);
    accept = true;
    refuse = false;
    onPost = null;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('the Dart schema is docs/telemetry/schema.json', () {
    final json =
        jsonDecode(File('../../docs/telemetry/schema.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(json['version'], telemetrySchemaVersion);
    expect(json['envelope'], telemetryEnvelope);
    expect(json['events'], telemetryEvents);
    expect(json['count'], {'min': 1, 'max': telemetryCountMax});
    expect(json['max_events'], telemetryMaxEvents);
  });

  test('appVersion is the pubspec version', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version: ([0-9.]+)\+',
      multiLine: true,
    ).firstMatch(pubspec)![1];
    expect(appVersion, version);
  });

  test('daily active is on by default and sent once a day', () async {
    final t = await open();
    await t.foreground();
    await t.foreground();
    expect(posts, hasLength(1));
    final (uri, body) = posts.single;
    expect(uri.toString(), 'https://example.org/t/v1/active');
    expect(body.keys.toSet(), {
      'v',
      'install_id',
      'platform',
      'app_version',
      'os_major',
      'lang',
      'form',
      'day',
    });
    expect(body['day'], '2026-12-07');
    expect(telemetryBodyValid(body.cast()), isTrue);

    now = now.add(const Duration(days: 1));
    await t.foreground();
    expect(posts, hasLength(2));
    expect(posts.last.$2['install_id'], body['install_id']);
  });

  test('a build without an address sends nothing and never asks', () async {
    final t = await open(url: '');
    await t.foreground();
    expect(posts, isEmpty);
    expect(t.shouldAsk, isFalse);
  });

  test('usage stats are off until asked; nothing is counted', () async {
    final t = await open(prefs: {'telemetry.daily_active': false});
    expect(t.shouldAsk, isTrue);
    t.count('usage', {'group': 'tab', 'key': 'chat'});
    now = now.add(const Duration(days: 1));
    await t.foreground();
    expect(posts, isEmpty);
    await t.markAsked();
    expect(t.shouldAsk, isFalse);
    expect(t.usage, isFalse);
  });

  test('counts are sent the next day, exactly as previewed', () async {
    final t = await open(prefs: {'telemetry.daily_active': false});
    await t.setUsage(true);
    t.count('usage', {'group': 'tab', 'key': 'chat'});
    t.count('usage', {'group': 'tab', 'key': 'chat'});
    t.count('model_error', {
      'provider': 'deepseek',
      'http_class': '5xx',
      'kind': 'server',
      'phase': 'connect',
    });
    final preview = t.preview()!;
    await t.foreground();
    expect(posts, isEmpty, reason: 'today is still being counted');

    now = now.add(const Duration(days: 1));
    await t.foreground();
    final (uri, body) = posts.single;
    expect(uri.path, '/t/v1/events');
    expect(telemetryBodyValid(body.cast()), isTrue);
    expect(jsonDecode(preview), body);
    expect(body['events'], [
      {'e': 'usage', 'group': 'tab', 'key': 'chat', 'count': 2},
      {
        'e': 'model_error',
        'http_class': '5xx',
        'kind': 'server',
        'phase': 'connect',
        'provider': 'deepseek',
        'count': 1,
      },
    ]);
    expect(jsonDecode(t.lastSent!), body);
  });

  test('text never enters the queue', () async {
    final t = await open();
    await t.setUsage(true);
    for (final dims in [
      {'group': 'tab', 'key': 'Hello world'},
      {'group': 'tab', 'key': '帮我订机票'},
      {'group': 'tab', 'key': 'a@b.com'},
      {'group': 'chat', 'key': 'chat'},
      {'group': 'tab', 'key': 'chat', 'text': 'x'},
    ]) {
      t.count('usage', dims);
    }
    t.count('free_text', {'text': 'hi'});
    expect(jsonDecode(t.preview()!)['events'], isEmpty);
    expect(telemetryKey('my secret tool'), 'custom');
  });

  test('turning usage stats off drops what was counted', () async {
    final t = await open();
    await t.setUsage(true);
    t.count('sync_error', {'kind': 'hub'});
    await t.setUsage(false);
    now = now.add(const Duration(days: 1));
    await t.setUsage(true);
    await t.foreground();
    expect(posts.where((p) => p.$1.path.endsWith('events')), isEmpty);
  });

  test('a failed send is kept for three days, then dropped', () async {
    final t = await open(prefs: {'telemetry.daily_active': false});
    await t.setUsage(true);
    t.count('sync_error', {'kind': 'offline'});
    accept = false;
    now = now.add(const Duration(days: 1));
    await t.foreground();
    expect(posts, hasLength(1));
    now = now.add(const Duration(days: 5));
    accept = true;
    await t.foreground();
    expect(posts, hasLength(1));
  });

  test(
    'a day the server refuses for good is dropped, and the next day still goes',
    () async {
      final t = await open(prefs: {'telemetry.daily_active': false});
      await t.setUsage(true);
      t.count('sync_error', {'kind': 'offline'});
      refuse = true;
      now = now.add(const Duration(days: 1));
      await t.foreground();
      expect(posts, hasLength(1));
      t.count('sync_error', {'kind': 'hub'});
      refuse = false;
      now = now.add(const Duration(days: 1));
      await t.foreground();
      // Only the second day: the refused one is not sent again.
      expect(posts.skip(1).map((p) => p.$2['events']).toList(), [
        [
          {'e': 'sync_error', 'kind': 'hub', 'count': 1},
        ],
      ]);
    },
  );

  test('a crash is on disk before the call returns', () async {
    final t = await open(prefs: {'telemetry.usage': true});
    t.count('crash', {'type': 'StateError', 'frames': 'ui/app.dart:1'});
    final saved = File('${dir.path}/telemetry/pending.json');
    expect(saved.readAsStringSync(), contains('crash|'));
  });

  test(
    'a damaged pending file keeps only what count could have made',
    () async {
      File('${dir.path}/telemetry/pending.json')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'days': {
              '2026-12-06': {
                'usage|{"group":"tab","key":"chat"}': 3,
                'usage|{"group":"tab","key":"Hello world"}': 1,
                'nonsense': 1,
                'sync_error|{"kind":"hub"}': 0,
              },
              'not a day': {'usage|{"group":"tab","key":"chat"}': 1},
            },
          }),
        );
      final t = await open(
        prefs: {'telemetry.usage': true, 'telemetry.daily_active': false},
      );
      await t.foreground();
      final (_, body) = posts.single;
      expect(body['day'], '2026-12-06');
      expect(body['events'], [
        {'e': 'usage', 'group': 'tab', 'key': 'chat', 'count': 3},
      ]);
    },
  );

  test('a pending day holds no more events than counting allows', () async {
    File('${dir.path}/telemetry/pending.json')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'days': {
            '2026-12-06': {
              for (var i = 0; i < telemetryMaxEvents + 5; i++)
                'usage|{"group":"tab","key":"k$i"}': 1,
            },
          },
        }),
      );
    final t = await open(
      prefs: {'telemetry.usage': true, 'telemetry.daily_active': false},
    );
    await t.foreground();
    final (_, body) = posts.single;
    expect(body['events'], hasLength(telemetryMaxEvents));
  });

  test('a day after today (the clock moved back) waits', () async {
    final t = await open(
      prefs: {'telemetry.usage': true, 'telemetry.daily_active': false},
    );
    now = now.add(const Duration(days: 1));
    t.count('sync_error', {'kind': 'hub'});
    now = now.subtract(const Duration(days: 1));
    await t.foreground();
    expect(posts, isEmpty);
  });

  test('listeners hear about the active signal without usage stats', () async {
    final t = await open();
    var heard = 0;
    t.addListener(() => heard++);
    await t.foreground();
    expect(t.lastSent, isNotNull);
    expect(heard, greaterThan(0));
  });

  test('crashes keep the type and own frames, never the message', () {
    final dims = telemetryCrash(
      StateError('secret user text'),
      StackTrace.fromString(
        '#0 A.b (package:nova_mobile/ui/app.dart:120:7)\n'
        '#1 C.d (package:flutter/src/widgets/framework.dart:5:1)\n'
        '#2 E.f (package:nova_mobile/voice/phone_voice_session.dart:9:3)',
      ),
    );
    expect(dims, {
      'type': 'StateError',
      'frames': 'ui/app.dart:120;voice/phone_voice_session.dart:9',
    });
    expect(telemetryDimsValid('crash', dims), isTrue);
  });

  test('model failures and providers map onto the schema', () {
    expect(telemetryModelFailure('model_http_429', 429), ('rate_limit', '4xx'));
    expect(telemetryModelFailure('model_http_401', 401), ('auth', '4xx'));
    expect(telemetryModelFailure('model_timeout', null), ('timeout', 'none'));
    expect(telemetryModelFailure('weird', 503), ('server', '5xx'));
    expect(
      telemetryProviderOf(
        ModelConfiguration(
          endpoint: 'https://my-private-host.example/v1',
          model: 'secret-model',
          key: 'k',
        ),
      ),
      'custom',
    );
    expect(
      telemetryProviderOf(
        ModelConfiguration(
          endpoint: 'https://api.deepseek.com',
          model: 'deepseek-flash',
          key: 'k',
        ),
      ),
      'deepseek',
    );
  });

  test('switching usage off mid-send stops sending, without failing', () async {
    final t = await open(prefs: {'telemetry.daily_active': false});
    await t.setUsage(true);
    t.count('usage', {'group': 'tab', 'key': 'chat'});
    now = now.add(const Duration(days: 1));
    t.count('usage', {'group': 'tab', 'key': 'chat'});
    now = now.add(const Duration(days: 1));
    onPost = () => t.setUsage(false);
    await t.foreground();
    expect(posts, hasLength(1), reason: 'the second day is dropped');
  });

  test('the daily active signal is what was sent last', () async {
    final t = await open();
    await t.foreground();
    final (_, body) = posts.single;
    expect(jsonDecode(t.lastSent!), body);
  });
}
