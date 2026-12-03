// ignore_for_file: prefer_initializing_formals
// The experience gateway's avatar service: which characters exist, and a
// leased video stream that follows the phone's own voice call. Nothing about a
// character is built into the app; everything arrives with the manifest.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show Listenable, visibleForTesting;
import 'package:flutter/painting.dart' show FileImage, ImageProvider;

import '../../experience/experience_session.dart' show ExperienceFailure;
import '../voice_provider.dart';
import 'avatar_call_controller.dart';
import 'avatar_contract.dart';
import 'avatar_synced_voice_provider.dart';
import 'ws_avatar_relay.dart';

final class AvatarServiceFailure implements Exception {
  const AvatarServiceFailure(this.code);
  final String code;

  @override
  String toString() => 'AvatarServiceFailure($code)';
}

/// One character from `GET /novacore/beta/avatar/characters`.
final class AvatarCharacter {
  const AvatarCharacter({required this.id, required this.names, this.portrait});

  final String id;

  /// Display name per app language (`zh`, `en`).
  final Map<String, String> names;
  final Uri? portrait;

  String name(String language) =>
      names[language] ?? names['en'] ?? names['zh'] ?? names.values.first;

  static final _id = RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$');

  /// The manifest's characters; malformed entries are skipped, never shown.
  static List<AvatarCharacter> parseManifest(Object? json) {
    final list = json is Map ? json['characters'] : null;
    if (list is! List) throw const FormatException('avatar_manifest');
    final seen = <String>{};
    final out = <AvatarCharacter>[];
    for (final item in list.take(32)) {
      if (item is! Map) continue;
      final id = item['id'];
      final display = item['display_name'];
      if (id is! String || !_id.hasMatch(id) || !seen.add(id)) continue;
      final names = <String, String>{};
      if (display is Map) {
        for (final language in const ['zh', 'en']) {
          final value = display[language];
          if (value is String && value.trim().isNotEmpty) {
            names[language] = value.trim().length > 24
                ? value.trim().substring(0, 24)
                : value.trim();
          }
        }
      }
      if (names.isEmpty) continue;
      final raw = item['portrait_url'];
      final portrait = raw is String ? Uri.tryParse(raw) : null;
      out.add(
        AvatarCharacter(
          id: id,
          names: names,
          portrait: portrait != null && portrait.scheme == 'https'
              ? portrait
              : null,
        ),
      );
    }
    return out;
  }
}

typedef AvatarHttpResponse = ({int status, Uint8List body});

/// One HTTP exchange. [bearer] is null for portrait hosts other than the API.
typedef AvatarHttp =
    Future<AvatarHttpResponse> Function(
      String method,
      Uri uri,
      String? bearer, {
      int limit,
    });

typedef AvatarLease = ({String id, DateTime expiresAt});

/// What the phone voice session offers to an avatar call.
abstract interface class AvatarSessionControls {
  bool get muted;
  Future<void> toggleMute();
  Future<void> stop();

  /// Notifies when [muted] may have changed.
  Listenable? get changes;
}

/// A prepared avatar call: hand [provider] to the voice session and show
/// [controller] on the avatar call page.
final class AvatarCallSetup {
  AvatarCallSetup({
    required this.character,
    required this.provider,
    required this.controller,
  });
  final AvatarCharacter character;
  final AvatarSyncedVoiceProvider provider;
  final AvatarCallController controller;
}

/// Lease failures that leave the call on plain voice.
const avatarFallbackCodes = {
  'avatar_busy',
  'avatar_capacity',
  'avatar_quota',
  'avatar_quota_exceeded',
  'avatar_unavailable',
  'avatar_service_unavailable',
};

final class AvatarService {
  AvatarService({
    required this.token,
    required this.origin,
    AvatarHttp? http,
    Future<WebSocket> Function(Uri uri, String bearer)? dial,
    Future<Directory> Function()? cacheDirectory,
  }) : _http = http ?? _defaultHttp,
       _dial = dial ?? _defaultDial,
       _cacheDirectory = cacheDirectory;

  /// An experience token with the `avatar` scope.
  final Future<String> Function() token;
  final Uri origin;
  final AvatarHttp _http;
  final Future<WebSocket> Function(Uri, String) _dial;
  final Future<Directory> Function()? _cacheDirectory;

  static const _prefix = '/novacore/beta/avatar';

