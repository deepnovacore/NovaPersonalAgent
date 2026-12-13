import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../ledger/replay.dart' show Json;
import 'device_calls.dart' show DeviceCallError;
import 'space_approvals.dart';
import 'task_mode.dart';
import 'work_log.dart';

// 15 §P4: tasks delegated between the Space's devices on the `work` log (16).
// The creator writes `task.create` naming an executor; the executor checks
// expiry, claims, and starts only once its claim reads back `won`; its result
// (or "result unknown") goes back on the log and the creator puts it, as an
// assistant message, into the conversation the task came from. Approvals
// needed inside the task go through SpaceApprovals (15 §P5, Q18). Mirrors
// runtime/src/personal-agent/space-tasks.ts.

/// A queued task runs only within this window (15 §P4).
const taskExpiry = Duration(hours: 24);

/// A task that waited longer than this asks once more before it starts.
const taskReconfirm = Duration(hours: 1);
const _resultTextMax = 8000;

/// Q17: what the creator hands over; `task`, `executor`, `expires` ride on
/// the op. The executor does not re-plan it.
class TaskSpec {
  const TaskSpec({
    required this.goal,
    required this.acceptance,
    required this.title,
    required this.conversation,
    required this.created,
    this.origin,
    this.workspace,
  });
  final String goal;
  final List<String> acceptance;
  final String title;
  final String conversation;
  final String? origin;
  final String created;
  final String? workspace;

  Json toJson() => {
    'goal': goal,
    'acceptance': acceptance,
    'title': title,
    'conversation': conversation,
    if (origin != null) 'origin': origin,
    'created': created,
    if (workspace != null) 'workspace': {'name': workspace},
  };
}

String? _text(Object? v, int max) {
  if (v is! String) return null;
  final t = v.trim();
  if (t.isEmpty) return null;
  return t.length > max ? t.substring(0, max) : t;
}

/// The spec as this device trusts it; null without a goal, conversation or
/// time.
TaskSpec? readSpec(Object? v) {
  final o = v is Map ? v : const {};
  final goal = _text(o['goal'], 4000),
      conversation = _text(o['conversation'], 128),
      created = _text(o['created'], 40);
  if (goal == null ||
      conversation == null ||
      created == null ||
      DateTime.tryParse(created) == null) {
    return null;
  }
  final acceptance = o['acceptance'] is List
      ? [
          for (final a in o['acceptance'] as List) ?_text(a, 500),
        ].take(16).toList()
      : <String>[];
  final workspace = o['workspace'] is Map
      ? _text((o['workspace'] as Map)['name'], 200)
      : null;
  return TaskSpec(
    goal: goal,
    acceptance: acceptance,
    title:
        _text(o['title'], 120) ??
        (goal.length > 40 ? goal.substring(0, 40) : goal),
    conversation: conversation,
    origin: _text(o['origin'], 128),
    created: created,
    workspace: workspace,
  );
}

typedef TaskRunResult = ({String status, String text});

/// Thrown by `approve` when nobody answered within the hold: the run must
/// stop and let its workspace go (Q18); a later approval runs the task again.
class ApprovalReleased implements Exception {
  const ApprovalReleased(this.approval);
  final String approval;
  @override
  String toString() => 'approval_released';
}

/// How this device runs a delegated task. `cancelled` completes when the
/// creator cancels or this device stops. `approve` asks the Space's devices
/// (Q16: an unattended device never approves its own critical operations).
abstract interface class TaskExecutor {
  Future<TaskRunResult> run({
    required String task,
    required TaskSpec spec,
    required Future<void> cancelled,
    required Future<bool> Function(ApprovalAsk ask, bool critical) approve,

    /// One step, or a later status of one (same [TaskStep.index]). Kept on
    /// this device only (the latest [taskStepsKeep] per task): the creator
    /// asks for them for its timeline (board space-task-progress-1207,
    /// feedback 12-10); nothing of it goes to the log. [TaskStep.at] is set
    /// here.
    required void Function(TaskStep step) progress,
  });
}

/// One of the executor's latest steps, as `task.progress` answers them
/// (12 §7.1). [text] is the one line every version reads ("运行命令：npm
/// test"). Since 12-10 an executor adds the [tool], its [status] (`running`,
/// `done`, `failed`), its [index] in the run (a later report of the same
/// index replaces the earlier one) and the raw command or path as [detail];
/// older steps carry [text] and [at] only.
class TaskStep {
  const TaskStep(
    this.text, {
    this.at,
    this.tool,
    this.status,
    this.index,
    this.detail,
    this.reason,
    this.narration,
  });
  final String text;
  final String? at, tool, status, detail;
  final int? index;

