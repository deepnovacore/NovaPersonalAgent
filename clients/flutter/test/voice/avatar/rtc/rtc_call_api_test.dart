import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/avatar/avatar_availability.dart';
import 'package:nova_mobile/voice/avatar/rtc/rtc_call_api.dart';
import 'package:nova_mobile/voice/avatar/rtc/rtc_config.dart';

const _id = '9e761e907acc476599128bcc47bd6649';

Map<String, Object?> _ticket({String state = 'starting'}) => {
  'call_id': _id,
  'bot_id': 'bot_1',
  'state': state,
  'expires_at': 1800000900,
  'sdkAppId': 1400000001,
  'roomId': 4294967294,
  'userId': 'user_1',
  'userSig': 'sig',
  'privateMapKey': 'map',
};

class _Seen {
  _Seen(this.method, this.path, this.headers, this.body);
  final String method, path, body;
  final HttpHeaders headers;
}

void main() {
  late HttpServer server;
  late List<_Seen> seen;
  late FutureOr<void> Function(HttpRequest request, int index) handle;

  setUp(() async {
    seen = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final body = await utf8.decodeStream(request);
      seen.add(_Seen(request.method, request.uri.path, request.headers, body));
      await handle(request, seen.length - 1);
    });
  });
  tearDown(() => server.close(force: true));

  RtcCallApi api({bool echo = false, String token = 'tok'}) => RtcCallApi(
    origin: Uri.parse('http://127.0.0.1:${server.port}/prefix'),
    token: () async => token,
    echo: echo,
  );

  Future<void> reply(HttpRequest r, int status, Object? json) async {
    r.response.statusCode = status;
    if (json != null) r.response.write(jsonEncode(json));
    await r.response.close();
  }

  test('dial sends key, bearer, context and parses the ticket', () async {
    handle = (r, _) => reply(r, 201, _ticket());
    final ticket = await api().create('key-1', context: {'locale': 'zh-CN'});
    expect(ticket.callId, _id);
    expect(ticket.roomId, 4294967294);
    expect(ticket.expiresAt.millisecondsSinceEpoch, 1800000900 * 1000);
    expect(seen.single.method, 'POST');
    expect(seen.single.path, '/prefix/rtc/v1/calls');
    expect(seen.single.headers.value('authorization'), 'Bearer tok');
    expect(seen.single.headers.value('idempotency-key'), 'key-1');
    expect(seen.single.headers.value('x-rtc-pilot-mode'), isNull);
    expect(jsonDecode(seen.single.body), {'locale': 'zh-CN'});
  });

  test('a lost response is replayed with the same key', () async {
    handle = (r, i) async {
      if (i == 0) {
        await r.response.detachSocket().then((s) => s.destroy());
        return;
      }
      await reply(r, 200, _ticket(state: 'active'));
    };
    final ticket = await api().create('key-2');
    expect(ticket.state, 'active');
    expect(seen.map((s) => s.headers.value('idempotency-key')), [
      'key-2',
      'key-2',
    ]);
  });

  test('a 5xx is retried once, then reported with its detail', () async {
    handle = (r, _) => reply(r, 503, {'detail': 'renderer_warming'});
    await expectLater(
      api().create('k'),
      throwsA(
        isA<RtcCallFailure>()
            .having((e) => e.code, 'code', 'renderer_warming')
            .having((e) => e.status, 'status', 503),
      ),
    );
    expect(seen, hasLength(2));
  });

  test('4xx refusals are not retried and keep their detail', () async {
    for (final (status, detail) in [
      (401, 'unauthorized'),
      (403, 'avatar_quota_exceeded'),
      (409, 'call_in_progress'),
      (429, 'avatar_capacity'),
    ]) {
      seen.clear();
      handle = (r, _) => reply(r, status, {'detail': detail});
      await expectLater(
        api().create('k'),
        throwsA(isA<RtcCallFailure>().having((e) => e.code, 'code', detail)),
      );
      expect(seen, hasLength(1), reason: '$status');
    }
  });

  test('a service that refuses the context gets the plain dial', () async {
    handle = (r, i) =>
        i == 0 ? reply(r, 422, {'detail': 'x'}) : reply(r, 201, _ticket());
    await api().create('k', context: {'persona': {}});
    expect(seen.map((s) => s.body), [isNotEmpty, isEmpty]);
    expect(seen[1].headers.value('idempotency-key'), 'k');
  });

  test('a proxy 413 with an HTML page also gets the plain dial', () async {
    handle = (r, i) async {
      if (i > 0) return reply(r, 201, _ticket());
      r.response
        ..statusCode = 413
        ..headers.contentType = ContentType.html
        ..write('<html><body><h1>413 Request Entity Too Large</h1></body></html>');
      await r.response.close();
    };
    final ticket = await api().create('k', context: {'pad': 'x' * 5000});
    expect(ticket.callId, _id);
    expect(seen.map((s) => s.body.isEmpty), [false, true]);
  });

  test('echo mode marks every request', () async {
    handle = (r, i) => reply(
      r,
      200,
      i == 0 ? _ticket() : ({..._ticket(state: 'ended')}..remove('userSig')),
    );
    final echo = api(echo: true);
    await echo.create('k');
    final ended = await echo.end(_id);
    expect(ended.terminal, isTrue);
    expect(seen.last.method, 'DELETE');
    expect(seen.last.path, '/prefix/rtc/v1/calls/$_id');
    expect(seen.every((s) => s.headers.value('x-rtc-pilot-mode') == 'echo'),
        isTrue);
  });

  Future<RtcCallFailure> refusal(Future<Object> request) => request.then(
    (_) => fail('expected a refusal'),
    onError: (Object e) => e as RtcCallFailure,
  );

  test('a 401 with no body still reads as an expired code', () async {
    handle = (r, _) => reply(r, 401, null);
    final failure = await refusal(api().create('k'));
    expect(failure.code, 'http_401');
    expect(failure.unauthorized, isTrue);
    expect(
      avatarAuthCodes,
      contains(rtcFailureReason(failure.code, failure.status)),
    );
  });

  test('a heartbeat 403 is not an expired code, whatever its detail', () async {
    handle = (r, _) => reply(r, 403, {'detail': 'unauthorized'});
    final failure = await refusal(api().status(_id));
    expect(failure.status, 403);
    expect(
      rtcFailureReason(failure.code, failure.status),
      'avatar_unavailable',
    );
  });

  test('heartbeat maps 404 to a gone call', () async {
    handle = (r, _) => reply(r, 404, {'detail': 'unknown_call'});
    await expectLater(
      api().status(_id),
      throwsA(isA<RtcCallFailure>().having((e) => e.callGone, 'gone', isTrue)),
    );
  });

  test('a ticket with the bot as user or an out-of-range room is refused', () {
    expect(
      () => RtcCallTicket.fromJson({..._ticket(), 'userId': 'bot_1'}),
      throwsFormatException,
    );
    expect(
      () => RtcCallTicket.fromJson({..._ticket(), 'roomId': 4294967295}),
      throwsFormatException,
    );
    expect(
      () => RtcCallTicket.fromJson({..._ticket(), 'privateMapKey': ''}),
      throwsFormatException,
    );
  });

  test('an empty token never leaves the phone', () async {
    handle = (r, _) => reply(r, 201, _ticket());
    await expectLater(
      api(token: '').create('k'),
      throwsA(isA<RtcCallFailure>().having((e) => e.status, 'status', 401)),
    );
    expect(seen, isEmpty);
  });

  test('keys are v4 UUIDs within the contract pattern', () {
    final key = newIdempotencyKey();
    expect(
      RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      ).hasMatch(key),
      isTrue,
    );
    expect(newIdempotencyKey(), isNot(key));
  });

  test('origin parsing accepts https with a prefix only', () {
    expect(parseRtcOrigin(''), isNull);
    expect(parseRtcOrigin('http://a.example'), isNull);
    expect(parseRtcOrigin('https://u:p@a.example'), isNull);
    expect(parseRtcOrigin('https://a.example?x=1'), isNull);
    expect(parseRtcOrigin('https://a.example/')!.pathSegments, isEmpty);
    expect(parseRtcOrigin('https://a.example/p/')!.pathSegments, ['p']);
  });
}
