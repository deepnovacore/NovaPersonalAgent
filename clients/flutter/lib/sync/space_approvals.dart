import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../ledger/replay.dart' show Json;
import 'work_log.dart';

// 15 §P5: approvals across the Space's devices on the `work` log (16). The
// device that runs the work writes `approval.request`; every member device
// shows a card and may answer; the first answer in hub order wins and the other
// devices fold their card. The requester acts only on an answer the hub has
// handed back, never on one still queued here. Mirrors
// runtime/src/personal-agent/space-approvals.ts.

/// Q18/T4: how long the requester keeps its workspace waiting; after that it
/// releases it and the card stays.
const approvalHold = Duration(minutes: 15);

/// What the card says (board A ②): `summary` is the operation in the
/// requester's words ("运行命令", "删除 12 个文件"), `title` the task it
/// belongs to, `detail` the command or paths.
typedef ApprovalAsk = ({String summary, String? title, String? detail});

/// `decision` is `approve`, `deny`, or `released` (the hold ran out, or the
/// Space's logs went away).
typedef ApprovalOutcome = ({String decision, bool forTask});

enum ApprovalCardState { pending, released, answered }

class ApprovalCard {
  const ApprovalCard({
    required this.approval,
    required this.from,
    required this.task,
    required this.critical,
    required this.ask,
    required this.state,
    required this.standing,
    required this.answerable,
    this.decision,
    this.answeredBy,
    this.forTask = false,
    this.kind,
  });
  final String? kind;
  final String approval;

  /// The requesting device.
  final String from;
  final String? task;
  final bool critical;
  final ApprovalAsk ask;

  /// `released`: still unanswered after the hold, the requester let its
  /// workspace go; an approval now starts over.
  final ApprovalCardState state;
  final String? decision;
  final String? answeredBy;
  final bool forTask;

  /// This device's answer: queued (`pending`) until the hub hands it back,
  /// then `won` or `lost`.
  final ClaimStanding? standing;

  /// Whether this device may answer it: a critical approval is never answered
  /// by its requester (Q16).
  final bool answerable;
}

String? _text(Object? v, int max) {
  if (v is! String) return null;
  final t = v.trim();
  if (t.isEmpty) return null;
  return t.length > max ? t.substring(0, max) : t;
}

/// The ask as the card shows it; anything a peer wrote beyond the three
/// fields is dropped.
ApprovalAsk readAsk(Object? v) {
  final o = v is Map ? v : const {};
  return (
    summary: _text(o['summary'], 200) ?? '',
    title: _text(o['title'], 200),
    detail: _text(o['detail'], 2000),
  );
}

Json _askJson(ApprovalAsk ask, {String? kind}) => {
  'summary': ask.summary,
  if (ask.title != null) 'title': ask.title,
  if (ask.detail != null) 'detail': ask.detail,
  if (kind == 'start') 'kind': kind,
};

/// `start`: a delegated task that waited over an hour asks whether to start
/// (15 §P4); its task card answers it, not the approval list.
String? askKind(Object? ask) =>
    ask is Map && ask['kind'] == 'start' ? 'start' : null;

class SpaceApprovals extends ChangeNotifier {
  SpaceApprovals({
    DateTime Function()? now,
    this.hold = approvalHold,
    this.members,
  }) : _now = now ?? DateTime.now;

  /// The Space's current members, or null while unknown: a removed device's
  /// requests close.
  final Set<String>? Function()? members;
  final DateTime Function() _now;
  final Duration hold;
  final _waiters = <String, (Completer<ApprovalOutcome>, Timer)>{};
  final _late = <void Function(String, ApprovalOutcome)>{};

  /// This device's requests seen unanswered, so a later answer with no waiter
  /// is reported once as late.
  final _open = <String>{};
  WorkModel? _model;
  void Function()? _unsubscribe;

  /// Fires when another device's card passes its hold, so it shows as
  /// released without a log change.
  Timer? _releaseTimer;
  final _random = math.Random.secure();

  WorkModel? get model => _model;

  /// The `work` model of the bound Space, or null while there is none. Waiting
  /// requests of a model that goes away are released.
  void bind(WorkModel? model) {
    if (identical(model, _model)) return;
    _unsubscribe?.call();
    _unsubscribe = null;
    for (final approval in [..._waiters.keys]) {
      _settle(approval, (decision: 'released', forTask: false));
    }
    _open.clear();
    _model = model;
    if (model != null) {
      _unsubscribe = model.subscribe(_changed);
      _changed();
    } else {
      _notify();
    }
  }