  Uri _endpoint(
    String path, {
    Map<String, String>? query,
    bool websocket = false,
  }) => origin.replace(
    path: '$_prefix/$path',
    queryParameters: query,
    scheme: websocket ? (origin.scheme == 'https' ? 'wss' : 'ws') : null,
  );

  Future<String> _bearer() async {
    final value = await token().timeout(const Duration(seconds: 8));
    if (value.length > 8192 || !RegExp(r'^[\x21-\x7e]+$').hasMatch(value)) {
      throw const AvatarServiceFailure('invalid_token');
    }
    return value;
  }

  Future<Map<String, dynamic>> _json(
    String method,
    String path, {
    Map<String, String>? query,
    int limit = 4096,
  }) async {
    final AvatarHttpResponse response;
    try {
      response = await _http(
        method,
        _endpoint(path, query: query),
        await _bearer(),
        limit: limit,
      ).timeout(const Duration(seconds: 10));
    } on AvatarServiceFailure {
      rethrow;
    } on ExperienceFailure catch (failure) {
      // The code itself no longer counts: said as such, so the look entry
      // goes and the person is told, instead of a generic avatar notice.
      throw AvatarServiceFailure(switch (failure.code) {
        'enrollment_inactive' ||
        'enrollment_required' ||
        'invalid_installation' => 'enrollment_inactive',
        'unauthorized' || 'invalid_token' => failure.code,
        _ => 'avatar_unavailable',
      });
    } catch (_) {
      throw const AvatarServiceFailure('avatar_unavailable');
    }
    if (response.status == HttpStatus.noContent) return const {};
    Object? value;
    try {
      value = jsonDecode(utf8.decode(response.body));
    } catch (_) {
      value = null;
    }
    if (response.status != HttpStatus.ok) {
      final error = value is Map ? value['error'] : null;
      final code = error is Map ? error['code'] : null;
      if (code is String && RegExp(r'^[a-z_]{3,48}$').hasMatch(code)) {
        throw AvatarServiceFailure(code);
      }
      throw AvatarServiceFailure(switch (response.status) {
        401 || 403 => 'enrollment_inactive',
        429 => 'avatar_busy',
        _ => 'avatar_unavailable',
      });
    }
    if (value is! Map<String, dynamic>) {
      throw const AvatarServiceFailure('avatar_unavailable');
    }
    return value;
  }

  Future<List<AvatarCharacter>> characters() async {
    final value = await _json('GET', 'characters', limit: 64 * 1024);
    try {
      return AvatarCharacter.parseManifest(value);
    } on FormatException {
      throw const AvatarServiceFailure('avatar_unavailable');
    }
  }

  Future<AvatarLease> lease(String character) async {
    final value = await _json('POST', 'lease', query: {'character': character});
    final id = value['id'], expiry = value['expires_at'];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (id is! String ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(id) ||
        expiry is! int ||
        expiry <= now ||
        expiry > now + const Duration(hours: 2).inMilliseconds) {
      throw const AvatarServiceFailure('avatar_unavailable');
    }
    return (id: id, expiresAt: DateTime.fromMillisecondsSinceEpoch(expiry));
  }

  Future<void> release(String lease) async {
    try {
      await _json('POST', '$lease/release');
    } catch (_) {
      // The gateway closes the reservation at its deadline anyway.
    }
  }

  final _portraits = <String, Future<ImageProvider?>>{};

  /// The portrait, cached on disk; null keeps the neutral placeholder. A
  /// failed download is not remembered: the next ask tries again.
  Future<ImageProvider?> portrait(AvatarCharacter character) {
    final key = '${character.id} ${character.portrait}';
    return _portraits[key] ??= _portrait(character).then((image) {
      if (image == null) _portraits.remove(key);
      return image;
    });
  }

  Future<ImageProvider?> _portrait(AvatarCharacter character) async {
    final url = character.portrait, cache = _cacheDirectory;
    if (url == null || cache == null) return null;
    try {
      final directory = Directory('${(await cache()).path}/avatar-portraits');
      final file = File(
        '${directory.path}/${sha256.convert(utf8.encode(url.toString()))}',
      );
      if (!await file.exists()) {
        final response = await _http(
          'GET',
          url,
          // The token goes only to the gateway itself: scheme, host and port.
          url.origin == origin.origin ? await _bearer() : null,
          limit: 2 * 1024 * 1024,
        ).timeout(const Duration(seconds: 15));
        if (response.status != HttpStatus.ok || response.body.isEmpty) {
          return null;
        }
        await directory.create(recursive: true);
        final partial = File('${file.path}.part');
        await partial.writeAsBytes(response.body, flush: true);
        await partial.rename(file.path);
      }
      return FileImage(file);
    } catch (_) {
      return null;
    }
  }

