import 'dart:convert';
import '../personal/local_life.dart';

/// Stores completed pipeline stages, separately from published results.
/// Callers must revalidate the model contract when reusing a stage.
///
/// Each stage keeps its own deadline: the earliest access expiry of the
/// records it read, fixed when it was paid for (renewed access never extends
/// it). One stage reaching its deadline removes that stage alone, so the
/// oldest record of a sliding window leaving does not discard the rest.
/// [expiresAt] is this run's deadline: work stops at it, and a stage saved
/// without its own deadline takes it.
class ProfilePipelineCheckpoint {
  ProfilePipelineCheckpoint(
    this.persistence, {
    required this.scope,
    required this.expiresAt,
    required this.authorize,
    DateTime Function()? now,
    this.maxBytes = 4 * 1024 * 1024,
  }) : now = now ?? DateTime.now;

  static const storageKey = 'nova.profile.timeline_pipeline.v1';
  static Future<void> _tail = Future.value();
  final LifePersistence persistence;
  final String scope;
  final DateTime expiresAt;
  final Future<void> Function() authorize;
  final DateTime Function() now;
  final int maxBytes;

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

  // Accept JSON itself, not arbitrary objects with a toJson implementation.
  // The depth bound also rejects cycles without overflowing the stack.
  static Object? _copyJson(Object? value, [int depth = 0]) {
    if (depth > 64) throw StateError('invalid_profile_pipeline_checkpoint');
    if (value == null || value is String || value is bool) return value;
    if (value is num && value.isFinite) return value;
    if (value is List) {
      return [for (final item in value) _copyJson(item, depth + 1)];
    }
    if (value is Map && value.keys.every((key) => key is String)) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key as String: _copyJson(entry.value, depth + 1),
      };
    }
    throw StateError('invalid_profile_pipeline_checkpoint');
  }

  Map<String, dynamic> _empty() => {
    'version': 2,
    'scope': scope,
    'entries': <String, dynamic>{},
    'expiry': <String, dynamic>{},
  };

  DateTime? _deadline(Map<String, dynamic> data, String key) {
    final value = (data['expiry'] as Map)[key];
    return value is String ? DateTime.tryParse(value) : null;
  }

  /// Drops stages past their deadline; true when any was dropped.
  bool _prune(Map<String, dynamic> data) {
    final entries = data['entries'] as Map, expiry = data['expiry'] as Map;
    final gone = [
      for (final key in entries.keys)
        if (!now().isBefore(_deadline(data, key as String)!)) key,
    ];
    for (final key in gone) {
      entries.remove(key);
      expiry.remove(key);
    }
    return gone.isNotEmpty;
  }

  Future<Map<String, dynamic>> _read() async {
    final raw = await persistence.read();
    if (raw == null || raw == 'null') return _empty();
    // A stored value over a lowered quota is settled by the next save, which
    // drops the oldest stages; a read never erases what was paid for.
    try {
      final value = jsonDecode(raw);
      if (value is! Map<String, dynamic> ||
          value['version'] != 2 ||
          value['scope'] != scope ||
          value['entries'] is! Map<String, dynamic> ||
          value['expiry'] is! Map<String, dynamic> ||
          !(value['entries'] as Map).values.every(
            (entry) => entry is Map<String, dynamic>,
          ) ||
          !(value['entries'] as Map).keys.every(
            (key) => _deadline(value, key as String) != null,
          )) {
        throw const FormatException('invalid pipeline checkpoint');
      }
      final data = _copyJson(value) as Map<String, dynamic>;
      if (_prune(data)) await persistence.write(jsonEncode(data));
      return data;
    } catch (_) {
      await persistence.write('null');
      return _empty();
    }
  }

  Future<Map<String, dynamic>?> load(String key) => _serial(() async {
    await _check();
    final data = await _read();
    await _check();
    final value = (data['entries'] as Map<String, dynamic>)[key];
    if (value == null) return null;
    // Rechecked after authorization: the deadline may have passed meanwhile.
    if (!now().isBefore(_deadline(data, key)!)) {
      _prune(data);
      await persistence.write(jsonEncode(data));
      return null;
    }
    return _copyJson(value) as Map<String, dynamic>;
  });

  /// [expiresAt] is the stage's own deadline: the earliest access expiry of
  /// the records it read. It is never later than those records allow, and a
  /// stage saved again takes the deadline of the records it read this time.
  Future<void> save(
    String key,
    Map<String, dynamic> value, {
    DateTime? expiresAt,
  }) {
    final deadline = (expiresAt ?? this.expiresAt).toUtc().toIso8601String();
    // Snapshot before joining the queue: a caller may mutate its response
    // while another stage is still writing.
    late final Map<String, dynamic> snapshot;
    try {
      snapshot = _copyJson(value) as Map<String, dynamic>;
    } catch (error, stack) {
      return Future<void>.error(error, stack);
    }
    // A stage too large on its own is not kept, and costs no other stage.
    if (utf8.encode(jsonEncode(snapshot)).length > maxBytes) {
      return Future.value();
    }
    return _serial(() async {
      await _check();
      final data = await _read();
      await _check();
      // Oldest first: a stage saved again moves to the end. Over the quota
      // the oldest stages are dropped. A full store never stops a run.
      final entries = data['entries'] as Map<String, dynamic>
        ..remove(key)
        ..[key] = snapshot;
      final expiry = data['expiry'] as Map<String, dynamic>
        ..remove(key)
        ..[key] = deadline;
      var encoded = jsonEncode(data);
      while (utf8.encode(encoded).length > maxBytes && entries.length > 1) {
        expiry.remove(entries.keys.first);
        entries.remove(entries.keys.first);
        encoded = jsonEncode(data);
      }
      // Not even alone: what was saved before stays as it is.
      if (utf8.encode(encoded).length > maxBytes) return;
      await _check();
      await persistence.write(encoded);
      // Revocation or expiry while writing erases the just-written response.
      await _check();
    });
  }

  Future<void> clear() => invalidate(persistence);
}
