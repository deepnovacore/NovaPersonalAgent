import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../agent_core/schedule_repository.dart';
import '../agent_core/scheduled_agent_runner.dart';
import 'push_notice.dart';
import 'schedule_plan.dart';
import 'space_logs.dart';
import 'sync_crypto.dart' show randomBytes, b64u, sha256b64u;
import 'work_log.dart';

// 15 §3 (P6) on the phone, mirroring runtime/src/personal-agent/space-schedules.ts:
// - Definitions (16 §2 `schedule.define` / `schedule.remove`, 15 §3.6) mirror
//   both ways between the `work` log and the phone's ScheduleRepository; a
//   local edit not yet synced wins, otherwise the log's.
// - Before a queued run starts, the planner (15 §3.2–3.3, T7) decides whether
//   this phone claims the slot; it runs only after its `schedule.claim` reads
//   back `won`, and only in the foreground.
// - A run this phone settled writes `schedule.result` and notices the other
//   phones with content (12 §2.7.1).

final _workId = RegExp(r'^[A-Za-z0-9_.:-]{1,128}$');

/// The shared definition's limits (desktop `scheduleInputSchema`).
const _titleMax = 200, _goalMax = 16000, _acceptanceMax = 2000;

String _canon(Object? v) => switch (v) {
  Map m =>
    '{${(m.keys.map((k) => '$k').toList()..sort()).map((k) => '${jsonEncode(k)}:${_canon(m[k])}').join(',')}}',
  List l => '[${l.map(_canon).join(',')}]',
  _ => jsonEncode(v),
};
String _hash(Object? v) => sha256b64u(utf8.encode(_canon(v)));

/// A shared definition as it reads now: one saved before `messages` existed
/// does not read messages.
Map<String, dynamic> _current(Map<String, dynamic> def) => {
  ...def,
  'context': {'messages': false, ...(def['context'] as Map)},
};

/// Whether a recorded hash (the last agreed, or the one waited for) is
/// [def]'s, also as it was hashed before `messages` existed: an upgrade alone
/// is not an edit to send out, nor news to adopt (as on the desktop).
bool _recorded(String? h, Map<String, dynamic>? def) {
  if (def == null) return h == 'gone';
  if (h == _hash(def)) return true;
  final context = def['context'] as Map;
  if (context['messages'] != false) return false;
  return h ==
      _hash({
        ...def,
        'context': {...context}..remove('messages'),
      });
}

/// The hash of a schedule's shared definition, as the desktop computes it:
/// "立即执行" on another device sends it, so that device runs only the
/// version this phone shows.
String sharedDefinitionHash(Map<String, dynamic> item) =>
    _hash(sharedDefinition(item));

/// The hash of a shared definition as given, as the log's are compared.
String definitionHash(Map<String, dynamic> def) => _hash(def);

/// A notice tag, as the desktop's: one per schedule, so its notices replace
/// each other.
String noticeTag(String schedule) =>
    sha256b64u(utf8.encode('schedule\u0000$schedule')).substring(0, 22);

/// Whether [def] has the shared definition's shape (15 §3.6); this phone
/// reads only what it knows, so an extra field is another device's newer
/// shape.
bool validSharedDefinition(Object? def) {
  if (def is! Map) return false;
  const keys = {
    'v',
    'title',
    'goal',
    'acceptance',
    'rule',
    'context',
    'executor',
    'permission',
    'enabled',
  };
  if (def.keys.toSet().difference(keys).isNotEmpty ||
      keys.difference(def.keys.toSet()).isNotEmpty) {
    return false;
  }
  bool text(Object? v, int max) =>
      v is String && v.trim().isNotEmpty && v.length <= max;
  final acceptance = def['acceptance'], context = def['context'];
  const contextKeys = {
    'todos',
    'goals',
    'tasks',
    'memory',
    'knowledge',
    'messages',
    'search',
  };
  return def['v'] == 1 &&
      text(def['title'], _titleMax) &&
      text(def['goal'], _goalMax) &&
      acceptance is List &&
      acceptance.isNotEmpty &&
      acceptance.length <= 64 &&
      acceptance.every((a) => text(a, _acceptanceMax)) &&
      def['rule'] is Map &&
      context is Map &&
      context.keys.every(contextKeys.contains) &&
      // `messages` came after the other scopes: absent reads as false.
      contextKeys.every(
        (k) =>
            context[k] is bool || (k == 'messages' && !context.containsKey(k)),
      ) &&
      def['executor'] is String &&
      RegExp(r'^(auto|[A-Za-z0-9_-]{1,256})$').hasMatch(def['executor']) &&
      const {'read_only', 'auto'}.contains(def['permission']) &&
      def['enabled'] is bool;
}

