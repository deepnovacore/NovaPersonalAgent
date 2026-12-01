// Android catching up with iOS: the Share to Nova entry and sign-ins that end
// at once when the person backs out of the browser.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/browser_return.dart';
import 'package:nova_mobile/agent_core/chatgpt_accounts.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/openrouter_account.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/connectors/oauth.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:nova_mobile/ui/quick_entry_page.dart';
import 'package:nova_mobile/ui/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_life_test.dart' show MemoryLifePersistence;
import 'support/fake_audio.dart';

void _lifecycle(List<AppLifecycleState> states) {
  for (final state in states) {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
  }
}

/// Nova goes behind a Custom Tab and comes back.
void _awayAndBack() => _lifecycle(const [
  AppLifecycleState.inactive,
  AppLifecycleState.hidden,
  AppLifecycleState.paused,
  AppLifecycleState.hidden,
  AppLifecycleState.inactive,
  AppLifecycleState.resumed,
]);

/// Ends with the error [pending] fails with, within [within].
Future<Object?> _failure(Future<Object?> pending, Duration within) => pending
    .then<Object?>((_) => null, onError: (Object e) => e)
    .timeout(within, onTimeout: () => 'still waiting');

void main() {
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  group('Share to Nova page on Android', () {
    for (final language in ['zh', 'en']) {
      testWidgets('says neither Shortcuts nor Back Tap ($language)', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(const Size(430, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(home: QuickEntryPage(language: language)),
        );
        await tester.pumpAndSettle();
        final zh = language == 'zh';
        expect(
          find.text(zh ? '分享到 NearSide' : 'Share to NearSide'),
          findsOneWidget,
        );
        for (final ios in [
          '快捷指令',
          '轻点背面',
          '缩略图',
          '更多',
          'Shortcuts',
          'Back Tap',
          'thumbnail',
          'More',
        ]) {
          expect(find.textContaining(ios), findsNothing, reason: ios);
        }
        expect(find.textContaining('NearSide'), findsWidgets);
        expect(
          find.textContaining(zh ? '发给 NearSide' : 'Send to NearSide'),
          findsOneWidget,
        );
      }, variant: android);
    }
  });

  testWidgets('Settings offers Share to Nova on Android', (tester) async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    FlutterSecureStorage.setMockInitialValues({});
    final store = ConversationStore(MemoryLifePersistence());
    await store.open();
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    await tester.pumpWidget(
      NovaApp(
        audio: FakeAudio(),
        requestMicrophone: () async => false,
        preferences: Preferences(await SharedPreferences.getInstance()),
        agentCore: host,
        lifeHost: LifeHost(repository: LocalLife(MemoryLifePersistence())),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.text('Me'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home.menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('drawer.settings')));
    await tester.pumpAndSettle();
    final phone = tester
        .widget<SettingsPage>(find.byType(SettingsPage))
        .sections()
        .singleWhere((s) => s.title == 'Phone and devices');
    expect([
      for (final row in phone.rows) row.$1,
    ], containsAllInOrder(['quick_entry', 'devices']));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }, variant: android);

  group('BrowserReturn', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      BrowserReturn.grace = const Duration(milliseconds: 200);
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      BrowserReturn.grace = const Duration(milliseconds: 1200);
      _lifecycle(const [AppLifecycleState.resumed]);
    });

    test('coming back from the browser is reported after the grace', () async {
      var abandoned = 0;
      final watch = BrowserReturn.watch(() => abandoned++)!;
      addTearDown(watch.stop);
      _awayAndBack();
      expect(abandoned, 0);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(abandoned, 1);
    });

    test('opening the browser alone (inactive) is not leaving', () async {
      var abandoned = 0;
      final watch = BrowserReturn.watch(() => abandoned++)!;
      addTearDown(watch.stop);
      _lifecycle(const [AppLifecycleState.inactive, AppLifecycleState.resumed]);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(abandoned, 0);
    });

    test('stopped once answered: a later return does nothing', () async {
      var abandoned = 0;
      BrowserReturn.watch(() => abandoned++)!.stop();
      _awayAndBack();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(abandoned, 0);
    });

    test('never watches on iOS', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(BrowserReturn.watch(() {}), isNull);
    });
  });

  group('sign-in on Android ends when the browser is backed out of', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      BrowserReturn.grace = const Duration(milliseconds: 200);
      FlutterSecureStorage.setMockInitialValues({});
      SpaceStorage.active = null;
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      BrowserReturn.grace = const Duration(milliseconds: 1200);
      _lifecycle(const [AppLifecycleState.resumed]);
    });

    test('ChatGPT', () async {
      final opened = Completer<void>();
      final accounts = ChatGptAccounts(
        openBrowser: (_) async {
          opened.complete();
          return true;
        },
      );
      final pending = accounts.signIn();
      await opened.future;
      _awayAndBack();
      expect(
        await _failure(pending, const Duration(seconds: 2)),
        isA<AgentFailure>().having(
          (e) => e.code,
          'code',
          'chatgpt_sign_in_cancelled',
        ),
      );
      // Ready to try again at once.
      final again = Completer<void>();
      final retry = ChatGptAccounts(
        openBrowser: (_) async {
          again.complete();
          return true;
        },
      );
      final second = retry.signIn();
      await again.future;
      retry.cancelSignIn();
      await second.then((_) {}, onError: (_) {});
    });

    test('OpenRouter', () async {
      final opened = Completer<void>();
      final account = OpenRouterAccount(
        ModelSettings(),
        openBrowser: (_) async {
          opened.complete();
          return true;
        },
        closeBrowser: () async {},
      );
      final pending = account.authorize();
      await opened.future;
      _awayAndBack();
      expect(
        await _failure(pending, const Duration(seconds: 2)),
        isA<AgentFailure>().having(
          (e) => e.code,
          'code',
          'openrouter_sign_in_cancelled',
        ),
      );
      expect(account.signingIn, isFalse);
    });

    test('MCP OAuth', () async {
      final opened = Completer<void>();
      final oauth = McpOAuth(
        endpoint: Uri.parse('https://mcp.notion.com/mcp'),
        clientName: 'test',
        checkNativeAllowlist: false,
        http: (method, uri, {headers = const {}, json, form}) async {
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
        },
        openBrowser: (_) async {
          opened.complete();
          return true;
        },
        closeBrowser: () async {},
      );
      final pending = oauth.signIn();
      await opened.future;
      _awayAndBack();
      expect(
        await _failure(pending, const Duration(seconds: 2)),
        isA<ConnectorFailure>().having((e) => e.code, 'code', 'cancelled'),
      );
    });
  });
}
