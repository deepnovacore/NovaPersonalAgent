import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart' hide same;
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/ledger/legacy_import.dart';
import 'package:nova_mobile/ledger/primitives.dart';
import 'package:nova_mobile/ledger/replay.dart';
import 'package:nova_mobile/memory/local_memory_observer.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/life_reducer.dart' as legacy_life;
import 'package:nova_mobile/personal/local_diary.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/personal/local_news.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'local_life_test.dart' show MemoryLifePersistence;

// Review fixes for the ledger and its migration (09-ledger-spec.md §5.4, §6,
// §7, §8). Each group names the review item it reproduces.

class _Disk extends MemoryPersistence {
  _Disk([String? initial]) {
    value = initial;
  }
  int writes = 0, failNext = 0;

  /// Applied to what a write stores (a lossy disk).
  String Function(String)? mangle;

  /// Answers reads in order before falling back to [value].
  final reads = Queue<String?>();
  Completer<void>? gate;
  bool Function(String)? gateWhen;

  @override
  Future<String?> read() async =>
      reads.isNotEmpty ? reads.removeFirst() : value;

  @override
  Future<void> write(String data) async {
    if (gate != null && (gateWhen?.call(data) ?? true)) await gate!.future;
    if (failNext > 0) {
      failNext -= 1;
      throw const FileSystemException('disk full');
    }
    writes += 1;
    value = mangle == null ? data : mangle!(data);
  }

  Map<String, dynamic> get json => jsonDecode(value!) as Map<String, dynamic>;
}

class _Source implements LegacySource {
  _Source(this.content);
  String? content;
  @override
  Future<String?> read() async => content;
  @override
  Future<void> delete() async => content = null;
}

/// A legacy file that cannot be read.
class _Unreadable extends _Source {
  _Unreadable() : super(null);
  @override
  Future<String?> read() async => throw const FileSystemException('io');
}

DateTime Function() _clock() {
  var tick = 0;
  return () => DateTime.utc(2026, 12, 2, 8).add(Duration(seconds: tick++));
}

Ledger _ledger(
  LifePersistence disk, {
  LedgerLegacy? legacy,
  bool readOnly = false,
  String space = 's1',
}) => Ledger(
  disk,
  space: space,
  legacy: legacy,
  readOnly: readOnly,
  now: _clock(),
  newDevice: () => 'dev0',
);

const _memoryFile = '''
{"schema_version":1,"entries":[
 {"id":"m-live","kind":"preference","text":"喜欢绿茶","quote":"我喜欢绿茶","createdAt":"2026-11-01T08:00:00.000Z","forgottenAt":null},
 {"id":"m-obs","kind":"fact","text":"住在杭州","quote":"我住在杭州西湖边","createdAt":"2026-11-02T08:00:00.000Z","forgottenAt":null,"origin":"observed","source":"message:c1:3"}
]}''';

Object? _plain(Object? value) => jsonDecode(jsonEncode(value));

Map<String, dynamic> _commit(
  String ref,
  String hash,
  List<Map<String, dynamic>> puts,
) => {
  'sources': [
    {'ref': ref, 'hash': hash},
  ],
  'puts': puts,
};

Map<String, dynamic> _modelPut(String entry, String text, String ref) => {
  'entry': entry,
  'kind': 'fact',
  'origin': 'inferred',
  'content': {'text': text},
  'evidence': [
    {'ref': ref, 'quote': 'q:$text'},
  ],
};

/// A map whose entries can be walked once: a second walk throws.
class _OneShotMap extends MapBase<String, dynamic> {
  _OneShotMap(this._inner);
  final Map<String, dynamic> _inner;
  int _walks = 0;
  @override
  dynamic operator [](Object? key) => _inner[key];
  @override
  void operator []=(String key, dynamic value) => _inner[key] = value;
  @override
  void clear() => _inner.clear();
  @override
  Iterable<String> get keys {
    if (++_walks > 1) throw StateError('walked twice');
    return _inner.keys;
  }

  @override
  dynamic remove(Object? key) => _inner.remove(key);
}

class _GatedLife extends MemoryLifePersistence {
  Completer<void>? gate;
  @override
  Future<void> write(String next) async {
    await gate?.future;
    await super.write(next);
  }
}

final _diaryNow = DateTime(2026, 11, 25, 9);

DiarySource _diarySource(String id, String text) => DiarySource(
  id: id,
  kind: 'user_message',
  text: text,
  time: DateTime(2026, 11, 24, 20),
);