/// The phone's scopes from the shared seven. The phone's `life` reaches all
/// its records at once, so it is granted only when all four record scopes are:
/// a narrower shared grant never widens here. `messages` (connected messages)
/// maps one to one; the phone has no files, so `knowledge` stays as shared.
({bool life, bool web, bool messages}) _scopes(Map context) => (
  life:
      context['todos'] == true &&
      context['goals'] == true &&
      context['tasks'] == true &&
      context['memory'] == true,
  web: context['search'] == true,
  messages: context['messages'] == true,
);

String _clip(String text, int max) =>
    text.length <= max ? text : text.substring(0, max);

/// The shared definition of a phone schedule (15 §3.6). What the phone has no
/// place for (several acceptance lines, the seven scopes, the executor) comes
/// from the last shared version while the phone's own fields still agree
/// with it.
Map<String, dynamic> sharedDefinition(Map<String, dynamic> item) {
  final space = (item['space'] as Map?) ?? const {};
  final context = item['context'] as Map;
  final life = context['life'] == true,
      web = context['web'] == true,
      messages = context['messages'] == true;
  final acceptance = item['acceptance'] as String;
  final kept = space['acceptance'];
  final keptContext = space['context'];
  final permission = item['permission'] == 'auto' ? 'auto' : 'read_only';
  return {
    'v': 1,
    // Clipped, then trimmed: the desktop trims what it reads, and the hash
    // must be the same on both sides.
    'title': _clip((item['title'] as String).trim(), _titleMax).trim(),
    'goal': _clip((item['goal'] as String).trim(), _goalMax).trim(),
    'acceptance': kept is List && kept.join('\n') == acceptance
        ? List<String>.from(kept)
        : [_clip(acceptance.trim(), _acceptanceMax).trim()],
    'rule': item['rule'],
    'context': _context(keptContext, life: life, web: web, messages: messages),
    'executor': space['executor'] is String ? space['executor'] : 'auto',
    // `confirm` (ask first) is unattended `read_only` to the others.
    'permission':
        space['permission'] is String &&
            _permission(space['permission'], item['permission']) ==
                item['permission']
        ? space['permission']
        : permission,
    'enabled': item['enabled'] == true,
  };
}

/// The seven scopes for the phone's three: what the phone changed, the rest
/// as last shared.
Map<String, bool> _context(
  Object? kept, {
  required bool life,
  required bool web,
  required bool messages,
}) {
  final out = kept is Map
      ? Map<String, bool>.from(kept)
      : {
          'todos': false,
          'goals': false,
          'tasks': false,
          'memory': false,
          'knowledge': false,
          'messages': false,
          'search': false,
        };
  final was = _scopes(out);
  if (was.life != life) {
    for (final k in const ['todos', 'goals', 'tasks', 'memory']) {
      out[k] = life;
    }
  }
  if (was.web != web) out['search'] = web;
  // The form's switch (board schedule-run-now-1212 ①): off is sent too.
  out['messages'] = messages;
  return out;
}

