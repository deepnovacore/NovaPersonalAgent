import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/ledger/replay.dart' show replay, replayFrom;
import 'package:nova_mobile/personal/life_reducer.dart';
import 'package:nova_mobile/personal/local_diary.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

// LocalLife and LocalDiary on their private ledgers (09-ledger-spec.md §8).

class _Counting extends MemoryLifePersistence {
  _Counting([String? initial]) {
    value = initial;
  }
  int writes = 0;
  @override
  Future<void> write(String next) async {
    writes++;
    await super.write(next);
  }
}

Map<String, dynamic> _file(MemoryLifePersistence disk) =>
    jsonDecode(disk.value!) as Map<String, dynamic>;

/// The state the file holds: its checkpoint, then its ops (§7.1).
Map<String, dynamic> _replayed(MemoryLifePersistence disk) =>
    replayFrom('local', _file(disk)['checkpoint'], _file(disk)['ops'])['state']
        as Map<String, dynamic>;

List<String> _types(MemoryLifePersistence disk) => [
  for (final op in _file(disk)['ops'] as List) (op as Map)['type'] as String,
];

/// local-life-v2.json as the legacy LocalLife wrote it, with persona-style
/// deterministic op ids.
({Map<String, dynamic> file, Map<String, Map<String, dynamic>> inputs})
_legacyLife() {
  var state = emptyLife();
  final receipts = <String, dynamic>{};
  final inputs = <String, Map<String, dynamic>>{};
  Map<String, dynamic> run(String id, Map<String, dynamic> input) {
    final reduced = reduceLife(state, input, id);
    state = reduced.state;
    inputs[id] = input;
    receipts[id] = {'hash': lifeFingerprint(input), 'result': reduced.result};
    return reduced.result;
  }

  run('experience.sample.profile', {
    'op': 'profile',
    'about': '夜跑爱好者',
    'expected_version': 0,
  });
  final goal = run('experience.sample.goal.0', {
    'op': 'create',
    'kind': 'goal',
    'title': '跑半马',
  });
  final todo = run('experience.sample.todo.0', {
    'op': 'create',
    'kind': 'todo',
    'title': '买跑鞋',
    'due': '2026-12-10',
    'goal_id': goal['id'],
  });
  run('experience.sample.todo.0.state', {
    'op': 'update',
    'kind': 'todo',
    'id': todo['id'],
    'expected_version': 1,
    'status': 'done',
  });
  run('experience.sample.idea.0', {
    'op': 'create',
    'kind': 'idea',
    'title': '写跑步日志',
  });
  return (
    file: {'schema_version': 2, 'state': state, 'receipts': receipts},
    inputs: inputs,
  );
}

final _now = DateTime(2026, 11, 25, 9);

DiarySource _source(String id, String text, {int daysAgo = 1}) => DiarySource(
  id: id,
  kind: 'user_message',
  text: text,
  time: DateTime(2026, 11, 25 - daysAgo, 20),
);

String _reply(String text) => jsonEncode({
  'paragraphs': [
    {
      'text': text,
      'refs': ['s1'],
    },
  ],
});

final _closed = <LocalDiary>{};

void _close(LocalDiary diary) {
  _closed.add(diary);
  diary.dispose();
}

LocalDiary _diary(
  LifePersistence disk,
  List<DiarySource> sources, {
  Set<String> extraIds = const {},
  FutureOr<String> Function()? reply,
  List<int>? calls,
  DateTime Function()? now,
}) {
  final diary = LocalDiary(
    persistence: disk,
    now: now ?? () => _now,
    timeout: const Duration(seconds: 5),
    material: () => DiaryMaterial(
      ids: {for (final s in sources) s.id, ...extraIds},
      sources: () => sources,
    ),
    model: (_, _) async {
      calls?.add(1);
      return await reply!();
    },
  );
  addTearDown(() => _closed.contains(diary) ? null : diary.dispose());
  return diary;
}

