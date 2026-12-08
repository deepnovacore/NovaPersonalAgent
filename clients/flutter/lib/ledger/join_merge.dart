import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'primitives.dart';
import 'replay.dart';
import 'sync.dart' show payloadTooLarge;

// 11-sync-spec §10: what a joining device brings into the Space it joins. No
// side wins by default: every difference becomes a conflict the user decides,
// and the decisions go into the `merge` body. Mirrors
// runtime/src/ledger-v2/join-merge.ts.

enum JoinSide { space, mine, both }

/// One difference (§10.3). [space] / [mine] are the two items; null where
/// that side deleted it.
class JoinConflict {
  const JoinConflict({
    required this.key,
    required this.kind,
    required this.id,
    required this.space,
    required this.mine,
    required this.options,
  });

  final String key;

  /// about | diary | todos | ideas | goals | memory
  final String kind;
  final String id;
  final Object? space;
  final Object? mine;
  final List<JoinSide> options;
}

/// What the joining device writes once it has read the Space: the `merge`
/// body, then the deletions the user chose.
class JoinPlan {
  const JoinPlan({
    required this.merge,
    required this.forget,
    required this.days,
  });

  final Json? merge;
  final List<String> forget;
  final List<String> days;

  bool get isEmpty => merge == null && forget.isEmpty && days.isEmpty;

  Json toJson() => {'merge': merge, 'forget': forget, 'days': days};

  static JoinPlan fromJson(Json json) => JoinPlan(
    merge: json['merge'] == null
        ? null
        : Map<String, dynamic>.from(json['merge'] as Map),
    forget: [...((json['forget'] as List?) ?? const []).cast<String>()],
    days: [...((json['days'] as List?) ?? const []).cast<String>()],
  );
}

const _rows = ['todos', 'ideas', 'goals'];
const _both = [JoinSide.space, JoinSide.mine, JoinSide.both];
const _pick = [JoinSide.space, JoinSide.mine];

T _clone<T>(T value) => jsonDecode(jsonEncode(value)) as T;

Json _strip(Object? value) =>
    _clone(Map<String, dynamic>.from(value as Map))..remove('op');

Json _map(Object? value) => (value as Map).cast<String, dynamic>();

/// §10.3: two memories that say the same thing.
bool _sameMemory(Json a, Json b) =>
    a['deleted'] == null &&
    a['kind'] == b['kind'] &&
    a['origin'] == b['origin'] &&
    equalJson(a['content'], b['content']) &&
    equalJson(a['valid_until'], b['valid_until']);

Iterable<Json> _entries(Json state) => _map(state['entries']).values.map(_map);

/// The user's own memories this device brings (D18): the model's are
/// rebuilt by the owner.
Iterable<Json> _ownMemories(Json state) => _entries(
  state,
).where((e) => e['written_by'] == 'user' && e['deleted'] == null);

/// §10.3: a brought memory whose source is in the forgotten list after the
/// merge (this device's or the Space's) is treated as forgotten: replay skips
/// it, so it is neither asked about nor brought.
bool _forgottenIn(Json entry, Json space, Json mine) {
  final a = _map(space['forgotten']), b = _map(mine['forgotten']);
  return (entry['hashes'] as List).any(
    (hash) => a.containsKey(hash) || b.containsKey(hash),
  );
}

Json _profile(Json state) => _map(_map(state['life'])['profile']);
List<Json> _lifeRows(Json state, String kind) =>
    (_map(state['life'])[kind] as List).cast<Map>().map(_map).toList();
Json _diaryEntries(Json state) => _map(_map(state['diary'])['entries']);
Json _diaryClosed(Json state) => _map(_map(state['diary'])['closed']);

Json? _findRow(List<Json> rows, Object? id) {
  for (final row in rows) {
    if (row['id'] == id) return row;
  }
  return null;
}

