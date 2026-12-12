import 'dart:convert';

import '../ledger/replay.dart' show Json;
import 'op_log.dart';

// 16-work-log-spec.md: the `work` log's model on the 14 op-log engine. On
// every key the first effective claim (or answer) in hub order wins; the
// engine hands ops over in hub order, so every device names the same winner.
// Mirrors runtime/src/ledger-v2/work-log.ts.

final _id = RegExp(r'^[A-Za-z0-9_.:-]{1,128}$');
final _device = RegExp(r'^[A-Za-z0-9_-]{1,256}$');

/// The one spelling `toIso8601String` (and the desktop's `toISOString`) gives
/// (16 §1): a slot is part of a key, so one instant must have one string, and
/// an out-of-range field (month 13) must not be normalised here and refused
/// there.
final _isoUtc = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$');

/// Finished items kept (16 §4), counted in log order so every device drops
/// the same ones.
const workKeepFinished = 1000;

String taskKey(String task) => 'task:$task';
String approvalKey(String approval) => 'approval:$approval';
String scheduleKey(String schedule, String slot) => 'schedule:$schedule|$slot';
String credentialKey(String credential, int generation) =>
    'credential:$credential|$generation';
String definitionKey(String schedule) => 'def:$schedule';

bool _isId(Object? v) => v is String && _id.hasMatch(v);
bool _isDevice(Object? v) => v is String && _device.hasMatch(v);
bool _isObject(Object? v) => v is Map;

/// Steps kept per task (16 §2).
const taskProgressKeep = 5;
const taskStepMax = 200;
bool _isStep(Object? v) =>
    v is String && v.isNotEmpty && v.length <= taskStepMax;
bool _isTime(Object? v) =>
    v is String &&
    _isoUtc.hasMatch(v) &&
    DateTime.tryParse(v)?.toUtc().toIso8601String() == v;
// The desktop's Number.isSafeInteger: safe integers, and JSON `1.0` (a double
// here) is the same number as `1`.
bool _isGeneration(Object? v) =>
    v is num &&
    v.isFinite &&
    v == v.truncateToDouble() &&
    v >= 0 &&
    v <= 9007199254740991;

/// The key an op is about, or null for one that is malformed.
String? workKey(Json op) {
  switch (op['type']) {
    case 'task.create':
      return _isId(op['task']) &&
              _isDevice(op['executor']) &&
              _isObject(op['spec']) &&
              _isTime(op['expires'])
          ? taskKey(op['task'] as String)
          : null;
    case 'task.reassign':
      return _isId(op['task']) && _isDevice(op['executor'])
          ? taskKey(op['task'] as String)
          : null;
    case 'task.cancel' || 'task.claim':
      return _isId(op['task']) ? taskKey(op['task'] as String) : null;
    case 'task.progress':
      return _isId(op['task']) && _isStep(op['step'])
          ? taskKey(op['task'] as String)
          : null;
    case 'task.result':
      return _isId(op['task']) &&
              const [
                'done',
                'failed',
                'unknown',
                'expired',
              ].contains(op['status']) &&
              _isObject(op['result'])
          ? taskKey(op['task'] as String)
          : null;
    case 'approval.request':
      return _isId(op['approval']) &&
              (op['task'] == null || _isId(op['task'])) &&
              op.containsKey('task') &&
              op['critical'] is bool &&
              _isObject(op['ask'])
          ? approvalKey(op['approval'] as String)
          : null;
    case 'approval.answer':
      return _isId(op['approval']) &&
              (op['decision'] == 'approve' || op['decision'] == 'deny')
          ? approvalKey(op['approval'] as String)
          : null;
    case 'schedule.claim':
      return _isId(op['schedule']) && _isTime(op['slot'])
          ? scheduleKey(op['schedule'] as String, op['slot'] as String)
          : null;
    case 'schedule.result':
      return _isId(op['schedule']) &&
              _isTime(op['slot']) &&
              const ['done', 'failed', 'unknown'].contains(op['status']) &&
              _isObject(op['result'])
          ? scheduleKey(op['schedule'] as String, op['slot'] as String)
          : null;
    case 'credential.refresh.claim':
      return _isId(op['credential']) && _isGeneration(op['generation'])
          ? credentialKey(
              op['credential'] as String,
              (op['generation'] as num).toInt(),
            )
          : null;
    case 'schedule.define':
      return _isId(op['schedule']) && _isObject(op['def'])
          ? definitionKey(op['schedule'] as String)
          : null;
    case 'schedule.remove':
      return _isId(op['schedule'])
          ? definitionKey(op['schedule'] as String)
          : null;
  }
  return null;
}