  /// Why the step ended as it did (since 12-11): with `done` a warning
  /// (`partial`, `no_permission`: it answered, but part of it failed), with
  /// `failed` the cause (`timeout`, `denied`, `cancelled`, `unknown`,
  /// `error`).
  final String? reason;

  /// What the model said before the round this step starts (since 12-13),
  /// on that round's first step only.
  final String? narration;

  static const statuses = {'running', 'done', 'failed'};
  static const reasons = {
    'partial',
    'no_permission',
    'timeout',
    'denied',
    'cancelled',
    'unknown',
    'error',
  };

  /// A step as another device sent it; null when malformed. Junk in the
  /// structured fields is dropped, the line itself kept.
  static TaskStep? fromJson(Object? e) {
    if (e is! Map || e['text'] is! String) return null;
    final text = e['text'] as String, at = e['at'], tool = e['tool'];
    final status = e['status'], index = e['index'], detail = e['detail'];
    final reason = e['reason'], narration = e['narration'];
    final said = narration is String ? narration.trim() : '';
    return TaskStep(
      text.length > taskStepMax ? text.substring(0, taskStepMax) : text,
      at: at is String ? at : null,
      tool: tool is String && tool.isNotEmpty ? tool : null,
      status: status is String && statuses.contains(status) ? status : null,
      index: index is num && index >= 0 && index == index.truncate()
          ? index.toInt()
          : null,
      detail: detail is String && detail.isNotEmpty
          ? (detail.length > _taskStepDetailMax
                ? detail.substring(0, _taskStepDetailMax)
                : detail)
          : null,
      reason: reason is String && reasons.contains(reason) ? reason : null,
      narration: said.isEmpty
          ? null
          : (said.length > _taskStepNarrationMax
                ? said.substring(0, _taskStepNarrationMax)
                : said),
    );
  }

  Map<String, Object> toJson() => {
    'text': text,
    'at': ?at,
    'tool': ?tool,
    'status': ?status,
    'index': ?index,
    'detail': ?detail,
    'reason': ?reason,
    'narration': ?narration,
  };

  /// This step reported again: it keeps when it started and, when the later
  /// report says nothing of it, what the model said before it.
  TaskStep replacing(TaskStep earlier) => TaskStep(
    text,
    at: earlier.at,
    tool: tool,
    status: status,
    index: index,
    detail: detail,
    reason: reason,
    narration: narration ?? earlier.narration,
  );

  @override
  String toString() => 'TaskStep(${toJson()})';
}

const _taskStepDetailMax = 500;
const _taskStepNarrationMax = 2000;

/// A card's "查看进展" from an executor that could be reached (board
/// space-task-progress-1207 B ④⑤). [unsupported]: it runs a version from
/// before 2026-12-07 without the `task.progress` call; [steps] are then the
/// ones it still wrote to the log under the old rule (16 `task.progress`),
/// possibly none.
class TaskProgress {
  const TaskProgress(this.steps, {this.unsupported = false});
  final List<TaskStep> steps;
  final bool unsupported;
}

/// Steps an executor keeps per task for the creator's timeline, and how many
/// tasks' worth.
const taskStepsKeep = 40;
const _taskStepsTasks = 64;

/// The steps a `task.progress` answer carries; null for an answer without them.
List<TaskStep>? readTaskSteps(Object? v) {
  final steps = v is Map ? v['steps'] : null;
  if (steps is! List) return null;
  final read = [for (final e in steps) ?TaskStep.fromJson(e)];
  return read.length > taskStepsKeep
      ? read.sublist(read.length - taskStepsKeep)
      : read;
}

/// The card a conversation shows (board A ①). A task that finished `done`
/// or `failed` is an ordinary result message, so it has no card.
enum TaskCardState {
  waiting,
  confirm,
  running,
  done,
  failed,
  unknown,
  expired,
  cancelled,
}

class TaskCard {
  const TaskCard({
    required this.task,
    required this.by,
    required this.executor,
    required this.title,
    required this.conversation,
    required this.state,
    required this.created,
    required this.expires,
    required this.cancelRequested,
    required this.mine,
    this.origin,
    this.since,
    this.confirm,
    this.text,
  });
  final String task, by, executor, title, conversation, created, expires;
  final String? origin, since, confirm, text;
  final TaskCardState state;
  final bool cancelRequested, mine;
}

/// One result message per task, with an id of its own (14 §2: an id once).
String resultMessageId(String task) {
  final id = 'task-result:$task';
  return id.length > 128 ? id.substring(0, 128) : id;
}

