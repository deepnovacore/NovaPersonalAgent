import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/browser/browser_overlay.dart';
import 'package:nova_mobile/browser/browser_takeover_page.dart';
import 'package:nova_mobile/browser/browser_view_state.dart';
import 'support/fake_browser_port.dart';
import 'package:nova_mobile/ui/browser_confirm_strip.dart';
import 'package:nova_mobile/ui/browser_logins_page.dart';
import 'package:nova_mobile/ui/browser_pip.dart';
import 'package:nova_mobile/ui/theme.dart';

Widget _app(Widget child, {bool reduced = false}) => MaterialApp(
  theme: novaTheme(),
  home: MediaQuery(
    data: MediaQueryData(
      size: const Size(390, 844),
      disableAnimations: reduced,
    ),
    child: Scaffold(body: child),
  ),
);

({BrowserViewState state, List<String> calls}) _state(
  BrowserPhase phase, {
  BrowserConfirm? confirm,
  String? reason,
}) {
  final calls = <String>[];
  final state = BrowserViewState()
    ..onAllowOnce = (() => calls.add('allow'))
    ..onDeny = (() => calls.add('deny'))
    ..onTakeOver = (() => calls.add('takeOver'))
    ..onFinishTakeover = (() => calls.add('finish'))
    ..onStop = (() => calls.add('stop'))
    ..update(
      phase: phase,
      host: 'example.com',
      confirm: confirm,
      handoverReason: reason,
    );
  return (state: state, calls: calls);
}

Widget _pip(BrowserViewState state, {String language = 'en'}) => Stack(
  children: [
    Positioned.fill(
      child: BrowserPip(state: state, language: language),
    ),
  ],
);

const _submit = BrowserConfirm(
  kind: 'submit',
  host: 'example.com',
  label: 'Place order',
);