void main() {
  group('LocalLife', () {
    test(
      'a legacy file migrates in place: rows, versions, receipts and op ids',
      () async {
        final legacy = _legacyLife();
        final raw = jsonEncode(legacy.file);
        final disk = _Counting(raw);
        final life = LocalLife(disk);
        await life.open();
        // Exactly what the legacy store showed.
        expect(
          jsonEncode(life.life),
          jsonEncode(
            projectLife(Map<String, dynamic>.from(legacy.file['state'] as Map)),
          ),
        );
        expect(_types(disk), ['import']);
        final receipts = legacy.file['receipts'] as Map;
        for (final id in legacy.inputs.keys) {
          expect(life.operationReceipt(id), (receipts[id] as Map)['result']);
        }
        // Persona-style seeding stays idempotent: nothing is appended.
        final writes = disk.writes;
        for (final MapEntry(key: id, value: input) in legacy.inputs.entries) {
          expect(
            await life.mutate(input, operationId: id),
            (receipts[id] as Map)['result'],
          );
        }
        expect(disk.writes, writes);
        await expectLater(
          life.mutate({
            'op': 'profile',
            'about': 'other',
            'expected_version': 0,
          }, operationId: 'experience.sample.profile'),
          throwsA(
            isA<StateError>().having((e) => e.message, 'm', 'op_id_conflict'),
          ),
        );
        // Versions continue from the imported rows.
        final todo = (life.life['todos'] as List).single as Map;
        expect(todo['version'], 2);
        await expectLater(
          life.mutate({
            'op': 'update',
            'kind': 'todo',
            'id': todo['id'],
            'expected_version': 1,
            'title': 'stale',
          }, operationId: 'stale'),
          throwsA(
            isA<StateError>().having((e) => e.message, 'm', 'version_conflict'),
          ),
        );
        final updated = await life.mutate({
          'op': 'update',
          'kind': 'todo',
          'id': todo['id'],
          'expected_version': 2,
          'title': '买新跑鞋',
        }, operationId: 'next');
        expect(updated, {'id': todo['id'], 'version': 3});
        expect(_types(disk), ['import', 'life.apply']);
        life.dispose();
        // A later store reads the ledger, not the legacy shape.
        final again = LocalLife(disk);
        addTearDown(again.dispose);
        await again.open();
        expect((again.life['todos'] as List).single['title'], '买新跑鞋');
        expect(again.life['receipts'], isEmpty);
      },
    );

    test(
      'a file that cannot be used throws and is never overwritten',
      () async {
        for (final raw in [
          '{broken',
          jsonEncode({'schema_version': 3, 'state': {}, 'receipts': {}}),
        ]) {
          final disk = _Counting(raw);
          final life = LocalLife(disk);
          await expectLater(
            life.open(),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                'unsupported_local_store',
              ),
            ),
          );
          expect(life.ready, isFalse);
          expect(disk.value, raw);
          expect(disk.writes, 0);
          life.dispose();
          // The failed store holds nothing: a repaired file opens.
          disk.value = null;
          final repaired = LocalLife(disk);
          await repaired.open();
          repaired.dispose();
        }
      },
    );

    test('read-only never writes or migrates and refuses mutations', () async {
      final raw = jsonEncode(_legacyLife().file);
      final disk = _Counting(raw);
      final reader = LocalLife(disk, readOnly: true);
      await reader.open();
      expect((reader.life['todos'] as List).single['status'], 'done');
      expect(reader.operationReceipt('experience.sample.goal.0'), isNotNull);
      await expectLater(
        reader.mutate({
          'op': 'create',
          'kind': 'todo',
          'title': 'x',
        }, operationId: 'x'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'm',
            'local_store_read_only',
          ),
        ),
      );
      // A writer beside it migrates and writes; the reader keeps its snapshot.
      final writer = LocalLife(disk);
      addTearDown(writer.dispose);
      await writer.open();
      await writer.mutate({
        'op': 'create',
        'kind': 'todo',
        'title': 'new',
      }, operationId: 'w');
      expect(reader.life['todos'], hasLength(1));
      expect(writer.life['todos'], hasLength(2));
      final writes = disk.writes;
      reader.dispose();
      final empty = _Counting();
      final fresh = LocalLife(empty, readOnly: true);
      await fresh.open();
      expect(fresh.life['todos'], isEmpty);
      fresh.dispose();
      expect(empty.writes, 0);
      expect(empty.value, isNull);
      expect(disk.writes, writes);
    });

    test(
      'two live stores on one persistence share its single writer',
      () async {
        final disk = MemoryLifePersistence();
        final a = LocalLife(disk), b = LocalLife(disk);
        await Future.wait([a.open(), b.open()]);
        var notified = 0;
        b.addListener(() => notified++);
        final created = await a.mutate({
          'op': 'create',
          'kind': 'todo',
          'title': 'shared',
        }, operationId: 'one');
        expect(b.life['todos'], hasLength(1));
        expect(notified, 1);
        expect(b.revision, 2);
        expect(
          await b.mutate({
            'op': 'create',
            'kind': 'todo',
            'title': 'shared',
          }, operationId: 'one'),
          created,
        );
        a.dispose();
        // The other keeps writing, and a frozen copy stays readable.
        await b.mutate({
          'op': 'update',
          'kind': 'todo',
          'id': created['id'],
          'expected_version': 1,
          'status': 'done',
        }, operationId: 'two');
        expect((a.life['todos'] as List).single['status'], 'open');
        b.dispose();
        final c = LocalLife(disk);
        await c.open();
        expect((c.life['todos'] as List).single['status'], 'done');
        c.dispose();
      },
    );

    test('file stores share by canonical file, not by object', () async {
      final directory = await Directory.systemTemp.createTemp('local-life-');
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/local-life-v2.json';
      final a = LocalLife(FileLifePersistence(File(path)));
      final b = LocalLife(FileLifePersistence(File(path)));
      await a.open();
      await b.open();
      await a.mutate({
        'op': 'create',
        'kind': 'idea',
        'title': 'one file',
      }, operationId: 'i');
      expect(b.life['ideas'], hasLength(1));
      a.dispose();
      b.dispose();
    });

    test('another owner of the file makes open fail', () async {
      final disk = MemoryLifePersistence();
      final owner = Ledger(disk, space: 'local');
      await owner.open();
      final life = LocalLife(disk);
      await expectLater(
        life.open(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'm',
            'local_store_unavailable',
          ),
        ),
      );
      life.dispose();
      await owner.close();
    });

    test('onLedger neither opens nor closes the ledger', () async {
      final disk = MemoryLifePersistence();
      final ledger = Ledger(disk, space: 's1');
      final early = LocalLife.onLedger(ledger);
      await expectLater(early.open(), throwsStateError);
      early.dispose();
      await ledger.open();
      final life = LocalLife.onLedger(ledger);
      await life.open();
      await life.mutate({
        'op': 'create',
        'kind': 'goal',
        'title': 'g',
      }, operationId: 'g');
      life.dispose();
      expect(ledger.available, isTrue);
      expect(ledger.life['goals'], hasLength(1));
      await ledger.close();
    });

    test(
      'an input the legacy reducer accepts but the ledger refuses',
      () async {
        final disk = _Counting();
        final life = LocalLife(disk);
        addTearDown(life.dispose);
        await life.open();
        final writes = disk.writes;
        // A lone surrogate is outside the §2 value domain.
        await expectLater(
          life.mutate({
            'op': 'create',
            'kind': 'todo',
            'title': 'a\uD800',
          }, operationId: 'bad'),
          throwsA(isA<StateError>().having((e) => e.message, 'm', 'envelope')),
        );
        expect(life.life['todos'], isEmpty);
        expect(life.operationReceipt('bad'), isNull);
        expect(disk.writes, writes);
      },
    );

    test('op timestamps have the legacy toIso8601String format', () {
      for (final time in [
        DateTime.utc(2026, 12, 2, 8),
        DateTime.utc(2026, 12, 2, 8, 0, 0, 120),
        DateTime.utc(2026, 12, 2, 8, 0, 0, 120, 7),
        DateTime(2026, 1, 1, 0, 0, 0, 0, 1),
      ]) {
        expect(formatTimestamp(time), time.toUtc().toIso8601String());
      }
    });
  });

  group('LocalDiary', () {
    const legacyDiary = '''
{"schema_version":1,
 "entries":[
  {"id":"diary:2026-11-24","day":"2026-11-24","text":"你把预算定下来了。","mood":"bright","generated_at":"2026-11-25T01:00:00.000Z","sources":["message:c1:1"]},
  {"id":"demo-2026-11-21","day":"2026-11-21","text":"示例日记","sources":[]},
  {"id":"diary:2026-11-20","day":"2026-11-20","text":"写完又被删掉的一天","sources":["message:c1:9"]}
 ],
 "deleted":["2026-11-23","2026-11-20"],
 "attempts":{"2026-11-22":{"count":3,"at":"2026-11-25T00:00:00.000Z"}},
 "state":"invalid_output"}''';

    test(
      'a legacy file migrates in place: ids, closed days, attempts, state',
      () async {
        final disk = _Counting(legacyDiary);
        final calls = <int>[];
        final sources = [
          _source('message:c1:1', '预算定了'),
          _source('d23', '前天', daysAgo: 2),
          _source('d22', '大前天', daysAgo: 3),
        ];
        final diary = _diary(
          disk,
          sources,
          calls: calls,
          reply: () => _reply('不该写'),
        );
        await diary.open();
        expect(diary.writtenEntries.map((e) => e.id), [
          'diary:2026-11-24',
          'demo-2026-11-21',
        ]);
        expect(diary.writtenEntries.first.mood, DiaryMood.bright);
        expect(diary.state, 'invalid_output');
        expect(_types(disk), ['import']);
        expect(_file(disk)['local'], {
          'diary': {
            'attempts': {
              '2026-11-22': {'count': 3, 'at': '2026-11-25T00:00:00.000Z'},
            },
            'state': 'invalid_output',
          },
        });
        // 11-24 is written, 11-23 closed, 11-22 out of attempts.
        await diary.check();
        expect(calls, isEmpty);
        // A legacy id is still found, and its text leaves the file.
        await diary.delete('demo-2026-11-21');
        expect(diary.writtenEntries.map((e) => e.id), ['diary:2026-11-24']);
        expect(disk.value, isNot(contains('示例日记')));
        _close(diary);
        final again = _diary(disk, sources);
        await again.open();
        expect(again.writtenEntries.map((e) => e.id), ['diary:2026-11-24']);
        final closed = (_replayed(disk)['diary'] as Map)['closed'] as Map;
        expect(
          closed.keys,
          unorderedEquals(['2026-11-20', '2026-11-21', '2026-11-23']),
        );
      },
    );

    test('a malformed legacy file is unreadable and untouched', () async {
      final raw = jsonEncode({'schema_version': 2, 'entries': []});
      final disk = _Counting(raw);
      final diary = _diary(disk, const []);
      await expectLater(
        diary.open(),
        throwsA(
          isA<StateError>().having((e) => e.message, 'm', 'diary_unreadable'),
        ),
      );
      expect(disk.value, raw);
      expect(disk.writes, 0);
    });

    test('deleting a written entry removes its text from the file', () async {
      final disk = _Counting();
      final diary = _diary(disk, [
        _source('a', '昨天'),
      ], reply: () => _reply('我记得这一天。'));
      await diary.open();
      await diary.check();
      expect(disk.value, contains('我记得这一天。'));
      await diary.delete('diary:2026-11-24');
      expect(disk.value, isNot(contains('我记得这一天。')));
      expect(_types(disk), ['diary.write', 'diary.delete']);
      final state = _replayed(disk)['diary'] as Map;
      expect(state['entries'], isEmpty);
      expect(state['closed'], {'2026-11-24': true});
    });

    test('a dropped entry leaves its day open for a later write', () async {
      final disk = _Counting();
      var now = _now;
      final sources = [_source('a', '昨天'), _source('b', '也是昨天')];
      final diary = _diary(
        disk,
        sources,
        reply: () => _reply('我记得。'),
        now: () => now,
      );
      await diary.open();
      await diary.check();
      sources.removeAt(0);
      await diary.reconcile();
      expect(diary.entries, isEmpty);
      var state = _replayed(disk)['diary'] as Map;
      expect(state['entries'], isEmpty);
      expect(state['closed'], isEmpty);
      now = now.add(const Duration(minutes: 6));
      await diary.check();
      expect(diary.state, 'written');
      expect(_types(disk), ['diary.write', 'diary.drop', 'diary.write']);
      state = _replayed(disk)['diary'] as Map;
      expect((state['entries'] as Map).keys, ['2026-11-24']);
      expect(((state['entries'] as Map)['2026-11-24'] as Map)['sources'], [
        'b',
      ]);
    });

    test(
      'attempts and state are the local record in the legacy shape',
      () async {
        final disk = _Counting();
        final diary = _diary(disk, [_source('a', '昨天')], reply: () => 'x');
        await diary.open();
        await diary.check();
        expect(diary.state, 'invalid_output');
        expect(_file(disk)['ops'], isEmpty);
        expect(_file(disk)['local'], {
          'diary': {
            'attempts': {
              '2026-11-24': {'count': 1, 'at': _now.toUtc().toIso8601String()},
            },
            'state': 'invalid_output',
          },
        });
      },
    );

    test('a day another writer took first ends as stale', () async {
      final disk = MemoryLifePersistence();
      final ledger = Ledger(disk, space: 'local');
      await ledger.open();
      addTearDown(ledger.close);
      final gate = Completer<String>();
      final diary = LocalDiary.onLedger(
        ledger,
        now: () => _now,
        material: () =>
            DiaryMaterial(ids: {'a'}, sources: () => [_source('a', '昨天')]),
        model: (_, _) => gate.future,
      );
      await diary.open();
      final run = diary.check();
      await pumpEventQueue();
      final other = await ledger.append(
        type: 'diary.write',
        by: 'model',
        body: {
          'day': '2026-11-24',
          'text': '先到的',
          'sources': ['a'],
          'generated_at': '2026-11-25T00:00:00.000Z',
        },
      );
      expect(other.accepted, isTrue);
      gate.complete(_reply('后到的'));
      await run;
      expect(diary.state, 'stale');
      expect(diary.writtenEntries, isEmpty);
      expect(
        ((ledger.diary['entries'] as Map)['2026-11-24'] as Map)['text'],
        '先到的',
      );
      diary.dispose();
      expect(ledger.available, isTrue);
    });

    test('two live diaries on one persistence share its writer', () async {
      final disk = MemoryLifePersistence();
      final sources = [_source('a', '昨天')];
      final first = _diary(disk, sources, reply: () => _reply('我记得。'));
      await first.open();
      await first.check();
      expect(first.writtenEntries, hasLength(1));
      final second = _diary(disk, sources);
      await second.open();
      expect(second.writtenEntries, hasLength(1));
      _close(first);
      // The second still writes after the first is gone.
      await second.delete('diary:2026-11-24');
      _close(second);
      final third = _diary(disk, sources);
      await third.open();
      expect(third.writtenEntries, isEmpty);
      expect((_replayed(disk)['diary'] as Map)['closed'], {'2026-11-24': true});
    });
  });
}
