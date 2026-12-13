import 'dart:async';

import 'package:flutter/foundation.dart';

import '../agent_core/chatgpt_accounts.dart';
import '../agent_core/model_client.dart';
import '../agent_core/provider_credentials.dart';
import '../connectors/account_connector.dart';
import '../connectors/feishu/api.dart' show FeishuFailure;
import '../connectors/feishu/auth.dart';
import '../connectors/github/github_connector.dart';
import '../ledger/replay.dart' show Json;
import 'credentials_log.dart';

// 17 §2 on the phone: which keys and accounts the Space's `credentials` log
// carries, and where a value arriving from it is stored. Pasted model keys
// (any endpoint), the Space's ChatGPT accounts, the GitHub connector and the
// Feishu token family (space-source-sync §2).

final _token = RegExp(r'^[^\x00-\x20\x7f]{1,8192}$');
bool _isToken(Object? v) => v is String && _token.hasMatch(v);

/// A ChatGPT account as the log carries it, from the phone's record; null
/// when it holds no tokens.
Json? chatGptValue(Map account) {
  if (!_isToken(account['subject']) ||
      !_isToken(account['client_id']) ||
      !_isToken(account['access_token']) ||
      account['expires_at'] is! num) {
    return null;
  }
  return {
    'subject': account['subject'],
    if (account['email'] is String) 'email': account['email'],
    'clientId': account['client_id'],
    'accessToken': account['access_token'],
    if (_isToken(account['refresh_token']))
      'refreshToken': account['refresh_token'],
    if (_isToken(account['id_token'])) 'idToken': account['id_token'],
    'scopes': [
      for (final s in (account['scopes'] as List?) ?? const [])
        if (s is String) s,
    ],
    'expiresAt': (account['expires_at'] as num).toInt(),
  };
}

/// The phone's record for a ChatGPT account from the log; null when it does
/// not check out.
Map<String, dynamic>? chatGptRecord(String id, Object? value) {
  if (value is! Map ||
      !_isToken(value['subject']) ||
      chatGptId(value['subject'] as String) != id ||
      !_isToken(value['clientId']) ||
      !_isToken(value['accessToken']) ||
      value['expiresAt'] is! num ||
      value['scopes'] is! List) {
    return null;
  }
  return {
    'client_id': value['clientId'],
    'subject': value['subject'],
    if (value['email'] is String) 'email': value['email'],
    'issuer': 'https://auth.openai.com',
    'access_token': value['accessToken'],
    if (_isToken(value['refreshToken'])) 'refresh_token': value['refreshToken'],
    if (_isToken(value['idToken'])) 'id_token': value['idToken'],
    'scopes': [
      for (final s in value['scopes'] as List)
        if (s is String) s,
    ],
    'expires_at': (value['expiresAt'] as num).toInt(),
  };
}

final _feishuApp = RegExp(r'^cli_[A-Za-z0-9_-]{1,196}$');
// Feishu user tokens are long JWTs (about 8 KB each).
final _feishuToken = RegExp(r'^[^\x00-\x20\x7f]{1,16384}$');
bool _isFeishuToken(Object? v) => v is String && _feishuToken.hasMatch(v);
// Epoch milliseconds before 2100.
bool _isExpiry(Object? v) => v is int && v > 0 && v < 4102444800000;

/// The Feishu token family from the log; null when it does not check out.
Map<String, dynamic>? feishuValue(Object? value) {
  if (value is! Map ||
      (value['brand'] != 'feishu' && value['brand'] != 'lark') ||
      value['app_id'] is! String ||
      !_feishuApp.hasMatch(value['app_id'] as String) ||
      !_isToken(value['app_secret']) ||
      !_isToken(value['open_id']) ||
      (value['tenant_key'] != null && !_isToken(value['tenant_key'])) ||
      (value['name'] != null && value['name'] is! String) ||
      !_isFeishuToken(value['access_token']) ||
      !_isFeishuToken(value['refresh_token']) ||
      !_isExpiry(value['expires_at']) ||
      !_isExpiry(value['refresh_expires_at']) ||
      value['scopes'] is! List ||
      !(value['scopes'] as List).every((s) => s is String)) {
    return null;
  }
  return Map<String, dynamic>.from(value);
}

class PhoneCredentialBinding implements CredentialBinding {
  PhoneCredentialBinding({
    ProviderCredentials? keys,
    ChatGptAccounts? accounts,
    this.github,
    this.feishu,
  }) : keys = keys ?? ProviderCredentials(),
       accounts = accounts ?? ChatGptAccounts();
  final ProviderCredentials keys;
  final ChatGptAccounts accounts;
  final GitHubConnector? github;
  final FeishuAuth? feishu;