const _claims = {
  'task.claim',
  'approval.answer',
  'schedule.claim',
  'credential.refresh.claim',
};
const _edits = {'schedule.define', 'schedule.remove'};

/// This device's standing on a key it claimed (16 §3).
enum ClaimStanding { pending, won, lost }

class WorkModel implements LogModel, SettlesOwnOps, SeesOwnOpsInFlight {
  WorkModel(this.device, {Json? state, this.budget = 47616}) {
    final saved = state ?? const <String, dynamic>{};
    _items = {
      for (final e in ((saved['items'] as Map?) ?? const {}).entries)
        e.key as String: Map<String, dynamic>.from(e.value as Map),
    };
    _finished = (saved['finished'] as int?) ?? 0;
    _unsent = [
      for (final op in (saved['unsent'] as List?) ?? const [])
        Map<String, dynamic>.from(op as Map),
    ];
    _mine = {
      for (final e in ((saved['claims'] as Map?) ?? const {}).entries)
        e.key as String: e.value as String,
    };
    _ownEdits = {
      for (final e in ((saved['edits'] as Map?) ?? const {}).entries)
        e.key as String: e.value as int,
    };
    _uncounted = state != null && !state.containsKey('edits');
    if (_uncounted) _count(_unsent);
  }

  final String device;

  /// Largest op as UTF-8 JSON (OpLogOptions.opBudget).
  final int budget;

  /// Set by the owner of the log: saves the engine file (so a queued op
  /// survives a restart) and asks for a round.
  void Function()? onWrite;
  late Map<String, Json> _items;
  late int _finished;
  late List<Json> _unsent;

  /// Keys this device claimed: `pending`, then `won` or `lost` once its own
  /// claim was read back.
  late Map<String, String> _mine;

  /// Per definition key, this device's define/remove ops written and not
  /// read back yet.
  late Map<String, int> _ownEdits;
  final _listeners = <void Function()>{};

  @override
  Json get state => {
    'items': _items,
    'finished': _finished,
    'unsent': _unsent,
    'claims': _mine,
    'edits': _ownEdits,
  };

  Json? item(String key) => _items[key];
  Map<String, Json> get items => Map.unmodifiable(_items);

