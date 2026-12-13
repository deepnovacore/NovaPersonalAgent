import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../ledger/replay.dart' show Json;
import 'op_log.dart';
import 'work_log.dart';

// 17-credential-sync-spec.md: the `credentials` log on the 14 op-log engine.
// Per credential the higher generation wins, an equal one the later in hub
// order. Local values come and go through a [CredentialBinding], reconciled
// with a per-credential baseline as the settings log does (14 §3). Mirrors
// runtime/src/ledger-v2/credentials-log.ts.

final _id = RegExp(r'^([a-z_]{1,32})\.[A-Za-z0-9_-]{1,64}$');

/// Largest value, as sorted UTF-8 JSON (17 §3). A Feishu login is about
/// 18 KB (its JWT tokens are long); one value still fits one hub entry.
const credentialValueMax = 32 * 1024;

/// What this device holds: credential id → its kind and value.
typedef LocalCredential = ({String kind, Json value});

abstract interface class CredentialBinding {
  Future<Map<String, LocalCredential>> read();

  /// null removes. Values this device has no place for are ignored.
  Future<void> write(Map<String, LocalCredential?> values);
}

String _hash16(String text) =>
    sha256.convert(utf8.encode(text)).toString().substring(0, 16);

/// 17 §2: a pasted model key, by its normalised endpoint.
String apiKeyId(String endpoint) => 'api_key.${_hash16(endpoint)}';

/// 17 §2: a ChatGPT account, by its `subject`.
String chatGptId(String subject) => 'chatgpt.${_hash16(subject)}';
String connectorId(String name) => 'connector.$name';

Object? _sorted(Object? v) => v is Map
    ? {
        for (final k in (v.keys.map((k) => k as String).toList()..sort()))
          k: _sorted(v[k]),
      }
    : v is List
    ? v.map(_sorted).toList()
    : v;

/// Sorted JSON: both ends compare and size values with it.
String canonCredential(Object? value) => jsonEncode(_sorted(value));
int _size(Object? value) => utf8.encode(canonCredential(value)).length;

/// The kind an id names, or null for an id that is malformed.
String? credentialKind(Object? id) =>
    id is String ? _id.firstMatch(id)?.group(1) : null;

bool _isGeneration(Object? v) =>
    v is int && v >= 1 && v <= 9007199254740991 ||
    v is double && v == v.truncateToDouble() && v >= 1 && v <= 9007199254740991;
int _generation(Object? v) => (v as num).toInt();

/// 17 §3: the shape of an op; values are checked by each end's binding.
bool validCredentialOp(Json op) {
  final type = op['type'];
  if (type != 'credential.set' && type != 'credential.delete') return false;
  final kind = credentialKind(op['credential']);
  if (kind == null || op['kind'] != kind) return false;
  if (!_isGeneration(op['generation'])) return false;
  if (type == 'credential.delete') return true;
  final value = op['value'];
  return value is Map && _size(value) <= credentialValueMax;
}

/// 17 §3: whether an op on a credential takes effect over its current entry.
bool credentialWins(int generation, Json? current) =>
    current == null || generation >= _generation(current['generation']);

Json _copy(Object? v) => jsonDecode(jsonEncode(v)) as Json;

class CredentialsModel implements LogModel {
  CredentialsModel(this.binding, {Json? state}) {
    final saved = state ?? const <String, dynamic>{};
    _credentials = {
      for (final e in ((saved['credentials'] as Map?) ?? const {}).entries)
        e.key as String: Map<String, dynamic>.from(e.value as Map),
    };
    _base = {
      for (final e in ((saved['base'] as Map?) ?? const {}).entries)
        e.key as String: e.value as String,
    };
  }

  final CredentialBinding binding;
  late Map<String, Json> _credentials;
  late Map<String, String> _base;
  final _listeners = <void Function()>{};

  /// Baselines for what a failed write did store, kept over the rollback
  /// that follows.
  Map<String, String?>? _landed;

  /// Set by the log's owner: save the engine file now, since a rollback kept
  /// baselines a restart must not lose.
  void Function()? onLanded;

  @override
  Json get state => {'credentials': _credentials, 'base': _base};

  Json? entry(String id) => _credentials[id];
  Map<String, Json> get entries => Map.unmodifiable(_credentials);

