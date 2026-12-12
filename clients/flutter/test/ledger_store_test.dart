import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' hide same;
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/ledger/legacy_import.dart';
import 'package:nova_mobile/ledger/primitives.dart';
import 'package:nova_mobile/ledger/replay.dart';
import 'package:nova_mobile/personal/life_reducer.dart' as legacy_life;
import 'package:nova_mobile/personal/local_life.dart';

// §7 single-writer ledger file and §8 migration (09-ledger-spec.md).

class _Disk implements LifePersistence {
  _Disk([this.value]);
  String? value;
  int writes = 0, failNext = 0;
  bool failReads = false;
  @override
  Future<String?> read() async {
    if (failReads) throw const FileSystemException('unreadable');
    return value;
  }

  @override
  Future<void> write(String next) async {
    if (failNext > 0) {
      failNext -= 1;
      throw const FileSystemException('disk full');
    }
    writes += 1;
    value = next;
  }

  Map<String, dynamic> get json => jsonDecode(value!) as Map<String, dynamic>;
}

class _Source implements LegacySource {
  _Source(this.content);
  String? content;
  bool deleted = false, failDelete = false;
  int reads = 0;
  @override
  Future<String?> read() async {
    reads += 1;
    return deleted ? null : content;
  }

  @override
  Future<void> delete() async {
    if (failDelete) throw const FileSystemException('delete failed');
    deleted = true;
  }
}

DateTime Function() _clock() {
  var tick = 0;
  return () => DateTime.utc(2026, 12, 2, 8).add(Duration(seconds: tick++));
}

Ledger _ledger(
  LifePersistence disk, {
  LedgerLegacy? legacy,
  bool readOnly = false,
  String device = 'devA',
}) => Ledger(
  disk,
  space: 's1',
  legacy: legacy,
  readOnly: readOnly,
  now: _clock(),
  newDevice: () => device,
);

Map<String, dynamic> _put(String entry, String text) => {
  'entry': entry,
  'kind': 'fact',
  'origin': 'stated',
  'content': {'text': text},
  'evidence': <dynamic>[],
};

Map<String, dynamic> _todo(String title) => {
  'request': 'req-$title',
  'input': {'op': 'create', 'kind': 'todo', 'title': title},
};

Object? _plain(Object? value) => jsonDecode(jsonEncode(value));

/// §7.1: the state the file holds, from its checkpoint and ops.
Object? _diskState(_Disk disk) =>
    replayFrom('s1', disk.json['checkpoint'], disk.json['ops'])['state'];

void _sameJson(Object? actual, Object? expected, [String? reason]) => expect(
  equalJson(_plain(actual), _plain(expected)),
  isTrue,
  reason: '${reason ?? ''}\n${jsonEncode(actual)}\n!=\n${jsonEncode(expected)}',
);

// ---- realistic legacy files ----

const _memoryFile = '''
{"schema_version":1,"entries":[
 {"id":"0b9f8c1e-1d2a-4c3b-9e8f-7a6b5c4d3e2f","kind":"preference","text":"喜欢绿茶","quote":"我喜欢绿茶","createdAt":"2026-11-01T08:00:00.000Z","forgottenAt":null},
 {"id":"persona:nova:rain","kind":"fact","text":"NearSide likes rain","quote":"I like rain","createdAt":"2026-10-01T00:00:00.000Z","forgottenAt":null},
 {"id":"1c2d3e4f-5a6b-4c7d-8e9f-0a1b2c3d4e5f","kind":"fact","text":"住在杭州","quote":"我住在杭州西湖边","createdAt":"2026-11-02T08:00:00.123456Z","forgottenAt":null,"origin":"observed","source":"message:c1:3"},
 {"id":"2d3e4f5a-6b7c-4d8e-9f0a-1b2c3d4e5f6a","kind":"fact","text":"","quote":"","createdAt":"2026-11-03T08:00:00.000Z","forgottenAt":"2026-11-04T09:00:00.000Z","origin":"observed","source":"message:c1:5"},
 {"id":"3e4f5a6b-7c8d-4e9f-8a1b-2c3d4e5f6a7b","kind":"preference","text":"","quote":"","createdAt":"2026-11-03T16:00:00+08:00","forgottenAt":"2026-11-05T10:00:00.000Z"},
 {"id":"persona:nova:old","kind":"fact","text":"","quote":"","createdAt":"2026-10-01T00:00:00.000Z","forgottenAt":"2026-10-02T00:00:00.000Z"}
]}''';

final _memoryExpected = [
  {
    'id': '0b9f8c1e-1d2a-4c3b-9e8f-7a6b5c4d3e2f',
    'kind': 'preference',
    'origin': 'stated',
    'written_by': 'user',
    'deleted': null,
    'content': {'text': '喜欢绿茶'},
    'evidence': [
      {
        'ref': 'legacy:memory:0b9f8c1e-1d2a-4c3b-9e8f-7a6b5c4d3e2f',
        'quote': '我喜欢绿茶',
      },
    ],
    'hashes': <dynamic>[],
    'valid_until': null,
    'created_at': '2026-11-01T08:00:00.000Z',
    'updated_at': '2026-11-01T08:00:00.000Z',
  },
  {
    'id': 'persona:nova:rain',
    'kind': 'fact',
    'origin': 'stated',
    'written_by': 'user',
    'deleted': null,
    'content': {'text': 'NearSide likes rain'},
    'evidence': [
      {'ref': 'legacy:memory:persona:nova:rain', 'quote': 'I like rain'},
    ],
    'hashes': <dynamic>[],
    'valid_until': null,
    'created_at': '2026-10-01T00:00:00.000Z',
    'updated_at': '2026-10-01T00:00:00.000Z',
  },
  {
    'id': '1c2d3e4f-5a6b-4c7d-8e9f-0a1b2c3d4e5f',
    'kind': 'fact',
    'origin': 'inferred',
    'written_by': 'model',
    'deleted': null,
    'content': {'text': '住在杭州'},
    'evidence': [
      {'ref': 'message:c1:3', 'quote': '我住在杭州西湖边'},
    ],
    'hashes': <dynamic>[],
    'valid_until': null,
    'created_at': '2026-11-02T08:00:00.123456Z',
    'updated_at': '2026-11-02T08:00:00.123456Z',
  },
  {
    'id': '2d3e4f5a-6b7c-4d8e-9f0a-1b2c3d4e5f6a',
    'kind': 'fact',
    'origin': 'inferred',
    'written_by': 'user',
    'deleted': 'user',
    'content': <String, dynamic>{},
    'evidence': <dynamic>[],
    'hashes': <dynamic>[],
    'valid_until': null,
    'created_at': '2026-11-03T08:00:00.000Z',
    'updated_at': '2026-11-04T09:00:00.000Z',
  },
  {
    'id': '3e4f5a6b-7c8d-4e9f-8a1b-2c3d4e5f6a7b',
    'kind': 'preference',
    'origin': 'stated',
    'written_by': 'user',
    'deleted': 'user',
    'content': <String, dynamic>{},
    'evidence': <dynamic>[],
    'hashes': <dynamic>[],
    'valid_until': null,
    // +08:00 reformatted to UTC, same instant.
    'created_at': '2026-11-03T08:00:00.000Z',
    'updated_at': '2026-11-05T10:00:00.000Z',
  },
  {
    'id': 'persona:nova:old',
    'kind': 'fact',
    'origin': 'stated',
    'written_by': 'user',
    'deleted': 'user',
    'content': <String, dynamic>{},
    'evidence': <dynamic>[],
    'hashes': <dynamic>[],
    'valid_until': null,
    'created_at': '2026-10-01T00:00:00.000Z',
    'updated_at': '2026-10-02T00:00:00.000Z',
  },
];

