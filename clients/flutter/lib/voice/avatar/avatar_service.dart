// ignore_for_file: prefer_initializing_formals
// The experience gateway's avatar catalogue: which characters exist and their
// portraits. The call itself goes over TRTC (rtc/). Nothing about a character
// is built into the app; everything arrives with the manifest.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/painting.dart' show FileImage, ImageProvider;

import '../../experience/experience_session.dart' show ExperienceFailure;

final class AvatarServiceFailure implements Exception {
  const AvatarServiceFailure(this.code);
  final String code;

  @override
  String toString() => 'AvatarServiceFailure($code)';
}

/// One character from `GET /nearside/beta/avatar/characters`.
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

final class AvatarService {
  AvatarService({
    required this.token,
    required this.origin,
    AvatarHttp? http,
    Future<Directory> Function()? cacheDirectory,
  }) : _http = http ?? _defaultHttp,
       _cacheDirectory = cacheDirectory;

  /// An experience token with the `avatar` scope.
  final Future<String> Function() token;
  final Uri origin;
  final AvatarHttp _http;
  final Future<Directory> Function()? _cacheDirectory;

  static const _prefix = '/nearside/beta/avatar';

  Uri _endpoint(String path) => origin.replace(path: '$_prefix/$path');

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
    int limit = 4096,
  }) async {
    final AvatarHttpResponse response;
    try {
      response = await _http(
        method,
        _endpoint(path),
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
}