  /// Called after confirmed ops or a snapshot changed the formal state (and
  /// local values were written).
  void Function() subscribe(void Function() listener) {
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  @override
  bool valid(Json op) => validCredentialOp(op);

  /// Every confirmed own write leaves an old value on the hub: compact it
  /// away (17 §3.2).
  @override
  bool erases(Json op) =>
      op['type'] == 'credential.set' || op['type'] == 'credential.delete';

  /// A baseline meaning "reconciled to no value": the Space's entry is a
  /// removal and this device holds none.
  static const _absent = '';

  bool _unsent(Map<String, LocalCredential> local, String id) {
    final base = _base[id];
    if (base == null) return false;
    if (base == _absent) return local.containsKey(id);
    final mine = local[id];
    return mine == null || canonCredential(mine.value) != base;
  }

  @override
  Future<List<Json>> changes() async {
    // Nothing is kept unless the adoptions are written: a failure leaves the
    // changes for the next round.
    final saved = _copy(state);
    try {
      return await _changes();
    } catch (_) {
      final restored = CredentialsModel(binding, state: saved);
      _credentials = restored._credentials;
      _base = restored._base;
      _keepLanded();
      rethrow;
    }
  }

  Future<List<Json>> _changes() async {
    final local = await binding.read();
    final ops = <Json>[];
    final adopt = <String, LocalCredential?>{};
    for (final MapEntry(key: id, value: (:kind, :value)) in local.entries) {
      if (credentialKind(id) != kind) continue;
      if (_size(value) > credentialValueMax) {
        // Never silent: the other devices would wait for it forever.
        debugPrint('credentials: $id not sent (value_too_large)');
        continue;
      }
      final now = canonCredential(value);
      final entry = _credentials[id];
      if (_base[id] == now) continue;
      // Never reconciled (a device that just joined): the Space's value wins.
      if (_base[id] == null && entry != null) {
        if (entry['deleted'] == true) {
          adopt[id] = null;
        } else if (canonCredential(entry['value']) == now) {
          _base[id] = now;
        } else {
          adopt[id] = (kind: kind, value: _copy(entry['value']));
        }
        continue;
      }
      final generation =
          (entry == null ? 0 : _generation(entry['generation'])) + 1;
      ops.add({
        'type': 'credential.set',
        'credential': id,
        'kind': kind,
        'generation': generation,
        'value': _copy(value),
      });
      _credentials[id] = {
        'kind': kind,
        'generation': generation,
        'value': _copy(value),
      };
      _base[id] = now;
    }
    for (final id in _base.keys.toList()) {
      if (local.containsKey(id) || _base[id] == _absent) continue;
      final entry = _credentials[id];
      if (entry == null) {
        _base.remove(id);
        continue;
      }
      _base[id] = _absent;
      if (entry['deleted'] == true) continue;
      final generation = _generation(entry['generation']) + 1;
      ops.add({
        'type': 'credential.delete',
        'credential': id,
        'kind': entry['kind'],
        'generation': generation,
      });
      _credentials[id] = {
        'kind': entry['kind'],
        'generation': generation,
        'deleted': true,
      };
    }
    if (adopt.isNotEmpty) await _write(adopt);
    return ops;
  }

  /// Writes formal values to the device and records which it now holds.
  Future<void> _write(Map<String, LocalCredential?> out) async {
    if (out.isEmpty) return;
    try {
      await binding.write(out);
    } catch (_) {
      // Part of it may be stored: those baselines must survive the rollback,
      // or a stored Space value would read as this device's own change.
      // Unreadable: nothing counts as stored, the previous baselines stand.
      try {
        _landed = _stored(out, await binding.read());
      } catch (_) {
        _landed = null;
      }
      rethrow;
    }
    for (final MapEntry(key: id, value: base) in _stored(
      out,
      await binding.read(),
    ).entries) {
      if (base != null) _base[id] = base;
    }
  }

  /// The baseline each written value now has on the device; null for one
  /// not stored.
  Map<String, String?> _stored(
    Map<String, LocalCredential?> out,
    Map<String, LocalCredential> now,
  ) => {
    for (final MapEntry(key: id, :value) in out.entries)
      id: value == null
          ? (now.containsKey(id) ? null : _absent)
          : now[id] != null &&
                canonCredential(now[id]!.value) == canonCredential(value.value)
          ? canonCredential(value.value)
          : null,
  };

  void _keepLanded() {
    var kept = false;
    for (final MapEntry(key: id, value: base)
        in (_landed ?? const <String, String?>{}).entries) {
      if (base == null) continue;
      _base[id] = base;
      kept = true;
    }
    _landed = null;
    if (kept) onLanded?.call();
  }

  /// What the device should hold for a formal entry it has no unsent change
  /// for: absent when it already does, null to remove.
  (bool, LocalCredential?) _wanted(
    Map<String, LocalCredential> local,
    String id,
    Json entry,
  ) {
    if (_unsent(local, id)) return (false, null);
    if (entry['deleted'] == true) {
      // A removal reaches a value this device reconciled, and one it held
      // before it ever reconciled (a device that just joined takes the
      // Space's word); one added after the removal is sent next round.
      if (local.containsKey(id)) return (true, null);
      _base[id] = _absent;
      return (false, null);
    }
    final mine = local[id];
    if (mine != null &&
        canonCredential(mine.value) == canonCredential(entry['value'])) {
      _base[id] = canonCredential(entry['value']);
      return (false, null);
    }
    return (
      true,
      (kind: entry['kind'] as String, value: _copy(entry['value'])),
    );
  }

  Future<void> _guard(Future<bool> Function() change) async {
    final saved = _copy(state);
    bool changed;
    try {
      changed = await change();
    } catch (_) {
      final restored = CredentialsModel(binding, state: saved);
      _credentials = restored._credentials;
      _base = restored._base;
      _keepLanded();
      rethrow;
    }
    if (changed) {
      for (final listener in _listeners.toList()) {
        listener();
      }
    }
  }

  @override
  Future<void> apply(List<LoggedOp> ops) => _guard(() async {
    final touched = <String>{};
    for (final (:op, from: _, own: _) in ops) {
      final id = op['credential'] as String;
      final generation = _generation(op['generation']);
      if (!credentialWins(generation, _credentials[id])) continue;
      _credentials[id] = op['type'] == 'credential.delete'
          ? {'kind': op['kind'], 'generation': generation, 'deleted': true}
          : {
              'kind': op['kind'],
              'generation': generation,
              'value': _copy(op['value']),
            };
      touched.add(id);
    }
    if (touched.isEmpty) return false;
    await _reconcile(touched);
    return true;
  });

  Future<void> _reconcile(Iterable<String> ids) async {
    final local = await binding.read();
    final out = <String, LocalCredential?>{};
    for (final id in ids) {
      final entry = _credentials[id];
      if (entry == null) continue;
      final (write, value) = _wanted(local, id, entry);
      if (write) out[id] = value;
    }
    await _write(out);
  }

  @override
  Json snapshot() => {'credentials': _copy(_credentials)};

  @override
  Future<void> restore(Json snapshot) => _guard(() async {
    final next = snapshot['credentials'];
    _credentials = next is Map
        ? {
            for (final e in next.entries)
              e.key as String: Map<String, dynamic>.from(e.value as Map),
          }
        : {};
    await _reconcile(_credentials.keys.toList());
    return true;
  });
}

// ---- single refresher (17 §4) ----

enum RefreshDecision { refresh, updated }

/// 17 §4.1, shared with the desktop: what a device that must refresh a
/// credential does next: `refresh`, `updated`, `claim` or `wait`.
String refreshStep({
  required int members,
  required int? generation,
  required int? start,
  required ClaimStanding? standing,
}) {
  if (members <= 1 || generation == null || start == null) return 'refresh';
  if (generation > start) return 'updated';
  if (standing == null) return 'claim';
  if (standing == ClaimStanding.won) return 'refresh';
  return 'wait';
}

class CredentialRefreshUnavailable implements Exception {
  const CredentialRefreshUnavailable();
  @override
  String toString() => 'credential_refresh_unavailable';
}

/// Decides, per refresh, whether this device refreshes a rotating token or
/// waits for another one's (17 §4).
class CredentialRefresher {
  CredentialRefresher({
    required this.credentials,
    required this.work,
    required this.members,
    this.ready,
    this.claimTimeout = const Duration(seconds: 20),
    this.valueTimeout = const Duration(seconds: 30),
  });
  final CredentialsModel? Function() credentials;
  final WorkModel? Function() work;