String _reply(String text) => jsonEncode({
  'paragraphs': [
    {
      'text': text,
      'refs': ['s1'],
    },
  ],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _simpleImport();

  group('item 1: puts rejected as final never reach the disk', () {
    test('the stored commit keeps only the applied puts', () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      await ledger.append(
        type: 'extract.commit',
        by: 'model',
        body: _commit('r1', 'a' * 64, [_modelPut('k1', 'old secret', 'r1')]),
      );
      await ledger.append(
        type: 'entry.forget',
        by: 'user',
        body: {'entry': 'k1'},
      );
      final result = await ledger.append(
        type: 'extract.commit',
        by: 'model',
        body: _commit('r2', 'b' * 64, [
          {..._modelPut('k1', 'new secret', 'r2'), 'base': 'dev0:2'},
          _modelPut('k2', 'kept text', 'r2'),
        ]),
      );
      expect(result.outcome, LedgerOutcome.applied);
      expect(disk.value, isNot(contains('secret')));
      expect(disk.value, contains('kept text'));
      final ops = disk.json['ops'] as List;
      expect((ops.last['body']['puts'] as List).single['entry'], 'k2');
      expect(_plain(replay('s1', ops)), _plain(ledger.state));
      expect(ledger.receipts.keys, ['r1', 'r2']);
    });

    test('store: a forgotten observation is not written back', () async {
      final disk = MemoryPersistence();
      final store = LocalMemoryStore(disk);
      await store.open();
      addTearDown(store.close);
      const said = '我的门禁密码是 314159';
      await store.observeBatch(
        sources: [(ref: 'm1', text: said)],
        items: [
          (text: '门禁密码', quote: said, sources: ['m1']),
        ],
      );
      await store.forget(store.active.single.id);
      expect(disk.value, isNot(contains('314159')));
      await store.observeBatch(
        sources: [(ref: 'm2', text: said)],
        items: [
          (text: '门禁密码', quote: said, sources: ['m2']),
        ],
      );
      expect(store.active, isEmpty);
      expect(disk.value, isNot(contains('314159')));
      expect(disk.value, isNot(contains('门禁密码')));
      await store.close();
      final reopened = LocalMemoryStore(
        MemoryPersistence()..value = disk.value,
      );
      await reopened.open();
      addTearDown(reopened.close);
      expect(reopened.active, isEmpty);
    });
  });

  group('item 2: a dropped diary leaves no text behind', () {
    test('redact blanks the write a drop names', () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      await ledger.append(
        type: 'diary.write',
        by: 'model',
        body: {
          'day': '2026-11-24',
          'text': '你说过你对花生过敏',
          'sources': ['memory:x'],
          'generated_at': '2026-11-25T00:00:00Z',
        },
      );
      final drop = await ledger.append(
        type: 'diary.drop',
        by: 'system',
        body: {'day': '2026-11-24', 'write': 'dev0:1'},
      );
      expect(drop.outcome, LedgerOutcome.applied);
      expect(disk.value, isNot(contains('花生')));
      expect(_plain(replay('s1', disk.json['ops'])), _plain(ledger.state));
    });
  });

  group('item 10: read-only open during a migration', () {
    test('prefers a ledger that appeared while it read', () async {
      final writerDisk = _Disk();
      final writer = _ledger(
        writerDisk,
        legacy: LedgerLegacy(memory: _Source(_memoryFile)),
      );
      await writer.open();
      await writer.close();
      final disk = _Disk(writerDisk.value)..reads.add(null);
      // The original is gone (deleted) by the time the reader gets to it.
      final reader = _ledger(
        disk,
        readOnly: true,
        legacy: LedgerLegacy(memory: _Source(null)),
      );
      await reader.open();
      expect(reader.available, isTrue);
      expect(reader.entries.keys, ['m-live', 'm-obs']);
    });
  });

  group('item 12: close drains', () {
    test('a queued append completes and views stay readable', () async {
      final disk = _Disk()..gate = Completer();
      final ledger = _ledger(disk);
      await ledger.open();
      final pending = ledger.append(
        type: 'life.apply',
        by: 'user',
        body: {
          'request': 'r1',
          'input': {'op': 'create', 'kind': 'todo', 'title': 't'},
        },
      );
      final closing = ledger.close();
      expect(ledger.available, isTrue);
      await expectLater(
        ledger.append(type: 'x', by: 'user', body: {}),
        throwsA(isA<LedgerFailure>()),
      );
      disk.gate!.complete();
      final appended = await pending;
      expect(appended.outcome, LedgerOutcome.applied);
      expect(appended.lifeReceipt?['result'], isA<Map>());
      await closing;
      expect(disk.json['ops'], hasLength(1));
      expect(ledger.available, isFalse);
    });

    test('LocalLife: a mutate landing during dispose succeeds', () async {
      final disk = _GatedLife();
      final life = LocalLife(disk);
      await life.open();
      disk.gate = Completer();
      final pending = life.mutate({
        'op': 'create',
        'kind': 'todo',
        'title': '买菜',
      }, operationId: 'op-1');
      await pumpEventQueue();
      life.dispose();
      disk.gate!.complete();
      final result = await pending;
      expect(result['version'], 1);
      expect(disk.value, contains('买菜'));
    });
  });

  group('item 13: life retries compare normalised input', () {
    test('expected_version 1.0 retried returns the earlier result', () async {
      final life = LocalLife(MemoryLifePersistence());
      await life.open();
      addTearDown(life.dispose);
      final created = await life.mutate({
        'op': 'create',
        'kind': 'todo',
        'title': 't',
      }, operationId: 'c1');
      final input = {
        'op': 'update',
        'kind': 'todo',
        'id': created['id'],
        'expected_version': 1.0,
        'status': 'done',
      };
      final first = await life.mutate(input, operationId: 'u1');
      final retry = await life.mutate(input, operationId: 'u1');
      expect(retry, first);
    });
  });

  group('item 15: a throw between apply and write rolls back', () {
    test('state, seen ids and n stay consistent', () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      final before = jsonEncode(ledger.state);
      await expectLater(
        ledger.append(
          type: 'entry.put',
          by: 'user',
          body: {
            'entry': 'e1',
            'kind': 'fact',
            'origin': 'stated',
            'content': _OneShotMap({'text': 'x'}),
            'evidence': <dynamic>[],
          },
        ),
        throwsA(anything),
      );
      expect(jsonEncode(ledger.state), before);
      expect(disk.writes, 0);
      final next = await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: {
          'entry': 'e1',
          'kind': 'fact',
          'origin': 'stated',
          'content': {'text': 'x'},
          'evidence': <dynamic>[],
        },
      );
      expect(next.id, 'dev0:1');
      expect(next.outcome, LedgerOutcome.applied);
      expect(_plain(replay('s1', disk.json['ops'])), _plain(ledger.state));
    });
  });

  group('batch append: one write, all or nothing', () {
    LedgerOpSpec put(String entry, String text) => (
      type: 'entry.put',
      by: 'user',
      at: null,
      body: {
        'entry': entry,
        'kind': 'fact',
        'origin': 'stated',
        'content': {'text': text},
        'evidence': <dynamic>[],
      },
    );
    LedgerOpSpec life(String request) => (
      type: 'life.apply',
      by: 'user',
      at: null,
      body: {
        'request': request,
        'input': {'op': 'create', 'kind': 'idea', 'title': 'walk'},
      },
    );

    test('persists only applied ops, with consecutive n', () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      var notified = 0;
      ledger.addListener(() => notified++);
      final results = await ledger.appendAll([
        put('e1', 'one'),
        (type: 'entry.put', by: 'nobody', at: null, body: put('x', 'x').body),
        life('r1'),
        life('r1'),
        put('e2', 'two'),
      ]);
      expect(results.map((r) => r.outcome), [
        LedgerOutcome.applied,
        LedgerOutcome.dropped,
        LedgerOutcome.applied,
        LedgerOutcome.unchanged,
        LedgerOutcome.applied,
      ]);
      expect(results.map((r) => r.id), [
        'dev0:1',
        'dev0:2',
        'dev0:2',
        'dev0:3',
        'dev0:3',
      ]);
      expect(results[2].lifeReceipt, isNotNull);
      expect(results[3].lifeReceipt, results[2].lifeReceipt);
      expect(disk.writes, 1);
      expect(notified, 1);
      final ops = disk.json['ops'] as List;
      expect(ops.map((op) => op['n']), [1, 2, 3]);
      expect(ops.map((op) => op['type']), [
        'entry.put',
        'life.apply',
        'entry.put',
      ]);
      expect(_plain(replay('s1', ops)), _plain(ledger.state));
      final next = await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: put('e3', 'three').body,
      );
      expect(next.id, 'dev0:4');
    });

    test('a failed write applies nothing; a retry succeeds', () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      final before = jsonEncode(ledger.state);
      disk.failNext = 1;
      final batch = [put('e1', 'one'), life('r1'), put('e2', 'two')];
      await expectLater(
        ledger.appendAll(batch),
        throwsA(isA<FileSystemException>()),
      );
      expect(jsonEncode(ledger.state), before);
      expect(disk.value, isNull);
      final retry = await ledger.appendAll(batch);
      expect(retry.map((r) => r.outcome).toSet(), {LedgerOutcome.applied});
      expect(retry.map((r) => r.id), ['dev0:1', 'dev0:2', 'dev0:3']);
      expect((disk.json['ops'] as List).length, 3);
      expect(_plain(replay('s1', disk.json['ops'])), _plain(ledger.state));
    });

    test('allOrNothing: one refused op writes nothing', () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      final before = jsonEncode(ledger.state);
      await expectLater(
        ledger.appendAll([
          put('e1', 'one'),
          (type: 'entry.put', by: 'nobody', at: null, body: put('x', 'x').body),
        ], allOrNothing: true),
        throwsA(
          isA<LedgerFailure>().having((f) => f.code, 'code', 'batch_rejected'),
        ),
      );
      expect(jsonEncode(ledger.state), before);
      expect(disk.writes, 0);
      expect(
        (await ledger.append(
          type: 'entry.put',
          by: 'user',
          body: put('e1', 'one').body,
        )).id,
        'dev0:1',
      );
    });

    test(
      'a forget in the batch redacts earlier ops in the same write',
      () async {
        final disk = _Disk();
        final legacy = _Source(_memoryFile);
        final ledger = _ledger(disk, legacy: LedgerLegacy(memory: legacy));
        await ledger.open();
        await ledger.append(
          type: 'entry.put',
          by: 'user',
          body: put('e0', 'earlier secret').body,
        );
        final writes = disk.writes;
        await ledger.appendAll([
          put('e1', 'batch secret'),
          (type: 'entry.forget', by: 'user', at: null, body: {'entry': 'e0'}),
          (type: 'entry.forget', by: 'user', at: null, body: {'entry': 'e1'}),
          put('e2', 'kept'),
        ]);
        expect(disk.writes, writes + 1);
        expect(disk.value, isNot(contains('secret')));
        expect(disk.value, contains('kept'));
      },
    );

    test('seedPersona: one write, all or nothing', () async {
      final disk = _Disk();
      final store = LocalMemoryStore(disk);
      await store.open();
      addTearDown(store.close);
      LocalMemoryEntry entry(String id, String text) => LocalMemoryEntry(
        id: 'persona:nova:$id',
        kind: 'fact',
        text: text,
        quote: 'q $text',
        createdAt: DateTime.utc(2026, 1, 2),
      );
      final writes = disk.writes;
      disk.failNext = 1;
      await expectLater(
        store.seedPersona([entry('a', 'rain'), entry('b', 'tea')]),
        throwsA(isA<LocalMemoryFailure>()),
      );
      expect(store.active, isEmpty);
      expect(disk.writes, writes);
      await store.seedPersona([entry('a', 'rain'), entry('b', 'tea')]);
      expect(disk.writes, writes + 1);
      expect(store.active.map((e) => e.text), ['rain', 'tea']);
      expect((disk.json['ops'] as List).map((op) => op['at']).toSet(), {
        '2026-01-02T00:00:00.000Z',
      });
    });

    test('retireObserved: one write for all', () async {
      final disk = _Disk();
      final store = LocalMemoryStore(disk);
      await store.open();
      addTearDown(store.close);
      await store.observeBatch(
        sources: [(ref: 's1', text: 'a b')],
        items: [
          (text: 'likes a', quote: 'a', sources: ['s1']),
          (text: 'likes b', quote: 'b', sources: ['s1']),
        ],
      );
      final writes = disk.writes;
      expect(await store.retireObserved({'s1'}), 2);
      expect(disk.writes, writes + 1);
      expect(store.active, isEmpty);
    });
  });

  group('item 8: what extraction records', () {
    late MemoryPersistence disk;
    late LocalMemoryStore store;
    setUp(() async {
      disk = MemoryPersistence();
      store = LocalMemoryStore(disk);
      await store.open();
      addTearDown(store.close);
    });
    List<dynamic> hashesOf(String id) =>
        ((replay('local', jsonDecode(disk.value!)['ops'])['entries'] as Map)[id]
                as Map)['hashes']
            as List;

    test('a forgotten explicit memory blocks its utterance', () async {
      const said = '记住：我对花生过敏';
      final saved = await store.save(
        kind: 'fact',
        text: '对花生过敏',
        quote: '我对花生过敏',
        userUtterance: said,
      );
      await store.forget(saved.id);
      final results = await store.observeBatch(
        sources: [(ref: 'm9', text: said)],
        items: [
          (text: '花生过敏体质', quote: '我对花生过敏', sources: ['m9']),
        ],
      );
      expect(results, [ObservedSave.duplicate]);
      expect(store.active, isEmpty);
    });

    test('a duplicate of a model entry writes nothing but a receipt', () async {
      await store.observeBatch(
        sources: [(ref: 'm1', text: '周末练手冲咖啡')],
        items: [
          (text: '手冲咖啡', quote: '周末练手冲咖啡', sources: ['m1']),
        ],
      );
      final id = store.active.single.id;
      final results = await store.observeBatch(
        sources: [(ref: 'm2', text: '我又在练手冲咖啡')],
        items: [
          (text: '手冲咖啡', quote: '我又在练手冲咖啡', sources: ['m2']),
        ],
      );
      expect(results, [ObservedSave.duplicate]);
      expect(store.active.single.id, id);
      expect(store.active.single.text, '手冲咖啡');
      expect(store.active.single.quote, '周末练手冲咖啡');
      // §8: the entry is not written again; the source is still receipted.
      expect(hashesOf(id), [
        textHash(LocalMemoryStore.privateSpace, '周末练手冲咖啡'),
      ]);
      final receipts =
          replay('local', jsonDecode(disk.value!)['ops'])['receipts'] as Map;
      expect(receipts.keys, contains('m2'));
    });

    test('a fold-equal live entry of the same kind is a duplicate', () async {
      await store.close();
      disk = MemoryPersistence()
        ..value = jsonEncode({
          'schema_version': 1,
          'entries': [
            {
              'id': 'legacy-1',
              'kind': 'fact',
              'text': 'Rust Dev',
              'quote': 'I am a Rust dev',
              'createdAt': '2026-11-01T00:00:00.000Z',
              'origin': 'observed',
              'source': 'message:c1:1',
            },
          ],
        });
      store = LocalMemoryStore(disk);
      await store.open();
      final results = await store.observeBatch(
        sources: [(ref: 'm2', text: 'still a rust dev')],
        items: [
          (text: 'rust  dev', quote: 'still a rust dev', sources: ['m2']),
        ],
      );
      expect(results, [ObservedSave.duplicate]);
      expect(store.active.single.id, 'legacy-1');
      expect(store.active.single.quote, 'I am a Rust dev');
      expect(hashesOf('legacy-1'), isEmpty);
      final ops = jsonDecode(disk.value!)['ops'] as List;
      expect(ops.last['type'], 'extract.commit');
      expect(ops.last['body']['puts'], isEmpty);
    });
  });

  group('item 14: a failed empty commit is a failure', () {
    test('store returns null, observer keeps the watermark', () async {
      final disk = _Disk();
      final store = LocalMemoryStore(disk);
      await store.open();
      addTearDown(store.close);
      disk.failNext = 1;
      expect(
        await store.observeBatch(
          sources: [(ref: 'm1', text: '无关的话')],
          items: const [],
        ),
        isNull,
      );
      final watermark = MemoryPersistence();
      final now = DateTime(2026, 11, 27, 12);
      final observer = LocalMemoryObserver(
        localModel: () async => 'local-model',
        readMessages: () async => [
          {
            'evidence_id': 'local:chat:1',
            'chat': 'chat:a',
            'relation': 'self',
            'created_at': now.millisecondsSinceEpoch - 60000,
            'text': '无关的话',
          },
        ],
        store: () => store,
        persistence: watermark,
        generate: (_, _, _) async => '无',
        now: () => now,
      );
      disk.failNext = 1;
      await observer.run();
      expect(watermark.value, isNull);
      await observer.run();
      expect(watermark.value, isNotNull);
    });
  });

  group('item 9: diary races', () {
    test('a source removed while the write is in flight is dropped', () async {
      final disk = _Disk()..gateWhen = (data) => data.contains('diary.write');
      final ledger = _ledger(disk, space: 'local');
      await ledger.open();
      addTearDown(ledger.close);
      final ids = {'a'};
      final diary = LocalDiary.onLedger(
        ledger,
        now: () => _diaryNow,
        material: () => DiaryMaterial(
          ids: ids,
          sources: () => [if (ids.contains('a')) _diarySource('a', '昨天')],
        ),
        model: (_, _) async => _reply('我记得这一天。'),
      );
      addTearDown(diary.dispose);
      await diary.open();
      disk.gate = Completer();
      final run = diary.check();
      await pumpEventQueue(times: 100);
      expect(diary.writtenEntries, hasLength(1), reason: 'write in flight');
      expect(ledger.diary['entries'], isEmpty);
      ids.remove('a');
      disk.gate!.complete();
      await run;
      expect(ledger.diary['entries'], isEmpty);
      expect(diary.writtenEntries, isEmpty);
      expect(disk.value, isNot(contains('我记得这一天。')));
    });

    test('reconcile retries a drop that failed before', () async {
      final disk = _Disk();
      final ledger = _ledger(disk, space: 'local');
      await ledger.open();
      addTearDown(ledger.close);
      await ledger.append(
        type: 'diary.write',
        by: 'model',
        body: {
          'day': '2026-11-24',
          'text': '旧的一天',
          'sources': ['a'],
          'generated_at': '2026-11-25T00:00:00Z',
        },
      );
      final ids = {'a'};
      final diary = LocalDiary.onLedger(
        ledger,
        now: () => _diaryNow,
        material: () => DiaryMaterial(ids: ids, sources: () => []),
        model: (_, _) => throw StateError('unexpected'),
      );
      addTearDown(diary.dispose);
      await diary.open();
      ids.clear();
      disk.failNext = 1;
      await expectLater(diary.reconcile(), throwsA(anything));
      expect(diary.writtenEntries, isEmpty);
      expect(ledger.diary['entries'], hasLength(1));
      await diary.reconcile();
      expect(ledger.diary['entries'], isEmpty);
      expect(disk.value, isNot(contains('旧的一天')));
    });

    test('reconcile drops every gone entry in one write', () async {
      final disk = _Disk();
      final ledger = _ledger(disk, space: 'local');
      await ledger.open();
      addTearDown(ledger.close);
      for (final (day, text) in [
        ('2026-11-23', '第一天'),
        ('2026-11-24', '第二天'),
      ]) {
        await ledger.append(
          type: 'diary.write',
          by: 'model',
          body: {
            'day': day,
            'text': text,
            'sources': ['a'],
            'generated_at': '2026-11-25T00:00:00Z',
          },
        );
      }
      final ids = {'a'};
      final diary = LocalDiary.onLedger(
        ledger,
        now: () => _diaryNow,
        material: () => DiaryMaterial(ids: ids, sources: () => []),
        model: (_, _) => throw StateError('unexpected'),
      );
      addTearDown(diary.dispose);
      await diary.open();
      ids.clear();
      final writes = disk.writes;
      await diary.reconcile();
      expect(disk.writes, writes + 1);
      expect(ledger.diary['entries'], isEmpty);
      expect(disk.value, isNot(contains('第一天')));
      expect(disk.value, isNot(contains('第二天')));
    });

    test('a day with an entry counts as written whatever local says', () async {
      final disk = _Disk();
      final ledger = _ledger(disk, space: 'local');
      await ledger.open();
      addTearDown(ledger.close);
      await ledger.append(
        type: 'diary.write',
        by: 'model',
        body: {
          'day': '2026-11-24',
          'text': '写好了',
          'sources': ['a'],
          'generated_at': '2026-11-25T00:00:00Z',
        },
      );
      // The local record from before the write landed.
      await ledger.setLocal('diary', {
        'attempts': {
          '2026-11-24': {'count': 1, 'at': '2026-11-25T08:00:00.000Z'},
        },
        'state': 'store_failed',
      });
      final diary = LocalDiary.onLedger(
        ledger,
        now: () => _diaryNow,
        material: () => DiaryMaterial(ids: {'a'}, sources: () => []),
        model: (_, _) => throw StateError('unexpected'),
      );
      addTearDown(diary.dispose);
      await diary.open();
      expect(diary.state, 'written');
    });
  });

  group('item 16: diary open and ids', () {
    test('concurrent opens take one reference', () async {
      final disk = MemoryLifePersistence();
      final diary = LocalDiary(
        persistence: disk,
        material: () => null,
        model: (_, _) => throw StateError('unexpected'),
      );
      await Future.wait([diary.open(), diary.open()]);
      diary.dispose();
      await pumpEventQueue();
      // The only reference is gone, so the file has no writer left.
      final next = Ledger(disk, space: 'local');
      await next.open();
      expect(next.available, isTrue);
      await next.close();
    });

    test('a duplicate legacy id deletes exactly its own day', () async {
      final disk = MemoryLifePersistence()
        ..value = jsonEncode({
          'schema_version': 1,
          'entries': [
            {
              'id': 'x',
              'day': '2026-11-20',
              'text': 'a',
              'sources': <String>[],
            },
            {
              'id': 'x',
              'day': '2026-11-21',
              'text': 'b',
              'sources': <String>[],
            },
          ],
        });
      final diary = LocalDiary(
        persistence: disk,
        material: () => null,
        model: (_, _) => throw StateError('unexpected'),
      );
      addTearDown(diary.dispose);
      await diary.open();
      expect(diary.writtenEntries.map((e) => e.id), ['diary:2026-11-21', 'x']);
      await diary.delete('x');
      expect(diary.writtenEntries.map((e) => e.id), ['diary:2026-11-21']);
    });
  });

  group('item 6: what the legacy loaders accepted imports', () {
    // HEAD:clients/flutter/lib/memory/local_memory_store.dart:263-275 (open)
    // and LocalMemoryEntry.fromJson, still in the tree: the row check.
    bool headMemoryAccepts(Map<String, dynamic> file) {
      final rows = (file['entries'] as List)
          .map((e) => LocalMemoryEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      return file['schema_version'] == 1 &&
          rows.map((e) => e.id).toSet().length == rows.length;
    }

    // HEAD:clients/flutter/lib/personal/local_life.dart:162-169.
    bool headLifeAccepts(Map<String, dynamic> file) =>
        file['schema_version'] == 2 &&
        file['state'] is Map &&
        file['receipts'] is Map;

    // HEAD:clients/flutter/lib/personal/local_diary.dart:235-258.
    bool headDiaryAccepts(Map<String, dynamic> file) =>
        file['schema_version'] == 1 &&
        file['entries'] is List &&
        (file['deleted'] ?? const []) is List &&
        ((file['deleted'] as List?) ?? const []).every((d) => d is String) &&
        (file['attempts'] ?? const {}) is Map &&
        ((file['attempts'] as Map?) ?? const {}).values.every(
          (v) => v is Map,
        ) &&
        (file['state'] == null || file['state'] is String);

    Map<String, dynamic> memoryRow(Map<String, dynamic> extra) => {
      'id': 'r1',
      'kind': 'fact',
      'text': 'tea',
      'quote': 'I like tea',
      'createdAt': '2026-11-01T00:00:00.000Z',
      'forgottenAt': null,
      ...extra,
    };

    Future<LocalMemoryStore> memoryOf(Map<String, dynamic> file) async {
      expect(headMemoryAccepts(file), isTrue);
      final store = LocalMemoryStore(
        MemoryPersistence()..value = jsonEncode(file),
      );
      await store.open();
      addTearDown(store.close);
      expect(store.available, isTrue);
      return store;
    }

    Future<Map<String, dynamic>> lifeOf(Map<String, dynamic> file) async {
      expect(headLifeAccepts(file), isTrue);
      final life = LocalLife(MemoryLifePersistence()..value = jsonEncode(file));
      await life.open();
      addTearDown(life.dispose);
      return life.life;
    }

    Future<LocalDiary> diaryOf(Map<String, dynamic> file) async {
      expect(headDiaryAccepts(file), isTrue);
      final diary = LocalDiary(
        persistence: MemoryLifePersistence()..value = jsonEncode(file),
        material: () => null,
        model: (_, _) => throw StateError('unexpected'),
      );
      addTearDown(diary.dispose);
      await diary.open();
      return diary;
    }

    final memoryCases =
        <String, (Map<String, dynamic>, void Function(LocalMemoryEntry))>{
          'empty source is no source': (
            memoryRow({'origin': 'observed', 'source': ''}),
            (e) => expect(e.source, isNull),
          ),
          'extra fields': (
            memoryRow({'pinned': true, 'tags': <String>[]}),
            (e) => expect(e.text, 'tea'),
          ),
          'year beyond 9999': (
            memoryRow({'createdAt': '+12345-01-01T00:00:00.000Z'}),
            (e) => expect(
              e.createdAt,
              DateTime.utc(9999, 12, 31, 23, 59, 59, 999, 999),
            ),
          ),
          'negative year': (
            memoryRow({'createdAt': '-000001-06-01T00:00:00.000Z'}),
            (e) => expect(e.createdAt, DateTime.utc(0)),
          ),
          'lone surrogates': (
            memoryRow({'text': 'te\ud800a', 'quote': 'I \udc00like tea'}),
            (e) {
              expect(e.text, 'te�a');
              expect(e.quote, 'I �like tea');
            },
          ),
        };
    for (final MapEntry(key: name, value: (row, check))
        in memoryCases.entries) {
      test('memory: $name', () async {
        final store = await memoryOf({
          'schema_version': 1,
          'entries': [row],
        });
        check(store.active.single);
      });
    }

    final lifeCases =
        <String, (Map<String, dynamic>, void Function(Map<String, dynamic>))>{
          'missing state keys': (
            {
              'schema_version': 2,
              'state': <String, dynamic>{},
              'receipts': <String, dynamic>{},
            },
            (life) {
              expect(life['todos'], isEmpty);
              expect(life['profile'], {'about': '', 'version': 0});
            },
          ),
          'extra state keys, profile fields and inner receipts': (
            {
              'schema_version': 2,
              'state': {
                'todos': <dynamic>[],
                'ideas': <dynamic>[],
                'goals': <dynamic>[],
                'profile': {'about': 'a', 'version': 2, 'mood': 'x'},
                'receipts': {'r': 1},
                'junk': 5,
              },
              'receipts': <String, dynamic>{},
            },
            (life) => expect(life['profile'], {'about': 'a', 'version': 2}),
          ),
          'rows: extra fields kept, no id or version repaired, junk dropped': (
            {
              'schema_version': 2,
              'state': {
                'todos': [
                  {
                    'id': 't1',
                    'version': 1,
                    'title': 'x',
                    'custom': {'a': 1},
                    'score': 1.5,
                    'deep': _deep(40),
                  },
                  {'title': 'no id'},
                  'not a row',
                ],
                'ideas': <dynamic>[],
                'goals': <dynamic>[],
                'profile': {'about': '', 'version': 0},
              },
              'receipts': <String, dynamic>{},
            },
            (life) {
              final todos = life['todos'] as List;
              expect(todos, hasLength(2));
              expect(todos.first['custom'], {'a': 1});
              expect((todos.first as Map).containsKey('score'), isFalse);
              expect(todos.first['deep'], isA<Map>());
              expect(todos.last['id'], 'legacy:todos:1');
              expect(todos.last['version'], 1);
            },
          ),
        };
    for (final MapEntry(key: name, value: (file, check)) in lifeCases.entries) {
      test('life: $name', () async => check(await lifeOf(file)));
    }

    test('life: malformed receipts are dropped, good ones kept', () async {
      final hash = 'c' * 64;
      final life = LocalLife(
        MemoryLifePersistence()
          ..value = jsonEncode({
            'schema_version': 2,
            'state': <String, dynamic>{},
            'receipts': {
              'r1': 5,
              'r2': {'hash': 'x', 'result': <String, dynamic>{}},
              'r3': {
                'hash': hash,
                'result': {'id': 'a', 'version': 1},
                'extra': 1,
              },
            },
          }),
      );
      expect(
        headLifeAccepts({
          'schema_version': 2,
          'state': <String, dynamic>{},
          'receipts': <String, dynamic>{},
        }),
        isTrue,
      );
      await life.open();
      addTearDown(life.dispose);
      expect(life.operationReceipt('r1'), isNull);
      expect(life.operationReceipt('r2'), isNull);
      expect(life.operationReceipt('r3'), {'id': 'a', 'version': 1});
    });

    final diaryCases =
        <String, (List<Map<String, dynamic>>, void Function(LocalDiary))>{
          'empty id': (
            [
              {
                'id': '',
                'day': '2026-11-20',
                'text': 'a',
                'sources': <String>[],
              },
            ],
            (d) => expect(d.writtenEntries.single.id, 'diary:2026-11-20'),
          ),
          'non-canonical day': (
            [
              {
                'id': 'x',
                'day': '20261120',
                'text': 'a',
                'sources': <String>[],
              },
            ],
            (d) => expect(d.writtenEntries.single.day, '2026-11-20'),
          ),
          'bad source elements': (
            [
              {
                'id': 'x',
                'day': '2026-11-20',
                'text': 'a',
                'sources': ['message:c1:1', '', 3, null],
              },
            ],
            (d) => expect(d.citesConversation('c1'), isTrue),
          ),
          'duplicate days keep the first': (
            [
              {
                'id': 'a',
                'day': '2026-11-20',
                'text': 'first',
                'sources': <String>[],
              },
              {
                'id': 'b',
                'day': '2026-11-20',
                'text': 'second',
                'sources': <String>[],
              },
            ],
            (d) => expect(d.writtenEntries.single.text, 'first'),
          ),
          'lone surrogate in the text': (
            [
              {
                'id': 'x',
                'day': '2026-11-20',
                'text': 'a\ud800',
                'sources': <String>[],
              },
            ],
            (d) => expect(d.writtenEntries.single.text, 'a�'),
          ),
        };
    for (final MapEntry(key: name, value: (rows, check))
        in diaryCases.entries) {
      test('diary: $name', () async {
        check(await diaryOf({'schema_version': 1, 'entries': rows}));
      });
    }

    test('only what the legacy loader refused stays unavailable', () async {
      expect(
        () => buildLegacyImport(memory: '{"schema_version":1,"entries":[1]}'),
        throwsFormatException,
      );
      expect(
        () => buildLegacyImport(
          life: '{"schema_version":2,"state":[],"receipts":{}}',
        ),
        throwsFormatException,
      );
      expect(
        () => buildLegacyImport(
          diary: '{"schema_version":1,"entries":[],"attempts":{"d":1}}',
        ),
        throwsFormatException,
      );
    });
  });

  group('Space directory', () {
    late Directory root;
    const space = SpaceRecord(
      id: 'ledger-hardening',
      name: 'Ledger hardening',
      mode: SpaceMode.standalone,
    );
    Directory spaceDir() => Directory('${root.path}/spaces/${space.id}');
    List<String> holding(String text) => [
      for (final e in spaceDir().listSync(recursive: true).whereType<File>())
        if (utf8
            .decode(e.readAsBytesSync(), allowMalformed: true)
            .contains(text))
          e.uri.pathSegments.last,
    ];

    setUp(() async {
      root = await Directory.systemTemp.createTemp('ledger-hardening-');
      SharedPreferences.setMockInitialValues({'language': 'en'});
      FlutterSecureStorage.setMockInitialValues({});
      SpaceStorage.active = space;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => root.path,
          );
      await spaceDir().create(recursive: true);
    });
    tearDown(() async {
      SpaceStorage.active = null;
      await root.delete(recursive: true);
    });

    LifeHost host({bool background = false}) => LifeHost(
      backgroundReader: background,
      newsRepository: background
          ? null
          : LocalNews(MemoryLifePersistence(), sources: const []),
    );

    test(
      'item 2: forgetting a memory a diary quotes removes the quote everywhere',
      () async {
        const quote = '我对花生过敏，别给我推荐';
        File('${spaceDir().path}/local_memory.json').writeAsStringSync(
          jsonEncode({
            'schema_version': 1,
            'entries': [
              {
                'id': 'allergy',
                'kind': 'fact',
                'text': '对花生过敏',
                'quote': quote,
                'createdAt': '2026-11-01T00:00:00.000Z',
              },
            ],
          }),
        );
        File('${spaceDir().path}/local-diary.json').writeAsStringSync(
          jsonEncode({
            'schema_version': 1,
            'entries': [
              {
                'id': 'diary:2026-11-20',
                'day': '2026-11-20',
                'text': '你说：“$quote”。',
                'sources': ['memory:allergy'],
              },
            ],
          }),
        );
        final life = host();
        await life.open();
        final ledger = life.ledger!;
        final memory = LocalMemoryStore.onLedger(ledger);
        await memory.open();
        final diary = LocalDiary.onLedger(
          ledger,
          material: () => DiaryMaterial(
            ids: {for (final e in memory.active) 'memory:${e.id}'},
            sources: () => [],
          ),
          model: (_, _) => throw StateError('unexpected'),
        );
        await diary.open();
        memory.addForgetListener(diary.reconcile);
        expect(diary.writtenEntries, hasLength(1));
        expect(holding('花生过敏'), isNotEmpty);
        await memory.forget('allergy');
        expect(diary.writtenEntries, isEmpty);
        expect(holding('花生过敏'), isEmpty);
        diary.dispose();
        await memory.close();
        life.dispose();
      },
    );

    test('item 11: a failed open is retried for real', () async {
      final file = File('${spaceDir().path}/${LifeHost.ledgerFile}');
      final competitor = Ledger(FileLifePersistence(file), space: space.id);
      await competitor.open();
      expect(competitor.available, isTrue);
      final life = host();
      addTearDown(life.dispose);
      await expectLater(life.open(), throwsA(anything));
      expect(life.ledger?.available, isFalse);
      await competitor.close();
      await life.open();
      expect(life.ledger!.available, isTrue);
      expect(life.repo?.ready, isTrue);
    });

    test(
      'F: one ledger per host; a retried open brings back all three views',
      () async {
        final file = File('${spaceDir().path}/${LifeHost.ledgerFile}');
        final competitor = Ledger(FileLifePersistence(file), space: space.id);
        await competitor.open();
        final life = host();
        addTearDown(life.dispose);
        await expectLater(life.open(), throwsA(anything));
        final ledger = life.ledger!;
        expect(ledger.available, isFalse);
        expect(ledger.damaged, isFalse);
        final memory = LocalMemoryStore.onLedger(ledger);
        await memory.open();
        addTearDown(memory.close);
        expect(memory.available, isFalse);
        LocalDiary diaryOn() => LocalDiary.onLedger(
          ledger,
          material: () => null,
          model: (_, _) => throw StateError('unexpected'),
        );
        final early = diaryOn();
        await expectLater(early.open(), throwsStateError);
        early.dispose();
        var notified = 0;
        ledger.addListener(() => notified++);
        await competitor.close();
        // Another caller retries the ledger; life follows on its own.
        expect(identical(await life.openLedger(), ledger), isTrue);
        expect(ledger.available, isTrue);
        expect(notified, greaterThan(0));
        expect(memory.available, isTrue);
        for (var i = 0; i < 100 && life.repo?.ready != true; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(life.repo?.ready, isTrue);
        expect(life.error, isNull);
        expect(identical(life.ledger, ledger), isTrue);
        final diary = diaryOn();
        await diary.open();
        diary.dispose();
        await memory.save(
          kind: 'fact',
          text: 'tea',
          quote: 'tea',
          userUtterance: 'tea',
        );
        expect(memory.active.single.text, 'tea');
      },
    );
  });

  group('second review pass', () {
    test('E: a reader whose legacy read fails prefers the ledger', () async {
      final writerDisk = _Disk();
      final writer = _ledger(
        writerDisk,
        legacy: LedgerLegacy(memory: _Source(_memoryFile)),
      );
      await writer.open();
      await writer.close();
      final disk = _Disk(writerDisk.value)..reads.add(null);
      final reader = _ledger(
        disk,
        readOnly: true,
        legacy: LedgerLegacy(memory: _Unreadable()),
      );
      await reader.open();
      expect(reader.available, isTrue);
      expect(reader.entries.keys, ['m-live', 'm-obs']);
    });

    // C: which rows survive, and with which ids and sources.
    final diaryRows = <String, (List<Object?>, List<Map<String, Object?>>)>{
      'skipped as the legacy loader skipped them': (
        [
          {'day': '2026-11-20', 'text': 'a', 'sources': []},
          {'id': 7, 'day': '2026-11-21', 'text': 'b', 'sources': []},
          {'id': 'x', 'day': 'nope', 'text': 'c', 'sources': []},
          {'id': 'y', 'day': '2026-11-22', 'text': 'd'},
          {'id': 'z', 'day': '2026-11-23', 'text': 'e', 'sources': []},
        ],
        [
          {'id': 'z', 'day': '2026-11-23', 'sources': []},
        ],
      ),
      'an empty id': (
        [
          {'id': '', 'day': '2026-11-20', 'text': 'a', 'sources': []},
        ],
        [
          {'id': 'diary:2026-11-20', 'day': '2026-11-20', 'sources': []},
        ],
      ),
      'a duplicate id': (
        [
          {'id': 'x', 'day': '2026-11-20', 'text': 'a', 'sources': []},
          {'id': 'x', 'day': '2026-11-21', 'text': 'b', 'sources': []},
        ],
        [
          {'id': 'x', 'day': '2026-11-20', 'sources': []},
          {'id': 'diary:2026-11-21', 'day': '2026-11-21', 'sources': []},
        ],
      ),
      'another day\'s canonical id': (
        [
          {
            'id': 'diary:2026-11-21',
            'day': '2026-11-20',
            'text': 'a',
            'sources': [],
          },
          {
            'id': 'diary:2026-11-21',
            'day': '2026-11-21',
            'text': 'b',
            'sources': [],
          },
          {
            'id': 'diary:2026-01-01',
            'day': '2026-11-22',
            'text': 'c',
            'sources': [],
          },
        ],
        [
          {'id': 'diary:2026-11-20', 'day': '2026-11-20', 'sources': []},
          {'id': 'diary:2026-11-21', 'day': '2026-11-21', 'sources': []},
          {'id': 'diary:2026-11-22', 'day': '2026-11-22', 'sources': []},
        ],
      ),
      'same day twice keeps the first in the file': (
        [
          {'id': 'b', 'day': '2026-11-20', 'text': 'a', 'sources': []},
          {'id': 'a', 'day': '2026-11-20', 'text': 'b', 'sources': []},
        ],
        [
          {'id': 'b', 'day': '2026-11-20', 'sources': []},
        ],
      ),
      'unusable sources become the missing placeholder': (
        [
          {
            'id': 'x',
            'day': '2026-11-20',
            'text': 'a',
            'sources': ['m:1', '', 3, null],
          },
        ],
        [
          {
            'id': 'x',
            'day': '2026-11-20',
            'sources': [
              'm:1',
              legacyMissingSource,
              legacyMissingSource,
              legacyMissingSource,
            ],
          },
        ],
      ),
    };
    for (final MapEntry(key: name, value: (rows, expected))
        in diaryRows.entries) {
      test('C: diary import, $name', () {
        final entries =
            importDiary({'schema_version': 1, 'entries': rows}).diary['entries']
                as List;
        expect([
          for (final e in entries)
            {'id': e['id'], 'day': e['day'], 'sources': e['sources']},
        ], expected);
      });
    }

    test('C: a diary citing an empty source is still dropped', () async {
      final ledger = _ledger(
        _Disk(),
        space: 'local',
        legacy: LedgerLegacy(
          diary: _Source(
            jsonEncode({
              'schema_version': 1,
              'entries': [
                {
                  'id': 'diary:2026-11-20',
                  'day': '2026-11-20',
                  'text': 'a',
                  'sources': ['message:c1:1', ''],
                },
              ],
            }),
          ),
        ),
      );
      await ledger.open();
      addTearDown(ledger.close);
      final diary = LocalDiary.onLedger(
        ledger,
        material: () => DiaryMaterial(ids: {'message:c1:1'}, sources: () => []),
        model: (_, _) => throw StateError('unexpected'),
      );
      addTearDown(diary.dispose);
      await diary.open();
      expect(diary.writtenEntries, isEmpty);
      expect(ledger.diary['entries'], isEmpty);
    });

    test('D: legacy times without a zone are UTC; days are textual', () {
      expect(
        legacyTimestamp('2026-11-20T23:30:00'),
        '2026-11-20T23:30:00.000Z',
      );
      expect(legacyTimestamp('2026-03-08 02:30'), '2026-03-08T02:30:00.000Z');
      expect(legacyTimestamp('2026-11-20'), '2026-11-20T00:00:00.000Z');
      expect(
        legacyTimestamp('2026-11-20T23:30:00+08:00'),
        '2026-11-20T15:30:00.000Z',
      );
      final entries =
          importDiary({
                'schema_version': 1,
                'entries': [
                  {
                    'id': 'x',
                    'day': '2026-11-20T23:30:00-05:00',
                    'text': 'a',
                    'sources': [],
                    'generated_at': '2026-11-21T01:00:00',
                  },
                ],
              }).diary['entries']
              as List;
      expect(entries.single['day'], '2026-11-20');
      expect(entries.single['generated_at'], '2026-11-21T01:00:00.000Z');
    });

    test('G: a new entry cites every source; a known one takes none', () async {
      final disk = _Disk();
      final ledger = _ledger(disk);
      await ledger.open();
      addTearDown(ledger.close);
      final store = LocalMemoryStore.onLedger(ledger);
      await store.open();
      addTearDown(store.close);
      // A model entry that later candidates fold onto.
      expect(
        await store.observeBatch(
          sources: [(ref: 'm:0', text: '我喜欢绿茶')],
          items: [
            (text: '喜欢绿茶', quote: '我喜欢绿茶', sources: ['m:0']),
          ],
        ),
        [ObservedSave.saved],
      );
      final results = await store.observeBatch(
        sources: [
          (ref: 'm:1', text: '我住在杭州'),
          (ref: 'm:2', text: '杭州西湖边就是我家'),
          (ref: 'm:3', text: '绿茶真好喝'),
          (ref: 'm:4', text: '还是绿茶'),
        ],
        items: [
          // One candidate citing two messages: the quote on the first only.
          (text: '住在杭州', quote: '我住在杭州', sources: ['m:1', 'm:2']),
          // Two candidates folding onto the existing entry: nothing (§8).
          (text: '喜欢绿茶', quote: '绿茶真好喝', sources: ['m:3']),
          (text: '喜欢绿茶 ', quote: '还是绿茶', sources: ['m:4']),
        ],
      );
      expect(results, [
        ObservedSave.saved,
        ObservedSave.duplicate,
        ObservedSave.duplicate,
      ]);
      String hashOf(String text) => textHash('s1', text);
      final home = ledger.entries[keyedId('fact', '住在杭州')] as Map;
      expect(home['evidence'], [
        {'ref': 'm:1', 'quote': '我住在杭州', 'hash': hashOf('我住在杭州')},
        {'ref': 'm:2', 'hash': hashOf('杭州西湖边就是我家')},
      ]);
      expect(
        home['hashes'],
        containsAll([hashOf('我住在杭州'), hashOf('杭州西湖边就是我家')]),
      );
      final tea = ledger.entries[keyedId('fact', '喜欢绿茶')] as Map;
      expect([for (final e in tea['evidence'] as List) e['ref']], ['m:0']);
      expect(tea['hashes'], [hashOf('我喜欢绿茶')]);
      expect(ledger.receipts.keys, containsAll(['m:3', 'm:4']));
    });

    test('H: a synthesised life id never takes an existing one', () {
      final life = importLife({
        'schema_version': 2,
        'state': {
          'todos': [
            {'id': 'legacy:todos:1', 'version': 1, 'title': 'a'},
            {'version': 1, 'title': 'b'},
          ],
        },
        'receipts': <String, dynamic>{},
      });
      expect(
        [for (final row in life['state']['todos'] as List) row['id']],
        ['legacy:todos:1', 'legacy:todos:1~2'],
      );
    });

    test(
      'I: a migrated receipt for expected_version 1.0 is honoured',
      () async {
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

        final created = run('c1', {
          'op': 'create',
          'kind': 'todo',
          'title': 't',
        });
        final update = {
          'op': 'update',
          'kind': 'todo',
          'id': created['id'],
          'expected_version': 1.0,
          'status': 'done',
        };
        final first = run('u1', update);
        final life = LocalLife(
          MemoryLifePersistence()
            ..value = jsonEncode({
              'schema_version': 2,
              'state': state,
              'receipts': receipts,
            }),
        );
        await life.open();
        addTearDown(life.dispose);
        expect(await life.mutate(update, operationId: 'u1'), first);
        await expectLater(
          life.mutate({...update, 'status': 'open'}, operationId: 'u1'),
          throwsStateError,
        );
      },
    );

    test('J: a day dropped right after its write is not "written"', () async {
      final disk = _Disk()..gateWhen = (data) => data.contains('diary.write');
      final ledger = _ledger(disk, space: 'local');
      await ledger.open();
      addTearDown(ledger.close);
      final ids = {'a'};
      final diary = LocalDiary.onLedger(
        ledger,
        now: () => _diaryNow,
        material: () => DiaryMaterial(
          ids: ids,
          sources: () => [if (ids.contains('a')) _diarySource('a', '昨天')],
        ),
        model: (_, _) async => _reply('我记得这一天。'),
      );
      addTearDown(diary.dispose);
      await diary.open();
      disk.gate = Completer();
      final run = diary.check();
      await pumpEventQueue(times: 100);
      ids.remove('a');
      disk.gate!.complete();
      await run;
      expect(diary.writtenEntries, isEmpty);
      expect(diary.state, isNot('written'));
    });
  });
}

