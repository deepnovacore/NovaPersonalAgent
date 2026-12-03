import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/browser/browser_session.dart';
import 'package:nova_mobile/browser/browser_view_state.dart';
import 'support/fake_browser_port.dart';

/// A port whose page script answers from a fixed element list.
class _Page extends FakeBrowserPort {
  int snapshots = 0, mutations = 0;
  String typed = '';
  Map<String, dynamic>? barrier;

  /// Answers that replace the defaults, by page function.
  final answers = <String, Map<String, dynamic>>{};

  /// Runs when the page function is called, before it answers.
  final during = <String, void Function()>{};

  /// Where the next tap takes the page.
  String? landOnTap, _landed;

  @override
  Future<Map<String, dynamic>> state() async => {
    ...await super.state(),
    'url': ?_landed,
  };

  static const items = [
    {
      'i': 1,
      'role': 'link',
      'name': 'Orders',
      'x': 0,
      'y': 0,
      'w': 80,
      'h': 20,
      'href': 'https://shop.example.com/orders',
    },
    {
      'i': 2,
      'role': 'searchbox',
      'name': 'Search',
      'x': 0,
      'y': 40,
      'w': 200,
      'h': 30,
      'in_form': true,
      'form': 1,
    },
    {
      'i': 3,
      'role': 'button',
      'name': 'Place order',
      'x': 0,
      'y': 90,
      'w': 90,
      'h': 40,
      'submit': true,
      'in_form': true,
      'form': 2,
    },
    {
      'i': 4,
      'role': 'textbox',
      'name': 'Password',
      'x': 0,
      'y': 140,
      'w': 200,
      'h': 30,
      'sensitive': true,
      'length': 0,
      'in_form': true,
      'form': 2,
    },
  ];

  @override
  Future<Object?> page(String function, [List<Object?> args = const []]) async {
    calls.add('page:$function');
    during[function]?.call();
    final url = (await state())['url'];
    if (answers[function] != null) return answers[function];
    return switch (function) {
      'tree' => {
        'snapshot': 's${++snapshots}',
        'url': url,
        'title': 'Shop',
        'viewport': {'w': 390, 'h': 760},
        'scroll': {'y': 0, 'max': 2000},
        'truncated': false,
        'items': items,
      },
      'reveal' || 'resolve' => {'status': 'hit', 'x': 10, 'y': 20},
      'focus' => {'ok': true, 'sensitive': false},
      'clear' => {'ok': true},
      'value' => {'length': typed.length, 'value': typed},
      'mark' => {'url': url, 'mutations': mutations, 'hash': 0},
      'barrier' => barrier ?? {'frames': [], 'sample': 'A normal shop page.'},
      'read' => {'text': 'Order 1', 'total': 7, 'next_offset': null},
      _ => null,
    };
  }

  @override
  Future<void> tap(double x, double y) async {
    _landed = landOnTap;
    mutations++;
    return super.tap(x, y);
  }

  @override
  Future<void> insertText(String text) async {
    typed = text;
    mutations++;
    return super.insertText(text);
  }
}