  /// The Space's member count (1 when alone or unknown).
  final int Function() members;

  /// False while a synced Space's logs are not read yet in this process
  /// (startup, an engine file that did not open): the decision waits for
  /// them rather than refreshing a token another device may refresh too.
  final bool Function()? ready;
  final Duration claimTimeout, valueTimeout;

  Future<RefreshDecision> decide(String id) async {
    final began = DateTime.now();
    while (ready?.call() == false) {
      if (DateTime.now().difference(began) >= claimTimeout) {
        throw const CredentialRefreshUnavailable();
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    final credentials = this.credentials(), work = this.work();
    int? generationOf() {
      final entry = credentials?.entry(id);
      return entry == null || entry['deleted'] == true
          ? null
          : _generation(entry['generation']);
    }

    final start = credentials != null && work != null ? generationOf() : null;
    if (credentials == null || work == null || start == null) {
      return RefreshDecision.refresh;
    }
    final key = credentialKey(id, start);
    DateTime? lostAt;
    for (;;) {
      final standing = work.claim(key).standing;
      final step = refreshStep(
        members: members(),
        generation: generationOf(),
        start: start,
        standing: standing,
      );
      if (step == 'refresh') return RefreshDecision.refresh;
      if (step == 'updated') return RefreshDecision.updated;
      if (step == 'claim') {
        if (!work.write({
          'type': 'credential.refresh.claim',
          'credential': id,
          'generation': start,
        })) {
          throw const CredentialRefreshUnavailable();
        }
        continue;
      }
      final now = DateTime.now();
      if (standing == ClaimStanding.lost) lostAt ??= now;
      final deadline = lostAt != null
          ? lostAt.add(valueTimeout)
          : began.add(claimTimeout);
      if (!now.isBefore(deadline)) throw const CredentialRefreshUnavailable();
      await _change(credentials, work, deadline.difference(now));
    }
  }

  Future<void> _change(
    CredentialsModel credentials,
    WorkModel work,
    Duration wait,
  ) {
    final done = Completer<void>();
    late final void Function() offCredentials, offWork;
    void finish() {
      if (done.isCompleted) return;
      offCredentials();
      offWork();
      done.complete();
    }

    offCredentials = credentials.subscribe(finish);
    offWork = work.subscribe(finish);
    return done.future.timeout(wait, onTimeout: finish);
  }
}