typedef TaskResultMessage = ({
  String id,
  String conversation,
  String text,
  String task,
  String status,
});

/// The result message's text; null for none (cancelled, declined). A done
/// task with an answer is just the answer.
String? resultMessageText(
  TaskSpec spec,
  String status,
  String? reason,
  String? text,
  String executor,
) {
  final body = text?.trim() ?? '';
  if (reason == 'declined' || reason == 'cancelled') return null;
  switch (status) {
    case 'done':
      // The answer itself when there is one (feedback 12-11); the task card
      // already names the task and its device.
      return body.isEmpty ? '「${spec.title}」在$executor上做完了。' : body;
    case 'failed':
      return '「${spec.title}」在$executor上没有做成。${body.isEmpty ? '' : '\n\n$body'}';
    case 'unknown':
      return '「${spec.title}」结果未知：$executor中途断开，不知道做到哪一步。做过的操作不会重放。';
    case 'expired':
      return '「${spec.title}」已过期：$executor 24 小时内没有开始。';
  }
  return null;
}

/// Remembers which results were delivered, across restarts.
abstract interface class DeliveredTasks {
  bool has(String task);
  void add(String task);
}

/// Runs parked on an approval (Q18), by task: the approval each waits on.
/// Kept across restarts, so an answer given while this device was away still
/// reruns the task instead of reporting it interrupted.
abstract interface class ParkedTasks {
  String? operator [](String task);
  void operator []=(String task, String approval);
  void remove(String task);
}

class _MemoryParked implements ParkedTasks {
  final _map = <String, String>{};
  @override
  String? operator [](String task) => _map[task];
  @override
  void operator []=(String task, String approval) => _map[task] = approval;
  @override
  void remove(String task) => _map.remove(task);
}

class _Running {
  _Running(this.allowAll);
  final cancel = Completer<void>();
  bool allowAll;

  /// Once the run let go (released, ended, stopped): no more steps.
  bool quiet = false;

  void silence() => quiet = true;
}

class SpaceTasks extends ChangeNotifier {
  SpaceTasks({
    this.executor,
    this.approvals,
    this.canRun,
    this.deliver,
    this.delivered,
    ParkedTasks? parked,
    this.name,
    DateTime Function()? now,
    this.askProgress,
    this.mode,
  }) : _now = now ?? DateTime.now,
       _keptParked = parked != null,
       _parked = parked ?? _MemoryParked();

  /// Asks [executor] for a task's latest steps (12 §7.1 `task.progress`);
  /// null when it cannot be reached. Set by the app; without it only this
  /// device's own runs answer.
  Future<List<TaskStep>?> Function(String executor, String task)? askProgress;

  /// This device's latest steps per task, most recent task last. In memory:
  /// a phone that was killed mid-run answers with none.
  final _steps = <String, List<TaskStep>>{};

  final TaskExecutor? executor;
  final SpaceApprovals? approvals;

  /// Whether this device may start a task now (the phone: in the foreground).
  final bool Function()? canRun;
  final FutureOr<void> Function(TaskResultMessage message)? deliver;
  final DeliveredTasks? delivered;
  final String Function(String device)? name;
  final DateTime Function() _now;

  /// The Space's task mode (`task.mode`), read at every step; auto without
  /// one.
  final TaskMode Function()? mode;

  WorkModel? _model;
  void Function()? _unsubscribe;
  final _claiming = <String>{};
  final _running = <String, _Running>{};
  ParkedTasks _parked;

  /// A store kept per Space by the caller: a rebind does not forget it.
  final bool _keptParked;
  final _written = <String>{};

  /// Tasks already handed over again from here ("换一台" on a running one,
  /// "重新做"): a second press must not make a second copy.
  final _handedOver = <String>{};
  final _delivering = <String>{};
  final _random = math.Random.secure();
  Timer? _timer;
  bool _driving = false, _again = false, _disposed = false;

  WorkModel? get model => _model;

  /// A task is running on this device now.
  bool get runningHere => _running.isNotEmpty;

  void bind(WorkModel? model) {
    if (identical(model, _model)) return;
    _unsubscribe?.call();
    _unsubscribe = null;
    _stopAll();
    _claiming.clear();
    if (!_keptParked) _parked = _MemoryParked();
    _written.clear();
    _model = model;
    if (model != null) _unsubscribe = model.subscribe(_drive);
    _drive();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _stopAll();
    _unsubscribe?.call();
    _unsubscribe = null;
    _model = null;
    super.dispose();
  }

  /// Re-checks this device's duties (the phone came to the foreground).
  void poke() => _drive();