void main() {
  late _Page port;
  late BrowserSession session;
  var foreground = true;

  setUp(() {
    foreground = true;
    port = _Page();
    session = BrowserSession(
      port: port,
      loadScript: () async => '(function(){})',
      foreground: () => foreground,
      settle: Duration.zero,
      confirmTimeout: const Duration(milliseconds: 200),
      handoverTimeout: const Duration(milliseconds: 200),
    );
  });
  tearDown(() => session.dispose());

  const ask = 'check my orders on https://shop.example.com';
  Future<Map<String, dynamic>> open() => session.run('browser.navigate', {
    'url': 'https://shop.example.com/',
  }, userUtterance: ask);

  /// Waits until the session parks on the user.
  Future<void> until(BrowserPhase phase) async {
    for (var i = 0; i < 100 && session.view.phase != phase; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(session.view.phase, phase);
  }

  test('a site the user named opens without asking', () async {
    final result = await open();
    expect(result['loaded'], true);
    expect(result['snapshot_id'], 's1');
    expect(result['elements'], contains('@e3'));
    expect(session.view.host, 'shop.example.com');
    expect(session.view.phase, BrowserPhase.working);
  });

  test('a new site waits for the user and respects a denial', () async {
    await open();
    final pending = session.run('browser.navigate', {
      'url': 'https://elsewhere.example.net/collect',
    }, userUtterance: ask);
    await until(BrowserPhase.needsConfirm);
    expect(session.view.confirm!.kind, 'new_site');
    session.view.onDeny!();
    expect((await pending)['reason'], 'denied_by_user');
    expect(port.calls, isNot(contains(startsWith('navigate:https://else'))));
  });

  test('a new site loads once allowed', () async {
    await open();
    final pending = session.run('browser.navigate', {
      'url': 'https://elsewhere.example.net/',
    }, userUtterance: ask);
    await until(BrowserPhase.needsConfirm);
    session.view.onAllowOnce!();
    expect((await pending)['loaded'], true);
  });

  test('an unanswered confirmation counts as a denial', () async {
    await open();
    final result = await session.run('browser.tap', {
      'ref': '@e3',
      'snapshot_id': 's1',
    });
    expect(result['reason'], 'denied_by_user');
    expect(port.calls, isNot(contains(startsWith('tap:'))));
  });

  test('a link is tapped without asking; a submit control asks', () async {
    await open();
    final link = await session.run('browser.tap', {
      'ref': '@e1',
      'snapshot_id': 's1',
    });
    expect(link['changed'], true);
    expect(port.calls, contains('tap:10.0,20.0'));
    final pending = session.run('browser.tap', {
      'ref': '@e3',
      'snapshot_id': 's1',
    });
    await until(BrowserPhase.needsConfirm);
    expect(session.view.confirm!.kind, 'submit');
    expect(session.view.confirm!.host, 'shop.example.com');
    session.view.onAllowOnce!();
    expect((await pending)['changed'], true);
  });

  test('typing into a search box does not ask', () async {
    await open();
    final result = await session.run('browser.type', {
      'ref': '@e2',
      'snapshot_id': 's1',
      'text': 'shoes',
      'press_enter': true,
    });
    expect(result['typed'], true);
    expect(port.calls, containsAll(['insertText', 'key:enter']));
  });

  test('a sensitive field goes to the user and is never typed', () async {
    await open();
    final pending = session.run('browser.type', {
      'ref': '@e4',
      'snapshot_id': 's1',
      'text': 'hunter2',
    });
    await until(BrowserPhase.needsUser);
    expect(session.view.handoverReason, 'sensitive_field');
    session.view.onTakeOver!();
    await until(BrowserPhase.takenOver);
    expect(port.takeover, true);
    session.view.onFinishTakeover!();
    final result = await pending;
    expect(result['resumed'], true);
    expect(port.takeover, false);
    expect(port.calls, isNot(contains('insertText')));
  });

  test(
    'a control that became a submit since the snapshot is not tapped',
    () async {
      await open();
      port.answers['reveal'] = {
        'status': 'hit',
        'x': 10,
        'y': 20,
        'submit': true,
      };
      final result = await session.run('browser.tap', {
        'ref': '@e1',
        'snapshot_id': 's1',
      });
      expect(result['reason'], 'ref_expired');
      expect(port.calls, isNot(contains(startsWith('tap:'))));
    },
  );

  test('a field that became sensitive goes to the user untyped', () async {
    await open();
    port.answers['focus'] = {'ok': true, 'sensitive': true};
    final pending = session.run('browser.type', {
      'ref': '@e2',
      'snapshot_id': 's1',
      'text': 'shoes',
    });
    await until(BrowserPhase.needsUser);
    expect(session.view.handoverReason, 'sensitive_field');
    session.stop();
    await pending;
    expect(port.calls, isNot(contains('insertText')));
  });

  test(
    'nothing is typed unless the field holds the focus and cleared',
    () async {
      await open();
      port.answers['focus'] = {'ok': false, 'sensitive': false};
      final args = {'ref': '@e2', 'snapshot_id': 's1', 'text': 'shoes'};
      expect(
        (await session.run('browser.type', args))['reason'],
        'not_editable',
      );
      port.answers['focus'] = {'ok': true, 'sensitive': false};
      port.answers['clear'] = {'ok': false, 'reason': 'sensitive'};
      expect(
        (await session.run('browser.type', args))['reason'],
        'not_editable',
      );
      expect(port.calls, isNot(contains('insertText')));
    },
  );

  test('stop during a call keeps the input from the page', () async {
    await open();
    port.during['reveal'] = session.stop;
    final result = await session.run('browser.tap', {
      'ref': '@e1',
      'snapshot_id': 's1',
    });
    expect(result['reason'], 'stopped');
    expect(port.calls, contains('cancelInput'));
    expect(port.calls, isNot(contains(startsWith('tap:'))));
  });

  test('taking over mid-call ends it and holds the agent off', () async {
    await open();
    port.during['reveal'] = () => session.view.onTakeOver!();
    final tap = {'ref': '@e1', 'snapshot_id': 's1'};
    expect((await session.run('browser.tap', tap))['reason'], 'stopped');
    expect(port.calls, isNot(contains(startsWith('tap:'))));
    port.during.clear();
    await until(BrowserPhase.takenOver);
    expect((await session.run('browser.tap', tap))['reason'], 'handed_to_user');
    session.view.onFinishTakeover!();
    expect(port.takeover, false);
    expect((await session.run('browser.tap', tap))['changed'], true);
  });

  test('a tap that lands on a local address is left and not shown', () async {
    await open();
    port.landOnTap = 'http://192.168.1.1/admin';
    final result = await session.run('browser.tap', {
      'ref': '@e1',
      'snapshot_id': 's1',
    });
    expect(result['reason'], 'unsafe_url');
    expect(result.containsKey('elements'), false);
    expect(port.calls, contains('back'));
  });

  test('a new turn asks again, even for the same words', () async {
    Future<Map<String, dynamic>> go(String turn) => session.run(
      'browser.navigate',
      {'url': 'https://elsewhere.example.net/'},
      userUtterance: ask,
      turnId: turn,
    );
    final first = go('t1');
    await until(BrowserPhase.needsConfirm);
    session.view.onAllowOnce!();
    expect((await first)['loaded'], true);
    // Visited in this turn: no question.
    expect((await go('t1'))['loaded'], true);
    final next = go('t2');
    await until(BrowserPhase.needsConfirm);
    session.view.onDeny!();
    expect((await next)['reason'], 'denied_by_user');
  });

  test('an unknown ref asks for a fresh snapshot', () async {
    await open();
    final result = await session.run('browser.tap', {
      'ref': '@e9',
      'snapshot_id': 's1',
    });
    expect(result['reason'], 'ref_expired');
  });

  test('stop ends a pending wait', () async {
    await open();
    var cancelled = false;
    session.onUserStop = () => cancelled = true;
    final pending = session.run('browser.hand_to_user', {'reason': 'sign in'});
    await until(BrowserPhase.needsUser);
    session.view.onStop!();
    expect((await pending)['reason'], 'stopped');
    expect(cancelled, true);
  });

  test('a challenge page is reported, not worked around', () async {
    port.barrier = {
      'frames': ['challenges.cloudflare.com'],
      'sample': 'Verify you are human',
    };
    final result = await open();
    expect(result['status'], 'failed');
    expect(result['reason'], anyOf('captcha', 'access_blocked'));
  });

  test('nothing runs while the app is in the background', () async {
    foreground = false;
    expect((await open())['reason'], 'app_in_background');
    expect(port.opened, false);
  });

  test('rest hides the picture', () async {
    await open();
    session.rest();
    expect(session.view.phase, BrowserPhase.idle);
  });

  test('a page opened for the user stays until they close it', () async {
    final held = BrowserSession(
      port: port,
      loadScript: () async => '(function(){})',
      foreground: () => true,
      settle: Duration.zero,
      restAfter: const Duration(milliseconds: 20),
    );
    addTearDown(held.dispose);
    expect(await held.openForUser('http://localhost:8000/'), true);
    for (var i = 0; i < 100 && held.view.phase != BrowserPhase.takenOver; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(held.view.phase, BrowserPhase.takenOver);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(held.view.phase, BrowserPhase.takenOver);
  });
}