Map<String, dynamic> _deep(int levels) {
  Map<String, dynamic> value = {'leaf': true};
  for (var i = 0; i < levels; i++) {
    value = {'n': value};
  }
  return value;
}

/// A legacy file whose delete fails while [fail] is set.
const _uuidA = '0b9f8c1e-1d2a-4c3b-9e8f-7a6b5c4d3e2f';
const _uuidB = '1c2d3e4f-5a6b-4c7d-8e9f-0a1b2c3d4e5f';

class _StuckFile implements LegacySource {
  _StuckFile(this.inner);
  final FileLegacySource inner;
  bool fail = true;
  @override
  Future<String?> read() => inner.read();
  @override
  Future<void> delete() async {
    if (fail) throw const FileSystemException('delete failed');
    await inner.delete();
  }
}

class _CountingFile extends FileLifePersistence {
  _CountingFile(super.file);
  int writes = 0;
  @override
  Future<void> write(String value) async {
    writes += 1;
    await super.write(value);
  }
}

const _legacyMemory = '''
{"schema_version":1,"entries":[
 {"id":"m-live","kind":"preference","text":"喜欢绿茶","quote":"我喜欢绿茶","createdAt":"2026-11-01T08:00:00.000Z","forgottenAt":null},
 {"id":"m-gone","kind":"fact","text":"","quote":"","createdAt":"2026-11-01T00:00:00.000Z","forgottenAt":"2026-11-02T00:00:00.000Z"}
]}''';

