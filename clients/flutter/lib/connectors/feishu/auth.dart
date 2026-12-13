import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../../personal/local_life.dart';
import '../../personal/life_reducer.dart';
import 'api.dart';

part 'app_registration.dart';

const feishuReadScopes = [
  'offline_access',
  'im:chat:read',
  'im:message:readonly',
  'im:message.group_msg:get_as_user',
  'im:message.p2p_msg:get_as_user',
];

class FeishuAuthorizationSession {
  FeishuAuthorizationSession(
    this.verificationUri,
    this.userCode,
    this.expiresAt,
  );
  final Uri verificationUri;
  final String userCode;
  final DateTime expiresAt;
}

/// One token family per Space: the phone signs in, and the Space's
/// `credentials` log carries the family to the computer that pulls
/// (space-source-sync §2). Refresh tokens are single use, so in a shared
/// Space a refresh first asks [refreshGate].
class FeishuAuth extends ChangeNotifier {
  FeishuAuth(
    this.persistence,
    this.api, {
    DateTime Function()? now,
    this.refreshGate,
  }) : now = now ?? DateTime.now;
  final LifePersistence persistence;
  final FeishuApi api;
  final DateTime Function() now;

  /// 17 §4: `refresh` (this device refreshes) or `updated` (another device
  /// did, and its tokens are already stored here). A throw skips this
  /// refresh. Set while the Space's logs are attached.
  Future<String> Function()? refreshGate;

  /// Called after this device refreshed while [refreshGate] is set, so the
  /// new tokens reach the other devices soon.
  void Function()? afterRefresh;
  Map<String, dynamic> _data = {'version': 1, 'generation': 0};
  int _generation = 0;
  Future<void> _writes = Future.value();
  Future<String>? _refresh;
  bool _disposed = false, _polling = false;
  Map<String, dynamic>? _pending;
  Map<String, dynamic>? _registration;
  bool get configured => _data['app'] is Map;
  bool get authorized {
    final credential = _data['credential'];
    if (_data['generation'] != _generation ||
        credential is! Map ||
        _data['identity'] is! Map) {
      return false;
    }
    final at = now().millisecondsSinceEpoch;
    final accessExpiry = credential['expires_at'],
        refreshExpiry = credential['refresh_expires_at'];
    return accessExpiry is int && accessExpiry > at ||
        refreshExpiry is int && refreshExpiry > at;
  }

  // Account binding survives token renewal; request epochs fence old responses.
  int get generation =>
      (_data['binding_generation'] ?? _data['generation']) as int;
  int get authorizationEpoch => _generation;
  String get brand => _data['app']['brand'] as String;
  String? get appId => configured ? _data['app']['app_id'] as String : null;
  Map<String, dynamic>? get identity =>
      _data['identity'] is Map ? copyJson(_data['identity']) : null;
  String? get identityKey => configured && identity != null
      ? '$brand:$appId:${identity!['tenant_key'] ?? ''}:${identity!['open_id']}'
      : null;
  bool get revocationPending => _data['revocation'] != null;
  void _check(int generation) {
    if (_disposed || generation != _generation) {
      throw const FeishuFailure('authorization_changed');
    }
  }

  /// Reads the store once; a failed read may be tried again.
  Future<void> open() {
    final opened = _opened ??= _open();
    opened.catchError((Object _) {
      if (identical(_opened, opened)) _opened = null;
    });
    return opened;
  }

  Future<void>? _opened;

  Future<void> _open() async {
    final raw = await persistence.read();
    if (raw != null) {
      final parsed = jsonDecode(raw) as Map<String, dynamic>;
      if (parsed['version'] != 1 ||
          parsed['generation'] is! int ||
          parsed['binding_generation'] != null &&
              (parsed['binding_generation'] is! int ||
                  parsed['binding_generation'] < 0)) {
        throw const FeishuFailure('invalid_credential_store');
      }
      _data = parsed;
      _generation = parsed['generation'] as int;
      if (_data['refreshing'] == true) {
        // A rotation may have used the token: a new login, here only.
        await _save(_signedOutHere(), _generation);
      }
    }
  }

