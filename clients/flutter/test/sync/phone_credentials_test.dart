import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/chatgpt_accounts.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/connectors/feishu/api.dart';
import 'package:nova_mobile/connectors/feishu/auth.dart';
import 'package:nova_mobile/connectors/github/github_connector.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/credentials_log.dart';
import 'package:nova_mobile/sync/phone_credentials.dart';

// 17 §2 and §4 on the phone: where synced values live, and the ChatGPT
// refresh asking first.

class _Memory implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
}

Map<String, dynamic> _account({
  String client = 'oaiapp_test',
  String access = 'old-access',
  int expiry = 1,
}) => {
  'client_id': client,
  'subject': 'subject',
  'email': 'account@example.test',
  'access_token': access,
  'refresh_token': 'rotating-refresh',
  'expires_at': expiry,
  'scopes': ['chatgpt.tokens.use.direct'],
  'model': 'model-slug',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({
      ChatGptAccounts.storageKey: jsonEncode({
        'active': 'oaiapp_test',
        'accounts': [_account()],
      }),
    });
    ChatGptAccounts.refreshGate = null;
    ChatGptAccounts.afterRefresh = null;
  });
  tearDown(() {
    ChatGptAccounts.refreshGate = null;
    ChatGptAccounts.afterRefresh = null;
  });

  test(
    'pasted keys, the account and the GitHub token in log form; values from the log land here',
    () async {
      final keys = ProviderCredentials();
      await keys.save(endpoint: 'https://api.deepseek.com', key: 'sk-d');
      final memory = _Memory()
        ..value = jsonEncode({'token': 'gho_1', 'login': 'octo'});
      final github = GitHubConnector(
        persistence: memory,
        http: (method, uri, {headers = const {}, json, form}) async =>
            (status: 200, body: {'login': 'octo2'}, headers: null),
      );
      final binding = PhoneCredentialBinding(keys: keys, github: github);
      final local = await binding.read();
      expect(local[apiKeyId('https://api.deepseek.com')]?.value, {
        'endpoint': 'https://api.deepseek.com',
        'key': 'sk-d',
      });
      expect(local[chatGptId('subject')]?.value['clientId'], 'oaiapp_test');
      expect(local[chatGptId('subject')]?.value['expiresAt'], 1);
      expect(local[connectorId('github')]?.value, {'token': 'gho_1'});

      final openai = apiKeyId('https://api.openai.com/v1');
      await binding.write({
        openai: (
          kind: 'api_key',
          value: {'endpoint': 'https://api.openai.com/v1', 'key': 'sk-o'},
        ),
        apiKeyId('https://api.deepseek.com'): null,
        // An id that does not match its endpoint is not stored.
        apiKeyId('https://api.stepfun.com/v1'): (
          kind: 'api_key',
          value: {'endpoint': 'https://api.openai.com/v1', 'key': 'x'},
        ),
        chatGptId('subject'): (
          kind: 'chatgpt',
          value: {
            'subject': 'subject',
            'clientId': 'from-desktop',
            'accessToken': 'desktop-access',
            'refreshToken': 'desktop-refresh',
            'scopes': ['chatgpt.tokens.use.direct'],
            'expiresAt': DateTime.now().millisecondsSinceEpoch + 3600000,
          },
        ),
        connectorId('github'): (kind: 'connector', value: {'token': 'gho_2'}),
      });
      final after = await binding.read();
      expect(after.keys.where((k) => k.startsWith('api_key.')), [openai]);
      expect(after[chatGptId('subject')]?.value['clientId'], 'from-desktop');
      // The same person stays one account, still the active one.
      final accounts = ChatGptAccounts();
      expect((await accounts.active())?['access_token'], 'desktop-access');
      expect((await accounts.active())?['model'], 'model-slug');
      expect(github.syncedToken, 'gho_2');
      expect(github.account, 'octo2');
      expect(github.state, AccountState.on);

      await binding.write({chatGptId('subject'): null});
      expect((await binding.read()).containsKey(chatGptId('subject')), isFalse);
      await expectLater(accounts.credentials(), throwsA(isA<AgentFailure>()));
    },
  );

  test(
    'the active account changing while the gate decides: decided again for the new one',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        ChatGptAccounts.storageKey: jsonEncode({
          'active': 'oaiapp_test',
          'accounts': [
            _account(),
            {..._account(client: 'oaiapp_b'), 'subject': 'subject-b'},
          ],
        }),
      });
      final refreshed = <String>[];
      var after = 0;
      final accounts = ChatGptAccounts(
        request: (uri, {form, bearer}) async {
          refreshed.add(form!['client_id']!);
          return {
            'access_token': 'new-access',
            'refresh_token': 'new-refresh',
            'token_type': 'Bearer',
            'expires_in': 3600,
          };
        },
      );
      ChatGptAccounts.afterRefresh = () => after++;
      final asked = <String>[];
      ChatGptAccounts.refreshGate = (subject) async {
        asked.add(subject);
        if (asked.length == 1) {
          final data = await accounts.read();
          data['active'] = 'oaiapp_b';
          await const FlutterSecureStorage().write(
            key: ChatGptAccounts.storageKey,
            value: jsonEncode(data),
          );
        }
        return 'refresh';
      };
      expect((await accounts.credentials())['client_id'], 'oaiapp_b');
      expect(asked, ['subject', 'subject-b']);
      expect(refreshed, ['oaiapp_b']);
      expect(after, 1);
    },
  );

  test(
    'GitHub offline goes up so the value is applied again; a refused token does not',
    () async {
      var status = 0;
      final github = GitHubConnector(
        persistence: _Memory(),
        http: (method, uri, {headers = const {}, json, form}) async =>
            (status: status, body: {'login': 'octo'}, headers: null),
      );
      final binding = PhoneCredentialBinding(
        keys: ProviderCredentials(),
        github: github,
      );
      final value = {
        connectorId('github'): (kind: 'connector', value: {'token': 'gho_x'}),
      };
      status = 502;
      await expectLater(binding.write(value), throwsA(isA<ConnectorFailure>()));
      status = 401;
      await binding.write(value);
      expect(github.syncedToken, isNull);
      status = 200;
      await binding.write(value);
      expect(github.syncedToken, 'gho_x');
    },
  );

  test('a due refresh asks first, outside the token queue', () async {
    var refreshes = 0;
    final accounts = ChatGptAccounts(
      request: (uri, {form, bearer}) async {
        refreshes++;
        return {
          'access_token': 'new-access',
          'refresh_token': 'new-refresh',
          'token_type': 'Bearer',
          'expires_in': 3600,
        };
      },
    );
    // Another device refreshed: its tokens arrive while the gate waits, which
    // takes the same queue a refresh holds.
    ChatGptAccounts.refreshGate = (subject) async {
      expect(subject, 'subject');
      await accounts.applySynced([
        {
          ..._account(
            access: 'phone-b',
            expiry: DateTime.now().millisecondsSinceEpoch + 3600000,
          ),
        },
      ], []);
      return 'updated';
    };
    expect((await accounts.credentials())['access_token'], 'phone-b');
    expect(refreshes, 0);

    await accounts.applySynced([_account(access: 'stale')], []);
    ChatGptAccounts.refreshGate = (_) async =>
        throw const CredentialRefreshUnavailable();
    await expectLater(
      accounts.credentials(),
      throwsA(
        isA<AgentFailure>().having(
          (f) => f.code,
          'code',
          'chatgpt_refresh_failed',
        ),
      ),
    );
    expect(refreshes, 0);

    ChatGptAccounts.refreshGate = (_) async => 'refresh';
    expect((await accounts.credentials())['access_token'], 'new-access');
    expect(refreshes, 1);
  });

  test(
    'the Feishu family goes to the log and comes back from it; removal never revokes',
    () async {
      final at = DateTime.now().millisecondsSinceEpoch;
      var requests = 0;
      final feishu = FeishuAuth(
        _Memory()
          ..value = jsonEncode({
            'version': 1,
            'generation': 1,
            'app': {
              'brand': 'feishu',
              'app_id': 'cli_fixture',
              'secret': 'synthetic',
            },
            'identity': {'open_id': 'ou_person', 'name': ''},
            'credential': {
              'access_token': 'phone-access',
              'refresh_token': 'phone-refresh',
              'scope': feishuReadScopes,
              'expires_at': at + 3600000,
              'refresh_expires_at': at + 86400000,
            },
          }),
        FeishuApi(
          transport: (m, u, h, b) async {
            requests++;
            return const FeishuResponse(200, {});
          },
        ),
      );
      final binding = PhoneCredentialBinding(
        keys: ProviderCredentials(),
        feishu: feishu,
      );
      // Read before anything opened the store: it is read first.
      final local = await binding.read();
      final id = connectorId('feishu');
      expect(local[id]?.kind, 'connector');
      expect(local[id]?.value['refresh_token'], 'phone-refresh');
      expect(local[id]?.value['app_id'], 'cli_fixture');
      final generation = feishu.generation;

      final fromMac = {
        ...local[id]!.value,
        'access_token': 'mac-access',
        'refresh_token': 'mac-refresh',
      };
      // Shapes this phone does not take are left alone.
      for (final bad in [
        {...fromMac, 'app_id': 'not-an-app'},
        {...fromMac, 'brand': 'elsewhere'},
        {...fromMac, 'expires_at': 'soon'},
        {...fromMac, 'refresh_token': ''},
        {...fromMac, 'scopes': 'all'},
      ]) {
        await binding.write({id: (kind: 'connector', value: bad)});
        expect(feishu.syncedValue?['refresh_token'], 'phone-refresh');
      }
      await binding.write({id: (kind: 'connector', value: fromMac)});
      expect((await binding.read())[id]?.value, fromMac);
      expect(feishu.generation, generation);

      await binding.write({id: null});
      expect((await binding.read()).containsKey(id), isFalse);
      expect(feishu.authorized, isFalse);
      expect(feishu.revocationPending, isFalse);
      expect(requests, 0);
    },
  );

  test('a Feishu sign-in change asks for a round', () async {
    final feishu = FeishuAuth(_Memory(), FeishuApi());
    var fired = 0;
    final listening = phoneCredentialChanges(null, feishu).listen((_) {
      fired++;
    });
    await feishu.bindApp(
      brand: 'feishu',
      appId: 'cli_fixture',
      secret: 'synthetic',
    );
    await Future<void>.delayed(Duration.zero);
    expect(fired, greaterThan(0));
    await listening.cancel();
  });

  group('a failed Feishu refresh never signs the other devices out', () {
    Future<(FeishuAuth, CredentialsModel)> setUpFeishu(
      Future<FeishuResponse> Function() reply,
    ) async {
      final at = DateTime.now().millisecondsSinceEpoch;
      final feishu = FeishuAuth(
        _Memory()
          ..value = jsonEncode({
            'version': 1,
            'generation': 1,
            'app': {
              'brand': 'feishu',
              'app_id': 'cli_fixture',
              'secret': 'synthetic',
            },
            'identity': {'open_id': 'ou_person', 'name': ''},
            'credential': {
              'access_token': 'due-access',
              'refresh_token': 'family-refresh',
              'scope': feishuReadScopes,
              'expires_at': 0,
              'refresh_expires_at': at + 86400000,
            },
          }),
        FeishuApi(transport: (m, u, h, b) => reply()),
      );
      final model = CredentialsModel(
        PhoneCredentialBinding(keys: ProviderCredentials(), feishu: feishu),
      );
      // The family is in the Space: its baseline is set.
      final first = await model.changes();
      expect(
        first.where((o) => o['credential'] == connectorId('feishu')).single,
        containsPair('type', 'credential.set'),
      );
      return (feishu, model);
    }

    for (final (name, reply) in [
      ('offline', () async => throw const FeishuFailure('network_unreachable')),
      ('a 5xx', () async => const FeishuResponse(503, {'error': 'busy'})),
      ('a timeout', () async => const FeishuResponse(408, {})),
      (
        'rate limited',
        () async => const FeishuResponse(429, {'error': 'slow_down'}),
      ),
    ]) {
      test('$name: the token stays and is tried again', () async {
        final (feishu, model) = await setUpFeishu(reply);
        await expectLater(
          feishu.accessToken(),
          throwsA(
            isA<FeishuFailure>().having(
              (e) => e.code,
              'code',
              'network_or_response_error',
            ),
          ),
        );
        expect(feishu.authorized, isTrue);
        expect(feishu.authIssue, 'transient');
        expect(feishu.syncedValue?['refresh_token'], 'family-refresh');
        expect(await model.changes(), isEmpty);
      });
    }

    for (final (name, response) in [
      (
        'invalid_grant',
        const FeishuResponse(400, {
          'error': 'invalid_grant',
          'error_description': 'refresh token is invalid',
        }),
      ),
      ('unauthorized', const FeishuResponse(401, {'error': 'unauthorized'})),
      (
        'revoked',
        const FeishuResponse(400, {
          'error': 'invalid_request',
          'error_description': 'The refresh token is revoked',
        }),
      ),
    ]) {
      test('rejected ($name): signed out here, no removal sent', () async {
        final (feishu, model) = await setUpFeishu(() async => response);
        await expectLater(
          feishu.accessToken(),
          throwsA(
            isA<FeishuFailure>().having(
              (e) => e.code,
              'code',
              'reauthorization_required',
            ),
          ),
        );
        expect(feishu.authorized, isFalse);
        expect(feishu.authIssue, 'expired');
        expect(feishu.syncedValue?['refresh_token'], 'family-refresh');
        expect(await model.changes(), isEmpty);
        // A newer family from the Space signs this phone in again.
        final value = {
          ...feishu.syncedValue!,
          'access_token': 'mac-access',
          'refresh_token': 'mac-refresh',
          'expires_at': DateTime.now().millisecondsSinceEpoch + 3600000,
        };
        await feishu.adoptSynced(value);
        expect(feishu.authorized, isTrue);
        expect(feishu.authIssue, isNull);
        expect(await feishu.accessToken(), 'mac-access');
      });
    }

    test('a malformed request is not a rejection', () {
      expect(
        FeishuAuth.refreshRejected(
          const FeishuResponse(400, {'error': 'invalid_request'}),
        ),
        isFalse,
      );
    });

    test('signing out on purpose still removes it everywhere', () async {
      final (feishu, model) = await setUpFeishu(
        () async => const FeishuResponse(400, {'error': 'invalid_grant'}),
      );
      await expectLater(feishu.accessToken(), throwsA(isA<FeishuFailure>()));
      await feishu.disconnect();
      expect(feishu.syncedValue, isNull);
      final ops = await model.changes();
      expect(ops.single['credential'], connectorId('feishu'));
      expect(ops.single['type'], 'credential.delete');
    });
  });
}