void main() {
  testWidgets('PiP is absent when idle and when taken over', (tester) async {
    final s = _state(BrowserPhase.idle);
    await tester.pumpWidget(_app(_pip(s.state)));
    expect(find.byKey(const ValueKey('browser-pip-working')), findsNothing);
    s.state.update(phase: BrowserPhase.takenOver);
    await tester.pump();
    expect(find.byKey(const ValueKey('browser-pip-working')), findsNothing);
    expect(find.byKey(const ValueKey('browser-pip-needs-you')), findsNothing);
  });

  testWidgets('working PiP is collapsed with the host and expands on tap', (
    tester,
  ) async {
    final s = _state(BrowserPhase.working);
    await tester.pumpWidget(_app(_pip(s.state)));
    expect(find.byKey(const ValueKey('browser-pip-working')), findsOneWidget);
    expect(find.text('example.com'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('browser-pip-placeholder')),
      findsOneWidget,
    );
    expect(find.text('Take over'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('browser-pip-working')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take over'));
    await tester.tap(find.byKey(const ValueKey('browser-pip-stop')));
    expect(s.calls, ['takeOver', 'stop']);
    await tester.tap(find.byKey(const ValueKey('browser-pip-collapse')));
    await tester.pumpAndSettle();
    expect(find.text('Take over'), findsNothing);
  });

  testWidgets('needing the user auto-expands with the orange border', (
    tester,
  ) async {
    final s = _state(BrowserPhase.working);
    await tester.pumpWidget(_app(_pip(s.state)));
    s.state.update(phase: BrowserPhase.needsConfirm, confirm: _submit);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('browser-pip-needs-you')), findsOneWidget);
    expect(find.text('Take over'), findsOneWidget);
    expect(find.byKey(const ValueKey('browser-pip-stop')), findsOneWidget);
    s.state.update(phase: BrowserPhase.needsUser, clearConfirm: true);
    await tester.pump();
    expect(find.byKey(const ValueKey('browser-pip-needs-you')), findsOneWidget);
    s.state.update(phase: BrowserPhase.idle);
    await tester.pump();
    expect(find.byKey(const ValueKey('browser-pip-needs-you')), findsNothing);
  });

  testWidgets('a new-site question keeps the picture small', (tester) async {
    final s = _state(BrowserPhase.working);
    await tester.pumpWidget(_app(_pip(s.state)));
    s.state.update(
      phase: BrowserPhase.needsConfirm,
      confirm: const BrowserConfirm(
        kind: 'new_site',
        host: 'example.com',
        label: 'example.com',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('browser-pip-needs-you')), findsOneWidget);
    expect(find.byKey(const ValueKey('browser-pip-stop')), findsNothing);
  });

  testWidgets('a picture that grew for a question shrinks once answered', (
    tester,
  ) async {
    final s = _state(BrowserPhase.working);
    await tester.pumpWidget(_app(_pip(s.state)));
    s.state.update(phase: BrowserPhase.needsConfirm, confirm: _submit);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('browser-pip-stop')), findsOneWidget);
    s.state.update(phase: BrowserPhase.working, clearConfirm: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('browser-pip-stop')), findsNothing);
  });

  testWidgets('a picture the user enlarged stays enlarged', (tester) async {
    final s = _state(BrowserPhase.working);
    await tester.pumpWidget(_app(_pip(s.state)));
    await tester.tap(find.byKey(const ValueKey('browser-pip-working')));
    await tester.pump(const Duration(milliseconds: 300));
    s.state.update(phase: BrowserPhase.needsConfirm, confirm: _submit);
    await tester.pump();
    s.state.update(phase: BrowserPhase.working, clearConfirm: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('browser-pip-stop')), findsOneWidget);
  });

  testWidgets('a thrown PiP caught mid-snap stays under the finger', (
    tester,
  ) async {
    final s = _state(BrowserPhase.working);
    await tester.pumpWidget(_app(_pip(s.state)));
    await tester.pumpAndSettle();
    final pip = find.byKey(const ValueKey('browser-pip-working'));
    await tester.fling(pip, const Offset(-120, -250), 1500);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    final caught = tester.getRect(pip);
    final gesture = await tester.startGesture(caught.center);
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    final held = tester.getRect(pip);
    expect((held.top - caught.top).abs(), lessThan(2));
    expect((held.left - caught.left).abs(), lessThan(24));
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('reduced motion keeps the needs-you border still', (
    tester,
  ) async {
    final s = _state(BrowserPhase.needsUser, reason: 'sign_in');
    await tester.pumpWidget(_app(_pip(s.state), reduced: true));
    // With animations on this would never settle: the border breathes.
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('browser-pip-needs-you')), findsOneWidget);
  });

  test('confirm sentences per kind in zh and en', () {
    String both(String kind, String host, String label, String language) =>
        browserConfirmSentence(
          BrowserConfirm(kind: kind, host: host, label: label),
          language,
        );
    expect(
      both('submit', 'example.com', 'Place order', 'zh'),
      '在 example.com 提交「Place order」？',
    );
    expect(
      both('submit', 'example.com', 'Place order', 'en'),
      'Submit “Place order” on example.com?',
    );
    expect(both('new_site', 'example.net', '', 'zh'), '打开新网站 example.net？');
    expect(
      both('new_site', 'example.net', '', 'en'),
      'Open a new site, example.net?',
    );
    expect(
      both('long_query', 'example.net', '', 'zh'),
      '把一段较长的内容带到 example.net？',
    );
    expect(
      both('long_query', 'example.net', '', 'en'),
      'Send a long piece of text to example.net?',
    );
  });

  test('handover copy maps codes, keeps prose and falls back', () {
    expect(
      browserWaitingLine('sign_in', 'en'),
      'Nova is waiting for you: sign in on this page',
    );
    expect(browserWaitingLine('payment', 'zh'), 'Nova 在等你：由你来完成付款');
    expect(
      browserWaitingLine('Enter the code sent to you', 'en'),
      'Nova is waiting for you: Enter the code sent to you',
    );
    expect(
      browserWaitingLine('some_unknown_code', 'en'),
      'Nova is waiting for you: this step needs you',
    );
    expect(browserWaitingLine(null, 'zh'), 'Nova 在等你：需要你来处理这一步');
  });

  testWidgets('attention strip follows the phase and fires callbacks', (
    tester,
  ) async {
    final s = _state(BrowserPhase.working);
    await tester.pumpWidget(
      _app(BrowserAttentionStrip(state: s.state, language: 'zh')),
    );
    expect(find.byKey(const ValueKey('browser-confirm-strip')), findsNothing);
    s.state.update(phase: BrowserPhase.needsConfirm, confirm: _submit);
    await tester.pumpAndSettle();
    expect(find.text('在 example.com 提交「Place order」'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('approval.deny')));
    await tester.tap(find.byKey(const ValueKey('approval.allow')));
    expect(s.calls, ['deny', 'allow']);
    s.state.update(
      phase: BrowserPhase.needsUser,
      clearConfirm: true,
      handoverReason: 'sign_in',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('browser-confirm-strip')), findsNothing);
    expect(find.text('Nova 在等你：在这个页面登录'), findsOneWidget);
    await tester.tap(find.text('接管'));
    await tester.tap(find.text('停止'));
    expect(s.calls, ['deny', 'allow', 'takeOver', 'stop']);
    s.state.update(phase: BrowserPhase.working);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('browser-handover-strip')), findsNothing);
  });

  testWidgets('takeover page: done, back and cancel', (tester) async {
    final s = _state(BrowserPhase.takenOver, reason: 'sign_in');
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => BrowserTakeoverPage(
                    state: s.state,
                    language: 'en',
                    webView: const ColoredBox(color: Colors.white),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    await open();
    expect(find.byKey(const ValueKey('browser-takeover-host')), findsOneWidget);
    expect(
      find.text('Nova is waiting for you: sign in on this page'),
      findsOneWidget,
    );
    expect(
      find.text('What you type here is not shared with Nova'),
      findsOneWidget,
    );
    await tester.tap(find.text('Done, continue'));
    await tester.pumpAndSettle();
    expect(find.byType(BrowserTakeoverPage), findsNothing);
    expect(s.calls, ['finish']);

    await open();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await navigator.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(BrowserTakeoverPage), findsNothing);
    expect(s.calls, ['finish', 'finish']);

    await open();
    await tester.tap(find.text('Cancel task'));
    await tester.pumpAndSettle();
    expect(s.calls, ['finish', 'finish', 'stop']);
  });

  testWidgets(
    'finishing a takeover the overlay closes leaves the page beneath',
    (tester) async {
      final state = BrowserViewState();
      // As BrowserSession does when nobody waits: the phase changes at once.
      state.onFinishTakeover = () => state.update(phase: BrowserPhase.working);
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => Scaffold(
                    body: Stack(
                      children: [
                        const Center(child: Text('beneath')),
                        Positioned.fill(
                          child: BrowserOverlay(
                            state: state,
                            language: 'en',
                            webView: (_) =>
                                const ColoredBox(color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      state.update(phase: BrowserPhase.takenOver, host: 'example.com');
      await tester.pumpAndSettle();
      expect(find.byType(BrowserTakeoverPage), findsOneWidget);
      await tester.tap(find.text('Done, continue'));
      await tester.pumpAndSettle();
      expect(find.byType(BrowserTakeoverPage), findsNothing);
      expect(find.text('beneath'), findsOneWidget);
    },
  );

  testWidgets('logins page lists, signs out one and clears all', (
    tester,
  ) async {
    final port = FakeBrowserPort(
      sites: ['example.com', 'example.net', 'example.org'],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: BrowserLoginsPage(port: port, language: 'en'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Website sign-ins'), findsOneWidget);
    for (final host in ['example.com', 'example.net', 'example.org']) {
      expect(find.text(host), findsOneWidget);
    }
    expect(find.textContaining('this device only'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('browser-sign-out-example.net')),
    );
    await tester.pumpAndSettle();
    expect(find.text('example.net'), findsNothing);
    expect(port.calls, contains('clearSite:example.net'));
    await tester.tap(find.text('Clear all'));
    await tester.pumpAndSettle();
    // The action sheet repeats the label; the destructive action is the last.
    await tester.tap(find.text('Clear all').last);
    await tester.pumpAndSettle();
    expect(port.calls, contains('clearSite:*'));
    expect(find.text('No sites signed in yet.'), findsOneWidget);
  });

  testWidgets('logins page empty state in zh', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: BrowserLoginsPage(port: FakeBrowserPort()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('网站登录'), findsOneWidget);
    expect(find.text('还没有登录过网站。'), findsOneWidget);
    expect(find.textContaining('只保存在这台设备'), findsNothing);
  });
}
