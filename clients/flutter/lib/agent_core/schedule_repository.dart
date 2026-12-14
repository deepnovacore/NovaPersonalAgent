import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../personal/local_life.dart';
import '../personal/life_reducer.dart';
import '../protocol/request_id.dart';
import 'schedule_time.dart';

/// Fixed local owner. Sharing a definition never enables another scheduler.
class ScheduleRepository extends ChangeNotifier {
  ScheduleRepository(
    this.persistence, {
    required this.deviceId,
    required this.clock,
    DateTime Function()? now,
    this.purgeRun,
  }) : now = now ?? DateTime.now;

  /// Runs kept per rule. Ten covers two working weeks of a daily rule while
  /// bounding the per-run keychain entries (two each) at 64 rules to 1280 and
  /// keeping typical run records far below the 2 MB snapshot limit.
  static const runsKeptPerSchedule = 10;
  static const permissions = {'read_only', 'confirm', 'auto'};

  /// A run in one of these states no longer holds its rule's next slot.
  static const _settled = {
    'completed',
    'cancelled',
    'failed',
    'outcome_unknown',
    'deferred',
    'skipped',
    'missed',
  };

  /// The model of a definition another device made (15 §3.6): the phone's
  /// own model, whichever it is when the run starts.
  static const spaceProvider = 'space|current';

  /// Removes one run's task and tool-journal storage outside this snapshot.
  final Future<void> Function(String runId)? purgeRun;
  final LifePersistence persistence;
  final String deviceId;
  final ScheduleClock clock;
  final DateTime Function() now;

  /// Called after a rule is saved: its runs will notify, so the foreground
  /// shell asks for notification permission here. Headless engines leave it
  /// unset and never prompt.
  void Function()? onCreated;
  Map<String, dynamic> _data = {'version': 1, 'items': [], 'runs': []};
  Future<void> _tail = Future.value();
  bool _disposed = false;
  List<Map<String, dynamic>> get items =>
      (_data['items'] as List).map((e) => copyJson(e)).toList();
  List<Map<String, dynamic>> get runs =>
      (_data['runs'] as List).map((e) => copyJson(e)).toList();
  Map<String, dynamic> run(String id) =>
      runs.firstWhere((e) => e['run_id'] == id);
  Future<void> open() async {
    final raw = await persistence.read();
    if (raw != null) {
      final value = jsonDecode(raw) as Map<String, dynamic>;
      if (value['version'] != 1) throw StateError('schedule_schema');
      _data = value;
    }
    await _write((data) async {
      for (final run in data['runs'] as List) {
        if (['bound', 'running', 'waiting_approval'].contains(run['status'])) {
          run['status'] = 'outcome_unknown';
          run['reason'] = 'process_interrupted';
        }
      }
      for (final item in data['items'] as List) {
        if (permissions.contains(item['permission'])) continue;
        if (item['permission'] != null) {
          // An unreadable explicit value is not a legacy rule: fail closed.
          item['permission'] = 'read_only';
          item['permission_migrated'] = true;
          continue;
        }
        // Never widen: only workspace writes ever ran without asking.
        final context = item['context'] as Map,
            asked = context['life'] == true || context['web'] == true;
        item['permission'] = context['workspace'] != true
            ? 'read_only'
            : asked
            ? 'confirm'
            : 'auto';
        if (item['permission'] == 'confirm' || context['life'] == true) {
          item['permission_migrated'] = true;
        }
      }
      for (final item in data['items'] as List) {
        _evict(data, item['id']);
      }
    });
    await _drainPurges();
  }

  void _evict(Map<String, dynamic> data, Object? scheduleId) {
    final runs = data['runs'] as List,
        // Only finished runs count and go; a live or parked run is neither.
        finished = runs
            .where(
              (r) =>
                  r['schedule_id'] == scheduleId &&
                  r['status'] != 'deferred' &&
                  _settled.contains(r['status']),
            )
            .toList();
    for (var i = 0; i < finished.length - runsKeptPerSchedule; i++) {
      _discard(data, finished[i]);
    }
  }

  void _discard(Map<String, dynamic> data, Map run) {
    (data['runs'] as List).remove(run);
    if (purgeRun != null) {
      data['purge_pending'] = [
        ...?(data['purge_pending'] as List?),
        run['run_id'],
      ];
    }
  }

