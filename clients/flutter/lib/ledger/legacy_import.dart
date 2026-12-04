import 'dart:convert';
import 'dart:io';

import 'ledger_life.dart' show isSafeInt, maxSafe;
import 'primitives.dart';

// §8 migration: the raw legacy files to one §5.7 `import` body. Each function
// takes the decoded JSON of one file and throws [FormatException] on what the
// legacy loader itself refused; the migration then skips that file's kind.
// Everything else the legacy loader accepted is sanitised into a valid shape:
//
// - Strings anywhere: an unpaired UTF-16 surrogate becomes U+FFFD (§2).
// - Life state and receipts (free-form JSON in the legacy file): a number that
//   is not an integer within ±(2^53-1) is removed from its object or list, an
//   integral double becomes an int, and an object or list that would sit
//   deeper than §2's 32 levels inside the import op is removed. The row
//   itself is kept.
// - Timestamps that parse but fall outside years 0000-9999 are clamped to
//   0000-01-01T00:00:00.000Z or 9999-12-31T23:59:59.999999Z.

typedef _Json = Map<String, dynamic>;

/// The pieces of one `import` op, plus the diary's §7 `local` record.
class LegacyImport {
  const LegacyImport({required this.body, this.diaryLocal});

  /// A §5.7 body: `{memory?, life?, diary?}`, never empty.
  final Map<String, dynamic> body;

  /// `{attempts, state}` from local-diary.json, for `local['diary']`.
  final Map<String, dynamic>? diaryLocal;
}

/// One legacy file of a Space (§8).
abstract interface class LegacySource {
  /// Its content, or null when absent (also when it vanishes while read).
  Future<String?> read();

  /// Deletes it; absent is fine.
  Future<void> delete();
}

class FileLegacySource implements LegacySource {
  FileLegacySource(this.file);
  final File file;

  @override
  Future<String?> read() async {
    try {
      return utf8.decode(await file.readAsBytes());
    } on PathNotFoundException {
      return null;
    }
  }

  @override
  Future<void> delete() async {
    try {
      await file.delete();
    } on PathNotFoundException {
      // Already gone.
    }
  }
}

/// The three legacy files of one Space (§8).
class LedgerLegacy {
  const LedgerLegacy({this.memory, this.life, this.diary});

  /// `local_memory.json`, `local-life-v2.json` and `local-diary.json` in
  /// [directory].
  factory LedgerLegacy.files(Directory directory) => LedgerLegacy(
    memory: FileLegacySource(File('${directory.path}/local_memory.json')),
    life: FileLegacySource(File('${directory.path}/local-life-v2.json')),
    diary: FileLegacySource(File('${directory.path}/local-diary.json')),
  );

  final LegacySource? memory, life, diary;
}

/// Null when every file is absent. Throws [FormatException] when any is
/// one the legacy loader refused.
LegacyImport? buildLegacyImport({String? memory, String? life, String? diary}) {
  if (memory == null && life == null && diary == null) return null;
  final body = <String, dynamic>{};
  _Json? diaryLocal;
  if (memory != null) body['memory'] = importMemory(_decode(memory));
  if (life != null) body['life'] = importLife(_decode(life));
  if (diary != null) {
    final converted = importDiary(_decode(diary));
    body['diary'] = converted.diary;
    diaryLocal = converted.local;
  }
  return LegacyImport(body: body, diaryLocal: diaryLocal);
}

Object? _decode(String raw) => jsonDecode(raw);

Never _bad(String what) => throw FormatException('legacy_$what');

/// [s] with every unpaired UTF-16 surrogate replaced by U+FFFD.
String wellFormed(String s) {
  StringBuffer? out;
  for (var i = 0; i < s.length; i += 1) {
    final unit = s.codeUnitAt(i);
    final high = unit >= 0xd800 && unit <= 0xdbff;
    final paired =
        high &&
        i + 1 < s.length &&
        s.codeUnitAt(i + 1) >= 0xdc00 &&
        s.codeUnitAt(i + 1) <= 0xdfff;
    if (paired) {
      out?.writeCharCode(unit);
      out?.writeCharCode(s.codeUnitAt(i + 1));
      i += 1;
    } else if (high || (unit >= 0xdc00 && unit <= 0xdfff)) {
      (out ??= StringBuffer(s.substring(0, i))).writeCharCode(0xfffd);
    } else {
      out?.writeCharCode(unit);
    }
  }
  return out?.toString() ?? s;
}