  /// "查看进展" asked of this device (12 §7.1 `task.progress`): the latest
  /// steps of a task it runs or ran; one that ended with a result answers
  /// while its steps are remembered (the creator folds them, feedback
  /// 12-10). Null for any other task.
  List<TaskStep>? progressOf(String task) {
    final model = _model, item = model?.item(taskKey(task));
    if (model == null ||
        item?['kind'] != 'task' ||
        item!['executor'] != model.device) {
      return null;
    }
    final state = item['state'];
    if (state == 'finished'
        ? item['status'] != 'unknown' && !_steps.containsKey(task)
        : state != 'running') {
      return null;
    }
    return List.of(_steps[task] ?? const <TaskStep>[]);
  }

  /// The steps last read for a task this device handed over (its timeline
  /// in the conversation): they stay once the task ends and the executor
  /// forgets them, until this process stops.
  List<TaskStep>? seenSteps(String task) => _seen[task];
  final _seen = <String, List<TaskStep>>{};

  TaskProgress _saw(String task, TaskProgress got) {
    if (got.steps.isNotEmpty) {
      final first = _seen.remove(task) == null;
      _seen[task] = List.unmodifiable(got.steps);
      // A task that ended before any step was seen left its chat's
      // timelines; now it has steps, the chat shows it again (and that
      // timeline asks once more for how its steps ended). Not inside the
      // build that asked.
      if (first) {
        scheduleMicrotask(() {
          if (!_disposed) notifyListeners();
        });
      }
      while (_seen.length > _taskStepsTasks) {
        _seen.remove(_seen.keys.first);
      }
    }
    return got;
  }

  /// A task's steps for its timeline: this device's own, or the executor's,
  /// asked now. Null when the executor cannot be reached (board B ④⑤).
  Future<TaskProgress?> progress(TaskCard card) async {
    if (card.executor == _model?.device) {
      final own = progressOf(card.task);
      return own == null ? null : _saw(card.task, TaskProgress(own));
    }
    final ask = askProgress;
    if (ask == null) return null;
    try {
      final steps = await ask(card.executor, card.task);
      return steps == null ? null : _saw(card.task, TaskProgress(steps));
    } on DeviceCallError catch (e) {
      // An executor from before the call existed answers it as unknown: it is
      // there but will never say more, so the card must not keep calling it
      // unreachable; it shows what the old rule still put on the log.
      if (e.code != 'unknown_method') return null;
      return _saw(
        card.task,
        TaskProgress(_loggedSteps(card.task), unsupported: true),
      );
    } catch (_) {
      return null;
    }
  }

  List<TaskStep> _loggedSteps(String task) => [
    for (final e in (_model?.item(taskKey(task))?['progress'] as List?) ?? [])
      ?TaskStep.fromJson(e),
  ];

  /// Hands a task to `executor`; returns its id. Throws [StateError] without
  /// a Space or with an unusable spec.
  String create({
    required String goal,
    List<String> acceptance = const [],
    String? title,
    required String conversation,
    String? origin,
    required String executor,
    String? workspace,
  }) {
    final model = _model;
    if (model == null) throw StateError('space_unavailable');
    final now = _now().toUtc();
    final spec = readSpec({
      'goal': goal,
      'acceptance': acceptance,
      'title': ?title,
      'conversation': conversation,
      'origin': ?origin,
      'created': _stamp(now),
      if (workspace != null) 'workspace': {'name': workspace},
    });
    if (spec == null) throw StateError('invalid_task');
    final task = _newId();
    final ok = model.write({
      'type': 'task.create',
      'task': task,
      'executor': executor,
      'spec': spec.toJson(),
      'expires': _stamp(now.add(taskExpiry)),
    });
    if (!ok) throw StateError('invalid_task');
    return task;
  }

  /// "换一台": a waiting task moves; a running one is cancelled and handed
  /// over anew. Returns the task now holding it.
  String? reassign(String task, String executor) {
    final model = _model, item = model?.item(taskKey(task));
    if (model == null ||
        item?['kind'] != 'task' ||
        item!['by'] != model.device ||
        item['executor'] == executor) {
      return null;
    }
    if (item['state'] == 'open') {
      return model.write({
            'type': 'task.reassign',
            'task': task,
            'executor': executor,
          })
          ? task
          : null;
    }
    if (item['state'] != 'running' ||
        item['cancelRequested'] == true ||
        _handedOver.contains(task)) {
      return null;
    }
    final spec = readSpec(item['spec']);
    if (spec == null) return null;
    if (!model.write({'type': 'task.cancel', 'task': task})) return null;
    _handedOver.add(task);
    return _recreate(spec, executor);
  }