  @override
  void dispose() {
    _releaseTimer?.cancel();
    bind(null);
    super.dispose();
  }

  /// An answer to one of this device's requests that came after its hold (or
  /// after a restart): the work let its workspace go, so an approval means
  /// running it again from the start (15 §P5).
  void Function() onLateAnswer(void Function(String, ApprovalOutcome) l) {
    _late.add(l);
    return () => _late.remove(l);
  }

  /// Asks every device. The outcome completes with the answer once the hub
  /// has handed it back; `released` after the hold, or when the Space's logs
  /// went away. A request that cannot be written throws [StateError].
  ({String approval, Future<ApprovalOutcome> outcome}) request({
    String? task,
    required bool critical,
    required ApprovalAsk ask,
    String? kind,
  }) {
    final model = _model;
    if (model == null) throw StateError('space_unavailable');
    // Always a fresh random id, never the caller's: a reused id (an earlier
    // request still queued in the engine, the same id in another Space) would
    // let one operation's answer authorize another.
    final id = _newId();
    final clean = readAsk(_askJson(ask));
    if (clean.summary.isEmpty) throw StateError('invalid_ask');
    final completer = Completer<ApprovalOutcome>();
    _waiters[id] = (
      completer,
      Timer(hold, () => _settle(id, (decision: 'released', forTask: false))),
    );
    _open.add(id);
    final ok = model.write({
      'type': 'approval.request',
      'approval': id,
      'task': task,
      'critical': critical,
      'ask': _askJson(clean, kind: kind),
      // When it was asked, not when the queue went out: an offline wait
      // counts toward the hold.
      'asked': _now().toUtc().toIso8601String(),
    });
    if (!ok) {
      _settle(id, (decision: 'released', forTask: false));
      _open.remove(id);
      throw StateError('invalid_request');
    }
    return (approval: id, outcome: completer.future);
  }

  /// Answers a card from this device; null when written, else the refusal
  /// code. `verified`: the person passed local authentication here (Q15); a
  /// critical approval needs it. The answer counts only once read back: watch
  /// the card's `standing`.
  String? answer(
    String approval,
    String decision, {
    bool forTask = false,
    bool verified = false,
  }) {
    final model = _model;
    if (model == null) return 'unavailable';
    if (decision != 'approve' && decision != 'deny') return 'invalid';
    final item = model.item(approvalKey(approval));
    if (item?['kind'] != 'approval') return 'not_found';
    if (item!['state'] != 'pending') return 'answered';
    if (_closed(model, item)) return 'not_found';
    final critical = item['critical'] == true;
    if (critical && item['by'] == model.device) return 'own_critical';
    // Denying needs no proof of presence; approving a critical one does.
    if (critical && decision == 'approve' && !verified) {
      return 'local_auth_required';
    }
    // A released request starts the work over: one step at a time again.
    final all =
        forTask &&
        !critical &&
        decision == 'approve' &&
        !_released(model, approval, item, _now());
    final ok = model.write({
      'type': 'approval.answer',
      'approval': approval,
      'decision': decision,
      if (all) 'forTask': true,
    });
    return ok ? null : 'invalid';
  }

  /// The answer to one of this device's requests, once the hub has handed it
  /// back; null while unanswered or unknown. Late answers are reported
  /// in-process only: work that pauses across restarts keeps its approval id
  /// with its own state and reads the outcome here when it resumes.
  ApprovalOutcome? outcomeOf(String approval) {
    final model = _model, item = model?.item(approvalKey(approval));
    // Only this device's own request: another device's answered approval
    // says nothing about work here.
    if (item?['kind'] != 'approval' ||
        item!['state'] != 'answered' ||
        item['by'] != model!.device) {
      return null;
    }
    return (
      decision: item['decision'] as String,
      forTask: item['forTask'] == true,
    );
  }

  /// Every approval the log still holds.
  List<ApprovalCard> cards() {
    final model = _model;
    if (model == null) return const [];
    final now = _now();
    return [
      for (final MapEntry(:key, :value) in model.items.entries)
        if (value['kind'] == 'approval' &&
            key.startsWith('approval:') &&
            (value['state'] == 'answered' || !_closed(model, value)))
          _card(model, key.substring('approval:'.length), value, now),
    ];
  }

