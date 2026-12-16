import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../personal/local_life.dart';
import '../protocol/request_id.dart';
import 'join_merge.dart';
import 'legacy_import.dart';
import 'replay.dart';
import 'sync.dart';

export 'legacy_import.dart'
    show LedgerLegacy, LegacySource, FileLegacySource, formatTimestamp;
export 'join_merge.dart';
export 'replay.dart' show LedgerOutcome;

// §7 on-disk ledger: one file, one writer. §8 one-time import of the legacy
// files.

typedef _Json = Map<String, dynamic>;

/// What [Ledger.append] did.
/// One op for [Ledger.appendAll].
typedef LedgerOpSpec = ({
  String type,
  String by,
  Map<String, dynamic> body,
  DateTime? at,
});

class LedgerAppend {
  const LedgerAppend({
    required this.id,
    required this.outcome,
    this.reason,
    this.at,
    this.lifeReceipt,
  });

  /// The op id that was (or would have been) appended.
  final String id;

  /// The op's `at` (§3).
  final String? at;

  /// [LedgerOutcome.applied] ops are persisted. [LedgerOutcome.unchanged]
  /// ops are accepted but not persisted: they would change nothing.
  final LedgerOutcome outcome;

  /// For a dropped op: `envelope`, `by`, `body`, a §5 rejection reason such
  /// as `stale`, `version_conflict` or `day_taken`, or `invalid`.
  final String? reason;

  /// For an accepted `life.apply`: a copy of its `{hash, result}` receipt,
  /// readable even when the ledger closes right after the write.
  final Map<String, dynamic>? lifeReceipt;

  bool get accepted =>
      outcome == LedgerOutcome.applied || outcome == LedgerOutcome.unchanged;
}

class LedgerFailure implements Exception {
  const LedgerFailure(this.code);

  /// `ledger_unavailable`, `ledger_read_only`, `ledger_reset_unavailable`
  /// or `batch_rejected`.
  final String code;
  @override
  String toString() => 'LedgerFailure($code)';
}

/// How a synced Space's ledger reaches the engine (11 §2): the hub's Space id
/// written into the v3 file, and the engine options for a save callback.
abstract interface class LedgerSyncSetup {
  String get hubSpace;
  String get device;
  SyncOptions options(void Function(Json file) save);
}

/// A join of an existing Space (11 §10.1): the user's decisions ([plan], null
/// when this device has nothing of its own to merge) and the Space's engine
/// file read by the join flow ([peeked]; null starts from the hub).
class JoinStart {
  const JoinStart({this.plan, this.peeked, this.planId});
  final JoinPlan? plan;
  final Json? peeked;

  /// The saved plan's id, kept as `join_plan_done` with the plan (11 §10.1).
  final String? planId;
}

/// Which legacy file a ledger's own persistence may still hold (see
/// [Ledger.inlineLegacy]).
enum LedgerLegacyKind { memory, life, diary }

/// The single writer of one Space's `ledger-v1.json` (§7).
///
/// Reads: [state] and the section getters are live, deep read-only views of
/// the replayed state. They cost nothing to take and are never copied; they
/// reflect later appends, so read again after a notification, and copy what
/// must outlive one.
class Ledger extends ChangeNotifier {
  Ledger(
    this.persistence, {
    required this.space,
    this.legacy,
    this.inlineLegacy,
    this.readOnly = false,
    this.syncSetup,
    DateTime Function()? now,
    String Function()? newDevice,
  }) : _now = now ?? DateTime.now,
       _newDevice = newDevice ?? requestId;

  final LifePersistence persistence;
  final String space;
  final LedgerLegacy? legacy;

  /// When set, [persistence] itself may still hold a legacy file of this
  /// kind (a JSON object without `ops`). A writable [open] converts it and
  /// writes the ledger over it in place; the atomic write is the crash
  /// safety, there is no archive. Malformed legacy content leaves the ledger
  /// unavailable with the bytes untouched.
  final LedgerLegacyKind? inlineLegacy;

  /// Reads one snapshot at [open]; never writes, migrates or owns the file.
  final bool readOnly;

  /// Set for a Space that syncs: a v3 file opens through the engine.
  LedgerSyncSetup? syncSetup;
  SyncLedger? _sync;

  /// The sync engine of a synced Space; null for a local-only ledger.
  SyncLedger? get syncLedger => _sync;
  final DateTime Function() _now;
  final String Function() _newDevice;

  static final _owners = <Object, WeakReference<Ledger>>{};
  static final _devicePattern = RegExp(r'^[A-Za-z0-9_-]{1,200}$');
  Object? _pathKey;
  bool get _owns => identical(_owners[_pathKey]?.target, this);

  Future<void> _tail = Future.value();
  Future<void>? _closing;
  bool _opened = false, _available = false, _closed = false;

  /// [close] was called: no new operation is queued, queued ones drain.
  bool _closeRequested = false;
  bool _disposed = false;