/// local-life-v2.json as LocalLife writes it, built with the legacy reducer.
Map<String, dynamic> _lifeData() {
  var state = legacy_life.emptyLife();
  final receipts = <String, dynamic>{};
  Map<String, dynamic> run(String id, Map<String, dynamic> input) {
    final reduced = legacy_life.reduceLife(state, input, id);
    state = reduced.state;
    receipts[id] = {
      'hash': legacy_life.lifeFingerprint(input),
      'result': reduced.result,
    };
    return reduced.result;
  }

  final goal = run('op-goal', {
    'op': 'create',
    'kind': 'goal',
    'title': '跑半马',
    'success_criteria': '完赛',
  });
  run('op-todo', {
    'op': 'create',
    'kind': 'todo',
    'title': '买跑鞋',
    'due': '2026-12-10',
    'goal_id': goal['id'],
    'importance': 'high',
  });
  final idea = run('op-idea', {
    'op': 'create',
    'kind': 'idea',
    'title': '写一篇跑步日志',
    'note': '记录配速',
  });
  // A news-derived idea carries extra fields that convert copies onto the row.
  final ideaRow = (state['ideas'] as List).single as Map<String, dynamic>;
  ideaRow['provenance_refs'] = ['news:42'];
  ideaRow['sources'] = [
    {'title': 'Runner weekly', 'url': 'https://example.com/r'},
  ];
  ideaRow['news_source'] = {'article_id': 'a42', 'title': 'Runner weekly'};
  run('op-convert', {
    'op': 'convert',
    'id': idea['id'],
    'target': 'todo',
    'expected_version': 1,
  });
  run('op-profile', {'op': 'profile', 'about': '夜跑爱好者', 'expected_version': 0});
  return {'schema_version': 2, 'state': state, 'receipts': receipts};
}

const _diaryFile = '''
{"schema_version":1,
 "entries":[
  {"id":"diary:2026-11-20","day":"2026-11-20","text":"今天和朋友去爬山，很开心。","mood":"bright","generated_at":"2026-11-21T01:00:00.000Z","sources":["message:c1:1","life:todo:abc"]},
  {"id":"demo-2026-11-18","day":"2026-11-18","text":"示例日记","sources":[]},
  {"id":"diary:2026-11-17","day":"2026-11-17","text":"写完又被删掉的一天","sources":["message:c1:9"],"generated_at":"2026-11-18T02:00:00.000Z"}
 ],
 "deleted":["2026-11-19","2026-11-17"],
 "attempts":{"2026-11-21":{"count":2,"at":"2026-11-22T00:00:00.000Z"}},
 "state":"failed"}''';

LedgerLegacy _legacyOf({_Source? memory, _Source? life, _Source? diary}) =>
    LedgerLegacy(memory: memory, life: life, diary: diary);

