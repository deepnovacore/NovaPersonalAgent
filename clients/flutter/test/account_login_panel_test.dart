import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/openrouter_account.dart';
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
  Future<void> openDetails(BuildContext context, String language) async =>
      details++;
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

  @override
  Future<LoginStatus> status() async =>
      const LoginStatus(LoginPhase.inUse, model: 'openai/gpt-4.1-mini');

  @override
  Future<void> signOut() async => signOuts++;
}