  /// The snapshot is durable before storage is deleted; a failed delete stays
  /// queued and is retried on the next open or eviction.
  Future<void> _drainPurges() async {
    final pending = List<String>.from(_data['purge_pending'] as List? ?? []);
    if (pending.isEmpty || purgeRun == null) return;
    final done = <String>{};
    for (final id in pending) {
      try {
        await purgeRun!(id);
        done.add(id);
      } catch (_) {
        // Retried later.
      }
    }
    if (done.isEmpty || _disposed) return;
    await _write((data) async {
      data['purge_pending'] = [
        for (final id in data['purge_pending'] as List)
          if (!done.contains(id)) id,
      ];
    });
  }

  Future<T> _write<T>(Future<T> Function(Map<String, dynamic>) change) {
    final result = _tail.then((_) async {
      if (_disposed) throw StateError('schedule_disposed');
      final next = copyJson(_data);
      final result = await change(next);
      final text = jsonEncode(next);
      if (text.length > 2000000) throw StateError('schedule_capacity');
      await persistence.write(text);
      _data = next;
      if (!_disposed) notifyListeners();
      return result;
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _validate(Map<String, dynamic> input) {
    if (input.keys.toSet().difference({
      'title',
      'goal',
      'acceptance',
      'rule',
      'provider',
      'context',
      'permission',
    }).isNotEmpty) {
      throw StateError('invalid_schedule');
    }
    // As long as the shared definition allows (desktop `scheduleInputSchema`:
    // goal 16,000; up to 64 acceptance lines of 2,000, joined here), so an
    // edit from a computer always imports.
    const limits = {
      'title': 8000,
      'goal': 16000,
      'acceptance': 64 * 2000 + 63,
      'provider': 8000,
    };
    for (final MapEntry(key: field, value: max) in limits.entries) {
      if (input[field] is! String ||
          (input[field] as String).trim().isEmpty ||
          (input[field] as String).length > max) {
        throw StateError('invalid_schedule');
      }
    }
    if (input.containsKey('permission') &&
        !permissions.contains(input['permission'])) {
      throw StateError('invalid_schedule');
    }
    if (input['context'] is! Map ||
        (input['context'] as Map).keys.toSet().difference({
          'life',
          'web',
          'workspace',
          'messages',
        }).isNotEmpty ||
        input['context']['life'] is! bool ||
        input['context']['web'] is! bool ||
        ((input['context'] as Map).containsKey('workspace') &&
            input['context']['workspace'] is! bool) ||
        ((input['context'] as Map).containsKey('messages') &&
            input['context']['messages'] is! bool)) {
      throw StateError('invalid_context');
    }
  }

  Map<String, dynamic> _owned(
    Map<String, dynamic> data,
    String id,
    int revision,
  ) {
    final item = (data['items'] as List)
        .where((e) => e['id'] == id)
        .firstOrNull;
    if (item == null ||
        item['owner_device_id'] != deviceId ||
        item['revision'] != revision) {
      throw StateError('stale_schedule');
    }
    return item as Map<String, dynamic>;
  }

  /// Saves a new schedule. [setupConversation] is the chat it was set up
  /// in, kept on this phone only: the schedule's page links back to it, and
  /// the task list leaves that chat to the schedule.
  Future<Map<String, dynamic>> create(
    Map<String, dynamic> input, {
    String? setupConversation,
  }) async {
    final item = await _create(input, setupConversation);
    onCreated?.call();
    return item;
  }

  Future<Map<String, dynamic>> _create(
    Map<String, dynamic> input,
    String? setupConversation,
  ) => _write((data) async {
    _validate(input);
    final rule = Map<String, dynamic>.from(input['rule'] as Map),
        instant = now().toUtc();
    final next = await clock.next(rule, instant);
    if (next == null) throw StateError('schedule_in_past');
    if ((data['items'] as List).length >= 64) {
      throw StateError('schedule_capacity');
    }
    final item = {
      // Absent means the narrowest mode, never an implicit grant.
      'permission': 'read_only',
      ...copyJson(input),
      'id': requestId(),
      'owner_device_id': deviceId,
      'revision': 1,
      'enabled': true,
      'cursor': instant.toIso8601String(),
      'next_slot': next,
      'missed_count': 0,
      'dst_gap_count': 0,
      'setup_conversation': ?setupConversation,
    };
    (data['items'] as List).add(item);
    return copyJson(item);
  });

  /// Replaces the user-authored fields. Runs already claimed keep the
  /// definition they were authorized with.
  Future<Map<String, dynamic>> update(
    String id,
    int revision,
    Map<String, dynamic> input,
  ) => _write((data) async {
    final item = _owned(data, id, revision);
    _validate(input);
    final rule = Map<String, dynamic>.from(input['rule'] as Map);
    if (jsonEncode(rule) != jsonEncode(item['rule'])) {
      final instant = now().toUtc(), next = await clock.next(rule, instant);
      if (next == null) throw StateError('schedule_in_past');
      item['cursor'] = instant.toIso8601String();
      item['next_slot'] = next;
    } else {
      await clock.validate(rule);
    }
    item
      ..addAll({'permission': 'read_only', ...copyJson(input)})
      ..remove('permission_migrated')
      ..['revision'] = revision + 1;
    return copyJson(item);
  });

  Future<void> delete(String id, int revision) async {
    await _write((data) async {
      final item = _owned(data, id, revision);
      final mine = (data['runs'] as List)
          .where((r) => r['schedule_id'] == id)
          .toList();
      if (mine.any(
        (r) => ['bound', 'running', 'waiting_approval'].contains(r['status']),
      )) {
        throw StateError('schedule_running');
      }
      (data['items'] as List).remove(item);
      for (final run in mine) {
        _discard(data, run);
      }
    });
    await _drainPurges();
  }

  /// A definition from the Space (15 §3.6), under its Space id: created or
  /// replaced here. [space] keeps the shared fields the phone has no place
  /// for. A one-off whose time has passed is kept, with no next slot.
  Future<void> adoptShared(
    String id,
    Map<String, dynamic> input,
    bool enabled,
    Map<String, dynamic> space, {
    int? expectedRevision,
  }) => _write((data) async {
    _validate(input);
    final rule = Map<String, dynamic>.from(input['rule'] as Map);
    await clock.validate(rule);
    final instant = now().toUtc(),
        item =
            (data['items'] as List).where((e) => e['id'] == id).firstOrNull
                as Map<String, dynamic>?;
    if (item == null) {
      // Deleted here since it was read: the deletion goes out, not this.
      if (expectedRevision != null) throw StateError('stale_schedule');
      if ((data['items'] as List).length >= 64) {
        throw StateError('schedule_capacity');
      }
      (data['items'] as List).add({
        ...copyJson(input),
        'id': id,
        'owner_device_id': deviceId,
        'revision': 1,
        'enabled': enabled,
        'cursor': instant.toIso8601String(),
        'next_slot': enabled ? await clock.next(rule, instant) : null,
        'missed_count': 0,
        'dst_gap_count': 0,
        'space': copyJson(space),
      });
      return;
    }
    if (item['revision'] != expectedRevision) {
      throw StateError('stale_schedule');
    }
    final moved =
        jsonEncode(rule) != jsonEncode(item['rule']) ||
        (enabled && item['enabled'] != true);
    item
      ..addAll(copyJson(input))
      ..remove('permission_migrated')
      ..['owner_device_id'] = deviceId
      ..['enabled'] = enabled
      ..['space'] = copyJson(space)
      ..['revision'] = (item['revision'] as int) + 1;
    if (moved) {
      final cursor = DateTime.parse(item['cursor']);
      final after = instant.isAfter(cursor) ? instant : cursor;
      item['cursor'] = after.toIso8601String();
      item['next_slot'] = enabled ? await clock.next(rule, after) : null;
    }
  });

  /// A definition removed from the Space. A run still going keeps it, paused,
  /// until it ends (the next mirror pass removes it then).
  Future<void> archiveShared(String id) async {
    await _write((data) async {
      final item = (data['items'] as List)
          .where((e) => e['id'] == id)
          .firstOrNull;
      if (item == null) return;
      final mine = (data['runs'] as List)
          .where((r) => r['schedule_id'] == id)
          .toList();
      if (mine.any(
        (r) => ['bound', 'running', 'waiting_approval'].contains(r['status']),
      )) {
        item['enabled'] = false;
        return;
      }
      (data['items'] as List).remove(item);
      for (final run in mine) {
        _discard(data, run);
      }
    });
    await _drainPurges();
  }

  /// A queued run another device won, or that nobody ran in time.
  Future<void> settleElsewhere(String runId, String status, String reason) =>
      _checkpoint(
        runId,
        run(runId)['control_revision'] as int,
        status,
        reason: reason,
      );

  /// The latest slot nobody ran here, and who was to run it then (board
  /// B ④ shows it; the executor may change later).
  static void _noteMissed(Map item, String slot) {
    item['missed_at'] = slot;
    item['missed_executor'] =
        (item['space'] as Map?)?['executor'] as String? ?? 'auto';
  }

  /// This phone claimed [runId]'s slot in place of the owner (T7): "补做".
  Future<void> markTookOver(String runId) => _write((data) async {
    final run = (data['runs'] as List)
        .where((r) => r['run_id'] == runId)
        .firstOrNull;
    if (run != null) run['took_over'] = true;
  });

  /// Which device of the Space runs it: `auto` or a member id (15 §3.6). It
  /// goes out with the definition; the phone keeps it in `space`.
  Future<void> setExecutor(String id, int revision, String executor) =>
      _write((data) async {
        if (!RegExp(r'^(auto|[A-Za-z0-9_-]{1,256})$').hasMatch(executor)) {
          throw ArgumentError('invalid_executor');
        }
        final item = _owned(data, id, revision);
        item['space'] = {
          ...?(item['space'] as Map?)?.cast<String, dynamic>(),
          'executor': executor,
        };
        item['revision'] = (item['revision'] as int) + 1;
      });

  Future<void> setEnabled(String id, int revision, bool enabled) =>
      _write((data) async {
        final item = _owned(data, id, revision);
        item['enabled'] = enabled;
        item['revision'] = (item['revision'] as int) + 1;
        if (enabled) {
          final cursor = DateTime.parse(item['cursor']);
          final after = now().isAfter(cursor) ? now() : cursor;
          item['cursor'] = after.toUtc().toIso8601String();
          item['next_slot'] = await clock.next(
            Map<String, dynamic>.from(item['rule']),
            after,
          );
        }
      });
  Future<List<Map<String, dynamic>>> claimDue() async {
    final claimed = await _claimDue();
    await _drainPurges();
    return claimed;
  }

  Future<List<Map<String, dynamic>>> _claimDue() => _write((data) async {
    final claimed = <Map<String, dynamic>>[], instant = now().toUtc();
    for (final item in data['items'] as List) {
      if (item['enabled'] != true || item['owner_device_id'] != deviceId) {
        continue;
      }
      final after = DateTime.parse(item['cursor']);
      if (!instant.isAfter(after)) continue;
      final rule = Map<String, dynamic>.from(item['rule'] as Map),
          due = await clock.due(rule, after, instant);
      item['cursor'] = instant.toIso8601String();
      item['next_slot'] = await clock.next(rule, instant);
      item['missed_count'] = (item['missed_count'] as int) + due.missed;
      if (due.lastMissed != null) _noteMissed(item, due.lastMissed!);
      item['dst_gap_count'] = (item['dst_gap_count'] as int) + due.gaps.length;
      if (due.latest == null) continue;
      // Epoch is intentionally absent: a relationship change is not a new slot.
      final id = lifeFingerprint({
        'owner': deviceId,
        'schedule': item['id'],
        'slot': due.latest!['slot_key'],
      });
      if ((data['runs'] as List).any((r) => r['run_id'] == id)) continue;
      if ((data['runs'] as List).any(
        (r) =>
            r['schedule_id'] == item['id'] && !_settled.contains(r['status']),
      )) {
        item['missed_count'] = (item['missed_count'] as int) + 1;
        _noteMissed(item, due.latest!['scheduled_at'] as String);
        continue;
      }
      final run = {
        'run_id': id,
        'schedule_id': item['id'],
        'definition': copyJson(item),
        'slot': due.latest,
        'status': 'claimed',
        'control_revision': 0,
        'task_id': null,
        'claimed_at': instant.toIso8601String(),
      };
      // A newer slot replaces a run still parked for foreground approval.
      for (final old in data['runs'] as List) {
        if (old['schedule_id'] == item['id'] && old['status'] == 'deferred') {
          old['status'] = 'failed';
          old['reason'] = 'superseded_by_next_slot';
        }
      }
      (data['runs'] as List).add(run);
      _evict(data, item['id']);
      claimed.add(copyJson(run));
    }
    return claimed;
  });

  /// A run of [scheduleId] now, outside its rule (developer tests). The rule's
  /// own slots, cursor and missed counts are left as they were.
  Future<Map<String, dynamic>> claimManual(String scheduleId) =>
      _write((data) async {
        final item = (data['items'] as List).firstWhere(
          (e) => e['id'] == scheduleId,
          orElse: () => throw StateError('schedule_not_found'),
        );
        if ((data['runs'] as List).any(
          (r) =>
              r['schedule_id'] == scheduleId && !_settled.contains(r['status']),
        )) {
          throw StateError('schedule_running');
        }
        // Whole milliseconds: the Space's claim names this moment as its slot.
        final instant = DateTime.fromMillisecondsSinceEpoch(
          now().millisecondsSinceEpoch,
          isUtc: true,
        ).toIso8601String();
        final slot = {
          'scheduled_at': instant,
          'local_date': instant.substring(0, 10),
          'local_time': (item['rule'] as Map)['time'],
          'slot_key': 'manual:$instant',
        };
        final run = {
          'run_id': lifeFingerprint({
            'owner': deviceId,
            'schedule': scheduleId,
            'slot': slot['slot_key'],
          }),
          'schedule_id': scheduleId,
          'definition': copyJson(item),
          'slot': slot,
          'trigger': 'manual',
          'status': 'claimed',
          'control_revision': 0,
          'task_id': null,
          'claimed_at': instant,
        };
        (data['runs'] as List).add(run);
        _evict(data, scheduleId);
        return copyJson(run);
      });

  Future<void> bindTask(String id, String taskId) => _write((data) async {
    final run = (data['runs'] as List).firstWhere((e) => e['run_id'] == id);
    if (run['status'] != 'claimed' || run['task_id'] != null) {
      throw StateError('run_already_bound');
    }
    run['task_id'] = taskId;
    run['status'] = 'bound';
  });
  Future<void> checkpoint(
    String id,
    int revision,
    String status, {
    String? reason,
    String? detail,
  }) async {
    await _checkpoint(id, revision, status, reason: reason, detail: detail);
    await _drainPurges();
  }

  Future<void> _checkpoint(
    String id,
    int revision,
    String status, {
    String? reason,
    String? detail,
  }) => _write((data) async {
    final run = (data['runs'] as List).firstWhere((e) => e['run_id'] == id);
    if (run['control_revision'] != revision ||
        [
          'cancelled',
          'completed',
          'outcome_unknown',
          'failed',
        ].contains(run['status'])) {
      throw StateError('stale_run');
    }
    const transitions = {
      // 15 §3.2: another device won the slot, or nobody ran it in time.
      'claimed': {'failed', 'skipped', 'missed'},
      'bound': {'running', 'failed'},
      'running': {
        'waiting_approval',
        'completed',
        'failed',
        'outcome_unknown',
        'deferred',
      },
      'waiting_approval': {'running', 'outcome_unknown', 'deferred'},
    };
    if (!(transitions[run['status']] ?? {}).contains(status)) {
      throw StateError('invalid_run_transition');
    }
    run['status'] = status;
    if (reason != null) run['reason'] = reason;
    // What the provider or the exception said, beside the code: the code
    // alone often reads as "check the task" (feedback 12-14).
    final said = detail?.trim();
    if (said != null && said.isNotEmpty && said != reason) {
      run['reason_detail'] = said.length > 500 ? said.substring(0, 500) : said;
    }
    _evict(data, run['schedule_id']);
  });

  /// A run parked for foreground approval either starts over or is closed.
  /// Nothing beyond reads ran before it was parked, so a restart is safe.
  Future<void> releaseDeferred(String id, {required bool resume}) =>
      _write((data) async {
        final run = (data['runs'] as List).firstWhere((e) => e['run_id'] == id);
        if (run['status'] != 'deferred') throw StateError('stale_run');
        if (resume) {
          run['status'] = 'claimed';
          run['task_id'] = null;
          run.remove('reason');
        } else {
          run['status'] = 'failed';
          run['reason'] = 'foreground_confirmation_expired';
        }
      });
  Future<void> cancel(String id, int revision) => _write((data) async {
    final run = (data['runs'] as List).firstWhere((e) => e['run_id'] == id);
    if (run['control_revision'] != revision ||
        ['completed', 'cancelled'].contains(run['status'])) {
      throw StateError('stale_run');
    }
    run['control_revision'] = revision + 1;
    run['status'] = 'cancelled';
  });
  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