  Future<void> _save(Map<String, dynamic> next, int generation) {
    final result = _writes.then((_) async {
      _check(generation);
      await persistence.write(jsonEncode(next));
      _check(generation);
      _data = next;
      notifyListeners();
    });
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> bindApp({
    required String brand,
    required String appId,
    required String secret,
  }) async {
    api.accounts(brand);
    if (!RegExp(r'^cli_[A-Za-z0-9_-]+$').hasMatch(appId) ||
        secret.isEmpty ||
        secret.length > 4096 ||
        appId.length > 200) {
      throw const FeishuFailure('invalid_app');
    }
    if (revocationPending) throw const FeishuFailure('revocation_pending');
    final generation = ++_generation;
    _pending = null;
    await _save({
      'version': 1,
      'generation': generation,
      'app': {'brand': brand, 'app_id': appId, 'secret': secret},
    }, generation);
  }

  Future<FeishuAuthorizationSession> beginAuthorization() async {
    if (!configured || revocationPending) {
      throw const FeishuFailure('app_required');
    }
    final bindingGeneration = this.generation;
    final knownIdentity = identity;
    final generation = ++_generation;
    _pending = null;
    final app = Map<String, dynamic>.from(_data['app'] as Map);
    // The Space's token family stays held until the new login replaces it:
    // starting (or abandoning) a sign-in here must not send a removal that
    // signs the computer out too.
    final held = syncedValue;
    await _save({
      'version': 1,
      'generation': generation,
      'app': app,
      'binding_generation': bindingGeneration,
      'identity': ?knownIdentity,
      'held': ?held,
    }, generation);
    final result = await api.oauth(
      app['brand'],
      '/oauth/v1/device_authorization',
      {'client_id': app['app_id'], 'scope': feishuReadScopes.join(' ')},
      basic: base64Encode(utf8.encode('${app['app_id']}:${app['secret']}')),
    );
    _check(generation);
    final data = result.data;
    if (result.status != 200 || data['error'] != null) {
      throw const FeishuFailure('authorization_unavailable');
    }
    final code = data['device_code'],
        user = data['user_code'],
        expiry = data['expires_in'],
        interval = data['interval'];
    final uri = api.verificationUri(
      app['brand'],
      (data['verification_uri_complete'] ?? data['verification_uri'])
              as String? ??
          '',
    );
    if (code is! String ||
        code.isEmpty ||
        user is! String ||
        expiry is! int ||
        expiry <= 0 ||
        interval is! int ||
        interval <= 0) {
      throw const FeishuFailure('invalid_authorization_response');
    }
    final expires = now().add(Duration(seconds: expiry));
    _pending = {
      'device_code': code,
      'generation': generation,
      'expires': expires,
      'interval': interval,
      'next': now().add(Duration(seconds: interval)),
    };
    return FeishuAuthorizationSession(uri, user, expires);
  }

  Future<bool> pollAuthorization() async {
    final pending = _pending;
    if (pending == null) throw const FeishuFailure('authorization_required');
    final generation = pending['generation'] as int;
    _check(generation);
    if (!now().isBefore(pending['expires'] as DateTime)) {
      _pending = null;
      throw const FeishuFailure('authorization_expired');
    }
    if (_polling || now().isBefore(pending['next'] as DateTime)) return false;
    _polling = true;
    try {
      final app = Map<String, dynamic>.from(_data['app'] as Map);
      pending['next'] = now().add(
        Duration(seconds: pending['interval'] as int),
      );
      final result = await api.oauth(app['brand'], '/oauth/v3/token', {
        'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
        'device_code': pending['device_code'],
        'client_id': app['app_id'],
        'client_secret': app['secret'],
      });
      _check(generation);
      if (result.data['error'] == 'authorization_pending') return false;
      if (result.data['error'] == 'slow_down') {
        pending['interval'] = (pending['interval'] as int) + 5;
        pending['next'] = now().add(
          Duration(seconds: pending['interval'] as int),
        );
        return false;
      }
      if (result.status != 200 || result.data['error'] != null) {
        _pending = null;
        throw const FeishuFailure('authorization_denied_or_expired');
      }
      final credential = _credential(result.data);
      final identity = await api.get(
        app['brand'],
        '/open-apis/authen/v1/user_info',
        credential['access_token'],
      );
      _check(generation);
      if (identity['open_id'] is! String ||
          (identity['open_id'] as String).isEmpty) {
        throw const FeishuFailure('identity_missing');
      }
      final sameAccount =
          this.identity?['open_id'] == identity['open_id'] &&
          this.identity?['tenant_key'] == identity['tenant_key'];
      await _save({
        ..._data,
        'binding_generation': this.generation + (sameAccount ? 0 : 1),
        'credential': credential,
        'held': null,
        'auth_issue': null,
        'identity': {
          'open_id': identity['open_id'],
          'tenant_key': identity['tenant_key'],
          'name': identity['name'] ?? '',
        },
      }, generation);
      _pending = null;
      return true;
    } finally {
      _polling = false;
    }
  }

  Map<String, dynamic> _credential(Map<String, dynamic> data) {
    final scopes = (data['scope'] as String? ?? '')
        .split(RegExp(r'\s+'))
        .toSet();
    if (!feishuReadScopes.every(scopes.contains)) {
      throw const FeishuFailure('missing_scopes');
    }
    if (data['token_type'] != null &&
        data['token_type'].toString().toLowerCase() != 'bearer') {
      throw const FeishuFailure('unsupported_token_binding');
    }
    for (final key in ['access_token', 'refresh_token']) {
      if (data[key] is! String || (data[key] as String).isEmpty) {
        throw const FeishuFailure('invalid_token_response');
      }
    }
    for (final key in ['expires_in', 'refresh_token_expires_in']) {
      if (data[key] is! int || data[key] <= 0) {
        throw const FeishuFailure('invalid_token_expiry');
      }
    }
    return {
      'access_token': data['access_token'],
      'refresh_token': data['refresh_token'],
      'scope': scopes.toList(),
      'expires_at': now()
          .add(Duration(seconds: data['expires_in'] as int))
          .millisecondsSinceEpoch,
      'refresh_expires_at': now()
          .add(Duration(seconds: data['refresh_token_expires_in'] as int))
          .millisecondsSinceEpoch,
    };
  }

  Future<String> accessToken() async {
    if (!authorized) {
      throw FeishuFailure(
        identity == null
            ? 'authorization_required'
            : 'reauthorization_required',
      );
    }
    final credential = _data['credential'] as Map;
    if ((credential['expires_at'] as int) >
        now().millisecondsSinceEpoch + 60000) {
      return credential['access_token'] as String;
    }
    if (_refresh != null) return _refresh!;
    final future = _refreshCredential();
    _refresh = future;
    try {
      return await future;
    } finally {
      if (identical(_refresh, future)) _refresh = null;
    }
  }

  Future<String> _refreshCredential() async {
    final gate = refreshGate;
    if (gate != null) {
      final String decision;
      try {
        decision = await gate();
      } catch (_) {
        // Nobody may refresh now: the token stays for a later try.
        throw const FeishuFailure('refresh_unavailable');
      }
      _check(_generation);
      if (decision == 'updated') {
        // Another device refreshed; its tokens arrived through the log.
        final credential = _data['credential'];
        if (authorized &&
            credential is Map &&
            (credential['expires_at'] as int) >
                now().millisecondsSinceEpoch + 60000) {
          return credential['access_token'] as String;
        }
        throw const FeishuFailure('refresh_unavailable');
      }
    }
    final generation = _generation,
        app = copyJson(_data['app']),
        credential = copyJson(_data['credential']);
    if ((credential['refresh_expires_at'] as int) <=
        now().millisecondsSinceEpoch) {
      await _save(_signedOutHere(), generation);
      throw const FeishuFailure('reauthorization_required');
    }
    await _save({..._data, 'refreshing': true}, generation);
    FeishuResponse response;
    try {
      response = await api.oauth(app['brand'], '/oauth/v3/token', {
        'grant_type': 'refresh_token',
        'refresh_token': credential['refresh_token'],
        'client_id': app['app_id'],
        'client_secret': app['secret'],
      });
    } catch (_) {
      // Offline or timed out: the token stays, the next use tries again.
      await _keepForRetry(generation);
      throw const FeishuFailure('network_or_response_error');
    }
    _check(generation);
    if (response.status != 200 || response.data['error'] != null) {
      if (!refreshRejected(response)) {
        await _keepForRetry(generation);
        throw const FeishuFailure('network_or_response_error');
      }
      await _save(_signedOutHere(), generation);
      throw const FeishuFailure('reauthorization_required');
    }
    final Map<String, dynamic> next;
    try {
      next = _credential(response.data);
    } on FeishuFailure {
      // The old token is spent and the new one unusable here.
      await _save(_signedOutHere(), generation);
      throw const FeishuFailure('reauthorization_required');
    }
    await _save({
      ..._data,
      'credential': next,
      'refreshing': false,
      'held': null,
      'auth_issue': null,
    }, generation);
    if (gate != null) afterRefresh?.call();
    return next['access_token'] as String;
  }

  static final _rejection = RegExp(
    r'invalid[ _-]?grant|invalid[ _-]?(?:refresh[ _-]?|access[ _-]?)?token|'
    r'token[ _-]?(?:is[ _-]?)?(?:expired|invalid|revoked|not[ _-]?found)|'
    r'revoked|unauthorized',
    caseSensitive: false,
  );

  /// Whether Feishu refused the refresh token itself (invalid, expired,
  /// used, revoked), as the computer judges it (FEISHU_CREDENTIAL_REJECTION);
  /// anything else (5xx, 408, 429, a malformed reply) is passing.
  @visibleForTesting
  static bool refreshRejected(FeishuResponse response) {
    final status = response.status;
    if (status >= 500 || status == 408 || status == 429) return false;
    if (status == 401 || status == 403) return true;
    final data = response.data;
    return _rejection.hasMatch(
      '${data['error'] ?? ''} ${data['error_description'] ?? ''} '
      '${data['msg'] ?? ''}',
    );
  }

  /// Why the sign-in does not work now: `transient` (the last refresh did
  /// not get through; it is tried again) or `expired` (Feishu refused it:
  /// sign in again). Null when it works.
  String? get authIssue => _data['auth_issue'] as String?;

  Future<void> _keepForRetry(int generation) async {
    if (generation != _generation) return;
    await _save({
      ..._data,
      'refreshing': false,
      'auth_issue': 'transient',
    }, generation);
  }

  /// This device's token is gone, here only: the Space's family is held as
  /// it was, so no removal goes out and no other device is signed out by
  /// this one's failure (the computer does the same). A newer family from
  /// the Space, or a new login, replaces it.
  Map<String, dynamic> _signedOutHere() => {
    ..._data,
    'held': syncedValue,
    'credential': null,
    'refreshing': false,
    'auth_issue': 'expired',
  };

  Future<void> disconnect({bool revoke = false}) async {
    final previous = copyJson(_data), generation = ++_generation;
    _pending = null;
    // A sign-in begun and abandoned holds the family it replaced: that is
    // the token to revoke.
    final token =
        previous['credential']?['refresh_token'] ??
        previous['held']?['refresh_token'];
    await _save({
      'version': 1,
      'generation': generation,
      'app': previous['app'],
      if (revoke && token != null)
        'revocation': {'app': previous['app'], 'token': token},
      if (previous['revocation'] != null) 'revocation': previous['revocation'],
    }, generation);
    if (revoke && revocationPending) await retryRevocation();
  }

  // ---- space-source-sync §2.2: the Space's `connector.feishu` ----

  /// This device's token family as the `credentials` log carries it; null
  /// once signed out on purpose (or never signed in). A family this device
  /// lost by its own failure stays, so it never signs the others out.
  Map<String, dynamic>? get syncedValue {
    final credential = _data['credential'], identity = _data['identity'];
    // Mid-refresh, or past its expiry, it is still the last stored family:
    // absent, it would go out as a removal and sign the others out too.
    if (!configured || credential is! Map || identity is! Map) {
      // Signed out here by its own failure: still the Space's family.
      final held = _data['held'];
      return held is Map ? copyJson(Map<String, dynamic>.from(held)) : null;
    }
    final app = _data['app'] as Map;
    return {
      'brand': app['brand'],
      'app_id': app['app_id'],
      'app_secret': app['secret'],
      'open_id': identity['open_id'],
      if (identity['tenant_key'] is String)
        'tenant_key': identity['tenant_key'],
      if (identity['name'] is String && (identity['name'] as String).isNotEmpty)
        'name': identity['name'],
      'access_token': credential['access_token'],
      'expires_at': credential['expires_at'],
      'refresh_token': credential['refresh_token'],
      'refresh_expires_at': credential['refresh_expires_at'],
      // Only the scopes this connector reads with: a token answer names every
      // scope the app was ever granted, which can push the family past the
      // credentials log's 16 KiB value limit and keep it from the computer.
      'scopes': [
        for (final scope in feishuReadScopes)
          if ((credential['scope'] as List? ?? const []).contains(scope)) scope,
      ],
    };
  }

  /// Takes the token family another device stored in the Space, in one
  /// write. The same account keeps its generation, so the collected chats
  /// and the profile stay; another account starts a new one.
  Future<void> adoptSynced(Map<String, dynamic> value) async {
    await open();
    final brand = value['brand'] as String, appId = value['app_id'] as String;
    api.accounts(brand);
    final identity = {
      'open_id': value['open_id'],
      'tenant_key': value['tenant_key'],
      'name': value['name'] ?? '',
    };
    final app = {
      'brand': brand,
      'app_id': appId,
      'secret': value['app_secret'],
    };
    final credential = {
      'access_token': value['access_token'],
      'refresh_token': value['refresh_token'],
      'scope': [...(value['scopes'] as List).cast<String>()],
      'expires_at': value['expires_at'],
      'refresh_expires_at': value['refresh_expires_at'],
    };
    final key =
        '$brand:$appId:${identity['tenant_key'] ?? ''}:${identity['open_id']}';
    if (key == identityKey) {
      final current = _data['credential'];
      if (current is Map &&
          current['refresh_token'] == credential['refresh_token'] &&
          current['access_token'] == credential['access_token'] &&
          _data['app']['secret'] == app['secret']) {
        return;
      }
      await _save({
        ..._data,
        'app': app,
        'identity': identity,
        'credential': credential,
        'refreshing': false,
        'held': null,
        'auth_issue': null,
      }, _generation);
      return;
    }
    final binding = generation + 1;
    final epoch = ++_generation;
    _pending = null;
    await _save({
      'version': 1,
      'generation': epoch,
      'app': app,
      'binding_generation': binding,
      'identity': identity,
      'credential': credential,
      if (_data['revocation'] != null) 'revocation': _data['revocation'],
    }, epoch);
  }

  /// The Space removed its token family: this device signs out without
  /// revoking, since the family is the other devices' too.
  Future<void> forgetSynced() async {
    await open();
    if (_data['credential'] != null ||
        _data['identity'] != null ||
        _data['held'] != null) {
      await disconnect();
    }
  }

  Future<void> forgetApp() async {
    if (revocationPending) throw const FeishuFailure('revocation_pending');
    final generation = ++_generation;
    _pending = null;
    await _save({'version': 1, 'generation': generation}, generation);
  }

  Future<void> retryRevocation() async {
    final pending = _data['revocation'];
    if (pending == null) return;
    final generation = _generation, app = pending['app'] as Map;
    final response = await api.oauth(app['brand'], '/oauth/v1/revoke', {
      'client_id': app['app_id'],
      'client_secret': app['secret'],
      'token': pending['token'],
      'token_type_hint': 'refresh_token',
    });
    _check(generation);
    if (response.status != 200 ||
        response.data['error'] != null ||
        (response.data['code'] != null && response.data['code'] != 0)) {
      throw const FeishuFailure('revocation_pending');
    }
    await _save({..._data, 'revocation': null}, generation);
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _pending = null;
    super.dispose();
  }
}
