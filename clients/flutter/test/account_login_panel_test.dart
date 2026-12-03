import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/openrouter_account.dart';
import 'package:nova_mobile/agent_core/subscription_accounts.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/settings/model_settings_backend.dart';
import 'package:nova_mobile/ui/account_login_panel.dart';
import 'package:nova_mobile/ui/model_settings_editor.dart';
import 'package:nova_mobile/ui/theme.dart';

class _Service implements LoginService {
  _Service(
    this.route, {
    this.phase = LoginPhase.signedOut,
    this.model,
    this.remembers = false,
  });
  final bool remembers;
  Object? statusFailure;
  Completer<void>? pendingCommit;
  @override
  final AccountRoute route;
  LoginPhase phase;
  String? model;
  Completer<void>? pendingSignIn;
  Object? signInFailure;
  final chosen = <String>[];
  var details = 0, uses = 0;
  Object? useFailure;
  Completer<void>? detailsGate;
  final _changes = StreamController<void>.broadcast();

  @override
  String get badge => route == AccountRoute.chatGpt ? 'GPT' : 'OR';
  @override
  Color get badgeColor => Colors.black;
  @override
  String get title => route == AccountRoute.chatGpt ? 'ChatGPT' : 'OpenRouter';
  @override
  String tagline(String language) => '$title tagline';
  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<LoginStatus> status() async {
    if (statusFailure case final failure?) throw failure;
    return LoginStatus(phase, model: model, remembers: remembers);
  }

  @override
  Future<void> signIn({VoidCallback? onCommit}) async {
    final gate = pendingSignIn = Completer<void>();
    await gate.future;
    if (signInFailure case final failure?) throw failure;
    if (pendingCommit case final commit?) {
      onCommit?.call();
      await commit.future;
    }
    phase = LoginPhase.inUse;
    model = 'default-model';
  }

  @override
  void cancelSignIn() {
    final gate = pendingSignIn;
    if (gate != null && !gate.isCompleted) {
      gate.completeError(const AgentFailure('openrouter_sign_in_cancelled'));
    }
  }

  @override
  Future<void> use() async {
    uses++;
    if (useFailure case final failure?) throw failure;
    phase = LoginPhase.inUse;
  }

  @override
  Future<LoginModels> models() async => const LoginModels(
    [('a/one', 'One'), ('b/two', 'Two'), ('c/three', 'Three')],
    recommended: [('b/two', 'Two')],
    current: 'default-model',
  );

  @override
  Future<void> chooseModel(String id) async {
    chosen.add(id);
    model = id;
  }

  @override
  Future<void> openDetails(BuildContext context, String language) async {
    details++;
    await detailsGate?.future;
  }
}

/// A service that shows a device code while it waits.
class _CodeService extends _Service implements DeviceCodeLogin {
  _CodeService() : super(AccountRoute.kimiCode);
  @override
  final ValueNotifier<KimiDeviceCode?> pendingCode = ValueNotifier(null);
  var reopened = 0;
  @override
  String get title => 'Kimi Code';
  @override
  Future<void> reopen() async => reopened++;
  @override
  Future<void> signIn({VoidCallback? onCommit}) {
    pendingCode.value = KimiDeviceCode(
      userCode: 'ABCD-1234',
      deviceCode: 'dev',
      verificationUri: Uri.parse('https://www.kimi.com/d'),
      interval: const Duration(seconds: 5),
      expiresIn: const Duration(minutes: 10),
    );
    return super.signIn(onCommit: onCommit).whenComplete(
      () => pendingCode.value = null,
    );
  }
}

Finder _key(String name) => find.byKey(ValueKey(name));

