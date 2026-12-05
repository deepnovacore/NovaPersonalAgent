// iOS guard rails for the Android share entry and sign-in cancel work: what
// an iPhone shows and does here must not change while Android catches up.
// Every test pins the platform to iOS.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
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

List<String> _texts(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(find.byType(Text)))
    text.data ?? text.textSpan?.toPlainText() ?? '',
];

/// Nova leaves for an in-app browser and comes back without the redirect.
void _awayAndBack() {
  final binding = TestWidgetsFlutterBinding.instance;
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    binding.handleAppLifecycleStateChanged(state);
  }
}

/// Long past any grace period a return-to-app check might use.
const _settle = Duration(seconds: 3);

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  group('Share to Nova page on iOS', () {
    const zh = [
      '从任意 App',
      '1',
      '点「分享」，或截屏后点缩略图',
      '2',
      '第一次：点「更多」，加上 NearSide',
      '3',
      '选 NearSide，想说的写一句',
      '4',
      '点开通知，Nova 已经在办',
      '敲两下手机背面',
      '1',
      '「快捷指令」新建：截屏 → 发给 NearSide',
      '2',
      '设置 › 辅助功能 › 触控 › 轻点背面 › 轻点两下，选它',
      '分享到 NearSide',
    ];
    const en = [
      'From any app',
      '1',
      'Tap Share, or tap a screenshot’s thumbnail',
      '2',
      'First time: tap More and add NearSide',
      '3',
      'Choose NearSide and add a line if you like',
      '4',
      'Open the notification; Nova is on it',
      'Double-tap the back',
      '1',
      'In Shortcuts: Take Screenshot → Send to NearSide',
      '2',
      'Settings › Accessibility › Touch › Back Tap › Double Tap, pick it',
      'Share to NearSide',
    ];
    for (final (language, expected) in [('zh', zh), ('en', en)]) {
      testWidgets('copy is unchanged ($language)', (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(home: QuickEntryPage(language: language)),
        );
        await tester.pumpAndSettle();
        expect(_texts(tester), expected);
        expect(
          find.text(language == 'zh' ? '分享到 NearSide' : 'Share to NearSide'),
          findsOneWidget,
        );
      }, variant: ios);
    }
  });

  testWidgets('Settings rows on iOS are unchanged', (tester) async {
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
    final sections = tester
        .widget<SettingsPage>(find.byType(SettingsPage))
        .sections();
    final phone = sections.singleWhere((s) => s.title == 'Phone and devices');
    expect(
      [for (final row in phone.rows) (row.$1, row.$2)],
      [('quick_entry', 'Share to NearSide'), ('devices', 'Devices')],
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }, variant: ios);

  group('sign-in on iOS ignores coming back to the app', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      FlutterSecureStorage.setMockInitialValues({});
      SpaceStorage.active = null;
    });
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('ChatGPT waits for its own browser, not the app lifecycle', () async {
      final opened = Completer<void>();
      final accounts = ChatGptAccounts(
        openBrowser: (_) async {
          opened.complete();
          return true;
        },
      );
      final pending = accounts.signIn();
      Object? failure;
      var done = false;
      unawaited(
        pending.then(
          (_) => done = true,
          onError: (Object error) {
            failure = error;
            done = true;
          },
        ),
      );
      await opened.future;
      _awayAndBack();
      await Future<void>.delayed(_settle);
      expect(done, isFalse);
      accounts.cancelSignIn();
      await pending.then((_) {}, onError: (_) {});
      await Future<void>.delayed(Duration.zero);
      expect(
        failure,
        isA<AgentFailure>().having(
          (e) => e.code,
          'code',
          'chatgpt_sign_in_cancelled',
        ),
      );
    });

    test(
      'OpenRouter waits for its own browser, not the app lifecycle',
      () async {
        final opened = Completer<void>();
        final account = OpenRouterAccount(
          ModelSettings(),
          openBrowser: (_) async {
            opened.complete();
            return true;
          },
          closeBrowser: () async {},
        );
        Object? failure;
        var done = false;
        final pending = account.authorize();
        unawaited(
          pending.then(
            (_) => done = true,
            onError: (Object error) {
              failure = error;
              done = true;
            },
          ),
        );
        await opened.future;
        _awayAndBack();
        await Future<void>.delayed(_settle);
        expect(done, isFalse);
        account.cancelSignIn();
        await pending.then((_) {}, onError: (_) {});
        await Future<void>.delayed(Duration.zero);
        expect(
          failure,
          isA<AgentFailure>().having(
            (e) => e.code,
            'code',
            'openrouter_sign_in_cancelled',
          ),
        );
      },
    );

    test(
      'MCP OAuth waits for its own browser, not the app lifecycle',
      () async {
        final opened = Completer<void>();
        final oauth = McpOAuth(
          endpoint: Uri.parse('https://mcp.notion.com/mcp'),
          clientName: 'test',
          checkNativeAllowlist: false,
          timeout: const Duration(seconds: 6),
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
              return (
                status: 201,
                body: {'client_id': 'client'},
                headers: null,
              );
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
        Object? failure;
        var done = false;
        unawaited(
          oauth.signIn().then(
            (_) => done = true,
            onError: (Object error) {
              failure = error;
              done = true;
            },
          ),
        );
        await opened.future;
        _awayAndBack();
        await Future<void>.delayed(_settle);
        expect(done, isFalse);
        // Only the timeout ends it.
        await Future<void>.delayed(const Duration(seconds: 4));
        expect(
          failure,
          isA<ConnectorFailure>().having((e) => e.code, 'code', 'timeout'),
        );
      },
    );
  });
}
