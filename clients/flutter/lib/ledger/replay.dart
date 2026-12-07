import 'ledger_life.dart';
import 'primitives.dart';

// §3-§6 of 09-ledger-spec.md. Mirrors runtime/src/ledger-v2/replay.ts.
// replay() is pure and never throws; LedgerReplayer is its incremental form.

typedef Json = Map<String, dynamic>;

Json emptyState(String space) => {
  'space': space,
  'entries': <String, dynamic>{},
  'forgotten': <String, dynamic>{},
  'receipts': <String, dynamic>{},
  'life': <String, dynamic>{
    'todos': <dynamic>[],
    'ideas': <dynamic>[],
    'goals': <dynamic>[],
    'profile': <String, dynamic>{'about': '', 'version': 0},
  },
  'life_receipts': <String, dynamic>{},
  'diary': <String, dynamic>{
    'entries': <String, dynamic>{},
    'closed': <String, dynamic>{},
  },
  'dropped': 0,
};

// ---- JSON value domain (§2) ----

class _Invalid implements Exception {}

/// §2: at most 32 levels; the envelope is level 1.
const maxDepth = 32;

/// §2: no unpaired UTF-16 surrogate.
bool isWellFormed(String s) {
  for (var i = 0; i < s.length; i += 1) {
    final unit = s.codeUnitAt(i);
    if (unit >= 0xd800 && unit <= 0xdbff) {
      final next = i + 1 < s.length ? s.codeUnitAt(i + 1) : 0;
      if (next < 0xdc00 || next > 0xdfff) return false;
      i += 1;
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      return false;
    }
  }
  return true;
}

/// §2 value domain, as a fresh deep copy: every number an int with
/// |n| <= 2^53-1 (an integral double becomes that int), well-formed strings
/// (keys too), maps and lists at most [maxDepth] levels deep, where [depth] is
/// the level of [value] itself. The depth check precedes any recursion, so a
/// cycle or a very deep value is refused cheaply. Throws [_Invalid] otherwise.
Object? _normalize(Object? value, int depth) {
  if (value == null || value is bool) return value;
  if (value is String) {
    if (!isWellFormed(value)) throw _Invalid();
    return value;
  }
  if (value is int) {
    if (!isSafeInt(value)) throw _Invalid();
    return value;
  }
  if (value is double) {
    if (!value.isFinite ||
        value != value.truncateToDouble() ||
        value.abs() > maxSafe) {
      throw _Invalid();
    }
    return value.toInt();
  }
  if ((value is! Map && value is! List) || depth > maxDepth) throw _Invalid();
  if (value is Map) {
    final map = <String, dynamic>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String || !isWellFormed(key)) throw _Invalid();
      map[key] = _normalize(entry.value, depth + 1);
    }
    return map;
  }
  return <dynamic>[
    for (final item in value as List) _normalize(item, depth + 1),
  ];
}

bool _isObject(Object? value) => value is Map<String, dynamic>;

bool _keysWithin(
  Json value,
  List<String> required, [
  List<String> optional = const [],
]) =>
    required.every(value.containsKey) &&
    value.keys.every((key) => required.contains(key) || optional.contains(key));

bool _nonEmpty(Object? value) => value is String && value.isNotEmpty;
final _hash = RegExp(r'^[0-9a-f]{64}$');
bool _isHash(Object? value) => value is String && _hash.hasMatch(value);
const _by = ['user', 'model', 'system'];
final _device = RegExp(r'^[A-Za-z0-9_-]{1,200}$');

// ---- §3 envelope ----

Json? _envelope(Object? raw) {
  if (raw is! Map) return null;
  final Json op;
  try {
    op = _normalize(raw, 1) as Json;
  } on _Invalid {
    return null;
  }
  if (!_keysWithin(op, ['id', 'device', 'n', 'at', 'by', 'type', 'body'])) {
    return null;
  }
  final device = op['device'], n = op['n'], by = op['by'];
  if (device is! String || !_device.hasMatch(device)) return null;
  if (n is! int || n < 1) return null;
  if (op['id'] != '$device:$n' ||
      !isTimestamp(op['at']) ||
      by is! String ||
      !_by.contains(by) ||
      op['type'] is! String) {
    return null;
  }
  return op;
}

// ---- body shapes ----

bool _isEvidence(Object? value, bool fromCommit) {
  if (!_isObject(value) ||
      !_keysWithin(value as Json, [], ['ref', 'quote', 'hash'])) {
    return false;
  }
  if (value.containsKey('ref') && !_nonEmpty(value['ref'])) return false;
  if (value.containsKey('quote') && value['quote'] is! String) return false;
  if (value.containsKey('hash') && !_isHash(value['hash'])) return false;
  // §5.4: commit evidence names a source and never carries its own hash.
  if (fromCommit) return value.containsKey('ref') && !value.containsKey('hash');
  // §4: at least one of ref/hash; a quote alone would not survive §6 redaction.
  return value.containsKey('ref') || value.containsKey('hash');
}

bool _isPutBody(Object? value, bool fromCommit) {
  if (!_isObject(value)) return false;
  final v = value as Json;
  if (!_keysWithin(
    v,
    ['entry', 'kind', 'origin', 'content', 'evidence'],
    ['valid_until', 'base'],
  )) {
    return false;
  }
  if (!_nonEmpty(v['entry']) || !isKind(v['kind'])) return false;
  if (v['origin'] != 'stated' && v['origin'] != 'inferred') return false;
  final evidence = v['evidence'];
  if (!_isObject(v['content']) || evidence is! List) return false;
  if (!evidence.every((item) => _isEvidence(item, fromCommit))) return false;
  if (fromCommit && evidence.isEmpty) return false;
  if (v.containsKey('valid_until') &&
      v['valid_until'] != null &&
      !isTimestamp(v['valid_until'])) {
    return false;
  }
  return !v.containsKey('base') || _nonEmpty(v['base']);
}

bool _isCommitBody(Object? value) {
  if (!_isObject(value) || !_keysWithin(value as Json, ['sources', 'puts'])) {
    return false;
  }
  final sources = value['sources'], puts = value['puts'];
  if (sources is! List || sources.isEmpty || puts is! List) return false;
  final refs = <String>{};
  for (final source in sources) {
    if (!_isObject(source)) return false;
    final s = source as Json;
    if (!_keysWithin(s, ['ref', 'hash']) ||
        !_nonEmpty(s['ref']) ||
        !_isHash(s['hash'])) {
      return false;
    }
    if (!refs.add(s['ref'] as String)) return false;
  }
  final entries = <String>{};
  for (final item in puts) {
    if (!_isPutBody(item, true)) return false;
    final put = item as Json;
    if (!entries.add(put['entry'] as String)) return false;
    if (!(put['evidence'] as List).every(
      (e) => refs.contains((e as Json)['ref']),
    )) {
      return false;
    }
  }
  return true;
}

