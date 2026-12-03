import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' hide same;
import 'package:nova_mobile/ledger/primitives.dart';
import 'package:nova_mobile/ledger/replay.dart';
import 'package:nova_mobile/personal/life_reducer.dart' show lifeFingerprint;

// The same vectors runtime/test/ledger-v2.test.ts reads (09-ledger-spec.md §9).
final _root = Directory(
  '../../tests/fixtures/personal-agent/v1/contract/ledger',
);

Object? _read(String name) =>
    jsonDecode(File('${_root.path}/$name').readAsStringSync());

List<String> _scenarioFiles() =>
    _root
        .listSync()
        .whereType<File>()
        .map((file) => file.uri.pathSegments.last)
        .where(
          (name) =>
              name.endsWith('.json') &&
              name != 'primitives.json' &&
              name != 'checkpoint.json',
        )
        .toList()
      ..sort();

/// First path where two JSON values differ structurally, or null. Map key
/// order is ignored; list order and scalar runtime types (int vs double) count.
String? _diff(Object? a, Object? b, [String path = r'$']) {
  if (a is Map && b is Map) {
    if (a.length != b.length) {
      return '$path: keys ${a.keys.toList()} vs ${b.keys.toList()}';
    }
    for (final key in a.keys) {
      if (!b.containsKey(key)) return '$path: missing $key';
      final inner = _diff(a[key], b[key], '$path.$key');
      if (inner != null) return inner;
    }
    return null;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return '$path: length ${a.length} vs ${b.length}';
    for (var i = 0; i < a.length; i += 1) {
      final inner = _diff(a[i], b[i], '$path[$i]');
      if (inner != null) return inner;
    }
    return null;
  }
  if (a is Map ||
      a is List ||
      b is Map ||
      b is List ||
      a.runtimeType != b.runtimeType ||
      a != b) {
    return '$path: ${jsonEncode(a)} vs ${jsonEncode(b)}';
  }
  return null;
}

void _same(Object? actual, Object? expected, String reason) =>
    expect(_diff(actual, expected), isNull, reason: reason);

Map<String, dynamic> _op(int n, String by, String type, Object? body) => {
  'id': 'd1:$n',
  'device': 'd1',
  'n': n,
  'at': '2026-12-02T08:00:00Z',
  'by': by,
  'type': type,
  'body': body,
};