const _removed = Object();

/// [value] within the §2 value domain, as a fresh copy; [depth] is the level
/// [value] will have in the import op (the envelope is 1). See the header.
Object? _sanitize(Object? value, int depth) {
  if (value == null || value is bool) return value;
  if (value is String) return wellFormed(value);
  if (value is int) return isSafeInt(value) ? value : _removed;
  if (value is double) {
    return value.isFinite &&
            value == value.truncateToDouble() &&
            value.abs() <= maxSafe
        ? value.toInt()
        : _removed;
  }
  if ((value is! Map && value is! List) || depth > 32) return _removed;
  if (value is Map) {
    final out = <String, dynamic>{};
    for (final e in value.entries) {
      final item = _sanitize(e.value, depth + 1);
      if (!identical(item, _removed)) out[wellFormed('${e.key}')] = item;
    }
    return out;
  }
  return <dynamic>[
    for (final item in value as List)
      if (_sanitize(item, depth + 1) case final kept
          when !identical(kept, _removed))
        kept,
  ];
}

final _earliest = DateTime.utc(0);
final _latest = DateTime.utc(9999, 12, 31, 23, 59, 59, 999, 999);

/// A §2 timestamp for the same instant. A value already in the §2 shape is
/// kept verbatim (§2: stored as is); one outside years 0000-9999 is clamped;
/// one without a zone is read as UTC, whatever the device's zone (§8).
/// Throws only for what [DateTime.tryParse] refuses, as the legacy loaders.
String legacyTimestamp(Object? value) {
  if (value is! String) _bad('timestamp');
  if (isTimestamp(value)) return value;
  var parsed = DateTime.tryParse(value);
  if (parsed == null) _bad('timestamp');
  if (!parsed.isUtc) {
    // Parsed again with a zone: a local parse may shift a time that does
    // not exist in the device's zone.
    final time = value.contains('T') || value.contains(' ');
    parsed =
        DateTime.tryParse(time ? '${value}Z' : '${value}T00Z') ??
        DateTime.utc(
          parsed.year,
          parsed.month,
          parsed.day,
          parsed.hour,
          parsed.minute,
          parsed.second,
          parsed.millisecond,
          parsed.microsecond,
        );
  }
  return formatTimestamp(
    parsed.isBefore(_earliest)
        ? _earliest
        : parsed.isAfter(_latest)
        ? _latest
        : parsed,
  );
}

/// UTC, milliseconds, or microseconds when the instant has them.
String formatTimestamp(DateTime time) {
  final t = time.toUtc();
  String pad(int v, int width) => v.toString().padLeft(width, '0');
  final fraction = t.microsecond == 0
      ? pad(t.millisecond, 3)
      : pad(t.millisecond * 1000 + t.microsecond, 6);
  return '${pad(t.year, 4)}-${pad(t.month, 2)}-${pad(t.day, 2)}T'
      '${pad(t.hour, 2)}:${pad(t.minute, 2)}:${pad(t.second, 2)}.${fraction}Z';
}

/// [value] made unique among [used] with a `~<n>` suffix, and recorded.
String _unique(String value, Set<String> used) {
  var out = value;
  for (var n = 2; !used.add(out); n += 1) {
    out = '$value~$n';
  }
  return out;
}

