// Account sign-in for providers whose plan or balance is reached by signing in
// rather than pasting a key: Kimi Code (OAuth device authorization, as the
// MoonshotAI kimi-cli does it) and a DeepSeek Platform account (PKCE with a
// loopback callback, as DeepSeek's own harness does it).
//
// Both end on the ordinary API-key route: the token is kept as the key of the
// provider's credential, so model choice, the conversation record and the
// native projection work as for a pasted key. Kimi's token expires and is
// renewed through [SubscriptionAccounts.freshKey] whenever the route is read.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_version.dart';
import 'browser_return.dart';
import 'model_client.dart';
import 'model_presets.dart';
import 'model_settings.dart';
import 'provider_credentials.dart';

const kimiCodeEndpoint = 'https://api.kimi.com/coding/v1';
const kimiAuthOrigin = 'https://auth.kimi.com';
// The public client of MoonshotAI/kimi-cli (src/kimi_cli/auth/oauth.py).
const kimiClientId = '17e5f671-d194-4dfb-9706-5516cb48c098';
const deepSeekPlatformOrigin = 'https://platform.deepseek.com';
const _appVersion = appVersion;
const _browserChannel = MethodChannel('nova/chatgpt_browser/v1');

/// The HTTP status and decoded JSON body (null when it is not JSON).
typedef AccountResponse = ({int status, Object? body});

/// One request to an account service: [form] is sent url-encoded, [json] as
/// JSON, neither as a GET.
typedef AccountRequest =
    Future<AccountResponse> Function(
      Uri uri, {
      Map<String, String>? form,
      Map<String, Object?>? json,
      Map<String, String> headers,
    });

