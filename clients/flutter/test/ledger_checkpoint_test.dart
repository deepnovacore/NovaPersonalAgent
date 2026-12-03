import 'dart:convert';

import 'package:flutter_test/flutter_test.dart' hide same;
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/ledger/primitives.dart';
import 'package:nova_mobile/ledger/replay.dart';
import 'package:nova_mobile/personal/local_life.dart';

// 09-ledger-spec.md §7 file version 2 and §7.1 checkpoints, on the Ledger.

class _Disk implements LifePersistence {
  _Disk([this.value]);
  String? value;
  int writes = 0;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String next) async {
    writes += 1;
    value = next;
  }

  Map<String, dynamic> get json => jsonDecode(value!) as Map<String, dynamic>;
}

Ledger _ledger(_Disk disk) {
  var tick = 0;
  return Ledger(
    disk,
    space: 's1',
    now: () => DateTime.utc(2026, 12, 2, 8).add(Duration(seconds: tick++)),
    newDevice: () => 'devA',
  );
}

Map<String, dynamic> _put(String entry, String text) => {
  'entry': entry,
  'kind': 'fact',
  'origin': 'stated',
  'content': {'text': text},
  'evidence': [
    {'ref': 'r-$entry', 'quote': '原话 $text'},
  ],
};

Map<String, dynamic> _todo(String title) => {
  'request': 'req-$title',
  'input': {'op': 'create', 'kind': 'todo', 'title': title},
};

void _sameJson(Object? actual, Object? expected, [String? reason]) => expect(
  equalJson(jsonDecode(jsonEncode(actual)), jsonDecode(jsonEncode(expected))),
  isTrue,
  reason: reason,
);

Future<Ledger> _opened(_Disk disk) async {
  final ledger = _ledger(disk);
  await ledger.open();
  expect(ledger.available, isTrue);
  return ledger;
}

/// [count] user puts, each its own write.
Future<void> _puts(Ledger ledger, int count, {int from = 0}) async {
  for (var i = from; i < from + count; i++) {
    final result = await ledger.append(
      type: 'entry.put',
      by: 'user',
      body: _put('e$i', 'text $i'),
    );
    expect(result.outcome, LedgerOutcome.applied);
  }
}