/// The phone's permission for a shared one: `auto` stays `auto`; `read_only`
/// keeps a phone's own `confirm`.
String _permission(Object? shared, Object? current) => shared == 'auto'
    ? 'auto'
    : current == 'confirm'
    ? 'confirm'
    : 'read_only';

/// A shared definition as the phone's schedule input, keeping what only the
/// phone has (its model, its workspace scope) from [current].
Map<String, dynamic> phoneInput(
  Map<String, dynamic> def,
  Map<String, dynamic>? current,
) {
  final scopes = _scopes(def['context'] as Map);
  final workspace = (current?['context'] as Map?)?['workspace'];
  return {
    'title': def['title'],
    'goal': def['goal'],
    'acceptance': (def['acceptance'] as List).join('\n'),
    'rule': Map<String, dynamic>.from(def['rule'] as Map),
    'provider': current?['provider'] ?? ScheduleRepository.spaceProvider,
    'context': {
      'life': scopes.life,
      'web': scopes.web,
      if (workspace is bool) 'workspace': workspace,
      if (scopes.messages) 'messages': true,
    },
    'permission': _permission(def['permission'], current?['permission']),
  };
}

/// Whether a task reads connected messages: the log's definition decides,
/// else the local copy.
bool _readsMessages(Object? def, Map? item) {
  final context = def is Map ? def['context'] : item?['context'];
  return context is Map && context['messages'] == true;
}

/// How long after it was asked a manual run's result still goes to the log
/// without a claim seen there (desktop `MANUAL_REPORT_MS`).
const _manualReport = Duration(hours: 24);

/// How long a queued result stays remembered across restarts: well past
/// its read-back, after which the log's own state answers.
const _reportedKeep = Duration(days: 7);