  /// Unavailable because the stored data (ledger or legacy) is invalid, as
  /// opposed to another owner, an unknown identity or a failed read.
  bool _damaged = false;

  /// Unavailable because the stored data is invalid; only
  /// [resetUnavailable] recovers. Otherwise an unavailable ledger may open
  /// on a later [open] of the same instance.
  bool get damaged => _damaged;

  /// The file names in the ledger's directory, listed once by the current
  /// [open]; null outside it.
  Set<String>? _names;

  LedgerReplayer _replayer = LedgerReplayer('');

  /// The ops after the checkpoint (§7.1), as stored.
  List<Object?> _ops = [];

  /// The stored checkpoint, already encoded: rewritten only by a fold.
  String _checkpoint = '';
  _Json _local = {};
  String? _device;
  int _maxN = 0;

  bool get available => _available && !_closed;

  /// Whether this instance holds the single-writer registration (§7) for its
  /// file, damaged or not. False for a read-only ledger and once closed.
  bool get owns => _owns;

  /// This writer's device id (§3); null until opened, and for a read-only
  /// ledger without a file.
  String? get device => _device;

  // ---- reads ----

  Map<String, dynamic> get _state =>
      available ? _replayer.state : emptyState(space);
  Map<String, dynamic> get state => _ReadOnlyMap(_state);
  Map<String, dynamic> get entries => _section('entries');
  Map<String, dynamic> get forgotten => _section('forgotten');
  Map<String, dynamic> get receipts => _section('receipts');
  Map<String, dynamic> get life => _section('life');
  Map<String, dynamic> get lifeReceipts => _section('life_receipts');
  Map<String, dynamic> get diary => _section('diary');
  int get dropped => _state['dropped'] as int;
  Map<String, dynamic> _section(String key) =>
      _ReadOnlyMap(_state[key] as _Json);

  /// A copy of one §7 `local` value (not part of ops or state).
  Object? local(String key) => _copyJson(_local[key]);

  // ---- lifecycle ----