bool _isMemoryEntry(Object? value) {
  if (!_isObject(value)) return false;
  final v = value as Json;
  const fields = [
    'id',
    'kind',
    'origin',
    'written_by',
    'deleted',
    'content',
    'evidence',
    'hashes',
    'valid_until',
    'created_at',
    'updated_at',
  ];
  if (!_keysWithin(v, fields, ['op'])) return false;
  if (!_nonEmpty(v['id']) || !isKind(v['kind'])) return false;
  if (v['origin'] != 'stated' && v['origin'] != 'inferred') return false;
  if (v['written_by'] != 'user' && v['written_by'] != 'model') return false;
  if (v['deleted'] != null &&
      v['deleted'] != 'user' &&
      v['deleted'] != 'system') {
    return false;
  }
  final content = v['content'], evidence = v['evidence'], hashes = v['hashes'];
  if (!_isObject(content) ||
      evidence is! List ||
      !evidence.every((item) => _isEvidence(item, false))) {
    return false;
  }
  if (hashes is! List || !hashes.every(_isHash)) return false;
  // Strictly increasing; hashes are lowercase hex, so plain string order is
  // code point order.
  for (var i = 1; i < hashes.length; i += 1) {
    if ((hashes[i - 1] as String).compareTo(hashes[i] as String) >= 0) {
      return false;
    }
  }
  // §5.7: every evidence hash must already be among the entry's hashes.
  if (!evidence.every(
    (item) =>
        !_isObject(item) ||
        !(item as Json).containsKey('hash') ||
        hashes.contains(item['hash']),
  )) {
    return false;
  }
  if (v['valid_until'] != null && !isTimestamp(v['valid_until'])) return false;
  if (!isTimestamp(v['created_at']) || !isTimestamp(v['updated_at'])) {
    return false;
  }
  if (v.containsKey('op') && !_nonEmpty(v['op'])) return false;
  // A forgotten entry must already hold no text, or §6 redaction would change the replay.
  if (v['deleted'] == 'user' &&
      ((content as Json).isNotEmpty || evidence.isNotEmpty)) {
    return false;
  }
  return true;
}

bool _isDiaryFields(Json value) {
  if (!isDay(value['day']) || value['text'] is! String) return false;
  if (value.containsKey('mood') && value['mood'] is! String) return false;
  final sources = value['sources'];
  return sources is List && sources.every(_nonEmpty);
}

bool _isDiaryEntry(Object? value) {
  if (!_isObject(value) ||
      !_keysWithin(
        value as Json,
        ['id', 'day', 'text', 'sources'],
        ['mood', 'generated_at', 'op'],
      )) {
    return false;
  }
  if (!_nonEmpty(value['id']) || !_isDiaryFields(value)) return false;
  if (value.containsKey('generated_at') &&
      !isTimestamp(value['generated_at'])) {
    return false;
  }
  return !value.containsKey('op') || _nonEmpty(value['op']);
}

bool _isLifeRows(Object? value) =>
    value is List &&
    value.every((row) {
      if (!_isObject(row)) return false;
      final version = (row as Json)['version'];
      return _nonEmpty(row['id']) && version is int && version >= 1;
    });

bool _isLifeImport(Object? value) {
  if (!_isObject(value) || !_keysWithin(value as Json, ['state', 'receipts'])) {
    return false;
  }
  final state = value['state'], receipts = value['receipts'];
  if (!_isObject(state) ||
      !_keysWithin(state as Json, ['todos', 'ideas', 'goals', 'profile'])) {
    return false;
  }
  if (!_isLifeRows(state['todos']) ||
      !_isLifeRows(state['ideas']) ||
      !_isLifeRows(state['goals'])) {
    return false;
  }
  final profile = state['profile'];
  if (!_isObject(profile) ||
      !_keysWithin(profile as Json, ['about', 'version'])) {
    return false;
  }
  final version = profile['version'];
  if (profile['about'] is! String || version is! int || version < 0) {
    return false;
  }
  return _isObject(receipts) &&
      (receipts as Json).values.every(
        (receipt) =>
            _isObject(receipt) &&
            _keysWithin(receipt as Json, ['hash', 'result']) &&
            _isHash(receipt['hash']) &&
            _isObject(receipt['result']),
      );
}

bool _isImportBody(Object? value) {
  if (!_isObject(value) ||
      !_keysWithin(value as Json, [], ['memory', 'life', 'diary']) ||
      value.isEmpty) {
    return false;
  }
  if (value.containsKey('memory')) {
    final memory = value['memory'];
    if (!(memory is List && memory.every(_isMemoryEntry))) return false;
  }
  if (value.containsKey('life') && !_isLifeImport(value['life'])) return false;
  if (value.containsKey('diary')) {
    final diary = value['diary'];
    if (!_isObject(diary) ||
        !_keysWithin(diary as Json, ['entries', 'closed'])) {
      return false;
    }
    final entries = diary['entries'], closed = diary['closed'];
    if (entries is! List || !entries.every(_isDiaryEntry)) return false;
    if (!_isObject(closed) ||
        !(closed as Json).entries.every(
          (e) => isDay(e.key) && e.value == true,
        )) {
      return false;
    }
  }
  return true;
}

/// 11-sync-spec §10: the joining device's own data, merged into an existing Space.
bool _isMergeBody(Object? value) {
  if (!_isObject(value) ||
      !_keysWithin(value as Json, [], [
        'memory',
        'forgotten',
        'life',
        'diary',
        'replace',
      ]) ||
      !const ['memory', 'forgotten', 'life', 'diary'].any(value.containsKey)) {
    return false;
  }
  if (value.containsKey('memory')) {
    final memory = value['memory'];
    if (!(memory is List &&
        memory.every(
          (e) => _isMemoryEntry(e) && (e as Json)['deleted'] == null,
        ))) {
      return false;
    }
  }
  if (value.containsKey('forgotten')) {
    final forgotten = value['forgotten'];
    if (!(forgotten is List && forgotten.every(_isHash))) return false;
  }
  final life = value['life'] ?? const <String, dynamic>{};
  if (value.containsKey('life')) {
    if (!_isObject(life) ||
        !_keysWithin(life as Json, [], ['todos', 'ideas', 'goals', 'about'])) {
      return false;
    }
    for (final key in const ['todos', 'ideas', 'goals']) {
      if (life.containsKey(key) && !_isLifeRows(life[key])) return false;
    }
    if (life.containsKey('about')) {
      final about = life['about'];
      if (!_isObject(about) ||
          !_keysWithin(about as Json, ['about', 'version'])) {
        return false;
      }
      final version = about['version'];
      if (about['about'] is! String || version is! int || version < 1) {
        return false;
      }
    }
  }
  final diary = value['diary'] ?? const <String, dynamic>{};
  if (value.containsKey('diary')) {
    if (!_isObject(diary) ||
        !_keysWithin(diary as Json, [], ['entries', 'closed'])) {
      return false;
    }
    if (diary.containsKey('entries')) {
      final entries = diary['entries'];
      if (entries is! List || !entries.every(_isDiaryEntry)) return false;
    }
    if (diary.containsKey('closed')) {
      final closed = diary['closed'];
      if (!_isObject(closed) ||
          !(closed as Json).entries.every(
            (e) => isDay(e.key) && e.value == true,
          )) {
        return false;
      }
    }
  }
  if (value.containsKey('replace')) {
    // §10.2: every replacement names an item the body brings, with the base
    // it was decided against.
    final replace = value['replace'];
    if (!_isObject(replace) ||
        !_keysWithin(replace as Json, [], [
          'memory',
          'todos',
          'ideas',
          'goals',
          'about',
          'diary',
        ]) ||
        replace.isEmpty) {
      return false;
    }
    Set<Object?> ids(Object? list, String key) => {
      if (list is List)
        for (final item in list) (item as Json)[key],
    };
    bool names(
      Object? map,
      Set<Object?> brought,
      bool Function(Object?) base,
    ) =>
        _isObject(map) &&
        (map as Json).isNotEmpty &&
        map.entries.every((e) => brought.contains(e.key) && base(e.value));
    bool positive(Object? v) => v is int && v >= 1;
    final lifeMap = life as Json, diaryMap = diary as Json;
    if (replace.containsKey('memory') &&
        !names(replace['memory'], ids(value['memory'], 'id'), _nonEmpty)) {
      return false;
    }
    for (final key in const ['todos', 'ideas', 'goals']) {
      if (replace.containsKey(key) &&
          !names(replace[key], ids(lifeMap[key], 'id'), positive)) {
        return false;
      }
    }
    if (replace.containsKey('about') &&
        !(lifeMap.containsKey('about') && positive(replace['about']))) {
      return false;
    }
    if (replace.containsKey('diary') &&
        !names(replace['diary'], ids(diaryMap['entries'], 'day'), _nonEmpty)) {
      return false;
    }
  }
  return true;
}