class PhoneSpaceSchedules implements ScheduleSpaceGate {
  PhoneSpaceSchedules({
    required this.repository,
    required this.directory,
    required this.work,
    required this.device,
    required this.members,
    required this.presence,
    required this.notifyPhones,
    this.readsMessages,
    int Function()? now,
  }) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch) {
    try {
      final v = jsonDecode(File(_path).readAsStringSync()) as Map;
      _synced = Map<String, String>.from(v['synced'] as Map? ?? const {});
      _waiting = Map<String, String>.from(v['waiting'] as Map? ?? const {});
      // Results queued before a restart: not queued (nor noticed) again
      // before the log reads them back. Old ones go; the log holds those.
      final cutoff = _now() - _reportedKeep.inMilliseconds;
      _reported = {
        for (final e in ((v['reported'] as Map?) ?? const {}).entries)
          if (e.key is String && e.value is int && (e.value as int) > cutoff)
            e.key as String: e.value as int,
      };
    } catch (_) {}
  }

  final ScheduleRepository repository;
  final Directory directory;
  final WorkModel? Function() work;
  final String? Function() device;
  final Set<String>? Function() members;

  /// The owner of background work `all` and when the hub last saw it (this
  /// phone's clock), from a fresh decision; null without one.
  final ({String? owner, int? ownerSeen})? Function() presence;
  final Future<void> Function(Notice notice, String tag) notifyPhones;

  /// Whether this phone can read connected messages now: it holds them, or
  /// reaches a computer that serves them (board connector-read-1211). A task
  /// with the knowledge scope is not taken over without it. Null: yes.
  final bool Function()? readsMessages;
  final int Function() _now;

  /// Per definition, the hash both sides last agreed on; and the log's hash
  /// when this phone sent its own version (the op is on its way while the log
  /// still shows that).
  var _synced = <String, String>{}, _waiting = <String, String>{};

  /// Slots whose result this phone queued, and when: kept in the file, so a
  /// restart before the read-back neither queues nor notices it again.
  var _reported = <String, int>{};
  Future<void> _tail = Future.value();

  /// Detached: a pass still running writes nothing more.
  bool _closed = false;

  /// Hands [runner] its gate while [logs] are attached: mirrors after each
  /// confirmed change of the log and each local edit, then lets the runner
  /// look at its queue again. Returns the detach.
  static void Function() attach(
    ScheduledAgentRunner runner,
    SpaceLogs logs, {
    bool Function()? readsMessages,
  }) {
    final sync = logs.sync;
    final space = PhoneSpaceSchedules(
      repository: runner.repository,
      directory: sync.directory,
      work: () => logs.work,
      device: () => sync.device,
      members: () => sync.chain.members.keys.toSet(),
      presence: () => sync.schedulePresence,
      notifyPhones: logs.notifyPhones,
      readsMessages: readsMessages,
    );
    // A change during a pass earns one more pass after it.
    var busy = false, again = false;
    void changed() {
      if (space._closed) return;
      if (busy) {
        again = true;
        return;
      }
      busy = true;
      unawaited(() async {
        do {
          again = false;
          await space.sync();
          if (space._closed) break;
          await runner.wake();
        } while (again && !space._closed);
        busy = false;
      }());
    }

    // Local edits only: the runner's own bookkeeping (cursors, runs) also
    // notifies, and must not start another pass.
    String definitions() => [
      for (final i in runner.repository.items) '${i['id']}:${i['revision']}',
    ].join(',');
    var seen = definitions();
    void edited() {
      final now = definitions();
      if (now == seen) return;
      seen = now;
      changed();
    }

    runner.space = space;
    final unsubscribe = logs.work?.subscribe(changed);
    runner.repository.addListener(edited);
    changed();
    return () {
      space._closed = true;
      if (identical(runner.space, space)) runner.space = null;
      unsubscribe?.call();
      runner.repository.removeListener(edited);
    };
  }

  String get _path => '${directory.path}/schedule-sync.json';
  Future<void> _save() async {
    final temporary = File('$_path.${b64u(randomBytes(6))}');
    await temporary.writeAsString(
      jsonEncode({
        'synced': _synced,
        'waiting': _waiting,
        'reported': _reported,
      }),
      flush: true,
    );
    // Detached meanwhile: the attachment after it owns the file now.
    if (_closed) {
      await temporary.delete();
      return;
    }
    await temporary.rename(_path);
  }

  /// One mirroring pass, one at a time; never throws.
  Future<void> sync() => _tail = _tail.then((_) => _sync());

  Map<String, dynamic>? _local(String id) =>
      repository.items.where((i) => i['id'] == id).firstOrNull;

  Future<void> _sync() async {
    final work = this.work();
    if (work == null || _closed) return;
    try {
      final local = {
        for (final item in repository.items)
          if (_workId.hasMatch(item['id'] as String))
            item['id'] as String: item,
      };
      final remote = <String, Map<String, dynamic>?>{};
      final removed = <String>{}, unreadable = <String>{};
      for (final e in work.items.entries) {
        if (e.value['kind'] != 'definition') continue;
        final id = e.key.substring(4);
        if (e.value['state'] != 'active') {
          removed.add(id);
          remote[id] = null;
        } else if (validSharedDefinition(e.value['def'])) {
          remote[id] = _current(
            Map<String, dynamic>.from(e.value['def'] as Map),
          );
        } else {
          unreadable.add(id);
        }
      }
      // An edit of ours still queued: the log has not caught up yet.
      final unsent = {
        for (final op in (work.state['unsent'] as List))
          if (op['type'] == 'schedule.define' ||
              op['type'] == 'schedule.remove')
            op['schedule'],
      };
      var changed = false;
      for (final id in {...local.keys, ...remote.keys, ..._synced.keys}) {
        if (_closed) return;
        // Another device's newer shape: left alone until this phone knows it.
        if (unsent.contains(id) || unreadable.contains(id)) continue;
        // Read now, not at the start: an edit saved meanwhile counts.
        final mine = _local(id), theirs = remote[id];
        // One definition this phone refuses (too long for it, capacity) must
        // not hold up the others; it is tried again next pass.
        try {
          // Removal is final in the log (16 §2).
          if (removed.contains(id)) {
            if (mine != null) await repository.archiveShared(id);
            if (_synced[id] != 'gone' || _waiting.containsKey(id)) {
              _synced[id] = 'gone';
              _waiting.remove(id);
              changed = true;
            }
            continue;
          }
          final def = mine == null ? null : sharedDefinition(mine);
          final hl = def == null ? 'gone' : _hash(def),
              hr = theirs == null ? 'gone' : _hash(theirs),
              last = _synced[id];
          if (hl == hr) {
            // Ours still on its way: the log agrees with this copy only for
            // now. Nothing is recorded until it is read back, so an edit made
            // here since it went out (changed back, say) is sent after it
            // rather than lost to it.
            if (_waiting.containsKey(id) &&
                work.editPending(definitionKey(id))) {
              continue;
            }
            if (last != hl || _waiting.containsKey(id)) {
              _synced[id] = hl;
              _waiting.remove(id);
              changed = true;
            }
            continue;
          }
          if (_waiting.containsKey(id)) {
            // Ours is on its way only while the hub has not handed it back:
            // the same hash after that is another device's later edit.
            if (_recorded(_waiting[id], theirs) &&
                work.editPending(definitionKey(id))) {
              continue;
            }
            _waiting.remove(id);
            changed = true;
          }
          // Ours changed since the last sync (or the Space never saw it).
          if (def != null &&
              (last == null ? theirs == null : !_recorded(last, def))) {
            if (work.write({
              'type': 'schedule.define',
              'schedule': id,
              'def': def,
            })) {
              _synced[id] = hl;
              _waiting[id] = hr;
              changed = true;
            }
            continue;
          }
          if (def == null && last != null && hl != last && theirs != null) {
            if (work.write({'type': 'schedule.remove', 'schedule': id})) {
              _synced[id] = 'gone';
              _waiting[id] = hr;
              changed = true;
            }
            continue;
          }
          // Otherwise the Space's version is the news.
          if (theirs != null) {
            await repository.adoptShared(
              id,
              phoneInput(theirs, mine),
              theirs['enabled'] as bool,
              {
                'executor': theirs['executor'],
                'permission': theirs['permission'],
                'acceptance': theirs['acceptance'],
                'context': theirs['context'],
              },
              // An edit saved since it was read wins: the next pass sends it.
              expectedRevision: mine?['revision'] as int?,
            );
          } else if (mine != null) {
            await repository.archiveShared(id);
          }
          _synced[id] = hr;
          changed = true;
        } catch (_) {
          // Retried next pass.
        }
      }
      if (_settleOrphans(work)) changed = true;
      if (changed && !_closed) await _save();
    } catch (_) {
      // Unreadable log state: the next round tries again.
    }
  }

  @override
  Future<String> gate(
    Map<String, dynamic> run, {
    required bool foreground,
  }) async {
    final slotAt = (run['slot'] as Map?)?['scheduled_at'];
    final schedule = run['schedule_id'] as String;
    if (slotAt is! String || !_workId.hasMatch(schedule)) return 'run';
    final slot = DateTime.parse(slotAt).millisecondsSinceEpoch,
        late = _now() > slot + scheduleCatchUp.inMilliseconds;
    final work = this.work(), self = device(), list = members();
    if (work == null || self == null || list == null) {
      return late ? 'missed' : 'wait';
    }
    if (list.length <= 1) return 'run';
    final claim = work.claim(scheduleKey(schedule, slotAt));
    // Ours: run it, once the user is here (a phone runs only in the
    // foreground, even a claim confirmed after it left).
    if (claim.standing == ClaimStanding.won) {
      // Not started within the window: missed, and reported as such.
      if (late) return 'missed';
      return foreground ? 'run' : 'wait';
    }
    if (claim.standing == ClaimStanding.lost ||
        (claim.winner != null && claim.winner != self)) {
      return 'skip';
    }
    if (late) return 'missed';
    if (claim.standing == ClaimStanding.pending) return 'wait';
    // Without a fresh word from the hub this phone takes nothing over (D13).
    final p = presence();
    if (p == null) return 'wait';
    // The log's definition decides, not the local copy (an import that
    // failed once must not run an obsolete one): paused or removed there,
    // nothing is claimed.
    final shared = work.item(definitionKey(schedule));
    final def = shared?['def'];
    if (shared != null && (shared['state'] != 'active' || def is! Map)) {
      return 'skip';
    }
    final item = repository.items.where((i) => i['id'] == schedule).firstOrNull;
    final executor = def is Map
        ? def['executor']
        : (item?['space'] as Map?)?['executor'];
    final decision = planSlot(
      executor: executor is String ? executor : 'auto',
      enabled: def is Map ? def['enabled'] == true : true,
      slot: slot,
      now: _now(),
      self: self,
      phone: true,
      foreground: foreground,
      members: list.toList(),
      owner: p.owner,
      ownerSeen: p.ownerSeen,
      claimed: claim.winner != null,
      reads: !_readsMessages(def, item) || (readsMessages?.call() ?? true),
    );
    switch (decision) {
      case PlanDecision.claim:
        // This phone's copy lags the log's (an import it failed): the old
        // version is not claimed, the next pass tries the import again.
        if (_lag(work, schedule) != null) return 'wait';
        // Remembered before the claim goes out, for "补做" (board B ④): not
        // pinned here (a pin to a device gone from the Space counts as
        // `auto`, as the planner reads it) and not the owner.
        final pinned =
            executor is String && executor != 'auto' && list.contains(executor);
        if (!pinned && p.owner != self) {
          await repository.markTookOver(run['run_id'] as String);
        }
        work.write({
          'type': 'schedule.claim',
          'schedule': schedule,
          'slot': slotAt,
        });
        return 'wait';
      case PlanDecision.skip:
        return 'skip';
      case PlanDecision.missed:
        return 'missed';
      case PlanDecision.wait:
        return 'wait';
    }
  }

  @override
  Future<String?> beforeManual(String scheduleId) async {
    await sync();
    final work = this.work();
    final shared = _workId.hasMatch(scheduleId)
        ? work?.item(definitionKey(scheduleId))
        : null;
    if (work == null || shared == null) return null;
    if (shared['state'] != 'active') return 'schedule_not_found';
    final def = shared['def'];
    if (def is Map && def['enabled'] == false) return 'schedule_paused';
    return _lag(work, scheduleId);
  }

  /// Why this phone's copy of [id] may not run for the log's definition, or
  /// null: one it cannot read (another device's newer shape), or one it did
  /// not take in (an import it refused leaves the old copy, with the old
  /// scopes and permission). An edit of ours still on its way is the newer.
  String? _lag(WorkModel work, String id) {
    final shared = work.item(definitionKey(id));
    if (shared == null || shared['state'] != 'active') return null;
    final def = shared['def'];
    if (!validSharedDefinition(def)) return 'schedule_unsupported';
    final mine = _local(id);
    if (mine != null &&
        _hash(sharedDefinition(mine)) ==
            _hash(_current(Map<String, dynamic>.from(def as Map)))) {
      return null;
    }
    return mine != null && work.editPending(definitionKey(id))
        ? null
        : 'schedule_version_changed';
  }

  /// Claims of this phone still running in the log with no run here any more
  /// (the process ended before the run was bound, then the task was removed
  /// and its runs with it): settled as failed, or they would read "running"
  /// for good. True when one was.
  bool _settleOrphans(WorkModel work) {
    final self = device();
    if (self == null) return false;
    var any = false;
    for (final e in work.items.entries) {
      final item = e.value;
      if (item['kind'] != 'schedule' ||
          item['state'] != 'running' ||
          item['claimer'] != self ||
          _reported.containsKey(e.key) ||
          !e.key.startsWith('schedule:')) {
        continue;
      }
      final rest = e.key.substring('schedule:'.length), bar = rest.indexOf('|');
      if (bar <= 0) continue;
      final schedule = rest.substring(0, bar), slotAt = rest.substring(bar + 1);
      if (repository.runs.any(
        (r) =>
            r['schedule_id'] == schedule &&
            (r['slot'] as Map?)?['scheduled_at'] == slotAt,
      )) {
        continue;
      }
      if (work.write({
        'type': 'schedule.result',
        'schedule': schedule,
        'slot': slotAt,
        'status': 'failed',
        'result': {'outcome': 'failed', 'text': '本次执行已中断，未完成。'},
      })) {
        _reported[e.key] = _now();
        any = true;
      }
    }
    return any;
  }

  @override
  void claimManual(Map<String, dynamic> run) {
    final slotAt = (run['slot'] as Map?)?['scheduled_at'];
    final schedule = run['schedule_id'] as String;
    final work = this.work();
    if (slotAt is! String ||
        work == null ||
        device() == null ||
        !_workId.hasMatch(schedule) ||
        work.item(scheduleKey(schedule, slotAt)) != null) {
      return;
    }
    work.write({
      'type': 'schedule.claim',
      'schedule': schedule,
      'slot': slotAt,
    });
  }

  @override
  Future<void> finished(
    Map<String, dynamic> run,
    Future<String?> Function() result,
  ) async {
    final slotAt = (run['slot'] as Map?)?['scheduled_at'];
    final schedule = run['schedule_id'] as String;
    final work = this.work(), self = device();
    if (slotAt is! String ||
        work == null ||
        self == null ||
        !_workId.hasMatch(schedule)) {
      return;
    }
    final key = scheduleKey(schedule, slotAt), item = work.item(key);
    if (_reported.containsKey(key)) return;
    if (run['trigger'] == 'manual' && item == null) {
      // "立即执行": its claim may not be read back yet; the result queued
      // after it applies in order. One whose claim never went out (no logs
      // attached when it ran) claims now, recent ones only, as the desktop.
      final standing = work.claim(key).standing;
      if (standing == null) {
        final asked = DateTime.parse(slotAt).millisecondsSinceEpoch;
        if (_now() - asked > _manualReport.inMilliseconds ||
            !work.write({
              'type': 'schedule.claim',
              'schedule': schedule,
              'slot': slotAt,
            })) {
          return;
        }
      } else if (standing != ClaimStanding.pending) {
        return;
      }
    } else if (item?['state'] != 'running' || item?['claimer'] != self) {
      return;
    }
    // Reported once the result is read: a failed read is tried next wake.
    // No stored answer reports an empty text and a not-done notice.
    final text = run['status'] == 'missed'
        ? '计划时间后 2 小时内未执行，本次已错过。'
        : await result() ?? '';
    final status = switch (run['status']) {
      'completed' => 'done',
      'outcome_unknown' => 'unknown',
      _ => 'failed',
    };
    work.write({
      'type': 'schedule.result',
      'schedule': schedule,
      'slot': slotAt,
      'status': status,
      'result': {
        'outcome': run['status'],
        'text': text.length > 2000 ? text.substring(0, 2000) : text,
      },
    });
    _reported[key] = _now();
    if (!_closed) await _save();
    final title = (run['definition'] as Map)['title'] as String;
    await notifyPhones(
      Notice(
        NoticeKind.result,
        title,
        status == 'done' && text.isNotEmpty ? text : '本次未完成，点按查看详情。',
        message: scheduleNoticeMessage(
          run['run_id'] as String,
          run['status'] as String,
          manual: scheduleRunManual(run),
        ),
      ),
      noticeTag(schedule),
    );
  }
}