/// local_memory.json (schema 1), every row including tombstones, with the
/// legacy LocalMemoryEntry.fromJson and LocalMemoryStore.open checks.
///
/// Legacy rows have no source hashes, so `hashes` is empty (§8 limitation).
/// An observed row cites its message: `evidence: [{ref: source, quote}]`. An
/// explicit or persona row, or one whose source is empty, has no source, and
/// §4 refuses a quote-only evidence item, so it cites the stable synthetic
/// ref `legacy:memory:<id>`: the quote survives, and §6 redaction can still
/// strip it, leaving `{ref}`. A tombstone takes the §5.2 forgotten shape:
/// `deleted: user`, `written_by: user`, no content, no evidence. An id that
/// only differed from another by an unpaired surrogate gets a `~<n>` suffix.
List<Map<String, dynamic>> importMemory(Object? data) {
  if (data is! Map || data['schema_version'] != 1) _bad('memory_schema');
  final rows = data['entries'];
  if (rows is! List) _bad('memory_entries');
  final out = <Map<String, dynamic>>[];
  final ids = <String>{}, used = <String>{};
  var explicitLive = 0;
  for (final row in rows) {
    if (row is! Map) _bad('memory_row');
    final id = row['id'], kind = row['kind'], text = row['text'];
    final quote = row['quote'], origin = row['origin'], source = row['source'];
    final forgottenAt = row['forgottenAt'];
    if (id is! String ||
        kind is! String ||
        text is! String ||
        quote is! String ||
        (origin != null && origin != 'observed') ||
        (source != null && source is! String) ||
        (forgottenAt != null && forgottenAt is! String)) {
      _bad('memory_row');
    }
    final createdAt = row['createdAt'];
    if (createdAt is! String || DateTime.tryParse(createdAt) == null) {
      _bad('memory_row');
    }
    if (forgottenAt != null && DateTime.tryParse(forgottenAt) == null) {
      _bad('memory_row');
    }
    final live = forgottenAt == null;
    if (id.isEmpty ||
        ((source as String?)?.length ?? 0) > 512 ||
        id.length > 256 ||
        !['fact', 'preference'].contains(kind) ||
        text.runes.length > 200 ||
        (live && (text.trim().isEmpty || quote.trim().isEmpty)) ||
        (!live && (text.isNotEmpty || quote.isNotEmpty))) {
      _bad('memory_row');
    }
    if (!ids.add(id)) _bad('memory_duplicate');
    final observed = origin == 'observed';
    if (live && !observed) explicitLive += 1;
    final key = _unique(wellFormed(id), used);
    // An empty source is no source (§8).
    final cited = source;
    final ref = cited == null || cited.isEmpty
        ? 'legacy:memory:$key'
        : wellFormed(cited);
    final created = legacyTimestamp(createdAt);
    out.add(<String, dynamic>{
      'id': key,
      'kind': kind,
      'origin': observed ? 'inferred' : 'stated',
      'written_by': live && observed ? 'model' : 'user',
      'deleted': live ? null : 'user',
      'content': live
          ? <String, dynamic>{'text': wellFormed(text)}
          : <String, dynamic>{},
      'evidence': live
          ? <dynamic>[
              <String, dynamic>{'ref': ref, 'quote': wellFormed(quote)},
            ]
          : <dynamic>[],
      'hashes': <dynamic>[],
      'valid_until': null,
      'created_at': created,
      'updated_at': live ? created : legacyTimestamp(forgottenAt),
    });
  }
  // LocalMemoryStore.explicitLimit: the legacy loader refuses more.
  if (explicitLive > 200) _bad('memory_limit');
  return out;
}

