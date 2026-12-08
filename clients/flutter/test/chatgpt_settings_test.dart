import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/chatgpt_accounts.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/ui/chatgpt_settings.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/theme.dart';

class _Settings extends ModelSettings {
  _Settings(this._accounts);
  final ChatGptAccounts _accounts;
  @override
  ChatGptAccounts get chatGpt => _accounts;
  var nativeClears = 0;

  @override
  Future<void> clearNativeChatGpt() async => nativeClears++;
}

class _FailingSignIn extends ChatGptAccounts {
  _FailingSignIn(this.failure);
  final Object failure;

  @override
  Future<void> signIn({String? clientId, bool enablePlan = false}) async {
    throw failure;
  }
}

Future<List<bool>> _open(WidgetTester tester, _Settings settings) async {
  final active = <bool>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
      home: Scaffold(
        body: ListView(
          children: [
            ChatGptAccountPanel(
              settings: settings,
              onActiveChanged: active.add,
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return active;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets(
    'local sign-out retains unconfirmed revocation guidance as a warning',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        ChatGptAccounts.storageKey: jsonEncode({
          'active': 'test-client',
          'accounts': [
            {
              'client_id': 'test-client',
              'email': 'a@example.com',
              'access_token': 'test-access-token',
              'refresh_token': 'test-refresh-token',
            },
          ],
        }),
      });
      final accounts = ChatGptAccounts(
        request: (uri, {form, bearer}) async {
          throw StateError('raw-network-error-with-test-secret');
        },
      );
      final settings = _Settings(accounts);
      final active = await _open(tester, settings);
      expect(active, [true]);
      expect(find.text('当前账号'), findsOneWidget);
      // The account in use lists its models unasked; a failure offers a retry
      // instead of an error bar.
      expect(
        find.byKey(const ValueKey('chatgpt.models.retry')),
        findsOneWidget,
      );
      expect(find.byType(NovaNotice), findsNothing);
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('退出此账号'));
      await tester.pumpAndSettle();
      // Signing out asks once more; dismissing keeps the account.
      expect(find.text('退出后要重新登录才能用这个账号对话。'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect((await accounts.active())!['access_token'], isNotNull);
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('退出此账号'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('退出此账号').last);
      await tester.pumpAndSettle();

      final notice = tester.widget<NovaNotice>(find.byType(NovaNotice));
      expect(notice.text, '已在本机退出，远程撤销未确认。可在 ChatGPT 设置中断开应用。');
      expect(notice.tone, NovaTone.warning);
      expect(find.text('需要重新登录'), findsOneWidget);
      expect(settings.nativeClears, 1);
      final stored = await accounts.active();
      expect(stored!['access_token'], isNull);
      expect(stored['refresh_token'], isNull);
      expect(find.textContaining('raw-network-error'), findsNothing);
    },
  );

  for (final failure in [
    const AgentFailure('raw-provider-error-with-test-secret'),
    StateError('raw-exception-with-test-secret'),
  ]) {
    testWidgets('unexpected ${failure.runtimeType} stays sanitized', (
      tester,
    ) async {
      final active = await _open(tester, _Settings(_FailingSignIn(failure)));
      expect(active, [false]);
      expect(find.text('使用 ChatGPT 登录'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chatgpt.signin')));
      await tester.pumpAndSettle();

      final notice = tester.widget<NovaNotice>(find.byType(NovaNotice));
      expect(notice.text, '操作没有完成，请重试。');
      expect(notice.tone, NovaTone.danger);
      expect(find.textContaining('test-secret'), findsNothing);
    });
  }

  testWidgets('the model in use takes a thinking level', (tester) async {
    FlutterSecureStorage.setMockInitialValues({
      ChatGptAccounts.storageKey: jsonEncode({
        'active': 'client-a',
        'accounts': [
          {
            'client_id': 'client-a',
            'email': 'a@example.com',
            'access_token': 'token-a',
            'model': 'a-model',
          },
        ],
      }),
    });
    final settings = _Settings(
      _Catalogs({
        'client-a': () async => [_model('a-model')],
      }),
    );
    await _open(tester, settings);
    final row = find.byKey(const ValueKey('chatgpt.thinking'));
    expect(row, findsOneWidget);
    expect(find.text('自动'), findsOneWidget);
    await tester.tap(find.text('思考'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('高').last);
    await tester.pumpAndSettle();
    expect(
      await settings.thinkingFor(chatGptResource, 'a-model'),
      ThinkingLevel.high,
    );
    expect(find.text('高'), findsOneWidget);
  });

  group('models belong to the account in use', () {
    void twoAccounts() => FlutterSecureStorage.setMockInitialValues({
      ChatGptAccounts.storageKey: jsonEncode({
        'active': 'client-a',
        'accounts': [
          for (final id in ['a', 'b'])
            {
              'client_id': 'client-$id',
              'email': '$id@example.com',
              'access_token': 'token-$id',
            },
        ],
      }),
    });

    testWidgets('switching to an account whose models fail shows a retry, '
        'never the previous account\'s models', (tester) async {
      twoAccounts();
      final accounts = _Catalogs({
        'client-a': () async => [_model('a-model')],
        'client-b': () async => throw StateError('offline'),
      });
      await _open(tester, _Settings(accounts));
      expect(find.text('a-model'), findsOneWidget);
      await tester.tap(find.text('b@example.com'));
      await tester.pumpAndSettle();
      expect((await accounts.active())!['client_id'], 'client-b');
      expect(find.text('a-model'), findsNothing);
      expect(
        find.byKey(const ValueKey('chatgpt.models.retry')),
        findsOneWidget,
      );
    });

    testWidgets('a slow answer for the previous account is dropped', (
      tester,
    ) async {
      twoAccounts();
      final slow = Completer<List<Map<String, String>>>();
      final accounts = _Catalogs({
        'client-a': () => slow.future,
        'client-b': () async => [_model('b-model')],
      });
      await _open(tester, _Settings(accounts));
      await tester.tap(find.text('b@example.com'));
      await tester.pumpAndSettle();
      expect(find.text('b-model'), findsOneWidget);
      slow.complete([_model('a-model')]);
      await tester.pumpAndSettle();
      expect(find.text('b-model'), findsOneWidget);
      expect(find.text('a-model'), findsNothing);
    });
  });

  group('a sign-in superseded while its tokens are exchanged', () {
    // Real loopback server and callback; only the OpenAI endpoints are fake.
    Future<void> run(
      Future<void> Function(ChatGptAccounts accounts) supersede,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      final tokenAsked = Completer<void>(), release = Completer<void>();
      late final ChatGptAccounts accounts;
      accounts = ChatGptAccounts(
        openBrowser: (uri) async {
          final redirect = Uri.parse(uri.queryParameters['redirect_uri']!);
          final state = uri.queryParameters['state']!;
          final socket = await Socket.connect(redirect.host, redirect.port);
          socket.write(
            'GET ${redirect.path}?state=$state&code=c&client_id=issued-client '
            'HTTP/1.1\r\nHost: ${redirect.host}\r\nConnection: close\r\n\r\n',
          );
          await socket.flush();
          unawaited(socket.drain<void>().whenComplete(socket.destroy));
          return true;
        },
        request: (uri, {form, bearer}) async {
          if (uri.path.endsWith('/oauth/token')) {
            tokenAsked.complete();
            await release.future;
            return {
              'access_token': 'late-token',
              'token_type': 'bearer',
              'expires_in': 3600,
              'scope': 'openid',
              'id_token': 'id',
            };
          }
          throw StateError('unexpected request $uri');
        },
      );
      final signIn = accounts.signIn();
      await tokenAsked.future;
      await supersede(accounts);
      release.complete();
      await expectLater(
        signIn,
        throwsA(
          isA<AgentFailure>().having(
            (f) => f.code,
            'code',
            'chatgpt_sign_in_cancelled',
          ),
        ),
      );
      expect(await accounts.active(), isNull);
      final stored = jsonEncode(await accounts.read());
      expect(stored, isNot(contains('late-token')));
    }

    test('saving an API key first wins', () async {
      await run((accounts) => accounts.useApiKey());
    });

    test('cancelling after the browser returned wins', () async {
      await run((accounts) async => accounts.cancelSignIn());
    });
  });
}

Map<String, String> _model(String slug) => {
  'slug': slug,
  'display_name': 'Name of $slug',
};

/// Per-account model listings, keyed by the account active at the time.
class _Catalogs extends ChatGptAccounts {
  _Catalogs(this.listings);
  final Map<String, Future<List<Map<String, String>>> Function()> listings;

  @override
  Future<List<Map<String, String>>> models() async =>
      listings[(await active())!['client_id']]!();
}
