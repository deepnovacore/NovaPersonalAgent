import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_presets.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';
import 'package:nova_mobile/agent_core/subscription_accounts.dart';
import 'package:nova_mobile/settings/model_settings_backend.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

/// Records what the native engines are handed.
class _Native implements LocalAgent {
  final saved = <Map<String, dynamic>>[];
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    if (method == 'saveModelSettings') saved.add(input);
  }
}

const _deepSeekV1 = 'https://api.deepseek.com/v1';

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
  });

  group('the way a key is sent is recorded, never read from the address', () {
    test('an sk- key at api.deepseek.com/v1 is sent as Bearer', () async {
      final native = _Native();
      final settings = ModelSettings(native: native);
      await settings.save(
        endpoint: _deepSeekV1,
        model: 'deepseek-flash',
        key: 'sk-pasted',
      );
      final config = (await settings.read())!;
      expect(config.auth, CredentialAuth.bearer);
      expect(config.authHeaders, {'Authorization': 'Bearer sk-pasted'});
      expect(config.toJson().containsKey('auth_header'), isFalse);
      expect(native.saved.last['key'], 'sk-pasted');
      expect(native.saved.last.containsKey('auth_header'), isFalse);
    });

    test('a DeepSeek sign-in sends its token in the account header, and a '
        'key pasted for the same address stays a key of its own', () async {
      final native = _Native();
      final settings = ModelSettings(native: native);
      final accounts = SubscriptionAccounts(
        settings,
        request: (uri, {form, json, headers = const {}}) async =>
            (status: 200, body: null),
      );
      await settings.save(
        endpoint: _deepSeekV1,
        model: 'deepseek-flash',
        key: 'dsh-token',
        auth: CredentialAuth.deepSeekAccount,
      );
      var config = (await settings.read())!;
      expect(config.authHeaders, {'x-dsh-auth-token': 'dsh-token'});
      expect(native.saved.last['auth_header'], 'x-dsh-auth-token');

      // A key typed for the same address neither replaces the sign-in nor
      // inherits its header.
      await settings.save(
        endpoint: _deepSeekV1,
        model: 'deepseek-flash',
        key: 'sk-pasted',
      );
      config = (await settings.read())!;
      expect(config.authHeaders, {'Authorization': 'Bearer sk-pasted'});
      expect(native.saved.last.containsKey('auth_header'), isFalse);
      final stored = await settings.credentials.list();
      expect(stored.map((e) => (e.key, e.auth)), [
        ('dsh-token', CredentialAuth.deepSeekAccount),
        ('sk-pasted', CredentialAuth.bearer),
      ]);
      expect(stored.map((e) => e.endpoint).toSet(), {
        _deepSeekV1,
      }, reason: 'one address, two records');

      // Going back to the account picks its token again, not the key.
      await settings.save(
        endpoint: _deepSeekV1,
        model: 'deepseek-v4-pro',
        key: '',
        auth: CredentialAuth.deepSeekAccount,
      );
      config = (await settings.read())!;
      expect(config.authHeaders, {'x-dsh-auth-token': 'dsh-token'});

      // Signing out removes the account only.
      await accounts.signOut(_deepSeekV1, CredentialAuth.deepSeekAccount);
      expect(await settings.read(), isNull);
      expect((await settings.credentials.list()).map((e) => e.key), [
        'sk-pasted',
      ]);
    });

    test('a protocol change on an account edits that account only', () async {
      final credentials = ProviderCredentials();
      final account = await credentials.save(
        endpoint: _deepSeekV1,
        key: 'dsh-token',
        auth: CredentialAuth.deepSeekAccount,
      );
      final pasted = await credentials.save(
        endpoint: _deepSeekV1,
        key: 'sk-pasted',
      );
      expect(pasted.id, isNot(account.id));
      final edited = await credentials.save(
        id: account.id,
        endpoint: _deepSeekV1,
        key: '',
        protocol: ModelProtocol.responses,
      );
      expect(edited.id, account.id);
      expect(edited.auth, CredentialAuth.deepSeekAccount);
      expect(edited.key, 'dsh-token');
      final untouched = (await credentials.get(pasted.id))!;
      expect(untouched.protocol, isNull);
      expect(untouched.key, 'sk-pasted');
      // A new key named at the account is a pasted key of its own.
      final typed = await credentials.save(
        id: account.id,
        endpoint: _deepSeekV1,
        key: 'sk-new',
      );
      expect(typed.id, pasted.id);
      expect((await credentials.get(account.id))!.key, 'dsh-token');
    });

    test('the kind survives a fresh read of storage', () async {
      final settings = ModelSettings(native: _Native());
      await settings.save(
        endpoint: _deepSeekV1,
        model: 'deepseek-flash',
        key: 'dsh-token',
        auth: CredentialAuth.deepSeekAccount,
      );
      final reread = ModelSettings(native: _Native());
      expect(
        (await reread.credentials.list()).single.auth,
        CredentialAuth.deepSeekAccount,
      );
      expect((await reread.read())!.authHeaders, {
        'x-dsh-auth-token': 'dsh-token',
      });
    });

    test('a record saved before kinds existed reads as a pasted key', () async {
      FlutterSecureStorage.setMockInitialValues({
        ProviderCredentials.storageKey: jsonEncode({
          'version': 1,
          'credentials': [
            {
              'id': 'old',
              'endpoint': _deepSeekV1,
              'label': 'DeepSeek',
              'key': 'dsh-or-sk',
            },
            {
              'id': 'odd',
              'endpoint': 'https://api.openai.com/v1',
              'label': 'OpenAI',
              'key': 'sk-odd',
              'auth': 'something-new',
            },
          ],
        }),
        ModelSettings.storageKey: jsonEncode({
          'endpoint': _deepSeekV1,
          'model': 'deepseek-flash',
          'protocol': 'chatCompletions',
          'credentialId': 'old',
        }),
      });
      final settings = ModelSettings(native: _Native());
      expect((await settings.credentials.list()).map((e) => e.auth), [
        CredentialAuth.bearer,
        CredentialAuth.bearer,
      ]);
      expect((await settings.read())!.authHeaders, {
        'Authorization': 'Bearer dsh-or-sk',
      });
    });

    test('no preset names an account route any more', () {
      expect(ModelPreset.forEndpoint(_deepSeekV1), isNull);
      expect(
        ModelPreset.forEndpoint('https://api.deepseek.com')?.id,
        'deepseek',
      );
      expect(ProviderCredentials.scopeForEndpoint(_deepSeekV1), _deepSeekV1);
    });
  });

  test('account records are named and offered models by their kind', () async {
    final settings = ModelSettings(native: _Native());
    await settings.save(
      endpoint: kimiCodeEndpoint,
      model: 'kimi-for-coding',
      key: 'kimi-token',
      auth: CredentialAuth.kimiAccount,
    );
    await settings.save(
      endpoint: _deepSeekV1,
      model: 'deepseek-flash',
      key: 'dsh-token',
      auth: CredentialAuth.deepSeekAccount,
    );
    final saved = await LocalModelSettingsBackend(settings).savedProviders();
    final deepSeek = saved.singleWhere((p) => p.endpoint == _deepSeekV1);
    final kimi = saved.singleWhere((p) => p.endpoint == kimiCodeEndpoint);
    expect(deepSeek.account, isTrue);
    expect(deepSeek.labelFor('zh'), 'DeepSeek 账号');
    expect(deepSeek.labelFor('en'), 'DeepSeek account');
    expect(deepSeek.preset?.recommendedModels, isNotEmpty);
    expect(kimi.labelFor('en'), 'Kimi Code membership');
    expect(kimi.preset?.recommendedModels, contains('kimi-for-coding'));
    expect(
      (await settings.credentials.list())
          .firstWhere((e) => e.auth == CredentialAuth.deepSeekAccount)
          .label,
      'DeepSeek 账号',
    );
    // The account names its preset; the address alone still names none.
    expect(ModelPreset.forEndpoint(_deepSeekV1), isNull);
    final view = await LocalModelSettingsBackend(settings).load();
    expect(
      view.providers
          .firstWhere((p) => p.endpoint == _deepSeekV1)
          .recommendedModels,
      deepSeekAccountPreset.recommendedModels,
    );
  });

  test('Undo never renews a Kimi token over the network', () async {
    final settings = ModelSettings(native: _Native());
    await settings.save(
      endpoint: kimiCodeEndpoint,
      model: 'kimi-for-coding',
      key: 'kimi-token',
      auth: CredentialAuth.kimiAccount,
    );
    final account = (await settings.credentials.resolve(
      kimiCodeEndpoint,
      auth: CredentialAuth.kimiAccount,
    ))!;
    final snapshot = (await settings.snapshotConversationSelection())!;
    await settings.clearConversationSelection();
    // An expired sign-in: renewing it would need the network.
    await settings.storage.write(
      key: SubscriptionAccounts.tokensKey,
      value: jsonEncode({
        account.id: {
          'for_key': sha256.convert(utf8.encode('kimi-token')).toString(),
          'refresh_token': 'r',
          'expires_at': DateTime.now()
              .subtract(const Duration(minutes: 1))
              .millisecondsSinceEpoch,
          'lifetime': 900,
        },
      }),
    );
    await settings.restoreConversationSelection(snapshot, onlyIfCleared: true);
    expect(
      (await settings.readConversationDraft())!['credentialId'],
      account.id,
    );
  });

  group('Kimi Code', () {
    test('the OAuth token goes as Bearer and is renewed; a pasted Kimi key '
        'beside it is neither renewed nor signed out', () async {
      // The settings read renews with the real clock, so the sign-in is now.
      final now = DateTime.now();
      var clock = now;
      final settings = ModelSettings(native: _Native());
      final accounts = SubscriptionAccounts(
        settings,
        clock: () => clock,
        sleep: (_) async {},
        openBrowser: (_) async => true,
        closeBrowser: () async {},
        request: (uri, {form, json, headers = const {}}) async {
          if (uri.path.endsWith('device_authorization')) {
            return (
              status: 200,
              body: {
                'user_code': 'A',
                'device_code': 'dev',
                'verification_uri_complete': 'https://www.kimi.com/d',
              },
            );
          }
          if (uri.path == '/api/oauth/token') {
            final renewing = form!['grant_type'] == 'refresh_token';
            return (
              status: 200,
              body: {
                'access_token': renewing ? 'access-2' : 'access-1',
                'refresh_token': renewing ? 'refresh-2' : 'refresh-1',
                'expires_in': 3600,
              },
            );
          }
          return (status: 404, body: null);
        },
      );
      // A key pasted earlier for the Kimi Code address.
      await settings.credentials.save(
        endpoint: kimiCodeEndpoint,
        key: 'sk-kimi',
      );
      await accounts.signInKimi();
      var config = (await settings.read())!;
      expect(config.auth, CredentialAuth.kimiAccount);
      expect(config.authHeaders, {'Authorization': 'Bearer access-1'});
      expect(config.toJson().containsKey('auth_header'), isFalse);

      final pasted = (await settings.credentials.resolve(kimiCodeEndpoint))!;
      expect(pasted.key, 'sk-kimi');
      expect(await accounts.freshKey(pasted), 'sk-kimi');

      clock = now.add(const Duration(minutes: 31));
      final account = (await settings.credentials.resolve(
        kimiCodeEndpoint,
        auth: CredentialAuth.kimiAccount,
      ))!;
      expect(await accounts.freshKey(account), 'access-2');
      config = (await settings.read())!;
      expect(config.authHeaders, {'Authorization': 'Bearer access-2'});
      expect(
        (await settings.credentials.resolve(kimiCodeEndpoint))!.key,
        'sk-kimi',
      );

      await accounts.signOut(kimiCodeEndpoint, CredentialAuth.kimiAccount);
      expect(await settings.read(), isNull);
      expect(
        await accounts.signedIn(kimiCodeEndpoint, CredentialAuth.kimiAccount),
        isFalse,
      );
      expect((await settings.credentials.list()).map((e) => e.key), [
        'sk-kimi',
      ]);
    });
  });

  test('an account alone is offered as the voice fast model', () async {
    await ProviderCredentials().save(
      endpoint: _deepSeekV1,
      key: 'dsh-token',
      auth: CredentialAuth.deepSeekAccount,
    );
    final suggested = await VoiceSettings(
      localInstalled: (_) async => false,
    ).suggestedFastLlm();
    expect(suggested?.$2.endpoint, _deepSeekV1);
    expect(suggested?.$2.model, deepSeekAccountPreset.recommendedModels.first);
  });

  test('the voice fast model sends its key as its credential says', () {
    const account = VoiceServiceConfiguration(
      endpoint: _deepSeekV1,
      model: 'deepseek-flash',
      key: 'dsh-token',
      auth: CredentialAuth.deepSeekAccount,
    );
    final voice = const VoiceConfiguration().copyWith(
      fastLlm: account,
      fastLlmProtocol: FastLlmProtocol.chatCompletions,
    );
    expect(voice.fastLlmConfiguration.authHeaders, {
      'x-dsh-auth-token': 'dsh-token',
    });
    // A key typed over it is a pasted key.
    expect(account.copyWith(key: 'sk-typed').auth, CredentialAuth.bearer);
    expect(account.copyWith(model: 'deepseek-v4-pro').auth, account.auth);
  });
}
