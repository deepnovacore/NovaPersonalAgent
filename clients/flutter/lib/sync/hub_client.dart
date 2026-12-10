import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../ledger/sync.dart';
import 'endpoint.dart';
import 'sync_crypto.dart';

// 12 §4: the relay's member-chain and log routes. One [HubClient] per hub
// address; [HubSession] logs one device of one Space in; [LogHub] is the sync
// engine's Hub for one of the Space's logs.

class HubFailure implements Exception {
  const HubFailure(this.code, [this.status = 0, this.retryAfter]);
  final String code;
  final int status;

  /// Seconds the hub asked a `rate_limited` caller to wait (Retry-After).
  final int? retryAfter;

  /// The hub could not be reached at all (as opposed to a refusal).
  bool get unreachable => status == 0;
  @override
  String toString() => 'HubFailure($code)';
}

/// Retry-After as delta seconds or an HTTP date (RFC 9110 §10.2.3); null when
/// absent or unreadable.
int? retryAfterSeconds(String? header, {DateTime? now}) {
  if (header == null) return null;
  final value = header.trim();
  // Seconds, or the first of several a proxy added (folded into `45, 90`).
  final seconds = RegExp(r'^(\d+)\s*(?:,|$)').firstMatch(value);
  if (seconds != null) return int.tryParse(seconds[1]!);
  try {
    final at = HttpDate.parse(value);
    final left = at.difference(now ?? DateTime.now()).inMilliseconds;
    return left <= 0 ? 0 : (left / 1000).ceil();
  } on FormatException {
    return null;
  } on HttpException {
    return null;
  }
}

class HubClient {
  HubClient(this.base, {HttpClient? http}) : http = http ?? HttpClient();
  final Uri base;
  final HttpClient http;

  Future<dynamic> request(
    String method,
    String path, {
    Object? body,
    String? token,
    Map<String, String> headers = const {},
  }) async {
    final HttpClientResponse response;
    final List<int> bytes;
    try {
      final req = await http
          .openUrl(method, underBase(base, path))
          .timeout(const Duration(seconds: 15));
      req.followRedirects = false;
      if (token != null) req.headers.set('authorization', 'Bearer $token');
      headers.forEach(req.headers.set);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      response = await req.close().timeout(const Duration(seconds: 30));
      // A 429 is a rate limit whoever answered it: the hub, or a proxy in
      // front of it with its own body (none, HTML or JSON in another shape).
      // Decided on the headers, so a body that never finishes cannot lose
      // the wait.
      if (response.statusCode == 429) {
        // The body is not read: cancelling closes the connection at once.
        unawaited(response.listen(null).cancel());
        // Several Retry-After headers (a proxy adding its own) never fail
        // the read: the first one counts.
        throw HubFailure(
          'rate_limited',
          429,
          retryAfterSeconds(response.headers['retry-after']?.first),
        );
      }
      bytes = await response
          .fold<List<int>>([], (all, chunk) => all..addAll(chunk))
          .timeout(const Duration(seconds: 60));
    } on TimeoutException {
      throw const HubFailure('unreachable');
    } on IOException {
      throw const HubFailure('unreachable');
    }
    final Object? value;
    try {
      value = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw HubFailure('invalid_response', response.statusCode);
    }
    if (response.statusCode != 200) {
      final error = value is Map ? value['error'] : null;
      throw HubFailure(
        error is String ? error : 'hub_error',
        response.statusCode,
      );
    }
    return value;
  }

  // ---- member chain: signed records are their own authority ----

  Future<Json> createSpace(String genesis, {String? bootstrapToken}) async =>
      Map<String, dynamic>.from(
        await request(
              'POST',
              '/v1/chain/spaces',
              body: {'record': genesis},
              headers: {'x-relay-bootstrap-token': ?bootstrapToken},
            )
            as Map,
      );

  Future<Json> appendChain(String record) async => Map<String, dynamic>.from(
    await request('POST', '/v1/chain', body: {'record': record}) as Map,
  );

  /// The whole chain from [after].
  Future<List<String>> readChain(String space, {int after = 0}) async {
    final out = <String>[];
    while (true) {
      final page =
          await request(
                'GET',
                '/v1/chain?space=${Uri.encodeQueryComponent(space)}&after=${after + out.length}',
              )
              as Map;
      final records = (page['records'] as List).cast<String>();
      out.addAll(records);
      if (records.isEmpty || after + out.length >= (page['length'] as int)) {
        return out;
      }
    }
  }

  /// A new device asks to join with an invitation secret (12 §1.3).
  Future<Json> requestJoin({
    required String invitationId,
    required String secret,
    required String device,
    required KeyPairs keys,
  }) async {
    final value = {
      'invitationId': invitationId,
      'secret': secret,
      'device': device,
      'signingPublicKey': keys.signingPublic,
      'encryptionPublicKey': keys.encryptionPublic,
      'business_versions': [1],
    };
    final proof = signCompact(
      jsonEncode({'v': 1, 'purpose': 'pair-request', ...value}),
      keys.seed,
      'nova-control+jws',
    );
    return Map<String, dynamic>.from(
      await request(
            'POST',
            '/v1/chain/requests',
            body: {...value, 'proof': proof},
          )
          as Map,
    );
  }
}

/// One device of one Space, logged in on demand.
class HubSession {
  HubSession(
    this.client, {
    required this.space,
    required this.device,
    required this.keys,
    this.kind,
  });
  final HubClient client;
  final String space, device;
  final KeyPairs keys;