  @override
  Future<Map<String, LocalCredential>> read() async {
    final out = <String, LocalCredential>{};
    for (final c in await keys.list()) {
      if (c.auth != CredentialAuth.bearer) continue;
      out[apiKeyId(c.endpoint)] = (
        kind: 'api_key',
        value: {'endpoint': c.endpoint, 'key': c.key},
      );
    }
    for (final account in await accounts.syncRecords()) {
      final value = chatGptValue(account);
      if (value != null) {
        out[chatGptId(value['subject'] as String)] = (
          kind: 'chatgpt',
          value: value,
        );
      }
    }
    final github = this.github;
    if (github != null) {
      await github.open();
      final token = github.syncedToken;
      if (token != null) {
        out[connectorId('github')] = (
          kind: 'connector',
          value: {'token': token},
        );
      }
    }
    final feishu = this.feishu;
    if (feishu != null) {
      // Before the store is read the sign-in would look removed.
      await feishu.open();
      if (feishu.syncedValue case final value?) {
        out[connectorId('feishu')] = (kind: 'connector', value: value);
      }
    }
    return out;
  }

  @override
  Future<void> write(Map<String, LocalCredential?> values) async {
    final upsert = <Map<String, dynamic>>[];
    final remove = <String>[];
    List<Map<String, dynamic>>? held;
    for (final MapEntry(key: id, :value) in values.entries) {
      final kind = credentialKind(id);
      if (kind == 'api_key') {
        if (value == null) {
          for (final c in await keys.list()) {
            if (c.auth == CredentialAuth.bearer && apiKeyId(c.endpoint) == id) {
              await keys.delete(c.id);
            }
          }
          continue;
        }
        final endpoint = value.value['endpoint'], key = value.value['key'];
        if (endpoint is! String ||
            key is! String ||
            apiKeyId(endpoint) != id ||
            !ProviderCredentials.acceptsKey(key)) {
          continue;
        }
        try {
          if (ProviderCredentials.scopeForEndpoint(endpoint) != endpoint) {
            continue;
          }
          await keys.save(endpoint: endpoint, key: key);
        } on AgentFailure catch (e) {
          // A conflicting or unusable record stays as it is; not held here.
          debugPrint('credentials: key not stored (${e.code})');
        }
      } else if (kind == 'chatgpt') {
        if (value == null) {
          held ??= await accounts.syncRecords();
          for (final a in held) {
            if (chatGptId(a['subject'] as String) == id) {
              remove.add(a['subject'] as String);
            }
          }
          continue;
        }
        final record = chatGptRecord(id, value.value);
        if (record != null) upsert.add(record);
      } else if (id == connectorId('github') && github != null) {
        try {
          if (value == null) {
            await github!.open();
            if (github!.syncedToken != null) await github!.disconnect();
          } else if (_isToken(value.value['token'])) {
            await github!.adopt(value.value['token'] as String);
          }
        } on ConnectorFailure catch (e) {
          // Refused by GitHub: not held. Offline or rate limited goes up, so
          // the round fails and the value is applied again next round.
          if (!const [
            'unauthorized',
            'forbidden',
            'invalid_response',
          ].contains(e.code)) {
            rethrow;
          }
          debugPrint('credentials: GitHub token not stored (${e.code})');
        }
      } else if (id == connectorId('feishu') && feishu != null) {
        try {
          if (value == null) {
            await feishu!.forgetSynced();
          } else if (feishuValue(value.value) case final v?) {
            await feishu!.adoptSynced(v);
          }
        } on FeishuFailure catch (e) {
          // A value this phone cannot hold (an unknown brand) is not held.
          debugPrint('credentials: Feishu sign-in not stored (${e.code})');
        }
      }
    }
    if (upsert.isNotEmpty || remove.isNotEmpty) {
      await accounts.applySynced(upsert, remove);
    }
  }
}

/// Fires when a key, a ChatGPT account, the GitHub or the Feishu sign-in
/// changes here.
Stream<void> phoneCredentialChanges(
  GitHubConnector? github, [
  FeishuAuth? feishu,
]) {
  late final StreamController<void> controller;
  final subscriptions = <StreamSubscription<void>>[];
  void fire([Object? _]) => controller.add(null);
  void notify() => fire();
  controller = StreamController<void>.broadcast(
    onListen: () {
      subscriptions
        ..add(ProviderCredentials.changes.listen(fire))
        ..add(ChatGptAccounts.changes.stream.listen(fire));
      github?.addListener(notify);
      feishu?.addListener(notify);
    },
    onCancel: () {
      for (final s in subscriptions) {
        unawaited(s.cancel());
      }
      subscriptions.clear();
      github?.removeListener(notify);
      feishu?.removeListener(notify);
    },
  );
  return controller.stream;
}