void main() {
  test(
    'a fresh open has a device, an empty state and writes nothing',
    () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      expect(ledger.available, isTrue);
      expect(ledger.device, 'devA');
      _sameJson(ledger.state, emptyState('s1'));
      expect(disk.writes, 0);
    },
  );

  test('appends take increasing n, persist, and notify', () async {
    final disk = _Disk();
    final ledger = _ledger(disk);
    await ledger.open();
    var notified = 0;
    ledger.addListener(() => notified += 1);
    final a = await ledger.append(
      type: 'entry.put',
      by: 'user',
      body: _put('e1', 'tea'),
    );
    final b = await ledger.append(
      type: 'life.apply',
      by: 'user',
      body: _todo('milk'),
    );
    expect([a.id, b.id], ['devA:1', 'devA:2']);
    expect(
      [a.outcome, b.outcome],
      [LedgerOutcome.applied, LedgerOutcome.applied],
    );
    expect(notified, 2);
    final file = disk.json;
    expect(file.keys.toSet(), {
      'schema_version',
      'space',
      'device',
      'n',
      'checkpoint',
      'ops',
      'local',
    });
    expect(file['schema_version'], 2);
    expect(file['n'], 2);
    _sameJson(file['checkpoint'], emptyCheckpoint('s1'));
    expect(file['device'], 'devA');
    final ops = file['ops'] as List;
    expect(ops.map((op) => op['n']), [1, 2]);
    for (final op in ops) {
      expect(isTimestamp(op['at']), isTrue);
    }
    expect(ops.first['at'], '2026-12-02T08:00:00.000Z');
    _sameJson(replay('s1', ops), ledger.state);
    expect((ledger.entries['e1'] as Map)['op'], 'devA:1');
    expect(((ledger.life['todos'] as List).single as Map)['title'], 'milk');
  });

  test('state views are read-only and never alias the caller', () async {
    final ledger = _ledger(_Disk());
    await ledger.open();
    final body = _put('e1', 'tea');
    await ledger.append(type: 'entry.put', by: 'user', body: body);
    (body['content'] as Map)['text'] = 'changed';
    expect(((ledger.entries['e1'] as Map)['content'] as Map)['text'], 'tea');
    expect(() => ledger.entries['x'] = 1, throwsUnsupportedError);
    expect(
      () => ((ledger.entries['e1'] as Map)['content'] as Map)['text'] = 'x',
      throwsUnsupportedError,
    );
    expect(
      () => ((ledger.entries['e1'] as Map)['evidence'] as List).add(1),
      throwsUnsupportedError,
    );
    expect(() => (ledger.state['life'] as Map).clear(), throwsUnsupportedError);
  });

  group('reopen', () {
    Future<_Disk> written() async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      await ledger.append(type: 'entry.put', by: 'user', body: _put('e1', 'a'));
      await ledger.append(type: 'life.apply', by: 'user', body: _todo('t'));
      await ledger.append(
        type: 'diary.write',
        by: 'model',
        body: {
          'day': '2026-12-01',
          'text': 'd',
          'sources': <dynamic>[],
          'generated_at': '2026-12-02T00:00:00Z',
        },
      );
      await ledger.close();
      return disk;
    }

    test('restores the identical state by replaying the log', () async {
      final disk = await written();
      final reopened = _ledger(disk);
      await reopened.open();
      _sameJson(reopened.state, _diskState(disk));
      final next = await reopened.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e2', 'b'),
      );
      expect(next.id, 'devA:4');
    });

    test(
      'a cache key from an earlier build is ignored and dropped on write',
      () async {
        final disk = await written();
        // A version 1 file (§7): no n, no checkpoint; it may carry `cache`.
        final file = disk.json
          ..remove('n')
          ..remove('checkpoint')
          ..['schema_version'] = 1;
        // Wrong on purpose: an open that used it would show no entries.
        file['cache'] = {
          'count': (file['ops'] as List).length,
          'hash': h(jsonEncode(file['ops'])),
          'state': emptyState('s1'),
        };
        disk.value = jsonEncode(file);
        final reopened = _ledger(disk);
        await reopened.open();
        expect(reopened.available, isTrue);
        _sameJson(reopened.state, replay('s1', file['ops']));
        expect(reopened.entries.keys, ['e1']);
        await reopened.append(
          type: 'entry.put',
          by: 'user',
          body: _put('e2', 'b'),
        );
        expect(disk.json.containsKey('cache'), isFalse);
        await reopened.close();
        final again = _ledger(disk);
        await again.open();
        expect(again.entries.keys, ['e1', 'e2']);
      },
    );

    test('n continues past the largest n of this device in the log', () async {
      final disk = await written();
      final file = disk.json;
      (file['ops'] as List)
        ..add({
          'id': 'devA:9',
          'device': 'devA',
          'n': 9,
          'at': 'bad',
          'by': 'user',
          'type': 'entry.put',
          'body': <String, dynamic>{},
        })
        ..add({'id': 'devA:12', 'junk': true});
      disk.value = jsonEncode(file);
      final reopened = _ledger(disk);
      await reopened.open();
      expect(reopened.dropped, 2);
      final next = await reopened.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e9', 'x'),
      );
      expect(next.id, 'devA:13');
      expect(next.outcome, LedgerOutcome.applied);
    });
  });

  test(
    'append takes an explicit at as data, formatted like the clock',
    () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      final first = await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e1', 'a'),
        at: DateTime.parse('2026-10-01T08:30:00+08:00'),
      );
      expect(first.at, '2026-10-01T00:30:00.000Z');
      final second = await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e2', 'b'),
        at: DateTime.utc(2020, 1, 1, 0, 0, 0, 1, 2),
      );
      expect(second.at, '2020-01-01T00:00:00.001002Z');
      // Still appended in call order with increasing n, whatever `at` says.
      expect([first.id, second.id], ['devA:1', 'devA:2']);
      expect((ledger.entries['e1'] as Map)['created_at'], first.at);
      expect((ledger.entries['e2'] as Map)['created_at'], second.at);
      expect(ledger.entries.keys, ['e1', 'e2']);
      final third = await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e3', 'c'),
      );
      expect(third.at, '2026-12-02T08:00:00.000Z');
      final ops = disk.json['ops'] as List;
      expect(ops.map((op) => op['at']), [first.at, second.at, third.at]);
    },
  );

  test('a rejected op is not persisted and changes nothing', () async {
    final disk = _Disk();
    final ledger = _ledger(disk);
    await ledger.open();
    await ledger.append(type: 'entry.put', by: 'user', body: _put('e1', 'a'));
    final before = disk.value;
    final state = jsonEncode(ledger.state);
    var notified = 0;
    ledger.addListener(() => notified += 1);
    final rejected = await ledger.append(
      type: 'entry.put',
      by: 'user',
      body: {..._put('e1', 'b'), 'origin': 'inferred'},
    );
    expect(rejected.accepted, isFalse);
    expect(rejected.outcome, LedgerOutcome.dropped);
    expect(rejected.reason, 'rejected');
    final badBody = await ledger.append(
      type: 'entry.forget',
      by: 'model',
      body: {'entry': 'e1'},
    );
    expect(badBody.reason, 'by');
    final stale = await ledger.append(
      type: 'entry.retire',
      by: 'model',
      body: {'entry': 'e1', 'base': 'devA:1'},
    );
    expect(stale.outcome, LedgerOutcome.dropped);
    final unknown = await ledger.append(type: 'x.y', by: 'user', body: {});
    expect(unknown.outcome, LedgerOutcome.skipped);
    expect(disk.value, before);
    expect(jsonEncode(ledger.state), state);
    expect(ledger.dropped, 0);
    expect(notified, 0);
    final next = await ledger.append(
      type: 'life.apply',
      by: 'user',
      body: _todo('t'),
    );
    expect(next.id, 'devA:2');
    // A repeated life request is accepted, unchanged and not written.
    final writes = disk.writes;
    final repeat = await ledger.append(
      type: 'life.apply',
      by: 'user',
      body: _todo('t'),
    );
    expect(repeat.outcome, LedgerOutcome.unchanged);
    expect(repeat.accepted, isTrue);
    expect(disk.writes, writes);
    final conflict = await ledger.append(
      type: 'life.apply',
      by: 'user',
      body: {
        'request': 'req-t',
        'input': {'op': 'create', 'kind': 'todo', 'title': 'other'},
      },
    );
    expect(conflict.reason, 'op_id_conflict');
  });

  test(
    'a failed write leaves the state as it was and a retry succeeds',
    () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      await ledger.append(type: 'life.apply', by: 'user', body: _todo('a'));
      final before = disk.value;
      final state = jsonEncode(ledger.state);
      var notified = 0;
      ledger.addListener(() => notified += 1);
      disk.failNext = 1;
      await expectLater(
        ledger.append(type: 'life.apply', by: 'user', body: _todo('b')),
        throwsA(isA<FileSystemException>()),
      );
      expect(jsonEncode(ledger.state), state);
      expect(disk.value, before);
      expect(notified, 0);
      final retry = await ledger.append(
        type: 'life.apply',
        by: 'user',
        body: _todo('b'),
      );
      expect(retry.id, 'devA:2');
      expect(retry.outcome, LedgerOutcome.applied);
      expect((ledger.life['todos'] as List).length, 2);
      _sameJson(_diskState(disk), ledger.state);

      // The same for a forget, whose write also redacts the log.
      await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e1', 'zz'),
      );
      final beforeForget = disk.value;
      final forgetState = jsonEncode(ledger.state);
      disk.failNext = 1;
      await expectLater(
        ledger.append(type: 'entry.forget', by: 'user', body: {'entry': 'e1'}),
        throwsA(isA<FileSystemException>()),
      );
      expect(jsonEncode(ledger.state), forgetState);
      expect(disk.value, beforeForget);
      final forget = await ledger.append(
        type: 'entry.forget',
        by: 'user',
        body: {'entry': 'e1'},
      );
      expect(forget.id, 'devA:4');
      expect(disk.value, isNot(contains('zz')));
    },
  );

  test('forget redacts the whole file', () async {
    final disk = _Disk();
    final memory = _Source(_memoryFile);
    final diary = _Source(_diaryFile);
    final ledger = _ledger(
      disk,
      legacy: _legacyOf(memory: memory, diary: diary),
    );
    await ledger.open();
    expect(memory.deleted, isTrue);
    await ledger.append(
      type: 'entry.put',
      by: 'user',
      body: {
        ..._put('e1', 'secret coffee'),
        'evidence': [
          {'ref': 'message:c2:1', 'quote': 'coffee quote'},
        ],
      },
    );
    await ledger.append(
      type: 'extract.commit',
      by: 'model',
      body: {
        'sources': [
          {'ref': 'message:c2:2', 'hash': 'a' * 64},
        ],
        'puts': [
          {
            'entry': keyedId('fact', 'tea'),
            'kind': 'fact',
            'origin': 'inferred',
            'content': {'text': 'model tea'},
            'evidence': [
              {'ref': 'message:c2:2', 'quote': 'model quote'},
            ],
          },
        ],
      },
    );
    for (final text in [
      '喜欢绿茶',
      '我喜欢绿茶',
      'secret coffee',
      'coffee quote',
      'model tea',
      'model quote',
    ]) {
      expect(disk.value, contains(text));
    }
    final forgets = [
      '0b9f8c1e-1d2a-4c3b-9e8f-7a6b5c4d3e2f',
      'e1',
      keyedId('fact', 'tea'),
    ];
    for (final id in forgets) {
      final result = await ledger.append(
        type: 'entry.forget',
        by: 'user',
        body: {'entry': id},
      );
      expect(result.outcome, LedgerOutcome.applied);
    }
    for (final text in [
      '喜欢绿茶',
      '我喜欢绿茶',
      'secret coffee',
      'coffee quote',
      'model tea',
      'model quote',
    ]) {
      expect(disk.value, isNot(contains(text)), reason: text);
    }
    // What was not forgotten survives (folded into the checkpoint).
    expect(RegExp('住在杭州').allMatches(disk.value!).length, 2);
    expect((ledger.forgotten).keys, contains('a' * 64));
    _sameJson(_diskState(disk), ledger.state);
    await ledger.close();
    final reopened = _ledger(disk);
    await reopened.open();
    _sameJson(reopened.state, _diskState(disk));
  });

  test('diary.delete redacts the day', () async {
    final disk = _Disk();
    final memory = _Source(_memoryFile);
    final diary = _Source(_diaryFile);
    final ledger = _ledger(
      disk,
      legacy: _legacyOf(memory: memory, diary: diary),
    );
    await ledger.open();
    await ledger.append(
      type: 'diary.write',
      by: 'model',
      body: {
        'day': '2026-11-25',
        'text': '秘密的一天',
        'sources': ['message:c3:1'],
        'generated_at': '2026-11-26T00:00:00Z',
      },
    );
    expect(disk.value, contains('今天和朋友去爬山'));
    await ledger.append(
      type: 'diary.delete',
      by: 'user',
      body: {'day': '2026-11-20'},
    );
    expect(disk.value, isNot(contains('今天和朋友去爬山')));
    expect(disk.value, contains('秘密的一天'));
    await ledger.append(
      type: 'diary.delete',
      by: 'user',
      body: {'day': '2026-11-25'},
    );
    expect(disk.value, isNot(contains('秘密的一天')));
    expect((ledger.diary['closed'] as Map).keys.toSet(), {
      '2026-11-17',
      '2026-11-19',
      '2026-11-20',
      '2026-11-25',
    });
    _sameJson(_diskState(disk), ledger.state);
  });

  test(
    'a second writer on the same file is unavailable; readers coexist',
    () async {
      final disk = _Disk();
      final writer = _ledger(disk);
      await writer.open();
      await writer.append(type: 'entry.put', by: 'user', body: _put('e1', 'a'));
      final second = _ledger(disk, device: 'devB');
      await second.open();
      expect(second.available, isFalse);
      await expectLater(
        second.append(type: 'entry.put', by: 'user', body: _put('e2', 'b')),
        throwsA(isA<LedgerFailure>()),
      );
      final writes = disk.writes;
      final reader = _ledger(disk, readOnly: true);
      await reader.open();
      expect(reader.available, isTrue);
      expect((reader.entries['e1'] as Map)['op'], 'devA:1');
      await expectLater(
        reader.append(type: 'entry.put', by: 'user', body: _put('e3', 'c')),
        throwsA(
          isA<LedgerFailure>().having(
            (f) => f.code,
            'code',
            'ledger_read_only',
          ),
        ),
      );
      await expectLater(reader.setLocal('k', 1), throwsA(isA<LedgerFailure>()));
      // A snapshot: later writes are not seen.
      await writer.append(type: 'entry.put', by: 'user', body: _put('e4', 'd'));
      expect(reader.entries.containsKey('e4'), isFalse);
      expect(disk.writes, writes + 1);
      await writer.close();
      final third = _ledger(disk, device: 'devC');
      await third.open();
      expect(third.available, isTrue);
      expect(third.device, 'devA');
    },
  );

  test(
    'file-backed: second writer by another spelling, corrupt file and reset',
    () async {
      final dir = await Directory.systemTemp.createTemp('ledger_store_test');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/space/ledger-v1.json';
      final writer = _ledger(FileLifePersistence(File(path)));
      await writer.open();
      await writer.append(type: 'entry.put', by: 'user', body: _put('e1', 'a'));
      final alias = _ledger(
        FileLifePersistence(File('${dir.path}/space/../space/ledger-v1.json')),
      );
      await alias.open();
      expect(alias.available, isFalse);
      await writer.close();

      // An abandoned temporary file is purged on open.
      final pending = File('$path.0b9f8c1e-1d2a-4c3b-9e8f-7a6b5c4d3e2f.pending')
        ..writeAsStringSync('half');
      final bytes = [0x7b, 0xff, 0xfe, 0x22];
      File(path).writeAsBytesSync(bytes);
      final broken = _ledger(FileLifePersistence(File(path)));
      await broken.open();
      expect(pending.existsSync(), isFalse);
      expect(broken.available, isFalse);
      _sameJson(broken.state, emptyState('s1'));
      await expectLater(
        broken.append(type: 'entry.put', by: 'user', body: _put('e2', 'b')),
        throwsA(isA<LedgerFailure>()),
      );
      expect(File(path).readAsBytesSync(), bytes);
      await broken.resetUnavailable();
      expect(broken.available, isTrue);
      final corrupt = dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.contains('ledger-v1.json.corrupt-'))
          .single;
      expect(corrupt.readAsBytesSync(), bytes);
      expect(
        (jsonDecode(File(path).readAsStringSync()) as Map)['ops'],
        isEmpty,
      );
      final appended = await broken.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e2', 'b'),
      );
      expect(appended.id, 'devA:1');
      await expectLater(
        broken.resetUnavailable(),
        throwsA(isA<LedgerFailure>()),
      );
    },
  );

  test('invalid files are unavailable and never overwritten', () async {
    for (final raw in [
      '',
      'not json',
      '[]',
      '{"schema_version":2,"space":"s1","device":"d","ops":[],"local":{}}',
      '{"schema_version":1,"space":"s2","device":"d","ops":[],"local":{}}',
      '{"schema_version":1,"space":"s1","device":"bad device","ops":[],"local":{}}',
      '{"schema_version":1,"space":"s1","device":"d","ops":{},"local":{}}',
      '{"schema_version":1,"space":"s1","device":"d","ops":[]}',
      '{"schema_version":1,"space":"s1","device":"d","ops":[],"local":{},"x":1}',
    ]) {
      final disk = _Disk(raw);
      final memory = _Source(_memoryFile);
      final ledger = _ledger(disk, legacy: _legacyOf(memory: memory));
      await ledger.open();
      expect(ledger.available, isFalse, reason: raw);
      expect(disk.value, raw);
      expect(memory.reads, 0, reason: 'a damaged ledger is no import');
      expect(memory.deleted, isFalse);
      await ledger.resetUnavailable();
      expect(ledger.available, isTrue);
      expect(disk.json['ops'], isEmpty);
      // Reset deletes the legacy files (§8).
      expect(memory.deleted, isTrue);
    }
    final unreadable = _Disk('{}')..failReads = true;
    final ledger = _ledger(unreadable);
    await ledger.open();
    expect(ledger.available, isFalse);
    expect(unreadable.writes, 0);
  });

  test('the local section round-trips and survives appends', () async {
    final disk = _Disk();
    final ledger = _ledger(disk);
    await ledger.open();
    await ledger.setLocal('diary', {
      'attempts': {
        '2026-12-01': {'count': 1, 'at': '2026-12-02T00:00:00.000Z'},
      },
      'state': 'failed',
    });
    await ledger.append(type: 'entry.put', by: 'user', body: _put('e1', 'a'));
    await ledger.append(
      type: 'entry.forget',
      by: 'user',
      body: {'entry': 'e1'},
    );
    final value = ledger.local('diary') as Map;
    value['state'] = 'mutated';
    expect((ledger.local('diary') as Map)['state'], 'failed');
    disk.failNext = 1;
    await expectLater(ledger.setLocal('diary', null), throwsA(anything));
    expect(ledger.local('diary'), isNotNull);
    await ledger.close();
    final reopened = _ledger(disk);
    await reopened.open();
    _sameJson(reopened.local('diary'), {
      'attempts': {
        '2026-12-01': {'count': 1, 'at': '2026-12-02T00:00:00.000Z'},
      },
      'state': 'failed',
    });
    expect(reopened.local('missing'), isNull);
    expect(disk.json['ops'], hasLength(2));
  });

  group('migration', () {
    test('a life row with odd field types loses those fields, not the '
        'import', () async {
      final disk = _Disk();
      final memory = _Source(_memoryFile);
      final diary = _Source(_diaryFile);
      final life = _Source(
        jsonEncode({
          'schema_version': 2,
          'state': {
            'todos': [
              {
                'id': 't1',
                'version': 2,
                'title': '买菜',
                'note': 42,
                'status': 'open',
                'due': 5,
                'goal_id': null,
                'sources': 'x',
                'news_source': 'x',
                'extra': 7,
              },
            ],
            'ideas': [],
            'goals': [],
            'profile': {'about': '', 'version': 0},
          },
          'receipts': {},
        }),
      );
      final ledger = _ledger(
        disk,
        legacy: _legacyOf(memory: memory, life: life, diary: diary),
      );
      await ledger.open();
      expect(ledger.available, isTrue);
      expect(ledger.local('imported'), ['memory', 'life', 'diary']);
      _sameJson((ledger.life['todos'] as List).single, {
        'id': 't1',
        'version': 2,
        'title': '买菜',
        'status': 'open',
        'goal_id': null,
        'extra': 7,
      });
      expect(ledger.entries, isNotEmpty);
      expect((ledger.diary['entries'] as Map), isNotEmpty);
    });

    test('memory alone, including every tombstone', () async {
      final disk = _Disk();
      final memory = _Source(_memoryFile);
      final ledger = _ledger(disk, legacy: _legacyOf(memory: memory));
      await ledger.open();
      expect(ledger.available, isTrue);
      expect(memory.deleted, isTrue);
      expect(ledger.local('imported'), ['memory']);
      final ops = disk.json['ops'] as List;
      expect(ops, hasLength(1));
      expect(ops.single['by'], 'system');
      expect(ops.single['type'], 'import');
      _sameJson(ops.single['body'], {'memory': _memoryExpected});
      _sameJson(ledger.entries, {
        for (final entry in _memoryExpected)
          entry['id']: {...entry, 'op': 'devA:1'},
      });
      expect(ledger.forgotten, isEmpty);
      // An explicit legacy memory is a user's; a model cannot overwrite it.
      final over = await ledger.append(
        type: 'extract.commit',
        by: 'model',
        body: {
          'sources': [
            {'ref': 'message:c9:1', 'hash': 'b' * 64},
          ],
          'puts': [
            {
              'entry': 'persona:nova:rain',
              'kind': 'fact',
              'origin': 'inferred',
              'content': {'text': 'x'},
              'evidence': [
                {'ref': 'message:c9:1'},
              ],
              'base': 'devA:1',
            },
          ],
        },
      );
      expect(over.outcome, LedgerOutcome.applied);
      expect((ledger.entries['persona:nova:rain'] as Map)['content'], {
        'text': 'NearSide likes rain',
      });
      final next = await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e1', 'a'),
      );
      expect(next.id, 'devA:3');
    });

    test('life alone, exactly as stored, and it keeps working', () async {
      final data = _lifeData();
      final disk = _Disk();
      final life = _Source(jsonEncode(data));
      final ledger = _ledger(disk, legacy: _legacyOf(life: life));
      await ledger.open();
      expect(ledger.available, isTrue);
      final state = Map<String, dynamic>.of(
        data['state'] as Map<String, dynamic>,
      )..remove('receipts');
      _sameJson(ledger.life, state);
      _sameJson(ledger.lifeReceipts, data['receipts']);
      final convert = ((ledger.life['todos'] as List).last as Map);
      expect(convert['provenance_refs'], ['news:42']);
      expect((convert['news_source'] as Map)['article_id'], 'a42');
      // A legacy receipt still answers a retry of its request.
      final retry = await ledger.append(
        type: 'life.apply',
        by: 'user',
        body: {
          'request': 'op-profile',
          'input': {'op': 'profile', 'about': '夜跑爱好者', 'expected_version': 0},
        },
      );
      expect(retry.outcome, LedgerOutcome.unchanged);
      final todo = (ledger.life['todos'] as List).first as Map;
      final update = await ledger.append(
        type: 'life.apply',
        by: 'user',
        body: {
          'request': 'op-done',
          'input': {
            'op': 'update',
            'kind': 'todo',
            'id': todo['id'],
            'expected_version': 1,
            'status': 'done',
          },
        },
      );
      expect(update.outcome, LedgerOutcome.applied);
      expect(
        ((ledger.life['todos'] as List).first as Map)['version'],
        todo['version'] + 1,
      );
    });

    test(
      'diary alone: deleted days, a demo id, no generated_at, local',
      () async {
        final disk = _Disk();
        final diary = _Source(_diaryFile);
        final ledger = _ledger(disk, legacy: _legacyOf(diary: diary));
        await ledger.open();
        expect(ledger.available, isTrue);
        _sameJson(ledger.diary, {
          'entries': {
            '2026-11-20': {
              'id': 'diary:2026-11-20',
              'day': '2026-11-20',
              'text': '今天和朋友去爬山，很开心。',
              'mood': 'bright',
              'sources': ['message:c1:1', 'life:todo:abc'],
              'generated_at': '2026-11-21T01:00:00.000Z',
              'op': 'devA:1',
            },
            '2026-11-18': {
              'id': 'demo-2026-11-18',
              'day': '2026-11-18',
              'text': '示例日记',
              'sources': <dynamic>[],
              'op': 'devA:1',
            },
          },
          // A day both written and deleted stays deleted.
          'closed': {'2026-11-19': true, '2026-11-17': true},
        });
        expect(disk.value, isNot(contains('写完又被删掉的一天')));
        _sameJson(ledger.local('diary'), {
          'attempts': {
            '2026-11-21': {'count': 2, 'at': '2026-11-22T00:00:00.000Z'},
          },
          'state': 'failed',
        });
        // A deleted day cannot be written again.
        final write = await ledger.append(
          type: 'diary.write',
          by: 'model',
          body: {
            'day': '2026-11-19',
            'text': 'x',
            'sources': <dynamic>[],
            'generated_at': '2026-12-02T00:00:00Z',
          },
        );
        expect(write.reason, 'day_taken');
      },
    );

    test('all three together in one import op', () async {
      final disk = _Disk();
      final memory = _Source(_memoryFile);
      final life = _Source(jsonEncode(_lifeData()));
      final diary = _Source(_diaryFile);
      final ledger = _ledger(
        disk,
        legacy: _legacyOf(memory: memory, life: life, diary: diary),
      );
      await ledger.open();
      expect(ledger.available, isTrue);
      expect([memory.deleted, life.deleted, diary.deleted], [true, true, true]);
      expect(ledger.local('imported'), ['memory', 'life', 'diary']);
      expect(disk.writes, 1);
      final ops = disk.json['ops'] as List;
      expect(ops, hasLength(1));
      expect((ops.single['body'] as Map).keys.toSet(), {
        'memory',
        'life',
        'diary',
      });
      expect(ledger.entries, hasLength(6));
      expect(ledger.life['todos'], hasLength(2));
      expect(ledger.diary['entries'], hasLength(2));
      expect(ledger.dropped, 0);
      final state = _plain(ledger.state);
      await ledger.close();
      expect(ledger.available, isFalse);
      final reopened = _ledger(disk);
      await reopened.open();
      _sameJson(reopened.state, state);
    });

    test('a malformed legacy file is skipped; the other kinds import', () async {
      final malformed = <String, _Source Function()>{
        'memory json': () => _Source('{"schema_version":1,"entries":['),
        'memory schema': () => _Source('{"schema_version":2,"entries":[]}'),
        'memory row': () => _Source(
          '{"schema_version":1,"entries":[{"id":"x","kind":"habit","text":"t","quote":"q","createdAt":"2026-11-01T00:00:00Z"}]}',
        ),
        'memory duplicate': () => _Source(
          '{"schema_version":1,"entries":['
          '{"id":"x","kind":"fact","text":"t","quote":"q","createdAt":"2026-11-01T00:00:00Z"},'
          '{"id":"x","kind":"fact","text":"t","quote":"q","createdAt":"2026-11-01T00:00:00Z"}]}',
        ),
        'life schema': () =>
            _Source('{"schema_version":1,"state":{},"receipts":{}}'),
        // Rows without a version and duplicate diary days were accepted by
        // the legacy loaders, so they import (§8); see 'legacy shapes'.
        'life receipts': () =>
            _Source('{"schema_version":2,"state":{},"receipts":[]}'),
        'diary deleted': () =>
            _Source('{"schema_version":1,"entries":[],"deleted":[1]}'),
      };
      for (final MapEntry(key: name, value: make) in malformed.entries) {
        final disk = _Disk();
        final bad = make();
        final sources = {
          'memory': _Source(_memoryFile),
          'life': _Source(jsonEncode(_lifeData())),
          'diary': _Source(_diaryFile),
        };
        final kind = name.split(' ').first;
        sources[kind] = bad;
        LedgerLegacy legacy() => _legacyOf(
          memory: sources['memory'],
          life: sources['life'],
          diary: sources['diary'],
        );
        final ledger = _ledger(disk, legacy: legacy());
        await ledger.open();
        expect(ledger.available, isTrue, reason: name);
        expect(disk.writes, 1, reason: name);
        final others = ['memory', 'life', 'diary']..remove(kind);
        expect(ledger.local('imported'), others, reason: name);
        expect(
          ((disk.json['ops'] as List).single['body'] as Map).keys.toSet(),
          others.toSet(),
          reason: name,
        );
        expect(bad.deleted, isFalse, reason: name);
        for (final other in others) {
          expect(sources[other]!.deleted, isTrue, reason: '$name $other');
        }
        await ledger.close();
        // Never imported, never touched, on every later open.
        final again = _ledger(disk, legacy: legacy());
        await again.open();
        expect(bad.deleted, isFalse, reason: name);
        expect(disk.writes, 1, reason: name);
        await again.close();
      }
    });

    test('is not repeated on a second open', () async {
      final disk = _Disk();
      final memory = _Source(_memoryFile);
      final ledger = _ledger(disk, legacy: _legacyOf(memory: memory));
      await ledger.open();
      await ledger.close();
      // The legacy file reappears (say, an old build wrote it again).
      memory.deleted = false;
      final writes = disk.writes;
      final again = _ledger(disk, legacy: _legacyOf(memory: memory));
      await again.open();
      expect(again.available, isTrue);
      // An imported kind: deleted again, never read or imported.
      expect(disk.writes, writes);
      expect(memory.reads, 1);
      expect(disk.json['ops'], hasLength(1));
      expect((disk.json['ops'] as List).single['id'], 'devA:1');
      expect(memory.deleted, isTrue);
    });

    test('read-only before migration converts in memory only', () async {
      final disk = _Disk();
      final memory = _Source(_memoryFile);
      final diary = _Source(_diaryFile);
      final reader = _ledger(
        disk,
        legacy: _legacyOf(memory: memory, diary: diary),
        readOnly: true,
      );
      await reader.open();
      expect(reader.available, isTrue);
      expect(reader.entries, hasLength(6));
      expect(reader.diary['entries'], hasLength(2));
      expect(reader.local('diary'), isNotNull);
      expect(reader.device, isNull);
      expect(disk.writes, 0);
      expect(memory.deleted || diary.deleted, isFalse);
      // The writer still migrates afterwards.
      final writer = _ledger(
        disk,
        legacy: _legacyOf(memory: memory, diary: diary),
      );
      await writer.open();
      expect(writer.available, isTrue);
      _sameJson(writer.state, reader.state);
    });

    test('a failed delete is retried on the next open', () async {
      final disk = _Disk();
      final memory = _Source(_memoryFile)..failDelete = true;
      final life = _Source(jsonEncode(_lifeData()));
      final first = _ledger(
        disk,
        legacy: _legacyOf(memory: memory, life: life),
      );
      await first.open();
      expect(first.available, isTrue);
      expect(memory.deleted, isFalse);
      expect(life.deleted, isTrue);
      final state = jsonEncode(first.state);
      await first.close();
      memory.failDelete = false;
      final second = _ledger(
        disk,
        legacy: _legacyOf(memory: memory, life: life),
      );
      await second.open();
      expect(second.available, isTrue);
      expect(memory.deleted, isTrue);
      expect(memory.reads, 1);
      expect(disk.writes, 1);
      expect(jsonEncode(second.state), state);
    });

    test('file sources are deleted after the import', () async {
      final dir = await Directory.systemTemp.createTemp('ledger_migrate');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/local_memory.json').writeAsStringSync(_memoryFile);
      File('${dir.path}/local-diary.json').writeAsStringSync(_diaryFile);
      final ledger = _ledger(
        FileLifePersistence(File('${dir.path}/ledger-v1.json')),
        legacy: LedgerLegacy.files(dir),
      );
      await ledger.open();
      expect(ledger.available, isTrue);
      expect(ledger.entries, hasLength(6));
      final names = dir.listSync().map((e) => e.uri.pathSegments.last).toSet();
      expect(names, {'ledger-v1.json'});
    });
  });

  group('inline legacy', () {
    Ledger inline(
      LifePersistence disk,
      LedgerLegacyKind kind, {
      bool readOnly = false,
    }) => Ledger(
      disk,
      space: 's1',
      inlineLegacy: kind,
      readOnly: readOnly,
      now: _clock(),
      newDevice: () => 'devA',
    );

    test('memory: imported in place, tombstones included', () async {
      final disk = _Disk(_memoryFile);
      final ledger = inline(disk, LedgerLegacyKind.memory);
      await ledger.open();
      expect(ledger.available, isTrue);
      expect(disk.writes, 1);
      final ops = disk.json['ops'] as List;
      expect(ops.single['type'], 'import');
      _sameJson(ops.single['body'], {'memory': _memoryExpected});
      _sameJson(ledger.entries, {
        for (final entry in _memoryExpected)
          entry['id']: {...entry, 'op': 'devA:1'},
      });
      expect(ledger.entries.keys, [
        for (final entry in _memoryExpected) entry['id'],
      ]);
      await ledger.close();
      // Now a ledger file: read as one, never imported again.
      final again = inline(disk, LedgerLegacyKind.memory);
      await again.open();
      expect(again.available, isTrue);
      expect(disk.writes, 1);
      _sameJson(again.state, _diskState(disk));
      final next = await again.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e1', 'a'),
      );
      expect(next.id, 'devA:2');
    });

    test('life: imported in place', () async {
      final data = _lifeData();
      final disk = _Disk(jsonEncode(data));
      final ledger = inline(disk, LedgerLegacyKind.life);
      await ledger.open();
      expect(ledger.available, isTrue);
      final state = Map<String, dynamic>.of(
        data['state'] as Map<String, dynamic>,
      )..remove('receipts');
      _sameJson(ledger.life, state);
      _sameJson(ledger.lifeReceipts, data['receipts']);
      expect(disk.json['ops'], hasLength(1));
    });

    test('diary: imported in place with its local record', () async {
      final disk = _Disk(_diaryFile);
      final ledger = inline(disk, LedgerLegacyKind.diary);
      await ledger.open();
      expect(ledger.available, isTrue);
      expect(ledger.diary['entries'], hasLength(2));
      expect(disk.value, isNot(contains('写完又被删掉的一天')));
      _sameJson(disk.json['local'], {
        'diary': {
          'attempts': {
            '2026-11-21': {'count': 2, 'at': '2026-11-22T00:00:00.000Z'},
          },
          'state': 'failed',
        },
      });
    });

    test('an empty legacy memory file becomes a ledger', () async {
      final disk = _Disk('{"schema_version":1,"entries":[]}');
      final ledger = inline(disk, LedgerLegacyKind.memory);
      await ledger.open();
      expect(ledger.available, isTrue);
      expect(ledger.entries, isEmpty);
      expect(disk.json['ops'], hasLength(1));
    });

    test('malformed legacy content is unavailable and untouched', () async {
      final cases = {
        LedgerLegacyKind.memory: [
          '{"schema_version":2,"entries":[]}',
          '{"schema_version":1,"entries":[{}]}',
          '{"schema_version":1}',
        ],
        LedgerLegacyKind.life: [
          '{"schema_version":1,"state":{},"receipts":{}}',
          '{"schema_version":2,"state":[],"receipts":{}}',
        ],
        LedgerLegacyKind.diary: [
          '{"schema_version":1,"entries":[],"deleted":[1]}',
        ],
      };
      for (final MapEntry(key: kind, value: raws) in cases.entries) {
        for (final raw in raws) {
          final disk = _Disk(raw);
          final ledger = inline(disk, kind);
          await ledger.open();
          expect(ledger.available, isFalse, reason: '$kind $raw');
          expect(disk.writes, 0, reason: '$kind $raw');
          expect(disk.value, raw);
          // Explicit recovery still works.
          await ledger.resetUnavailable();
          expect(ledger.available, isTrue);
          expect(disk.json['ops'], isEmpty);
        }
      }
      // Another kind's legacy file is no memory file.
      final life = _Disk(jsonEncode(_lifeData()));
      final ledger = inline(life, LedgerLegacyKind.memory);
      await ledger.open();
      expect(ledger.available, isFalse);
      expect(life.writes, 0);
    });

    test('a damaged ledger file is never read as legacy', () async {
      for (final raw in [
        'not json',
        '[]',
        '{"schema_version":1,"space":"s1","device":"d","ops":{},"local":{}}',
        '{"schema_version":1,"space":"s2","device":"d","ops":[],"local":{}}',
      ]) {
        final disk = _Disk(raw);
        final ledger = inline(disk, LedgerLegacyKind.memory);
        await ledger.open();
        expect(ledger.available, isFalse, reason: raw);
        expect(disk.value, raw);
      }
    });

    test('read-only converts in memory only', () async {
      final disk = _Disk(_memoryFile);
      final reader = inline(disk, LedgerLegacyKind.memory, readOnly: true);
      await reader.open();
      expect(reader.available, isTrue);
      expect(reader.entries, hasLength(6));
      expect(reader.device, isNull);
      expect(disk.writes, 0);
      expect(disk.value, _memoryFile);
    });

    test('a failed write leaves the legacy bytes for the next open', () async {
      final disk = _Disk(_memoryFile)..failNext = 1;
      final ledger = inline(disk, LedgerLegacyKind.memory);
      await ledger.open();
      expect(ledger.available, isFalse);
      expect(disk.value, _memoryFile);
      await ledger.close();
      final again = inline(disk, LedgerLegacyKind.memory);
      await again.open();
      expect(again.available, isTrue);
      expect(again.entries, hasLength(6));
    });

    test('a file persistence keeps a .corrupt copy on reset', () async {
      final dir = await Directory.systemTemp.createTemp('ledger_inline');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/local_memory.json');
      const raw = '{"schema_version":1,"entries":[{}]}';
      file.writeAsStringSync(raw);
      final ledger = inline(FileLifePersistence(file), LedgerLegacyKind.memory);
      await ledger.open();
      expect(ledger.available, isFalse);
      expect(file.readAsStringSync(), raw);
      await ledger.resetUnavailable();
      final copies = dir
          .listSync()
          .where((f) => f.path.contains('.corrupt-'))
          .toList();
      expect(copies, hasLength(1));
      expect(File(copies.single.path).readAsStringSync(), raw);
      await ledger.close();
    });
  });

  test('legacy timestamps keep their instant', () {
    expect(
      legacyTimestamp('2026-11-03T16:00:00+08:00'),
      '2026-11-03T08:00:00.000Z',
    );
    expect(legacyTimestamp('2026-11-03T08:00:00.5Z'), '2026-11-03T08:00:00.5Z');
    expect(
      legacyTimestamp('2026-11-03 08:00:00.000123Z'),
      '2026-11-03T08:00:00.000123Z',
    );
    expect(() => legacyTimestamp('yesterday'), throwsFormatException);
  });

  test('performance probe: 5,000 ops, 500 todos', () async {
    final ops = <Object?>[];
    var n = 0;
    Map<String, dynamic> op(String by, String type, Map<String, dynamic> body) {
      n += 1;
      return {
        'id': 'devA:$n',
        'device': 'devA',
        'n': n,
        'at': '2026-12-02T08:00:00.000Z',
        'by': by,
        'type': type,
        'body': body,
      };
    }

    for (var i = 0; i < 500; i += 1) {
      ops.add(
        op('user', 'life.apply', {
          'request': 'create-$i',
          'input': {
            'op': 'create',
            'kind': 'todo',
            'title': 'todo number $i with a reasonably long title',
            'note': 'note ' * 20,
          },
        }),
      );
    }
    final todoIds = [for (var i = 0; i < 500; i += 1) lifeId('create-$i')];
    for (var i = 0; i < 2500; i += 1) {
      ops.add(
        op('user', 'life.apply', {
          'request': 'update-$i',
          'input': {
            'op': 'update',
            'kind': 'todo',
            'id': todoIds[i % 500],
            'title': 'renamed $i',
          },
        }),
      );
    }
    for (var i = 0; i < 1700; i += 1) {
      ops.add(op('user', 'entry.put', _put('m$i', 'memory text number $i')));
    }
    for (var i = 0; i < 300; i += 1) {
      final day = DateTime.utc(2025, 1, 1).add(Duration(days: i));
      ops.add(
        op('model', 'diary.write', {
          'day': day.toIso8601String().substring(0, 10),
          'text': '日记 ' * 100,
          'sources': ['message:c:$i'],
          'generated_at': '2026-12-02T00:00:00Z',
        }),
      );
    }
    expect(ops, hasLength(5000));
    final raw = jsonEncode({
      'schema_version': 1,
      'space': 's1',
      'device': 'devA',
      'ops': ops,
      'local': <String, dynamic>{},
    });

    Future<(int, int)> probe() async {
      final disk = _Disk(raw);
      final ledger = _ledger(disk);
      final watch = Stopwatch()..start();
      await ledger.open();
      final open = watch.elapsedMilliseconds;
      expect(ledger.available, isTrue);
      expect(ledger.dropped, 0);
      expect(ledger.life['todos'], hasLength(500));
      watch.reset();
      final result = await ledger.append(
        type: 'life.apply',
        by: 'user',
        body: {
          'request': 'probe',
          'input': {
            'op': 'update',
            'kind': 'todo',
            'id': todoIds[0],
            'title': 'p',
          },
        },
      );
      final append = watch.elapsedMilliseconds;
      expect(result.outcome, LedgerOutcome.applied);
      return (open, append);
    }

    // Warm up the JIT once, then measure.
    await probe();
    final (open, append) = await probe();
    // ignore: avoid_print
    print(
      'ledger probe: file ${(raw.length / 1e6).toStringAsFixed(1)} MB; '
      'open by full replay $open ms; one append $append ms',
    );
  });
}
