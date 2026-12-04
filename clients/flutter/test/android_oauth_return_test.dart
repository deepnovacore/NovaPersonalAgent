// Android sign-in: the loopback answer sends the person back to Nova, a slow
// return is not mistaken for backing out, and a failed connect names a code.
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/browser_return.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/connectors/oauth.dart';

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

void main() {
  group('sign-in return page', () {
    test('Android hops back to Nova on its own and offers a button', () {
      final page = oauthReturnPage(android: true);
      expect(page, contains('location.replace("$oauthReturnUri")'));
      expect(page, contains('href="$oauthReturnUri"'));
      expect(page, contains('返回 Nova'));
    });

    test('iOS keeps the plain line, no hop', () {
      final page = oauthReturnPage(android: false);
      expect(page, contains('Return to Nova Personal Agent.'));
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
}
