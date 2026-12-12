import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../context/evidence_source.dart';
import '../ledger/replay.dart' show Json;
import '../protocol/request_id.dart';
import 'op_log.dart';

// space-source-sync §1.2–1.3: the `sources` log. This phone sends what the
// user said to NearSide, the calendar and reminders, and the photo days, so the
// Space's owner computer can work them up; that computer reads it
// (runtime/src/ledger-v2/sources-log.ts) and nothing here reads it back.
// Memory, the diary and items already travel in the ledger.

/// The phone sources this log sends, and the kind each becomes there.
const sourceKinds = {'chat': 'im', 'calendar': 'calendar', 'photos': 'photo'};

/// Ops one round sends at most; a first backfill of the window takes several.
const sourcesRoundOps = 300;

/// Longest fact text, in UTF-16 code units (the desktop's string length).
const sourceTextMax = 4000;

/// Reads the sources at [at]: a list per source that answered, null for one
/// not ready, failed or too slow (its records are never taken for deleted).
typedef SourcesRead =
    Future<Map<String, List<Map<String, dynamic>>?>> Function(DateTime at);

/// The registered phone sources, 10 s each.
Future<Map<String, List<Map<String, dynamic>>?>> readPhoneSources(
  DateTime at,
) => EvidenceHub.readSources(
  EvidenceHub.localSources,
  at,
  only: sourceKinds.keys.toSet(),
  timeout: const Duration(seconds: 10),
);

String sourceVersion(String text) =>
    sha256.convert(utf8.encode(text)).toString().substring(0, 16);

String _iso(DateTime t) => t.toUtc().toIso8601String();

/// [text] cut to [sourceTextMax], never between a surrogate pair.
String _capped(String text) {
  if (text.length <= sourceTextMax) return text;
  var end = sourceTextMax;
  final last = text.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) end -= 1;
  return text.substring(0, end);
}

final _sourceId = RegExp(r'^(chat|calendar|photos)-[0-9]{1,16}$');
bool _isText(Object? v, [int max = 512]) =>
    v is String && v.isNotEmpty && v.length <= max;
bool _isTime(Object? v) => v is String && DateTime.tryParse(v) != null;

class SourcesSyncModel implements LogModel, WritesNoSnapshot, WithdrawsOps {
  SourcesSyncModel({
    required this.read,
    bool Function()? canSend,
    Json? state,
    DateTime Function()? now,
    String Function()? newId,
  }) : canSend = canSend ?? _always,
       now = now ?? DateTime.now,
       newId = newId ?? requestId {
    final saved = state ?? const <String, dynamic>{};
    _grants = {
      for (final e in ((saved['grants'] as Map?) ?? const {}).entries)
        e.key as String: Map<String, dynamic>.from(e.value as Map),
    };
    _sent = {
      for (final e in ((saved['sent'] as Map?) ?? const {}).entries)
        e.key as String: Map<String, dynamic>.from(e.value as Map),
    };
  }

  final SourcesRead read;

  /// Whether a computer is there to take new records (space-source-sync
  /// §1.3): without one, the phone's raw sources stay on it. Deletes still
  /// go, for what an earlier computer was sent.
  final bool Function() canSend;
  static bool _always() => true;
  final DateTime Function() now;
  final String Function() newId;

  /// Per source: `{id, revision}` of the grant sent.
  late Map<String, Json> _grants;

  /// Per resource (the evidence id): `{source, version, at, op}`, `at` the
  /// record's time in epoch milliseconds, `op` the id of the op that sent
  /// it. While that op is not yet taken by the hub, `prev` keeps the entry
  /// it replaced, so withdrawing it leaves the version the computer has to
  /// delete later.
  late Map<String, Json> _sent;

  /// The last round stopped at [sourcesRoundOps] with records left over.
  bool more = false;

  @override
  Json get state => {'grants': _grants, 'sent': _sent};

  @override
  Future<List<Json>> changes() async {
    final at = now();
    final from = at.subtract(EvidenceHub.localWindow).millisecondsSinceEpoch;
    final to = at.add(EvidenceHub.localWindow).millisecondsSinceEpoch;
    final read = await this.read(at);
    // Out of the window: dropped quietly, the computer keeps 30 days itself.
    _sent.removeWhere(
      (_, s) => (s['at'] as int) < from || s['at'] as int >= to,
    );

    final deletes = <Json>[];
    final facts = <(Map<String, dynamic>, String)>[];
    for (final MapEntry(key: source, value: rows) in read.entries) {
      // A source that did not answer says nothing about what was deleted.
      if (rows == null || !sourceKinds.containsKey(source)) continue;
      // Nor does the part of one it read short: what it did read still
      // goes, new or changed.
      final missed = partialRead[rows];
      final here = <String>{};
      for (final row in rows) {
        final id = row['evidence_id'] as String;
        here.add(id);
        final text = _capped(row['text'] as String);
        final sent = _sent[id];
        if (sent == null || sent['version'] != sourceVersion(text)) {
          facts.add((row, source));
        }
      }
      final grant = _grants[source];
      for (final MapEntry(key: id, value: sent) in _sent.entries) {
        if ((missed == null || !missed(id)) &&
            sent['source'] == source &&
            !here.contains(id) &&
            grant != null) {
          deletes.add({
            'id': newId(),
            'type': 'source.delete_fact',
            'source_id': grant['id'],
            'resource_id': id,
          });
        }
      }
    }
    // Newest first: what the user just said matters before a backfill.
    facts.sort(
      (a, b) =>
          (b.$1['created_at'] as int).compareTo(a.$1['created_at'] as int),
    );
    final out = <Json>[...deletes.take(sourcesRoundOps)];
    for (final op in out) {
      _sent.remove(op['resource_id']);
    }
    more = deletes.length > sourcesRoundOps;
    if (!canSend()) return out;
    for (final (row, source) in facts) {
      final grant = _grants[source];
      if (out.length + (grant == null ? 2 : 1) > sourcesRoundOps) {
        more = true;
        break;
      }
      if (grant == null) out.add(_grant(source, at));
      out.add(_fact(row, source, at));
    }
    return out;
  }