  /// 'phone' or 'desktop', told to the hub for background ownership (S7).
  final String? kind;
  Map<String, String> get _headers => {'x-nova-device-kind': ?kind};

  /// Kept until the hub refuses it: the expiry it states is on the hub's
  /// clock, which this device's may not match.
  String? _token;

  /// A login under way: calls that need one at the same time share it, so
  /// they cost the hub one login, not many.
  Future<String>? _loggingIn;

  Future<String> _login() {
    if (_token case final token?) return Future.value(token);
    return _loggingIn ??= _freshLogin().whenComplete(() => _loggingIn = null);
  }

  Future<String> _freshLogin() async {
    final challenge =
        await client.request(
              'POST',
              '/v1/auth/challenge',
              body: {'space': space, 'device': device},
            )
            as Map;
    if (challenge['space'] != space || challenge['device'] != device) {
      throw const HubFailure('challenge_binding');
    }
    final proof = signCompact(
      jsonEncode({
        'v': 1,
        'purpose': 'relay-login',
        'challengeId': challenge['id'],
        'nonce': challenge['nonce'],
        'space': space,
        'device': device,
        'epoch': challenge['epoch'],
        'expiresAt': challenge['expiresAt'],
      }),
      keys.seed,
      'nova-control+jws',
    );
    final session =
        await client.request(
              'POST',
              '/v1/auth/session',
              body: {'challengeId': challenge['id'], 'proof': proof},
            )
            as Map;
    return _token = session['token'] as String;
  }

  void forget() {
    _token = null;
  }

  /// A current session token for the live channel's upgrade (12 §7).
  Future<String> liveToken() => _login();

  /// Headers every authenticated request carries.
  Map<String, String> get deviceHeaders => _headers;

  /// An authenticated call; a session made stale by a rekey logs in again once.
  Future<dynamic> call(String method, String path, {Object? body}) async {
    try {
      return await client.request(
        method,
        path,
        body: body,
        token: await _login(),
        headers: _headers,
      );
    } on HubFailure catch (failure) {
      if (failure.status != 401) rethrow;
      forget();
      return client.request(
        method,
        path,
        body: body,
        token: await _login(),
        headers: _headers,
      );
    }
  }

  /// Valid for 10 minutes (S2 board A ③a).
  Future<Json> createInvitation() async => Map<String, dynamic>.from(
    await call('POST', '/v1/chain/invitations', body: {'ttlMs': 600000}) as Map,
  );

  Future<List<Json>> joinRequests() async => [
    for (final r in await call('GET', '/v1/chain/requests') as List)
      Map<String, dynamic>.from(r as Map),
  ];

  /// When each member last reached the hub, and its kind (S7).
  /// With the hub's own clock.
  Future<(Map<String, ({int at, String? kind})>, int)> seen() async {
    final r = await call('GET', '/v1/chain/seen') as Map;
    final devices = {
      for (final e in (r['devices'] as Map).entries)
        e.key as String: (
          at: (e.value as Map)['at'] as int,
          kind: e.value['kind'] as String?,
        ),
    };
    // A hub from before the clock was added: this device's own.
    return (devices, r['now'] as int? ?? DateTime.now().millisecondsSinceEpoch);
  }

  LogHub log(String name) => LogHub(this, name);
}

/// The sync engine's hub for one log (11 §13, 12 §2).
class LogHub implements Hub {
  LogHub(this.session, this.name);
  final HubSession session;
  final String name;
  String get _path => '/v1/logs/$name';

  @override
  Future<AppendResult> append(HubEntry entry) async {
    final r = await session.call('POST', _path, body: entry) as Map;
    return AppendResult(
      r['status'] as String,
      seq: (r['seq'] as int?) ?? 0,
      overQuota: r['overQuota'] == true,
    );
  }

  @override
  Future<HubPage?> read(int after, int limit) async {
    try {
      final r =
          await session.call('GET', '$_path?after=$after&limit=$limit') as Map;
      return HubPage(
        [
          for (final e in r['entries'] as List)
            (
              seq: (e as Map)['seq'] as int,
              entry: Map<String, dynamic>.from(e['entry'] as Map),
            ),
        ],
        r['lastSeq'] as int,
        r['hasMore'] as bool,
      );
    } on HubFailure catch (failure) {
      if (failure.code == 'cursor_expired') return null;
      rethrow;
    }
  }

  @override
  Future<HubStatus> status() async {
    final r = await session.call('GET', '$_path/status') as Map;
    return HubStatus(
      lastSeq: r['lastSeq'] as int,
      floorSeq: r['floorSeq'] as int,
      snapshotSeq: r['snapshotSeq'] as int,
      maxT: {
        for (final e in (r['maxT'] as Map).entries)
          e.key as String: e.value as int,
      },
      tailBytes: r['tailBytes'] as int,
      overQuota: r['overQuota'] == true,
    );
  }

  @override
  Future<HubSnapshot?> getSnapshot() async {
    final r = await session.call('GET', '$_path/snapshot') as Map;
    final s = r['snapshot'];
    return s == null ? null : Map<String, dynamic>.from(s as Map);
  }

  @override
  Future<String> putSnapshot(HubSnapshot snapshot, int compactThrough) async =>
      (await session.call(
                'PUT',
                '$_path/snapshot',
                body: {'snapshot': snapshot, 'compactThrough': compactThrough},
              )
              as Map)['status']
          as String;

  @override
  Future<String> deleteSpace(int expectLastSeq) async =>
      (await session.call('DELETE', '$_path?expect=$expectLastSeq')
              as Map)['status']
          as String;
}
