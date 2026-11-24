// Drives the real native browser host and page script on a device or
// simulator against a page this test serves on loopback:
//   flutter test integration_test/browser_port_test.dart -d <device>
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nova_mobile/browser/browser_policy.dart';
import 'package:nova_mobile/browser/browser_port.dart';
import 'package:nova_mobile/browser/browser_session.dart';
import 'package:nova_mobile/browser/browser_view_state.dart';
import 'package:nova_mobile/browser/channel_browser_port.dart';
import 'package:nova_mobile/browser/page_snapshot.dart';
import 'package:nova_mobile/browser/snapshot_item.dart';

const _page = '''
<!doctype html><html><head><meta name="viewport" content="width=device-width">
<title>Fixture shop</title></head><body style="font:16px sans-serif">
<h1 id="h">Fixture shop</h1>
<a href="/orders">Orders</a>
<form action="/search" method="get" role="search">
  <input type="search" name="q" aria-label="Search">
  <button type="submit">Search</button>
</form>
<button id="more" onclick="document.getElementById('h').textContent='Loaded more'">Show more</button>
<form action="/login" method="post">
  <input type="text" name="user" aria-label="Email">
  <input type="password" name="pw" aria-label="Password" value="hunter2">
  <button type="submit">Sign in</button>
</form>
<select aria-label="Expiry month"><option>January</option><option selected>Novembre</option></select>
<div contenteditable="true" aria-label="Verification code">424242</div>
<button onclick="location.href='http://10.0.0.1/router'">Go local</button>
<div style="position:relative;height:40px"><input id="kw" type="search" style="width:200px;height:36px">
<label for="kw" style="position:absolute;left:0;top:0;width:200px;height:36px">Keyword</label></div>
<div style="height:2400px">Long page</div><p>Bottom text</p>
</body></html>''';