  bool cancel(String task) {
    final model = _model, item = model?.item(taskKey(task));
    if (model == null ||
        item?['kind'] != 'task' ||
        item!['by'] != model.device) {
      return false;
    }
    return model.write({'type': 'task.cancel', 'task': task});
  }

  /// "重新做" / "重新交代": the same spec as a new task.
  String? redo(String task, {String? executor}) {
    final item = _model?.item(taskKey(task)), spec = readSpec(item?['spec']);
    if (item?['kind'] != 'task' || spec == null || !_handedOver.add(task)) {
      return null;
    }
    try {
      return _recreate(spec, executor ?? item!['executor'] as String);
    } catch (_) {
      _handedOver.remove(task);
      rethrow;
    }
  }

  String _recreate(TaskSpec spec, String executor) => create(
    goal: spec.goal,
    acceptance: spec.acceptance,
    title: spec.title,
    conversation: spec.conversation,
    origin: spec.origin,
    executor: executor,
    workspace: spec.workspace,
  );

  /// "开始" / "不用了" on a task that waited over an hour.
  bool confirm(String task, bool start) {
    final card = cards().where((c) => c.task == task).firstOrNull;
    final approvals = this.approvals;
    if (card?.confirm == null || approvals == null) return false;
    return approvals.answer(card!.confirm!, start ? 'approve' : 'deny') == null;
  }

  /// Every task the log still holds, oldest hand-over first.
  /// The confirmed spec of [task], as handed over; null when unknown.
  TaskSpec? specOf(String task) =>
      readSpec(_model?.item(taskKey(task))?['spec']);

  List<TaskCard> cards() {
    final model = _model;
    if (model == null) return const [];
    final out = <TaskCard>[];
    for (final MapEntry(:key, value: item) in model.items.entries) {
      if (item['kind'] != 'task' || !key.startsWith('task:')) continue;
      final spec = readSpec(item['spec']);
      if (spec == null) continue;
      final task = key.substring('task:'.length);
      final question = item['state'] == 'open'
          ? _startQuestion(model, task, item['executor'] as String)
          : null;
      final result = item['result'] is Map ? item['result'] as Map : const {};
      final reason = _text(result['reason']);
      final state = switch (item['state']) {
        'cancelled' => TaskCardState.cancelled,
        'open' =>
          question?.state == 'pending'
              ? TaskCardState.confirm
              : TaskCardState.waiting,
        'running' => TaskCardState.running,
        _ =>
          reason == 'declined' || reason == 'cancelled'
              ? TaskCardState.cancelled
              // Claimed only after it expired: shown as expired (重新交代).
              : reason == 'expired'
              ? TaskCardState.expired
              : TaskCardState.values.firstWhere(
                  (s) => s.name == item['status'],
                  orElse: () => TaskCardState.failed,
                ),
      };
      out.add(
        TaskCard(
          task: task,
          by: item['by'] as String,
          executor: item['executor'] as String,
          title: spec.title,
          conversation: spec.conversation,
          origin: spec.origin,
          state: state,
          created: spec.created,
          expires: item['expires'] as String,
          since: item['since'] as String?,
          cancelRequested: item['cancelRequested'] == true,
          confirm: state == TaskCardState.confirm ? question!.approval : null,
          text: _text(result['text']),
          mine: item['by'] == model.device,
        ),
      );
    }
    out.sort((a, b) => a.created.compareTo(b.created));
    return out;
  }

  ({String approval, String state, String? decision})? _startQuestion(
    WorkModel model,
    String task,
    String executor,
  ) {
    ({String approval, String state, String? decision, String asked})? found;
    for (final MapEntry(:key, value: item) in model.items.entries) {
      if (item['kind'] != 'approval' ||
          item['task'] != task ||
          item['by'] != executor ||
          askKind(item['ask']) != 'start') {
        continue;
      }
      final asked = item['asked'] as String? ?? '';
      if (found == null || asked.compareTo(found.asked) > 0) {
        found = (
          approval: key.substring('approval:'.length),
          state: item['state'] as String,
          decision: item['decision'] as String?,
          asked: asked,
        );
      }
    }
    return found == null
        ? null
        : (
            approval: found.approval,
            state: found.state,
            decision: found.decision,
          );
  }

  void _stopAll() {
    for (final running in _running.values) {
      running.silence();
      if (!running.cancel.isCompleted) running.cancel.complete();
    }
    _running.clear();
  }