/// local-life-v2.json (schema 2): `{state without the inner receipts,
/// receipts}`. The legacy loader required only `state` and `receipts` to be
/// objects, so the rest is sanitised (see the header), never refused:
/// - `todos`, `ideas`, `goals`: a missing or non-list value is empty; a row
///   that is no object is dropped (the legacy projection could not show it);
///   other rows keep every field. A row without a non-empty string `id` gets
///   `legacy:<collection>:<index>` (with a `~<n>` suffix when a row already
///   has that id), one without an integer `version` >= 1 gets 1. A field
///   readers rely on that holds the wrong type is dropped (see [_typedRow]):
///   one odd value never costs the whole import.
/// - `profile`: exactly `{about, version}`; a non-string `about` is "", a
///   `version` that is no integer >= 0 is 0; extra fields are dropped.
/// - Other state keys, including the inner `receipts`, are dropped.
/// - A receipt that is not `{hash: <64 hex>, result: <object>}` is dropped;
///   extra receipt fields are dropped.
/// [row] without the fields of the wrong type: `title`, `note`, `status`,
/// `success_criteria`, `importance`, `created_at`, `updated_at` must be
/// strings; `due`, `goal_id`, `idea_id` strings or null; `sources`,
/// `provenance_refs` lists; `news_source` an object or null.
Map<String, dynamic> _typedRow(Map<String, dynamic> row) => {
  for (final e in row.entries)
    if (switch (e.key) {
      'title' ||
      'note' ||
      'status' ||
      'success_criteria' ||
      'importance' ||
      'created_at' ||
      'updated_at' => e.value is String,
      'due' || 'goal_id' || 'idea_id' => e.value == null || e.value is String,
      'sources' || 'provenance_refs' => e.value is List,
      'news_source' => e.value == null || e.value is Map,
      _ => true,
    })
      e.key: e.value,
};

Map<String, dynamic> importLife(Object? data) {
  if (data is! Map || data['schema_version'] != 2) _bad('life_schema');
  final rawState = data['state'], rawReceipts = data['receipts'];
  if (rawState is! Map || rawReceipts is! Map) _bad('life_shape');
  // Levels in the op: envelope 1, body 2, life 3, state/receipts 4.
  final state = _sanitize(rawState, 4) as _Json;
  final receipts = _sanitize(rawReceipts, 4) as _Json;
  List<dynamic> list(String key) => state[key] is List ? state[key] : const [];
  bool hasId(Object? row) =>
      row is Map && row['id'] is String && row['id'] != '';
  // A synthesised id never takes one a row already has.
  final used = <String>{
    for (final key in ['todos', 'ideas', 'goals'])
      for (final row in list(key))
        if (hasId(row)) (row as Map)['id'] as String,
  };
  List<dynamic> rows(String key) => [
    for (final (index, row) in list(key).indexed)
      if (row is Map)
        <String, dynamic>{
          ..._typedRow(row.cast<String, dynamic>()),
          if (!hasId(row)) 'id': _unique('legacy:$key:$index', used),
          if (row['version'] is! int || (row['version'] as int) < 1)
            'version': 1,
        },
  ];

  final profile = state['profile'] is Map ? state['profile'] as Map : const {};
  final about = profile['about'], version = profile['version'];
  final hash = RegExp(r'^[0-9a-f]{64}$');
  return <String, dynamic>{
    'state': <String, dynamic>{
      'todos': rows('todos'),
      'ideas': rows('ideas'),
      'goals': rows('goals'),
      'profile': <String, dynamic>{
        'about': about is String ? about : '',
        'version': version is int && version >= 0 ? version : 0,
      },
    },
    'receipts': <String, dynamic>{
      for (final e in receipts.entries)
        if (e.value case {
          'hash': final String h,
          'result': final Map r,
        } when hash.hasMatch(h))
          e.key: <String, dynamic>{'hash': h, 'result': r},
    },
  };
}

/// The legacy day spellings (§8), the whole string: `YYYY-MM-DD` or
/// `YYYYMMDD`, optionally followed by `T` or a space and a time.
final _legacyDay = RegExp(
  r'^(\d{4}-\d{2}-\d{2}|\d{8})'
  r'(?:[T ]\d{2}(?::?\d{2}(?::?\d{2}(?:[.,]\d+)?)?)?'
  r'(?:[Zz]|[+-]\d{2}(?::?\d{2})?)?)?$',
);

/// A legacy day as a §2 calendar day, taken from the text only; null for
/// any other spelling or no calendar day.
String? _canonicalDay(String day) {
  final date = _legacyDay.firstMatch(day)?[1];
  if (date == null) return null;
  final canonical = date.length == 10
      ? date
      : '${date.substring(0, 4)}-${date.substring(4, 6)}-${date.substring(6)}';
  return isDay(canonical) ? canonical : null;
}

