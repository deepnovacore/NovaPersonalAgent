import 'package:crypto/crypto.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/browser_return.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_presets.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/subscription_accounts.dart';
import 'package:nova_mobile/space/space_storage.dart';

class _Native implements LocalAgent {
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {}
}

Matcher _code(String code) =>
    throwsA(isA<AgentFailure>().having((e) => e.code, 'code', code));

/// Plays the browser: follows the Platform's redirect to the loopback
/// listener over a raw socket (the test binding fakes HttpClient).
Future<String> _redirect(Uri uri) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, uri.port);
  socket.write(
    'GET ${uri.path}?${uri.query} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n',
  );
  await socket.flush();
  final answer = await utf8.decoder.bind(socket).join();
  socket.destroy();
  return answer;
}

AccountResponse _ok(Object? body) => (status: 200, body: body);

Map<String, Object?> _envelope(Object? data) => {
  'code': 0,
  'data': {'biz_code': 0, 'biz_data': data},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The real time: ModelSettings renews against the wall clock when it reads.
  var now = DateTime.now();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
    now = DateTime.now();
  });

  group('Kimi Code', () {
    test('device code needs a user code, device code and an https page', () {
      final code = parseKimiDeviceCode({
        'user_code': 'ABCD-1234',
        'device_code': 'dev',
        'verification_uri_complete': 'https://www.kimi.com/device?code=ABCD',
        'interval': 3,
        'expires_in': 600,
      });
      expect(code.userCode, 'ABCD-1234');
      expect(code.interval, const Duration(seconds: 3));
      expect(code.expiresIn, const Duration(minutes: 10));
      expect(
        () => parseKimiDeviceCode({
          'user_code': 'A',
          'device_code': 'dev',
          'verification_uri_complete': 'http://evil.example/',
        }),
        _code('kimi_code_response_invalid'),
      );
    });

    test('a token is renewed once half its life is gone, at least 5 min', () {
      final token = parseKimiToken({
        'access_token': 'a',
        'refresh_token': 'r',
        'expires_in': 3600,
      }, now);
      expect(token.needsRefresh(now.add(const Duration(minutes: 29))), isFalse);
      expect(token.needsRefresh(now.add(const Duration(minutes: 30))), isTrue);
      final short = parseKimiToken({
        'access_token': 'a',
        'refresh_token': 'r',
        'expires_in': 400,
      }, now);
      expect(short.needsRefresh(now.add(const Duration(seconds: 99))), isFalse);
      expect(short.needsRefresh(now.add(const Duration(seconds: 100))), isTrue);
    });

    test('signing in polls until approved, then uses the account', () async {
      final settings = ModelSettings(native: _Native());
      final polls = <String?>[];
      final opened = <Uri>[];
      var answers = ['authorization_pending', 'slow_down'];
      final waits = <Duration>[];
      final accounts = SubscriptionAccounts(
        settings,
        clock: () => now,
        sleep: (d) async => waits.add(d),
        openBrowser: (uri) async {
          opened.add(uri);
          return true;
        },
        closeBrowser: () async {},
        request: (uri, {form, json, headers = const {}}) async {
          switch (uri.path) {
            case '/api/oauth/device_authorization':
              expect(form, {'client_id': kimiClientId});
              return _ok({
                'user_code': 'ABCD',
                'device_code': 'dev',
                'verification_uri_complete': 'https://www.kimi.com/d?c=ABCD',
                'interval': 2,
              });
            case '/api/oauth/token':
              polls.add(form!['grant_type']);
              if (answers.isNotEmpty) {
                return (status: 400, body: {'error': answers.removeAt(0)});
              }
              return _ok({
                'access_token': 'access-1',
                'refresh_token': 'refresh-1',
                'expires_in': 900,
              });
            case '/coding/v1/models':
              expect(headers['Authorization'], 'Bearer access-1');
              return _ok({
                'data': [
                  {'id': 'kimi-k3-coding'},
                ],
              });
          }
          throw StateError('unexpected $uri');
        },
      );
      KimiDeviceCode? shown;
      await accounts.signInKimi(onCode: (code) => shown = code);
      expect(shown?.userCode, 'ABCD');
      expect(opened.single.toString(), 'https://www.kimi.com/d?c=ABCD');
      expect(polls, hasLength(3));
      // slow_down adds five seconds to every later wait.
      expect(waits, [const Duration(seconds: 2), const Duration(seconds: 7)]);
      final config = await settings.read();
      expect(config!.endpoint, kimiCodeEndpoint);
      expect(config.model, 'kimi-k3-coding');
      expect(config.key, 'access-1');
    });

    test(
      'leaving for the browser and coming back does not end the sign-in',
      () async {
        final binding = TestWidgetsFlutterBinding.ensureInitialized();
        final grace = BrowserReturn.grace;
        addTearDown(() => BrowserReturn.grace = grace);
        BrowserReturn.grace = const Duration(milliseconds: 1);
        final settings = ModelSettings(native: _Native());
        var polled = 0;
        final accounts = SubscriptionAccounts(
          settings,
          clock: () => now,
          // While approval is pending the person goes to copy the code and
          // comes back, well past the grace a redirect sign-in allows.
          sleep: (_) async {
            binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            await Future<void>.delayed(const Duration(milliseconds: 20));
          },
          openBrowser: (_) async => true,
          closeBrowser: () async {},
          request: (uri, {form, json, headers = const {}}) async {
            switch (uri.path) {
              case '/api/oauth/device_authorization':
                return _ok({
                  'user_code': 'ABCD',
                  'device_code': 'dev',
                  'verification_uri_complete': 'https://www.kimi.com/d',
                });
              case '/api/oauth/token':
                if (polled++ == 0) {
                  return (
                    status: 400,
                    body: {'error': 'authorization_pending'},
                  );
                }
                return _ok({
                  'access_token': 'access-1',
                  'refresh_token': 'refresh-1',
                  'expires_in': 900,
                });
            }
            return (status: 404, body: null);
          },
        );
        await accounts.signInKimi();
        expect((await settings.read())!.key, 'access-1');
      },
    );

    test('a declined approval stops without storing anything', () async {
      final settings = ModelSettings(native: _Native());
      final accounts = SubscriptionAccounts(
        settings,
        clock: () => now,
        sleep: (_) async {},
        openBrowser: (_) async => true,
        closeBrowser: () async {},
        request: (uri, {form, json, headers = const {}}) async =>
            uri.path.endsWith('device_authorization')
            ? _ok({
                'user_code': 'A',
                'device_code': 'dev',
                'verification_uri_complete': 'https://www.kimi.com/d',
              })
            : (status: 400, body: {'error': 'access_denied'}),
      );
      await expectLater(
        accounts.signInKimi(),
        _code('kimi_code_authorization_declined'),
      );
      expect(await settings.read(), isNull);
      expect(accounts.signingIn, isFalse);
    });

    Future<(ModelSettings, List<Map<String, String>?>)> signedIn({
      required AccountResponse Function() refresh,
    }) async {
      final settings = ModelSettings(native: _Native());
      final refreshes = <Map<String, String>?>[];
      var refreshing = false;
      final accounts = SubscriptionAccounts(
        settings,
        clock: () => now,
        sleep: (_) async {},
        openBrowser: (_) async => true,
        closeBrowser: () async {},
        request: (uri, {form, json, headers = const {}}) async {
          if (uri.path.endsWith('device_authorization')) {
            return _ok({
              'user_code': 'A',
              'device_code': 'dev',
              'verification_uri_complete': 'https://www.kimi.com/d',
            });
          }
          if (uri.path == '/api/oauth/token' && !refreshing) {
            refreshing = true;
            return _ok({
              'access_token': 'access-1',
              'refresh_token': 'refresh-1',
              'expires_in': 3600,
            });
          }
          if (uri.path == '/api/oauth/token') {
            refreshes.add(form);
            return refresh();
          }
          return (status: 404, body: null);
        },
      );
      await accounts.signInKimi();
      return (settings, refreshes);
    }

    test('a token past half its life is renewed and stored', () async {
      final (settings, _) = await signedIn(refresh: () => throw StateError(''));
      final credential = (await settings.credentials.resolve(
        kimiCodeEndpoint,
        auth: CredentialAuth.kimiAccount,
      ))!;
      final refreshes = <Map<String, String>?>[];
      final later = SubscriptionAccounts(
        settings,
        clock: () => now.add(const Duration(minutes: 31)),
        request: (uri, {form, json, headers = const {}}) async {
          refreshes.add(form);
          return _ok({
            'access_token': 'access-2',
            'refresh_token': 'refresh-2',
            'expires_in': 3600,
          });
        },
      );
      // Two reads at once share one renewal.
      final keys = await Future.wait([
        later.freshKey(credential),
        later.freshKey(credential),
      ]);
      expect(keys, ['access-2', 'access-2']);
      expect(refreshes.single, {
        'client_id': kimiClientId,
        'grant_type': 'refresh_token',
        'refresh_token': 'refresh-1',
      });
      final renewed = (await settings.credentials.resolve(
        kimiCodeEndpoint,
        auth: CredentialAuth.kimiAccount,
      ))!;
      expect(renewed.id, credential.id);
      expect(renewed.key, 'access-2');
      // Stored with its new life: no renewal for the next half hour.
      expect(await later.freshKey(renewed), 'access-2');
      expect(refreshes, hasLength(1));
    });

    test('a fresh token is sent without renewing', () async {
      final (settings, refreshes) = await signedIn(
        refresh: () => throw StateError('not expected'),
      );
      expect((await settings.read())!.key, 'access-1');
      expect(refreshes, isEmpty);
    });

    test('a refused renewal signs the account out of renewing', () async {
      final settings = ModelSettings(native: _Native());
      final accounts = SubscriptionAccounts(
        settings,
        clock: () => now,
        request: (uri, {form, json, headers = const {}}) async =>
            (status: 401, body: {'error': 'invalid_grant'}),
      );
      await settings.save(
        endpoint: kimiCodeEndpoint,
        model: 'kimi-for-coding',
        key: 'access-1',
        auth: CredentialAuth.kimiAccount,
      );
      final credential = (await settings.credentials.resolve(
        kimiCodeEndpoint,
        auth: CredentialAuth.kimiAccount,
      ))!;
      // Without a stored renewal record the key is a pasted one: sent as is.
      expect(await accounts.freshKey(credential), 'access-1');
      await settings.storage.write(
        key: SubscriptionAccounts.tokensKey,
        value: jsonEncode({
          credential.id: {
            'for_key': sha256.convert(utf8.encode('access-1')).toString(),
            'refresh_token': 'r',
            'expires_at': now.millisecondsSinceEpoch,
            'lifetime': 900,
          },
        }),
      );
      await expectLater(
        accounts.freshKey(credential),
        _code('kimi_code_sign_in_expired'),
      );
      // The record is gone, so the key is no longer treated as renewable.
      expect(await accounts.freshKey(credential), 'access-1');
    });

    test(
      'an older copy of a renewed key is answered with the key now',
      () async {
        final settings = ModelSettings(native: _Native());
        final accounts = SubscriptionAccounts(
          settings,
          clock: () => now,
          request: (uri, {form, json, headers = const {}}) =>
              throw StateError('no request expected'),
        );
        await settings.save(
          endpoint: kimiCodeEndpoint,
          model: 'kimi-for-coding',
          key: 'access-1',
          auth: CredentialAuth.kimiAccount,
        );
        final old = (await settings.credentials.resolve(
          kimiCodeEndpoint,
          auth: CredentialAuth.kimiAccount,
        ))!;
        await settings.credentials.save(
          id: old.id,
          endpoint: old.endpoint,
          key: 'access-2',
          protocol: old.protocol,
          auth: old.auth,
        );
        await settings.storage.write(
          key: SubscriptionAccounts.tokensKey,
          value: jsonEncode({
            old.id: {
              'for_key': sha256.convert(utf8.encode('access-2')).toString(),
              'refresh_token': 'r',
              'expires_at': now
                  .add(const Duration(hours: 1))
                  .millisecondsSinceEpoch,
              'lifetime': 3600,
            },
          }),
        );
        expect(await accounts.freshKey(old), 'access-2');
      },
    );

    test('a key pasted over the sign-in is never renewed over', () async {
      final settings = ModelSettings(native: _Native());
      final accounts = SubscriptionAccounts(
        settings,
        clock: () => now,
        request: (uri, {form, json, headers = const {}}) =>
            throw StateError('no request expected'),
      );
      await settings.save(
        endpoint: kimiCodeEndpoint,
        model: 'kimi-for-coding',
        key: 'pasted-key',
      );
      final credential = (await settings.credentials.resolve(
        kimiCodeEndpoint,
      ))!;
      await settings.storage.write(
        key: SubscriptionAccounts.tokensKey,
        value: jsonEncode({
          credential.id: {
            'for_key': sha256.convert(utf8.encode('access-1')).toString(),
            'refresh_token': 'r',
            'expires_at': now.millisecondsSinceEpoch,
            'lifetime': 900,
          },
        }),
      );
      expect(await accounts.freshKey(credential), 'pasted-key');
    });

    test('a device-code page off Kimi\'s own site is refused', () {
      for (final page in [
        'https://kimi.com.evil.example/d',
        'https://user@www.kimi.com/d',
        'http://www.kimi.com/d',
      ]) {
        expect(
          () => parseKimiDeviceCode({
            'user_code': 'A',
            'device_code': 'dev',
            'verification_uri_complete': page,
          }),
          throwsA(isA<AgentFailure>()),
          reason: page,
        );
      }
    });

    test('the headless engine never renews an expired token', () async {
      final settings = ModelSettings(native: _Native());
      await settings.save(
        endpoint: kimiCodeEndpoint,
        model: 'kimi-for-coding',
        key: 'access-1',
        auth: CredentialAuth.kimiAccount,
      );
      final credential = (await settings.credentials.resolve(
        kimiCodeEndpoint,
        auth: CredentialAuth.kimiAccount,
      ))!;
      await settings.storage.write(
        key: SubscriptionAccounts.tokensKey,
        value: jsonEncode({
          credential.id: {
            'for_key': sha256.convert(utf8.encode('access-1')).toString(),
            'refresh_token': 'r',
            'expires_at': now.millisecondsSinceEpoch,
            'lifetime': 900,
          },
        }),
      );
      final accounts = SubscriptionAccounts(
        settings,
        clock: () => now,
        request: (uri, {form, json, headers = const {}}) =>
            throw StateError('no request expected'),
      );
      await expectLater(
        accounts.freshKey(credential, canWrite: false),
        _code('kimi_code_foreground_refresh_required'),
      );
    });
  });

  group('DeepSeek account', () {
    test('an envelope yields its business data, anything else fails', () {
      expect(parseDeepSeekEnvelope(_ok(_envelope({'a': 1}))), {'a': 1});
      expect(
        () => parseDeepSeekEnvelope(_ok({'code': 40003})),
        _code('deepseek_account_expired'),
      );
      expect(
        () => parseDeepSeekEnvelope(
          _ok({
            'code': 0,
            'data': {'biz_code': 7, 'biz_data': null},
          }),
        ),
        _code('deepseek_account_unavailable'),
      );
      expect(
        () => parseDeepSeekEnvelope((status: 500, body: null)),
        _code('deepseek_account_unavailable'),
      );
    });

    test('only the Platform pages it names may be opened', () {
      expect(
        deepSeekPage(
          'https://platform.deepseek.com/dsh/authorize?id=1',
          '/dsh/authorize',
        ).queryParameters['id'],
        '1',
      );
      for (final bad in [
        'https://evil.example/dsh/authorize',
        'https://platform.deepseek.com/other',
        'https://u:p@platform.deepseek.com/dsh/authorize',
        'https://platform.deepseek.com/dsh/authorize#x',
        null,
      ]) {
        expect(
          () => deepSeekPage(bad, '/dsh/authorize'),
          _code('deepseek_account_unavailable'),
          reason: '$bad',
        );
      }
    });

    test(
      'signing in exchanges the callback code and uses the account',
      () async {
        final settings = ModelSettings(native: _Native());
        final bodies = <String, Map<String, Object?>>{};
        String? browserAnswer;
        final accounts = SubscriptionAccounts(
          settings,
          clock: () => now,
          openBrowser: (page) async {
            expect(page.path, '/dsh/authorize');
            final init = bodies['auth_init']!;
            final callback = Uri.parse(init['redirect_uri'] as String);
            unawaited(
              _redirect(
                callback.replace(
                  queryParameters: {'code': 'c0de', 'state': init['state']},
                ),
              ).then((answer) => browserAnswer = answer),
            );
            return true;
          },
          closeBrowser: () async {},
          request: (uri, {form, json, headers = const {}}) async {
            final method = uri.pathSegments.last;
            bodies[method] = json!;
            expect(headers['x-client-platform'], 'web');
            return switch (method) {
              'auth_init' => _ok(
                _envelope({
                  'authorize_url':
                      'https://platform.deepseek.com/dsh/authorize?id=9',
                  'authorize_id': '9',
                  'expires_in': 600,
                }),
              ),
              'auth_exchange' => _ok(
                _envelope({
                  'token': 'dsh-token',
                  'authorized_url':
                      'https://platform.deepseek.com/dsh/authorized',
                }),
              ),
              _ => throw StateError('unexpected $uri'),
            };
          },
        );
        await accounts.signInDeepSeek();
        final init = bodies['auth_init']!;
        expect(init['code_challenge_method'], 'S256');
        expect(init['redirect_uri'], startsWith('http://127.0.0.1:'));
        expect(bodies['auth_exchange']!['code'], 'c0de');
        expect(
          pkceChallenge(bodies['auth_exchange']!['code_verifier'] as String),
          init['code_challenge'],
        );
        final config = await settings.read();
        expect(config!.endpoint, deepSeekAccountPreset.endpoint);
        expect(config.key, 'dsh-token');
        expect(config.authHeaders, {'x-dsh-auth-token': 'dsh-token'});
        expect(config.toJson()['auth_header'], 'x-dsh-auth-token');
        await pumpEventQueue();
        expect(browserAnswer, contains('302'));
        expect(
          browserAnswer,
          matches(
            RegExp(
              r'location: https://platform\.deepseek\.com/dsh/authorized',
              caseSensitive: false,
            ),
          ),
        );
      },
    );

    test('declining on the Platform ends the sign-in at once', () async {
      final settings = ModelSettings(native: _Native());
      String? state, page;
      final accounts = SubscriptionAccounts(
        settings,
        clock: () => now,
        openBrowser: (_) async {
          scheduleMicrotask(() async {
            page = await _redirect(
              Uri.parse(
                'http://127.0.0.1:${_port!}/oauth/callback'
                '?error=access_denied&state=$state',
              ),
            );
          });
          return true;
        },
        closeBrowser: () async {},
        request: (uri, {form, json, headers = const {}}) async {
          _port = Uri.parse(json!['redirect_uri'] as String).port;
          state = json['state'] as String;
          return _ok(
            _envelope({
              'authorize_url': 'https://platform.deepseek.com/dsh/authorize',
              'authorize_id': '1',
              'expires_in': 600,
            }),
          );
        },
      );
      await expectLater(
        accounts.signInDeepSeek(),
        _code('deepseek_account_authorization_declined'),
      );
      await pumpEventQueue();
      // The whole page arrived before the listener closed.
      expect(page, startsWith('HTTP/1.1 200'));
      expect(page, contains('Return to Nova Personal Agent.</p>'));
      expect(await settings.read(), isNull);
    });

    test(
      'a forged callback is refused and the sign-in can be cancelled',
      () async {
        final settings = ModelSettings(native: _Native());
        String? forged;
        late SubscriptionAccounts accounts;
        accounts = SubscriptionAccounts(
          settings,
          clock: () => now,
          openBrowser: (page) async {
            scheduleMicrotask(() async {
              forged = await _redirect(
                Uri.parse(
                  'http://127.0.0.1:${_port!}/oauth/callback?code=x&state=wrong',
                ),
              );
              accounts.cancelSignIn();
            });
            return true;
          },
          closeBrowser: () async {},
          request: (uri, {form, json, headers = const {}}) async {
            _port = Uri.parse(json!['redirect_uri'] as String).port;
            return _ok(
              _envelope({
                'authorize_url': 'https://platform.deepseek.com/dsh/authorize',
                'authorize_id': '1',
                'expires_in': 600,
              }),
            );
          },
        );
        await expectLater(
          accounts.signInDeepSeek(),
          _code('account_sign_in_cancelled'),
        );
        expect(forged, startsWith('HTTP/1.1 400'));
        expect(await settings.read(), isNull);
      },
    );
  });

  test('pasted keys keep the Bearer header', () {
    final config = ModelConfiguration(
      endpoint: ModelPreset.byId('kimi-coding')!.endpoint,
      model: 'kimi-for-coding',
      key: 'sk-kimi',
    );
    expect(config.authHeaders, {'Authorization': 'Bearer sk-kimi'});
    expect(config.toJson().containsKey('auth_header'), isFalse);
  });
}

int? _port;