  /// Leases a stream for [character] and wraps [inner], the call's own voice.
  /// Throws [AvatarServiceFailure]; the caller then calls with [inner] alone.
  Future<AvatarCallSetup> start({
    required AvatarCharacter character,
    required VoiceProvider inner,
    required AvatarSessionControls session,
    required String language,
    ImageProvider? portrait,
  }) async {
    var current = await lease(character.id);
    var closed = false;
    final relay = WsAvatarRelay(
      uri: _endpoint('${current.id}/stream', websocket: true),
      token: current.id,
      expiresAt: current.expiresAt,
      character: character.id,
      // The stream path names the lease, so every dial uses the newest one.
      connector: (_) async => _dial(
        _endpoint('${current.id}/stream', websocket: true),
        await _bearer(),
      ),
      renewLease: () async {
        final previous = current.id;
        final next = await lease(character.id);
        if (closed) {
          // The call ended while renewing: the new lease is never used.
          unawaited(release(next.id));
          throw const AvatarServiceFailure('avatar_closed');
        }
        current = next;
        unawaited(release(previous));
        return (token: current.id, expiresAt: current.expiresAt);
      },
    );
    final provider = AvatarSyncedVoiceProvider(
      inner: inner,
      relay: relay,
      sendMicrophoneToAvatar: false,
      // Never holds up the call's own teardown; the gateway also expires it.
      onClosed: () async {
        closed = true;
        unawaited(release(current.id));
      },
    );
    final controller = AvatarCallController(
      look: AvatarLook(name: character.name(language), portrait: portrait),
      feed: provider.feed,
      host: _Host(session, provider),
    );
    return AvatarCallSetup(
      character: character,
      provider: provider,
      controller: controller,
    );
  }

  static Future<AvatarHttpResponse> _defaultHttp(
    String method,
    Uri uri,
    String? bearer, {
    int limit = 4096,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      if (method == 'POST') request.contentLength = 0;
      if (bearer != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      }
      final response = await request.close();
      final body = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (body.length + chunk.length > limit) {
          throw const AvatarServiceFailure('avatar_unavailable');
        }
        body.add(chunk);
      }
      return (status: response.statusCode, body: body.takeBytes());
    } finally {
      client.close(force: true);
    }
  }

  @visibleForTesting
  static Future<WebSocket> defaultDial(Uri uri, String bearer) =>
      _defaultDial(uri, bearer);

  static Future<WebSocket> _defaultDial(Uri uri, String bearer) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    final upgrade = _NoRedirectUpgradeClient(client);
    try {
      return await WebSocket.connect(
        uri.toString(),
        headers: {HttpHeaders.authorizationHeader: 'Bearer $bearer'},
        customClient: upgrade,
      );
    } on WebSocketException {
      // The exception does not say why; the recorded status does.
      if (upgrade.status case 401 || 403) throw const AvatarRelayRefused();
      rethrow;
    } finally {
      // A successful upgrade detaches the socket from the HTTP client.
      client.close(force: true);
    }
  }
}

final class _Host implements AvatarCallHost {
  _Host(this._session, this._provider);
  final AvatarSessionControls _session;
  final AvatarSyncedVoiceProvider _provider;

  @override
  bool get muted => _session.muted;
  @override
  Future<void> toggleMute() => _session.toggleMute();
  @override
  Future<void> stop() => _session.stop();
  @override
  void setAvatarEnabled(bool on) => _provider.setAvatarEnabled(on);
  @override
  Listenable? get changes => _session.changes;
}

// WebSocket.connect uses its custom client's openUrl for the upgrade request.
class _NoRedirectUpgradeClient implements HttpClient {
  _NoRedirectUpgradeClient(this.client);
  final HttpClient client;

  /// The upgrade response's status, once it arrived.
  int? status;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await client.openUrl(method, url);
    request.followRedirects = false;
    // Registered before WebSocket.connect listens, so it is set by the time
    // a refused upgrade throws.
    unawaited(
      request.done.then(
        (response) => status = response.statusCode,
        onError: (Object _) => null,
      ),
    );
    return request;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
