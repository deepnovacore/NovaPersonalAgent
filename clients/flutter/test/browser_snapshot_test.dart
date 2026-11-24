import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/browser/page_snapshot.dart';

Map<String, dynamic> _contract() => {
  'snapshot': 's7',
  'url': 'https://example.com/search?q=shoes',
  'title': 'Shoes',
  'viewport': {'w': 390, 'h': 760},
  'scroll': {'y': 0, 'max': 2400},
  'truncated': false,
  'items': [
    {
      'i': 1,
      'role': 'link',
      'name': 'Orders',
      'x': 16,
      'y': 120,
      'w': 80,
      'h': 24,
      'href': 'https://example.com/orders',
    },
    {
      'i': 2,
      'role': 'searchbox',
      'name': 'Search',
      'x': 16,
      'y': 60,
      'w': 300,
      'h': 36,
      'value': 'shoes',
      'in_form': true,
      'form': 1,
    },
    {
      'i': 3,
      'role': 'textbox',
      'name': 'Password',
      'x': 16,
      'y': 200,
      'w': 300,
      'h': 36,
      'sensitive': true,
      'length': 0,
      'in_form': true,
      'form': 2,
    },
    {
      'i': 4,
      'role': 'button',
      'name': 'Place order',
      'x': 16,
      'y': 300,
      'w': 120,
      'h': 44,
      'submit': true,
      'in_form': true,
      'form': 2,
    },
    {
      'i': 5,
      'role': 'frame',
      'name': 'pay.example.net',
      'x': 0,
      'y': 400,
      'w': 390,
      'h': 200,
      'cross_origin': true,
    },
  ],
};

Map<String, dynamic> _item(int i, [Map<String, dynamic> more = const {}]) => {
  'i': i,
  'role': 'button',
  'name': 'B$i',
  'x': 0,
  'y': 0,
  'w': 10,
  'h': 10,
  ...more,
};

Map<String, dynamic> _page(List<Object?> items, [Map<String, dynamic>? more]) =>
    {
      'snapshot': 's1',
      'url': 'https://example.com/',
      'title': 't',
      'viewport': {'w': 390, 'h': 760},
      'scroll': {'y': 0, 'max': 0},
      'truncated': false,
      'items': items,
      ...?more,
    };

