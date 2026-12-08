import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/join_merge.dart';
import 'package:nova_mobile/ledger/primitives.dart';
import 'package:nova_mobile/ledger/replay.dart';

// 11-sync-spec §10: the join conflicts, the plan for the user's choices, and
// replaying the Space's ops plus the plan gives what the user chose.

const _at = '2026-12-01T00:00:00.000Z';

class _Device {
  _Device(this.name);
  final String name;
  final ops = <Json>[];

  Json add(String type, String by, Json body) {
    final n = ops.length + 1;
    final op = <String, dynamic>{
      'id': '$name:$n',
      'device': name,
      'n': n,
      'at': _at,
      'by': by,
      'type': type,
      'body': body,
    };
    ops.add(op);
    return op;
  }

  void put(String entry, String text) => add('entry.put', 'user', {
    'entry': entry,
    'kind': 'fact',
    'origin': 'stated',
    'content': {'text': text},
    'evidence': [
      {'ref': 'local:chat:c1:$entry', 'quote': text},
    ],
  });
  void forget(String entry) => add('entry.forget', 'user', {'entry': entry});
  void todo(String request, String title) => add('life.apply', 'user', {
    'request': request,
    'input': {'op': 'create', 'kind': 'todo', 'title': title},
  });
  void about(String text) => add('life.apply', 'user', {
    'request': 'about-$name',
    'input': {'op': 'profile', 'about': text},
  });
  void diary(String day, String text) => add('diary.write', 'model', {
    'day': day,
    'text': text,
    'sources': <dynamic>[],
    'generated_at': _at,
  });
  void deleteDay(String day) => add('diary.delete', 'user', {'day': day});
}

final _rowDiff = lifeId('rt-diff');
final _rowNew = lifeId('rt-new');

/// The Space read by the join (device A) and the joining device (B), one
/// item per §10.3 row.
(_Device, _Device) _scenario() {
  final a = _Device('A'), b = _Device('B');
  a
    ..about('space about')
    ..put('e-same', 'same')
    ..put('e-diff', 'space text')
    ..put('e-sdel', 'gone in space')
    ..forget('e-sdel')
    ..put('e-mdel', 'kept in space')
    ..todo('rt-same', 'same')
    ..todo('rt-diff', 'space title')
    ..diary('2026-11-01', 'space day')
    ..diary('2026-11-02', 'deleted in space')
    ..deleteDay('2026-11-02')
    ..diary('2026-11-03', 'space keeps')
    ..diary('2026-11-04', 'same text');
  b
    ..about('my about')
    ..put('e-same', 'same')
    ..put('e-diff', 'mine text')
    ..put('e-sdel', 'still mine')
    ..put('e-mdel', 'kept in space')
    ..forget('e-mdel')
    ..put('e-new', 'new')
    ..todo('rt-same', 'same')
    ..todo('rt-diff', 'mine title')
    ..todo('rt-new', 'new')
    ..diary('2026-11-01', 'my day')
    ..diary('2026-11-02', 'mine kept')
    ..diary('2026-11-03', 'deleted here')
    ..deleteDay('2026-11-03')
    ..diary('2026-11-04', 'same text')
    ..diary('2026-11-05', 'only mine')
    ..diary('2026-11-06', 'deleted only here')
    ..deleteDay('2026-11-06');
  return (a, b);
}

/// The Space's ops, then what the joiner writes for [plan] (11 §10.1).
Json _joined(_Device a, JoinPlan plan) {
  final b = _Device('B');
  if (plan.merge != null) b.add('merge', 'system', plan.merge!);
  for (final entry in plan.forget) {
    b.forget(entry);
  }
  for (final day in plan.days) {
    b.deleteDay(day);
  }
  return replay('s', [...a.ops, ...b.ops]);
}

Map<String, JoinSide> _all(List<JoinConflict> conflicts, JoinSide side) => {
  for (final c in conflicts)
    c.key: c.options.contains(side) ? side : JoinSide.space,
};

