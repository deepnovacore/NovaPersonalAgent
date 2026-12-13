// Experience credentials never enter a personal provider configuration.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../agent_core/model_client.dart';
import '../protocol/wire.dart';

typedef ExperienceRequest =
    Future<Uint8List> Function(
      Uri uri,
      Map<String, Object>? body,
      String? bearer,
    );

final class ExperienceFailure implements Exception {
  const ExperienceFailure(this.code);
  final String code;

  @override
  String toString() => 'ExperienceFailure($code)';
}

/// How joining the waitlist ended. [joined] and [alreadyJoined] are both a
/// success: the address is on the list either way.
enum WaitlistResult {
  joined,
  alreadyJoined,
  invalidEmail,
  rateLimited,
  unavailable,
}

/// A plain shape check before anything is sent: something@something.tld.
final _email = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
bool isWaitlistEmail(String email) => _email.hasMatch(email.trim());

final class ExperienceSession {
  ExperienceSession({FlutterSecureStorage? storage, ExperienceRequest? request})
    : _storage = storage ?? _defaultStorage,
      _request = request; // ignore: prefer_initializing_formals

  static const _defaultStorage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  static const _installationKey = 'novacore.experience.installation.v1';
  static const _testerKey = 'novacore.experience.tester.v1';

  /// Set while the user has paused the trial on this phone: nothing is sent
  /// through the gateway, but the code, its allowance and its days stay.
  static const _pausedKey = 'novacore.experience.paused.v1';
  static final _credential = RegExp(r'^[A-Za-z0-9_-]{43}$');
  static final _tester = RegExp(r'^[A-Za-z0-9_-]{8,64}$');
  static const profileRequestTimeout = Duration(seconds: 245);
  static final origin = Uri.parse('https://api.deepnovacore.com');

  /// Where the experience-code page signs up for the waitlist, on [origin].
  static const waitlistPath = '/nearside/beta/waitlist';

  final FlutterSecureStorage _storage;
  final ExperienceRequest? _request;
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  bool _closed = false;
  Future<String>? _redeeming;
  final _tokens = <(String, String), ({String token, int expiresAt})>{};
  final _renewals = <(String, String), Future<String>>{};

  Future<Uint8List> _send(
    Uri uri,
    Map<String, Object>? body,
    String? bearer, {
    int limit = 2048,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (_closed) throw const ExperienceFailure('cancelled');
    if (_request case final request?) return request(uri, body, bearer);
    return (() async {
      final request = await _http.postUrl(uri);
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      if (bearer != null) {
        request.headers.set('Authorization', 'Bearer $bearer');
      }
      request.write(jsonEncode(body));
      final response = await request.close();
      if (response.statusCode != 200) {
        await response.drain<void>();
        throw ExperienceFailure(switch (response.statusCode) {
          400 => 'invalid_request',
          401 when uri.path.endsWith('/redeem') => 'invalid_invite',
          401 || 403 => 'enrollment_inactive',
          409 => 'installation_enrolled',
          410 => 'invite_expired',
          429 => 'rate_limited',
          _ => 'unavailable',
        });
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > limit) {
          throw const ExperienceFailure('invalid_response');
        }
        bytes.add(chunk);
      }
      if (_closed) throw const ExperienceFailure('cancelled');
      return bytes.takeBytes();
    })().timeout(timeout);
  }

  Future<Map<String, dynamic>> _json(
    String path, {
    Map<String, Object>? body,
    String? bearer,
    Map<String, String>? query,
  }) async {
    try {
      return Wire.json(
        await _send(
          origin.replace(path: '/nearside/beta/$path', queryParameters: query),
          body,
          bearer,
        ),
        limit: 2048,
      );
    } on ExperienceFailure {
      rethrow;
    } catch (_) {
      throw const ExperienceFailure('unavailable');
    }
  }

  static final _redeemed = StreamController<void>.broadcast();

  /// Fires after any code is redeemed on this device, from whichever screen:
  /// what it opens (video calls, say) can follow at once.
  static Stream<void> get redeemed => _redeemed.stream;

  static final _changed = StreamController<void>.broadcast();

  /// Fires after a code is redeemed, paused or resumed on this device.
  static Stream<void> get changed => _changed.stream;

  /// Whether the user paused the trial on this phone.
  Future<bool> paused() async {
    try {
      return await _storage.read(key: _pausedKey) != null;
    } catch (_) {
      return false;
    }
  }