/// §10.3: every difference between the Space read ([space]) and this device
/// ([mine]), in a stable order.
List<JoinConflict> joinConflicts(Json space, Json mine) {
  final out = <JoinConflict>[];
  final about = _profile(mine), spaceAbout = _profile(space);
  if ((about['version'] as num) > 0 &&
      (spaceAbout['version'] as num) > 0 &&
      about['about'] != spaceAbout['about']) {
    out.add(
      JoinConflict(
        key: 'about',
        kind: 'about',
        id: 'about',
        space: spaceAbout['about'],
        mine: about['about'],
        options: _both,
      ),
    );
  }
  final mineEntries = _diaryEntries(mine), mineClosed = _diaryClosed(mine);
  final spaceEntries = _diaryEntries(space), spaceClosed = _diaryClosed(space);
  final days = {...mineEntries.keys, ...mineClosed.keys}.toList()..sort();
  for (final day in days) {
    final own = mineEntries.containsKey(day) ? _map(mineEntries[day]) : null;
    final theirs = spaceEntries.containsKey(day)
        ? _map(spaceEntries[day])
        : null;
    final key = 'diary:$day';
    if (own != null && theirs != null && own['text'] != theirs['text']) {
      out.add(
        JoinConflict(
          key: key,
          kind: 'diary',
          id: day,
          space: _strip(theirs),
          mine: _strip(own),
          options: _both,
        ),
      );
    } else if (own != null && theirs == null && spaceClosed.containsKey(day)) {
      out.add(
        JoinConflict(
          key: key,
          kind: 'diary',
          id: day,
          space: null,
          mine: _strip(own),
          options: _pick,
        ),
      );
    } else if (own == null && theirs != null) {
      out.add(
        JoinConflict(
          key: key,
          kind: 'diary',
          id: day,
          space: _strip(theirs),
          mine: null,
          options: _pick,
        ),
      );
    }
  }
  for (final kind in _rows) {
    final spaceRows = _lifeRows(space, kind);
    for (final row in _lifeRows(mine, kind)) {
      final theirs = _findRow(spaceRows, row['id']);
      if (theirs != null && !equalJson(theirs, row)) {
        final id = row['id'] as String;
        out.add(
          JoinConflict(
            key: '$kind:$id',
            kind: kind,
            id: id,
            space: _clone(theirs),
            mine: _clone(row),
            options: _both,
          ),
        );
      }
    }
  }
  final spaceMemories = _map(space['entries']);
  for (final entry in _entries(mine)) {
    if (entry['written_by'] != 'user' || entry['deleted'] == 'system') continue;
    final id = entry['id'] as String;
    final theirs = spaceMemories.containsKey(id)
        ? _map(spaceMemories[id])
        : null;
    // Only on one side as far as the user is concerned: a retired Space copy
    // is replaced without asking.
    if (theirs == null || theirs['deleted'] == 'system') continue;
    if (entry['deleted'] == null && _forgottenIn(entry, space, mine)) continue;
    final key = 'memory:$id';
    if (entry['deleted'] == null && theirs['deleted'] == 'user') {
      out.add(
        JoinConflict(
          key: key,
          kind: 'memory',
          id: id,
          space: null,
          mine: _strip(entry),
          options: _pick,
        ),
      );
    } else if (entry['deleted'] == null && !_sameMemory(theirs, entry)) {
      out.add(
        JoinConflict(
          key: key,
          kind: 'memory',
          id: id,
          space: _strip(theirs),
          mine: _strip(entry),
          options: _both,
        ),
      );
    } else if (entry['deleted'] == 'user' && theirs['deleted'] == null) {
      out.add(
        JoinConflict(
          key: key,
          kind: 'memory',
          id: id,
          space: _strip(theirs),
          mine: null,
          options: _pick,
        ),
      );
    }
  }
  return out;
}

final _random = Random.secure();

String _suffix() => base64Url
    .encode(List<int>.generate(6, (_) => _random.nextInt(256)))
    .replaceAll('=', '');

