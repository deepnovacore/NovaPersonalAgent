import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/hub_client.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';
import 'package:nova_mobile/ui/hub_failure_text.dart';

/// A stand-in hub on loopback; [handle] answers each request.
Future<(HttpServer, Uri)> _serve(
  Future<void> Function(HttpRequest request) handle,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(handle);
  return (server, Uri.parse('http://127.0.0.1:${server.port}'));
}

Future<void> _json(HttpRequest r, int status, Object value) async {
  r.response
    ..statusCode = status
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(value));
  await r.response.close();
}

void main() {
  test('a rate-limited answer carries the Retry-After the hub sent', () async {
    final (server, url) = await _serve((r) async {
      r.response.headers.set('retry-after', '150');
      await _json(r, 429, {'error': 'rate_limited'});
    });
    addTearDown(() => server.close(force: true));
    final failure = await HubClient(url)
        .request('GET', '/v1/chain?space=s')
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(failure, isA<HubFailure>());
    failure as HubFailure;
    expect(failure.code, 'rate_limited');
    expect(failure.retryAfter, 150);
    expect(hubWaitText(failure, 'zh'), '操作太频繁，请 3 分钟后再试');
  });

  test('a proxy 429 without the hub\'s JSON is still rate_limited', () async {
    final (server, url) = await _serve((r) async {
      r.response
        ..statusCode = 429
        ..headers.set('retry-after', '20')
        ..write('<html>busy</html>');
      await r.response.close();
    });
    addTearDown(() => server.close(force: true));
    final failure = await HubClient(url)
        .request('GET', '/v1/chain?space=s')
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect((failure as HubFailure).code, 'rate_limited');
    expect(hubWaitText(failure, 'zh'), '操作太频繁，请 20 秒后再试');
  });

  test('a proxy 429 with JSON of its own shape is still rate_limited', () async {
    for (final body in [
      {'message': 'Too Many Requests'},
      {
        'error': {'code': 429},
      },
    ]) {
      final (server, url) = await _serve((r) async {
        r.response.headers.set('retry-after', '30');
        await _json(r, 429, body);
      });
      addTearDown(() => server.close(force: true));
      final failure = await HubClient(url)
          .request('GET', '/v1/chain?space=s')
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect((failure as HubFailure).code, 'rate_limited');
      expect(failure.retryAfter, 30);
      expect(hubWaitText(failure, 'zh'), '操作太频繁，请 30 秒后再试');
    }
  });

  test('several Retry-After headers keep the 429 and read the first', () async {
    final (server, url) = await _serve((r) async {
      r.response.headers
        ..add('retry-after', '45')
        ..add('retry-after', '90');
      await _json(r, 429, {'message': 'busy'});
    });
    addTearDown(() => server.close(force: true));
    final failure = await HubClient(url)
        .request('GET', '/v1/chain?space=s')
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect((failure as HubFailure).code, 'rate_limited');
    expect(failure.retryAfter, 45);
    expect(retryAfterSeconds('9' * 40), isNull);
  });

  test('an error that is not a string reads as hub_error', () async {
    final (server, url) = await _serve(
      (r) => _json(r, 503, {
        'error': {'code': 'busy'},
      }),
    );
    addTearDown(() => server.close(force: true));
    final failure = await HubClient(url)
        .request('GET', '/v1/chain?space=s')
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect((failure as HubFailure).code, 'hub_error');
    expect(failure.status, 503);
  });

  test('wait words: a minute when the hub gave no time, none otherwise', () {
    expect(
      hubWaitText(const HubFailure('rate_limited', 429), 'zh'),
      '操作太频繁，请 1 分钟后再试',
    );
    expect(
      hubWaitText(const HubFailure('rate_limited', 429, 30), 'en'),
      'Too many tries. Try again in 30 seconds.',
    );
    expect(hubWaitText(const HubFailure('space_unknown', 400), 'zh'), isNull);
    expect(hubWaitText(StateError('x'), 'zh'), isNull);
  });

  test('Retry-After reads seconds and HTTP dates', () {
    expect(retryAfterSeconds(null), isNull);
    expect(retryAfterSeconds('120'), 120);
    expect(
      retryAfterSeconds(
        HttpDate.format(DateTime.utc(2026, 1, 1, 0, 1, 30)),
        now: DateTime.utc(2026),
      ),
      90,
    );
    expect(retryAfterSeconds('soon'), isNull);
  });

  test('calls made at the same time share one login', () async {
    var challenges = 0;
    final (server, url) = await _serve((r) async {
      await utf8.decoder.bind(r).join();
      switch (r.uri.path) {
        case '/v1/auth/challenge':
          challenges++;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return _json(r, 200, {
            'id': 'c$challenges',
            'nonce': 'n',
            'space': 's',
            'device': 'd',
            'epoch': 1,
            'expiresAt': 1,
          });
        case '/v1/auth/session':
          return _json(r, 200, {'token': 't'});
        default:
          expect(r.headers.value('authorization'), 'Bearer t');
          return _json(r, 200, <Object>[]);
      }
    });
    addTearDown(() => server.close(force: true));
    final session = HubSession(
      HubClient(url),
      space: 's',
      device: 'd',
      keys: KeyPairs.generate(),
    );
    await Future.wait([
      session.liveToken(),
      session.liveToken(),
      session.joinRequests(),
    ]);
    expect(challenges, 1);
  });
}