  /// Stops every use of the gateway on this phone until [resume]: chat,
  /// scheduled runs, voice and avatar calls. Local only; the server keeps
  /// the code and its allowance.
  Future<void> pause() async {
    await _storage.write(key: _pausedKey, value: '1');
    _tokens.clear();
    _changed.add(null);
  }

  Future<void> resume() async {
    await _storage.delete(key: _pausedKey);
    _changed.add(null);
  }

  /// Redeemed and not paused: whether the gateway may be used now.
  Future<bool> active() async => await enrolled() && !await paused();

  Future<String> redeem(String code) {
    if (_redeeming != null) {
      return Future.error(const ExperienceFailure('redeem_in_progress'));
    }
    return _redeeming = _redeem(code).whenComplete(() => _redeeming = null);
  }

  Future<String> _redeem(String code) async {
    var secret = await _storage.read(key: _installationKey);
    if (secret == null) {
      secret = base64UrlEncode(
        List<int>.generate(32, (_) => Random.secure().nextInt(256)),
      ).replaceAll('=', '');
      await _storage.write(key: _installationKey, value: secret);
    }
    if (!_credential.hasMatch(secret)) {
      throw const ExperienceFailure('invalid_installation');
    }
    final data = await _json(
      'redeem',
      body: {'code': code.trim(), 'installation_secret': secret},
    );
    final testerId = data['tester_id'];
    if (testerId is! String || !_tester.hasMatch(testerId) || !_isLive(data)) {
      throw const ExperienceFailure('invalid_response');
    }
    await _storage.write(key: _testerKey, value: testerId);
    // Redeeming a code is asking for the trial: a pause ends with it.
    await _storage.delete(key: _pausedKey);
    _tokens.clear();
    _redeemed.add(null);
    _changed.add(null);
    return testerId;
  }

  /// Puts [email] on the waitlist for experience codes. Anonymous: no
  /// installation secret and no bearer. An address that fails the shape
  /// check is never sent.
  Future<WaitlistResult> joinWaitlist(String email, {String? locale}) async {
    final address = email.trim();
    if (!isWaitlistEmail(address)) return WaitlistResult.invalidEmail;
    String? platform;
    try {
      platform = Platform.operatingSystem;
    } catch (_) {}
    try {
      final data = Wire.json(
        await _send(origin.replace(path: waitlistPath), {
          'email': address,
          'locale': ?locale,
          'platform': ?platform,
          'source': 'experience_code',
        }, null),
        limit: 2048,
      );
      return switch (data['status']) {
        'joined' => WaitlistResult.joined,
        'already_joined' => WaitlistResult.alreadyJoined,
        _ => WaitlistResult.unavailable,
      };
    } on ExperienceFailure catch (failure) {
      return switch (failure.code) {
        'invalid_request' || 'invalid_email' => WaitlistResult.invalidEmail,
        'rate_limited' => WaitlistResult.rateLimited,
        _ => WaitlistResult.unavailable,
      };
    } catch (_) {
      return WaitlistResult.unavailable;
    }
  }

  static bool _isLive(Map<String, dynamic> data) =>
      data['expires_at'] is int &&
      (data['expires_at'] as int) > DateTime.now().millisecondsSinceEpoch;

  /// A gateway token for [scope]; throws `paused` while the trial is paused.
  Future<String> token(String testerId, String scope) async {
    if (await paused()) throw const ExperienceFailure('paused');
    return _token(testerId, scope);
  }

  Future<String> _token(String testerId, String scope) async {
    if (await _storage.read(key: _testerKey) != testerId) {
      throw const ExperienceFailure('enrollment_inactive');
    }
    final id = (testerId, scope);
    final cached = _tokens[id];
    // A voice token is checked when the request arrives, so it has to outlast
    // what happens first: recording and upload, or a clip's segments.
    final margin = switch (scope) {
      'profile' => profileRequestTimeout.inMilliseconds,
      'asr' => 150_000,
      'tts' => 90_000,
      _ => 15_000,
    };
    if (cached != null &&
        cached.expiresAt > DateTime.now().millisecondsSinceEpoch + margin) {
      return cached.token;
    }
    return _renewals[id] ??= _renew(testerId, scope).whenComplete(() {
      _renewals.remove(id);
    });
  }

