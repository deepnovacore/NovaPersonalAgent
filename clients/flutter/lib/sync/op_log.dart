import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

import '../ledger/replay.dart' show Json;
import '../ledger/sync.dart';
import 'hub_client.dart' show HubFailure;

// 14-conversation-sync-spec.md: one engine for the `conversations` and
// `settings` hub logs. Devices turn local changes into ops, seal them into
// records like the ledger's (11 §1), and apply every op in hub order. What the
// ops mean is the [LogModel]'s. Mirrors runtime/src/ledger-v2/op-log.ts.

/// One confirmed op in hub order; [own] when this device wrote it.
typedef LoggedOp = ({Json op, String from, bool own});

/// What a log holds. The engine persists [state] beside its own fields.
abstract interface class LogModel {
  /// The model part of the engine file.
  Json get state;

  /// Ops for local changes since the last call, without `n` and `at`; the
  /// model records them as sent.
  Future<List<Json>> changes();

  /// Confirmed ops in hub order. Unknown or stale ops are ignored.
  Future<void> apply(List<LoggedOp> ops);

  /// The formal state at the engine's cursor (14 §6).
  Json snapshot();

  /// Replaces the formal state with a snapshot's; local unconfirmed changes
  /// stay.
  Future<void> restore(Json snapshot);

  /// Whether a confirmed own op removed content that must leave the hub
  /// (14 §6).
  bool erases(Json op);

  /// Whether [op] has the shape this log accepts.
  bool valid(Json op);
}

/// A model that holds none of its log's state (it only writes ops others
/// read): its snapshot would replace the hub's history with nothing, so this
/// device never writes one, owner or not.
abstract interface class WritesNoSnapshot {}

/// A model whose queued ops may stop being fit to send before they go out
/// (the `sources` log once no computer is left in the Space): each round,
/// those still unsent are taken out of the queue and handed back.
abstract interface class WithdrawsOps {
  bool withdraws(Json op);

  /// [ops] will not go out; the model may write them again later.
  void withdrawn(List<Json> ops);

  /// The hub took [ops]: they can no longer be withdrawn.
  void sent(List<Json> ops);
}

/// A model told of own ops a restored snapshot already holds: confirmed, but
/// never read back one by one.
abstract interface class SettlesOwnOps {
  void settled(List<Json> ops);
}

/// A model told, once when the engine opens, of own ops written and not read
/// back yet (pending and outbox).
abstract interface class SeesOwnOpsInFlight {
  void inFlight(List<Json> ops);
}

class OpLogOptions {
  const OpLogOptions({
    required this.identity,
    required this.save,
    this.maxEntryBytes = 64 * 1024,
    this.owner = false,
    this.ownerNow,
    this.snapshotEvery = 512,
    this.snapshotBytes = 1024 * 1024,
    this.pageSize = 100,
    this.version = 1,
  });
  final SyncIdentity identity;
  final void Function(Json file) save;
  final int maxEntryBytes;

  /// Background-work owner: writes the periodic snapshot.
  final bool owner;

  /// The owner as of now (S7), read each round; wins over [owner].
  final bool Function()? ownerNow;
  final int snapshotEvery;
  final int snapshotBytes;
  final int pageSize;

  /// Highest plaintext `v` understood.
  final int version;

  /// The largest op, as UTF-8 JSON, that always fits one record: models
  /// split longer content (14 §2.2).
  int get opBudget => (maxEntryBytes - 2048) * 3 ~/ 4;
}

/// Why a round stopped short; the log stays as it was and retries later.
class OpLogStop implements Exception {
  const OpLogStop(this.reason);

  /// `newer` (update the app), `missing_key`, `unverified`, `hub_reset`,
  /// `capacity`.
  final String reason;
  @override
  String toString() => 'OpLogStop($reason)';
}

String _entryAd(Json e) =>
    '${e['space']}|${e['from']}|${e['epoch']}|${e['id']}';
String _snapshotAd(Json s, int k) =>
    '${s['space']}|${s['from']}|${s['epoch']}|snapshot-${s['snapshotSeq']}|$k';
final _recordId = RegExp(r'^r-([1-9][0-9]*)$');

int _utf8Length(String text) => utf8.encode(text).length;