/// A diary source that can never be in the material: the legacy reconcile
/// dropped an entry citing an empty or non-string source, and still does.
const legacyMissingSource = 'legacy:missing';

/// local-diary.json (schema 1). Rows the legacy loader skipped are skipped;
/// every row it kept is imported, sanitised:
/// - `day` becomes its canonical calendar day (a row outside years 0000-9999
///   or with another day spelling is dropped). Of several rows for one day
///   the first in the file is kept: the legacy writer could not produce that
///   shape.
/// - An empty id, one already taken, or another day's `diary:<day>` becomes
///   `diary:<own day>` (with a `~<n>` suffix if even that is taken).
/// - A source that is no non-empty string becomes [legacyMissingSource];
///   `mood` is kept only when a string, `generated_at` only when it parses;
///   other fields are dropped.
/// A day both written and deleted is closed: the user's deletion is final.
/// Deleted days are canonicalised the same way. `attempts` and `state` go to
/// local.
({Map<String, dynamic> diary, Map<String, dynamic> local}) importDiary(
  Object? data,
) {
  if (data is! Map || data['schema_version'] != 1) _bad('diary_schema');
  final rows = data['entries'];
  final deleted = data['deleted'] ?? const [];
  final attempts = data['attempts'] ?? const {};
  final state = data['state'];
  if (rows is! List ||
      deleted is! List ||
      attempts is! Map ||
      (state != null && state is! String)) {
    _bad('diary_shape');
  }
  final closed = <String, dynamic>{};
  for (final day in deleted) {
    if (day is! String) _bad('diary_deleted');
    final canonical = _canonicalDay(day);
    // A legacy day that is no calendar day never matched a row; skip it.
    if (canonical != null) closed[canonical] = true;
  }
  final entries = <Map<String, dynamic>>[];
  final days = <String>{}, used = <String>{};
  for (final row in rows) {
    // The legacy loader's filter.
    if (row is! Map ||
        row['id'] is! String ||
        row['day'] is! String ||
        row['text'] is! String ||
        row['sources'] is! List) {
      continue;
    }
    // Any other day spelling is skipped (§8).
    final day = _canonicalDay(row['day'] as String);
    if (day == null || closed.containsKey(day) || !days.add(day)) continue;
    final given = wellFormed(row['id'] as String);
    final otherDay =
        given.startsWith('diary:') &&
        given != 'diary:$day' &&
        isDay(given.substring(6));
    final id = given.isEmpty || used.contains(given) || otherDay
        ? _unique('diary:$day', used)
        : _unique(given, used);
    final mood = row['mood'], generated = row['generated_at'];
    final generatedAt =
        generated is String && DateTime.tryParse(generated) != null
        ? legacyTimestamp(generated)
        : null;
    entries.add(<String, dynamic>{
      'id': id,
      'day': day,
      'text': wellFormed(row['text'] as String),
      'mood': ?(mood is String ? wellFormed(mood) : null),
      'sources': <dynamic>[
        for (final source in row['sources'] as List)
          source is String && source.isNotEmpty
              ? wellFormed(source)
              : legacyMissingSource,
      ],
      'generated_at': ?generatedAt,
    });
  }
  final keptAttempts = <String, dynamic>{};
  attempts.forEach((day, value) {
    if (value is! Map) _bad('diary_attempts');
    // The legacy loader keeps an attempt only when both fields parse.
    if (day is String &&
        value['count'] is int &&
        DateTime.tryParse('${value['at']}') != null) {
      keptAttempts[day] = <String, dynamic>{
        'count': value['count'],
        'at': '${value['at']}',
      };
    }
  });
  return (
    diary: <String, dynamic>{'entries': entries, 'closed': closed},
    local: <String, dynamic>{'attempts': keptAttempts, 'state': state},
  );
}