/// §10.3: two memories that say the same thing (no conflict).
bool _sameMemory(Json a, Json b) =>
    a['deleted'] == null &&
    a['kind'] == b['kind'] &&
    a['origin'] == b['origin'] &&
    equalJson(a['content'], b['content']) &&
    equalJson(a['valid_until'], b['valid_until']);

// ---- incremental application ----

/// Key-level writes to the live state, recorded so the last op can be undone.
/// Commits only assign or remove map keys; they never mutate a nested value in
/// place, so restoring the old references restores the old state exactly.
class _Tx {
  final _undo = <void Function()>[];

  void set(Json map, String key, Object? value) {
    final had = map.containsKey(key);
    final old = map[key];
    _undo.add(() => had ? map[key] = old : map.remove(key));
    map[key] = value;
  }

  void remove(Json map, String key) {
    if (!map.containsKey(key)) return;
    final old = map[key];
    final order = map.keys.toList();
    _undo.add(() {
      // Re-insert in the original key order.
      final current = Map<String, dynamic>.of(map);
      map.clear();
      for (final k in order) {
        map[k] = k == key ? old : current[k];
      }
    });
    map.remove(key);
  }

  void rollback() {
    for (final undo in _undo.reversed) {
      undo();
    }
    _undo.clear();
  }
}

/// What a rule will do, decided against the current state. Running it only
/// assigns through [_Tx] and does not fail.
typedef _Commit = void Function(_Tx tx);

typedef _Rule = ({
  List<String> by,
  bool Function(Object? body) body,

  /// Throws [Rejected] (or anything) to refuse, returns null for an accepted
  /// op with no effect, else the commit. Never mutates [state].
  _Commit? Function(Json state, Json op) plan,
});

/// What [LedgerReplayer.apply] did with one op (§3).
enum LedgerOutcome {
  /// Accepted; the state changed.
  applied,

  /// Accepted with no effect: a repeated life.apply request with the same
  /// input (§5.5 step 1), a forget of a forgotten entry, a delete of a day
  /// already closed with no entry.
  unchanged,

  /// Not counted: a repeated id or an unknown type (§3 steps 2 and 4).
  skipped,

  /// Counted in `dropped` (§3 steps 1, 5 and 6).
  dropped,
}

enum _Verdict { stale, rejected, unchanged, write }

Json _entries(Json state) => state['entries'] as Json;

/// §5.1 decision table, rows 1-9 in order.
_Verdict _judge(
  Json state,
  Json body,
  String by,
  List<String> sourceHashes,
  List<dynamic> evidence,
) {
  final id = body['entry'] as String;
  final cur = _entries(state)[id] as Json?;
  final guarded = by != 'user';
  final live = cur != null && cur['deleted'] == null;
  final writer = by == 'user' ? 'user' : 'model';
  final forgotten = state['forgotten'] as Json;
  if (by == 'user' && body['origin'] != 'stated') return _Verdict.rejected;
  if (cur != null && cur['kind'] != body['kind']) return _Verdict.rejected;
  if (guarded && body['base'] != cur?['op']) return _Verdict.stale;
  if (guarded && sourceHashes.any(forgotten.containsKey)) {
    return _Verdict.rejected;
  }
  if (guarded && cur != null && cur['deleted'] == 'user') {
    return _Verdict.rejected;
  }
  if (guarded && live && cur['written_by'] == 'user') return _Verdict.rejected;
  if (guarded &&
      live &&
      cur['origin'] == 'stated' &&
      body['origin'] == 'inferred') {
    return _Verdict.rejected;
  }
  if (live &&
      same(cur['content'], body['content']) &&
      cur['origin'] == body['origin'] &&
      equalJson(cur['valid_until'], body['valid_until']) &&
      equalJson(cur['evidence'], evidence) &&
      cur['written_by'] == writer) {
    return _Verdict.unchanged;
  }
  return _Verdict.write;
}

List<String> _mergeHashes(Object? existing, List<String> added) {
  // Hashes are lowercase hex, so code unit order is the §4 code point order.
  final all = <String>{
    ...((existing as List?) ?? const []).cast<String>(),
    ...added,
  };
  return all.toList()..sort();
}

/// The entry a §5.1 write (or row-8 no-op) leaves behind.
Json _written(
  Json state,
  Json op,
  Json body,
  _Verdict verdict,
  List<String> sourceHashes,
  List<dynamic> evidence,
) {
  final id = body['entry'] as String;
  final cur = _entries(state)[id] as Json?;
  final hashes = _mergeHashes(cur?['hashes'], sourceHashes);
  if (verdict == _Verdict.unchanged) {
    return <String, dynamic>{...cur!, 'hashes': hashes, 'op': op['id']};
  }
  return <String, dynamic>{
    'id': id,
    'kind': body['kind'],
    'origin': body['origin'],
    'written_by': op['by'] == 'user' ? 'user' : 'model',
    'deleted': null,
    'content': body['content'],
    'evidence': evidence,
    'hashes': hashes,
    'valid_until': body['valid_until'],
    'created_at': cur == null ? op['at'] : cur['created_at'],
    'updated_at': op['at'],
    'op': op['id'],
  };
}

List<String> _sourceHashesOf(List<dynamic> evidence) => [
  for (final item in evidence)
    if (_isObject(item) && _isHash((item as Json)['hash']))
      item['hash'] as String,
];

Json _existing(Json state, Object? id) {
  final cur = _entries(state)[id];
  if (cur == null) fail('not_found');
  return cur as Json;
}