  Future<T> _serial<T>(Future<T> Function() work) {
    if (_closeRequested) {
      return Future.error(const LedgerFailure('ledger_unavailable'));
    }
    final result = _tail.then((_) => work());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// Never throws for bad data: an unreadable or invalid file, a malformed
  /// inline legacy file, a second writer or an unknown identity leave
  /// [available] false and every file untouched. Callable again until available: a
  /// later call retries, except after damaged data ([resetUnavailable]).
  /// Listeners are told when it becomes available.
  Future<void> open() => _serial(() async {
    if (_available || _damaged) return;
    _opened = true;
    if (!readOnly && !_owns && !await _claim()) return;
    final file = persistence is FileLifePersistence
        ? persistence as FileLifePersistence
        : null;
    try {
      if (file != null) {
        // The one listing of this open: leftover temporary files, and which
        // legacy files exist at all.
        try {
          _names = await FileLifePersistence.fileNames(file.file.parent);
          if (!readOnly) await file.purgeAbandonedPendingFiles(_names);
        } catch (_) {
          // Retried on the next open.
        }
      }
      final opened = await _openFile();
      if (opened != _Opened.ok) {
        _damaged = opened == _Opened.damaged;
        return;
      }
    } finally {
      _names = null;
    }
    _available = true;
    _notify();
  });

  Future<_Opened> _openFile() async {
    final String? raw;
    try {
      raw = await persistence.read();
    } on FormatException {
      return _Opened.damaged; // Not text.
    } catch (_) {
      return _Opened.failed; // Not known to be damaged.
    }
    if (raw != null && _isV3(raw)) {
      if (readOnly) return _loadSyncedView(raw) ? _Opened.ok : _Opened.failed;
      // A synced file without its setup (keys not loaded yet): not damage.
      if (syncSetup == null) return _Opened.failed;
      return _loadSynced(raw) ? _Opened.ok : _Opened.damaged;
    }
    final inline = raw == null ? null : _inlineLegacyOf(raw);
    if (inline != null) return _migrateInline(inline);
    if (raw == null) return _migrate();
    // An existing ledger is authoritative (§8): never imported into again.
    if (!_load(raw)) return _Opened.damaged;
    if (!readOnly) await _deleteLegacy(_imported());
    return _Opened.ok;
  }

  /// Registers the single writer (§7); false when another live one holds it.
  Future<bool> _claim() async {
    try {
      _pathKey = persistence is FileLifePersistence
          ? await FileLifePersistence.canonicalIdentity(
              (persistence as FileLifePersistence).file,
            )
          : persistence;
    } catch (_) {
      return false; // Identity unknown: do not read, write or clean.
    }
    while (true) {
      final owner = _owners[_pathKey]?.target;
      if (owner == null) break;
      if (!owner._closeRequested) return false;
      await owner.close();
      if (_closeRequested) return false;
    }
    _owners[_pathKey!] = WeakReference(this);
    return true;
  }

  /// Refuses new operations immediately. Operations already queued complete
  /// (or fail on their own merits) first, and the views stay readable until
  /// then; only then is the ledger closed and its file released.
  Future<void> close() {
    _closeRequested = true;
    return _closing ??= _tail.then((_) {
      _closed = true;
      if (_owns) _owners.remove(_pathKey);
    });
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(close());
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Explicit recovery of a damaged ledger, never called by [open]: keeps
  /// the original bytes as `<file>.corrupt-<µs>` (file persistence only),
  /// starts an empty ledger with a new device that records every kind as
  /// imported, and deletes the legacy files. Clears the whole ledger (§8).
  Future<void> resetUnavailable() => _serial(() async {
    if (!_opened || readOnly || !_owns || _available || !_damaged) {
      throw const LedgerFailure('ledger_reset_unavailable');
    }
    final file = persistence is FileLifePersistence
        ? (persistence as FileLifePersistence).file
        : null;
    if (file != null && await file.exists()) {
      await file.copy(
        '${file.path}.corrupt-${DateTime.now().microsecondsSinceEpoch}',
      );
    }
    final device = _newDevice();
    final local = {
      'imported': [for (final kind in LedgerLegacyKind.values) kind.name],
    };
    final checkpoint = jsonEncode(emptyCheckpoint(space));
    await persistence.write(_encode(device, 0, checkpoint, const [], local));
    _device = device;
    _replayer = LedgerReplayer(space);
    _ops = [];
    _checkpoint = checkpoint;
    _local = local;
    _maxN = 0;
    _damaged = false;
    _available = true;
    // Interrupted, the next writable open finishes the deletes.
    try {
      if (file != null) {
        _names = await FileLifePersistence.fileNames(file.parent);
      }
      await _deleteLegacy(LedgerLegacyKind.values);
    } catch (_) {
    } finally {
      _names = null;
    }
    _notify();
  });

  // ---- writes ----

  /// Appends one op through the single queue (§7): [appendAll] of one.
  Future<LedgerAppend> append({
    required String type,
    required String by,
    required Map<String, dynamic> body,
    DateTime? at,
  }) async =>
      (await appendAll([(type: type, by: by, body: body, at: at)])).single;

  /// Appends [ops] in order through the single queue (§7) in one write. A
  /// dropped, skipped or unchanged op is not persisted and does not stop
  /// the rest; applied ops get consecutive `n`. On a persistence failure
  /// nothing of the batch is visible and the error propagates; a retry is
  /// possible. An op's `at` replaces the clock: data only, never an order
  /// (§3). With [allOrNothing], an op that is not accepted means nothing
  /// is written: throws [LedgerFailure] `batch_rejected`.
  ///
  /// [local]: file-local values (null removes) saved in the same write as the
  /// ops; only on a synced ledger (11 §10.1: a join's merge and its pending
  /// mark go together).
  Future<List<LedgerAppend>> appendAll(
    List<LedgerOpSpec> ops, {
    bool allOrNothing = false,
    Map<String, Object?> local = const {},
  }) => _serial(() async {
    _requireWritable();
    if (local.isNotEmpty && _sync == null) {
      throw ArgumentError('local values go with a synced ledger only');
    }
    final results = <LedgerAppend>[];
    final stored = <_Json>[];
    final applied = <int>[];
    final sync = _sync;
    var n = sync == null ? _maxN : sync.nextN - 1;
    final List<Object?> next;
    final String encoded;
    String? folded;
    _replayer.begin();
    // Whatever throws before the write, the replayer is back where it
    // was; nothing is visible until the write lands: undo, write,
    // re-apply.
    try {
      for (final spec in ops) {
        final id = '$_device:${n + 1}';
        final op = <String, dynamic>{
          'id': id,
          'device': _device,
          'n': n + 1,
          'at': formatTimestamp(spec.at ?? _now()),
          'by': spec.by,
          'type': spec.type,
          'body': spec.body,
        };
        final stamp = op['at'] as String;
        final outcome = _replayer.apply(op);
        if (outcome != LedgerOutcome.applied) {
          final reason = _replayer.lastReason;
          final receipt = outcome == LedgerOutcome.unchanged
              ? _lifeReceiptOf(op)
              : null;
          _replayer.undo();
          results.add(
            LedgerAppend(
              id: id,
              outcome: outcome,
              reason: reason,
              at: stamp,
              lifeReceipt: receipt,
            ),
          );
          continue;
        }
        // Accepted, so the op is plain JSON within §2 limits: copy it
        // whole, so the caller's body is never referenced again.
        final copy = _copyJson(op) as _Json;
        final kept = _replayer.lastAppliedPuts;
        final body = copy['body'] as _Json;
        if (kept != null && kept.length != (body['puts'] as List).length) {
          // §5.4: a put rejected as final contributes nothing and must
          // not reach the disk with its text. The stripped op replays
          // the same.
          final puts = body['puts'] as List;
          body['puts'] = [for (final i in kept) puts[i]];
          _replayer.undo();
          if (_replayer.apply(copy) != LedgerOutcome.applied) {
            throw StateError('ledger_strip_mismatch');
          }
        }
        n++;
        stored.add(copy);
        applied.add(results.length);
        results.add(LedgerAppend(id: id, outcome: outcome, at: stamp));
      }
      if (allOrNothing && !results.every((r) => r.accepted)) {
        throw const LedgerFailure('batch_rejected');
      }
      if (stored.isEmpty) {
        if (sync != null && local.isNotEmpty) {
          for (final e in local.entries) {
            sync.setLocal(e.key, e.value);
          }
          _local = Map<String, dynamic>.from(sync.local);
        }
        return results;
      }
      final redacting = stored.any((op) => _redacting.contains(op['type']));
      if (sync != null) {
        // The engine keeps its own file (11 §2).
        next = const [];
      } else if (_ops.length + stored.length >= foldAt ||
          (redacting && _checkpoint != jsonEncode(emptyCheckpoint(space)))) {
        // §7.1: the whole log folds into the checkpoint. The state is the
        // replay of exactly the persisted ops, and a forgotten entry or a
        // deleted or dropped day holds no text in it. A forget, delete or
        // drop folds unless the checkpoint is the empty one, since the text
        // may sit in the checkpoint itself: it leaves the file in this
        // same write (§6).
        folded = _encodeCheckpoint();
        next = const [];
      } else {
        // §6: with an empty checkpoint all text is in the ops; the forget,
        // delete or drop and the redacted log land in one write.
        next = redacting
            ? redact([..._ops, ...stored], seen: _replayer.checkpointSeen)
            : [..._ops, ...stored];
      }
      encoded = sync == null
          ? _encode(_device!, n, folded ?? _checkpoint, next, _local)
          : '';
    } finally {
      _replayer.rollback();
    }
    if (sync != null) {
      final written = sync.writeAll([
        for (final op in stored)
          (
            by: op['by'] as String,
            type: op['type'] as String,
            body: op['body'],
            at: op['at'] as String,
          ),
      ], local: local);
      for (final (i, op) in stored.indexed) {
        if (written[i]['id'] != op['id']) throw StateError('ledger_sync_id');
      }
      if (local.isNotEmpty) _local = Map<String, dynamic>.from(sync.local);
      _replayer = LedgerReplayer.resume(sync.head());
      for (final (i, index) in applied.indexed) {
        final result = results[index];
        results[index] = LedgerAppend(
          id: result.id,
          outcome: result.outcome,
          at: result.at,
          lifeReceipt: _lifeReceiptOf(stored[i]),
        );
      }
      _notify();
      return results;
    }
    await persistence.write(encoded);
    for (final op in stored) {
      final again = _replayer.apply(op);
      assert(again == LedgerOutcome.applied);
    }
    _replayer.commit();
    if (folded != null) {
      _replayer.fold();
      _checkpoint = folded;
    }
    _ops = next;
    _maxN = n;
    for (final (i, index) in applied.indexed) {
      final result = results[index];
      results[index] = LedgerAppend(
        id: result.id,
        outcome: result.outcome,
        at: result.at,
        lifeReceipt: _lifeReceiptOf(stored[i]),
      );
    }
    _notify();
    return results;
  });

  static const _redacting = {'entry.forget', 'diary.delete', 'diary.drop'};

  /// §7.1: the current state and seen ids, encoded as a checkpoint.
  String _encodeCheckpoint() =>
      jsonEncode({'state': _replayer.state, 'seen': _replayer.seen});

  /// §7.1: a write that would leave this many ops after the checkpoint folds
  /// them all into it instead.
  static const foldAt = 128;

  _Json? _lifeReceiptOf(Map<String, dynamic> op) {
    if (op['type'] != 'life.apply') return null;
    final request = (op['body'] as Map)['request'];
    final receipt = _replayer.state['life_receipts'][request];
    return receipt == null ? null : _copyJson(receipt) as _Json;
  }

  /// Sets one §7 `local` value (JSON; null removes it) in the same file.
  Future<void> setLocal(String key, Object? value) => _serial(() async {
    _requireWritable();
    if (_sync case final sync?) {
      sync.setLocal(key, value);
      _local = Map<String, dynamic>.from(sync.local);
      return;
    }
    final next = {..._local};
    if (value == null) {
      next.remove(key);
    } else {
      next[key] = _copyJson(value);
    }
    // A long tail (a version 1 file, say) folds here too.
    final folded = _ops.length >= foldAt ? _encodeCheckpoint() : null;
    await persistence.write(
      _encode(
        _device!,
        _maxN,
        folded ?? _checkpoint,
        folded == null ? _ops : const [],
        next,
      ),
    );
    _local = next;
    if (folded != null) {
      _replayer.fold();
      _checkpoint = folded;
      _ops = [];
    }
  });

  void _requireWritable() {
    if (readOnly) throw const LedgerFailure('ledger_read_only');
    if (!available) throw const LedgerFailure('ledger_unavailable');
  }

  // ---- file ----

  /// §7 file, version 2. [checkpoint] is already encoded.
  String _encode(
    String device,
    int n,
    String checkpoint,
    List<Object?> ops,
    Map<String, dynamic> local,
  ) =>
      '{"schema_version":2,"space":${jsonEncode(space)},'
      '"device":${jsonEncode(device)},"n":$n,"checkpoint":$checkpoint,'
      '"ops":${jsonEncode(ops)},"local":${jsonEncode(local)}}';

  /// Version 1 (phase 1); `cache` was written by early builds, ignored.
  static const _fileKeysV1 = {
    'schema_version',
    'space',
    'device',
    'ops',
    'local',
    'cache',
  };
  static const _fileKeysV2 = {
    'schema_version',
    'space',
    'device',
    'n',
    'checkpoint',
    'ops',
    'local',
  };

  // ---- sync (11 §2) ----

  /// The engine's file (11 §2); anything else with version 3 is not ours.
  static bool _isV3(String raw) {
    if (!raw.contains('"genesis"')) return false;
    try {
      final data = jsonDecode(raw);
      return data is Map &&
          data['schema_version'] == 3 &&
          data['genesis'] is Map &&
          data['confirmed'] is List &&
          data['cursor'] is int;
    } catch (_) {
      return false;
    }
  }

  /// Bumped when the ledger leaves sync: a round still in flight on the old
  /// engine must not write its file over the local one.
  int _syncEpoch = 0;
  void Function(Json) _saver() {
    final epoch = _syncEpoch;
    return (file) {
      if (epoch == _syncEpoch) _saveSynced(file);
    };
  }

  /// Saves the engine's file. Synchronous for a file: the engine sends only
  /// what is on disk (11 §4).
  void _saveSynced(Json file) {
    final text = jsonEncode(file);
    final target = persistence;
    if (target is FileLifePersistence) {
      target.writeSync(text);
    } else {
      _syncWrites = _syncWrites.then((_) => target.write(text));
    }
  }

  Future<void> _syncWrites = Future.value();

  bool _loadSynced(String raw) {
    final setup = syncSetup!;
    try {
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> || data['space'] != setup.hubSpace) {
        return false;
      }
      final sync = SyncLedger.open(data, setup.options(_saver()));
      _adoptEngine(sync);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// A read-only view of a synced file: the shown state (11 §2) without the
  /// engine or its keys.
  bool _loadSyncedView(String raw) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final hub = data['space'] as String;
      final head = replayFrom(
        hub,
        replayFrom(hub, data['checkpoint'], data['confirmed']),
        data['pending'],
      );
      _replayer = LedgerReplayer.resume(head);
      _local = Map<String, dynamic>.from(data['local'] as Map);
      _device = data['device'] as String;
      return true;
    } catch (_) {
      return false;
    }
  }

  void _adoptEngine(SyncLedger sync) {
    _sync = sync;
    _replayer = LedgerReplayer.resume(sync.head());
    _local = Map<String, dynamic>.from(sync.local);
    _device = syncSetup!.device;
    _ops = [];
  }

  /// Turns this local ledger into a synced one (11 §2): the whole state goes
  /// into the engine's checkpoint and is sent as the genesis on the first
  /// connection. [join]: start from the Space read by the join flow
  /// ([JoinStart.peeked], its engine file) and write this device's data as the
  /// user decided ([JoinStart.plan], 11 §10) once read. A join with something
  /// of this device's to merge and no plan is refused: nothing is merged
  /// without the user's choices.
  Future<void> startSync({LedgerSyncSetup? setup, JoinStart? join}) =>
      _serial(() async {
        _requireWritable();
        if (_sync != null) return;
        final checkpoint = jsonDecode(_encodeCheckpoint()) as Json;
        if (join != null &&
            join.plan == null &&
            hasJoinContent(checkpoint['state'] as Json)) {
          throw const LedgerFailure('join_unresolved');
        }
        if (setup != null) syncSetup = setup;
        final setupNow =
            syncSetup ?? (throw const LedgerFailure('ledger_unavailable'));
        final SyncLedger sync;
        if (join != null) {
          final options = setupNow.options(_saver());
          final peeked = join.peeked;
          // 11 §8: a Space read to its head just now knows this key's
          // counters; without them stored, the first write or round would
          // stop at `counter_unknown`.
          if (peeked != null && options.counters.read() == null) {
            options.counters.write((
              n: peeked['n'] as int,
              t: peeked['t'] as int,
            ));
          }
          sync = peeked == null
              ? SyncLedger.join(setupNow.hubSpace, options)
              : SyncLedger.open(peeked, options);
          final plan = join.plan, planId = join.planId;
          // One save: a stop between this device's values and the merge plan
          // would join without the merge, and the plan's id marks it taken,
          // so a plan file a stop left behind is not applied again (11
          // §10.1).
          sync.setLocalAll({
            ..._local,
            if (plan != null && !plan.isEmpty) 'pending_merge': plan.toJson(),
            if (planId != null && planId.isNotEmpty) 'join_plan_done': planId,
          });
        } else {
          sync = SyncLedger.adopt(
            setupNow.hubSpace,
            checkpoint,
            _local,
            setupNow.options(_saver()),
          );
        }
        await _syncWrites;
        _adoptEngine(sync);
        _notify();
      });

  /// 11 §10.1: a synced ledger next to a saved [plan] it has neither pending
  /// nor marked taken (`join_plan_done` equal to [id]): an older build saved
  /// the file-local values one by one and stopped in between. The merge is
  /// written as the user decided.
  Future<void> restoreJoinPlan(JoinPlan plan, String id) => _serial(() async {
    _requireWritable();
    final sync = _sync;
    final local = sync?.local;
    if (sync == null ||
        local == null ||
        local['pending_merge'] != null ||
        (id.isNotEmpty && local['join_plan_done'] == id)) {
      return;
    }
    sync.setLocalAll({
      if (!plan.isEmpty) 'pending_merge': plan.toJson(),
      if (id.isNotEmpty) 'join_plan_done': id,
    });
    _local = Map<String, dynamic>.from(sync.local);
  });

  /// Turns a synced ledger back into a local one (this device was removed
  /// from its Space): what it shows now, its own pending writes included,
  /// becomes the checkpoint of a version 2 file, and later writes stay here.
  /// The device id is kept: the checkpoint's seen ids keep its next op ids
  /// from colliding with those it already wrote.
  Future<void> leaveSync() => _serial(() async {
    _requireWritable();
    final sync = _sync;
    if (sync == null) return;
    await _syncWrites;
    // A synced state names the hub's Space; a local file names this one.
    final checkpoint = jsonEncode({
      'state': {..._replayer.state, 'space': space},
      'seen': _replayer.seen,
    });
    // As the desktop (11 §10.1): a merge or plan mark not yet written
    // belongs to the Space being left, never to one made or joined next.
    final local = {..._local}
      ..remove('pending_merge')
      ..remove('join_plan_done');
    final encoded = _encode(_device!, 0, checkpoint, const [], local);
    _syncEpoch++;
    await persistence.write(encoded);
    _sync = null;
    syncSetup = null;
    if (!_load(encoded)) throw const LedgerFailure('ledger_unavailable');
    _notify();
  });

  /// Runs one engine task (a sync round or a pull) in the write queue, then
  /// shows its result.
  ///
  /// Not in the write queue: a round may wait on the network, and the engine
  /// takes local writes while it runs (11 §4). An append runs without a
  /// suspension point once it starts, so the two never interleave.
  Future<void> runSync(Future<void> Function(SyncLedger sync) task) async {
    final sync = _sync;
    if (sync == null || !available || _closeRequested) return;
    try {
      await task(sync);
    } finally {
      await _syncWrites;
      // Left sync while the round ran: the local file is what counts now.
      if (!_closed && identical(_sync, sync)) {
        _replayer = LedgerReplayer.resume(sync.head());
        _local = Map<String, dynamic>.from(sync.local);
        _notify();
      }
    }
  }

  /// Parses a ledger file and rebuilds the state; false when it is invalid.
  bool _load(String raw) {
    final Object? data;
    try {
      data = jsonDecode(raw);
    } catch (_) {
      return false;
    }
    if (data is! Map<String, dynamic> || data['space'] != space) return false;
    final version = data['schema_version'];
    final v2 = version == 2;
    if (!(v2 ? _fileKeysV2 : _fileKeysV1).containsAll(data.keys) ||
        (version != 1 && !v2)) {
      return false;
    }
    final device = data['device'], ops = data['ops'], local = data['local'];
    if (device is! String ||
        !_devicePattern.hasMatch(device) ||
        ops is! List ||
        local is! Map<String, dynamic>) {
      return false;
    }
    // §7.1. Version 1 has none: the empty checkpoint, its ops the tail.
    final Map<String, dynamic>? checkpoint;
    var maxN = 0;
    if (v2) {
      if (!data.keys.toSet().containsAll(_fileKeysV2)) return false;
      // §2: an integral number written as 1.0 is the integer 1.
      final n = _integral(data['n']);
      checkpoint = checkpointOf(space, data['checkpoint']);
      if (checkpoint == null || n == null || n < 0) return false;
      maxN = n;
      final own = (checkpoint['seen'] as Map<String, dynamic>)[device];
      if (own is List && ((own.last as List)[1] as int) > maxN) {
        maxN = own.last[1] as int;
      }
    } else {
      checkpoint = emptyCheckpoint(space);
    }
    // The highest n this device used under either its `n` or its id, over
    // every op, valid or not, so no later op of this device collides.
    for (final op in ops) {
      if (op is! Map) continue;
      final id = op['id'], n = _integral(op['n']);
      if (id is String) {
        if (id.startsWith('$device:')) {
          final parsed = int.tryParse(id.substring(device.length + 1));
          if (parsed != null && parsed > maxN) maxN = parsed;
        }
      }
      if (op['device'] == device && n != null && n > maxN) maxN = n;
    }
    if (maxN > maxSafeN) return false;
    // §7.1: the checkpoint, then the ops after it. Encoded before the
    // replayer takes it over and replays onto it.
    final encodedCheckpoint = jsonEncode(checkpoint);
    final replayer = LedgerReplayer.resume(checkpoint);
    for (final op in ops) {
      replayer.apply(op);
    }
    replayer.commit();
    _replayer = replayer;
    _checkpoint = encodedCheckpoint;
    _ops = List<Object?>.of(ops);
    _local = local;
    _device = device;
    _maxN = maxN;
    return true;
  }

  static const maxSafeN = 9007199254740991;

  // ---- §8 migration ----

  /// The legacy source of [kind].
  LegacySource? _source(LedgerLegacyKind kind) => switch (kind) {
    LedgerLegacyKind.memory => legacy?.memory,
    LedgerLegacyKind.life => legacy?.life,
    LedgerLegacyKind.diary => legacy?.diary,
  };

  /// This open's listing when it covers [source]'s directory.
  Set<String>? _listing(LegacySource source) {
    final names = _names;
    if (names == null || source is! FileLegacySource) return null;
    final file = (persistence as FileLifePersistence).file;
    return source.file.parent.path == file.parent.path ? names : null;
  }

  /// False only when this open's listing shows [source] is absent.
  bool _mayExist(LegacySource source) =>
      _listing(
        source,
      )?.contains((source as FileLegacySource).file.uri.pathSegments.last) ??
      true;

  /// The kinds `local['imported']` names (§8).
  Iterable<LedgerLegacyKind> _imported() {
    final names = _local['imported'];
    return [
      for (final kind in LedgerLegacyKind.values)
        if (names is List && names.contains(kind.name)) kind,
    ];
  }

  /// Deletes the legacy files of [kinds] and, as the listing shows them,
  /// their temporary files (§8). Best effort: a failure is retried by the
  /// next writable open.
  Future<void> _deleteLegacy(Iterable<LedgerLegacyKind> kinds) async {
    for (final kind in kinds) {
      final source = _source(kind);
      if (source == null) continue;
      try {
        if (_mayExist(source)) await source.delete();
        if (_listing(source) case final names?) {
          await FileLifePersistence.purgePending(
            (source as FileLegacySource).file,
            names,
          );
        }
      } catch (_) {}
    }
  }

  /// [raw] as the legacy file of [kind]; throws [FormatException] for
  /// anything that cannot be converted.
  static LegacyImport _convert(LedgerLegacyKind kind, String raw) {
    try {
      return buildLegacyImport(
        memory: kind == LedgerLegacyKind.memory ? raw : null,
        life: kind == LedgerLegacyKind.life ? raw : null,
        diary: kind == LedgerLegacyKind.diary ? raw : null,
      )!;
    } catch (_) {
      throw const FormatException('legacy_unconvertible');
    }
  }

  /// No ledger file: one import of every legacy file that reads and
  /// converts (§8). A kind that does not is skipped and its file left alone.
  /// A writable ledger writes the import once, then deletes the imported
  /// files; a read-only one converts in memory only, then prefers a ledger
  /// file that appeared meanwhile.
  Future<_Opened> _migrate() async {
    final pieces = <LedgerLegacyKind, LegacyImport>{};
    for (final kind in LedgerLegacyKind.values) {
      final source = _source(kind);
      if (source == null || !_mayExist(source)) continue;
      try {
        final raw = await source.read();
        if (raw != null) pieces[kind] = _convert(kind, raw);
      } catch (_) {
        // Skipped: unreadable or unconvertible.
      }
    }
    if (readOnly) {
      // The writer may have migrated while we read.
      final String? raw;
      try {
        raw = await persistence.read();
      } on FormatException {
        return _Opened.damaged;
      } catch (_) {
        return _Opened.failed;
      }
      if (raw != null) {
        return _inlineLegacyOf(raw) == null && _load(raw)
            ? _Opened.ok
            : _Opened.damaged;
      }
    }
    final diary = pieces[LedgerLegacyKind.diary];
    final converted = pieces.isEmpty
        ? null
        : LegacyImport(
            body: {for (final piece in pieces.values) ...piece.body},
            diaryLocal: diary?.diaryLocal,
          );
    final imported = [for (final kind in pieces.keys) kind.name];
    final opened = await _importConverted(converted, imported: imported);
    // Refused by replay: every kind counts as skipped.
    if (opened == null) return (await _importConverted(null))!;
    if (opened == _Opened.ok && converted != null && !readOnly) {
      await _deleteLegacy(pieces.keys);
    }
    return opened;
  }

  /// [raw] when it is a legacy file of [inlineLegacy]: a JSON object without
  /// `ops`. Anything else, including undecodable bytes, is read as a ledger.
  String? _inlineLegacyOf(String raw) {
    if (inlineLegacy == null) return null;
    try {
      final data = jsonDecode(raw);
      return data is Map && !data.containsKey('ops') ? raw : null;
    } catch (_) {
      return null;
    }
  }

  /// [persistence] holds a legacy file: import it into a new ledger written
  /// over it in place. Damaged when it is malformed, with nothing written.
  Future<_Opened> _migrateInline(String raw) async {
    final LegacyImport converted;
    try {
      converted = _convert(inlineLegacy!, raw);
    } on FormatException {
      return _Opened.damaged;
    }
    return await _importConverted(converted) ?? _Opened.damaged;
  }

  /// Starts a new ledger holding [converted] as its one `import` op, or no
  /// op when null. A writable ledger with an import writes the file once,
  /// with [imported] as `local['imported']`; a read-only one converts in
  /// memory only. Null when replay refuses the op: nothing is written.
  Future<_Opened?> _importConverted(
    LegacyImport? converted, {
    List<String>? imported,
  }) async {
    final device = _newDevice();
    if (!_devicePattern.hasMatch(device)) return _Opened.failed;
    final replayer = LedgerReplayer(space);
    var ops = <Object?>[];
    final local = <String, dynamic>{
      if (converted?.diaryLocal != null) 'diary': converted!.diaryLocal,
      if (converted != null) 'imported': ?imported,
    };
    if (converted != null) {
      final op = <String, dynamic>{
        'id': '$device:1',
        'device': device,
        'n': 1,
        'at': formatTimestamp(_now()),
        'by': 'system',
        'type': 'import',
        'body': converted.body,
      };
      if (replayer.apply(op) != LedgerOutcome.applied) return null;
      replayer.commit();
      ops = [_copyJson(op)];
      if (!readOnly) {
        try {
          await persistence.write(
            _encode(device, 1, jsonEncode(emptyCheckpoint(space)), ops, local),
          );
        } catch (_) {
          return _Opened.failed;
        }
      }
    }
    _device = readOnly ? null : device;
    _replayer = replayer;
    _checkpoint = jsonEncode(emptyCheckpoint(space));
    _ops = ops;
    _local = local;
    _maxN = ops.isEmpty ? 0 : 1;
    return _Opened.ok;
  }
}

enum _Opened {
  ok,