void main() {
  test('below foldAt the ops stay after an empty checkpoint', () async {
    final disk = _Disk();
    final ledger = await _opened(disk);
    await _puts(ledger, Ledger.foldAt - 1);
    final file = disk.json;
    expect(file['schema_version'], 2);
    expect(file['n'], Ledger.foldAt - 1);
    _sameJson(file['checkpoint'], emptyCheckpoint('s1'));
    expect(file['ops'], hasLength(Ledger.foldAt - 1));
  });

  test('reaching foldAt folds every op into the checkpoint', () async {
    final disk = _Disk();
    final ledger = await _opened(disk);
    await _puts(ledger, Ledger.foldAt);
    final file = disk.json;
    expect(file['ops'], isEmpty);
    expect(file['n'], Ledger.foldAt);
    expect(file['checkpoint']['seen'], {
      'devA': [
        [1, Ledger.foldAt],
      ],
    });
    _sameJson(file['checkpoint']['state'], ledger.state);
    expect(checkpointOf('s1', file['checkpoint']), isNotNull);

    // n continues, ops start again after the new checkpoint.
    final next = await ledger.append(
      type: 'life.apply',
      by: 'user',
      body: _todo('milk'),
    );
    expect(next.id, 'devA:${Ledger.foldAt + 1}');
    expect(disk.json['ops'], hasLength(1));
    final state = jsonDecode(jsonEncode(ledger.state));
    await ledger.close();

    final reopened = await _opened(disk);
    _sameJson(reopened.state, state);
    final after = await reopened.append(
      type: 'entry.put',
      by: 'user',
      body: _put('late', 'late'),
    );
    expect(after.id, 'devA:${Ledger.foldAt + 2}');
  });

  test('a repeated life request after a fold is still recognized', () async {
    final disk = _Disk();
    final ledger = await _opened(disk);
    final first = await ledger.append(
      type: 'life.apply',
      by: 'user',
      body: _todo('milk'),
    );
    await _puts(ledger, Ledger.foldAt - 1);
    expect(disk.json['ops'], isEmpty);
    final again = await ledger.append(
      type: 'life.apply',
      by: 'user',
      body: _todo('milk'),
    );
    expect(again.outcome, LedgerOutcome.unchanged);
    expect(again.lifeReceipt, first.lifeReceipt);
    expect(ledger.life['todos'], hasLength(1));
  });

  test('a forget after a fold leaves its text nowhere on disk', () async {
    final disk = _Disk();
    final ledger = await _opened(disk);
    await ledger.append(
      type: 'entry.put',
      by: 'user',
      body: _put('secret', '秘密内容'),
    );
    await _puts(ledger, Ledger.foldAt);
    expect(disk.value, contains('秘密内容'));
    await ledger.append(type: 'entry.put', by: 'user', body: _put('x', 'x'));
    final forget = await ledger.append(
      type: 'entry.forget',
      by: 'user',
      body: {'entry': 'secret'},
    );
    expect(forget.outcome, LedgerOutcome.applied);
    // The text was in the checkpoint; the forget folds in the same write.
    expect(disk.value, isNot(contains('秘密内容')));
    expect(disk.json['ops'], isEmpty);
    expect((ledger.entries['secret'] as Map)['content'], isEmpty);
  });

  test('a diary delete after a fold leaves the text nowhere on disk', () async {
    final disk = _Disk();
    final ledger = await _opened(disk);
    await ledger.append(
      type: 'diary.write',
      by: 'model',
      body: {
        'day': '2026-12-01',
        'text': '日记正文',
        'sources': <String>[],
        'generated_at': '2026-12-02T01:00:00.000Z',
      },
    );
    await _puts(ledger, Ledger.foldAt);
    expect(disk.value, contains('日记正文'));
    final delete = await ledger.append(
      type: 'diary.delete',
      by: 'user',
      body: {'day': '2026-12-01'},
    );
    expect(delete.outcome, LedgerOutcome.applied);
    expect(disk.value, isNot(contains('日记正文')));
  });

  test(
    'a forget folds even when the checkpoint has text but no seen ids',
    () async {
      final disk = _Disk();
      final ledger = await _opened(disk);
      await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: _put('secret', '秘密内容'),
      );
      await _puts(ledger, Ledger.foldAt - 1);
      await ledger.close();
      // A valid file whose checkpoint holds the text but records no ids.
      disk.value = jsonEncode(disk.json..['checkpoint']['seen'] = {});
      expect(checkpointOf('s1', disk.json['checkpoint']), isNotNull);
      final reopened = await _opened(disk);
      expect(disk.value, contains('秘密内容'));
      final forget = await reopened.append(
        type: 'entry.forget',
        by: 'user',
        body: {'entry': 'secret'},
      );
      expect(forget.outcome, LedgerOutcome.applied);
      expect(disk.value, isNot(contains('秘密内容')));
    },
  );

  test('n written as 1.0 is the integer 1 (§2)', () async {
    final disk = _Disk();
    final ledger = await _opened(disk);
    await _puts(ledger, 1);
    await ledger.close();
    disk.value = disk.value!.replaceFirst('"n":1,', '"n":1.0,');
    expect(disk.value, contains('"n":1.0,'));
    final reopened = await _opened(disk);
    final next = await reopened.append(
      type: 'entry.put',
      by: 'user',
      body: _put('b', 'b'),
    );
    expect(next.id, 'devA:2');
  });

  test('setLocal folds a long tail too', () async {
    final ops = [
      for (var i = 1; i <= 200; i++)
        {
          'id': 'devA:$i',
          'device': 'devA',
          'n': i,
          'at': '2026-12-02T08:00:00.000Z',
          'by': 'user',
          'type': 'entry.put',
          'body': _put('e$i', 't$i'),
        },
    ];
    final disk = _Disk(
      jsonEncode({
        'schema_version': 1,
        'space': 's1',
        'device': 'devA',
        'ops': ops,
        'local': <String, dynamic>{},
      }),
    );
    final ledger = await _opened(disk);
    await ledger.setLocal('diary', {'attempts': 1});
    expect(disk.json['ops'], isEmpty);
    expect(disk.json['n'], 200);
    expect(disk.json['local'], {
      'diary': {'attempts': 1},
    });
    final next = await ledger.append(
      type: 'entry.put',
      by: 'user',
      body: _put('z', 'z'),
    );
    expect(next.id, 'devA:201');
  });

  test('n may reach 2^53-1 and the file still opens', () async {
    final disk = _Disk();
    final ledger = await _opened(disk);
    await _puts(ledger, 1);
    await ledger.close();
    disk.value = jsonEncode(disk.json..['n'] = Ledger.maxSafeN - 1);
    final reopened = await _opened(disk);
    final last = await reopened.append(
      type: 'entry.put',
      by: 'user',
      body: _put('last', 'last'),
    );
    expect(last.id, 'devA:${Ledger.maxSafeN}');
    expect(last.outcome, LedgerOutcome.applied);
    // Past the last n nothing more can be written, but nothing breaks.
    final over = await reopened.append(
      type: 'entry.put',
      by: 'user',
      body: _put('over', 'over'),
    );
    expect(over.accepted, isFalse);
    await reopened.close();
    final again = await _opened(disk);
    expect(again.entries.keys, containsAll(['last']));
  });

  test('a forget redacts an earlier put in the ops at once', () async {
    final disk = _Disk();
    final ledger = await _opened(disk);
    await _puts(ledger, Ledger.foldAt);
    await ledger.append(
      type: 'entry.put',
      by: 'user',
      body: _put('secret', '秘密内容'),
    );
    expect(disk.value, contains('秘密内容'));
    await ledger.append(
      type: 'entry.forget',
      by: 'user',
      body: {'entry': 'secret'},
    );
    expect(disk.value, isNot(contains('秘密内容')));
  });

  group('version 1 files', () {
    Future<_Disk> v1(int count) async {
      final ops = <Object?>[];
      for (var i = 1; i <= count; i++) {
        ops.add({
          'id': 'devA:$i',
          'device': 'devA',
          'n': i,
          'at': '2026-12-02T08:00:00.000Z',
          'by': 'user',
          'type': 'entry.put',
          'body': _put('e$i', 'text $i'),
        });
      }
      // An invalid op of this device still takes its n.
      ops.add({'id': 'devA:${count + 5}', 'junk': true});
      return _Disk(
        jsonEncode({
          'schema_version': 1,
          'space': 's1',
          'device': 'devA',
          'ops': ops,
          'local': {'imported': <String>[]},
        }),
      );
    }

    test('open as the tail of an empty checkpoint, write version 2', () async {
      final disk = await v1(3);
      final before = disk.json['ops'] as List;
      final ledger = await _opened(disk);
      _sameJson(ledger.state, replay('s1', before));
      final next = await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: _put('new', 'new'),
      );
      expect(next.id, 'devA:9');
      final file = disk.json;
      expect(file['schema_version'], 2);
      expect(file['n'], 9);
      expect(file['ops'], hasLength(before.length + 1));
      expect(file['local'], {'imported': <String>[]});
    });

    test('a long version 1 log folds on the first write', () async {
      final disk = await v1(300);
      final ledger = await _opened(disk);
      await ledger.append(type: 'entry.put', by: 'user', body: _put('n', 'n'));
      final file = disk.json;
      expect(file['ops'], isEmpty);
      expect(file['n'], 306);
      // The invalid op counted as dropped is part of the folded state.
      expect(file['checkpoint']['state']['dropped'], 1);
      expect(file['checkpoint']['seen'], {
        'devA': [
          [1, 300],
          [306, 306],
        ],
      });
    });
  });

  group('a damaged version 2 file is never opened or overwritten', () {
    Future<void> expectDamaged(
      Map<String, dynamic> Function(Map<String, dynamic>) edit,
    ) async {
      final disk = _Disk();
      final ledger = await _opened(disk);
      await _puts(ledger, Ledger.foldAt + 2);
      await ledger.close();
      final raw = jsonEncode(edit(disk.json));
      disk.value = raw;
      final reopened = _ledger(disk);
      await reopened.open();
      expect(reopened.available, isFalse);
      expect(reopened.damaged, isTrue);
      expect(disk.value, raw);
    }

    test('missing n', () => expectDamaged((f) => f..remove('n')));
    test('negative n', () => expectDamaged((f) => f..['n'] = -1));
    test(
      'missing checkpoint',
      () => expectDamaged((f) => f..remove('checkpoint')),
    );
    test(
      'checkpoint of another space',
      () => expectDamaged((f) {
        f['checkpoint']['state']['space'] = 's2';
        return f;
      }),
    );
    test(
      'touching seen ranges',
      () => expectDamaged((f) {
        f['checkpoint']['seen'] = {
          'devA': [
            [1, 5],
            [6, 130],
          ],
        };
        return f;
      }),
    );
    test(
      'an entry without op',
      () => expectDamaged((f) {
        ((f['checkpoint']['state']['entries'] as Map).values.first as Map)
            .remove('op');
        return f;
      }),
    );
    test('a cache key', () => expectDamaged((f) => f..['cache'] = {}));
    test('version 3', () => expectDamaged((f) => f..['schema_version'] = 3));
  });

  test('n stays above the checkpoint seen ids of this device', () async {
    final disk = _Disk();
    final ledger = await _opened(disk);
    await _puts(ledger, Ledger.foldAt);
    await ledger.close();
    disk.value = jsonEncode(disk.json..['n'] = 3);
    final reopened = await _opened(disk);
    final next = await reopened.append(
      type: 'entry.put',
      by: 'user',
      body: _put('z', 'z'),
    );
    expect(next.id, 'devA:${Ledger.foldAt + 1}');
  });

  // Not a pass/fail gate on speed (machines differ); it prints the numbers
  // and only fails on a gross regression.
  test('open time is near linear in the log (5000 and 20000 ops)', () async {
    String v1Log(int count) {
      final ops = <Object?>[];
      for (var i = 1; i <= count; i++) {
        final body = switch (i % 3) {
          0 => _todo('t$i'),
          1 => _put('e${i % 700}', 'text $i'),
          _ => {
            'request': 'u$i',
            'input': {
              'op': 'update',
              'kind': 'todo',
              'id': lifeId('req-t${(i ~/ 3) * 3}'),
              'title': 'title $i',
            },
          },
        };
        ops.add({
          'id': 'devA:$i',
          'device': 'devA',
          'n': i,
          'at': '2026-12-02T08:00:00.000Z',
          'by': 'user',
          'type': i % 3 == 1 ? 'entry.put' : 'life.apply',
          'body': body,
        });
      }
      return jsonEncode({
        'schema_version': 1,
        'space': 's1',
        'device': 'devA',
        'ops': ops,
        'local': <String, dynamic>{},
      });
    }

    final times = <int, int>{};
    for (final count in [5000, 20000]) {
      final disk = _Disk(v1Log(count));
      final watch = Stopwatch()..start();
      final ledger = await _opened(disk);
      final replayAll = watch.elapsedMilliseconds;
      await ledger.append(type: 'entry.put', by: 'user', body: _put('x', 'x'));
      final state = jsonDecode(jsonEncode(ledger.state));
      await ledger.close();
      watch.reset();
      final folded = await _opened(disk);
      final reopen = watch.elapsedMilliseconds;
      _sameJson(folded.state, state);
      times[count] = replayAll;
      // ignore: avoid_print
      print(
        '$count ops: replay ${replayAll}ms, reopen from checkpoint '
        '${reopen}ms, file ${disk.value!.length ~/ 1024} KiB',
      );
      expect(reopen, lessThan(2000));
    }
    // 4x the ops should cost well under 16x (the old quadratic shape).
    expect(times[20000]!, lessThan(times[5000]! * 10 + 200));
  });
}
