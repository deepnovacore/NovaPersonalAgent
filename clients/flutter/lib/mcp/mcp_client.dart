import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Amap's hosted server lists its tools for any key and only reports a bad
/// key or spent quota inside a failed call's text (its infocode). These map
/// to the failures the rest of the hub already shows; null otherwise.
String? amapKeyFailure(String text) {
  if (RegExp(
    r'INVALID_USER_KEY|USERKEY_PLAT_NOMATCH|INVALID_USER_SCODE|USER_KEY_RECYCLED|INVALID_USER_IP|INVALID_USER_DOMAIN|INVALID_USER_SIGNATURE|SERVICE_NOT_AVAILABLE',
  ).hasMatch(text)) {
    return 'mcp_unauthorized';
  }
  if (RegExp(
    r'DAILY_QUERY_OVER_LIMIT|ACCESS_TOO_FREQUENT|CUQPS_HAS_EXCEEDED_THE_LIMIT|CKQPS_HAS_EXCEEDED_THE_LIMIT|CQPS_HAS_EXCEEDED_THE_LIMIT|QUOTA_PLAN_RUN_OUT|ABROAD_DAILY_QUERY_OVER_LIMIT',
  ).hasMatch(text)) {
    return 'mcp_rate_limited';
  }
  return null;
}

/// A JSON-RPC error some servers use for a refused key or spent quota
/// (DiDi answers a bad key with `auth failed`); anything else is `mcp_error`.
String rpcErrorFailure(Object? error) {
  final message = error is Map ? '${error['message'] ?? ''}' : '';
  if (RegExp(
    r'auth|unauthori[sz]ed|invalid (api )?key',
    caseSensitive: false,
  ).hasMatch(message)) {
    return 'mcp_unauthorized';
  }
  if (RegExp(
    r'rate.?limit|too many requests|quota',
    caseSensitive: false,
  ).hasMatch(message)) {
    return 'mcp_rate_limited';
  }
  return 'mcp_error';
}

final class McpFailure implements Exception {
  const McpFailure(this.code);

  /// `mcp_unauthorized`, `mcp_not_found`, `mcp_unreachable`,
  /// `mcp_rate_limited`, `mcp_invalid_response`,
  /// `mcp_too_large`, `mcp_error` or `mcp_invalid_endpoint`.
  final String code;
  @override
  String toString() => 'McpFailure($code)';
}

/// The part of remote MCP that NearSide uses: tools over Streamable HTTP. One
/// request per POST; the answer is read whether the server replies with JSON
/// or with an event stream. No server-initiated messages, no resumption.
final class McpClient {
  McpClient(
    this.endpoint, {
    Map<String, String> headers = const {},
    this.timeout = const Duration(seconds: 30),
    this.responseBytes = 1024 * 1024,
  }) : _headers = Map.unmodifiable(headers) {
    final host = endpoint.host.replaceAll('[', '').replaceAll(']', '');
    final loopback =
        host == 'localhost' ||
        (InternetAddress.tryParse(host)?.isLoopback ?? false);
    if (endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasFragment ||
        !(endpoint.scheme == 'https' ||
            (endpoint.scheme == 'http' && loopback))) {
      throw const McpFailure('mcp_invalid_endpoint');
    }
  }

  static const protocolVersion = '2025-06-18';
  final Uri endpoint;
  final Duration timeout;
  final int responseBytes;
  final Map<String, String> _headers;
  late final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    // Deliberately DIRECT. [_connect] resolves the host and checks the
    // address it dials ([blockedAddress]); a proxy would resolve and connect
    // on its own and bypass that check, and an environment proxy would get
    // the CONNECT sent to the server itself. On iOS Dart's HttpClient never
    // sees the system proxy settings anyway, so nothing is lost there.
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = _connect;