/// Cuts [text] on code point boundaries into pieces whose sealed form fits
/// [limit] bytes as measured by [fits].
List<String> cutText(String text, bool Function(String piece) fits) {
  final out = <String>[];
  final runes = text.runes.toList();
  var start = 0;
  var size = runes.length;
  while (start < runes.length) {
    var end = start + size > runes.length ? runes.length : start + size;
    while (end > start + 1 &&
        !fits(String.fromCharCodes(runes.sublist(start, end)))) {
      end = start + ((end - start) * 0.8).floor().clamp(1, end - start - 1);
    }
    out.add(String.fromCharCodes(runes.sublist(start, end)));
    size = end - start;
    start = end;
  }
  return out;
}

class OpLog {
  OpLog._(this.name, this.space, this.model, this.options, this._file);

  /// [file] is the saved engine file, or null for a new one.
  static OpLog open({
    required String name,
    required String space,
    required LogModel model,
    required OpLogOptions options,
    Json? file,
  }) {
    final f =
        file ??
        <String, dynamic>{
          'v': 1,
          'log': name,
          'space': space,
          'cursor': 0,
          't': 0,
          'n': 0,
          'applied': <String, dynamic>{},
          'outbox': <dynamic>[],
          'pending': <dynamic>[],
          'compact': false,
        };
    if (f['log'] != name || f['space'] != space) {
      throw StateError('foreign_log_file');
    }
    if (model case final SeesOwnOpsInFlight m) {
      m.inFlight([
        for (final op in [
          ...f['pending'] as List,
          for (final r in f['outbox'] as List) ...((r as Map)['ops'] as List),
        ])
          Map<String, dynamic>.from(op as Map),
      ]);
    }
    return OpLog._(name, space, model, options, f);
  }

  final String name, space;
  final LogModel model;
  final OpLogOptions options;
  final Json _file;
  Future<void> _tail = Future.value();

  SyncIdentity get _identity => options.identity;
  int get cursor => _file['cursor'] as int;
  List get _outbox => _file['outbox'] as List;
  List get _pending => _file['pending'] as List;
  Map get _applied => _file['applied'] as Map;

  /// Whether local changes are waiting to reach the hub.
  bool get hasUnsent => _outbox.isNotEmpty || _pending.isNotEmpty;

  Json get file => {..._file, 'model': model.state};

  void _save() => options.save(file);

  /// Saves the file with the model's state, for a model that queues ops of
  /// its own between rounds. It waits for a running round: mid-round the
  /// model may hold ops already handed over but not yet in the file, or
  /// applied ops whose cursor is not yet committed.
  Future<void> persist() => _exclusive(() async {
    if (!closed) _save();
  });

  /// Set when another log took over this file: saves already queued by
  /// [persist] are dropped.
  bool closed = false;

  /// The hub refused this device's snapshots of this log
  /// (snapshot_not_allowed): no more tries in this process.
  bool _snapshotRefused = false;