  Future<String> _renew(String testerId, String scope) async {
    final secret = await _storage.read(key: _installationKey);
    if (secret == null || !_credential.hasMatch(secret)) {
      throw const ExperienceFailure('invalid_installation');
    }
    final data = await _json(
      'token',
      body: {'installation_secret': secret, 'scope': scope},
    );
    final token = data['token'];
    if (token is! String ||
        !_credential.hasMatch(token) ||
        !_isLive(data) ||
        data['tester_id'] != testerId ||
        await _storage.read(key: _testerKey) != testerId) {
      throw const ExperienceFailure('invalid_response');
    }
    _tokens[(testerId, scope)] = (
      token: token,
      expiresAt: data['expires_at'] as int,
    );
    return token;
  }

  /// Whether an experience code was redeemed on this phone. Local only: it
  /// says nothing about whether the server still honours it.
  Future<bool> enrolled() async {
    try {
      final tester = await _storage.read(key: _testerKey);
      return tester != null && _tester.hasMatch(tester);
    } catch (_) {
      return false;
    }
  }

  Future<String> enrolledTester() async {
    final tester = await _storage.read(key: _testerKey);
    if (tester == null || !_tester.hasMatch(tester)) {
      throw const ExperienceFailure('enrollment_required');
    }
    return tester;
  }

  Future<String?> resumeInvite({String scope = 'text'}) async {
    final testerId = await _storage.read(key: _testerKey);
    if (testerId == null || !_tester.hasMatch(testerId)) return null;
    _tokens.remove((testerId, scope));
    try {
      // Only asks whether the code is still honoured, which a pause does
      // not change; nothing of the user's is sent.
      await _token(testerId, scope);
      return testerId;
    } on ExperienceFailure catch (error) {
      if (error.code == 'enrollment_inactive' ||
          error.code == 'invalid_installation') {
        return null;
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> refreshPersona(
    String personaId,
    String version,
  ) async {
    final grant = await token(await enrolledTester(), 'profile');
    const limit = 1024 * 1024;
    return Wire.json(
      await _send(
        origin.replace(path: '/nearside/beta/persona-profile'),
        {'persona_id': personaId, 'source_version': version},
        grant,
        timeout: profileRequestTimeout,
        limit: limit,
      ),
      limit: limit,
    );
  }

  /// The experience model when a code is redeemed on this device and not
  /// paused, else null.
  Future<ModelConfiguration?> modelIfEnrolled() async =>
      await active() ? await model() : null;

  Future<ModelConfiguration> model() async {
    try {
      return ModelConfiguration(
        endpoint: origin.replace(path: '/nearside/beta/v1').toString(),
        model: 'deepseek-flash',
        key: await token(await enrolledTester(), 'text'),
      );
    } on ExperienceFailure catch (error) {
      throw AgentFailure('experience_${error.code}');
    }
  }

  /// The gateway's longest wait for a chat voice rewrite: it gives Gemini
  /// 60 s and nginx cuts at 75 s.
  static const chatVoiceTimeout = Duration(seconds: 80);

  /// A report said in the persona's voice by the trial gateway (Gemini 4
  /// Hydrogen, billed to the code's daily allowance). Throws on anything but
  /// a usable text; the caller falls back.
  Future<String> chatVoice({
    required String report,
    required String source,
    String? persona,
    String? intent,
    List<(String, String)> recent = const [],
  }) async {
    final token = await this.token(await enrolledTester(), 'chat_voice');
    final data = Wire.json(
      await _send(
        origin.replace(path: '/nearside/beta/v1/chat-voice'),
        {
          'report': report.length > 12000 ? report.substring(0, 12000) : report,
          'source': source,
          if (persona != null && persona.isNotEmpty)
            'persona': persona.length > 4000
                ? persona.substring(0, 4000)
                : persona,
          if (intent != null && intent.isNotEmpty)
            'intent': intent.length > 1000 ? intent.substring(0, 1000) : intent,
          if (recent.isNotEmpty)
            'recent': [
              for (final (role, text) in recent.skip(
                recent.length > 6 ? recent.length - 6 : 0,
              ))
                {'role': role, 'text': text},
            ],
        },
        token,
        limit: 64 * 1024,
        timeout: chatVoiceTimeout,
      ),
      limit: 64 * 1024,
    );
    final text = data['text'];
    if (text is! String || text.trim().isEmpty) {
      throw const ExperienceFailure('invalid_response');
    }
    return text;
  }

  void dispose() {
    _closed = true;
    _http.close(force: true);
    _tokens.clear();
  }
}