  /// Connects only to addresses a server can live on. Checked on the
  /// resolved address, so a name that resolves to cloud metadata is refused
  /// too. Home and office networks stay reachable: self-hosted MCP servers
  /// on a LAN are common.
  static Future<ConnectionTask<Socket>> _connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    final addresses = await InternetAddress.lookup(uri.host);
    if (addresses.isEmpty || addresses.any(blockedAddress)) {
      throw const McpFailure('mcp_blocked_address');
    }
    final address = addresses.first;
    return uri.scheme == 'https'
        ? SecureSocket.startConnect(address, uri.port)
        : Socket.startConnect(address, uri.port);
  }

  /// Link-local (where cloud metadata lives), unspecified and multicast.
  static bool blockedAddress(InternetAddress address) {
    final b = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      return b[0] == 169 && b[1] == 254 || b[0] == 0 || b[0] >= 224;
    }
    // An IPv4-mapped IPv6 address is judged as the IPv4 inside it.
    final mapped =
        b.sublist(0, 10).every((e) => e == 0) && b[10] == 0xff && b[11] == 0xff;
    if (mapped) {
      return blockedAddress(InternetAddress.fromRawAddress(b.sublist(12)));
    }
    final unspecified = b.every((e) => e == 0);
    final linkLocal = b[0] == 0xfe && (b[1] & 0xc0) == 0x80;
    final awsMetadata = address.address == 'fd00:ec2::254';
    return unspecified || linkLocal || b[0] == 0xff || awsMetadata;
  }

  String? _session, _version;
  Future<void>? _ready;
  var _id = 0;

  Future<List<Map<String, dynamic>>> listTools() async {
    final tools = <Map<String, dynamic>>[];
    String? cursor;
    // A server that never ends its paging is cut off, not followed forever.
    for (var page = 0; page < 8; page++) {
      final result = await _call('tools/list', {'cursor': ?cursor});
      final listed = result['tools'];
      if (listed is! List) throw const McpFailure('mcp_invalid_response');
      tools.addAll(
        listed.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
      );
      final next = result['nextCursor'];
      if (next is! String || next.isEmpty) break;
      cursor = next;
    }
    return tools;
  }

  /// The tool's text output and whether the tool itself reported a failure.
  Future<({String text, bool failed})> callTool(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    final result = await _call('tools/call', {
      'name': name,
      'arguments': arguments,
    });
    final content = result['content'];
    final text = [
      if (content is List)
        for (final part in content)
          if (part is Map && part['type'] == 'text' && part['text'] is String)
            part['text'] as String,
      if (content is! List || content.isEmpty)
        if (result['structuredContent'] != null)
          jsonEncode(result['structuredContent']),
    ].join('\n');
    return (text: text, failed: result['isError'] == true);
  }

  Future<Map<String, dynamic>> _call(
    String method,
    Map<String, dynamic> params,
  ) async {
    await (_ready ??= _initialize());
    try {
      return await _request(method, params);
    } on _SessionExpired {
      // The server forgot the session: start one more and ask once again.
      _session = null;
      await (_ready = _initialize());
      try {
        return await _request(method, params);
      } on _SessionExpired {
        throw const McpFailure('mcp_unreachable');
      }
    }
  }

  Future<void> _initialize() async {
    try {
      final result = await _request('initialize', {
        'protocolVersion': protocolVersion,
        'capabilities': <String, dynamic>{},
        'clientInfo': {'name': 'nova', 'version': '1'},
      });
      final version = result['protocolVersion'];
      if (version is! String) throw const McpFailure('mcp_invalid_response');
      _version = version;
      await _post({'jsonrpc': '2.0', 'method': 'notifications/initialized'});
    } on _SessionExpired {
      _ready = null;
      throw const McpFailure('mcp_unreachable');
    } catch (_) {
      _ready = null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _request(
    String method,
    Map<String, dynamic> params,
  ) async {
    final id = ++_id;
    final message = await _post({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    }, id: id);
    if (message == null) throw const McpFailure('mcp_invalid_response');
    final error = message['error'];
    if (error != null) throw McpFailure(rpcErrorFailure(error));
    final result = message['result'];
    if (result is! Map) throw const McpFailure('mcp_invalid_response');
    return Map<String, dynamic>.from(result);
  }

  /// Sends one message. With [id], returns the response carrying that id.
  Future<Map<String, dynamic>?> _post(
    Map<String, dynamic> body, {
    int? id,
  }) async {
    try {
      return await (() async {
        final request = await _http.postUrl(endpoint);
        request.followRedirects = false;
        request.headers
          ..contentType = ContentType.json
          ..set(
            HttpHeaders.acceptHeader,
            'application/json, text/event-stream',
          );
        _headers.forEach(request.headers.set);
        if (_session != null) request.headers.set('Mcp-Session-Id', _session!);
        if (_version != null) {
          request.headers.set('MCP-Protocol-Version', _version!);
        }
        request.add(utf8.encode(jsonEncode(body)));
        final response = await request.close();
        final status = response.statusCode;
        if (status == 401 || status == 403) {
          await response.drain<void>();
          throw const McpFailure('mcp_unauthorized');
        }
        if (status == 404 && _session != null) {
          await response.drain<void>();
          throw const _SessionExpired();
        }
        if (status < 200 || status >= 300) {
          await response.drain<void>();
          throw McpFailure(switch (status) {
            404 => 'mcp_not_found',
            429 => 'mcp_rate_limited',
            _ => 'mcp_unreachable',
          });
        }
        final session = response.headers.value('mcp-session-id');
        if (session != null && session.isNotEmpty && session.length <= 512) {
          _session = session;
        }
        if (id == null) {
          await response.drain<void>();
          return null;
        }
        final stream =
            response.headers.contentType?.mimeType == 'text/event-stream';
        var size = 0;
        final text = StringBuffer();
        // The bound is on bytes received, not decoded characters.
        final counted = response.map((bytes) {
          size += bytes.length;
          if (size > responseBytes) throw const McpFailure('mcp_too_large');
          return bytes;
        });
        await for (final chunk in counted.transform(utf8.decoder)) {
          text.write(chunk);
          if (stream) {
            // Stop at the answer; the server may keep the stream open.
            final found = _streamed(text.toString(), id, complete: false);
            if (found != null) return found;
          }
        }
        if (stream) return _streamed(text.toString(), id, complete: true);
        final decoded = jsonDecode(text.toString());
        return _matching(decoded, id);
      })().timeout(timeout);
    } on McpFailure {
      rethrow;
    } on _SessionExpired {
      rethrow;
    } on FormatException {
      throw const McpFailure('mcp_invalid_response');
    } catch (_) {
      throw const McpFailure('mcp_unreachable');
    }
  }

  static Map<String, dynamic>? _matching(Object? decoded, int id) {
    for (final message in decoded is List ? decoded : [decoded]) {
      if (message is Map && message['id'] == id) {
        return Map<String, dynamic>.from(message);
      }
    }
    return null;
  }

  static Map<String, dynamic>? _streamed(
    String text,
    int id, {
    required bool complete,
  }) {
    final events = text.replaceAll('\r\n', '\n').split('\n\n');
    // The last piece is unfinished until the stream ends.
    for (final event in complete ? events : events.take(events.length - 1)) {
      final data = [
        for (final line in event.split('\n'))
          if (line.startsWith('data:')) line.substring(5).trimLeft(),
      ].join('\n');
      if (data.isEmpty) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(data);
      } on FormatException {
        continue;
      }
      final found = _matching(decoded, id);
      if (found != null) return found;
    }
    return null;
  }

  void close() => _http.close(force: true);
}

final class _SessionExpired implements Exception {
  const _SessionExpired();
}
