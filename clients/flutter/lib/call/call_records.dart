import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../personal/local_life.dart';
import 'call_task.dart';

/// One finished call NearSide placed or answered: what was said, never audio.
class CallRecord {
  const CallRecord({
    required this.id,
    required this.incoming,
    required this.startedAt,
    required this.status,
    this.number = '',
    this.callee = '',
    this.goal = '',
    this.connectedSeconds = 0,
    this.result = '',
    this.transcript = const [],
  });
  final String id, number, callee, goal, result;
  final bool incoming;
  final DateTime startedAt;
  final CallStatus status;
  final int connectedSeconds;

  /// (spoken by NearSide, text) in call order.
  final List<(bool, String)> transcript;

  static const maxLines = 60, maxLine = 240, maxResult = 600;

  factory CallRecord.fromOutcome(
    CallOutcome outcome, {
    required bool incoming,
    required DateTime endedAt,
    String number = '',
    String callee = '',
    String goal = '',
  }) {
    String cut(String v, int max) {
      final t = v.trim();
      return t.length > max ? String.fromCharCodes(t.runes.take(max)) : t;
    }

    return CallRecord(
      id: '${endedAt.microsecondsSinceEpoch}',
      incoming: incoming,
      startedAt: endedAt.subtract(Duration(milliseconds: outcome.connectedMs)),
      status: outcome.status,
      number: cut(number, 40),
      callee: cut(callee, 80),
      goal: cut(goal, 400),
      connectedSeconds: (outcome.connectedMs / 1000).round(),
      result: cut(outcome.result, maxResult),
      transcript: [
        for (final line in outcome.transcript.take(maxLines))
          if (line.text.trim().isNotEmpty)
            (line.agent, cut(line.text, maxLine)),
      ],
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'incoming': incoming,
    'started_at': startedAt.toUtc().toIso8601String(),
    'status': status.name,
    'number': number,
    'callee': callee,
    'goal': goal,
    'connected_seconds': connectedSeconds,
    'result': result,
    'transcript': [
      for (final (agent, text) in transcript) {'agent': agent, 'text': text},
    ],
  };

  /// Null for anything that is not a record this app wrote.
  static CallRecord? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], started = json['started_at'];
    final time = started is String ? DateTime.tryParse(started) : null;
    if (id is! String || time == null) return null;
    String text(Object? v) => v is String ? v : '';
    final lines = json['transcript'];
    return CallRecord(
      id: id,
      incoming: json['incoming'] == true,
      startedAt: time.toLocal(),
      status: CallStatus.values.firstWhere(
        (s) => s.name == json['status'],
        orElse: () => CallStatus.failed,
      ),
      number: text(json['number']),
      callee: text(json['callee']),
      goal: text(json['goal']),
      connectedSeconds: json['connected_seconds'] is int
          ? json['connected_seconds'] as int
          : 0,
      result: text(json['result']),
      transcript: [
        if (lines is List)
          for (final line in lines)
            if (line is Map && line['text'] is String)
              (line['agent'] == true, line['text'] as String),
      ],
    );
  }
}

/// The call log, newest first, in the platform's encrypted storage on this
/// phone only. Bounded to [limit] records.
class CallRecordStore extends ChangeNotifier {
  CallRecordStore(this.persistence, {this.limit = 100});
  final LifePersistence persistence;
  final int limit;
  List<CallRecord> _records = const [];
  bool _loaded = false;

  /// The stored log exists but could not be read: it is never overwritten,
  /// so a passing keystore failure cannot wipe the history.
  bool _damaged = false;
  bool get damaged => _damaged;
  bool _disposed = false;

  /// A write finishing after the page went away (a call hung up on leaving a
  /// Space) must not notify a disposed store.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _tail = Future.value();

  List<CallRecord> get records => _records;
  bool get loaded => _loaded;

  /// Reads the log once; a read that failed is tried again on the next open.
  Future<void> open() => _serial(() async {
    if (_loaded && !_damaged) return;
    await _openInline();
    notifyListeners();
  });

  /// Throws when the stored log cannot be read, rather than replacing it.
  Future<void> add(CallRecord record) => _serial(() async {
    await _writable();
    await _replace([record, ..._records].take(limit).toList());
  });

  /// Throws when the log could not be rewritten; the record then stays.
  Future<void> remove(String id) => _serial(() async {
    await _writable();
    await _replace([..._records.where((r) => r.id != id)]);
  });

  /// Removes [ids] only, so a call logged meanwhile stays.
  Future<void> removeAll(Set<String> ids) => _serial(() async {
    await _writable();
    await _replace([..._records.where((r) => !ids.contains(r.id))]);
  });

  /// Throws when the log could not be rewritten; the records then stay.
  Future<void> clear() => _serial(() async {
    await _writable();
    await _replace(const []);
  });

  /// Reads again when the last read failed: the keystore may be back.
  Future<void> _writable() async {
    if (!_loaded || _damaged) await _openInline();
    if (_damaged) throw StateError('call_records_unreadable');
  }

  Future<void> _openInline() async {
    _damaged = false;
    String? raw;
    try {
      raw = await persistence.read();
    } catch (_) {
      // The keystore may be briefly unavailable (a locked phone): the stored
      // log is still there, so nothing may replace it until it reads again.
      _records = const [];
      _damaged = true;
      _loaded = true;
      return;
    }
    try {
      final data = raw == null ? null : jsonDecode(raw);
      final list = data is Map ? data['records'] : null;
      _records = [
        if (list is List)
          for (final item in list) ?CallRecord.fromJson(item),
      ];
    } catch (_) {
      // Read but not JSON: no later read can recover it, so it starts over.
      _records = const [];
    }
    _loaded = true;
  }

  /// Shown only once it is on disk, so the list never claims a deletion
  /// that a restart would undo.
  Future<void> _replace(List<CallRecord> next) async {
    await persistence.write(
      jsonEncode({
        'schema_version': 1,
        'records': [for (final r in next) r.toJson()],
      }),
    );
    _records = next;
    notifyListeners();
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }
}
