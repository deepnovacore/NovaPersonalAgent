import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../personal/local_life.dart';
import 'profile_entries.dart';
import 'profile_writer.dart';

class ProfileObservationReuse {
  ProfileObservationReuse(this.recordIds, this.facts);
  final Set<String> recordIds;
  final List<Map<String, dynamic>> facts;
}

/// Only fully validated observations persist, separate from published profiles.
/// All operations and invalidation share one queue across instances.
///
/// Each batch keeps its own deadline, the earliest access expiry of its
/// records when it was observed; renewed access never extends it. A batch
/// past it goes alone. [expiresAt] is this run's deadline: work stops at it,
/// and a batch saved without its own deadline takes it.
class ProfileObservationCheckpoint {
  ProfileObservationCheckpoint(
    this.persistence, {
    required this.scope,
    required this.expiresAt,
    required this.authorize,
    DateTime Function()? now,
    this.maxBytes = 2 * 1024 * 1024,
  }) : now = now ?? DateTime.now;
  static const storageKey = 'nova.profile.observations.v1';
  // The legacy exact-snapshot cache stays untouched during this upgrade.
  static const incrementalStorageKey = 'nova.profile.observations.v2';
  static const algorithm = 'profile-candidates-v6';
  static Future<void> _tail = Future.value();
  final LifePersistence persistence;
  final String scope;
  final DateTime expiresAt;
  final Future<void> Function() authorize;
  final DateTime Function() now;
  final int maxBytes;
  static String digest(Object value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();

  static Future<T> _serial<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static Future<void> invalidate(LifePersistence persistence) =>
      _serial(() => persistence.write('null'));

  Future<void> _check() async {
    try {
      if (!now().isBefore(expiresAt)) throw StateError('source_expired');
      await authorize();
      if (!now().isBefore(expiresAt)) throw StateError('source_expired');
    } catch (_) {
      await persistence.write('null');
      rethrow;
    }
  }

  static DateTime? _deadline(Map<String, dynamic> data, Object? key) {
    final value = (data['expiry'] as Map)[key];
    return value is String ? DateTime.tryParse(value) : null;
  }

  /// Drops batches past their deadline; true when any was dropped.
  bool _prune(Map<String, dynamic> data) {
    final batches = data['batches'] as Map;
    final gone = [
      for (final key in batches.keys)
        if (!now().isBefore(_deadline(data, key)!)) key,
    ];
    for (final key in gone) {
      batches.remove(key);
      (data['expiry'] as Map).remove(key);
      (data['manifests'] as Map?)?.remove(key);
    }
    return gone.isNotEmpty;
  }

  Future<Map<String, dynamic>> _read() async {
    final empty = <String, dynamic>{
      'version': 2,
      'scope': scope,
      'batches': <String, dynamic>{},
      'expiry': <String, dynamic>{},
    };
    final raw = await persistence.read();
    if (raw == null || raw == 'null') return empty;
    try {
      if (utf8.encode(raw).length > maxBytes) {
        throw const FormatException('size');
      }
      final value = jsonDecode(raw);
      if (value is! Map<String, dynamic> ||
          value['version'] != 2 ||
          value['scope'] != scope ||
          value['batches'] is! Map<String, dynamic> ||
          value['expiry'] is! Map<String, dynamic> ||
          !(value['batches'] as Map).keys.every(
            (key) => _deadline(value, key) != null,
          )) {
        throw const FormatException('scope');
      }
      if (_prune(value)) await persistence.write(jsonEncode(value));
      return value;
    } catch (_) {
      await persistence.write('null');
      return empty;
    }
  }

  /// Cached candidates must still be valid items citing their own batch.
  static List<Map<String, dynamic>>? _validated(
    Object? value,
    List<Map<String, dynamic>> messages,
  ) {
    final allowed = messages.map((m) => m['evidence_id']).toSet();
    if (value is! List || value.length > ProfileWriter.maxBatchCandidates) {
      return null;
    }
    final result = <Map<String, dynamic>>[];
    for (final fact in value) {
      if (fact is! Map || fact['section'] is! String) return null;
      final section = fact['section'] as String;
      final item = profileCandidate(section, fact);
      if (item == null) return null;
      final refs = item['refs'] as List;
      if (refs.length > ProfileWriter.maxObservationRefs ||
          !refs.every(allowed.contains)) {
        return null;
      }
      result.add({'section': section, ...item});
    }
    return result;
  }

  Future<List<Map<String, dynamic>>?> load(
    List<Map<String, dynamic>> messages,
  ) => _serial(() async {
    await _check();
    final data = await _read(), key = digest(messages);
    await _check();
    if (_prune(data)) await persistence.write(jsonEncode(data));
    final value = (data['batches'] as Map)[key];
    if (value == null) return null;
    final validated = _validated(value, messages);
    if (validated == null) {
      (data['batches'] as Map).remove(key);
      (data['expiry'] as Map).remove(key);
      await persistence.write(jsonEncode(data));
      await _check();
    }
    // Rechecked after authorization: the deadline may have passed meanwhile.
    if (_prune(data)) {
      await persistence.write(jsonEncode(data));
      return null;
    }
    return validated;
  });

  /// [expiresAt] is the batch's own deadline: the earliest access expiry of
  /// its records.
  Future<void> save(
    List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> facts, {
    DateTime? expiresAt,
  }) => _serial(() async {
    await _check();
    final valid = _validated(facts, messages);
    if (valid == null) throw StateError('invalid_profile_observations');
    final data = await _read();
    final manifests =
        data.putIfAbsent('manifests', () => <String, dynamic>{}) as Map;
    final ids = messages.map((message) => message['evidence_id']).toSet();
    // Replacing an edited batch also removes its old contextual observations.
    for (final key in manifests.keys.toList()) {
      final previous = manifests[key];
      if (previous is! List ||
          previous.any(
            (record) => record is! Map || ids.contains(record['evidence_id']),
          )) {
        manifests.remove(key);
        (data['batches'] as Map).remove(key);
        (data['expiry'] as Map).remove(key);
      }
    }
    final key = digest(messages);
    // Re-inserted so map order stays oldest first.
    (data['batches'] as Map).remove(key);
    manifests.remove(key);
    (data['batches'] as Map)[key] = valid;
    (data['expiry'] as Map)
      ..remove(key)
      ..[key] = (expiresAt ?? this.expiresAt).toUtc().toIso8601String();
    manifests[key] = [
      for (final record in messages)
        {'evidence_id': record['evidence_id'], 'digest': digest(record)},
    ];
    // Over the quota the oldest batches go first; a full store never stops
    // a run.
    var encoded = jsonEncode(data);
    final batches = data['batches'] as Map;
    while (utf8.encode(encoded).length > maxBytes && batches.length > 1) {
      final oldest = batches.keys.first;
      batches.remove(oldest);
      manifests.remove(oldest);
      (data['expiry'] as Map).remove(oldest);
      encoded = jsonEncode(data);
    }
    // Not even alone: what was saved before stays as it is.
    if (utf8.encode(encoded).length > maxBytes) return;
    await _check();
    await persistence.write(encoded);
    // A source revocation during the write must erase the just-written cache.
    await _check();
  });

  /// Reuse only complete original contexts; any edited/deleted member makes
  /// that entire batch eligible for observation again.
  Future<ProfileObservationReuse> loadReusable(
    List<Map<String, dynamic>> messages,
  ) => _serial(() async {
    await _check();
    final data = await _read();
    final current = {
      for (final record in messages) record['evidence_id']: record,
    };
    final manifests = data['manifests'];
    final covered = <String>{}, facts = <Map<String, dynamic>>[];
    var changed = false;
    if (manifests is Map) {
      for (final key in manifests.keys.toList()) {
        final raw = manifests[key];
        final records =
            raw is List && raw.every((item) => item is Map<String, dynamic>)
            ? raw.cast<Map<String, dynamic>>()
            : null;
        final valid =
            records == null ||
                records.any(
                  (record) =>
                      !current.containsKey(record['evidence_id']) ||
                      digest(current[record['evidence_id']]!) !=
                          record['digest'],
                ) ||
                digest([
                      for (final record in records)
                        current[record['evidence_id']],
                    ]) !=
                    key
            ? null
            : _validated((data['batches'] as Map)[key], records);
        if (valid == null) {
          manifests.remove(key);
          (data['batches'] as Map).remove(key);
          (data['expiry'] as Map).remove(key);
          changed = true;
          continue;
        }
        covered.addAll(
          records!.map((record) => record['evidence_id'] as String),
        );
        facts.addAll(valid);
      }
    } else if (manifests != null) {
      data.remove('manifests');
      data['batches'] = <String, dynamic>{};
      changed = true;
    }
    await _check();
    if (changed) {
      await persistence.write(jsonEncode(data));
      await _check();
    }
    // Rechecked after authorization: a deadline passing meanwhile is rare;
    // this round then reuses nothing and observes again.
    if (_prune(data)) {
      await persistence.write(jsonEncode(data));
      return ProfileObservationReuse({}, []);
    }
    return ProfileObservationReuse(covered, facts);
  });

  Future<void> clear() => invalidate(persistence);
}