  Future<T> _exclusive<T>(Future<T> Function() run) {
    final result = _tail.then((_) => run());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// One round (14 §5).
  /// A round of this log completed in this process: the model holds what
  /// the hub had then, not just the engine file.
  bool caughtUp = false;

  Future<void> sync(Hub hub) => _exclusive(() async {
    final status = await hub.status();
    if (status.lastSeq < cursor) throw const OpLogStop('hub_reset');
    final hubT = status.maxT[_identity.device] ?? 0;
    if (hubT > (_file['t'] as int)) _file['t'] = hubT;
    await _pull(hub);
    await _collect();
    await _send(hub);
    await _pull(hub);
    caughtUp = true;
    await _maybeSnapshot(hub);
  });

  /// Pull only, e.g. to show another device's messages sooner.
  Future<void> pull(Hub hub) => _exclusive(() => _pull(hub));

  // ---- receive ----

  Future<void> _pull(Hub hub) async {
    var after = cursor;
    if (after == 0 && await hub.getSnapshot() != null) {
      await _restore(hub);
      after = cursor;
    }
    for (;;) {
      final page = await hub.read(after, options.pageSize);
      if (page == null) {
        // The hub compacted past the cursor, so its snapshot must be newer
        // than it (as in SyncLedger).
        await _restore(hub, past: after);
        after = cursor;
        continue;
      }
      if (page.lastSeq < after) throw const OpLogStop('hub_reset');
      final batch = <LoggedOp>[];
      // Counters and read-back records change only once the model took the
      // ops; a failed apply reads them again next round.
      final applied = Map<String, dynamic>.from(_applied);
      final readBack = <int>{};
      var reached = after;
      try {
        for (final item in page.entries) {
          if (item.seq <= reached) throw const OpLogStop('hub_reset');
          batch.addAll(_expand(item.entry, applied, readBack));
          reached = item.seq;
        }
      } on OpLogStop {
        await _commit(batch, reached, applied, readBack);
        rethrow;
      }
      await _commit(batch, reached, applied, readBack);
      after = reached;
      if (!page.hasMore || page.entries.isEmpty) return;
    }
  }

  Future<void> _commit(
    List<LoggedOp> ops,
    int reached,
    Map<String, dynamic> applied,
    Set<int> readBack,
  ) async {
    if (ops.isNotEmpty) await model.apply(ops);
    _file['applied'] = applied;
    _outbox.removeWhere((r) => readBack.contains((r as Map)['t']));
    for (final o in ops) {
      if (o.own && model.erases(o.op)) _file['compact'] = true;
    }
    if (reached != cursor || ops.isNotEmpty) {
      _file['cursor'] = reached;
      _save();
    }
  }

  /// The new ops of one record, counted in [applied]; own records read back
  /// go to [readBack].
  List<LoggedOp> _expand(Json entry, Map applied, Set<int> readBack) {
    final from = entry['from'];
    final id = entry['id'];
    final epoch = entry['epoch'];
    if (entry['space'] != space ||
        from is! String ||
        id is! String ||
        epoch is! int ||
        entry['body'] is! String ||
        entry['sig'] is! String) {
      return const [];
    }
    // A sender this device's chain does not know yet (it just joined): stop
    // here and read it again once the chain is refreshed. A known sender's
    // bad signature never gets better, so it is passed over.
    if (!_identity.knows(from)) throw const OpLogStop('unverified');
    if (!_identity.verify(entry)) return const [];
    final own = from == _identity.device;
    if (own) {
      final t = int.tryParse(_recordId.firstMatch(id)?.group(1) ?? '');
      if (t != null) readBack.add(t);
    }
    final String? plain;
    try {
      plain = _identity.open(epoch, _entryAd(entry), entry['body'] as String);
    } on MissingKey {
      throw const OpLogStop('missing_key');
    }
    if (plain == null) return const [];
    Object? value;
    try {
      value = jsonDecode(plain);
    } catch (_) {
      return const [];
    }
    if (value is! Map || value['v'] is! int) return const [];
    if ((value['v'] as int) > options.version) {
      throw const OpLogStop('newer');
    }
    if (value['v'] != 1 || value['log'] != name || value['ops'] is! List) {
      return const [];
    }
    final out = <LoggedOp>[];
    var last = (applied[from] as int?) ?? 0;
    for (final raw in value['ops'] as List) {
      if (raw is! Map) continue;
      final op = Map<String, dynamic>.from(raw);
      final n = op['n'];
      if (n is! int || n <= last || op['at'] is! String || !model.valid(op)) {
        continue;
      }
      last = n;
      out.add((op: op, from: from, own: own));
    }
    applied[from] = last;
    return out;
  }

  // ---- send ----

  Future<void> _collect() async {
    final ops = await model.changes();
    _withdraw();
    if (ops.isEmpty) return;
    final at = DateTime.now().toUtc().toIso8601String();
    // Never below what the hub already holds from this device (a restored
    // file must not reuse op numbers).
    var n = _file['n'] as int;
    final seen = (_applied[_identity.device] as int?) ?? 0;
    if (seen > n) n = seen;
    for (final op in ops) {
      n += 1;
      _pending.add({...op, 'n': n, 'at': at});
    }
    _file['n'] = n;
    _save();
  }

  /// Takes what the model withdraws out of the pending ops and the records
  /// the hub has not taken; the rest keeps its order and is sealed again.
  void _withdraw() {
    final Object model = this.model;
    if (model is! WithdrawsOps) return;
    bool out(Object? op) =>
        model.withdraws(Map<String, dynamic>.from(op as Map));
    final unsent = [
      for (final r in _outbox)
        if ((r as Map)['sent'] != true) r,
    ];
    if (!_pending.any(out) && !unsent.any((r) => (r['ops'] as List).any(out))) {
      return;
    }
    _reseal();
    final gone = [
      for (final op in _pending)
        if (out(op)) Map<String, dynamic>.from(op as Map),
    ];
    _pending.removeWhere(out);
    model.withdrawn(gone);
    _save();
  }

  Json _entry(int t, List ops) {
    final epoch = _identity.epoch();
    final base = <String, dynamic>{
      'v': 1,
      'space': space,
      'id': 'r-$t',
      'from': _identity.device,
      'epoch': epoch,
      'body': '',
    };
    base['body'] = _identity.seal(
      epoch,
      _entryAd(base),
      jsonEncode({'v': 1, 'log': name, 'ops': ops}),
    );
    return {...base, 'sig': _identity.sign(base)};
  }

  bool _fits(Json entry) =>
      _utf8Length(jsonEncode(entry)) <= options.maxEntryBytes;

  /// Seals the longest run of pending ops that fits one record: estimated
  /// from the empty record, then checked.
  void _seal() {
    final t = (_file['t'] as int) + 1;
    final empty = _utf8Length(jsonEncode(_entry(t, const [])));
    var plain = 0, take = 0;
    while (take < _pending.length) {
      final size = _utf8Length(jsonEncode(_pending[take])) + 1;
      if (take > 0 &&
          empty + ((plain + size) * 4 + 2) ~/ 3 + 64 > options.maxEntryBytes) {
        break;
      }
      plain += size;
      take += 1;
    }
    var entry = _entry(t, _pending.sublist(0, take));
    while (!_fits(entry) && take > 1) {
      take -= 1;
      entry = _entry(t, _pending.sublist(0, take));
    }
    if (!_fits(entry)) throw StateError('op_too_large');
    _outbox.add({
      't': t,
      'entry': entry,
      'ops': [for (final op in _pending.sublist(0, take)) op],
      'sent': false,
    });
    _pending.removeRange(0, take);
    _file['t'] = t;
    _save();
  }

  /// Records the hub has not taken are sealed again under a new `t` (new
  /// epoch, or `t` behind the hub).
  void _reseal() {
    final unsent = [
      for (final r in _outbox)
        if ((r as Map)['sent'] != true) r,
    ];
    _outbox.removeWhere((r) => (r as Map)['sent'] != true);
    _pending.insertAll(0, [for (final r in unsent) ...(r['ops'] as List)]);
  }

  /// Sends every pending op, one record at a time so one device's records
  /// keep their order. A record stays in the outbox until read back.
  Future<void> _send(Hub hub) async {
    for (;;) {
      Map? record;
      for (final r in _outbox) {
        if ((r as Map)['sent'] != true) {
          record = r;
          break;
        }
      }
      if (record == null) {
        if (_pending.isEmpty) return;
        _seal();
        continue;
      }
      final entry = Map<String, dynamic>.from(record['entry'] as Map);
      if (entry['epoch'] != _identity.epoch()) {
        _reseal();
        continue;
      }
      final result = await hub.append(entry);
      switch (result.status) {
        case 'ok' || 'duplicate' || 'compacted':
          record['sent'] = true;
          if (model case final WithdrawsOps model) {
            model.sent([
              for (final op in record['ops'] as List)
                Map<String, dynamic>.from(op as Map),
            ]);
          }
          _save();
        case 'conflict':
          final status = await hub.status();
          final hubT = status.maxT[_identity.device] ?? 0;
          if (hubT > (_file['t'] as int)) _file['t'] = hubT;
          _reseal();
        case 'capacity':
          throw const OpLogStop('capacity');
        default: // rate: the next round sends the same bytes
          return;
      }
    }
  }

  // ---- snapshots (14 §6) ----

  Future<void> _maybeSnapshot(Hub hub) async {
    if (model is WritesNoSnapshot || _snapshotRefused) return;
    if (_outbox.isNotEmpty || _pending.isNotEmpty) return;
    final compact = _file['compact'] == true;
    final owner = options.ownerNow?.call() ?? options.owner;
    if (!compact && !owner) return;
    final status = await hub.status();
    final tail = status.lastSeq - status.snapshotSeq;
    final periodic =
        owner &&
        (tail > options.snapshotEvery ||
            status.tailBytes > options.snapshotBytes);
    if (!compact && !periodic) return;
    if (status.lastSeq != cursor) return;
    if (cursor == 0 || status.snapshotSeq >= cursor) {
      _file['compact'] = false;
      _save();
      return;
    }
    final epoch = _identity.epoch();
    final head = <String, dynamic>{
      'v': 1,
      'space': space,
      'snapshotSeq': cursor,
      'from': _identity.device,
      'epoch': epoch,
    };
    final text = jsonEncode({
      'v': 1,
      'log': name,
      'seq': cursor,
      'applied': _applied,
      'state': model.snapshot(),
    });
    final parts = <String>[];
    for (final piece in cutText(
      text,
      (p) =>
          _identity.seal(epoch, _snapshotAd(head, 1), p).length <=
          options.maxEntryBytes,
    )) {
      parts.add(
        _identity.seal(epoch, _snapshotAd(head, parts.length + 1), piece),
      );
    }
    final unsigned = {...head, 'parts': parts};
    try {
      await hub.putSnapshot({
        ...unsigned,
        'sig': _identity.signSnapshot(unsigned),
      }, cursor);
    } on HubFailure catch (e) {
      if (e.code != 'snapshot_not_allowed') rethrow;
      // Not this device's to compact (the hub takes a `sources` snapshot from
      // a desktop only): the round goes on, and the device that may compacts.
      _snapshotRefused = true;
      debugPrint('op-log: snapshot_not_allowed log=$name');
    }
    _file['compact'] = false;
    _save();
  }

  /// With [past], the cursor the hub said had expired: a snapshot not past
  /// it would roll this device back.
  Future<void> _restore(Hub hub, {int? past}) async {
    final snapshot = await hub.getSnapshot();
    if (snapshot == null) throw const OpLogStop('bad_snapshot');
    if (snapshot['space'] != space || !_identity.verifySnapshot(snapshot)) {
      throw const OpLogStop('bad_snapshot');
    }
    if (past != null &&
        (snapshot['snapshotSeq'] is! int ||
            snapshot['snapshotSeq'] as int <= past)) {
      throw const OpLogStop('hub_reset');
    }
    final parts = snapshot['parts'];
    final epoch = snapshot['epoch'];
    if (parts is! List || epoch is! int || parts.any((p) => p is! String)) {
      throw const OpLogStop('bad_snapshot');
    }
    final text = StringBuffer();
    for (var k = 0; k < parts.length; k++) {
      final String? plain;
      try {
        plain = _identity.open(
          epoch,
          _snapshotAd(snapshot, k + 1),
          parts[k] as String,
        );
      } on MissingKey {
        throw const OpLogStop('missing_key');
      }
      if (plain == null) throw const OpLogStop('bad_snapshot');
      text.write(plain);
    }
    Object? value;
    try {
      value = jsonDecode(text.toString());
    } on FormatException {
      throw const OpLogStop('bad_snapshot');
    }
    if (value is! Map ||
        value['v'] is! int ||
        value['seq'] is! int ||
        value['seq'] != snapshot['snapshotSeq'] ||
        value['state'] is! Map) {
      throw const OpLogStop('bad_snapshot');
    }
    if ((value['v'] as int) > options.version) throw const OpLogStop('newer');
    final rawApplied = value['applied'];
    if (value['log'] != name ||
        rawApplied is! Map ||
        rawApplied.values.any((n) => n is! int)) {
      throw const OpLogStop('bad_snapshot');
    }
    final applied = Map<String, dynamic>.from(rawApplied);
    await model.restore(Map<String, dynamic>.from(value['state'] as Map));
    // Own ops the snapshot already holds are confirmed.
    final mine = (applied[_identity.device] as int?) ?? 0;
    if (model case final SettlesOwnOps m) {
      m.settled([
        for (final op in [
          ..._pending,
          for (final r in _outbox) ...((r as Map)['ops'] as List),
        ])
          if (((op as Map)['n'] as int) <= mine) Map<String, dynamic>.from(op),
      ]);
    }
    _pending.removeWhere((op) => ((op as Map)['n'] as int) <= mine);
    _outbox.removeWhere(
      (r) => ((r as Map)['ops'] as List).every(
        (op) => ((op as Map)['n'] as int) <= mine,
      ),
    );
    _file['applied'] = applied;
    _file['cursor'] = value['seq'] as int;
    _save();
  }
}