  /// Called after confirmed ops or a snapshot changed the formal state.
  void Function() subscribe(void Function() listener) {
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  /// Queues an op for the next round; false for one that is malformed or too
  /// large for one record.
  bool write(Json op) {
    final key = workKey(op);
    if (key == null) return false;
    final encoded = jsonEncode(op);
    if (utf8.encode(encoded).length > budget) return false;
    _unsent.add(jsonDecode(encoded) as Json);
    // A new attempt on a key nobody holds waits for its own read-back, whatever
    // an earlier one ended as; on a held key it cannot change the holder, so
    // the standing stays.
    final held = _items[key]?['claimer'] ?? _items[key]?['answeredBy'];
    if (_claims.contains(op['type']) &&
        (held == null || !_mine.containsKey(key))) {
      _mine[key] = 'pending';
    }
    if (_edits.contains(op['type'])) _ownEdits[key] = (_ownEdits[key] ?? 0) + 1;
    onWrite?.call();
    _notify();
    return true;
  }

  /// Who holds a claimable key: the claimer (task, schedule, credential) or
  /// the answering device (approval), or null. `standing` is this device's,
  /// when it claimed the key: `pending` until its claim is read back.
  ({String? winner, ClaimStanding? standing}) claim(String key) {
    final item = _items[key];
    final winner = (item?['claimer'] ?? item?['answeredBy']) as String?;
    final mine = _mine[key];
    if (mine == null) return (winner: winner, standing: null);
    // Another device's claim is already first: this one, read back later,
    // cannot win.
    if (winner != null) {
      return (
        winner: winner,
        standing: winner == device ? ClaimStanding.won : ClaimStanding.lost,
      );
    }
    return (winner: null, standing: ClaimStanding.values.byName(mine));
  }

  /// Saved before edits were counted: the count is seeded once from what is
  /// still on its way ([inFlight]).
  late bool _uncounted;

  /// An edit queued or sent before the upgrade is still on its way: counted,
  /// so the old definition is not adopted meanwhile.
  @override
  void inFlight(List<Json> ops) {
    if (!_uncounted) return;
    _uncounted = false;
    _count(ops);
  }

  void _count(List<Json> ops) {
    for (final op in ops) {
      final key = workKey(op);
      if (key != null && _edits.contains(op['type'])) {
        _ownEdits[key] = (_ownEdits[key] ?? 0) + 1;
      }
    }
  }

  /// Whether an edit of this definition from this device is still on its way
  /// (written, not read back).
  bool editPending(String key) => (_ownEdits[key] ?? 0) > 0;

  void _edited(String key) {
    final left = (_ownEdits[key] ?? 0) - 1;
    if (left > 0) {
      _ownEdits[key] = left;
    } else {
      _ownEdits.remove(key);
    }
  }

  @override
  Future<List<Json>> changes() async {
    final out = _unsent;
    _unsent = [];
    return out;
  }

  @override
  bool valid(Json op) => workKey(op) != null;

  @override
  bool erases(Json op) => false;

  @override
  Future<void> apply(List<LoggedOp> ops) async {
    var changed = false;
    for (final (:op, :from, :own) in ops) {
      changed = _apply(op, from) || changed;
      // This device's claim read back: it won only if it is now the holder (a
      // claim that took no effect lost).
      final key = workKey(op);
      if (own && key != null && _edits.contains(op['type'])) {
        _edited(key);
        changed = true;
      }
      if (own &&
          key != null &&
          _claims.contains(op['type']) &&
          _mine.containsKey(key)) {
        final item = _items[key];
        _mine[key] = (item?['claimer'] ?? item?['answeredBy']) == device
            ? 'won'
            : 'lost';
        changed = true;
      }
    }
    // Standings of claims whose item has gone (pruned, or a claim on nothing)
    // are dropped once there are many.
    if (_mine.length > 2 * workKeepFinished) {
      _mine.removeWhere((k, v) => !_items.containsKey(k) && v != 'pending');
    }
    if (changed) _notify();
  }

  /// A claim the snapshot already holds: it won only if this device holds
  /// the key there (no read-back will come).
  @override
  void settled(List<Json> ops) {
    final again = {for (final op in _unsent) workKey(op)};
    var changed = false;
    for (final op in ops) {
      final key = workKey(op);
      // An edit the snapshot holds: no read-back will come for it.
      if (key != null && _edits.contains(op['type'])) {
        _edited(key);
        changed = true;
      }
      if (key == null ||
          !_claims.contains(op['type']) ||
          _mine[key] != 'pending' ||
          again.contains(key)) {
        continue;
      }
      final item = _items[key];
      _mine[key] = (item?['claimer'] ?? item?['answeredBy']) == device
          ? 'won'
          : 'lost';
      changed = true;
    }
    if (changed) _notify();
  }

  @override
  Json snapshot() => {
    'items': {
      for (final e in _items.entries) e.key: Map<String, dynamic>.from(e.value),
    },
    'finished': _finished,
  };

  @override
  Future<void> restore(Json snapshot) async {
    _items = {
      for (final e in ((snapshot['items'] as Map?) ?? const {}).entries)
        e.key as String: Map<String, dynamic>.from(e.value as Map),
    };
    _finished = (snapshot['finished'] as int?) ?? 0;
    // A settled standing on a key the snapshot no longer holds says nothing
    // any more; a pending one still waits.
    _mine.removeWhere((k, v) => v != 'pending' && !_items.containsKey(k));
    _notify();
  }

  void _notify() {
    for (final listener in _listeners.toList()) {
      listener();
    }
  }

  void _finish(String key, Json item) {
    item['done'] = ++_finished;
    final finished = [
      for (final e in _items.entries)
        if (e.value['done'] != null) e,
    ];
    if (finished.length <= workKeepFinished) return;
    finished.sort(
      (a, b) => (a.value['done'] as int).compareTo(b.value['done'] as int),
    );
    for (final e in finished.take(finished.length - workKeepFinished)) {
      if (e.key == key) continue;
      _items.remove(e.key);
      // A pending claim of this device may still win the key anew (16 §4).
      if (_mine[e.key] != 'pending') _mine.remove(e.key);
    }
  }

  /// One confirmed op; true when it changed the state (16 §2).
  bool _apply(Json op, String from) {
    final key = workKey(op);
    if (key == null) return false;
    final item = _items[key];
    switch (op['type']) {
      case 'task.create':
        if (item != null) return false;
        _items[key] = {
          'kind': 'task',
          'by': from,
          'state': 'open',
          'executor': op['executor'],
          'spec': op['spec'],
          'expires': op['expires'],
        };
        return true;
      case 'task.reassign':
        if (item == null || item['by'] != from || item['state'] != 'open') {
          return false;
        }
        item['executor'] = op['executor'];
        return true;
      case 'task.cancel':
        if (item == null || item['by'] != from) return false;
        if (item['state'] == 'open') {
          item['state'] = 'cancelled';
          _finish(key, item);
          return true;
        }
        if (item['state'] != 'running' || item['cancelRequested'] == true) {
          return false;
        }
        item['cancelRequested'] = true;
        return true;
      case 'task.claim':
        if (item == null ||
            item['state'] != 'open' ||
            item['executor'] != from) {
          return false;
        }
        item['state'] = 'running';
        item['claimer'] = from;
        // When the claim was written: display only ("3 分钟", board A ①).
        final at = op['at'];
        if (at is String && at.length <= 40) item['since'] = at;
        return true;
      case 'task.progress':
        if (item == null ||
            item['state'] != 'running' ||
            item['claimer'] != from) {
          return false;
        }
        final at = op['at'];
        final steps = [
          ...((item['progress'] as List?) ?? const []),
          {'text': op['step'], if (at is String && at.length <= 40) 'at': at},
        ];
        item['progress'] = steps.sublist(
          steps.length > taskProgressKeep ? steps.length - taskProgressKeep : 0,
        );
        return true;
      case 'task.result':
        if (item == null) return false;
        final allowed = op['status'] == 'expired'
            ? item['state'] == 'open' && item['executor'] == from
            : item['state'] == 'running' && item['claimer'] == from;
        if (!allowed) return false;
        item['state'] = 'finished';
        item['status'] = op['status'];
        item['result'] = op['result'];
        _finish(key, item);
        return true;
      case 'approval.request':
        if (item != null) return false;
        _items[key] = {
          'kind': 'approval',
          'by': from,
          'state': 'pending',
          'task': op['task'],
          'critical': op['critical'],
          'ask': op['ask'],
          // When it was made: its `asked`, else its `at`, verbatim (the phone
          // writes microseconds); display only, the 15-minute hold (15 §P5).
          if ((op['asked'] ?? op['at']) case final String at
              when at.length <= 40)
            'asked': at,
        };
        return true;
      case 'approval.answer':
        if (item == null ||
            item['state'] != 'pending' ||
            (item['critical'] == true && from == item['by'])) {
          return false;
        }
        item['state'] = 'answered';
        item['decision'] = op['decision'];
        item['answeredBy'] = from;
        // Never on a critical one: each critical operation is answered on its
        // own (board A ②).
        if (op['forTask'] == true && item['critical'] != true) {
          item['forTask'] = true;
        }
        _finish(key, item);
        return true;
      case 'schedule.claim':
        if (item != null) return false;
        _items[key] = {
          'kind': 'schedule',
          'by': from,
          'state': 'running',
          'claimer': from,
        };
        return true;
      case 'schedule.result':
        if (item == null ||
            item['state'] != 'running' ||
            item['claimer'] != from) {
          return false;
        }
        item['state'] = 'finished';
        item['status'] = op['status'];
        item['result'] = op['result'];
        _finish(key, item);
        return true;
      case 'credential.refresh.claim':
        if (item != null) return false;
        final claimed = <String, dynamic>{
          'kind': 'credential',
          'by': from,
          'state': 'claimed',
          'claimer': from,
        };
        _items[key] = claimed;
        _finish(key, claimed);
        return true;
      case 'schedule.define':
        // Any member edits; the later one in hub order wins. A removed
        // definition stays removed.
        if (item?['state'] == 'removed') return false;
        if (item == null) {
          _items[key] = {
            'kind': 'definition',
            'by': from,
            'state': 'active',
            'def': op['def'],
            'editedBy': from,
          };
        } else {
          item['def'] = op['def'];
          item['editedBy'] = from;
        }
        return true;
      case 'schedule.remove':
        if (item == null || item['state'] != 'active') return false;
        item['state'] = 'removed';
        item['editedBy'] = from;
        item.remove('def');
        _finish(key, item);
        return true;
    }
    return false;
  }
}