String _random([int count = 32]) {
  final random = Random.secure();
  return base64Url
      .encode(List.generate(count, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

String pkceChallenge(String verifier) => base64Url
    .encode(sha256.convert(ascii.encode(verifier)).bytes)
    .replaceAll('=', '');

bool _isToken(Object? value) =>
    value is String &&
    value.isNotEmpty &&
    value.length <= 8192 &&
    !RegExp(r'[\x00-\x20\x7f]').hasMatch(value);

// ── Kimi Code ───────────────────────────────────────────────────────────────

/// What the person enters (or confirms) on Kimi's page to approve this device.
class KimiDeviceCode {
  const KimiDeviceCode({
    required this.userCode,
    required this.deviceCode,
    required this.verificationUri,
    required this.interval,
    required this.expiresIn,
  });
  final String userCode, deviceCode;
  final Uri verificationUri;
  final Duration interval, expiresIn;
}

KimiDeviceCode parseKimiDeviceCode(Object? body) {
  if (body is! Map) throw const AgentFailure('kimi_code_response_invalid');
  final user = body['user_code'], device = body['device_code'];
  final page = Uri.tryParse('${body['verification_uri_complete'] ?? ''}');
  if (user is! String ||
      user.isEmpty ||
      !_isToken(device) ||
      page == null ||
      page.scheme != 'https' ||
      page.userInfo.isNotEmpty ||
      !(page.host == 'kimi.com' || page.host.endsWith('.kimi.com'))) {
    throw const AgentFailure('kimi_code_response_invalid');
  }
  int seconds(Object? value, int fallback) =>
      value is num && value > 0 ? value.toInt() : fallback;
  return KimiDeviceCode(
    userCode: user,
    deviceCode: device as String,
    verificationUri: page,
    interval: Duration(seconds: seconds(body['interval'], 5)),
    expiresIn: Duration(seconds: seconds(body['expires_in'], 900)),
  );
}

String _keyHash(String key) => sha256.convert(utf8.encode(key)).toString();

/// An access token and how to renew it.
class AccountToken {
  const AccountToken({
    required this.access,
    required this.refresh,
    required this.expiresAt,
    required this.lifetime,
  });
  final String access, refresh;
  final DateTime expiresAt;
  final Duration lifetime;

  /// Renewed once half its life (at least five minutes) is left, as kimi-cli does.
  bool needsRefresh(DateTime now) {
    final margin = Duration(seconds: max(300, lifetime.inSeconds ~/ 2));
    return !now.isBefore(expiresAt.subtract(margin));
  }

  Map<String, Object?> toJson() => {
    // Which key this renews: a key pasted over the sign-in no longer matches.
    'for_key': _keyHash(access),
    'refresh_token': refresh,
    'expires_at': expiresAt.millisecondsSinceEpoch,
    'lifetime': lifetime.inSeconds,
  };
}

AccountToken parseKimiToken(Object? body, DateTime now) {
  if (body is! Map) throw const AgentFailure('kimi_code_response_invalid');
  final access = body['access_token'], refresh = body['refresh_token'];
  final expires = body['expires_in'];
  if (!_isToken(access) || !_isToken(refresh) || expires is! num) {
    throw const AgentFailure('kimi_code_response_invalid');
  }
  final lifetime = Duration(seconds: expires.toInt());
  return AccountToken(
    access: access as String,
    refresh: refresh as String,
    expiresAt: now.add(lifetime),
    lifetime: lifetime,
  );
}

/// The first model Kimi Code lists for this account, else its usual one.
String pickKimiModel(Object? body) {
  final data = body is Map ? body['data'] : null;
  if (data is List) {
    for (final entry in data) {
      final id = entry is Map ? entry['id'] : null;
      if (id is String && id.isNotEmpty && id.length <= 200) return id;
    }
  }
  return ModelPreset.byId('kimi-coding')!.recommendedModels.first;
}

// ── DeepSeek account ────────────────────────────────────────────────────────

/// The business payload of a Platform answer: `{code: 0, data: {biz_code: 0,
/// biz_data: …}}`; anything else is a failure whose details stay unreported.
Object? parseDeepSeekEnvelope(AccountResponse response) {
  final body = response.body;
  if (response.status == 401) {
    throw const AgentFailure('deepseek_account_expired');
  }
  if (response.status != 200 || body is! Map) {
    throw const AgentFailure('deepseek_account_unavailable');
  }
  if (body['code'] == 40003) {
    throw const AgentFailure('deepseek_account_expired');
  }
  final data = body['data'];
  if (body['code'] != 0 || data is! Map || data['biz_code'] != 0) {
    throw const AgentFailure('deepseek_account_unavailable');
  }
  return data['biz_data'];
}

/// A Platform page this sign-in may open: on the Platform's own origin at
/// [path], with nothing hidden in credentials or a fragment.
Uri deepSeekPage(Object? value, String path) {
  final uri = value is String ? Uri.tryParse(value) : null;
  if (uri == null ||
      uri.origin != deepSeekPlatformOrigin ||
      uri.path != path ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    throw const AgentFailure('deepseek_account_unavailable');
  }
  return uri;
}

/// The client identity the Platform expects with every account request.
Map<String, String> deepSeekClientHeaders(String language, Duration offset) => {
  'x-client-bundle-id': '',
  'x-client-platform': 'web',
  'x-client-version': _appVersion,
  'x-client-locale': language.toLowerCase().startsWith('zh')
      ? 'zh_CN'
      : 'en_US',
  'x-client-timezone-offset': '${offset.inSeconds}',
};

// ── Shared ─────────────────────────────────────────────────────────────────

/// Signs in to Kimi Code and DeepSeek accounts and keeps Kimi's token fresh.
class SubscriptionAccounts {
  SubscriptionAccounts(
    this.settings, {
    AccountRequest? request,
    Future<bool> Function(Uri)? openBrowser,
    Future<void> Function()? closeBrowser,
    Future<void> Function(Duration)? sleep,
    DateTime Function()? clock,
    this.language = 'zh',
    this.timeout = const Duration(minutes: 10),
  }) : request = request ?? _request,
       openBrowser = openBrowser ?? _openBrowser,
       closeBrowser = closeBrowser ?? _closeBrowser,
       sleep = sleep ?? Future<void>.delayed,
       clock = clock ?? DateTime.now;
  final ModelSettings settings;
  final AccountRequest request;
  final Future<bool> Function(Uri) openBrowser;
  final Future<void> Function() closeBrowser;
  final Future<void> Function(Duration) sleep;
  final DateTime Function() clock;
  final String language;
  final Duration timeout;

  static const tokensKey = 'nova.subscription-tokens.v1';
  static const deviceKey = 'nova.subscription-device.v1';

  FlutterSecureStorage get _storage => settings.storage;

  /// Like the other sign-ins' tokens: readable only while this device is
  /// unlocked, and never restored to another device.
  static const _iosStorage = IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  );

  static bool _signingIn = false;
  static int _attempt = 0;
  static Completer<void>? _abandoned;
  static final Map<String, Future<String>> _refreshing = {};

  bool get signingIn => _signingIn;

  /// Stops a pending sign-in; nothing it fetched afterwards is stored.
  void cancelSignIn() {
    _attempt++;
    final pending = _abandoned;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  void _ensureCurrent(int attempt) {
    if (attempt != _attempt) {
      throw const AgentFailure('account_sign_in_cancelled');
    }
  }

  Future<T> _exclusive<T>(Future<T> Function(int attempt) body) async {
    if (_signingIn) throw const AgentFailure('account_sign_in_pending');
    _signingIn = true;
    final attempt = ++_attempt;
    _abandoned = Completer<void>();
    try {
      return await body(attempt);
    } finally {
      _abandoned = null;
      _signingIn = false;
    }
  }

  /// Completes with a cancellation as soon as the sign-in is abandoned.
  Future<T> _orAbandoned<T>(Future<T> work) {
    final abandoned = _abandoned!.future.then<T>(
      (_) => throw const AgentFailure('account_sign_in_cancelled'),
    );
    return Future.any([work, abandoned]);
  }

  // ── Kimi Code ──

  Map<String, String> get _kimiHeaders => {
    'X-Msh-Platform': 'nova_personal_agent',
    'X-Msh-Version': _appVersion,
    'X-Msh-Device-Id': _deviceIdCache ?? '',
  };
  String? _deviceIdCache;

  /// Signs in with Kimi's device authorization: [onCode] gets the code to
  /// show while Kimi's page is open, then the conversation moves to Kimi Code
  /// on the account's model. [onCommit] runs once nothing can cancel the move.
  Future<void> signInKimi({
    void Function(KimiDeviceCode code)? onCode,
    void Function()? onCommit,
  }) => _exclusive((attempt) async {
    _deviceIdCache = await _deviceId();
    final code = parseKimiDeviceCode(
      _ok(
        await request(
          Uri.parse('$kimiAuthOrigin/api/oauth/device_authorization'),
          form: {'client_id': kimiClientId},
          headers: _kimiHeaders,
        ),
        'kimi_code',
      ).body,
    );
    _ensureCurrent(attempt);
    onCode?.call(code);
    // The answer comes by polling, not by a redirect: leaving the page (to
    // copy the code, or back to NearSide) is not giving up. The card's own
    // Cancel ends it.
    final opened = await _watchBrowser(
      code.verificationUri,
      leavingAbandons: false,
    );
    try {
      final token = await _orAbandoned(_pollKimi(code, attempt));
      _ensureCurrent(attempt);
      Object? listed;
      try {
        final answer = await request(
          Uri.parse('$kimiCodeEndpoint/models'),
          headers: {'Authorization': 'Bearer ${token.access}'},
        );
        if (answer.status == 200) listed = answer.body;
      } on AgentFailure {
        // The usual model is offered to every member.
      }
      final model = pickKimiModel(listed);
      _ensureCurrent(attempt);
      onCommit?.call();
      await settings.save(
        endpoint: kimiCodeEndpoint,
        model: model,
        key: token.access,
        auth: CredentialAuth.kimiAccount,
      );
      final saved = await settings.credentials.resolve(
        kimiCodeEndpoint,
        auth: CredentialAuth.kimiAccount,
      );
      if (saved != null) await _writeToken(saved.id, token);
    } finally {
      opened?.stop();
      try {
        await closeBrowser();
      } catch (_) {}
    }
  });

  Future<AccountToken> _pollKimi(KimiDeviceCode code, int attempt) async {
    final deadline = clock().add(code.expiresIn);
    var interval = code.interval;
    while (true) {
      _ensureCurrent(attempt);
      if (!clock().isBefore(deadline)) {
        throw const AgentFailure('kimi_code_sign_in_timeout');
      }
      final answer = await request(
        Uri.parse('$kimiAuthOrigin/api/oauth/token'),
        form: {
          'client_id': kimiClientId,
          'device_code': code.deviceCode,
          'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
        },
        headers: _kimiHeaders,
      );
      final body = answer.body;
      if (answer.status == 200 && body is Map && body['access_token'] != null) {
        return parseKimiToken(body, clock());
      }
      if (answer.status >= 500) {
        throw const AgentFailure('kimi_code_unavailable');
      }
      final error = body is Map ? body['error'] : null;
      switch (error) {
        case 'authorization_pending':
          break;
        case 'slow_down':
          interval += const Duration(seconds: 5);
        case 'expired_token':
          throw const AgentFailure('kimi_code_sign_in_timeout');
        case 'access_denied':
          throw const AgentFailure('kimi_code_authorization_declined');
        default:
          throw const AgentFailure('kimi_code_unavailable');
      }
      await sleep(interval);
    }
  }

  // ── DeepSeek account ──

  /// Signs in to a DeepSeek Platform account in the browser and moves the
  /// conversation to it. The Platform redirects back to a one-off listener on
  /// this device; the token it issues is paid from the account balance.
  Future<void> signInDeepSeek({void Function()? onCommit}) => _exclusive((
    attempt,
  ) async {
    final servers = <HttpServer>[];
    BrowserReturn? opened;
    HttpResponse? held;
    Uri? completion;
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      servers.add(server);
      final redirect = 'http://127.0.0.1:${server.port}/oauth/callback';
      final state = _random(), verifier = _random(64);
      final returned = Completer<String>();
      returned.future.ignore();
      var refused = false;
      server.listen((incoming) async {
        final uri = incoming.uri;
        final values = uri.queryParametersAll;
        // Refused on the Platform's page: the sign-in ends now, not at the
        // timeout.
        final refusal = uri.queryParameters['error'];
        if (incoming.method == 'GET' &&
            uri.path == '/oauth/callback' &&
            values.values.every((v) => v.length == 1) &&
            uri.queryParameters['state'] == state &&
            refusal != null &&
            !refused &&
            !returned.isCompleted) {
          refused = true;
          // The page goes out first: failing the sign-in closes this
          // listener, which would cut the page off.
          try {
            incoming.response
              ..persistentConnection = false
              ..headers.contentType = ContentType.html
              ..headers.set('Cache-Control', 'no-store')
              ..write(
                '<!doctype html><meta name="viewport" content="width=device-width"><p>Return to NearSide.</p>',
              );
            await incoming.response.close();
          } catch (_) {
            // The browser went away; the sign-in still ends.
          }
          if (!returned.isCompleted) {
            returned.completeError(
              AgentFailure(
                refusal == 'access_denied'
                    ? 'deepseek_account_authorization_declined'
                    : 'deepseek_account_unavailable',
              ),
            );
          }
          return;
        }
        if (incoming.method != 'GET' ||
            uri.path != '/oauth/callback' ||
            values.values.any((v) => v.length != 1) ||
            uri.queryParameters['state'] != state ||
            (uri.queryParameters['code'] ?? '').isEmpty ||
            refused ||
            returned.isCompleted) {
          incoming.response.statusCode = 400;
          await incoming.response.close();
          return;
        }
        // Answered once the code is exchanged: with the Platform's own
        // completion page, or a note to go back to NearSide.
        held = incoming.response;
        returned.complete(uri.queryParameters['code']);
      });
      final headers = deepSeekClientHeaders(language, clock().timeZoneOffset);
      final init = parseDeepSeekEnvelope(
        await request(
          Uri.parse('$deepSeekPlatformOrigin/auth-api/v0/dsh/auth_init'),
          json: {
            'code_challenge': pkceChallenge(verifier),
            'code_challenge_method': 'S256',
            'state': state,
            'redirect_uri': redirect,
            'locale': headers['x-client-locale'],
            'login_source': 'web',
          },
          headers: headers,
        ),
      );
      if (init is! Map) {
        throw const AgentFailure('deepseek_account_unavailable');
      }
      final page = deepSeekPage(init['authorize_url'], '/dsh/authorize');
      _ensureCurrent(attempt);
      opened = await _watchBrowser(page);
      final String code;
      try {
        code = await _orAbandoned(returned.future).timeout(timeout);
      } on TimeoutException {
        throw const AgentFailure('deepseek_account_sign_in_timeout');
      }
      _ensureCurrent(attempt);
      final exchanged = parseDeepSeekEnvelope(
        await request(
          Uri.parse('$deepSeekPlatformOrigin/auth-api/v0/dsh/auth_exchange'),
          json: {
            'code': code,
            'code_verifier': verifier,
            'redirect_uri': redirect,
            'device_id': await _deviceId(),
            'device_model': '${Platform.operatingSystem}-nova',
            'os_version': Platform.operatingSystemVersion,
          },
          headers: headers,
        ),
      );
      final token = exchanged is Map ? exchanged['token'] : null;
      if (!_isToken(token)) {
        throw const AgentFailure('deepseek_account_unavailable');
      }
      try {
        completion = deepSeekPage(
          (exchanged as Map)['authorized_url'],
          '/dsh/authorized',
        );
      } on AgentFailure {
        completion = null;
      }
      _ensureCurrent(attempt);
      onCommit?.call();
      await settings.save(
        endpoint: deepSeekAccountPreset.endpoint,
        model: deepSeekAccountPreset.recommendedModels.first,
        key: token as String,
        auth: CredentialAuth.deepSeekAccount,
      );
    } finally {
      opened?.stop();
      final response = held;
      if (response != null) {
        try {
          // No keep-alive: the force-close below then never meets a live
          // connection with a request still unread on it.
          response.persistentConnection = false;
          if (completion != null) {
            response.statusCode = HttpStatus.found;
            response.headers.set('Location', completion.toString());
          } else {
            response.headers.contentType = ContentType.html;
            response.write(
              '<!doctype html><meta name="viewport" content="width=device-width"><p>Return to NearSide.</p>',
            );
          }
          response.headers.set('Cache-Control', 'no-store');
          await response.close();
        } catch (_) {}
      }
      for (final server in servers) {
        await server.close(force: true);
      }
      try {
        await closeBrowser();
      } catch (_) {}
    }
  });

  // ── Keeping a token fresh, signing out ──

  /// The key to send for [credential] now: a Kimi Code sign-in's access token
  /// is renewed when half its life is gone; any other key is returned as is.
  /// [canWrite] is false for the headless engine, which may use a token still
  /// valid but never renews (it cannot store the result).
  Future<String> freshKey(
    ProviderCredential credential, {
    bool canWrite = true,
  }) async {
    if (credential.auth != CredentialAuth.kimiAccount) return credential.key;
    final saved = await _readToken(credential.id, credential.key);
    if (saved == null) {
      // The record renews another key: a call alongside may have renewed it
      // already. The key stored now decides, not this older copy.
      if (await _readToken(credential.id) != null) {
        final current = await settings.credentials.resolve(
          credential.endpoint,
          credentialId: credential.id,
        );
        if (current != null &&
            current.id == credential.id &&
            current.key != credential.key) {
          return freshKey(current, canWrite: canWrite);
        }
      }
      return credential.key;
    }
    final now = clock();
    if (!saved.needsRefresh(now)) return credential.key;
    if (!canWrite) {
      if (now.isBefore(saved.expiresAt)) return credential.key;
      throw const AgentFailure('kimi_code_foreground_refresh_required');
    }
    // A block body: whenComplete would otherwise wait on the removed future,
    // which is this one.
    return _refreshing[credential.id] ??= _refresh(credential, saved)
        .whenComplete(() {
          _refreshing.remove(credential.id);
        });
  }

  Future<String> _refresh(
    ProviderCredential credential,
    AccountToken saved,
  ) async {
    _deviceIdCache ??= await _deviceId();
    final AccountResponse answer;
    try {
      answer = await request(
        Uri.parse('$kimiAuthOrigin/api/oauth/token'),
        form: {
          'client_id': kimiClientId,
          'grant_type': 'refresh_token',
          'refresh_token': saved.refresh,
        },
        headers: _kimiHeaders,
      );
    } on AgentFailure {
      // Offline: a token not yet expired still works.
      if (clock().isBefore(saved.expiresAt)) return credential.key;
      rethrow;
    }
    if (answer.status == 401 || answer.status == 403) {
      await _deleteToken(credential.id);
      throw const AgentFailure('kimi_code_sign_in_expired');
    }
    if (answer.status != 200) {
      if (clock().isBefore(saved.expiresAt)) return credential.key;
      throw const AgentFailure('kimi_code_unavailable');
    }
    final token = parseKimiToken(answer.body, clock());
    await settings.credentials.save(
      id: credential.id,
      endpoint: credential.endpoint,
      key: token.access,
      protocol: credential.protocol,
      auth: credential.auth,
    );
    await _writeToken(credential.id, token);
    // The native engines read the key from the projection, not the store.
    // Not awaited: this renewal may itself run inside a projection (reading
    // the key to project it), which waiting on another would deadlock.
    unawaited(
      settings.refreshApiKeyProjection(credential.id).catchError((Object _) {}),
    );
    return token.access;
  }

  /// Signs out of the [auth] account at [endpoint] on this device; a key
  /// pasted for the same address stays. A conversation that used the account
  /// goes back to the trial model.
  Future<void> signOut(String endpoint, CredentialAuth auth) async {
    cancelSignIn();
    final saved = await settings.credentials.resolve(endpoint, auth: auth);
    if (saved == null) return;
    await settings.clearApiRecordFor(endpoint, credentialId: saved.id);
    if (auth == CredentialAuth.deepSeekAccount) {
      // Best effort: the session ends on this device either way.
      try {
        await request(
          Uri.parse('$deepSeekPlatformOrigin/auth-api/v0/users/logout'),
          json: const {},
          headers: {
            ...deepSeekClientHeaders(language, clock().timeZoneOffset),
            auth.header!: saved.key,
          },
        ).timeout(const Duration(seconds: 10));
      } catch (_) {}
    }
    await _deleteToken(saved.id);
    await settings.credentials.delete(saved.id);
    await settings.refreshApiKeyProjection(saved.id);
  }

  /// The models Kimi Code offers the signed-in account, in its order.
  Future<List<String>> kimiModels() async {
    final saved = await settings.credentials.resolve(
      kimiCodeEndpoint,
      auth: CredentialAuth.kimiAccount,
    );
    if (saved == null) throw const AgentFailure('provider_credential_missing');
    final answer = await request(
      Uri.parse('$kimiCodeEndpoint/models'),
      headers: {'Authorization': 'Bearer ${await freshKey(saved)}'},
    );
    final data = answer.body is Map ? (answer.body as Map)['data'] : null;
    if (answer.status != 200 || data is! List) {
      throw const AgentFailure('kimi_code_unavailable');
    }
    return [
      for (final entry in data)
        if (entry is Map &&
            entry['id'] is String &&
            (entry['id'] as String).isNotEmpty)
          entry['id'] as String,
    ];
  }

  /// Whether an [auth] account is signed in at [endpoint].
  Future<bool> signedIn(String endpoint, CredentialAuth auth) async =>
      await settings.credentials.resolve(endpoint, auth: auth) != null;

  AccountResponse _ok(AccountResponse response, String prefix) {
    if (response.status != 200) {
      throw AgentFailure('${prefix}_unavailable');
    }
    return response;
  }

  /// Entries written before [_iosStorage] keep the class they were stored
  /// with (a read finds them across classes), so the app writes them over
  /// once in the new class. Never deleted first: an interrupted rewrite
  /// leaves the old entry, tried again on the next launch. Callers alongside
  /// wait for the same rewrite.
  static Future<void>? _reclassing;
  static const reclassedKey = 'nova.subscription-keychain-class.v1';
  Future<void> _reclass() {
    if (settings.headless) return Future.value();
    return _reclassing ??= () async {
      try {
        if (await _storage.read(key: reclassedKey, iOptions: _iosStorage) ==
            '1') {
          return;
        }
        for (final key in [deviceKey, tokensKey]) {
          final value = await _storage.read(key: key, iOptions: _iosStorage);
          if (value != null) {
            await _storage.write(key: key, value: value, iOptions: _iosStorage);
          }
        }
        await _storage.write(
          key: reclassedKey,
          value: '1',
          iOptions: _iosStorage,
        );
      } catch (_) {
        // Left as it was and tried on the next launch, never again in this
        // one: a retry could write back a token map renewed meanwhile.
      }
    }();
  }

  Future<String> _deviceId() async {
    await _reclass();
    final saved = await _storage.read(key: deviceKey, iOptions: _iosStorage);
    if (saved != null && saved.isNotEmpty) return saved;
    final id = _random(16);
    if (!settings.headless) {
      await _storage.write(key: deviceKey, value: id, iOptions: _iosStorage);
    }
    return id;
  }

  Future<Map<String, dynamic>> _tokens() async {
    await _reclass();
    final raw = await _storage.read(key: tokensKey, iOptions: _iosStorage);
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, dynamic>();
    } catch (_) {
      return {};
    }
  }

  /// The sign-in behind [key] (any key when null), or null. One that renews
  /// another key (a plain key pasted over the sign-in, or a key already
  /// renewed by a call running alongside) is left alone: renewing it would
  /// replace [key]. A record without `for_key` names no key and renews none.
  Future<AccountToken?> _readToken(String credentialId, [String? key]) async {
    final entry = (await _tokens())[credentialId];
    if (entry is! Map) return null;
    if (key != null && entry['for_key'] != _keyHash(key)) return null;
    final refresh = entry['refresh_token'], at = entry['expires_at'];
    final lifetime = entry['lifetime'];
    if (refresh is! String || at is! int || lifetime is! int) return null;
    return AccountToken(
      access: '',
      refresh: refresh,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(at),
      lifetime: Duration(seconds: lifetime),
    );
  }

  Future<void> _writeToken(String credentialId, AccountToken token) async {
    final all = await _tokens();
    all[credentialId] = token.toJson();
    await _storage.write(
      key: tokensKey,
      value: jsonEncode(all),
      iOptions: _iosStorage,
    );
  }

  Future<void> _deleteToken(String credentialId) async {
    final all = await _tokens();
    if (all.remove(credentialId) == null) return;
    await _storage.write(
      key: tokensKey,
      value: jsonEncode(all),
      iOptions: _iosStorage,
    );
  }

  /// Opens [page] and, with [leavingAbandons], treats closing it (iOS) or
  /// coming back to NearSide without finishing (Android) as abandoning the
  /// sign-in.
  Future<BrowserReturn?> _watchBrowser(
    Uri page, {
    bool leavingAbandons = true,
  }) async {
    BrowserReturn? backedOut;
    if (leavingAbandons && !Platform.isIOS) {
      backedOut = BrowserReturn.watch(cancelSignIn);
    }
    final opened = await openBrowser(page);
    if (!opened) {
      backedOut?.stop();
      throw const AgentFailure('account_browser_unavailable');
    }
    if (leavingAbandons && Platform.isIOS) {
      _browserChannel.setMethodCallHandler((call) async {
        if (call.method == 'closed') cancelSignIn();
      });
    }
    return backedOut;
  }

  static Future<bool> _openBrowser(Uri uri) async {
    if (Platform.isIOS) {
      return await _browserChannel.invokeMethod<bool>('open', {
            'url': uri.toString(),
          }) ??
          false;
    }
    return launchUrl(uri, mode: LaunchMode.inAppBrowserView);
  }

  static Future<void> _closeBrowser() async {
    if (Platform.isIOS) {
      _browserChannel.setMethodCallHandler(null);
      await _browserChannel.invokeMethod<void>('close');
    }
  }

  static Future<AccountResponse> _request(
    Uri uri, {
    Map<String, String>? form,
    Map<String, Object?>? json,
    Map<String, String> headers = const {},
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      return await (() async {
        final post = form != null || json != null;
        final request = await client.openUrl(post ? 'POST' : 'GET', uri);
        request.followRedirects = false;
        request.headers.set('Accept', 'application/json');
        request.headers.set('User-Agent', 'NovaPersonalAgent/$_appVersion');
        headers.forEach(request.headers.set);
        if (form != null) {
          request.headers.contentType = ContentType(
            'application',
            'x-www-form-urlencoded',
            charset: 'utf-8',
          );
          request.write(Uri(queryParameters: form).query);
        } else if (json != null) {
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(json));
        }
        final response = await request.close();
        var size = 0;
        final text = await utf8.decoder
            .bind(
              response.map((chunk) {
                size += chunk.length;
                if (size > 1024 * 1024) {
                  throw const AgentFailure('account_response_too_large');
                }
                return chunk;
              }),
            )
            .join();
        Object? body;
        try {
          body = jsonDecode(text);
        } catch (_) {}
        return (status: response.statusCode, body: body);
      })().timeout(const Duration(seconds: 30));
    } on AgentFailure {
      rethrow;
    } catch (_) {
      throw const AgentFailure('account_network_unavailable');
    } finally {
      client.close(force: true);
    }
  }
}
