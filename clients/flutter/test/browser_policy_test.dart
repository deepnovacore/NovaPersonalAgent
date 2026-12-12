import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/browser/browser_policy.dart';
import 'package:nova_mobile/browser/snapshot_item.dart';

SnapshotItem _it(
  int index,
  String role,
  String name, {
  int? form,
  bool submit = false,
  bool sensitive = false,
  bool? inForm,
  String? href,
}) => SnapshotItem(
  index: index,
  role: role,
  name: name,
  x: 0,
  y: 0,
  w: 10,
  h: 10,
  form: form,
  submit: submit,
  sensitive: sensitive,
  inForm: inForm ?? form != null,
  href: href,
);

void main() {
  const policy = BrowserPolicy();

  BrowserDecision go(String url, [BrowserTaskContext? context]) =>
      policy.navigation(Uri.parse(url), context ?? BrowserTaskContext());

  group('registrable host', () {
    test('reduces a host to its site', () {
      const cases = {
        'example.com': 'example.com',
        'www.example.com': 'example.com',
        'WWW.Example.COM.': 'example.com',
        'a.b.example.com': 'example.com',
        'shop.example.co.uk': 'example.co.uk',
        'www.example.com.cn': 'example.com.cn',
        'example.com.au': 'example.com.au',
        'a.example.co.jp': 'example.co.jp',
        'x.y.example.com.hk': 'example.com.hk',
        'example.com.tw': 'example.com.tw',
        'alice.github.io': 'alice.github.io',
        'docs.alice.github.io': 'alice.github.io',
        'co.uk': 'co.uk',
        'localhost': 'localhost',
        '93.184.216.34': '93.184.216.34',
        '[2606:2800:220:1::1]': '2606:2800:220:1::1',
      };
      cases.forEach((host, site) {
        expect(BrowserPolicy.registrableHost(host), site, reason: host);
      });
    });

    test('keeps sites under a shared suffix apart', () {
      expect(
        BrowserPolicy.registrableHost('alice.github.io'),
        isNot(BrowserPolicy.registrableHost('mallory.github.io')),
      );
      expect(
        BrowserPolicy.registrableHost('a.co.uk'),
        isNot(BrowserPolicy.registrableHost('b.co.uk')),
      );
    });
  });

  group('navigation: unsafe URLs', () {
    test('refuses non-http schemes, credentials and local targets', () {
      const urls = [
        'file:///etc/passwd',
        'ftp://example.com/',
        'javascript:alert(1)',
        'data:text/html,hi',
        'intent://scan/#Intent;scheme=zxing;end',
        'about:blank',
        'https://user:pass@example.com/',
        'https://user@example.com/',
        'http://LOCALHOST./',
        'http://app.localhost/',
        'http://printer.local/',
        'http://10.0.0.8/',
        'http://10.255.255.255:8443/',
        'http://172.16.0.1/',
        'http://192.168.1.1/',
        'http://169.254.169.254/latest/meta-data/',
        'http://100.64.0.1/',
        'http://0.0.0.0/',
        'http://[fe80::1]/',
        'http://[fd00::1]/',
        'http://[::ffff:10.0.0.1]/',
        'http://2130706433/',
        'http://0x7f.0.0.1/',
        'http://127.1/',
        'https:///path',
        'nova-file:///etc/passwd',
        'nova-file:///workspace/../etc/passwd',
        'nova-file://host/workspace/index.html',
        'nova-file:///workspace/index.html?x=1',
      ];
      for (final url in urls) {
        // Known to the turn, so only the URL itself can be the reason.
        final context = BrowserTaskContext()..noteUserText(url);
        final decision = go(url, context);
        expect(decision.verdict, BrowserVerdict.refuse, reason: url);
        expect(decision.code, 'unsafe_url', reason: url);
      }
    });

    test(
      'opens NearSide\'s own pages without asking: workspace and this device',
      () {
        for (final url in [
          'nova-file:///workspace/index.html',
          'nova-file:///workspace/site/about.html',
          'http://localhost/',
          'http://localhost:8080/admin',
          'http://127.0.0.1:8000/',
          'http://[::1]/',
        ]) {
          expect(
            go(url, BrowserTaskContext()).verdict,
            BrowserVerdict.allow,
            reason: url,
          );
        }
      },
    );

    test('refuses own pages where the host cannot open them', () {
      const noOwn = BrowserPolicy(ownPages: false);
      for (final url in [
        'nova-file:///workspace/index.html',
        'http://localhost:8080/',
        'http://127.0.0.1:8000/',
      ]) {
        final decision = noOwn.navigation(Uri.parse(url), BrowserTaskContext());
        expect(decision.verdict, BrowserVerdict.refuse, reason: url);
      }
      expect(
        noOwn
            .navigation(
              Uri.parse('https://example.com/'),
              BrowserTaskContext()..noteUserText('https://example.com/'),
            )
            .verdict,
        BrowserVerdict.allow,
      );
    });

    test('allows public http and https, including literal addresses', () {
      for (final url in [
        'https://example.com/',
        'http://example.com/plain',
        'https://93.184.216.34/',
        'https://[2606:2800:220:1::1]/',
      ]) {
        final context = BrowserTaskContext()..noteVisited(url);
        expect(go(url, context).verdict, BrowserVerdict.allow, reason: url);
      }
    });
  });

  group('navigation: new site', () {
    test('asks before a site the turn has not seen', () {
      final decision = go('https://www.shop.example/cart');
      expect(decision.verdict, BrowserVerdict.confirm);
      expect(decision.code, 'new_site');
      expect(decision.label, 'shop.example');
    });

    test('a URL in a user message opens that site', () {
      final context = BrowserTaskContext()
        ..noteUserText('帮我看看 https://www.example.com/a?b=1。然后总结');
      expect(context.userUrls, contains('https://www.example.com/a?b=1'));
      expect(go('https://example.com/other', context).isAllowed, isTrue);
      expect(go('https://m.example.com/', context).isAllowed, isTrue);
      expect(go('https://example.org/', context).code, 'new_site');
      expect(go('https://example.com.evil.net/', context).code, 'new_site');
    });

    test('a bare domain in a user message opens that site', () {
      final context = BrowserTaskContext()
        ..noteUserText('去 taobao.com 买一双鞋, see also News.Example.co.uk.');
      expect(
        context.userUrls,
        containsAll(['https://taobao.com/', 'https://news.example.co.uk/']),
      );
      expect(go('https://s.taobao.com/search?q=x', context).isAllowed, isTrue);
      expect(go('https://example.co.uk/', context).isAllowed, isTrue);
      expect(go('https://other.co.uk/', context).code, 'new_site');
    });

    test('user text without a URL opens nothing', () {
      final context = BrowserTaskContext()
        ..noteUserText('Buy shoes. Mail me at bob@corp.example when done');
      expect(go('https://shoes.example/', context).code, 'new_site');
    });

    test('an href seen on a page opens that address, not its site', () {
      final context = BrowserTaskContext()
        ..noteItems([
          _it(1, 'link', 'Docs', href: 'https://docs.example.org/start'),
          _it(2, 'button', 'No href'),
        ]);
      expect(context.seenHrefs, {'https://docs.example.org/start'});
      expect(go('https://docs.example.org/start', context).isAllowed, isTrue);
      // Page content must not widen where the agent may go.
      expect(go('https://docs.example.org/other', context).code, 'new_site');
      expect(go('https://example.net/', context).code, 'new_site');
    });

    test('a visited host stays open, by site', () {
      final context = BrowserTaskContext()
        ..noteVisited('https://www.example.com/');
      expect(context.visitedHosts, {'example.com'});
      expect(
        go('https://accounts.example.com/login', context).isAllowed,
        isTrue,
      );
      expect(go('http://example.com/', context).isAllowed, isTrue);
      expect(go('https://example.co/', context).code, 'new_site');
    });

    test('sets passed to the context are the ones it fills', () {
      final visited = <String>{'example.com'};
      final context = BrowserTaskContext(visitedHosts: visited)
        ..noteVisited('https://b.example.org/');
      expect(visited, {'example.com', 'example.org'});
      expect(go('https://example.com/', context).isAllowed, isTrue);
    });

    test('seen hrefs are bounded', () {
      final context = BrowserTaskContext();
      for (var page = 0; page < 60; page++) {
        context.noteItems([
          for (var i = 0; i < 100; i++)
            _it(i + 1, 'link', 'l', href: 'https://example.com/$page/$i'),
        ]);
      }
      expect(context.seenHrefs, hasLength(BrowserTaskContext.maxSeenHrefs));
    });
  });

  group('navigation: long query', () {
    final known = BrowserTaskContext()..noteVisited('https://example.com/');
    BrowserTaskContext copy() =>
        BrowserTaskContext(visitedHosts: {...known.visitedHosts});

    test('asks when query plus fragment exceed 200 chars', () {
      final pairs = [for (var i = 0; i < 12; i++) 'k$i=${'v' * 15}'].join('&');
      expect(pairs.length, greaterThan(200));
      final decision = go('https://example.com/p?$pairs', copy());
      expect(decision.verdict, BrowserVerdict.confirm);
      expect(decision.code, 'long_query');
      expect(decision.label, 'example.com/p');

      final split = 'https://example.com/p?${'a=1&' * 30}#${'f' * 90}';
      expect(go(split, copy()).code, 'long_query');
      expect(
        go('https://example.com/p#${'f' * 201}', copy()).code,
        'long_query',
      );
    });

    test('asks when one value exceeds 120 chars', () {
      expect(
        go('https://example.com/p?d=${'x' * 121}', copy()).code,
        'long_query',
      );
      expect(
        go('https://example.com/p?${'x' * 121}', copy()).code,
        'long_query',
      );
      expect(
        go('https://example.com/p?d=${'x' * 120}', copy()).isAllowed,
        isTrue,
      );
    });

    test('ordinary searches pass, counted after decoding', () {
      expect(
        go('https://example.com/s?q=red+shoes&page=2', copy()).isAllowed,
        isTrue,
      );
      final chinese = Uri.encodeQueryComponent('红色运动鞋 男款 透气 轻便 四十二码 包邮 新款');
      expect(chinese.length, greaterThan(120));
      expect(go('https://example.com/s?q=$chinese', copy()).isAllowed, isTrue);
      expect(
        go('https://example.com/s?q=%E7%BA%A2%ZZ', copy()).isAllowed,
        isTrue,
      );
    });

    test('the exact URL from a page or the user passes', () {
      final url = 'https://example.com/track?token=${'t' * 180}';
      final seen = copy()..noteItems([_it(1, 'link', 'Track', href: url)]);
      expect(go(url, seen).isAllowed, isTrue);
      expect(go('${url}x', seen).code, 'long_query');

      final told = BrowserTaskContext()..noteUserText('open $url.');
      expect(go(url, told).isAllowed, isTrue);
      expect(go(url.replaceFirst('token', 'other'), told).code, 'long_query');
    });

    test('a new site is asked about before its query', () {
      expect(go('https://example.net/?d=${'x' * 300}').code, 'new_site');
    });
  });

  group('tap', () {
    test('plain controls are allowed', () {
      for (final item in [
        _it(1, 'link', 'Orders'),
        _it(2, 'button', 'Next'),
        _it(3, 'tab', 'Reviews'),
        _it(4, 'checkbox', 'Remember me'),
        _it(5, 'button', ''),
        _it(6, 'frame', 'pay.example.net'),
      ]) {
        expect(policy.tap(item, [item]).isAllowed, isTrue, reason: item.name);
        expect(policy.tap(item, [item]).code, '');
        expect(policy.tap(item, [item]).label, '');
      }
    });

    test('a payment button goes to the user', () {
      for (final name in [
        'Pay',
        'PAY NOW',
        'Pay \$20.00',
        'Apple Pay',
        '付款',
        '去支付',
        '立即支付 ¥99',
      ]) {
        final decision = policy.tap(_it(1, 'button', name), const []);
        expect(decision.verdict, BrowserVerdict.handToUser, reason: name);
        expect(decision.code, 'payment');
        expect(decision.label, name);
      }
    });

    test('payment wins over submit, also in a search-only form', () {
      final pay = _it(2, 'button', 'Pay now', form: 1, submit: true);
      final items = [_it(1, 'searchbox', 'Coupon', form: 1), pay];
      expect(policy.tap(pay, items).code, 'payment');
      final input = _it(3, 'other', '支付', form: 1, submit: true);
      expect(policy.tap(input, items).code, 'payment');
    });

    test('words inside other Latin words are not payment', () {
      for (final name in ['Payment methods', 'Repay later', 'Paypal help']) {
        expect(
          policy.tap(_it(1, 'button', name), const []).isAllowed,
          isTrue,
          reason: name,
        );
      }
    });

    test('a link named like a payment is confirmed, not handed over', () {
      final decision = policy.tap(_it(1, 'link', '去支付'), const []);
      expect(decision.verdict, BrowserVerdict.confirm);
      expect(decision.code, 'submit');
    });

    test('a submit control is confirmed', () {
      final submit = _it(3, 'button', 'Continue', form: 1, submit: true);
      final items = [
        _it(1, 'textbox', 'Name', form: 1),
        _it(2, 'searchbox', 'City', form: 1),
        submit,
      ];
      final decision = policy.tap(submit, items);
      expect(decision.verdict, BrowserVerdict.confirm);
      expect(decision.code, 'submit');
      expect(decision.label, 'Continue');
      // Outside any form there is nothing to exempt it.
      expect(
        policy.tap(_it(1, 'button', 'Go', submit: true), const []).code,
        'submit',
      );
    });

    test('irreversible names are confirmed without a submit flag', () {
      for (final name in [
        'Submit',
        'SEND',
        'Post',
        'Publish now',
        'Delete account',
        'Remove',
        'Buy now',
        'Place order',
        'Reorder',
        'Checkout',
        'Confirm',
        'Book a table',
        'Subscribe',
        'Transfer',
        'Sign up',
        'Sign-up',
        'Signup',
        '提交',
        '发送消息',
        '发布',
        '发表评论',
        '删除',
        '移除',
        '立即购买',
        '下单',
        '去结算',
        '确认收货',
        '预订',
        '订阅',
        '转账',
        '注册',
      ]) {
        for (final role in ['button', 'link', 'menuitem']) {
          final decision = policy.tap(_it(1, role, name), const []);
          expect(
            decision.verdict,
            BrowserVerdict.confirm,
            reason: '$role $name',
          );
          expect(decision.code, 'submit');
        }
      }
    });

    test('Latin words match whole words only', () {
      for (final name in [
        'Postcode',
        'Posts',
        'Orders',
        'Border',
        'Sender details',
        'Booking history',
        'Bookmarks',
        'Buyer guide',
        'Removed items',
        'Unsubscribed',
        'Confirmation',
      ]) {
        expect(
          policy.tap(_it(1, 'button', name), const []).isAllowed,
          isTrue,
          reason: name,
        );
      }
    });

    test('toggles and fields are not judged by their label', () {
      for (final role in ['checkbox', 'radio', 'switch', 'tab', 'textbox']) {
        expect(
          policy
              .tap(_it(1, role, 'Subscribe to the newsletter'), const [])
              .isAllowed,
          isTrue,
          reason: role,
        );
      }
    });

    test('a search form is exempt', () {
      final go = _it(2, 'button', 'Go', form: 1, submit: true);
      final items = [
        _it(1, 'searchbox', 'Search', form: 1),
        go,
        _it(3, 'select', 'Sort by', form: 1),
        _it(4, 'checkbox', 'In stock', form: 1),
        // Another form's fields do not count.
        _it(5, 'textbox', 'Email', form: 2),
        _it(6, 'button', 'Join', form: 2, submit: true),
      ];
      expect(policy.tap(go, items).isAllowed, isTrue);
      expect(policy.tap(items.last, items).code, 'submit');
      // What a control says it does wins over the form around it.
      final wipe = _it(7, 'button', 'Delete all', form: 1, submit: true);
      expect(policy.tap(wipe, [...items, wipe]).code, 'submit');
    });

    test('a form with any other text field is not a search form', () {
      final go = _it(3, 'button', 'Search', form: 1, submit: true);
      final items = [
        _it(1, 'searchbox', 'Search', form: 1),
        _it(2, 'textbox', 'Comment', form: 1),
        go,
      ];
      expect(policy.tap(go, items).code, 'submit');
    });

    test('a form without a search box is not exempt', () {
      final only = _it(1, 'button', 'Apply', form: 1, submit: true);
      expect(policy.tap(only, [only]).code, 'submit');
      final filter = [_it(1, 'select', 'Size', form: 1), only];
      expect(policy.tap(only, filter).code, 'submit');
    });

    test('a long name is clipped in the label', () {
      final decision = policy.tap(
        _it(1, 'button', 'Delete ${'x' * 300}'),
        const [],
      );
      expect(decision.label.length, lessThanOrEqualTo(81));
    });
  });

  group('type', () {
    test('typing into an ordinary field is allowed', () {
      final field = _it(1, 'textbox', 'Name', form: 1);
      final items = [field, _it(2, 'button', 'Save', form: 1, submit: true)];
      expect(policy.type(field, items, pressEnter: false).isAllowed, isTrue);
    });

    test('a sensitive field goes to the user, with or without Enter', () {
      final field = _it(1, 'textbox', 'Password', form: 1, sensitive: true);
      for (final enter in [false, true]) {
        final decision = policy.type(field, [field], pressEnter: enter);
        expect(decision.verdict, BrowserVerdict.handToUser);
        expect(decision.code, 'sensitive_field');
        expect(decision.label, 'Password');
      }
      // Also when it claims to be a search box.
      final search = _it(2, 'searchbox', 'Card number', sensitive: true);
      expect(
        policy.type(search, [search], pressEnter: false).code,
        'sensitive_field',
      );
    });

    test('Enter in a form is judged like its submit control', () {
      final field = _it(1, 'textbox', 'Comment', form: 1);
      final send = _it(2, 'button', 'Send', form: 1, submit: true);
      final decision = policy.type(field, [field, send], pressEnter: true);
      expect(decision.verdict, BrowserVerdict.confirm);
      expect(decision.code, 'submit');
      expect(decision.label, 'Send');
    });

    test('Enter in a form whose submit control pays goes to the user', () {
      final field = _it(1, 'textbox', 'Coupon', form: 2);
      final items = [
        _it(9, 'button', 'Search', form: 1, submit: true),
        field,
        _it(2, 'button', '立即支付', form: 2, submit: true),
      ];
      final decision = policy.type(field, items, pressEnter: true);
      expect(decision.verdict, BrowserVerdict.handToUser);
      expect(decision.code, 'payment');
    });

    test('Enter in a search form is allowed', () {
      final box = _it(1, 'searchbox', 'Search', form: 1);
      final go = _it(2, 'button', 'Go', form: 1, submit: true);
      expect(policy.type(box, [box, go], pressEnter: true).isAllowed, isTrue);
      // The submit control may be off screen or absent.
      expect(policy.type(box, [box], pressEnter: true).isAllowed, isTrue);
      // A form the script could not number.
      final bare = _it(3, 'searchbox', 'Search', inForm: true);
      expect(policy.type(bare, [bare], pressEnter: true).isAllowed, isTrue);
    });

    test('Enter in a form without a visible submit control is confirmed', () {
      final field = _it(1, 'textbox', 'Message', form: 1);
      final decision = policy.type(field, [field], pressEnter: true);
      expect(decision.verdict, BrowserVerdict.confirm);
      expect(decision.code, 'submit');
      expect(decision.label, 'Message');

      final mixed = [_it(2, 'searchbox', 'Search', form: 1), field];
      expect(policy.type(mixed.first, mixed, pressEnter: true).code, 'submit');

      final bare = _it(3, 'textbox', 'Reply', inForm: true);
      expect(policy.type(bare, [bare], pressEnter: true).code, 'submit');
    });

    test('Enter outside a form is free only for a search box', () {
      final box = _it(1, 'textbox', 'Ask anything');
      final other = _it(2, 'button', 'Send', form: 1, submit: true);
      // A chat box sends on Enter.
      expect(policy.type(box, [box, other], pressEnter: true).code, 'submit');
      expect(
        policy.type(box, [box, other], pressEnter: false).isAllowed,
        isTrue,
      );
      final search = _it(3, 'searchbox', 'Site');
      expect(policy.type(search, [search], pressEnter: true).isAllowed, isTrue);
      final named = _it(4, 'textbox', '搜索商品');
      expect(policy.type(named, [named], pressEnter: true).isAllowed, isTrue);
    });
  });

  group('barrier', () {
    final article = 'word ' * 200;

    test('an ordinary page has none', () {
      expect(
        policy.barrier(
          httpStatus: 200,
          frameHosts: const [
            'player.example.net',
            'www.google.com',
            'maps.google.com/maps',
          ],
          sample: article,
        ),
        isNull,
      );
      expect(policy.barrier(frameHosts: const [], sample: ''), isNull);
      expect(policy.barrier(frameHosts: const [], sample: 'Welcome'), isNull);
    });

    test('a challenge frame is a captcha', () {
      for (final frame in [
        'www.google.com/recaptcha',
        'recaptcha.google.com/recaptcha',
        'www.recaptcha.net',
        'www.recaptcha.net/recaptcha',
        'newassets.hcaptcha.com',
        'hcaptcha.com',
        'challenges.cloudflare.com',
        'static.geetest.com',
        'client-api.arkoselabs.com',
        'api.funcaptcha.com',
        'https://www.google.com/recaptcha/api2/anchor?k=x',
        'HCaptcha.com:443',
      ]) {
        expect(
          policy.barrier(httpStatus: 200, frameHosts: [frame], sample: article),
          'captcha',
          reason: frame,
        );
      }
    });

    test('hosts that only resemble a provider are not', () {
      for (final frame in [
        'nothcaptcha.com',
        'hcaptcha.com.evil.net',
        'www.google.com',
        'www.google.com/maps',
        'example.com/recaptcha',
        'cloudflare.com',
      ]) {
        expect(
          policy.barrier(frameHosts: [frame], sample: article),
          isNull,
          reason: frame,
        );
      }
    });

    test('a refusing status with a short page is a block', () {
      for (final status in [403, 429, 503]) {
        expect(
          policy.barrier(
            httpStatus: status,
            frameHosts: const [],
            sample: 'Forbidden',
          ),
          'access_blocked',
          reason: '$status',
        );
        expect(
          policy.barrier(
            httpStatus: status,
            frameHosts: const [],
            sample: article,
          ),
          isNull,
          reason: '$status long',
        );
      }
      for (final status in [200, 404, 500, null]) {
        expect(
          policy.barrier(
            httpStatus: status,
            frameHosts: const [],
            sample: 'Not here',
          ),
          isNull,
          reason: '$status',
        );
      }
    });

    test('a block phrase in a short page is a block', () {
      for (final sample in [
        'Our systems have detected Unusual Traffic from your network.',
        'Access Denied',
        'Are you a robot?',
        'Please verify you are human to continue',
        '检测到访问异常，请稍后再试',
        '访问被拒绝',
        '请完成验证后继续访问',
        '安全验证',
      ]) {
        expect(
          policy.barrier(httpStatus: 200, frameHosts: const [], sample: sample),
          'access_blocked',
          reason: sample,
        );
      }
      expect(
        policy.barrier(frameHosts: const [], sample: 'access denied $article'),
        isNull,
      );
    });

    test('a challenge is reported before a block', () {
      expect(
        policy.barrier(
          httpStatus: 403,
          frameHosts: const ['challenges.cloudflare.com'],
          sample: 'Verify you are human',
        ),
        'captcha',
      );
    });
  });

  group('pacing', () {
    test('grows from nothing to six seconds', () {
      Duration at(int pages) => policy.pacing(pagesOnHost: pages);
      expect(at(-1), Duration.zero);
      expect(at(0), Duration.zero);
      expect(at(1), const Duration(seconds: 2));
      expect(at(10), const Duration(seconds: 6));
      expect(at(11), const Duration(seconds: 6));
      expect(at(1000), const Duration(seconds: 6));
      for (var pages = 1; pages < 12; pages++) {
        expect(
          at(pages + 1),
          greaterThanOrEqualTo(at(pages)),
          reason: '$pages',
        );
      }
      expect(at(5), greaterThan(at(2)));
      expect(at(5), lessThan(at(10)));
    });
  });
}