final Map<String, _Rule> _rules = {
  'entry.put': (
    by: _by,
    body: (body) => _isPutBody(body, false),
    plan: (state, op) {
      final body = op['body'] as Json;
      final evidence = body['evidence'] as List<dynamic>;
      final hashes = _sourceHashesOf(evidence);
      final verdict = _judge(state, body, op['by'] as String, hashes, evidence);
      if (verdict == _Verdict.stale || verdict == _Verdict.rejected) {
        fail(verdict.name);
      }
      final entry = _written(state, op, body, verdict, hashes, evidence);
      return (tx) => tx.set(_entries(state), body['entry'] as String, entry);
    },
  ),
  'entry.forget': (
    by: const ['user'],
    body: (body) =>
        _isObject(body) &&
        _keysWithin(body as Json, ['entry']) &&
        _nonEmpty(body['entry']),
    plan: (state, op) {
      final id = (op['body'] as Json)['entry'] as String;
      final cur = _existing(state, id);
      if (cur['deleted'] == 'user') return null;
      final hashes = (cur['hashes'] as List).cast<String>();
      final entry = <String, dynamic>{
        ...cur,
        'content': <String, dynamic>{},
        'evidence': <dynamic>[],
        'deleted': 'user',
        'written_by': 'user',
        'updated_at': op['at'],
        'op': op['id'],
      };
      return (tx) {
        final forgotten = state['forgotten'] as Json;
        for (final hash in hashes) {
          tx.set(forgotten, hash, true);
        }
        tx.set(_entries(state), id, entry);
      };
    },
  ),
  'entry.retire': (
    by: const ['model', 'system'],
    body: (body) =>
        _isObject(body) &&
        _keysWithin(body as Json, ['entry', 'base']) &&
        _nonEmpty(body['entry']) &&
        _nonEmpty(body['base']),
    plan: (state, op) {
      final body = op['body'] as Json;
      final id = body['entry'] as String;
      final cur = _existing(state, id);
      if (cur['deleted'] != null ||
          cur['written_by'] == 'user' ||
          cur['op'] != body['base']) {
        fail('rejected');
      }
      final entry = <String, dynamic>{
        ...cur,
        'content': <String, dynamic>{},
        'evidence': <dynamic>[],
        'deleted': 'system',
        'updated_at': op['at'],
        'op': op['id'],
      };
      return (tx) => tx.set(_entries(state), id, entry);
    },
  ),
  'extract.commit': (
    by: const ['model'],
    body: _isCommitBody,
    plan: (state, op) {
      final body = op['body'] as Json;
      final sources = (body['sources'] as List).cast<Json>();
      final receipts = state['receipts'] as Json;
      // §5.4 rule 1: any receipted source rejects the whole batch.
      if (sources.any((source) => receipts.containsKey(source['ref']))) {
        fail('receipted');
      }
      final hashOf = {
        for (final source in sources)
          source['ref'] as String: source['hash'] as String,
      };
      // Puts name distinct entries (§5.4), so each is judged against the same
      // pre-op state, then all are written.
      final judged = [
        for (final item in (body['puts'] as List).cast<Json>())
          () {
            // §5.4: stored evidence takes its hash from the named source.
            final evidence = <dynamic>[
              for (final e in (item['evidence'] as List).cast<Json>())
                <String, dynamic>{...e, 'hash': hashOf[e['ref']]},
            ];
            final hashes = _sourceHashesOf(evidence);
            return (
              item: item,
              evidence: evidence,
              hashes: hashes,
              verdict: _judge(state, item, 'model', hashes, evidence),
            );
          }(),
      ];
      // §5.4 rule 3: one stale put rejects the batch and leaves no receipts.
      if (judged.any((j) => j.verdict == _Verdict.stale)) fail('stale');
      final writes = [
        for (final j in judged)
          if (j.verdict == _Verdict.unchanged || j.verdict == _Verdict.write)
            _written(state, op, j.item, j.verdict, j.hashes, j.evidence),
      ];
      return (tx) {
        for (final entry in writes) {
          tx.set(_entries(state), entry['id'] as String, entry);
        }
        for (final source in sources) {
          tx.set(receipts, source['ref'] as String, op['id']);
        }
      };
    },
  ),
  'life.apply': (
    by: _by,
    body: (body) =>
        _isObject(body) &&
        _keysWithin(body as Json, ['request', 'input']) &&
        _nonEmpty(body['request']) &&
        _isObject(body['input']),
    plan: (state, op) {
      final body = op['body'] as Json;
      final request = body['request'] as String;
      final input = body['input'] as Json;
      final hash = fingerprint(input);
      final lifeReceipts = state['life_receipts'] as Json;
      if (lifeReceipts.containsKey(request)) {
        if ((lifeReceipts[request] as Json)['hash'] != hash) {
          fail('op_id_conflict');
        }
        return null;
      }
      // A shallow copy: reduceLife only adds, removes or replaces rows in
      // these lists and replaces the profile; it never mutates a row in
      // place, so the rows themselves are shared, not copied.
      final current = state['life'] as Json;
      final life = <String, dynamic>{
        ...current,
        'todos': List<dynamic>.of(current['todos'] as List),
        'ideas': List<dynamic>.of(current['ideas'] as List),
        'goals': List<dynamic>.of(current['goals'] as List),
      };
      final result = reduceLife(
        life,
        input,
        LifeContext(
          request: request,
          at: op['at'] as String,
          byUser: op['by'] == 'user',
        ),
      );
      return (tx) {
        tx.set(state, 'life', life);
        tx.set(lifeReceipts, request, <String, dynamic>{
          'hash': hash,
          'result': result,
        });
      };
    },
  ),
  'diary.write': (
    by: const ['model'],
    body: (body) =>
        _isObject(body) &&
        _keysWithin(
          body as Json,
          ['day', 'text', 'sources', 'generated_at'],
          ['mood'],
        ) &&
        _isDiaryFields(body) &&
        isTimestamp(body['generated_at']),
    plan: (state, op) {
      final body = op['body'] as Json;
      final day = body['day'] as String;
      final diary = state['diary'] as Json;
      final entries = diary['entries'] as Json;
      if ((diary['closed'] as Json).containsKey(day) ||
          entries.containsKey(day)) {
        fail('day_taken');
      }
      final entry = <String, dynamic>{
        'id': 'diary:$day',
        ...body,
        'op': op['id'],
      };
      return (tx) => tx.set(entries, day, entry);
    },
  ),
  'diary.delete': (
    by: const ['user'],
    body: (body) =>
        _isObject(body) &&
        _keysWithin(body as Json, ['day']) &&
        isDay(body['day']),
    plan: (state, op) {
      final day = (op['body'] as Json)['day'] as String;
      final diary = state['diary'] as Json;
      final entries = diary['entries'] as Json;
      final closed = diary['closed'] as Json;
      if (!entries.containsKey(day) && closed.containsKey(day)) return null;
      return (tx) {
        tx.remove(entries, day);
        tx.set(closed, day, true);
      };
    },
  ),
  'diary.drop': (
    by: const ['system'],
    body: (body) =>
        _isObject(body) &&
        _keysWithin(body as Json, ['day', 'write']) &&
        isDay(body['day']) &&
        _nonEmpty(body['write']),
    plan: (state, op) {
      final body = op['body'] as Json;
      final day = body['day'] as String;
      final entries = (state['diary'] as Json)['entries'] as Json;
      final entry = entries[day] as Json?;
      if (entry == null || entry['op'] != body['write']) fail('not_that_write');
      return (tx) => tx.remove(entries, day);
    },
  ),
  'import': (
    by: const ['system'],
    body: _isImportBody,
    plan: (state, op) {
      final body = op['body'] as Json;
      final memory = ((body['memory'] as List?) ?? const []).cast<Json>();
      final entries = _entries(state);
      final ids = [for (final entry in memory) entry['id'] as String];
      if (ids.toSet().length != ids.length || ids.any(entries.containsKey)) {
        fail('memory_conflict');
      }
      final life = body['life'] as Json?;
      final lifeReceipts = state['life_receipts'] as Json;
      if (life != null) {
        final current = state['life'] as Json;
        final count =
            (current['todos'] as List).length +
            (current['ideas'] as List).length +
            (current['goals'] as List).length;
        if (count > 0 ||
            (current['profile'] as Json)['version'] != 0 ||
            lifeReceipts.isNotEmpty) {
          fail('life_not_empty');
        }
      }
      final diary = body['diary'] as Json?;
      final diaryState = state['diary'] as Json;
      final diaryEntries = diaryState['entries'] as Json,
          closed = diaryState['closed'] as Json;
      final diaryRows = ((diary?['entries'] as List?) ?? const []).cast<Json>();
      final closedDays = ((diary?['closed'] as Json?) ?? const {}).keys;
      if (diary != null) {
        final days = [
          for (final entry in diaryRows) entry['day'] as String,
          ...closedDays,
        ];
        if (days.toSet().length != days.length) fail('diary_overlap');
        if (days.any(
          (day) => diaryEntries.containsKey(day) || closed.containsKey(day),
        )) {
          fail('diary_conflict');
        }
      }
      final forgottenHashes = [
        for (final entry in memory)
          if (entry['deleted'] == 'user')
            ...(entry['hashes'] as List).cast<String>(),
      ];
      return (tx) {
        final forgotten = state['forgotten'] as Json;
        for (final entry in memory) {
          tx.set(entries, entry['id'] as String, <String, dynamic>{
            ...entry,
            'op': op['id'],
          });
        }
        for (final hash in forgottenHashes) {
          tx.set(forgotten, hash, true);
        }
        if (life != null) {
          tx.set(state, 'life', life['state']);
          for (final e in (life['receipts'] as Json).entries) {
            tx.set(lifeReceipts, e.key, e.value);
          }
        }
        for (final entry in diaryRows) {
          tx.set(diaryEntries, entry['day'] as String, <String, dynamic>{
            ...entry,
            'op': op['id'],
          });
        }
        for (final day in closedDays) {
          tx.set(closed, day, true);
        }
      };
    },
  ),
  // 11-sync-spec §10.4. No side wins by default: the joining device's body
  // says what replaces what (against a base), identical items are skipped,
  // and every other collision keeps both sides.
  'merge': (
    by: const ['system'],
    body: _isMergeBody,
    plan: (state, op) {
      final body = op['body'] as Json;
      final replace = (body['replace'] as Json?) ?? const <String, dynamic>{};
      Object? replaces(String key, String id) {
        final map = replace[key] as Json?;
        return map != null && map.containsKey(id) ? map[id] : null;
      }

      String forked(String id) => '$id~${op['id']}';
      return (tx) {
        final forgotten = state['forgotten'] as Json;
        for (final hash in ((body['forgotten'] as List?) ?? const [])) {
          tx.set(forgotten, hash as String, true);
        }
        final entries = _entries(state);
        final seen = <String>{};
        for (final entry
            in ((body['memory'] as List?) ?? const []).cast<Json>()) {
          final id = entry['id'] as String;
          if (!seen.add(id)) continue;
          if ((entry['hashes'] as List).any(forgotten.containsKey)) continue;
          final cur = entries[id] as Json?;
          if (cur == null) {
            tx.set(entries, id, <String, dynamic>{...entry, 'op': op['id']});
          } else if (_sameMemory(cur, entry)) {
            continue;
          } else if (replaces('memory', id) == cur['op']) {
            tx.set(entries, id, <String, dynamic>{...entry, 'op': op['id']});
          } else if (!entries.containsKey(forked(id))) {
            tx.set(entries, forked(id), <String, dynamic>{
              ...entry,
              'id': forked(id),
              'op': op['id'],
            });
          }
        }
        final life = (body['life'] as Json?) ?? const <String, dynamic>{};
        final current = state['life'] as Json;
        final next = <String, dynamic>{...current};
        var changed = false;
        for (final key in const ['todos', 'ideas', 'goals']) {
          final incoming = ((life[key] as List?) ?? const []).cast<Json>();
          if (incoming.isEmpty) continue;
          final rows = [...(current[key] as List).cast<Json>()];
          final taken = <Object?>{};
          for (final row in incoming) {
            final id = row['id'] as String;
            if (!taken.add(id)) continue;
            final at = rows.indexWhere((item) => item['id'] == id);
            if (at < 0) {
              rows.add(row);
              changed = true;
              continue;
            }
            final cur = rows[at];
            if (equalJson(cur, row)) continue;
            if (replaces(key, id) == cur['version']) {
              final a = cur['version'] as int, b = row['version'] as int;
              rows[at] = <String, dynamic>{
                ...row,
                'version': (a > b ? a : b) + 1,
              };
              changed = true;
            } else if (!rows.any((item) => item['id'] == forked(id))) {
              rows.add(<String, dynamic>{...row, 'id': forked(id)});
              changed = true;
            }
          }
          next[key] = rows;
        }
        final about = life['about'] as Json?;
        final profile = current['profile'] as Json;
        if (about != null && about['about'] != profile['about']) {
          final a = profile['version'] as int, b = about['version'] as int;
          next['profile'] = a == 0
              ? <String, dynamic>{'about': about['about'], 'version': b}
              : <String, dynamic>{
                  'about': replace['about'] == a
                      ? about['about']
                      : '${profile['about']}\n\n${about['about']}',
                  'version': (a > b ? a : b) + 1,
                };
          changed = true;
        }
        if (changed) tx.set(state, 'life', next);
        final diary = (body['diary'] as Json?) ?? const <String, dynamic>{};
        final diaryState = state['diary'] as Json;
        final days = diaryState['entries'] as Json,
            closed = diaryState['closed'] as Json;
        for (final day in ((diary['closed'] as Json?) ?? const {}).keys) {
          if (!days.containsKey(day)) tx.set(closed, day, true);
        }
        final written = <String>{};
        for (final entry
            in ((diary['entries'] as List?) ?? const []).cast<Json>()) {
          final day = entry['day'] as String;
          if (!written.add(day)) continue;
          final cur = days[day] as Json?;
          if (cur != null && cur['text'] == entry['text']) continue;
          if (cur == null || replaces('diary', day) == cur['op']) {
            tx.set(days, day, <String, dynamic>{...entry, 'op': op['id']});
          } else {
            final sources = [...(cur['sources'] as List)];
            for (final source in entry['sources'] as List) {
              if (!sources.any((item) => equalJson(item, source))) {
                sources.add(source);
              }
            }
            tx.set(days, day, <String, dynamic>{
              ...cur,
              'text': '${cur['text']}\n\n${entry['text']}',
              'sources': sources,
              'op': op['id'],
            });
          }
          if (closed.containsKey(day)) tx.remove(closed, day);
        }
      };
    },
  ),
};

