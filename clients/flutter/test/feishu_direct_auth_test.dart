import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/credentials_log.dart'
    show canonCredential, credentialValueMax;
import 'package:nova_mobile/connectors/feishu/auth.dart';
import 'package:nova_mobile/connectors/feishu/api.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

void main() {
  test(
    'refresh is single flight; persisted uncertain rotation requires a new login',
    () async {
      final clock = DateTime.utc(2026, 10, 17), disk = MemoryLifePersistence();
      disk.value = jsonEncode({
        'version': 1,
        'generation': 1,
        'app': {
          'brand': 'feishu',
          'app_id': 'cli_fixture',
          'secret': 'synthetic',
        },
        'identity': {'open_id': 'person'},
        'credential': {
          'access_token': 'expired',
          'refresh_token': 'old',
          'expires_at': 0,
          'refresh_expires_at': clock
              .add(const Duration(days: 1))
              .millisecondsSinceEpoch,
        },
      });
      final entered = Completer<void>(), response = Completer<FeishuResponse>();
      var calls = 0;
      final api = FeishuApi(
        transport: (m, u, h, b) async {
          calls++;
          entered.complete();
          return response.future;
        },
      );
      final auth = FeishuAuth(disk, api, now: () => clock);
      await auth.open();
      final one = auth.accessToken(), two = auth.accessToken();
      await entered.future;
      final crashDisk = MemoryLifePersistence()..value = disk.value;
      final reopened = FeishuAuth(crashDisk, api, now: () => clock);
      await reopened.open();
      expect(reopened.authorized, false);
      response.complete(
        FeishuResponse(200, {
          'access_token': 'new',
          'refresh_token': 'rotated',
          'expires_in': 7200,
          'refresh_token_expires_in': 86400,
          'scope': feishuReadScopes.join(' '),
          'token_type': 'Bearer',
        }),
      );
      expect(await one, 'new');
      expect(await two, 'new');
      expect(calls, 1);
    },
  );
  test(
    'expired refresh and failed remote revocation never silently restore authorization',
    () async {
      final disk = MemoryLifePersistence(), clock = DateTime.utc(2026, 10, 17);
      disk.value = jsonEncode({
        'version': 1,
        'generation': 1,
        'app': {
          'brand': 'feishu',
          'app_id': 'cli_fixture',
          'secret': 'synthetic',
        },
        'identity': {'open_id': 'person'},
        'credential': {
          'access_token': 'expired',
          'refresh_token': 'old',
          'expires_at': 0,
          'refresh_expires_at': 0,
        },
      });
      var attempts = 0;
      final auth = FeishuAuth(
        disk,
        FeishuApi(
          transport: (m, u, h, b) async {
            attempts++;
            return FeishuResponse(
              attempts == 1 ? 503 : 200,
              attempts == 1 ? {'error': 'unavailable'} : {},
            );
          },
        ),
        now: () => clock,
      );
      await auth.open();
      await expectLater(auth.accessToken(), throwsA(isA<FeishuFailure>()));
      expect(attempts, 0);
      await expectLater(
        auth.disconnect(revoke: true),
        throwsA(isA<FeishuFailure>()),
      );
      expect(auth.authorized, false);
      expect(auth.revocationPending, true);
      await auth.retryRevocation();
      expect(auth.revocationPending, false);
      expect(auth.authorized, false);
    },
  );
  test(
    'device authorization verifies identity and scopes before storing a usable credential',
    () async {
      var clock = DateTime.utc(2026, 10, 17);
      var polls = 0;
      final api = FeishuApi(
        transport: (method, uri, headers, body) async {
          expect(uri.scheme, 'https');
          expect(['accounts.feishu.cn', 'open.feishu.cn'], contains(uri.host));
          if (uri.path == '/oauth/v1/device_authorization') {
            expect(headers['authorization'], startsWith('Basic '));
            return const FeishuResponse(200, {
              'device_code': 'private-code',
              'user_code': 'ABCD',
              'verification_uri_complete':
                  'https://accounts.feishu.cn/verify?user_code=ABCD',
              'expires_in': 300,
              'interval': 5,
            });
          }
          if (uri.path == '/oauth/v3/token') {
            polls++;
            if (polls == 1) {
              return const FeishuResponse(400, {'error': 'slow_down'});
            }
            return FeishuResponse(200, {
              'access_token': 'access',
              'refresh_token': 'refresh',
              'expires_in': 7200,
              'refresh_token_expires_in': 86400,
              'scope': feishuReadScopes.join(' '),
              'token_type': 'Bearer',
            });
          }
          expect(uri.path, '/open-apis/authen/v1/user_info');
          return const FeishuResponse(200, {
            'code': 0,
            'data': {
              'open_id': 'person',
              'tenant_key': 'tenant',
              'name': 'Fixture',
            },
          });
        },
      );
      final auth = FeishuAuth(MemoryLifePersistence(), api, now: () => clock);
      await auth.open();
      await auth.bindApp(
        brand: 'feishu',
        appId: 'cli_fixture',
        secret: 'fixture-secret',
      );
      expect(auth.authorized, false);
      final session = await auth.beginAuthorization();
      expect(session.userCode, 'ABCD');
      expect(await auth.pollAuthorization(), false);
      expect(polls, 0);
      clock = clock.add(const Duration(seconds: 5));
      expect(await auth.pollAuthorization(), false);
      clock = clock.add(const Duration(seconds: 5));
      expect(await auth.pollAuthorization(), false);
      expect(polls, 1);
      clock = clock.add(const Duration(seconds: 5));
      expect(await auth.pollAuthorization(), true);
      expect(auth.authorized, true);
      expect(auth.identity?['open_id'], 'person');
    },
  );

  test(
    'late token response cannot restore an account after local disconnect',
    () async {
      var clock = DateTime.utc(2026);
      final response = Completer<FeishuResponse>();
      final entered = Completer<void>();
      final api = FeishuApi(
        transport: (method, uri, headers, body) async {
          if (uri.path.endsWith('device_authorization')) {
            return const FeishuResponse(200, {
              'device_code': 'private',
              'user_code': 'A',
              'verification_uri': 'https://accounts.feishu.cn/verify',
              'expires_in': 300,
              'interval': 1,
            });
          }
          entered.complete();
          return response.future;
        },
      );
      final auth = FeishuAuth(MemoryLifePersistence(), api, now: () => clock);
      await auth.open();
      await auth.bindApp(
        brand: 'feishu',
        appId: 'cli_fixture',
        secret: 'secret',
      );
      await auth.beginAuthorization();
      clock = clock.add(const Duration(seconds: 1));
      final polling = auth.pollAuthorization();
      await entered.future;
      await auth.disconnect();
      response.complete(
        FeishuResponse(200, {
          'access_token': 'old',
          'refresh_token': 'old',
          'expires_in': 7200,
          'refresh_token_expires_in': 86400,
          'scope': feishuReadScopes.join(' '),
          'token_type': 'Bearer',
        }),
      );
      await expectLater(polling, throwsA(isA<FeishuFailure>()));
      expect(auth.authorized, false);
    },
  );

  test(
    'verification URI cannot exfiltrate a device authorization to another host',
    () async {
      final auth = FeishuAuth(
        MemoryLifePersistence(),
        FeishuApi(
          transport: (m, u, h, b) async => const FeishuResponse(200, {
            'device_code': 'secret',
            'user_code': 'A',
            'verification_uri': 'https://attacker.invalid/verify',
            'expires_in': 300,
            'interval': 5,
          }),
        ),
      );
      await auth.open();
      await auth.bindApp(
        brand: 'feishu',
        appId: 'cli_fixture',
        secret: 'secret',
      );
      await expectLater(
        auth.beginAuthorization(),
        throwsA(isA<FeishuFailure>()),
      );
      expect(auth.authorized, false);
    },
  );

  group('space-source-sync §2.2: the Space\'s token family', () {
    final clock = DateTime.utc(2026, 12, 11);
    Map<String, dynamic> stored({String access = 'phone-access'}) => {
      'version': 1,
      'generation': 4,
      'binding_generation': 2,
      'app': {
        'brand': 'feishu',
        'app_id': 'cli_fixture',
        'secret': 'synthetic',
      },
      'identity': {'open_id': 'ou_person', 'tenant_key': 'tenant', 'name': ''},
      'credential': {
        'access_token': access,
        'refresh_token': 'phone-refresh',
        'scope': feishuReadScopes,
        'expires_at': clock.millisecondsSinceEpoch + 3600000,
        'refresh_expires_at': clock.millisecondsSinceEpoch + 86400000,
      },
    };
    Map<String, dynamic> synced({
      String openId = 'ou_person',
      String access = 'mac-access',
      int? expires,
    }) => {
      'brand': 'feishu',
      'app_id': 'cli_fixture',
      'app_secret': 'synthetic',
      'open_id': openId,
      'tenant_key': 'tenant',
      'access_token': access,
      'expires_at': expires ?? clock.millisecondsSinceEpoch + 7200000,
      'refresh_token': 'mac-refresh',
      'refresh_expires_at': clock.millisecondsSinceEpoch + 86400000,
      'scopes': feishuReadScopes,
    };

    test('syncedValue carries the family in the log\'s shape', () async {
      final disk = MemoryLifePersistence()..value = jsonEncode(stored());
      final auth = FeishuAuth(disk, FeishuApi(), now: () => clock);
      await auth.open();
      expect(auth.syncedValue, {
        'brand': 'feishu',
        'app_id': 'cli_fixture',
        'app_secret': 'synthetic',
        'open_id': 'ou_person',
        'tenant_key': 'tenant',
        'access_token': 'phone-access',
        'expires_at': clock.millisecondsSinceEpoch + 3600000,
        'refresh_token': 'phone-refresh',
        'refresh_expires_at': clock.millisecondsSinceEpoch + 86400000,
        'scopes': feishuReadScopes,
      });
      // Nothing to carry without a sign-in.
      final empty = FeishuAuth(MemoryLifePersistence(), FeishuApi());
      await empty.open();
      expect(empty.syncedValue, isNull);
    });

    test('syncedValue carries only the scopes it reads with, so the family '
        'fits the credentials log', () async {
      // A token answer names every scope the app was ever granted.
      final granted = [
        for (var i = 0; i < 600; i++) 'contact:user.employee_id:readonly_$i',
        ...feishuReadScopes,
      ];
      final disk = MemoryLifePersistence()
        ..value = jsonEncode({
          ...stored(),
          'credential': {...stored()['credential'] as Map, 'scope': granted},
        });
      final auth = FeishuAuth(disk, FeishuApi(), now: () => clock);
      await auth.open();
      expect(auth.syncedValue?['scopes'], feishuReadScopes);
      expect(
        utf8.encode(canonCredential(auth.syncedValue)).length,
        lessThan(credentialValueMax),
      );
    });

    test(
      'the same account keeps its generation; another starts anew',
      () async {
        final disk = MemoryLifePersistence()..value = jsonEncode(stored());
        final auth = FeishuAuth(disk, FeishuApi(), now: () => clock);
        await auth.open();
        final key = auth.identityKey,
            generation = auth.generation,
            epoch = auth.authorizationEpoch;
        await auth.adoptSynced(synced());
        expect(auth.identityKey, key);
        expect(auth.generation, generation);
        expect(auth.authorizationEpoch, epoch);
        expect(await auth.accessToken(), 'mac-access');
        expect(auth.syncedValue?['refresh_token'], 'mac-refresh');
        // Written once and read back the same after a restart.
        final reopened = FeishuAuth(
          MemoryLifePersistence()..value = disk.value,
          FeishuApi(),
          now: () => clock,
        );
        await reopened.open();
        expect(reopened.syncedValue, auth.syncedValue);
        expect(reopened.generation, generation);

        await auth.adoptSynced(synced(openId: 'ou_other'));
        expect(auth.identityKey, isNot(key));
        expect(auth.generation, greaterThan(generation));
        expect(auth.authorized, isTrue);
      },
    );

    test('a due refresh asks the gate; "updated" sends nothing', () async {
      final disk = MemoryLifePersistence()
        ..value = jsonEncode(stored()..['credential']['expires_at'] = 0);
      var requests = 0, after = 0;
      late final FeishuAuth auth;
      auth = FeishuAuth(
        disk,
        FeishuApi(
          transport: (m, u, h, b) async {
            requests++;
            return const FeishuResponse(500, {});
          },
        ),
        now: () => clock,
        refreshGate: () async {
          // The computer's refresh arrived through the credentials log.
          await auth.adoptSynced(synced());
          return 'updated';
        },
      )..afterRefresh = () => after++;
      await auth.open();
      expect(await auth.accessToken(), 'mac-access');
      expect(requests, 0);
      expect(after, 0);
      expect(auth.syncedValue?['refresh_token'], 'mac-refresh');
    });

    test('"refresh" rotates here and tells the Space', () async {
      final disk = MemoryLifePersistence()
        ..value = jsonEncode(stored()..['credential']['expires_at'] = 0);
      final sent = <Object?>[];
      var after = 0;
      final auth = FeishuAuth(
        disk,
        FeishuApi(
          transport: (m, u, h, b) async {
            sent.add(b);
            return FeishuResponse(200, {
              'access_token': 'rotated-access',
              'refresh_token': 'rotated-refresh',
              'expires_in': 7200,
              'refresh_token_expires_in': 86400,
              'scope': feishuReadScopes.join(' '),
              'token_type': 'Bearer',
            });
          },
        ),
        now: () => clock,
        refreshGate: () async => 'refresh',
      )..afterRefresh = () => after++;
      await auth.open();
      expect(await auth.accessToken(), 'rotated-access');
      expect(sent, hasLength(1));
      expect(after, 1);
      expect(auth.syncedValue?['refresh_token'], 'rotated-refresh');
    });

    test('a gate that cannot decide keeps the token for later', () async {
      final disk = MemoryLifePersistence()
        ..value = jsonEncode(stored()..['credential']['expires_at'] = 0);
      var requests = 0;
      final auth = FeishuAuth(
        disk,
        FeishuApi(
          transport: (m, u, h, b) async {
            requests++;
            return const FeishuResponse(500, {});
          },
        ),
        now: () => clock,
        refreshGate: () async => throw StateError('unavailable'),
      );
      await auth.open();
      await expectLater(
        auth.accessToken(),
        throwsA(
          isA<FeishuFailure>().having(
            (e) => e.code,
            'code',
            'refresh_unavailable',
          ),
        ),
      );
      expect(requests, 0);
      expect(auth.authorized, isTrue);
      expect(auth.syncedValue?['refresh_token'], 'phone-refresh');
    });

    test('forgetSynced signs out here and never revokes', () async {
      final disk = MemoryLifePersistence()..value = jsonEncode(stored());
      var requests = 0;
      final auth = FeishuAuth(
        disk,
        FeishuApi(
          transport: (m, u, h, b) async {
            requests++;
            return const FeishuResponse(200, {});
          },
        ),
        now: () => clock,
      );
      await auth.open();
      await auth.forgetSynced();
      expect(requests, 0);
      expect(auth.authorized, isFalse);
      expect(auth.revocationPending, isFalse);
      expect(auth.syncedValue, isNull);
      // The app stays bound, ready for a new sign-in.
      expect(auth.configured, isTrue);
    });
  });
}