  /// Re-entrant calls (a write here notifies at once) run one more pass.
  void _drive() {
    if (_disposed) return;
    if (_driving) {
      _again = true;
      return;
    }
    _driving = true;
    try {
      var passes = 0;
      do {
        _again = false;
        _pass();
      } while (_again && ++passes < 8);
    } finally {
      _driving = false;
    }
  }

  void _pass() {
    final model = _model;
    _timer?.cancel();
    _timer = null;
    if (model != null) _deliver(model);
    if (model == null || executor == null) {
      notifyListeners();
      return;
    }
    final now = _now(), may = canRun?.call() ?? true;
    DateTime? next;
    void wake(DateTime at) {
      if (next == null || at.isBefore(next!)) next = at;
    }

    for (final MapEntry(:key, value: item) in model.items.entries.toList()) {
      if (item['kind'] != 'task' || !key.startsWith('task:')) continue;
      final task = key.substring('task:'.length);
      final state = item['state'];
      if (state == 'open' && item['executor'] == model.device) {
        if (_claiming.contains(task)) continue;
        final spec = readSpec(item['spec']);
        final expires = DateTime.tryParse(item['expires'] as String? ?? '');
        // Expiry is checked before claiming (16 §2).
        if (spec == null || expires == null || !now.isBefore(expires)) {
          _once(model, task, 'expired', {
            'type': 'task.result',
            'task': task,
            'status': 'expired',
            'result': {'reason': spec == null ? 'invalid' : 'expired'},
          });
          continue;
        }
        if (!may) continue;
        wake(expires);
        final created = DateTime.parse(spec.created);
        final waited = now.difference(created);
        if (waited >= taskReconfirm) {
          final question = _startQuestion(model, task, model.device);
          if (question?.state == 'answered') {
            if (question!.decision == 'approve') {
              _claim(model, task);
            } else {
              _once(model, task, 'declined', {
                'type': 'task.result',
                'task': task,
                'status': 'expired',
                'result': {'reason': 'declined'},
              });
            }
          } else if (question == null) {
            _askToStart(task, spec, waited);
          }
          continue;
        }
        wake(created.add(taskReconfirm));
        _claim(model, task);
      } else if (state == 'open') {
        _claiming.remove(task);
      } else if (state == 'running' && item['claimer'] == model.device) {
        final running = _running[task];
        if (running != null) {
          if (item['cancelRequested'] == true && !running.cancel.isCompleted) {
            running.cancel.complete();
          }
          continue;
        }
        if (_claiming.remove(task) &&
            model.claim(key).standing == ClaimStanding.won) {
          // The claim may come back late (offline meanwhile): expiry again.
          final expires = DateTime.tryParse(item['expires'] as String? ?? '');
          if (expires == null || !now.isBefore(expires)) {
            // `expired` is only for a task not started (16 §2).
            _finish(model, task, 'failed', '24 小时内没有开始。', 'expired');
          } else {
            _start(model, task, item);
          }
          continue;
        }
        _resume(model, task, item);
      } else {
        _claiming.remove(task);
        final running = _running[task];
        if (running != null && !running.cancel.isCompleted) {
          running.cancel.complete();
        }
      }
    }
    if (next case final at?) {
      final wait = at.difference(now) + const Duration(milliseconds: 50);
      _timer = Timer(wait.isNegative ? Duration.zero : wait, _drive);
    }
    notifyListeners();
  }

  void _claim(WorkModel model, String task) {
    // One task at a time: the executor runs one (a Build, the chat's agent).
    if (_claiming.isNotEmpty || _running.isNotEmpty) return;
    if (!_claiming.add(task)) return;
    if (!model.write({'type': 'task.claim', 'task': task})) {
      _claiming.remove(task);
    }
  }

  bool _once(WorkModel model, String task, String what, Json op) {
    if (!_written.add('$task|$what')) return false;
    return model.write(op);
  }

  void _askToStart(String task, TaskSpec spec, Duration waited) {
    final approvals = this.approvals;
    final mark = '$task|start';
    if (approvals == null || _written.contains(mark)) return;
    _written.add(mark);
    final hours = math.max(1, (waited.inMinutes / 60).round());
    try {
      approvals
          .request(
            task: task,
            critical: false,
            ask: (
              summary: '开始做',
              title: spec.title,
              detail: '这个任务排了 $hours 小时，还要做吗？',
            ),
            kind: 'start',
          )
          .outcome
          .ignore();
    } on StateError {
      _written.remove(mark);
    }
  }