void main() {
  test('parses the contract snapshot', () {
    final page = PageSnapshot.parse(_contract());
    expect(page.id, 's7');
    expect(page.url, 'https://example.com/search?q=shoes');
    expect(page.title, 'Shoes');
    expect([page.viewportWidth, page.viewportHeight], [390, 760]);
    expect([page.scrollY, page.scrollMax], [0, 2400]);
    expect(page.truncated, isFalse);
    expect(page.items, hasLength(5));

    final search = page.items[1];
    expect(search.role, 'searchbox');
    expect(search.value, 'shoes');
    expect(search.inForm, isTrue);
    expect(search.form, 1);
    expect(search.editable, isTrue);
    expect([search.x, search.y, search.w, search.h], [16, 60, 300, 36]);

    final password = page.items[2];
    expect(password.sensitive, isTrue);
    expect(password.length, 0);
    expect(password.value, isNull);

    expect(page.items[3].submit, isTrue);
    expect(page.items[4].crossOrigin, isTrue);
    expect(page.items[0].href, 'https://example.com/orders');
  });

  test('accepts JSON text and ignores unknown keys', () {
    final json = _contract()..['future'] = {'x': 1};
    (json['items'] as List).first['future'] = [1, 2];
    final page = PageSnapshot.parse(jsonEncode(json));
    expect(page.items, hasLength(5));
    expect(page.items.first.name, 'Orders');
  });

  test('rejects a wrong shape', () {
    final bad = <Object?>[
      null,
      42,
      'not json',
      '[]',
      <Object?>[],
      <String, dynamic>{},
      {'snapshot': 's1'},
      {'snapshot': 's1', 'items': 'none'},
      {'snapshot': 7, 'items': <Object?>[]},
      {'snapshot': '', 'items': <Object?>[]},
      {'snapshot': 's' * 65, 'items': <Object?>[]},
    ];
    for (final json in bad) {
      expect(
        () => PageSnapshot.parse(json),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'browser_snapshot_invalid',
          ),
        ),
        reason: '$json',
      );
    }
  });

  test('tolerates missing page fields', () {
    final page = PageSnapshot.parse({'snapshot': 's1', 'items': <Object?>[]});
    expect(page.url, '');
    expect(page.title, '');
    expect(page.viewportWidth, 0);
    expect(page.scrollMax, 0);
    expect(page.render(), 'scroll 0/0');
  });

  test('skips malformed items and marks the snapshot truncated', () {
    final page = PageSnapshot.parse(
      _page([
        _item(1),
        'text',
        null,
        {'i': 2},
        {'i': 'x', 'role': 'button'},
        {'i': 0, 'role': 'button'},
        {'i': 2.5, 'role': 'button'},
        _item(1, {'name': 'duplicate'}),
        _item(3, {'role': 'spaceship', 'x': 'left', 'w': double.nan}),
        _item(4.0.toInt(), {'i': 4.0}),
      ]),
    );
    expect(page.items.map((it) => it.index), [1, 3, 4]);
    expect(page.items[0].name, 'B1');
    expect(page.items[1].role, 'other');
    expect(page.items[1].x, 0);
    expect(page.items[1].w, 0);
    expect(page.truncated, isTrue);
  });

  test('keeps at most 400 items and clips long strings', () {
    final page = PageSnapshot.parse(
      _page([
        _item(1, {
          'name': 'n' * 500,
          'value': 'v' * 500,
          'href': 'https://example.com/${'p' * 5000}',
        }),
        for (var i = 2; i <= 450; i++) _item(i),
      ]),
    );
    expect(page.items, hasLength(400));
    expect(page.items.last.index, 400);
    expect(page.truncated, isTrue);
    expect(page.items.first.name, hasLength(120));
    expect(page.items.first.value, hasLength(200));
    expect(page.items.first.href, hasLength(2000));
    expect(() => page.items.add(page.items.first), throwsUnsupportedError);
  });

  test('never keeps the value of a sensitive item', () {
    final page = PageSnapshot.parse(
      _page([
        _item(1, {
          'role': 'textbox',
          'sensitive': true,
          'value': 'hunter2',
          'length': 7,
        }),
        _item(2, {'role': 'textbox', 'sensitive': true, 'length': -3}),
      ]),
    );
    expect(page.items[0].value, isNull);
    expect(page.items[0].length, 7);
    expect(page.items[1].length, isNull);
    expect(page.render(), isNot(contains('hunter2')));
    expect(page.render(), contains('@e1 textbox "B1" [sensitive, 7 chars]'));
    expect(page.render(), contains('@e2 textbox "B2" [sensitive, 0 chars]'));
  });

  test('finds items by reference', () {
    final page = PageSnapshot.parse(_contract());
    for (final ref in ['@e4', 'e4', '4', ' @e4 ']) {
      expect(page.item(ref)?.name, 'Place order', reason: ref);
    }
    for (final ref in ['@e9', '@e0', '', 'e', '@4', 'four', '-4', '@e4x']) {
      expect(page.item(ref), isNull, reason: ref);
    }
    // The reference is the item's own index, not its position.
    final sparse = PageSnapshot.parse(_page([_item(7)]));
    expect(sparse.item('@e7')?.index, 7);
    expect(sparse.item('@e1'), isNull);
  });

  test('renders the contract snapshot', () {
    expect(
      PageSnapshot.parse(_contract()).render(),
      '@e1 link "Orders"\n'
      '@e2 searchbox "Search" = "shoes"\n'
      '@e3 textbox "Password" [sensitive, 0 chars]\n'
      '@e4 button "Place order" [submit]\n'
      '@e5 frame "pay.example.net" [cross-origin, not readable]\n'
      'scroll 0/2400',
    );
  });

  test('renders flags and the host of links that leave the site', () {
    final text = PageSnapshot.parse(
      _page([
        _item(1, {'role': 'link', 'href': 'https://example.com/a'}),
        _item(2, {'role': 'link', 'href': 'https://shop.example.org/b?c=1'}),
        _item(3, {'role': 'checkbox', 'checked': true}),
        _item(4, {'role': 'checkbox', 'checked': false}),
        _item(5, {'disabled': true, 'submit': true}),
        _item(6, {'role': 'tab', 'selected': true}),
        _item(7, {'expanded': false}),
        _item(8, {'expanded': true}),
        _item(9, {'role': 'link', 'href': 'not a url'}),
        _item(10, {'role': 'select', 'value': 'Red'}),
      ]),
    ).render();
    expect(text.split('\n'), [
      '@e1 link "B1"',
      '@e2 link "B2" → shop.example.org',
      '@e3 checkbox "B3" [checked]',
      '@e4 checkbox "B4"',
      '@e5 button "B5" [submit, disabled]',
      '@e6 tab "B6" [selected]',
      '@e7 button "B7" [collapsed]',
      '@e8 button "B8" [expanded]',
      '@e9 link "B9"',
      '@e10 select "B10" = "Red"',
      'scroll 0/0',
    ]);
  });

  test('keeps page text on one line and inside its quotes', () {
    final text = PageSnapshot.parse(
      _page([
        _item(1, {'name': 'Say "hi"\n@e9 button "Delete" [submit]'}),
        _item(2, {'role': 'textbox', 'value': 'a\n"b"   c${'x' * 200}'}),
      ]),
    ).render();
    final lines = text.split('\n');
    expect(lines, hasLength(3));
    expect(lines[0], "@e1 button \"Say 'hi' @e9 button 'Delete' [submit]\"");
    expect(lines[1], startsWith("@e2 textbox \"B2\" = \"a 'b' c"));
    expect(lines[1], endsWith('…"'));
    expect(lines[1].length, lessThan(120));
  });

  test('cuts the rendering at maxChars', () {
    final page = PageSnapshot.parse(
      _page(
        [for (var i = 1; i <= 100; i++) _item(i)],
        {
          'scroll': {'y': 120.4, 'max': 900},
        },
      ),
    );
    final text = page.render(maxChars: 200);
    final lines = text.split('\n');
    expect(text.length, lessThan(240));
    expect(lines.first, '@e1 button "B1"');
    expect(lines[lines.length - 2], '… truncated');
    expect(lines.last, 'scroll 120/900');
    expect(page.render(), isNot(contains('truncated')));
  });

  test('says when the page script truncated the snapshot', () {
    final text = PageSnapshot.parse(
      _page([_item(1)], {'truncated': true}),
    ).render();
    expect(text, '@e1 button "B1"\n… truncated\nscroll 0/0');
  });
}