/// 11-sync-spec §1: ledger format version. v1.1 ops plus `merge`, decided
/// item by item (§10).
const ledgerVersion = 3;

/// §3 applied one op at a time to a live [state]. Each op costs what it
/// touches (life.apply also copies the life section); a refused op leaves
/// [state] exactly as it was. The state never aliases an op passed in, since
/// the envelope check normalizes into a private copy.
class LedgerReplayer {
  LedgerReplayer(String space)
    : state = emptyState(space),
      _base = <String, List<List<int>>>{},
      _seen = {};

  /// §7.1: continues from [checkpoint], which must be a private copy that
  /// [checkpointOf] accepted; the replayer takes ownership of it.
  LedgerReplayer.resume(Json checkpoint)
    : state = checkpoint['state'] as Json,
      _base = {
        for (final e in (checkpoint['seen'] as Json).entries)
          e.key: [
            for (final range in e.value as List)
              [(range as List)[0] as int, range[1] as int],
          ],
      },
      _seen = {};

  /// The live state. Owned by the replayer; it changes in place.
  final Json state;

  /// Ids seen before the last [fold], as §7.1 ranges, and the ones since.
  Map<String, List<List<int>>> _base;
  final Set<String> _seen;

  /// §7.1 `seen`: every id taken so far, in canonical form (a fresh copy).
  Json get seen => _seenWith(_base, _seen);

  /// The ids of the checkpoint this replayer resumed from (or last
  /// [fold]ed), as §7.1 ranges (a fresh copy).
  Json get checkpointSeen => _seenWith(_base, const []);

  /// Merges the ids seen so far into the ranges, so the replayer's own
  /// bookkeeping stays small. Call outside a batch ([begin]..[commit]).
  void fold() {
    _base = {
      for (final e in seen.entries)
        e.key: [
          for (final range in e.value as List)
            [(range as List)[0] as int, range[1] as int],
        ],
    };
    _seen.clear();
  }

  bool _taken(Json op) =>
      _seen.contains(op['id']) ||
      _inRanges(_base[op['device']], op['n'] as int);
  _Tx? _last;
  String? _lastId;

  /// Why the last [apply] dropped its op: `envelope`, `by`, `body`, a
  /// [Rejected] reason, or `invalid`. Null otherwise.
  String? lastReason;

  /// For the last [apply] of an applied `extract.commit`: the indices of the
  /// puts it applied (written or unchanged, §5.4 step 4). The rest were
  /// rejected as final and contributed nothing. Null otherwise.
  List<int>? lastAppliedPuts;

  /// Ops applied since [begin], oldest first, except the most recent.
  List<(_Tx, String?)>? _batch;

  /// Starts a batch: every [apply] until [commit] can be reverted together
  /// by [rollback].
  void begin() {
    _last = null;
    _lastId = null;
    _batch = [];
  }