const _legacyLife =
    '{"schema_version":2,"state":{"todos":[],"ideas":[],"goals":[],'
    '"profile":{"about":"夜跑","version":1}},"receipts":{}}';

const _legacyDiary = '''
{"schema_version":1,
 "entries":[{"id":"diary:2026-11-20","day":"2026-11-20","text":"今天去爬山。","sources":["message:c1:1"]}],
 "deleted":["2026-11-19"],
 "attempts":{"2026-11-21":{"count":2,"at":"2026-11-22T00:00:00.000Z"}},
 "state":"failed"}''';

void _simpleImport() {
  group('§8 one simple import', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('ledger_import');
    });
    tearDown(() => dir.delete(recursive: true));
    File at(String name) => File('${dir.path}/$name');
    Set<String> names() => {
      for (final e in dir.listSync()) e.uri.pathSegments.last,
    };
    const ledgerName = 'ledger-v1.json';
    const memoryName = 'local_memory.json';
    const lifeName = 'local-life-v2.json';
    const diaryName = 'local-diary.json';
    Ledger onDisk({LedgerLegacy? legacy, DateTime Function()? now}) => Ledger(
      _CountingFile(at(ledgerName)),
      space: 's1',
      legacy: legacy ?? LedgerLegacy.files(dir),
      now: now ?? _clock(),
      newDevice: () => 'dev0',
    );
    int writes(Ledger ledger) => (ledger.persistence as _CountingFile).writes;

    test('(a) a failed legacy delete never brings an import back', () async {
      at(memoryName).writeAsStringSync(_legacyMemory);
      at(diaryName).writeAsStringSync(_legacyDiary);
      final diary = _StuckFile(FileLegacySource(at(diaryName)));
      LedgerLegacy legacy() =>
          LedgerLegacy(memory: FileLegacySource(at(memoryName)), diary: diary);
      final first = onDisk(legacy: legacy());
      await first.open();
      expect(first.available, isTrue);
      expect(names(), {ledgerName, diaryName});
      final store = LocalMemoryStore.onLedger(first);
      await store.open();
      // The user forgets the imported tombstone again: nothing changes.
      await store.forget('m-gone');
      await store.close();
      await first.close();
      final bytes = at(ledgerName).readAsStringSync();
      for (final retry in [false, true]) {
        diary.fail = !retry;
        final again = onDisk(legacy: legacy());
        await again.open();
        expect(again.available, isTrue);
        final live = again.entries['m-live'] as Map;
        expect(live['deleted'], isNull);
        expect(live['content'], {'text': '喜欢绿茶'});
        expect((again.diary['entries'] as Map).keys, ['2026-11-20']);
        expect(writes(again), 0);
        expect(at(ledgerName).readAsStringSync(), bytes);
        expect(names(), retry ? {ledgerName} : {ledgerName, diaryName});
        await again.close();
      }
    });

    test('(b) an interrupted reset stays an empty ledger', () async {
      at(memoryName).writeAsStringSync(_legacyMemory);
      at(lifeName).writeAsStringSync(_legacyLife);
      at(diaryName).writeAsStringSync(_legacyDiary);
      at(ledgerName).writeAsStringSync('{"broken');
      final stuck = [
        for (final name in [memoryName, lifeName, diaryName])
          _StuckFile(FileLegacySource(at(name))),
      ];
      final ledger = onDisk(
        legacy: LedgerLegacy(memory: stuck[0], life: stuck[1], diary: stuck[2]),
      );
      await ledger.open();
      expect(ledger.damaged, isTrue);
      // The empty ledger lands; the legacy deletes do not.
      await ledger.resetUnavailable();
      expect(ledger.available, isTrue);
      expect(ledger.local('imported'), ['memory', 'life', 'diary']);
      await ledger.close();
      final bytes = at(ledgerName).readAsStringSync();
      at('$memoryName.$_uuidA.pending').writeAsStringSync('明文');
      for (var i = 0; i < 2; i++) {
        final again = onDisk();
        await again.open();
        expect(again.available, isTrue);
        expect(again.entries, isEmpty);
        expect(again.life['profile'], {'about': '', 'version': 0});
        expect(again.diary['entries'], isEmpty);
        expect(writes(again), 0);
        expect(at(ledgerName).readAsStringSync(), bytes);
        // Recorded as imported, so the next open finishes the deletes (§8).
        expect(names().where((n) => !n.contains('.corrupt-')), {ledgerName});
        await again.close();
      }
    });

    test(
      'a reset deletes the legacy files and their temporary files',
      () async {
        at(memoryName).writeAsStringSync(_legacyMemory);
        at(lifeName).writeAsStringSync(_legacyLife);
        at('$memoryName.$_uuidA.pending').writeAsStringSync('明文');
        at('$diaryName.$_uuidB.pending').writeAsStringSync('明文');
        at('other.json.$_uuidA.pending').writeAsStringSync('x');
        at(ledgerName).writeAsStringSync('{"broken');
        final ledger = onDisk();
        await ledger.open();
        expect(ledger.damaged, isTrue);
        await ledger.resetUnavailable();
        expect(names().where((n) => !n.contains('.corrupt-')), {
          ledgerName,
          'other.json.$_uuidA.pending',
        });
        await ledger.close();
        final again = onDisk();
        await again.open();
        expect(again.local('imported'), ['memory', 'life', 'diary']);
        expect(again.entries, isEmpty);
        await again.close();
      },
    );

    test('legacy temporary files go with their imported legacy file', () async {
      const never = '{"schema_version":3}';
      final kept = {
        '$lifeName.$_uuidA.pending', // Its kind was skipped.
        '$memoryName.x.pending', // Not the persistence's naming.
        '$memoryName.$_uuidA.pending.bak',
        'other.json.$_uuidA.pending',
      };
      at(memoryName).writeAsStringSync(_legacyMemory);
      at(lifeName).writeAsStringSync(never);
      at('$memoryName.$_uuidA.pending').writeAsStringSync('明文');
      for (final name in kept) {
        at(name).writeAsStringSync('x');
      }
      final first = onDisk();
      await first.open();
      expect(first.local('imported'), ['memory']);
      await first.close();
      expect(names(), {ledgerName, lifeName, ...kept});
      // Later opens of an imported kind delete one that turns up again; a
      // read-only open deletes nothing.
      at('$memoryName.$_uuidB.pending').writeAsStringSync('明文');
      final reader = Ledger(
        FileLifePersistence(at(ledgerName)),
        space: 's1',
        legacy: LedgerLegacy.files(dir),
        readOnly: true,
      );
      await reader.open();
      expect(reader.available, isTrue);
      await reader.close();
      expect(names(), contains('$memoryName.$_uuidB.pending'));
      final again = onDisk();
      await again.open();
      expect(writes(again), 0);
      await again.close();
      expect(names(), {ledgerName, lifeName, ...kept});
    });

    test(
      '(c) a rejected or reused forget in the log touches nothing',
      () async {
        // Imported: life only; the memory file did not convert and stays.
        const brokenMemory = '{"schema_version":1,"entries":[';
        at(memoryName).writeAsStringSync(brokenMemory);
        at(lifeName).writeAsStringSync(_legacyLife);
        final first = onDisk();
        await first.open();
        expect(first.local('imported'), ['life']);
        await first.append(
          type: 'entry.put',
          by: 'user',
          body: {
            'entry': 'e1',
            'kind': 'fact',
            'origin': 'stated',
            'content': {'text': 'kept'},
            'evidence': <dynamic>[],
          },
        );
        await first.close();
        // By hand: a forget replay rejects, and one reusing an earlier id.
        final file = jsonDecode(at(ledgerName).readAsStringSync()) as Map;
        Map<String, dynamic> forget(int n, String entry) => {
          'id': 'dev0:$n',
          'device': 'dev0',
          'n': n,
          'at': '2026-12-02T09:00:00.000Z',
          'by': 'user',
          'type': 'entry.forget',
          'body': {'entry': entry},
        };
        (file['ops'] as List).addAll([forget(3, 'nope'), forget(2, 'e1')]);
        at(ledgerName).writeAsStringSync(jsonEncode(file));
        // A legacy diary of a kind never imported.
        at(diaryName).writeAsStringSync(_legacyDiary);
        final bytes = at(ledgerName).readAsStringSync();
        for (var i = 0; i < 2; i++) {
          final again = onDisk();
          await again.open();
          expect(again.available, isTrue);
          expect((again.entries['e1'] as Map)['deleted'], isNull);
          expect(again.diary['entries'], isEmpty);
          expect(writes(again), 0);
          await again.close();
          expect(at(ledgerName).readAsStringSync(), bytes);
          expect(at(memoryName).readAsStringSync(), brokenMemory);
          expect(at(diaryName).readAsStringSync(), _legacyDiary);
          expect(names(), {ledgerName, memoryName, diaryName});
        }
      },
    );

    test('one malformed file is skipped, byte for byte, for good', () async {
      final malformed = [...utf8.encode('{"schema_version":1,"ent'), 0xff];
      at(memoryName).writeAsBytesSync(malformed);
      at(lifeName).writeAsStringSync(_legacyLife);
      at(diaryName).writeAsStringSync(_legacyDiary);
      for (var i = 0; i < 3; i++) {
        final ledger = onDisk();
        await ledger.open();
        expect(ledger.available, isTrue);
        expect(ledger.local('imported'), ['life', 'diary']);
        expect(ledger.life['profile'], {'about': '夜跑', 'version': 1});
        expect((ledger.diary['entries'] as Map).keys, ['2026-11-20']);
        expect(writes(ledger), i == 0 ? 1 : 0);
        // Its kind starts empty and works.
        expect(ledger.entries, hasLength(i < 2 ? 0 : 1));
        if (i == 1) {
          final store = LocalMemoryStore.onLedger(ledger);
          await store.open();
          await store.save(
            kind: 'fact',
            text: 'new',
            quote: 'new',
            userUtterance: 'new',
          );
          await store.close();
        }
        await ledger.close();
        expect(names(), {ledgerName, memoryName});
        expect(at(memoryName).readAsBytesSync(), malformed);
      }
    });

    test('a crash before the deletes: the next open only deletes', () async {
      at(memoryName).writeAsStringSync(_legacyMemory);
      at(diaryName).writeAsStringSync(_legacyDiary);
      const never = '{"schema_version":3}';
      at(lifeName).writeAsStringSync(never);
      final first = onDisk(
        legacy: LedgerLegacy(
          memory: _StuckFile(FileLegacySource(at(memoryName))),
          life: FileLegacySource(at(lifeName)),
          diary: _StuckFile(FileLegacySource(at(diaryName))),
        ),
      );
      await first.open();
      expect(writes(first), 1);
      await first.close();
      expect(names(), {ledgerName, memoryName, lifeName, diaryName});
      final bytes = at(ledgerName).readAsStringSync();
      final second = onDisk();
      await second.open();
      expect(writes(second), 0);
      expect(second.entries.keys, ['m-live', 'm-gone']);
      await second.close();
      expect(names(), {ledgerName, lifeName});
      expect(at(lifeName).readAsStringSync(), never);
      final third = onDisk();
      await third.open();
      expect(writes(third), 0);
      await third.close();
      expect(at(ledgerName).readAsStringSync(), bytes);
      expect(names(), {ledgerName, lifeName});
    });

    test('a missing legacy file reads as absent and deletes fine', () async {
      final source = FileLegacySource(at(memoryName));
      expect(await source.read(), isNull);
      await source.delete();
      expect(names(), isEmpty);
    });

    test(
      'an import replay refuses writes nothing and touches nothing',
      () async {
        at(memoryName).writeAsStringSync(_legacyMemory);
        // A clock outside §2's years makes the import op's envelope invalid.
        final ledger = onDisk(now: () => DateTime.utc(10000));
        await ledger.open();
        expect(ledger.available, isTrue);
        expect(ledger.entries, isEmpty);
        expect(ledger.local('imported'), isNull);
        expect(writes(ledger), 0);
        await ledger.close();
        expect(names(), {memoryName});
        expect(at(memoryName).readAsStringSync(), _legacyMemory);
      },
    );
  });

  group('§8 a duplicate observation writes nothing', () {
    List<dynamic> opsOf(MemoryPersistence disk) =>
        jsonDecode(disk.value!)['ops'] as List;

    test('only receipts, and the shown quote survives a reopen', () async {
      final disk = MemoryPersistence();
      var store = LocalMemoryStore(disk);
      await store.open();
      await store.observeBatch(
        sources: [(ref: 'm1', text: '周末练手冲咖啡')],
        items: [
          (text: '手冲咖啡', quote: '周末练手冲咖啡', sources: ['m1']),
        ],
      );
      // A user's own fact counts as well.
      await store.save(
        kind: 'fact',
        text: 'Green Tea',
        quote: '绿茶',
        userUtterance: '记住我爱喝绿茶',
      );
      final before = opsOf(disk).length;
      final results = await store.observeBatch(
        sources: [(ref: 'm2', text: '又练手冲咖啡'), (ref: 'm3', text: 'green tea')],
        items: [
          (text: '手冲咖啡 ', quote: '又练手冲咖啡', sources: ['m2']),
          (text: 'green  tea', quote: 'green tea', sources: ['m3']),
        ],
      );
      expect(results, [ObservedSave.duplicate, ObservedSave.duplicate]);
      final ops = opsOf(disk);
      expect(ops, hasLength(before + 1));
      expect(ops.last['type'], 'extract.commit');
      expect(ops.last['body']['puts'], isEmpty);
      expect(
        [for (final s in ops.last['body']['sources']) s['ref']],
        ['m2', 'm3'],
      );
      await store.close();
      store = LocalMemoryStore(disk);
      await store.open();
      final coffee = store.active.firstWhere((e) => e.text == '手冲咖啡');
      expect(coffee.quote, '周末练手冲咖啡');
      expect(coffee.source, 'm1');
      final tea = store.active.firstWhere((e) => e.text == 'Green Tea');
      expect(tea.quote, '绿茶');
      expect(
        await store.observe(text: 'GREEN TEA ', quote: 'q', source: 'm4'),
        ObservedSave.duplicate,
      );
      expect(opsOf(disk), hasLength(before + 1));
      await store.close();
    });

    test('200 re-observations grow the log by receipts only', () async {
      final disk = MemoryPersistence();
      final store = LocalMemoryStore(disk);
      await store.open();
      addTearDown(store.close);
      await store.observeBatch(
        sources: [(ref: 'm0', text: '我住在杭州')],
        items: [
          (text: '住在杭州', quote: '我住在杭州', sources: ['m0']),
        ],
      );
      for (var i = 1; i <= 200; i++) {
        expect(
          await store.observeBatch(
            sources: [(ref: 'm$i', text: '还住在杭州 $i')],
            items: [
              (
                text: i.isEven ? '住在杭州' : ' 住在杭州 ',
                quote: '杭州 $i',
                sources: ['m$i'],
              ),
            ],
          ),
          [ObservedSave.duplicate],
        );
      }
      // §7.1: past Ledger.foldAt ops the log folds into the checkpoint, so
      // count by n and look at what is left after the fold.
      final file = jsonDecode(disk.value!) as Map<String, dynamic>;
      expect(file['n'], 201);
      final ops = opsOf(disk);
      expect(ops, hasLength(201 % Ledger.foldAt));
      for (final op in ops) {
        expect(op['type'], 'extract.commit');
        expect(op['body']['puts'], isEmpty);
      }
      final state =
          replayFrom('local', file['checkpoint'], ops)['state'] as Map;
      expect(state['receipts'], hasLength(201));
      final entry = (state['entries'] as Map).values.single;
      expect(entry['evidence'], hasLength(1));
      expect(entry['hashes'], hasLength(1));
      expect(store.active.single.quote, '我住在杭州');
    });

    test('Ä and ä are two puts, two entries', () async {
      final disk = MemoryPersistence();
      final store = LocalMemoryStore(disk);
      await store.open();
      addTearDown(store.close);
      final results = await store.observeBatch(
        sources: [
          (ref: 'm1', text: 'Äpfel mag ich'),
          (ref: 'm2', text: 'äpfel'),
        ],
        items: [
          (text: 'Äpfel', quote: 'Äpfel mag ich', sources: ['m1']),
          (text: 'äpfel', quote: 'äpfel', sources: ['m2']),
        ],
      );
      final puts = opsOf(disk).last['body']['puts'] as List;
      for (final put in puts) {
        expect(put['entry'], keyedId('fact', put['content']['text'] as String));
      }
      expect(puts.map((put) => put['evidence']), [
        [
          {'ref': 'm1', 'quote': 'Äpfel mag ich'},
        ],
        [
          {'ref': 'm2', 'quote': 'äpfel'},
        ],
      ]);
      expect(results, [ObservedSave.saved, ObservedSave.saved]);
      expect(store.active.map((e) => e.text), ['Äpfel', 'äpfel']);
    });
  });

  group('§8 legacy diary days', () {
    const days = <String, String?>{
      '2026-11-20': '2026-11-20',
      '2026-11-20T23:30:00': '2026-11-20',
      '2026-11-20 08:00': '2026-11-20',
      '2026-11-20T08:00:00.123Z': '2026-11-20',
      // An offset that crosses midnight in UTC or a local zone.
      '2026-11-20T23:30:00-05:00': '2026-11-20',
      '2026-11-20T00:30:00+14:00': '2026-11-20',
      // A time in a daylight-saving gap.
      '2026-03-08T02:30:00': '2026-03-08',
      '2026-03-29 02:30': '2026-03-29',
      '20111230': '2011-12-30',
      '20111230T120000': '2011-12-30',
      '2026-11-20junk': null,
      '2026-11-20T': null,
      '2026-02-30': null,
      '2026-11-2': null,
      '2026/11/20': null,
      '26-11-20': null,
      ' 2026-11-20': null,
      '+002026-11-20': null,
      '20261320': null,
      '202611-20': null,
      '': null,
    };
    for (final MapEntry(key: day, value: expected) in days.entries) {
      test('"$day"', () {
        final rows =
            importDiary({
                  'schema_version': 1,
                  'entries': [
                    {
                      'id': 'x',
                      'day': day,
                      'text': 't',
                      'sources': <dynamic>[],
                    },
                  ],
                }).diary['entries']
                as List;
        expect([for (final row in rows) row['day']], [?expected]);
        final closed =
            importDiary({
                  'schema_version': 1,
                  'entries': <dynamic>[],
                  'deleted': [day],
                }).diary['closed']
                as Map;
        expect(closed.keys, [?expected]);
      });
    }

    test('a junk deleted day closes nothing', () {
      final diary = importDiary({
        'schema_version': 1,
        'entries': [
          {'id': 'x', 'day': '2026-11-20', 'text': 't', 'sources': <dynamic>[]},
        ],
        'deleted': ['2026-11-20junk'],
      }).diary;
      expect(diary['closed'], isEmpty);
      expect((diary['entries'] as List).single['day'], '2026-11-20');
    });
  });
}