/// The fixture lives on loopback, which the real policy rightly refuses.
class _LoopbackPolicy extends BrowserPolicy {
  const _LoopbackPolicy();
  @override
  BrowserDecision navigation(Uri target, BrowserTaskContext context) =>
      const BrowserDecision(BrowserVerdict.allow);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  late String base;
  final port = ChannelBrowserPort(allowLoopback: true);
  final requests = <String>[];

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      requests.add('${request.method} ${request.uri}');
      request.response.headers.contentType = ContentType.html;
      request.response.write(
        request.uri.path == '/'
            ? _page
            : '<title>${request.uri.path}</title><p>Page ${request.uri}</p>',
      );
      await request.response.close();
    });
    await port.open(
      pageScript: await rootBundle.loadString('assets/browser/page.js'),
    );
  });
  tearDownAll(() async {
    await port.close();
    await server.close(force: true);
  });

  Future<PageSnapshot> tree() async =>
      PageSnapshot.parse(await port.page('tree'));
  SnapshotItem named(PageSnapshot snapshot, String name) =>
      snapshot.items.firstWhere((item) => item.name == name);

  testWidgets('host and page script: observe, tap, type, read', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final nav = await port.navigate('$base/');
    expect(nav['loaded'], true, reason: '$nav');

    var snapshot = await tree();
    expect(snapshot.title, 'Fixture shop');
    debugPrint(snapshot.render());
    expect(named(snapshot, 'Orders').role, 'link');
    expect(named(snapshot, 'Search').role, anyOf('searchbox', 'button'));
    final password = named(snapshot, 'Password');
    expect(password.sensitive, true);
    expect(password.value, isNull);
    expect(password.length, 7);
    expect(named(snapshot, 'Sign in').submit, true);
    expect(snapshot.render(), isNot(contains('hunter2')));
    // Selects and editable regions that hold a secret are treated alike.
    for (final name in ['Expiry month', 'Verification code']) {
      expect(named(snapshot, name).sensitive, true, reason: name);
      expect(named(snapshot, name).value, isNull, reason: name);
    }
    expect(snapshot.render(), isNot(contains('Novembre')));
    // A label laid over its own field does not hide the field.
    expect(named(snapshot, 'Keyword').role, 'searchbox');
    expect(snapshot.render(), isNot(contains('424242')));

    // A real tap runs the page's own click handler.
    final more = named(snapshot, 'Show more');
    final before = await port.page('mark');
    final hit = await port.page('reveal', [snapshot.id, more.index]) as Map;
    expect(hit['status'], 'hit', reason: '$hit');
    await port.tap((hit['x'] as num).toDouble(), (hit['y'] as num).toDouble());
    await Future<void>.delayed(const Duration(milliseconds: 600));
    final read = await port.page('read', [4000, 0]) as Map;
    expect(read['text'], contains('Loaded more'));
    expect(read['text'], isNot(contains('hunter2')));
    expect(read['text'], isNot(contains('424242')));
    expect(await port.page('mark'), isNot(before));

    // Typed text lands in the focused field.
    snapshot = await tree();
    final email = named(snapshot, 'Email');
    final focused = await port.page('focus', [snapshot.id, email.index]) as Map;
    if (focused['ok'] != true) {
      final at = await port.page('reveal', [snapshot.id, email.index]) as Map;
      await port.tap((at['x'] as num).toDouble(), (at['y'] as num).toDouble());
    }
    await port.insertText('me@example.com');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final value = await port.page('value', [snapshot.id, email.index]) as Map;
    expect(value['value'], 'me@example.com');
    await port.page('blur');
    final secret =
        await port.page('value', [snapshot.id, password.index]) as Map;
    expect(secret.containsKey('value'), false);

    // Scrolling moves the page.
    await port.scroll(180, 300, 0, 600);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect((await tree()).scrollY, greaterThan(0));

    // Frames arrive while someone listens.
    final frame = await port.frames.first.timeout(const Duration(seconds: 5));
    expect(frame.jpeg.length, greaterThan(500));
    expect(frame.width, greaterThan(0));

    // Schemes other than http(s) never load.
    try {
      final refused = await port.navigate('file:///etc/hosts');
      expect(refused['loaded'], false, reason: '$refused');
    } on BrowserPortException catch (error) {
      expect(error.code, 'invalid_argument');
    }

    // Nor does anything on the local network, asked for or page-initiated.
    await expectLater(
      port.navigate('http://192.168.0.1/'),
      throwsA(
        isA<BrowserPortException>().having(
          (error) => error.code,
          'code',
          'invalid_argument',
        ),
      ),
    );
    await port.navigate('$base/');
    snapshot = await tree();
    final local = named(snapshot, 'Go local');
    final spot = await port.page('reveal', [snapshot.id, local.index]) as Map;
    await port.tap(
      (spot['x'] as num).toDouble(),
      (spot['y'] as num).toDouble(),
    );
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect((await port.state())['url'], startsWith(base));

    expect(await port.sites(), isA<List<String>>());
    await port.setTakeover(true);
    await port.setTakeover(false);
  });

  testWidgets('session: search submits freely, sign-in waits for the user', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final session = BrowserSession(
      port: port,
      policy: const _LoopbackPolicy(),
      confirmTimeout: const Duration(seconds: 3),
    );
    final ask = 'look at $base/ for me';
    final opened = await session.run('browser.navigate', {
      'url': '$base/',
    }, userUtterance: ask);
    expect(opened['loaded'], true, reason: '$opened');
    final id = opened['snapshot_id'] as String;
    final snapshot = PageSnapshot.parse(await port.page('tree'));
    final search = snapshot.items.firstWhere(
      (item) => item.role == 'searchbox',
    );

    requests.clear();
    final typed = await session.run('browser.type', {
      'ref': search.ref,
      'snapshot_id': id,
      'text': 'shoes',
      'press_enter': true,
    });
    expect(typed['typed'], true, reason: '$typed');
    expect(requests, contains('GET /search?q=shoes'), reason: '$typed');

    final back = await session.run('browser.back', {});
    expect(back['url'], '$base/');
    // Only what is in view is listed; like the model, scroll when the
    // control is below the fold.
    var page = back;
    var again = PageSnapshot.parse(await port.page('tree'));
    if (!again.items.any((item) => item.name == 'Sign in')) {
      page = await session.run('browser.scroll', {'direction': 'down'});
      again = PageSnapshot.parse(await port.page('tree'));
    }
    final signIn = again.items.firstWhere((item) => item.name == 'Sign in');
    requests.clear();
    final denied = await session.run('browser.tap', {
      'ref': signIn.ref,
      'snapshot_id': page['snapshot_id'],
    });
    expect(session.view.phase, BrowserPhase.working);
    expect(denied['reason'], 'denied_by_user', reason: '$denied');
    expect(requests.where((r) => r.startsWith('POST')), isEmpty);
    session.rest();
  });
}