  /// Reverts every op applied since [begin] and ends the batch.
  void rollback() {
    undo();
    for (final (tx, id) in (_batch ?? const <(_Tx, String?)>[]).reversed) {
      tx.rollback();
      if (id != null) _seen.remove(id);
    }
    _batch = null;
  }

  /// §3 steps 1-6 for one op. Never throws.
  LedgerOutcome apply(Object? raw) {
    if (_last case final last? when _batch != null) {
      _batch!.add((last, _lastId));
    }
    final tx = _last = _Tx();
    _lastId = null;
    lastReason = null;
    lastAppliedPuts = null;
    try {
      final op = _envelope(raw);
      if (op == null) return _drop(tx, 'envelope');
      final id = op['id'] as String;
      if (_taken(op)) return LedgerOutcome.skipped;
      _seen.add(id);
      _lastId = id;
      final rule = _rules[op['type']];
      if (rule == null) return LedgerOutcome.skipped;
      if (!rule.by.contains(op['by'])) return _drop(tx, 'by');
      if (!rule.body(op['body'])) return _drop(tx, 'body');
      final commit = rule.plan(state, op);
      if (commit == null) return LedgerOutcome.unchanged;
      try {
        commit(tx);
      } catch (_) {
        tx.rollback();
        rethrow;
      }
      if (op['type'] == 'extract.commit') {
        // Only this op sets an entry's `op` to its id, and puts name
        // distinct entries.
        final entries = _entries(state);
        final puts = ((op['body'] as Json)['puts'] as List).cast<Json>();
        lastAppliedPuts = [
          for (final (i, put) in puts.indexed)
            if ((entries[put['entry']] as Json?)?['op'] == id) i,
        ];
      }
      return LedgerOutcome.applied;
    } on Rejected catch (e) {
      return _drop(tx, e.reason);
    } catch (_) {
      // A cast that does not hold: replay never throws.
      return _drop(tx, 'invalid');
    }
  }

  LedgerOutcome _drop(_Tx tx, String reason) {
    lastReason = reason;
    // §4: the count stops at 2^53-1, so the state stays in the §2 domain.
    final dropped = state['dropped'] as int;
    tx.set(state, 'dropped', dropped < maxSafe ? dropped + 1 : dropped);
    return LedgerOutcome.dropped;
  }

  /// Reverts the most recent [apply] (one level), including its id and any
  /// `dropped` count, as if the op had never been seen.
  void undo() {
    _last?.rollback();
    if (_lastId != null) _seen.remove(_lastId);
    _last = null;
    _lastId = null;
    lastReason = null;
    lastAppliedPuts = null;
  }

  /// Makes the last [apply], or the batch, final: drops the undo log, which
  /// holds the values it replaced (plaintext an entry.forget removed, say).
  void commit() {
    _last = null;
    _lastId = null;
    _batch = null;
  }
}

/// §3 + §5: fold [ops] in the order given. Never throws.
Json replay(String space, Object? ops) {
  final replayer = LedgerReplayer(space);
  for (final raw in ops is List ? ops : const []) {
    replayer.apply(raw);
  }
  return replayer.state;
}

// ---- §7.1 checkpoints ----

Json emptyCheckpoint(String space) => {
  'state': emptyState(space),
  'seen': <String, dynamic>{},
};

/// §7.1: continues from [checkpoint] with [ops] in the order given and
/// returns the new checkpoint `{state, seen}`. [checkpoint] is not modified;
/// one that [checkpointOf] refuses is treated as the empty checkpoint of
/// [space]. Never throws.
Json replayFrom(String space, Object? checkpoint, Object? ops) {
  final replayer = LedgerReplayer.resume(
    checkpointOf(space, checkpoint) ?? emptyCheckpoint(space),
  );
  for (final raw in ops is List ? ops : const []) {
    replayer.apply(raw);
  }
  return {'state': replayer.state, 'seen': replayer.seen};
}

bool _inRanges(List<List<int>>? ranges, int n) {
  if (ranges == null) return false;
  var lo = 0, hi = ranges.length - 1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final range = ranges[mid];
    if (n < range[0]) {
      hi = mid - 1;
    } else if (n > range[1]) {
      lo = mid + 1;
    } else {
      return true;
    }
  }
  return false;
}

/// [base] ranges plus the `device:n` [ids], in canonical §7.1 form.
Json _seenWith(Map<String, List<List<int>>> base, Iterable<String> ids) {
  final ranges = <String, List<List<int>>>{
    for (final e in base.entries)
      e.key: [
        for (final range in e.value) [range[0], range[1]],
      ],
  };
  for (final id in ids) {
    final colon = id.lastIndexOf(':');
    (ranges[id.substring(0, colon)] ??= []).add([
      int.parse(id.substring(colon + 1)),
      int.parse(id.substring(colon + 1)),
    ]);
  }
  final out = <String, dynamic>{};
  for (final e in ranges.entries) {
    final list = e.value..sort((a, b) => a[0].compareTo(b[0]));
    final merged = <List<int>>[];
    for (final range in list) {
      if (merged.isNotEmpty && range[0] <= merged.last[1] + 1) {
        if (range[1] > merged.last[1]) merged.last[1] = range[1];
      } else {
        merged.add([range[0], range[1]]);
      }
    }
    out[e.key] = merged;
  }
  return out;
}

bool _isSeen(Object? value) {
  if (!_isObject(value)) return false;
  for (final e in (value as Json).entries) {
    final ranges = e.value;
    if (!_device.hasMatch(e.key) || ranges is! List || ranges.isEmpty) {
      return false;
    }
    var previous = -1;
    for (final range in ranges) {
      if (range is! List || range.length != 2) return false;
      final a = range[0], b = range[1];
      if (!isSafeInt(a) || !isSafeInt(b)) return false;
      if ((a as int) < 1 || (b as int) < a || a <= previous + 1) return false;
      previous = b;
    }
  }
  return true;
}

/// §7.1: a normalized private copy of [value] when it is a valid checkpoint
/// for [space], else null. Never throws.
Json? checkpointOf(String space, Object? value) {
  try {
    if (value is! Map) return null;
    final Json checkpoint;
    try {
      // The state is level 1 and may nest one level deeper than an op.
      checkpoint = <String, dynamic>{
        for (final e in value.entries) e.key as String: _normalize(e.value, 0),
      };
    } on _Invalid {
      return null;
    }
    if (!_keysWithin(checkpoint, ['state', 'seen'])) return null;
    final state = checkpoint['state'];
    if (!_isObject(state) || !_isSeen(checkpoint['seen'])) return null;
    final s = state as Json;
    if (!_keysWithin(s, [
      'space',
      'entries',
      'forgotten',
      'receipts',
      'life',
      'life_receipts',
      'diary',
      'dropped',
    ])) {
      return null;
    }
    if (s['space'] != space) return null;
    final dropped = s['dropped'];
    if (dropped is! int || dropped < 0) return null;
    final entries = s['entries'];
    if (!_isObject(entries) ||
        !(entries as Json).entries.every(
          (e) =>
              _isMemoryEntry(e.value) &&
              (e.value as Json).containsKey('op') &&
              e.value['id'] == e.key,
        )) {
      return null;
    }
    final forgotten = s['forgotten'];
    if (!_isObject(forgotten) ||
        !(forgotten as Json).entries.every(
          (e) => _isHash(e.key) && e.value == true,
        )) {
      return null;
    }
    final receipts = s['receipts'];
    if (!_isObject(receipts) ||
        !(receipts as Json).entries.every(
          (e) => e.key.isNotEmpty && _nonEmpty(e.value),
        )) {
      return null;
    }
    if (!_isLifeImport({'state': s['life'], 'receipts': s['life_receipts']})) {
      return null;
    }
    final diary = s['diary'];
    if (!_isObject(diary) ||
        !_keysWithin(diary as Json, ['entries', 'closed'])) {
      return null;
    }
    final days = diary['entries'], closed = diary['closed'];
    if (!_isObject(days) ||
        !(days as Json).entries.every(
          (e) =>
              _isDiaryEntry(e.value) &&
              (e.value as Json).containsKey('op') &&
              e.value['day'] == e.key,
        )) {
      return null;
    }
    if (!_isObject(closed) ||
        !(closed as Json).entries.every(
          (e) => isDay(e.key) && e.value == true,
        )) {
      return null;
    }
    return checkpoint;
  } catch (_) {
    return null;
  }
}