  /// An unanswered request nobody can act on any more: its task ended (or
  /// was trimmed from the log), or its requester left the Space. Its card
  /// goes and it takes no answer; an answer would reach no waiting work.
  bool _closed(WorkModel model, Json item) {
    final current = members?.call();
    if (current != null && !current.contains(item['by'])) return true;
    final task = item['task'];
    if (task is! String) return false;
    final task_ = model.item(taskKey(task));
    final state = task_?['state'];
    // Ended, cancelled before it ran, or asked to stop while running.
    return state == null ||
        state == 'finished' ||
        state == 'cancelled' ||
        task_?['cancelRequested'] == true;
  }

  /// Unanswered past the hold: the requester let its workspace go, and an
  /// approval starts the work over.
  bool _released(WorkModel model, String approval, Json item, DateTime now) {
    if (item['state'] == 'answered') return false;
    if (item['by'] == model.device) return !_waiters.containsKey(approval);
    final asked = DateTime.tryParse(item['asked'] as String? ?? '');
    return asked != null && !now.isBefore(asked.add(hold));
  }

  ApprovalCard _card(
    WorkModel model,
    String approval,
    Json item,
    DateTime now,
  ) {
    final answered = item['state'] == 'answered';
    final mine = item['by'] == model.device;
    final critical = item['critical'] == true;
    // The requester knows whether it still waits (the hold ran out, or it
    // restarted); the others go by the request time.
    final released = _released(model, approval, item, now);
    return ApprovalCard(
      approval: approval,
      from: item['by'] as String,
      task: item['task'] as String?,
      critical: critical,
      ask: readAsk(item['ask']),
      state: answered
          ? ApprovalCardState.answered
          : released
          ? ApprovalCardState.released
          : ApprovalCardState.pending,
      decision: answered ? item['decision'] as String? : null,
      answeredBy: answered ? item['answeredBy'] as String? : null,
      forTask: item['forTask'] == true,
      kind: askKind(item['ask']),
      standing: model.claim(approvalKey(approval)).standing,
      answerable: !answered && !(critical && mine),
    );
  }

  void _changed() {
    final model = _model;
    if (model == null) return;
    for (final MapEntry(:key, :value) in model.items.entries) {
      if (value['kind'] != 'approval' || value['by'] != model.device) continue;
      final approval = key.substring('approval:'.length);
      if (value['state'] == 'pending') {
        _open.add(approval);
        continue;
      }
      if (value['state'] != 'answered' || !_open.remove(approval)) continue;
      // Only an answer the hub handed back reaches here: the model applies
      // confirmed ops alone.
      final outcome = (
        decision: value['decision'] as String,
        forTask: value['forTask'] == true,
      );
      if (_waiters.containsKey(approval)) {
        _settle(approval, outcome);
      } else {
        for (final l in [..._late]) {
          l(approval, outcome);
        }
      }
    }
    _notify();
  }

  void _settle(String approval, ApprovalOutcome outcome) {
    final waiter = _waiters.remove(approval);
    if (waiter == null) return;
    waiter.$2.cancel();
    waiter.$1.complete(outcome);
    _notify();
  }

  void _notify() {
    _scheduleRelease();
    notifyListeners();
  }

  void _scheduleRelease() {
    _releaseTimer?.cancel();
    _releaseTimer = null;
    final model = _model;
    if (model == null) return;
    final now = _now();
    DateTime? next;
    for (final item in model.items.values) {
      if (item['kind'] != 'approval' ||
          item['state'] != 'pending' ||
          item['by'] == model.device) {
        continue;
      }
      final asked = DateTime.tryParse(item['asked'] as String? ?? '');
      if (asked == null) continue;
      final at = asked.add(hold);
      if (at.isAfter(now) && (next == null || at.isBefore(next))) next = at;
    }
    if (next == null) return;
    _releaseTimer = Timer(next.difference(now), () {
      _releaseTimer = null;
      _notify();
    });
  }

  String _newId() {
    const hex = '0123456789abcdef';
    return List.generate(32, (_) => hex[_random.nextInt(16)]).join();
  }
}
