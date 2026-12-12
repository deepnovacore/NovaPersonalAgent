// Android sign-in: the loopback answer sends the person back to NearSide, a slow
// return is not mistaken for backing out, and a failed connect names a code.
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/browser_return.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/connectors/notion/notion_connector.dart';
import 'package:nova_mobile/connectors/oauth.dart';
import 'package:nova_mobile/personal/local_life.dart';

void _awayAndBack() {
  for (final state in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
  }
}

ConnectorHttp _discovery() => (method, uri, {headers = const {}, json, form}) async {
  if (uri.path.startsWith('/.well-known/oauth-protected-resource')) {
    return (
      status: 200,
      body: {
        'resource': 'https://mcp.notion.com',
        'authorization_servers': ['https://mcp.notion.com'],
      },
      headers: null,
    );
  }
  if (uri.path == '/register') {
    return (status: 201, body: {'client_id': 'client'}, headers: null);
  }
  return (
    status: 200,
    body: {
      'authorization_endpoint': 'https://mcp.notion.com/authorize',
      'token_endpoint': 'https://mcp.notion.com/token',
      'registration_endpoint': 'https://mcp.notion.com/register',
      'code_challenge_methods_supported': ['S256'],
    },
    headers: null,
  );
};

/// A raw GET over a socket (the test binding stubs HttpClient), read until
/// the server closes the connection.
Future<String> _rawGet(Uri uri) async {
  final socket = await Socket.connect(uri.host, uri.port);
  socket.write(
    'GET ${uri.path}?${uri.query} HTTP/1.1\r\nHost: ${uri.host}\r\n\r\n',
  );
  final bytes = await socket.fold<List<int>>([], (all, b) => all..addAll(b));
  socket.destroy();
  return String.fromCharCodes(bytes);
}

class _BlockedOAuth extends McpOAuth {
  _BlockedOAuth() : super(endpoint: notionMcpEndpoint, clientName: 'test');
  final calls = <Completer<OAuthTokens>>[];
  @override
  Future<OAuthTokens> signIn() {
    final c = Completer<OAuthTokens>();
    calls.add(c);
    return c.future;
  }
}

class _MemoryPersistence implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
}

void main() {
  group('sign-in return page', () {
    test('Android hops back to NearSide on its own and offers a button', () {
      final page = oauthReturnPage(android: true);
      expect(page, contains('location.replace("$oauthReturnUri")'));
      expect(page, contains('href="$oauthReturnUri"'));
      expect(page, contains('返回 NearSide'));
    });

    test('iOS keeps the plain line, no hop', () {
      final page = oauthReturnPage(android: false);
      expect(page, contains('Return to NearSide.'));
      expect(page, isNot(contains(oauthReturnUri)));
      expect(page, isNot(contains('<script')));
    });

    test('the manifest routes the return link to the trampoline', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      final uri = Uri.parse(oauthReturnUri);
      final activity = RegExp(
        r'<activity\s[^>]*android:name="\.OAuthReturnActivity"[\s\S]*?</activity>',
      ).firstMatch(manifest)?[0];
      expect(activity, isNotNull);
      expect(activity, contains('android.intent.action.VIEW'));
      expect(activity, contains('android.intent.category.BROWSABLE'));
      expect(
        activity,
        contains('android:scheme="${uri.scheme}" android:host="${uri.host}"'),
      );
      // Nothing else may claim the scheme.
      expect(
        'android:scheme="${uri.scheme}"'.allMatches(manifest),
        hasLength(1),
      );
    });
  });

  group('BrowserReturn default grace', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    tearDown(() => BrowserReturn.grace = BrowserReturn.defaultGrace);

    testWidgets(
      'a return a few seconds before the redirect is not backing out',
      (tester) async {
        var abandoned = 0;
        final watch = BrowserReturn.watch(() => abandoned++)!;
        addTearDown(watch.stop);
        _awayAndBack();
        await tester.pump(const Duration(seconds: 3));
        expect(abandoned, 0);
        await tester.pump(const Duration(seconds: 3));
        expect(abandoned, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  });

  group('connectorErrorCode', () {
    test('the connector code, with its status when there is one', () {
      expect(
        connectorErrorCode(const ConnectorFailure('oauth_token_failed')),
        'oauth_token_failed',
      );
      expect(
        connectorErrorCode(const ConnectorFailure('unreachable', 503)),
        'unreachable_503',
      );
    });

    test('the kind of failure otherwise', () {
      expect(connectorErrorCode(TimeoutException('x')), 'timeout');
      expect(connectorErrorCode(const SocketException('x')), 'network');
      expect(connectorErrorCode(const HandshakeException('x')), 'tls');
      expect(connectorErrorCode(StateError('x')), 'unknown');
    });
  });

  group('answering the redirect', () {
    test('a declined sign-in still delivers the whole return page', () async {
      final opened = Completer<Uri>();
      final oauth = McpOAuth(
        endpoint: Uri.parse('https://mcp.notion.com/mcp'),
        clientName: 'test',
        checkNativeAllowlist: false,
        http: _discovery(),
        openBrowser: (uri) async {
          opened.complete(uri);
          return true;
        },
        closeBrowser: () async {},
      );
      final pending = oauth.signIn();
      pending.ignore();
      final authorize = await opened.future;
      final redirect = Uri.parse(authorize.queryParameters['redirect_uri']!);
      final page = await _rawGet(
        redirect.replace(queryParameters: {'error': 'access_denied'}),
      );
      expect(page, contains(oauthReturnPage(android: Platform.isAndroid)));
      expect(page, endsWith('0\r\n\r\n'));
      await expectLater(
        pending,
        throwsA(isA<ConnectorFailure>().having((e) => e.code, 'c', 'declined')),
      );
    });
  });

  group('Notion sign-in', () {
    test('an older attempt failing leaves the newer one connecting', () async {
      final oauth = _BlockedOAuth();
      final notion = NotionConnector(
        oauth: oauth,
        persistence: _MemoryPersistence(),
      );
      final first = notion.signIn();
      final second = notion.signIn();
      second.ignore();
      oauth.calls.first.completeError(const ConnectorFailure('cancelled'));
      expect(await first, isFalse);
      expect(notion.state, AccountState.connecting);
    });
  });
}