  /// A running task this process is not running: it restarted, or the run
  /// was parked on an approval. Parked on one still unanswered, it waits;
  /// approved later, it runs again from the start (Q18); otherwise its
  /// outcome is unknown, never replayed (D12).
  void _resume(WorkModel model, String task, Json item) {
    // Its result is written and waits to be read back: nothing to resume.
    if (_written.contains('$task|result')) return;
    final latest = _latestApproval(model, task);
    // After a restart, a question still inside its hold belonged to a run
    // that broke off mid-way: unknown, never rerun (D12). Only a question
    // past its hold parked the run (Q18).
    final asked = latest?.state == 'pending'
        ? DateTime.tryParse(latest!.asked)
        : null;
    final heldOn =
        asked != null &&
        !_now().isBefore(asked.add(approvals?.hold ?? approvalHold));
    final parked = _parked[task] ?? (heldOn ? latest!.approval : null);
    if (parked != null && item['cancelRequested'] == true) {
      // Cancelled while parked: no run to stop, so say it ended.
      _finish(model, task, 'failed', '', 'cancelled');
      return;
    }
    if (parked != null) {
      final answer = model.item(approvalKey(parked));
      if (answer?['state'] == 'pending') {
        _parked[task] = parked;
        return;
      }
      _parked.remove(task);
      if (answer?['state'] == 'answered' && answer!['decision'] == 'approve') {
        if ((canRun?.call() ?? true) && _running.isEmpty && _claiming.isEmpty) {
          _start(model, task, item, allowAll: answer['forTask'] == true);
        } else {
          _parked[task] = parked;
        }
        return;
      }
      _finish(model, task, 'failed', '没有得到允许，任务没有继续。', 'denied');
      return;
    }
    _finish(model, task, 'unknown', '', 'interrupted');
  }

  ({String approval, String state, String asked})? _latestApproval(
    WorkModel model,
    String task,
  ) {
    ({String approval, String state, String asked})? found;
    for (final MapEntry(:key, value: item) in model.items.entries) {
      if (item['kind'] != 'approval' ||
          item['task'] != task ||
          item['by'] != model.device ||
          askKind(item['ask']) == 'start') {
        continue;
      }
      final asked = item['asked'] as String? ?? '';
      if (found == null || asked.compareTo(found.asked) > 0) {
        found = (
          approval: key.substring('approval:'.length),
          state: item['state'] as String,
          asked: asked,
        );
      }
    }
    return found;
  }

  void _start(
    WorkModel model,
    String task,
    Json item, {
    bool allowAll = false,
  }) {
    final spec = readSpec(item['spec']), executor = this.executor;
    if (spec == null || executor == null) return;
    final running = _Running(allowAll);
    _running[task] = running;
    if (item['cancelRequested'] == true) running.cancel.complete();
    Future<bool> approve(ApprovalAsk ask, bool critical) async {
      // Board task-permission-1209, read per step so a change reaches a
      // running task. Auto: only a critical step asks (deleting, sudo,
      // rewriting git history, a write that always confirms). Confirm: every
      // step asks, and "这个任务里都允许" covers the later ordinary ones.
      // Read-only: nothing changes, so nothing is asked.
      final mode = this.mode?.call() ?? TaskMode.auto;
      if (mode == TaskMode.readOnly) return false;
      if (!critical && (mode == TaskMode.auto || running.allowAll)) {
        return true;
      }
      final approvals = this.approvals;
      if (approvals == null) throw const ApprovalReleased('');
      final request = approvals.request(
        task: task,
        critical: critical,
        ask: ask,
      );
      final answer = await request.outcome;
      if (answer.decision == 'released') {
        running.silence();
        _parked[task] = request.approval;
        throw ApprovalReleased(request.approval);
      }
      if (answer.decision == 'approve' && answer.forTask) {
        running.allowAll = true;
      }
      // Switched to read-only while the card waited: the old card no longer
      // lets anything change.
      if (this.mode?.call() == TaskMode.readOnly) return false;
      return answer.decision == 'approve';
    }

    void progress(TaskStep input) {
      var text = input.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.length > taskStepMax) text = text.substring(0, taskStepMax);
      if (text.isEmpty ||
          running.quiet ||
          !identical(_running[task], running)) {
        return;
      }
      final step = TaskStep.fromJson({
        ...input.toJson(),
        'text': text,
        'at': DateTime.now().toUtc().toIso8601String(),
      })!;
      final steps = _steps.remove(task) ?? <TaskStep>[];
      // A later report of the same step (its status) replaces it in place
      // and keeps when it started.
      final same = step.index == null
          ? -1
          : steps.indexWhere((s) => s.index == step.index);
      if (same >= 0) {
        steps[same] = step.replacing(steps[same]);
      } else if (step.index != null ||
          steps.isEmpty ||
          steps.last.index != null ||
          steps.last.text != text) {
        steps.add(step);
      }
      _steps[task] = steps.length > taskStepsKeep
          ? steps.sublist(steps.length - taskStepsKeep)
          : steps;
      while (_steps.length > _taskStepsTasks) {
        _steps.remove(_steps.keys.first);
      }
    }