  Json _grant(String source, DateTime at) {
    final grant = {'id': '$source-${at.millisecondsSinceEpoch}', 'revision': 1};
    _grants[source] = grant;
    return {
      'id': newId(),
      'type': 'source.grant',
      'source_id': grant['id'],
      'revision': grant['revision'],
    };
  }

  Json _fact(Map<String, dynamic> row, String source, DateTime at) {
    final grant = _grants[source]!;
    final id = row['evidence_id'] as String;
    final created = row['created_at'] as int;
    final text = _capped(row['text'] as String);
    final version = sourceVersion(text);
    final before = _sent[id], opId = newId();
    _sent[id] = {
      'source': source,
      'version': version,
      'at': created,
      'op': opId,
      'prev': ?before,
    };
    final time = DateTime.fromMillisecondsSinceEpoch(created, isUtc: true);
    final future = time.isAfter(at);
    return {
      'id': opId,
      'type': 'source.fact',
      'source_id': grant['id'],
      'grant_revision': grant['revision'],
      'resource_id': id,
      'source_version': version,
      'source_kind': sourceKinds[source],
      'group': '${row['chat'] ?? source}',
      'text': text,
      'relation': row['relation'] == 'self' ? 'self' : 'unknown',
      // The computer refuses times ahead of its clock; a planned event keeps
      // its own in `event_at`.
      'occurred_at': _iso(future ? at : time),
      'fetched_at': _iso(at),
      if (future) 'event_at': _iso(time),
    };
  }

  /// With no computer left, a fact or grant still queued stays on the phone;
  /// deletes go on.
  @override
  bool withdraws(Json op) =>
      !canSend() &&
      (op['type'] == 'source.fact' || op['type'] == 'source.grant');

  /// Taken for unsent again, so a later computer is sent them anew; a record
  /// sent before keeps the version the hub took. Newest first, so each
  /// withdrawn version gives way to the one before it.
  @override
  void withdrawn(List<Json> ops) {
    for (final op in ops.reversed) {
      if (op['type'] == 'source.grant') {
        _grants.removeWhere((_, g) => g['id'] == op['source_id']);
      } else if (op['type'] == 'source.fact') {
        final id = op['resource_id'] as String;
        final sent = _sent[id];
        if (sent == null) continue;
        if (!sent.containsKey('op')) {
          // Written before entries named their op: whether an earlier
          // version went out is unknown, so the record stays tracked (a
          // later delete still goes; one too many does no harm) and is sent
          // again whole to the next computer.
          if (sent['version'] == op['source_version']) sent['version'] = null;
          continue;
        }
        if (sent['op'] != op['id']) continue;
        if (sent['prev'] case final Map prev) {
          _sent[id] = Map<String, dynamic>.from(prev);
        } else {
          _sent.remove(id);
        }
      }
    }
  }

  @override
  void sent(List<Json> ops) {
    for (final op in ops) {
      if (op['type'] != 'source.fact') continue;
      // That op's own entry, wherever it is in the chain of unsent ones: what
      // it replaced is no longer needed.
      for (
        Map? entry = _sent[op['resource_id']];
        entry != null;
        entry = entry['prev'] as Map?
      ) {
        if (entry['op'] == op['id']) {
          entry.remove('prev');
          break;
        }
      }
    }
  }

  /// Nothing here reads the log back: the computer works it up, and another
  /// phone's sources are its own.
  @override
  Future<void> apply(List<LoggedOp> ops) async {}

  @override
  Json snapshot() => const {};

  @override
  Future<void> restore(Json snapshot) async {}

  /// A delete's text leaves the hub with the next snapshot, which only the
  /// computer can write: it holds the log's state, this phone none of it
  /// (runtime SourcesLogModel.erasesForeign). One from here would be empty
  /// and drop every fact still in the history.
  @override
  bool erases(Json op) => false;

  @override
  bool valid(Json op) {
    if (!_isText(op['id'], 128) ||
        op['source_id'] is! String ||
        !_sourceId.hasMatch(op['source_id'] as String)) {
      return false;
    }
    switch (op['type']) {
      case 'source.grant':
        return op['revision'] is int;
      case 'source.fact':
        return op['grant_revision'] is int &&
            _isText(op['resource_id']) &&
            _isText(op['source_version'], 64) &&
            sourceKinds.values.contains(op['source_kind']) &&
            _isText(op['group']) &&
            _isText(op['text'], sourceTextMax) &&
            (op['relation'] == 'self' || op['relation'] == 'unknown') &&
            _isTime(op['occurred_at']) &&
            _isTime(op['fetched_at']) &&
            (op['event_at'] == null || _isTime(op['event_at']));
      case 'source.delete_fact':
        return _isText(op['resource_id']);
      case 'source.delete_source':
        return true;
    }
    return false;
  }
}