/// §10.2: the body and deletions for the user's [choices] (conflict key →
/// side). Every conflict must have a choice among its options; identical
/// items are left out.
JoinPlan joinPlan(
  Json space,
  Json mine,
  Map<String, JoinSide> choices, {
  String Function()? fork,
}) {
  final newId = fork ?? _suffix;
  final conflicts = {for (final c in joinConflicts(space, mine)) c.key: c};
  for (final MapEntry(:key, value: conflict) in conflicts.entries) {
    final picked = choices[key];
    if (picked == null || !conflict.options.contains(picked)) {
      throw StateError('join_choice_missing:$key');
    }
  }
  JoinSide? choice(String key) =>
      conflicts.containsKey(key) ? choices[key] : null;
  final replace = <String, dynamic>{};
  void replaced(String kind, String id, Object? base) {
    final map = (replace[kind] ??= <String, dynamic>{}) as Json;
    map[id] = base;
  }

  final forget = <String>[], deleteDays = <String>[];
  final memory = <Json>[];
  final spaceMemories = _map(space['entries']);
  for (final entry in _ownMemories(mine)) {
    final id = entry['id'] as String;
    if (_forgottenIn(entry, space, mine)) continue;
    final theirs = spaceMemories.containsKey(id)
        ? _map(spaceMemories[id])
        : null;
    final picked = choice('memory:$id');
    if (theirs == null) {
      memory.add(_strip(entry));
    } else if (theirs['deleted'] == 'system' || picked == JoinSide.mine) {
      memory.add(_strip(entry));
      replaced('memory', id, theirs['op'] as String);
    } else if (picked == JoinSide.both) {
      memory.add({..._strip(entry), 'id': '$id~${newId()}'});
    }
  }
  for (final entry in _entries(mine)) {
    if (entry['deleted'] == 'user' &&
        choice('memory:${entry['id']}') == JoinSide.mine) {
      forget.add(entry['id'] as String);
    }
  }
  final life = <String, dynamic>{};
  for (final kind in _rows) {
    final rows = <Json>[];
    final spaceRows = _lifeRows(space, kind);
    for (final row in _lifeRows(mine, kind)) {
      final id = row['id'] as String;
      final theirs = _findRow(spaceRows, id);
      final picked = choice('$kind:$id');
      if (theirs == null) {
        rows.add(_clone(row));
      } else if (picked == JoinSide.mine) {
        rows.add(_clone(row));
        replaced(kind, id, theirs['version']);
      } else if (picked == JoinSide.both) {
        rows.add({..._clone(row), 'id': '$id~${newId()}'});
      }
    }
    if (rows.isNotEmpty) life[kind] = rows;
  }
  final about = _profile(mine), spaceAbout = _profile(space);
  if ((about['version'] as num) > 0 && about['about'] != spaceAbout['about']) {
    final picked = choice('about');
    if (picked != JoinSide.space) {
      life['about'] = {'about': about['about'], 'version': about['version']};
    }
    if (picked == JoinSide.mine) replace['about'] = spaceAbout['version'];
  }
  final entries = <Json>[];
  final spaceEntries = _diaryEntries(space);
  final mineEntries = _diaryEntries(mine);
  for (final own in mineEntries.values.map(_map)) {
    final day = own['day'] as String;
    final theirs = spaceEntries.containsKey(day)
        ? _map(spaceEntries[day])
        : null;
    if (theirs != null && theirs['text'] == own['text']) continue;
    final picked = choice('diary:$day');
    if (picked == JoinSide.space) continue;
    entries.add(_strip(own));
    if (picked == JoinSide.mine) {
      replaced(
        'diary',
        day,
        theirs == null ? 'closed' : theirs['op'] as String,
      );
    }
  }
  final closed = <String, dynamic>{};
  for (final day in _diaryClosed(mine).keys) {
    if (mineEntries.containsKey(day)) continue;
    if (!spaceEntries.containsKey(day)) {
      closed[day] = true;
    } else if (choice('diary:$day') == JoinSide.mine) {
      deleteDays.add(day);
    }
  }
  final body = <String, dynamic>{};
  if (memory.isNotEmpty) body['memory'] = memory;
  final forgotten = [..._map(mine['forgotten']).keys];
  if (forgotten.isNotEmpty) body['forgotten'] = forgotten;
  if (life.isNotEmpty) body['life'] = life;
  if (entries.isNotEmpty || closed.isNotEmpty) {
    body['diary'] = {
      if (entries.isNotEmpty) 'entries': entries,
      if (closed.isNotEmpty) 'closed': closed,
    };
  }
  if (body.isNotEmpty && replace.isNotEmpty) body['replace'] = replace;
  return JoinPlan(
    merge: body.isEmpty ? null : body,
    forget: forget,
    days: deleteDays,
  );
}

/// 11 §1: whether the `merge` op this device would write for [merge] is over
/// what one op may carry: the ledger refuses it at write time, so a plan with
/// it is refused before it is saved. Counted with the widest envelope.
bool mergeTooLarge(String device, Json merge, {int? capacity}) {
  const n = 9007199254740991;
  final op = {
    'id': '$device:$n',
    'device': device,
    'n': n,
    'at': '0000-00-00T00:00:00.000Z',
    'by': 'system',
    'type': 'merge',
    'body': merge,
  };
  return capacity == null
      ? payloadTooLarge(op)
      : payloadTooLarge(op, capacity: capacity);
}

/// Whether this device has anything of its own a join would merge (no Space
/// read needed to tell).
bool hasJoinContent(Json mine) =>
    joinPlan(emptyState(''), mine, const {}).merge != null ||
    _entries(mine).any((e) => e['deleted'] == 'user');

// ---- the decided join, kept in the Space directory until the ledger joins
// (11 §10.1) ----

const joinPlanFile = 'join-plan.json';

File _planFile(Directory dir) => File('${dir.path}/$joinPlanFile');

/// Saves the decided join under a new id, which is returned: the ledger
/// keeps it as `join_plan_done` once it has taken this plan.
Future<String> saveJoinPlan(Directory dir, JoinPlan plan, Json? peeked) async {
  await dir.create(recursive: true);
  final random = Random.secure();
  final id = base64Url
      .encode([for (var i = 0; i < 12; i++) random.nextInt(256)])
      .replaceAll('=', '');
  final target = _planFile(dir);
  final temporary = File(
    '${target.path}.${DateTime.now().microsecondsSinceEpoch}',
  );
  await temporary.writeAsString(
    jsonEncode({'id': id, 'plan': plan.toJson(), 'peeked': peeked}),
    flush: true,
  );
  await temporary.rename(target.path);
  return id;
}

/// The decided join as saved; a plan saved without an id (an older build)
/// gets one no ledger has taken.
({String id, JoinPlan plan, Json? peeked})? loadJoinPlan(Directory dir) {
  try {
    final data = _map(jsonDecode(_planFile(dir).readAsStringSync()));
    final peeked = data['peeked'];
    final id = data['id'];
    return (
      id: id is String ? id : '',
      plan: JoinPlan.fromJson(_map(data['plan'])),
      peeked: peeked == null ? null : _map(peeked),
    );
  } catch (_) {
    return null;
  }
}

Future<void> clearJoinPlan(Directory dir) async {
  final file = _planFile(dir);
  if (file.existsSync()) await file.delete();
}
