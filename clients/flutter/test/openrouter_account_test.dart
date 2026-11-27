import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/chatgpt_accounts.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/openrouter_account.dart';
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

/// Plays the browser: sends OpenRouter's redirect to the loopback listener
/// over a raw socket (the test binding fakes HttpClient).
Future<int> _redirect(Uri uri) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, uri.port);
  socket.write(
    'GET ${uri.path}?${uri.query} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
  );
  await socket.flush();
  final answer = await utf8.decoder.bind(socket).join();
  socket.destroy();
  return int.parse(answer.split(' ')[1]);
}

const _models = {
  'data': [
    {
      'id': 'openai/gpt-4.1-mini',
      'name': 'OpenAI: GPT-4.1 Mini',
      'supported_parameters': ['tools', 'temperature'],
      'architecture': {
        'input_modalities': ['text', 'image'],
        'output_modalities': ['text'],
      },
    },
    {
      'id': 'vendor/no-tools',
      'name': 'No tools',
      'supported_parameters': ['temperature'],
    },
    {
      'id': 'vendor/image-only',
      'name': 'Image out',
      'supported_parameters': ['tools'],
      'architecture': {
        'input_modalities': ['text'],
        'output_modalities': ['image'],
      },
    },
    {
      'id': 'anthropic/claude-sonnet-4.5',
      'name': 'Claude Sonnet 4.5',
      'supported_parameters': ['tools'],
      'architecture': {
        'input_modalities': ['text'],
        'output_modalities': ['text'],
      },
    },
    {'id': 'anthropic/claude-sonnet-4.5', 'name': 'duplicate'},
    {'id': 'vendor/unknown', 'name': 'Says nothing'},
    {'name': 'no id'},
  ],
};

class _Harness {
  _Harness({this.exchange, this.answer = true});
  final Future<Object?> Function(Map<String, Object?> body)? exchange;

  /// Whether the "browser" redirects back at all.
  final bool answer;
  final settings = ModelSettings(native: _Native());
  final opened = <Uri>[];
  final exchanges = <Map<String, Object?>>[];
  var closes = 0;
  String Function(Uri authorize)? redirectQuery;
  int? redirectStatus;

  late final account = OpenRouterAccount(
    settings,
    timeout: const Duration(seconds: 5),
    closeBrowser: () async => closes++,
    openBrowser: (uri) async {
      opened.add(uri);
      if (answer) {
        final callback = Uri.parse(uri.queryParameters['callback_url']!);
        final query =
            redirectQuery?.call(uri) ??
            'code=auth-code&state=${uri.queryParameters['state']}';
        unawaited(
          _redirect(
            callback.replace(query: query),
          ).then((status) => redirectStatus = status),
        );
      }
      return true;
    },
    request: (uri, {json, bearer}) async {
      if (uri.path == '/api/v1/auth/keys') {
        exchanges.add(json!);
        return exchange == null
            ? {'key': 'sk-or-v1-test'}
            : await exchange!(json);
      }
      if (uri.path == '/api/v1/models') return _models;
      throw StateError('unexpected $uri');
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
  });