  /// Stored data is invalid; only an explicit reset recovers.
  damaged,

  /// An I/O failure or a lost race; a later open may succeed.
  failed,
}

int? _integral(Object? value) {
  if (value is int) return value;
  if (value is double && value.isFinite && value == value.truncateToDouble()) {
    return value.toInt();
  }
  return null;
}

/// A private deep copy of plain JSON; integral doubles become ints (§2).
Object? ledgerJson(Object? value) => _copyJson(value);

Object? _copyJson(Object? value) {
  if (value is Map) {
    return <String, dynamic>{
      for (final e in value.entries) e.key as String: _copyJson(e.value),
    };
  }
  if (value is List) return <dynamic>[for (final v in value) _copyJson(v)];
  if (value is double) return _integral(value) ?? value;
  return value;
}

Object? _readOnly(Object? value) {
  if (value is Map<String, dynamic>) return _ReadOnlyMap(value);
  if (value is List) return _ReadOnlyList(value);
  return value;
}

/// A deep read-only view, wrapped lazily on access.
class _ReadOnlyMap extends UnmodifiableMapBase<String, dynamic> {
  _ReadOnlyMap(this._map);
  final Map<String, dynamic> _map;
  @override
  dynamic operator [](Object? key) => _readOnly(_map[key]);
  @override
  bool containsKey(Object? key) => _map.containsKey(key);
  @override
  Iterable<String> get keys => _map.keys;
  @override
  int get length => _map.length;
}

/// Every ListBase mutator goes through `length=` or `[]=`, which throw.
class _ReadOnlyList extends ListBase<dynamic> {
  _ReadOnlyList(this._list);
  final List<dynamic> _list;
  @override
  dynamic operator [](int index) => _readOnly(_list[index]);
  @override
  void operator []=(int index, dynamic value) => _immutable();
  @override
  int get length => _list.length;
  @override
  set length(int value) => _immutable();
  @override
  void add(dynamic element) => _immutable();
  @override
  void addAll(Iterable<dynamic> iterable) => _immutable();
}

Never _immutable() => throw UnsupportedError('read-only ledger state');