List<dynamic> _redactEvidence(Object? evidence) => [
  for (final item in (evidence as List).cast<Json>())
    <String, dynamic>{...item}..remove('quote'),
];

Json _redactPut(Json item) => {
  ...item,
  'content': <String, dynamic>{},
  'evidence': _redactEvidence(item['evidence']),
};

/// §3 steps 1 and 5: a sound envelope, an allowed `by` and a well-shaped body.
/// §3 step 1: a normalized copy of the op when its envelope is sound, else
/// null. Never throws.
Json? opEnvelope(Object? raw) {
  try {
    return _envelope(raw);
  } catch (_) {
    return null;
  }
}

/// §3 steps 1 and 5: a sound envelope, an allowed `by` and a well-shaped
/// body. Never throws.
bool isValidOp(Object? raw) {
  try {
    return _validOp(raw) != null;
  } catch (_) {
    return false;
  }
}

Json? _validOp(Object? raw) {
  try {
    final op = _envelope(raw);
    final rule = op == null ? null : _rules[op['type']];
    if (op == null || rule == null) return null;
    return rule.by.contains(op['by']) && rule.body(op['body']) ? op : null;
  } catch (_) {
    return null;
  }
}

Json? _envelopeOf(Object? raw) {
  try {
    return _envelope(raw);
  } catch (_) {
    return null;
  }
}

/// Where one `merge` op's own items landed (11 §10.4): the id each brought
/// memory ended up under, and the diary days it wrote.
class _Landed {
  final memory = <String, String>{};
  final days = <String>{};
}

/// The copies one `merge` skipped as identical, each with the op that wrote
/// the item it matched (11 §10.4).
class _Same {
  final memory = <String, String>{};
  final days = <String, String>{};
}

/// Whether the checkpoint [seen] ranges hold [op]'s id.
bool _seenHasOp(Json seen, Json op) {
  final ranges = seen[op['device']];
  if (ranges is! List) return false;
  final n = op['n'] as int;
  return ranges.any((range) => (range as List)[0] <= n && n <= range[1]);
}

/// 11 §10.4: what a `merge` decides by comparing must decide the same after
/// redaction. Replaying [list] from [base]: by op index where each merge's
/// items landed (absent when skipped, or when blanking the copy would make it
/// identical to the item it was compared with), and `kept`, the items a merge
/// compared with (`<op> <entry id>` or `<op> @<day>`, the op that wrote the
/// Space's item at the time); `same`, by op index, the copies a merge skipped
/// as identical.
({Map<int, _Landed> landed, Set<String> kept, Map<int, _Same> same})
_mergeReplay(List<Object?> list, List<Json?> valid, Json base) {
  final landed = <int, _Landed>{};
  final kept = <String>{};
  final sameAt = <int, _Same>{};
  if (!valid.any((op) => op?['type'] == 'merge')) {
    return (landed: landed, kept: kept, same: sameAt);
  }
  var head = base;
  for (var i = 0; i < list.length; i += 1) {
    final op = valid[i];
    // §3 step 2, §7.1: a merge whose id replay has already taken does nothing.
    final isMerge =
        op?['type'] == 'merge' && !_seenHasOp(head['seen'] as Json, op!);
    final body = isMerge ? op['body'] as Json : const <String, dynamic>{};
    final memory = ((body['memory'] as List?) ?? const []).cast<Json>();
    final diary = (((body['diary'] as Json?)?['entries'] as List?) ?? const [])
        .cast<Json>();
    final flips = <String>{};
    if (isMerge) {
      final state = head['state'] as Json;
      final entries = state['entries'] as Json;
      final days = (state['diary'] as Json)['entries'] as Json;
      for (final entry in memory) {
        final cur = entries[entry['id']];
        if (cur is Map) kept.add('${cur['op']} ${entry['id']}');
      }
      for (final entry in diary) {
        final cur = days[entry['day']];
        if (cur is Map) kept.add('${cur['op']} @${entry['day']}');
      }
      // Mirror the merge rule's comparisons (first copy of an id, forgotten
      // hashes first).
      final forgotten = <Object?>{
        ...(state['forgotten'] as Json).keys,
        ...((body['forgotten'] as List?) ?? const []),
      };
      final same = _Same();
      final ids = <String>{};
      for (final entry in memory) {
        final id = entry['id'] as String;
        if (!ids.add(id)) continue;
        final cur = entries[id] as Json?;
        if (cur == null || (entry['hashes'] as List).any(forgotten.contains)) {
          continue;
        }
        if (_sameMemory(cur, entry)) {
          same.memory[id] = cur['op'] as String;
        } else if (_sameMemory(cur, _redactPut(entry))) {
          flips.add(id);
        }
      }
      final taken = <String>{};
      for (final entry in diary) {
        final day = entry['day'] as String;
        if (!taken.add(day)) continue;
        final cur = days[day] as Json?;
        if (cur == null) continue;
        if (cur['text'] == entry['text']) {
          same.days[day] = cur['op'] as String;
        } else if (cur['text'] == '') {
          flips.add('@$day');
        }
      }
      sameAt[i] = same;
    }
    head = replayFrom((head['state'] as Json)['space'] as String, head, [
      list[i],
    ]);
    if (!isMerge) continue;
    final state = head['state'] as Json;
    final entries = state['entries'] as Json;
    final days = (state['diary'] as Json)['entries'] as Json;
    final into = _Landed();
    for (final entry in memory) {
      final id = entry['id'] as String, forked = '$id~${op['id']}';
      if (flips.contains(id)) continue;
      if ((entries[id] as Map?)?['op'] == op['id']) {
        into.memory[id] = id;
      } else if ((entries[forked] as Map?)?['op'] == op['id']) {
        into.memory[id] = forked;
      }
    }
    for (final entry in diary) {
      final day = entry['day'] as String;
      if (!flips.contains('@$day') && (days[day] as Map?)?['op'] == op['id']) {
        into.days.add(day);
      }
    }
    landed[i] = into;
  }
  return (landed: landed, kept: kept, same: sameAt);
}

