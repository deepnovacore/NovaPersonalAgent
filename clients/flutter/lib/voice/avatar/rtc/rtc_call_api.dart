// The three control requests of the TRTC avatar call: dial, heartbeat, hang up.
// Contract: rtc-openapi.yaml from the RTC service (POST/GET/DELETE
// /rtc/v1/calls). Media never passes through here; it goes through TRTC.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// A refused or failed control request. [code] is the service's `detail`
/// when it sent one (avatar_capacity, avatar_quota_exceeded, unauthorized,
/// unknown_call, ...), else `http_<status>`, or `network` with no response.
class RtcCallFailure implements Exception {
  const RtcCallFailure(this.code, [this.status]);
  final String code;
  final int? status;

  /// The service no longer knows the call, or it belongs to someone else.
  bool get callGone => status == 404;

  /// The token was refused: the caller should drop it before trying again.
  bool get unauthorized => status == 401 || status == 403;

  @override
  String toString() => 'RtcCallFailure($code, $status)';
}

const rtcTerminalStates = {'ended', 'expired', 'failed'};

class RtcCallStatus {
  const RtcCallStatus({
    required this.callId,
    required this.botId,
    required this.state,
    required this.expiresAt,
  });

  final String callId, botId, state;

  /// Hard deadline of the call and of its room credentials.
  final DateTime expiresAt;

  bool get terminal => rtcTerminalStates.contains(state);

  static final _callId = RegExp(r'^[0-9a-f]{32}$');

  factory RtcCallStatus.fromJson(Map<String, dynamic> json) {
    final id = json['call_id'], bot = json['bot_id'];
    final state = json['state'], expires = json['expires_at'];
    if (id is! String ||
        !_callId.hasMatch(id) ||
        bot is! String ||
        bot.isEmpty ||
        state is! String ||
        expires is! int) {
      throw const FormatException('rtc_call_status');
    }
    return RtcCallStatus(
      callId: id,
      botId: bot,
      state: state,
      // The call's expires_at is Unix seconds (the token's is milliseconds).
      expiresAt: DateTime.fromMillisecondsSinceEpoch(expires * 1000),
    );
  }
}

/// A dialled call with the short-lived room credentials. Kept in memory only.
class RtcCallTicket extends RtcCallStatus {
  const RtcCallTicket({
    required super.callId,
    required super.botId,
    required super.state,
    required super.expiresAt,
    required this.sdkAppId,
    required this.roomId,
    required this.userId,
    required this.userSig,
    required this.privateMapKey,
  });

  final int sdkAppId, roomId;
  final String userId, userSig, privateMapKey;

  factory RtcCallTicket.fromJson(Map<String, dynamic> json) {
    final status = RtcCallStatus.fromJson(json);
    final app = json['sdkAppId'], room = json['roomId'];
    final user = json['userId'], sig = json['userSig'];
    final map = json['privateMapKey'];
    if (app is! int ||
        app < 1 ||
        app > 0xFFFFFFFF ||
        room is! int ||
        room < 1 ||
        room > 0xFFFFFFFE ||
        user is! String ||
        user.isEmpty ||
        user == status.botId ||
        sig is! String ||
        sig.isEmpty ||
        map is! String ||
        map.isEmpty) {
      throw const FormatException('rtc_call_ticket');
    }
    return RtcCallTicket(
      callId: status.callId,
      botId: status.botId,
      state: status.state,
      expiresAt: status.expiresAt,
      sdkAppId: app,
      roomId: room,
      userId: user,
      userSig: sig,
      privateMapKey: map,
    );
  }
}

/// A fresh Idempotency-Key for one dial and its retries (UUID v4).
String newIdempotencyKey([Random? random]) {
  final r = random ?? Random.secure();
  final b = List.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

class RtcCallApi {
  RtcCallApi({
    required this.origin,
    required this.token,
    this.echo = false,
    HttpClient Function()? client,
  }) : _client = client ?? HttpClient.new;

  /// https origin, optionally with a path prefix (see parseRtcOrigin).
  final Uri origin;

  /// A current scope=avatar token, without the `Bearer ` prefix.
  final Future<String> Function() token;

  /// Ask for the echo probe instead of the avatar (debug builds).
  final bool echo;
  final HttpClient Function() _client;

  static const _maxBody = 16384;

  /// Dials. A lost or garbled response is retried once with the same [key],
  /// which returns the call it may already have created. [context] is the
  /// persona and memory the bot speaks with; a service that refuses a body
  /// gets the plain dial.
  Future<RtcCallTicket> create(
    String key, {
    Map<String, Object?>? context,
  }) async {
    Future<RtcCallTicket> dial(Map<String, Object?>? body) async =>
        RtcCallTicket.fromJson(await _send('POST', key: key, body: body));
    Future<RtcCallTicket> withContext() async {
      try {
        return await dial(context);
      } on RtcCallFailure catch (e) {
        final refusedBody =
            context != null &&
            const {400, 413, 415, 422}.contains(e.status) &&
            e.code != 'invalid_idempotency_key';
        if (!refusedBody) rethrow;
        return dial(null);
      }
    }

    try {
      return await withContext();
    } on RtcCallFailure catch (e) {
      if (e.status != null && e.status! < 500) rethrow;
    } on IOException {
      // The call may exist; the same key replays it.
    } on TimeoutException {
      // As above.
    } on FormatException {
      // A truncated success also needs reconciling.
    }
    return withContext();
  }

  /// Heartbeat: refreshes the idle timer and reports the state.
  Future<RtcCallStatus> status(String id) async =>
      RtcCallStatus.fromJson(await _send('GET', id: id));

  /// Hangs up; repeating it while the record is kept is harmless.
  Future<RtcCallStatus> end(String id) async =>
      RtcCallStatus.fromJson(await _send('DELETE', id: id));

  Future<Map<String, dynamic>> _send(
    String method, {
    String? id,
    String? key,
    Map<String, Object?>? body,
  }) async {
    final bearer = await token().timeout(const Duration(seconds: 8));
    if (bearer.isEmpty || RegExp(r'\s').hasMatch(bearer)) {
      throw const RtcCallFailure('unauthorized', 401);
    }
    final client = _client()..connectionTimeout = const Duration(seconds: 5);
    Future<Map<String, dynamic>> exchange() async {
      final uri = origin.replace(
        pathSegments: [
          ...origin.pathSegments,
          'rtc',
          'v1',
          'calls',
          ?id,
        ],
      );
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      if (key != null) request.headers.set('Idempotency-Key', key);
      if (echo) request.headers.set('X-RTC-Pilot-Mode', 'echo');
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close();
      final data = <int>[];
      await for (final chunk in response) {
        if (data.length + chunk.length > _maxBody) {
          throw const FormatException('rtc_response_size');
        }
        data.addAll(chunk);
      }
      final status = response.statusCode;
      final ok = status == 200 || (method == 'POST' && status == 201);
      Object? json;
      try {
        json = data.isEmpty ? null : jsonDecode(utf8.decode(data));
      } on FormatException {
        if (ok) rethrow;
      }
      if (!ok) {
        final detail = json is Map ? json['detail'] : null;
        throw RtcCallFailure(
          detail is String && detail.isNotEmpty ? detail : 'http_$status',
          status,
        );
      }
      if (json is! Map<String, dynamic>) {
        throw const FormatException('rtc_response');
      }
      return json;
    }

    try {
      return await exchange().timeout(const Duration(seconds: 10));
    } finally {
      client.close(force: true);
    }
  }
}