    unawaited(() async {
      TaskRunResult result;
      try {
        result = await executor.run(
          task: task,
          spec: spec,
          cancelled: running.cancel.future,
          approve: approve,
          progress: progress,
        );
      } on ApprovalReleased {
        running.silence();
        // Q18: the workspace is let go; a later approval runs it again.
        if (identical(_running[task], running)) _running.remove(task);
        _drive();
        return;
      } catch (error) {
        result = (status: 'failed', text: '$error');
      }
      running.silence();
      if (!identical(_running[task], running)) return;
      _running.remove(task);
      final now = _model?.item(taskKey(task));
      if (!identical(_model, model) || now?['state'] != 'running') return;
      if (running.cancel.isCompleted) {
        if (now!['cancelRequested'] == true) {
          _finish(model, task, 'failed', '', 'cancelled');
        }
      } else {
        _finish(model, task, result.status, result.text);
      }
      _drive();
    }());
  }

  void _finish(
    WorkModel model,
    String task,
    String status,
    String text, [
    String? reason,
  ]) {
    _parked.remove(task);
    // The steps stay (the latest few tasks' worth): the creator reads them
    // once more when the task ends.
    final body = text.length > _resultTextMax
        ? text.substring(0, _resultTextMax)
        : text;
    _once(model, task, 'result', {
      'type': 'task.result',
      'task': task,
      'status': status,
      'result': {if (body.isNotEmpty) 'text': body, 'reason': ?reason},
    });
  }

  /// The creator's side: each of its finished tasks, once, into the
  /// conversation it came from.
  void _deliver(WorkModel model) {
    final deliver = this.deliver, delivered = this.delivered;
    if (deliver == null || delivered == null) return;
    for (final MapEntry(:key, value: item) in model.items.entries) {
      if (item['kind'] != 'task' ||
          item['by'] != model.device ||
          item['state'] != 'finished' ||
          !key.startsWith('task:')) {
        continue;
      }
      final task = key.substring('task:'.length);
      if (delivered.has(task) || _delivering.contains(task)) continue;
      final spec = readSpec(item['spec']);
      final result = item['result'] is Map ? item['result'] as Map : const {};
      final executor = item['executor'] as String;
      final text = spec == null
          ? null
          : resultMessageText(
              spec,
              item['status'] as String? ?? '',
              _text(result['reason']),
              _text(result['text']),
              name?.call(executor) ?? executor,
            );
      if (spec == null || text == null) {
        delivered.add(task);
        continue;
      }
      // Recorded once the message is in; a failed write is tried again on
      // a later pass (the message id keeps the conversation from two).
      _delivering.add(task);
      void done() {
        _delivering.remove(task);
        // Still the same Space: `delivered` now points at the bound one.
        if (identical(_model, model)) delivered.add(task);
      }

      try {
        final out = deliver((
          id: resultMessageId(task),
          conversation: spec.conversation,
          text: text,
          task: task,
          status: item['status'] as String,
        ));
        if (out is Future) {
          out.then((_) => done(), onError: (_) => _delivering.remove(task));
        } else {
          done();
        }
      } catch (_) {
        _delivering.remove(task);
      }
    }
  }

  /// On shutdown the running tasks broke off: say so now.
  void interrupt() {
    final model = _model;
    if (model == null) return;
    for (final task in [..._running.keys]) {
      final running = _running.remove(task)!;
      running.silence();
      if (!running.cancel.isCompleted) running.cancel.complete();
      final item = model.item(taskKey(task));
      if (item?['state'] == 'running' && item!['claimer'] == model.device) {
        _finish(model, task, 'unknown', '', 'interrupted');
      }
    }
  }

  static String? _text(Object? v) => v is String ? v : null;

  static String _stamp(DateTime t) {
    // 16 §1's one spelling: milliseconds, three digits, `Z`.
    final u = t.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}T'
        '${two(u.hour)}:${two(u.minute)}:${two(u.second)}.'
        '${u.millisecond.toString().padLeft(3, '0')}Z';
  }

  String _newId() {
    const hex = '0123456789abcdef';
    return List.generate(32, (_) => hex[_random.nextInt(16)]).join();
  }
}