/// 11 §9: [erased] is [base] with some items' text blanked in place for an
/// unconfirmed erase. A merge in [ops] that skipped a copy as identical to
/// such an item would now see a different item and fork or append it, text
/// and all. Drops those copies from the merge (and from its `replace`): they
/// decided nothing, so every device replays the merge the same with or
/// without them, and their text leaves this file. Never throws.
List<Object?> dropErasedMergeCopies(List<Object?> ops, Json base, Json erased) {
  final valid = [for (final raw in ops) _validOp(raw)];
  final merges = _mergeReplay(ops, valid, base);
  if (merges.same.isEmpty) return ops;
  final before = base['state'] as Json, after = erased['state'] as Json;
  final beforeEntries = before['entries'] as Json;
  final afterEntries = after['entries'] as Json;
  final beforeDays = (before['diary'] as Json)['entries'] as Json;
  final afterDays = (after['diary'] as Json)['entries'] as Json;
  bool memoryErased(String id, String op) {
    final was = beforeEntries[id] as Json?, now = afterEntries[id] as Json?;
    return was != null &&
        was['op'] == op &&
        now != null &&
        !equalJson(was['content'], now['content']);
  }

  bool dayErased(String day, String op) {
    final was = beforeDays[day] as Json?, now = afterDays[day] as Json?;
    return was != null &&
        was['op'] == op &&
        now != null &&
        was['text'] != now['text'];
  }

  return [
    for (var i = 0; i < ops.length; i += 1)
      () {
        final same = merges.same[i];
        if (same == null) return ops[i];
        final ids = {
          for (final e in same.memory.entries)
            if (memoryErased(e.key, e.value)) e.key,
        };
        final days = {
          for (final e in same.days.entries)
            if (dayErased(e.key, e.value)) e.key,
        };
        if (ids.isEmpty && days.isEmpty) return ops[i];
        final op = valid[i]!;
        final body = <String, dynamic>{...op['body'] as Json};
        if (ids.isNotEmpty) {
          body['memory'] = [
            for (final entry in (body['memory'] as List).cast<Json>())
              if (!ids.contains(entry['id'])) entry,
          ];
        }
        if (days.isNotEmpty) {
          final diary = body['diary'] as Json;
          body['diary'] = {
            ...diary,
            'entries': [
              for (final entry in (diary['entries'] as List).cast<Json>())
                if (!days.contains(entry['day'])) entry,
            ],
          };
        }
        if (body['replace'] != null) {
          final replace = <String, dynamic>{...body['replace'] as Json};
          for (final (key, gone) in [('memory', ids), ('diary', days)]) {
            final map = replace[key] as Json?;
            if (map == null) continue;
            final rest = {
              for (final e in map.entries)
                if (!gone.contains(e.key)) e.key: e.value,
            };
            if (rest.isEmpty) {
              replace.remove(key);
            } else {
              replace[key] = rest;
            }
          }
          if (replace.isEmpty) {
            body.remove('replace');
          } else {
            body['replace'] = replace;
          }
        }
        return <String, dynamic>{...op, 'body': body};
      }(),
  ];
}

/// §6: a pure log -> log function. Every valid op that wrote an entry (or
/// diary day) before a later effective entry.forget (or diary.delete) of it
/// loses its text, and an effective diary.drop blanks that day's text in the
/// earlier op its `write` names. Invalid ops are returned untouched. Never
/// throws; idempotent.
///
/// §7.1: with [seen], the ids of a checkpoint count as already taken. With
/// [base], the checkpoint [ops] follow: its seen ids, and the state a `merge`
/// compares with (11 §10.4): a merge copy is blanked only where its replay put
/// it, and an item a merge compared with keeps its text (its text leaves with
/// the compaction the erase triggers, §9).
List<Object?> redact(Object? ops, {Object? seen, Object? base}) {
  if (ops is! List) return [];
  final Object? baseState = base is Map ? base['state'] : null;
  final Object? baseSpace = baseState is Map ? baseState['space'] : null;
  final Json? checkpoint = baseSpace is String
      ? checkpointOf(baseSpace, base)
      : null;
  if (checkpoint != null) seen = checkpoint['seen'];
  Object? normalized;
  try {
    // Integral doubles (1.0) count as integers, as everywhere (§2).
    normalized = seen is Map ? _normalize(seen, 1) : null;
  } catch (_) {
    normalized = null;
  }
  final seenRanges = <String, List<List<int>>>{
    if (_isSeen(normalized))
      for (final e in (normalized as Map<String, dynamic>).entries)
        e.key: [
          for (final range in e.value as List)
            [(range as List)[0] as int, range[1] as int],
        ],
  };
  final list = List<Object?>.of(ops);
  final valid = [for (final raw in list) _validOp(raw)];
  final merges = _mergeReplay(
    list,
    valid,
    checkpoint ?? {'state': emptyState(''), 'seen': seenRanges},
  );
  bool kept(Json op, String item) => merges.kept.contains('${op['id']} $item');
  // A forget/delete only triggers redaction when replay would apply it: its id
  // must not have been taken by an earlier envelope-valid op (§3 step 2).
  final taken = <String>{};
  final triggers = <bool>[];
  for (var i = 0; i < list.length; i += 1) {
    final envelope = _envelopeOf(list[i]);
    if (envelope == null) {
      triggers.add(false);
      continue;
    }
    // §7.1: an id the checkpoint has seen is not a first occurrence either.
    final first =
        !_inRanges(seenRanges[envelope['device']], envelope['n'] as int) &&
        taken.add(envelope['id'] as String);
    final type = valid[i]?['type'];
    triggers.add(
      first &&
          (type == 'entry.forget' ||
              type == 'diary.delete' ||
              type == 'diary.drop'),
    );
  }
  final forgotten = <String>{};
  final closed = <String>{};
  // "<op id> <day>" pairs named by an effective diary.drop.
  final dropped = <String>{};
  bool named(Json op, Object? day) => dropped.contains('${op['id']} $day');
  final out = List<Object?>.of(list);
  for (var i = list.length - 1; i >= 0; i -= 1) {
    final op = valid[i];
    if (op == null) continue;
    final body = op['body'] as Json;
    final type = op['type'];
    if (triggers[i]) {
      if (type == 'entry.forget') {
        forgotten.add(body['entry'] as String);
      } else if (type == 'diary.delete') {
        closed.add(body['day'] as String);
      } else {
        dropped.add('${body['write']} ${body['day']}');
      }
      continue;
    }
    bool erasedDay(Object? day) =>
        (closed.contains(day) || named(op, day)) && !kept(op, '@$day');
    bool erasedEntry(Object? id) =>
        forgotten.contains(id) && !kept(op, id as String);
    bool blank(Object? day) => erasedDay(day);
    if (type == 'entry.put' && erasedEntry(body['entry'])) {
      out[i] = {...op, 'body': _redactPut(body)};
    } else if (type == 'extract.commit' &&
        (body['puts'] as List).cast<Json>().any(
          (item) => erasedEntry(item['entry']),
        )) {
      out[i] = {
        ...op,
        'body': {
          ...body,
          'puts': [
            for (final item in (body['puts'] as List).cast<Json>())
              erasedEntry(item['entry']) ? _redactPut(item) : item,
          ],
        },
      };
    } else if (type == 'diary.write' && blank(body['day'])) {
      out[i] = {
        ...op,
        'body': {...body, 'text': ''},
      };
    } else if (type == 'import' || type == 'merge') {
      final memory = (body['memory'] as List?)?.cast<Json>();
      final diary = body['diary'] as Json?;
      final diaryEntries = (diary?['entries'] as List?)?.cast<Json>();
      // 11 §10.4: a merged item is erased where replay put it (its own id or
      // `<id>~<op>`) and only where the merge wrote it: a skipped copy is not
      // the Space's item.
      final landed = type == 'merge' ? merges.landed[i] ?? _Landed() : null;
      bool gone(Json entry) {
        final id = entry['id'] as String;
        final at = landed == null ? id : landed.memory[id];
        return at != null && erasedEntry(at);
      }

      bool blankDay(Object? day) =>
          (landed == null || landed.days.contains(day)) && erasedDay(day);
      final touchesMemory = memory?.any(gone) ?? false;
      final touchesDiary =
          diaryEntries?.any((entry) => blankDay(entry['day'])) ?? false;
      if (!touchesMemory && !touchesDiary) continue;
      final next = <String, dynamic>{...body};
      if (memory != null) {
        next['memory'] = [
          for (final entry in memory) gone(entry) ? _redactPut(entry) : entry,
        ];
      }
      if (diaryEntries != null) {
        next['diary'] = {
          ...?diary,
          'entries': [
            for (final entry in diaryEntries)
              blankDay(entry['day'])
                  ? <String, dynamic>{...entry, 'text': ''}
                  : entry,
          ],
        };
      }
      out[i] = {...op, 'body': next};
    }
  }
  return out;
}