String Function() _forks() {
  var n = 0;
  return () => 'f${++n}';
}

Json _entry(Json state, String id) =>
    (state['entries'] as Map)[id] as Map<String, dynamic>;
Json? _row(Json state, String id) {
  for (final row in ((state['life'] as Map)['todos'] as List).cast<Map>()) {
    if (row['id'] == id) return row.cast<String, dynamic>();
  }
  return null;
}

Json _days(Json state) => (state['diary'] as Map)['entries'] as Json;
Json _closed(Json state) => (state['diary'] as Map)['closed'] as Json;
Json _profile(Json state) => (state['life'] as Map)['profile'] as Json;

void main() {
  late _Device a, b;
  late Json space, mine;
  setUp(() {
    (a, b) = _scenario();
    space = replay('s', a.ops);
    mine = replay('m', b.ops);
  });

  test('every §10.3 difference is a conflict, identical items are not', () {
    final conflicts = joinConflicts(space, mine);
    expect(conflicts.map((c) => c.key), [
      'about',
      'diary:2026-11-01',
      'diary:2026-11-02',
      'diary:2026-11-03',
      'todos:$_rowDiff',
      'memory:e-diff',
      'memory:e-sdel',
      'memory:e-mdel',
    ]);
    final byKey = {for (final c in conflicts) c.key: c};
    const both = [JoinSide.space, JoinSide.mine, JoinSide.both];
    const pick = [JoinSide.space, JoinSide.mine];
    expect(byKey['about']!.space, 'space about');
    expect(byKey['about']!.mine, 'my about');
    expect(byKey['about']!.options, both);
    // Both entries, the Space closed it, this device closed it.
    expect(byKey['diary:2026-11-01']!.options, both);
    expect((byKey['diary:2026-11-01']!.mine as Map)['text'], 'my day');
    expect((byKey['diary:2026-11-01']!.mine as Map).containsKey('op'), false);
    expect(byKey['diary:2026-11-02']!.space, isNull);
    expect(byKey['diary:2026-11-02']!.options, pick);
    expect(byKey['diary:2026-11-03']!.mine, isNull);
    expect(byKey['diary:2026-11-03']!.options, pick);
    expect(byKey['todos:$_rowDiff']!.options, both);
    expect((byKey['todos:$_rowDiff']!.space as Map)['title'], 'space title');
    // Memory: differs, deleted in the Space, deleted here.
    expect(byKey['memory:e-diff']!.options, both);
    expect(byKey['memory:e-sdel']!.space, isNull);
    expect(byKey['memory:e-sdel']!.options, pick);
    expect(byKey['memory:e-mdel']!.mine, isNull);
    expect(byKey['memory:e-mdel']!.options, pick);
    expect(byKey['memory:e-mdel']!.kind, 'memory');
    expect(byKey['memory:e-mdel']!.id, 'e-mdel');
  });

  test('the same state on both sides has no conflicts', () {
    expect(joinConflicts(mine, mine), isEmpty);
    expect(joinConflicts(space, space), isEmpty);
  });

  test('a missing or unoffered choice is refused', () {
    final choices = _all(joinConflicts(space, mine), JoinSide.mine);
    expect(
      () => joinPlan(space, mine, {...choices}..remove('memory:e-diff')),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'join_choice_missing:memory:e-diff',
        ),
      ),
    );
    expect(
      () => joinPlan(space, mine, {...choices, 'memory:e-sdel': JoinSide.both}),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'join_choice_missing:memory:e-sdel',
        ),
      ),
    );
  });

  test('keep the Space\'s: only what the Space lacks is brought', () {
    final plan = joinPlan(
      space,
      mine,
      _all(joinConflicts(space, mine), JoinSide.space),
      fork: _forks(),
    );
    final merge = plan.merge!;
    expect(merge.containsKey('replace'), false);
    expect((merge['memory'] as List).map((e) => (e as Map)['id']), ['e-new']);
    expect(
      ((merge['life'] as Map)['todos'] as List).map((e) => (e as Map)['id']),
      [_rowNew],
    );
    expect((merge['life'] as Map).containsKey('about'), false);
    expect(
      ((merge['diary'] as Map)['entries'] as List).map(
        (e) => (e as Map)['day'],
      ),
      ['2026-11-05'],
    );
    expect((merge['diary'] as Map)['closed'], {'2026-11-06': true});
    expect(plan.forget, isEmpty);
    expect(plan.days, isEmpty);

    final state = _joined(a, plan);
    expect(_entry(state, 'e-diff')['content'], {'text': 'space text'});
    expect(_entry(state, 'e-sdel')['deleted'], 'user');
    expect(_entry(state, 'e-mdel')['deleted'], isNull);
    expect(_entry(state, 'e-new')['content'], {'text': 'new'});
    expect(_row(state, _rowDiff)!['title'], 'space title');
    expect(_row(state, _rowNew)!['title'], 'new');
    expect(_profile(state), {'about': 'space about', 'version': 1});
    expect(_days(state)['2026-11-01']['text'], 'space day');
    expect(_days(state).containsKey('2026-11-02'), false);
    expect(_days(state)['2026-11-03']['text'], 'space keeps');
    expect(_days(state)['2026-11-05']['text'], 'only mine');
    expect(_closed(state).keys.toSet(), {'2026-11-02', '2026-11-06'});
  });

  test('keep mine: replacements carry their bases, deletions follow', () {
    final plan = joinPlan(
      space,
      mine,
      _all(joinConflicts(space, mine), JoinSide.mine),
      fork: _forks(),
    );
    final merge = plan.merge!;
    final spaceEntries = space['entries'] as Map;
    expect(merge['replace'], {
      'memory': {
        'e-diff': (spaceEntries['e-diff'] as Map)['op'],
        'e-sdel': (spaceEntries['e-sdel'] as Map)['op'],
      },
      'todos': {_rowDiff: 1},
      'about': 1,
      'diary': {
        '2026-11-01': (_days(space)['2026-11-01'] as Map)['op'],
        '2026-11-02': 'closed',
      },
    });
    expect((merge['memory'] as List).map((e) => (e as Map)['id']), [
      'e-diff',
      'e-sdel',
      'e-new',
    ]);
    expect(plan.forget, ['e-mdel']);
    expect(plan.days, ['2026-11-03']);

    final state = _joined(a, plan);
    expect(_entry(state, 'e-diff')['content'], {'text': 'mine text'});
    expect(_entry(state, 'e-sdel')['deleted'], isNull);
    expect(_entry(state, 'e-sdel')['content'], {'text': 'still mine'});
    expect(_entry(state, 'e-mdel')['deleted'], 'user');
    expect(_row(state, _rowDiff)!['title'], 'mine title');
    expect(_row(state, _rowDiff)!['version'], 2);
    expect(_profile(state), {'about': 'my about', 'version': 2});
    expect(_days(state)['2026-11-01']['text'], 'my day');
    expect(_days(state)['2026-11-02']['text'], 'mine kept');
    expect(_days(state).containsKey('2026-11-03'), false);
    expect(_closed(state).keys.toSet(), {'2026-11-03', '2026-11-06'});
    expect(
      (state['entries'] as Map).keys.where((k) => (k as String).contains('~')),
      isEmpty,
    );
  });

  test('keep both: fresh ids for memory and rows, about and diary joined', () {
    final plan = joinPlan(
      space,
      mine,
      _all(joinConflicts(space, mine), JoinSide.both),
      fork: _forks(),
    );
    final merge = plan.merge!;
    expect(merge.containsKey('replace'), false);
    expect((merge['memory'] as List).map((e) => (e as Map)['id']), [
      'e-diff~f1',
      'e-new',
    ]);
    expect(
      ((merge['life'] as Map)['todos'] as List).map((e) => (e as Map)['id']),
      ['$_rowDiff~f2', _rowNew],
    );

    final state = _joined(a, plan);
    expect(_entry(state, 'e-diff')['content'], {'text': 'space text'});
    expect(_entry(state, 'e-diff~f1')['content'], {'text': 'mine text'});
    expect(_row(state, _rowDiff)!['title'], 'space title');
    expect(_row(state, '$_rowDiff~f2')!['title'], 'mine title');
    expect(_profile(state), {'about': 'space about\n\nmy about', 'version': 2});
    expect(_days(state)['2026-11-01']['text'], 'space day\n\nmy day');
  });

  test('the default fork id is the original id plus 8 base64url chars', () {
    final conflicts = joinConflicts(space, mine);
    final plan = joinPlan(space, mine, _all(conflicts, JoinSide.both));
    final id = ((plan.merge!['memory'] as List).first as Map)['id'] as String;
    expect(id, matches(RegExp(r'^e-diff~[A-Za-z0-9_-]{8}$')));
  });

  test('hasJoinContent: anything of this device\'s own', () {
    expect(hasJoinContent(emptyState('m')), false);
    expect(hasJoinContent(mine), true);
    final only = _Device('C')
      ..put('x', 'x')
      ..forget('x');
    expect(hasJoinContent(replay('m', only.ops)), true);
    final model = _Device('D')..diary('2026-11-01', 'model diary');
    expect(hasJoinContent(replay('m', model.ops)), true);
  });

  test('the plan survives JSON and the plan file', () async {
    final plan = joinPlan(
      space,
      mine,
      _all(joinConflicts(space, mine), JoinSide.mine),
      fork: _forks(),
    );
    final again = JoinPlan.fromJson(
      jsonDecode(jsonEncode(plan.toJson())) as Json,
    );
    expect(equalJson(again.toJson(), plan.toJson()), true);
    expect(const JoinPlan(merge: null, forget: [], days: []).isEmpty, true);
    expect(plan.isEmpty, false);

    final dir = Directory.systemTemp.createTempSync('join-plan-');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(loadJoinPlan(dir), isNull);
    await saveJoinPlan(dir, plan, {'space': 's'});
    final loaded = loadJoinPlan(dir)!;
    expect(equalJson(loaded.plan.toJson(), plan.toJson()), true);
    expect(loaded.peeked, {'space': 's'});
    await clearJoinPlan(dir);
    expect(loadJoinPlan(dir), isNull);
    expect(dir.listSync(), isEmpty);
  });

  test(
    '§10.3: a memory whose source this device forgot is neither asked about nor brought; a retired Space copy is replaced unasked',
    () {
      final a = _Device('A')..put('e-shared', 'space side');
      final space = replay('s', a.ops);
      final entries = space['entries'] as Json;
      entries['e-retired'] = {
        ...(entries['e-shared'] as Json),
        'id': 'e-retired',
        'written_by': 'model',
        'deleted': 'system',
        'content': <String, dynamic>{},
        'op': 'A:9',
      };
      final b = _Device('B')
        ..put('e-retired', 'mine now')
        ..put('e-shared', 'my side')
        ..put('e-src', 'kept');
      final mine = replay('m', b.ops);
      final hash = 'f' * 64;
      ((mine['entries'] as Json)['e-shared'] as Json)['hashes'] = [hash];
      (mine['forgotten'] as Json)[hash] = true;
      expect(joinConflicts(space, mine), isEmpty);
      final plan = joinPlan(space, mine, const {});
      expect(
        [
          for (final e in (plan.merge!['memory'] as List).cast<Json>())
            e['id'] as String,
        ]..sort(),
        ['e-retired', 'e-src'],
      );
      expect(plan.merge!['replace'], {
        'memory': {'e-retired': 'A:9'},
      });
      final state = _joined(a, plan);
      expect(
        (((state['entries'] as Json)['e-shared'] as Json)['content']
            as Json)['text'],
        'space side',
      );
    },
  );
}