void main() {
  test('primitives match the hand-written vectors', () {
    final v = _read('primitives.json') as Map<String, dynamic>;
    List<Map<String, dynamic>> cases(String key) =>
        (v[key] as List).cast<Map<String, dynamic>>();
    for (final point in (v['whitespace'] as List).cast<int>()) {
      expect(isWhitespace(point), isTrue, reason: '$point');
    }
    for (final c in cases('squash')) {
      expect(squash(c['in']), c['out'], reason: jsonEncode(c['in']));
    }
    for (final c in cases('fold')) {
      expect(fold(c['in']), c['out'], reason: jsonEncode(c['in']));
    }
    for (final c in cases('h')) {
      expect(h(c['in']), c['out']);
    }
    for (final c in cases('textHash')) {
      expect(fold(c['text']), c['folded']);
      expect(textHash(c['space'], c['text']), c['out']);
    }
    for (final c in cases('keyedId')) {
      expect(fold(c['key']), c['folded']);
      expect(keyedId(c['kind'], c['key']), c['out']);
    }
    for (final c in cases('lifeId')) {
      expect(lifeId(c['request']), c['out']);
    }
    for (final c in cases('fingerprint')) {
      expect(
        canonical(c['value']),
        c['canonical'],
        reason: jsonEncode(c['value']),
      );
      expect(fingerprint(c['value']), c['out'], reason: jsonEncode(c['value']));
    }
    for (final c in cases('same')) {
      expect(same(c['a'], c['b']), c['out'], reason: jsonEncode(c));
    }
    for (final c in cases('timestamp')) {
      expect(isTimestamp(c['in']), c['out'], reason: jsonEncode(c['in']));
    }
    for (final c in cases('day')) {
      expect(isDay(c['in']), c['out'], reason: jsonEncode(c['in']));
    }
    for (final c in cases('kind')) {
      expect(isKind(c['in']), c['out'], reason: jsonEncode(c['in']));
    }
  });

  // §2: equality with lifeFingerprint is required for integer-only inputs. A
  // double such as 1.0 is spelled "1.0" by the legacy encoder but is the
  // integer 1 in the ledger, so those inputs are deliberately not compared.
  test(
    'fingerprint equals the legacy lifeFingerprint on integer-only inputs',
    () {
      final inputs = <Object?>[
        null,
        'abc',
        0,
        [1, 'x', null, true],
        {'op': 'create', 'kind': 'todo', 'title': 'Buy milk'},
        {'！': 1, '\u{1F600}': 2, 'a': 3, 'B': 4, 'é': 5, '': 6},
        {
          'q': 'say "hi"',
          'ctl': '\u0000\u0001\u001f\u007f',
          'nl': 'a\nb\tc\r\b\f',
          'ls': '  ',
          'z': {
            'y': 2,
            'x': [<String, dynamic>{}, <dynamic>[]],
          },
        },
        ...((_read('primitives.json') as Map)['fingerprint'] as List).map(
          (c) => (c as Map)['value'],
        ),
      ];
      for (final input in inputs) {
        expect(
          fingerprint(input),
          lifeFingerprint(input),
          reason: jsonEncode(input),
        );
      }
    },
  );

  test('every scenario vector replays to its expected state', () {
    final files = _scenarioFiles();
    expect(files.length, greaterThanOrEqualTo(8));
    for (final file in files) {
      final doc = _read(file) as Map<String, dynamic>;
      expect(
        (doc['description'] as String).isNotEmpty &&
            (doc['cases'] as List).isNotEmpty,
        isTrue,
        reason: file,
      );
      for (final c in (doc['cases'] as List).cast<Map<String, dynamic>>()) {
        final label = '$file: ${c['name']}';
        _same(replay(c['space'] as String, c['ops']), c['state'], label);
        if (c.containsKey('redacted_ops')) {
          _same(
            replay(c['space'] as String, c['redacted_ops']),
            c['state'],
            '$label (redacted)',
          );
        }
      }
    }
  });

  test('§6 redact(ops) matches the hand-written redacted logs exactly', () {
    var checked = 0;
    for (final file in _scenarioFiles()) {
      for (final c
          in ((_read(file) as Map)['cases'] as List)
              .cast<Map<String, dynamic>>()) {
        if (!c.containsKey('redacted_ops')) continue;
        _same(redact(c['ops']), c['redacted_ops'], '$file: ${c['name']}');
        checked += 1;
      }
    }
    expect(checked, greaterThanOrEqualTo(8));
  });

  test(
    '§6 redaction is idempotent and never changes replay, for every vector case',
    () {
      var redactedSomething = false;
      for (final file in _scenarioFiles()) {
        for (final c
            in ((_read(file) as Map)['cases'] as List)
                .cast<Map<String, dynamic>>()) {
          final label = '$file: ${c['name']}';
          final ops = c['ops'] as List;
          final space = c['space'] as String;
          final redacted = redact(ops);
          redactedSomething = redactedSomething || _diff(redacted, ops) != null;
          _same(replay(space, redacted), replay(space, ops), label);
          _same(redact(redacted), redacted, '$label (idempotent)');
        }
      }
      expect(redactedSomething, isTrue);
    },
  );

  test('replay never throws and counts garbage as dropped', () {
    final deep = <String, dynamic>{};
    var cursor = deep;
    for (var i = 0; i < 100000; i += 1) {
      final next = <String, dynamic>{};
      cursor['next'] = next;
      cursor = next;
    }
    final cyclic = _op(1, 'user', 'entry.put', null);
    cyclic['body'] = cyclic;
    final garbage = <Object?>[
      null,
      0,
      -1,
      1.5,
      double.nan,
      double.infinity,
      18446744073709551616.0,
      'op',
      true,
      <dynamic>[],
      [1],
      <String, dynamic>{},
      () => 1,
      #x,
      BigInt.from(10),
      DateTime(0),
      <int, int>{1: 1},
      Object(),
      deep,
      cyclic,
      {'id': 'd1:1'},
      _op(1, 'user', 'entry.put', Object()),
      {..._op(1, 'user', 'entry.put', <String, dynamic>{}), 'n': 1.0000001},
      _op(1, 'user', 'entry.put', {'x': 1e300}),
      _op(1, 'user', 'entry.put', {'x': 9007199254740992}),
      _op(1, 'user', 'entry.put', {'x': -9007199254740992}),
      _op(1, 'user', 'entry.put', {'x': 9007199254740992.0}),
      _op(1, 'user', 'entry.put', {'x': 0.5}),
      _op(1, 'user', 'entry.put', {1: 'non-string key'}),
      {
        ..._op(1, 'user', 'entry.put', <String, dynamic>{}),
        'n': 9007199254740992,
      },
      {..._op(1, 'user', 'entry.put', <String, dynamic>{}), 'n': '1'},
      {..._op(1, 'user', 'entry.put', <String, dynamic>{}), 'id': 1},
      {..._op(1, 'user', 'entry.put', <String, dynamic>{}), 'by': null},
      {..._op(1, 'user', 'entry.put', <String, dynamic>{}), 'at': 20261202},
      {..._op(1, 'user', 'entry.put', <String, dynamic>{}), 'extra': 1},
    ];
    final state = replay('s1', garbage);
    expect(state['dropped'], garbage.length);
    _same(state['entries'], <String, dynamic>{}, 'entries');
    expect(replay('s1', 'not an array')['dropped'], 0);
    expect(replay('s1', null)['dropped'], 0);
    // Invalid ops come back as the very same objects (byte-identical).
    final redacted = redact(garbage);
    expect(redacted.length, garbage.length);
    for (var i = 0; i < garbage.length; i += 1) {
      expect(identical(redacted[i], garbage[i]), isTrue, reason: '$i');
    }
    expect(redact('not an array'), isEmpty);
    expect(redact(null), isEmpty);
  });

  test('§2 depth limit: 32 levels, checked without recursing deeper', () {
    // A chain of [levels] maps; used as `content` (level 3) it reaches level
    // 2 + levels.
    Map<String, dynamic> nest(int levels) {
      final root = <String, dynamic>{};
      var cursor = root;
      for (var i = 1; i < levels; i += 1) {
        final next = <String, dynamic>{};
        cursor['n'] = next;
        cursor = next;
      }
      return root;
    }

    Map<String, dynamic> put(int n, String entry, Object? content) =>
        _op(n, 'user', 'entry.put', {
          'entry': entry,
          'kind': 'fact',
          'origin': 'stated',
          'content': content,
          'evidence': <dynamic>[],
        });

    final ok = replay('s1', [put(1, 'x', nest(30))]);
    expect(ok['dropped'], 0);
    final tooDeep = replay('s1', [put(1, 'x', nest(31))]);
    expect(tooDeep['dropped'], 1);

    // The reproduced bug: a deep put followed by its forget. Both drop.
    final bug = replay('s1', [
      put(1, 'x', nest(8000)),
      _op(2, 'user', 'entry.forget', {'entry': 'x'}),
    ]);
    expect(bug['dropped'], 2);
    _same(bug['entries'], <String, dynamic>{}, 'entries');

    // A million levels: an invalid envelope that does not take its id.
    final huge = replay('s1', [
      put(1, 'x', nest(1000000)),
      put(1, 'x', {'text': 'kept'}),
    ]);
    expect(huge['dropped'], 1);
    expect(((huge['entries'] as Map)['x'] as Map)['content'], {'text': 'kept'});
    expect(redact([put(1, 'x', nest(1000000))]).length, 1);
  });

  test('§2 lone surrogates in keys or values make the envelope invalid', () {
    Map<String, dynamic> put(int n, Map<String, dynamic> content) =>
        _op(n, 'user', 'entry.put', {
          'entry': 'e$n',
          'kind': 'fact',
          'origin': 'stated',
          'content': content,
          'evidence': <dynamic>[],
        });
    final state = replay('s1', [
      put(1, {'t': 'a\ud800'}),
      put(2, {'t': '\udc00b'}),
      put(3, {'\ud83d': 1}),
      put(4, {'t': '\ude00\ud83d'}),
      put(5, {'t': '\u{1F600}', '\u{1F600}': 'ok'}),
    ]);
    expect(state['dropped'], 4);
    expect((state['entries'] as Map).keys.toList(), ['e5']);
  });

  test(
    'replay and redact never mutate their input, and the state shares nothing with it',
    () {
      final ops = <Object?>[
        {
          ..._op(1, 'user', 'entry.put', {
            'entry': 'e1',
            'kind': 'fact',
            'origin': 'stated',
            'content': {
              'text': 'x',
              'nested': {
                'list': [1],
              },
            },
            'evidence': [
              {'ref': 'r', 'quote': 'q'},
            ],
          }),
          'at': '2026-12-02T08:00:01Z',
        },
        _op(2, 'user', 'life.apply', {
          'request': 'r1',
          'input': {'op': 'create', 'kind': 'todo', 'title': '  Buy milk  '},
        }),
        _op(3, 'user', 'entry.forget', {'entry': 'e1'}),
        _op(4, 'user', 'entry.put', {
          'entry': 'e2',
          'kind': 'fact',
          'origin': 'stated',
          'content': {
            'text': 'y',
            'nested': {
              'list': [2],
            },
          },
          'evidence': <dynamic>[],
        }),
      ];
      final before = jsonEncode(ops);
      final state = replay('s1', ops);
      redact(ops);
      expect(jsonEncode(ops), before);
      final e2 = (state['entries'] as Map)['e2'] as Map;
      (((e2['content'] as Map)['nested'] as Map)['list'] as List).add(99);
      (((state['life'] as Map)['todos'] as List).first as Map)['title'] =
          'changed';
      expect(jsonEncode(ops), before);
      _same(
        ((replay('s1', ops)['entries'] as Map)['e2'] as Map)['content'],
        {
          'text': 'y',
          'nested': {
            'list': [2],
          },
        },
        'fresh replay',
      );
      final todo =
          ((replay('s1', ops)['life'] as Map)['todos'] as List).first as Map;
      expect(todo['title'], 'Buy milk');
    },
  );

  test('known types survive malformed bodies of every shape', () {
    const types = [
      'entry.put',
      'entry.forget',
      'entry.retire',
      'extract.commit',
      'life.apply',
      'diary.write',
      'diary.delete',
      'diary.drop',
      'import',
    ];
    final bodies = <Object?>[
      null,
      1,
      'x',
      <dynamic>[],
      <String, dynamic>{},
      {'entry': 1},
      {
        'sources': [null],
        'puts': [1],
      },
      {
        'request': 'r',
        'input': {'op': 'update', 'kind': 'todo', 'id': 1, 'goal_id': 'g'},
      },
      {
        'request': 'r',
        'input': {'op': 'convert', 'id': null, 'target': 'todo'},
      },
      {
        'request': 'r',
        'input': {'op': 'create', 'kind': 'todo', 'title': 'x', 'note': 5},
      },
      {
        'request': 'r',
        'input': {'op': 'create', 'kind': 7, 'title': 'x'},
      },
      {
        'request': 'r',
        'input': {
          'op': 'profile',
          'about': 'x',
          'expected_version': 'zero',
          'extra': 1,
        },
      },
      {'day': '2026-02-29'},
      {
        'memory': [null],
      },
      {
        'life': {
          'state': {
            'todos': [1],
          },
          'receipts': {},
        },
      },
      {
        'diary': {'entries': 'x', 'closed': {}},
      },
      {
        'entry': 'e',
        'kind': 'fact',
        'origin': 'stated',
        'content': {},
        'evidence': [
          {'quote': 'only'},
        ],
      },
      {
        'entry': 'e',
        'kind': 'fact',
        'origin': 'stated',
        'content': {},
        'evidence': [],
        'extra': 1,
      },
      {
        'sources': [
          {'ref': 'r', 'hash': '0' * 64},
        ],
        'puts': [
          {
            'entry': 'e',
            'kind': 'fact',
            'origin': 'inferred',
            'content': {},
            'evidence': [],
          },
        ],
      },
    ];
    final ops = <Object?>[];
    var n = 0;
    for (final type in types) {
      for (final by in ['user', 'model', 'system']) {
        for (final body in bodies) {
          n += 1;
          ops.add(_op(n, by, type, body));
        }
      }
    }
    _same(replay('s1', ops), {
      ...emptyState('s1'),
      'dropped': ops.length,
    }, 'malformed bodies');
  });

  test('integral doubles are integers; everything is stored as int', () {
    const text =
        '{"id":"d1:1","device":"d1","n":1.0,"at":"2026-12-02T08:00:00Z","by":"user","type":"life.apply",'
        '"body":{"request":"r1","input":{"op":"profile","about":"x","expected_version":0.0}}}';
    final decoded = jsonDecode(text) as Map<String, dynamic>;
    expect(decoded['n'], isA<double>());
    final state = replay('s1', [decoded]);
    expect(state['dropped'], 0);
    final expected = replay('s1', [
      _op(1, 'user', 'life.apply', {
        'request': 'r1',
        'input': {'op': 'profile', 'about': 'x', 'expected_version': 0},
      }),
    ]);
    _same(state, expected, 'double vs int');
    // Same fingerprint as the int spelling (the receipt hash).
    final receipt = (state['life_receipts'] as Map)['r1'] as Map;
    expect(
      receipt['hash'],
      fingerprint({'op': 'profile', 'about': 'x', 'expected_version': 0}),
    );
  });

  test('a __proto__ key is stored as plain data', () {
    final op = jsonDecode(
      '{"id":"d1:1","device":"d1","n":1,"at":"2026-12-02T08:00:00Z","by":"user","type":"entry.put",'
      '"body":{"entry":"__proto__","kind":"fact","origin":"stated","content":{"__proto__":{"x":1}},"evidence":[]}}',
    );
    final state = replay('s1', [op]);
    expect(state['dropped'], 0);
    expect((state['entries'] as Map).keys.toList(), ['__proto__']);
  });

  test('§7.1 checkpoint vectors', () {
    final v = _read('checkpoint.json') as Map<String, dynamic>;
    for (final c in (v['continue'] as List).cast<Map<String, dynamic>>()) {
      final checkpoint = c['checkpoint'] as Map<String, dynamic>;
      final space = (checkpoint['state'] as Map)['space'] as String;
      final before = jsonEncode(checkpoint);
      _same(replayFrom(space, checkpoint, c['ops']), c['expect'], c['name']);
      expect(jsonEncode(checkpoint), before, reason: '${c['name']} untouched');
    }
    for (final c in (v['redact'] as List).cast<Map<String, dynamic>>()) {
      _same(redact(c['ops'], seen: c['seen']), c['redacted_ops'], c['name']);
    }
    for (final c in (v['valid'] as List).cast<Map<String, dynamic>>()) {
      expect(
        checkpointOf(c['space'], c['checkpoint']),
        isNotNull,
        reason: c['name'],
      );
    }
    final invalid = (v['invalid'] as List).cast<Map<String, dynamic>>();
    for (final c in invalid) {
      expect(
        checkpointOf(c['space'], c['checkpoint']),
        isNull,
        reason: c['name'],
      );
    }
    expect(invalid.length, greaterThanOrEqualTo(20));
  });

  test('§7.1 every cut of every scenario vector replays to the same '
      'checkpoint', () {
    var cuts = 0;
    for (final file in _scenarioFiles()) {
      final cases = ((_read(file) as Map)['cases'] as List)
          .cast<Map<String, dynamic>>();
      for (final c in cases) {
        final space = c['space'] as String;
        final ops = c['ops'] as List;
        final label = '$file: ${c['name']}';
        final whole = replayFrom(space, emptyCheckpoint(space), ops);
        _same(whole['state'], c['state'], label);
        for (var k = 0; k <= ops.length; k += 1) {
          // Through JSON, as a checkpoint is stored.
          final head = jsonDecode(
            jsonEncode(
              replayFrom(space, emptyCheckpoint(space), ops.sublist(0, k)),
            ),
          );
          expect(checkpointOf(space, head), isNotNull, reason: '$label @$k');
          final tail = ops.sublist(k);
          _same(replayFrom(space, head, tail), whole, '$label @$k');
          _same(
            replayFrom(space, head, redact(tail, seen: head['seen'])),
            whole,
            '$label @$k redacted tail',
          );
          // The incremental replayer resumed from it agrees too.
          final replayer = LedgerReplayer.resume(checkpointOf(space, head)!);
          for (final op in tail) {
            replayer.apply(op);
          }
          _same(
            {'state': replayer.state, 'seen': replayer.seen},
            whole,
            '$label @$k replayer',
          );
          cuts += 1;
        }
      }
    }
    expect(cuts, greaterThan(100));
  });
}