  group('PKCE', () {
    test('the S256 challenge matches RFC 7636', () {
      // RFC 7636 appendix B.
      expect(
        openRouterChallenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
        'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
      );
    });

    test('generated verifiers are long, URL-safe and fresh', () {
      final a = OpenRouterPkce.generate(), b = OpenRouterPkce.generate();
      for (final pkce in [a, b]) {
        expect(pkce.verifier.length, inInclusiveRange(43, 128));
        expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(pkce.verifier), isTrue);
        expect(pkce.challenge, isNot(contains('=')));
      }
      expect(a.verifier, isNot(b.verifier));
    });

    test('the consent page gets the callback, challenge and state', () {
      const pkce = OpenRouterPkce(
        'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk',
      );
      final uri = openRouterAuthorizeUri(
        callback: Uri.parse('http://localhost:5555/openrouter/callback'),
        pkce: pkce,
        state: 'st',
      );
      expect(uri.origin, 'https://openrouter.ai');
      expect(uri.path, '/auth');
      expect(uri.queryParameters, {
        'callback_url': 'http://localhost:5555/openrouter/callback',
        'code_challenge': 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
        'code_challenge_method': 'S256',
        'state': 'st',
        'key_label': 'Nova Personal Agent',
      });
    });
  });

  group('callback', () {
    const path = '/openrouter/callback';
    Uri at(String query) => Uri.parse('http://localhost:1$path?$query');

    test('yields the code when the state matches', () {
      expect(parseOpenRouterCallback(at('code=abc&state=s'), 's', path), 'abc');
    });

    test('refuses a foreign, repeated or misplaced answer', () {
      expect(
        () => parseOpenRouterCallback(at('code=abc&state=x'), 's', path),
        _code('openrouter_state_invalid'),
      );
      expect(
        () => parseOpenRouterCallback(at('code=abc'), 's', path),
        _code('openrouter_state_invalid'),
      );
      expect(
        () => parseOpenRouterCallback(at('code=a&code=b&state=s'), 's', path),
        _code('openrouter_state_invalid'),
      );
      expect(
        () => parseOpenRouterCallback(
          Uri.parse('http://localhost:1/other?code=a&state=s'),
          's',
          path,
        ),
        _code('openrouter_state_invalid'),
      );
    });

    test('a declined consent and a missing code say so', () {
      expect(
        () => parseOpenRouterCallback(at('error=access_denied'), 's', path),
        _code('openrouter_authorization_declined'),
      );
      expect(
        () => parseOpenRouterCallback(at('state=s'), 's', path),
        _code('openrouter_code_missing'),
      );
    });

    test('the exchange must return a usable key', () {
      expect(parseOpenRouterKey({'key': 'sk-or-1', 'user_id': 'u'}), 'sk-or-1');
      for (final body in [
        null,
        'sk',
        <String, Object?>{},
        {'key': ''},
        {'key': 'a b'},
        {'key': 7},
      ]) {
        expect(
          () => parseOpenRouterKey(body),
          _code('openrouter_key_invalid'),
          reason: '$body',
        );
      }
    });
  });

  group('models', () {
    test('only text chat models that can call tools, once each', () {
      final models = parseOpenRouterModels(_models);
      expect(models.map((m) => m.id), [
        'openai/gpt-4.1-mini',
        'anthropic/claude-sonnet-4.5',
      ]);
      expect(models.first.name, 'OpenAI: GPT-4.1 Mini');
      expect(recommendedOpenRouterModels(models).map((m) => m.id), [
        'openai/gpt-4.1-mini',
        'anthropic/claude-sonnet-4.5',
      ]);
      expect(
        () => parseOpenRouterModels({'models': []}),
        _code('openrouter_models_invalid'),
      );
    });
  });

  group('sign-in', () {
    test('exchanges the code with its verifier, saves the key and switches '
        'the conversation to OpenRouter', () async {
      final h = _Harness();
      await h.account.signIn();
      final authorize = h.opened.single;
      final exchange = h.exchanges.single;
      expect(exchange['code'], 'auth-code');
      expect(exchange['code_challenge_method'], 'S256');
      expect(
        openRouterChallenge(exchange['code_verifier']! as String),
        authorize.queryParameters['code_challenge'],
      );
      final callback = Uri.parse(authorize.queryParameters['callback_url']!);
      expect(callback.host, 'localhost');
      // An unguessable path per sign-in.
      expect(callback.path, startsWith('/openrouter/'));
      expect(callback.path.length, greaterThan('/openrouter/'.length + 16));
      expect(h.redirectStatus, 200);
      expect((await h.account.credential())!.key, 'sk-or-v1-test');
      expect(await h.account.modelInUse(), 'openai/gpt-4.1-mini');
      final config = await h.settings.read();
      expect(config!.endpoint, openRouterEndpoint);
      expect(config.key, 'sk-or-v1-test');
      expect(config.protocol, ModelProtocol.chatCompletions);
      expect(h.closes, greaterThan(0));
      expect(h.account.signingIn, isFalse);
    });

    test(
      'a refused exchange stores nothing and leaves the model alone',
      () async {
        final h = _Harness(
          exchange: (_) async =>
              throw const AgentFailure('openrouter_http_403'),
        );
        await expectLater(h.account.signIn(), _code('openrouter_http_403'));
        expect(await h.account.credential(), isNull);
        expect(await h.settings.read(), isNull);
        expect(h.account.signingIn, isFalse);
      },
    );

    test('a forged state is turned away and the sign-in waits on', () async {
      final h = _Harness()..redirectQuery = (_) => 'code=evil&state=forged';
      final pending = h.account.signIn();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(h.redirectStatus, 400);
      expect(h.exchanges, isEmpty);
      h.account.cancelSignIn();
      await expectLater(pending, _code('openrouter_sign_in_cancelled'));
    });

    test('cancelling while the listener is set up opens no browser', () async {
      final h = _Harness();
      final pending = h.account.signIn();
      h.account.cancelSignIn();
      await expectLater(pending, _code('openrouter_sign_in_cancelled'));
      expect(h.opened, isEmpty);
      expect(h.closes, 0);
      expect(h.account.signingIn, isFalse);
    });

    test('cancelling before the browser answers stores nothing', () async {
      final h = _Harness(answer: false);
      final pending = h.account.signIn();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(h.account.signingIn, isTrue);
      h.account.cancelSignIn();
      await expectLater(pending, _code('openrouter_sign_in_cancelled'));
      expect(h.exchanges, isEmpty);
      expect(await h.account.credential(), isNull);
      expect(h.account.signingIn, isFalse);
    });

    test('cancelling while the key is exchanged discards it', () async {
      final gate = Completer<Object?>();
      final h = _Harness(exchange: (_) => gate.future);
      final pending = h.account.signIn();
      while (h.exchanges.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      h.account.cancelSignIn();
      gate.complete({'key': 'sk-or-late'});
      await expectLater(pending, _code('openrouter_sign_in_cancelled'));
      expect(await h.account.credential(), isNull);
      expect(await h.settings.read(), isNull);
    });

    test('a declined consent reports it', () async {
      final h = _Harness()..redirectQuery = (_) => 'error=access_denied';
      await expectLater(
        h.account.signIn(),
        _code('openrouter_authorization_declined'),
      );
      expect(h.exchanges, isEmpty);
    });

    test('no browser, no sign-in', () async {
      final h = _Harness();
      final account = OpenRouterAccount(
        h.settings,
        openBrowser: (_) async => false,
        closeBrowser: () async {},
      );
      await expectLater(
        account.signIn(),
        _code('openrouter_browser_unavailable'),
      );
      expect(account.signingIn, isFalse);
    });
  });

  test('signing out behind a ChatGPT account drops the OpenRouter fallback '
      'and keeps the account in use', () async {
    final h = _Harness();
    await h.account.signIn();
    await const FlutterSecureStorage().write(
      key: ChatGptAccounts.storageKey,
      value: jsonEncode({
        'active': 'gpt-client',
        'accounts': [
          {'client_id': 'gpt-client', 'access_token': 'gpt-token'},
        ],
      }),
    );
    expect(await h.account.modelInUse(), isNull);
    await h.account.signOut();
    expect(await h.account.credential(), isNull);
    expect(await h.settings.readConversationDraft(), isNull);
    expect((await h.settings.chatGpt.active())!['client_id'], 'gpt-client');
  });

  test('signing out leaves a newer choice of another provider alone', () async {
    final h = _Harness();
    await h.account.signIn();
    await h.settings.save(
      endpoint: 'https://api.deepseek.com/v1',
      model: 'deepseek-chat',
      key: 'sk-other',
    );
    await h.account.signOut();
    expect(await h.account.credential(), isNull);
    expect((await h.settings.read())!.model, 'deepseek-chat');
  });

  test('signing out forgets the key and the route that used it', () async {
    final h = _Harness();
    await h.account.signIn();
    await h.account.signOut();
    expect(await h.account.credential(), isNull);
    expect(await h.account.modelInUse(), isNull);
    expect(await h.settings.read(), isNull);
  });

  test(
    'another provider in use means OpenRouter is not, until chosen',
    () async {
      final h = _Harness();
      await h.account.signIn();
      expect(await h.account.modelInUse(), isNotNull);
      await h.settings.save(
        endpoint: 'https://api.deepseek.com/v1',
        model: 'deepseek-chat',
        key: 'sk-other',
      );
      expect(await h.account.modelInUse(), isNull);
      await h.account.useDefault();
      expect(await h.account.modelInUse(), 'openai/gpt-4.1-mini');
      await h.account.use('anthropic/claude-sonnet-4.5');
      expect(await h.account.modelInUse(), 'anthropic/claude-sonnet-4.5');
    },
  );
}