Future<List<AccountRoute?>> _pump(
  WidgetTester tester,
  List<LoginService> services,
) async {
  final reports = <AccountRoute?>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
      home: Scaffold(
        body: AccountActivity(
          report: ({required busy, required signingIn}) {},
          child: ListView(
            children: [
              AccountLoginPanel(
                services: services,
                language: 'zh',
                onInUse: reports.add,
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return reports;
}

String _status(WidgetTester tester, String id) =>
    tester.widget<Text>(_key('account.$id.status')).data!;

void main() {
  _planTests();
  testWidgets('signed out: one card per service, each offers 登录', (
    tester,
  ) async {
    final chatGpt = _Service(AccountRoute.chatGpt);
    final openRouter = _Service(AccountRoute.openRouter);
    final reports = await _pump(tester, [chatGpt, openRouter]);
    expect(find.text('ChatGPT'), findsOneWidget);
    expect(find.text('OpenRouter'), findsOneWidget);
    expect(_key('account.chatGpt.signin'), findsOneWidget);
    expect(_key('account.openRouter.signin'), findsOneWidget);
    expect(_status(tester, 'openRouter'), 'OpenRouter tagline');
    expect(_key('account.openRouter.model'), findsNothing);
    expect(reports.last, isNull);
  });

  testWidgets('signing in shows progress with cancel, greys the other card, '
      'then lands in use with a model row', (tester) async {
    final chatGpt = _Service(AccountRoute.chatGpt);
    final openRouter = _Service(AccountRoute.openRouter);
    final reports = await _pump(tester, [chatGpt, openRouter]);
    await tester.tap(_key('account.openRouter.signin'));
    await tester.pump();
    expect(_status(tester, 'openRouter'), '在浏览器里完成登录…');
    expect(_key('account.openRouter.cancel'), findsOneWidget);
    // The other card steps back: dimmed and not tappable.
    final dimmed = find.ancestor(
      of: _key('account.chatGpt.header'),
      matching: find.byType(Opacity),
    );
    expect(tester.widget<Opacity>(dimmed.first).opacity, .5);
    expect(
      find.ancestor(
        of: _key('account.chatGpt.header'),
        matching: find.byWidgetPredicate(
          (w) => w is IgnorePointer && w.ignoring,
        ),
      ),
      findsWidgets,
    );
    openRouter.pendingSignIn!.complete();
    await tester.pumpAndSettle();
    expect(_status(tester, 'openRouter'), '正在使用');
    expect(_key('account.openRouter.cancel'), findsNothing);
    expect(_key('account.openRouter.model'), findsOneWidget);
    expect(find.text('default-model'), findsOneWidget);
    expect(reports.last, AccountRoute.openRouter);
    // The card in use leads.
    expect(
      tester.getTopLeft(_key('account.openRouter')).dy,
      lessThan(tester.getTopLeft(_key('account.chatGpt')).dy),
    );
  });

  testWidgets('cancelling goes back quietly to 登录', (tester) async {
    final openRouter = _Service(AccountRoute.openRouter);
    await _pump(tester, [_Service(AccountRoute.chatGpt), openRouter]);
    await tester.tap(_key('account.openRouter.signin'));
    await tester.pump();
    await tester.tap(_key('account.openRouter.cancel'));
    await tester.pumpAndSettle();
    expect(_key('account.openRouter.signin'), findsOneWidget);
    expect(_key('account.openRouter.cancel'), findsNothing);
    expect(find.textContaining('请重试'), findsNothing);
    expect(
      find.ancestor(
        of: _key('account.chatGpt.header'),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );
  });

  testWidgets('a failed key exchange says so and offers 登录 again', (
    tester,
  ) async {
    final openRouter = _Service(AccountRoute.openRouter)
      ..signInFailure = const AgentFailure('openrouter_http_403');
    await _pump(tester, [openRouter]);
    await tester.tap(_key('account.openRouter.signin'));
    await tester.pump();
    openRouter.pendingSignIn!.complete();
    await tester.pumpAndSettle();
    expect(find.text('OpenRouter 没有确认这次登录，请重新登录。'), findsOneWidget);
    expect(_key('account.openRouter.signin'), findsOneWidget);
  });

  testWidgets('once the key is in hand, cancelling is withdrawn', (
    tester,
  ) async {
    final openRouter = _Service(AccountRoute.openRouter)
      ..pendingCommit = Completer<void>();
    await _pump(tester, [openRouter]);
    await tester.tap(_key('account.openRouter.signin'));
    await tester.pump();
    expect(_key('account.openRouter.cancel'), findsOneWidget);
    openRouter.pendingSignIn!.complete();
    await tester.pump();
    expect(_key('account.openRouter.cancel'), findsNothing);
    expect(_status(tester, 'openRouter'), '正在完成登录…');
    openRouter.pendingCommit!.complete();
    await tester.pumpAndSettle();
    expect(_status(tester, 'openRouter'), '正在使用');
  });

  testWidgets('an unreadable account offers a retry, never a new sign-in', (
    tester,
  ) async {
    final openRouter = _Service(AccountRoute.openRouter)
      ..statusFailure = StateError('keychain');
    final reports = await _pump(tester, [openRouter]);
    expect(_key('account.openRouter.signin'), findsNothing);
    expect(_key('account.openRouter.retry'), findsOneWidget);
    expect(reports, isEmpty);
    openRouter.statusFailure = null;
    await tester.tap(_key('account.openRouter.retry'));
    await tester.pumpAndSettle();
    expect(_key('account.openRouter.signin'), findsOneWidget);
    expect(reports, [null]);
  });

  testWidgets('a failed operation is not wiped by the reload after it', (
    tester,
  ) async {
    final broken = _Service(AccountRoute.chatGpt)
      ..statusFailure = StateError('keychain');
    final other = _Service(AccountRoute.openRouter, phase: LoginPhase.signedIn)
      ..useFailure = StateError('nope');
    await _pump(tester, [broken, other]);
    expect(find.text('暂时无法读取账号信息，请稍后重试。'), findsOneWidget);
    // The other account answers again just as the operation fails.
    broken.statusFailure = null;
    await tester.tap(_key('account.openRouter.use'));
    await tester.pumpAndSettle();
    expect(find.text('操作没有完成，请重试。'), findsOneWidget);
    expect(find.text('暂时无法读取账号信息，请稍后重试。'), findsNothing);
  });

  testWidgets('the read notice does not replace a failed operation', (
    tester,
  ) async {
    final broken = _Service(AccountRoute.chatGpt)
      ..statusFailure = StateError('keychain');
    final other = _Service(AccountRoute.openRouter, phase: LoginPhase.signedIn)
      ..useFailure = StateError('nope');
    await _pump(tester, [broken, other]);
    await tester.tap(_key('account.openRouter.use'));
    await tester.pumpAndSettle();
    expect(find.text('操作没有完成，请重试。'), findsOneWidget);
  });

  testWidgets('a second tap on the header opens one details page', (
    tester,
  ) async {
    final chatGpt = _Service(AccountRoute.chatGpt, remembers: true)
      ..detailsGate = Completer<void>();
    await _pump(tester, [chatGpt]);
    await tester.tap(_key('account.chatGpt.header'));
    await tester.pump();
    await tester.tap(_key('account.chatGpt.header'));
    await tester.pump();
    expect(chatGpt.details, 1);
    chatGpt.detailsGate!.complete();
    await tester.pumpAndSettle();
    await tester.tap(_key('account.chatGpt.header'));
    await tester.pumpAndSettle();
    expect(chatGpt.details, 2);
  });

  testWidgets('remembered accounts keep the details one tap away', (
    tester,
  ) async {
    final chatGpt = _Service(AccountRoute.chatGpt, remembers: true);
    await _pump(tester, [chatGpt]);
    await tester.tap(_key('account.chatGpt.header'));
    await tester.pumpAndSettle();
    expect(chatGpt.details, 1);
    expect(chatGpt.pendingSignIn, isNull);
    // The pill still signs in directly.
    await tester.tap(_key('account.chatGpt.signin'));
    await tester.pump();
    expect(chatGpt.pendingSignIn, isNotNull);
    chatGpt.cancelSignIn();
    await tester.pumpAndSettle();
  });

  testWidgets('signed in elsewhere offers 使用; the header opens details', (
    tester,
  ) async {
    final openRouter = _Service(
      AccountRoute.openRouter,
      phase: LoginPhase.signedIn,
    );
    final reports = await _pump(tester, [openRouter]);
    expect(_status(tester, 'openRouter'), '已登录');
    await tester.tap(_key('account.openRouter.header'));
    await tester.pumpAndSettle();
    expect(openRouter.details, 1);
    await tester.tap(_key('account.openRouter.use'));
    await tester.pumpAndSettle();
    expect(openRouter.uses, 1);
    expect(_status(tester, 'openRouter'), '正在使用');
    expect(reports.last, AccountRoute.openRouter);
  });

  testWidgets('the model row offers suggestions first, then every model', (
    tester,
  ) async {
    final openRouter = _Service(
      AccountRoute.openRouter,
      phase: LoginPhase.inUse,
      model: 'default-model',
    );
    await _pump(tester, [openRouter]);
    await tester.tap(_key('account.openRouter.model'));
    await tester.pumpAndSettle();
    expect(find.text('推荐'), findsOneWidget);
    expect(find.text('全部模型'), findsOneWidget);
    expect(find.text('Two'), findsNWidgets(2));
    await tester.tap(find.text('Three'));
    await tester.pumpAndSettle();
    expect(openRouter.chosen, ['c/three']);
    expect(find.text('c/three'), findsOneWidget);
  });

  group('OpenRouter details', () {
    testWidgets('signing out asks once more before the key goes', (
      tester,
    ) async {
      final service = _DetailService();
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => service.openDetails(context, 'zh'),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(_key('account.detail.model'), findsOneWidget);
      await tester.tap(_key('account.detail.signout'));
      await tester.pumpAndSettle();
      expect(find.textContaining('密钥会删除'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(service.signOuts, 0);
      await tester.tap(_key('account.detail.signout'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('退出 OpenRouter').last);
      await tester.pumpAndSettle();
      expect(service.signOuts, 1);
      // The details page closes once signed out.
      expect(find.text('open'), findsOneWidget);
    });

    Future<void> openDetails(
      WidgetTester tester,
      _DetailService service,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => service.openDetails(context, 'zh'),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('an unreadable account shows a retry, not a signed-out page', (
      tester,
    ) async {
      final service = _DetailService()..statusFailure = StateError('keychain');
      await openDetails(tester, service);
      expect(_key('account.detail.retry'), findsOneWidget);
      expect(_key('account.detail.model'), findsNothing);
      // Nothing destructive is offered over a state that couldn't be read.
      expect(_key('account.detail.signout'), findsNothing);
      expect(find.text('暂时无法读取账号信息，请稍后重试。'), findsOneWidget);
      service.statusFailure = null;
      await tester.tap(_key('account.detail.retry'));
      await tester.pumpAndSettle();
      expect(_key('account.detail.retry'), findsNothing);
      expect(_key('account.detail.model'), findsOneWidget);
      expect(find.text('暂时无法读取账号信息，请稍后重试。'), findsNothing);
    });

    testWidgets('an empty model list says so instead of an empty sheet', (
      tester,
    ) async {
      final service = _DetailService()
        ..modelList = const LoginModels([], recommended: []);
      await openDetails(tester, service);
      await tester.tap(_key('account.detail.model'));
      await tester.pumpAndSettle();
      expect(find.text('暂时读不到模型列表，请重试。'), findsOneWidget);
      expect(find.text('全部模型'), findsNothing);
      // The old message goes as soon as the next try starts.
      service.modelList = const LoginModels([('a', 'A')]);
      await tester.tap(_key('account.detail.model'));
      await tester.pumpAndSettle();
      expect(find.text('全部模型'), findsOneWidget);
      expect(find.text('暂时读不到模型列表，请重试。'), findsNothing);
    });
  });

  group('segments', () {
    testWidgets('three segments, the first is 账号登录; an OpenRouter route '
        'opens there', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showModelSettingsEditor(
                context,
                _Backend(),
                language: 'zh',
                accounts: (context, _) => const Text('account-panel'),
                accountInUse: AccountRoute.openRouter,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('账号登录'), findsOneWidget);
      expect(find.text('API 密钥'), findsOneWidget);
      expect(find.text('ChatGPT 订阅'), findsNothing);
      expect(find.text('account-panel'), findsOneWidget);
      // OpenRouter rides on an API key, but it is no ChatGPT caption.
      await tester.tap(find.text('API 密钥'));
      await tester.pumpAndSettle();
      expect(find.textContaining('ChatGPT 订阅'), findsNothing);
    });

    testWidgets('an OpenRouter sign-in rereads the untouched API form', (
      tester,
    ) async {
      final backend = _Backend();
      ValueChanged<AccountRoute?>? report;
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showModelSettingsEditor(
                context,
                backend,
                language: 'en',
                accounts: (context, onInUse) {
                  report = onInUse;
                  return const Text('account-panel');
                },
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(backend.loads, 1);
      report!(AccountRoute.openRouter);
      await tester.pumpAndSettle();
      expect(backend.loads, 2);
      // A new model on the account page is read again too, so saving the
      // API form never puts the older one back.
      report!(AccountRoute.openRouter);
      await tester.pumpAndSettle();
      expect(backend.loads, 3);
      expect(
        tester.widget<TextField>(_key('model.name')).controller!.text,
        'openai/gpt-4.1-mini',
      );
    });
  });
}

class _Backend extends ModelSettingsBackend {
  var loads = 0;
  @override
  Future<ModelSettingsView> load() async {
    loads++;
    return ModelSettingsView(
      providerId: 'openrouter',
      endpoint: openRouterEndpoint,
      model: loads == 1 ? 'old-model' : 'openai/gpt-4.1-mini',
      providers: const [],
      customEndpoint: false,
      modelDiscovery: false,
    );
  }

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) async => true;

  @override
  Future<void> save(ModelSettingsInput input) async {}
}

class _Native implements LocalAgent {
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {}
}

class _DetailService extends OpenRouterLogin {
  _DetailService() : super(OpenRouterAccount(ModelSettings(native: _Native())));
  var signOuts = 0;
  Object? statusFailure;
  LoginModels modelList = const LoginModels([('a', 'A')]);

  @override
  Future<LoginStatus> status() async {
    if (statusFailure case final failure?) throw failure;
    return const LoginStatus(LoginPhase.inUse, model: 'openai/gpt-4.1-mini');
  }

  @override
  Future<LoginModels> models() async => modelList;

  @override
  Future<void> signOut() async => signOuts++;
}

void _planTests() {
  testWidgets('a device sign-in shows its code to copy and its page again', (
    tester,
  ) async {
    final kimi = _CodeService();
    await _pump(tester, [kimi, _Service(AccountRoute.openRouter)]);
    await tester.tap(_key('account.kimiCode.signin'));
    await tester.pump();
    expect(_status(tester, 'kimiCode'), '在打开的页面上确认这串代码…');
    expect(find.text('ABCD-1234'), findsOneWidget);
    expect(_key('account.kimiCode.copy'), findsOneWidget);
    await tester.tap(_key('account.kimiCode.reopen'));
    expect(kimi.reopened, 1);
    kimi.pendingSignIn!.complete();
    await tester.pumpAndSettle();
    expect(find.text('ABCD-1234'), findsNothing);
    expect(_status(tester, 'kimiCode'), '正在使用');
  });

  test('the China services lead for Chinese readers only', () {
    final services = [
      for (final route in AccountRoute.values) _Service(route),
    ];
    expect(
      orderedLoginServices(services, 'zh').map((s) => s.route),
      [
        AccountRoute.kimiCode,
        AccountRoute.deepSeek,
        AccountRoute.chatGpt,
        AccountRoute.openRouter,
      ],
    );
    expect(
      orderedLoginServices(services, 'en').map((s) => s.route),
      [
        AccountRoute.chatGpt,
        AccountRoute.openRouter,
        AccountRoute.kimiCode,
        AccountRoute.deepSeek,
      ],
    );
  });

  group('plan accounts', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      SpaceStorage.active = null;
    });

    test('a saved account is in use, signed in, then signed out', () async {
      final settings = ModelSettings(native: _Native());
      final accounts = SubscriptionAccounts(settings);
      final deepSeek = PlanAccountLogin.deepSeek(accounts);
      final kimi = PlanAccountLogin.kimi(accounts);
      expect((await deepSeek.status()).phase, LoginPhase.signedOut);
      await settings.save(
        endpoint: kimiCodeEndpoint,
        model: 'kimi-for-coding',
        key: 'kimi-token',
        auth: CredentialAuth.kimiAccount,
      );
      await settings.save(
        endpoint: 'https://api.deepseek.com/v1',
        model: 'deepseek-flash',
        key: 'dsh-token',
        auth: CredentialAuth.deepSeekAccount,
      );
      final inUse = await deepSeek.status();
      expect(inUse.phase, LoginPhase.inUse);
      expect(inUse.model, 'deepseek-flash');
      expect((await kimi.status()).phase, LoginPhase.signedIn);
      // Switching back keeps Kimi's own key and its usual model.
      await kimi.use();
      expect((await kimi.status()).model, 'kimi-for-coding');
      expect((await settings.read())!.key, 'kimi-token');
      await deepSeek.chooseModel('deepseek-v4-pro');
      expect((await deepSeek.status()).model, 'deepseek-v4-pro');
      expect((await deepSeek.models()).all.map((m) => m.$1), [
        'deepseek-flash',
        'deepseek-v4-pro',
      ]);
      await deepSeek.signOut();
      expect((await deepSeek.status()).phase, LoginPhase.signedOut);
      expect(await settings.read(), isNull);
      expect((await kimi.status()).phase, LoginPhase.signedIn);
    });
  });
}
