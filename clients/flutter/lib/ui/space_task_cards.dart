import 'dart:async';

import 'package:flutter/material.dart';

import '../sync/space_task_runner.dart' show DelegateTarget;
import '../sync/space_tasks.dart';
import 'task_tool_steps.dart';
import 'theme.dart';
import 'tool_timeline.dart';
import 'motion.dart';

/// While a task runs, its timeline asks the executor again this often; off
/// screen it does not ask.
const progressRefresh = Duration(seconds: 8);

/// A delegated task in the conversation it came from (15 §P4): its steps as
/// the chat shows a run of tools (feedback 12-10), the live rail under the
/// message that handed it over while it runs, one folded line once it ends.
/// Since 12-11 (board task-delegation-1211) it also carries what the card
/// above the chat used to: a quiet line with where it stands and 取消 /
/// 换一台, and a small card under the steps for what needs the person
/// (start after a long wait, redo an unknown or expired one). Whether the
/// device is online is the chat header's to say. Only the device that
/// handed it over moves or cancels it; any device answers "still want it?". Asked of the executor (board
/// space-task-progress-1207 A); one that cannot be reached, or runs a
/// version too old to answer, says so in one quiet line, and the next ask
/// fills it in. The steps last read stay once the task ends.
class TaskTimeline extends StatefulWidget {
  const TaskTimeline({
    super.key,
    required this.tasks,
    required this.task,
    required this.names,
    this.language = 'zh',
    this.refresh = progressRefresh,
    this.targets,
    this.online,
    this.now,
  });
  final SpaceTasks tasks;
  final String task;
  final Map<String, String> Function() names;
  final String language;
  final Duration refresh;

  /// The devices a waiting task may move to; none offers no 换一台.
  final List<DelegateTarget> Function()? targets;

  /// Whether a device is online now: a task not yet picked up says it is
  /// being handed over when its device is, else when it will start.
  final bool Function(String device)? online;
  final DateTime Function()? now;

  @override
  State<TaskTimeline> createState() => _TaskTimelineState();
}

enum _Reach { asking, ok, unreachable, unsupported }

/// Unknown and expired tasks put away this run of the app, per task list
/// (a new Space or account starts with none put away).
final _dismissedBy = Expando<Set<String>>();

class _TaskTimelineState extends State<TaskTimeline> {
  List<TaskStep>? steps;
  bool busy = false;
  String? error;
  var reach = _Reach.asking;
  Timer? timer;
  bool asking = false;

  /// An ask came while one was under way: ask again when it returns, so a
  /// task that just ended still reads its last steps.
  bool askAgain = false;
  TaskCardState? asked;
  Set<String> get _dismissed => _dismissedBy[widget.tasks] ??= <String>{};
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  TaskCard? get card =>
      widget.tasks.cards().where((c) => c.task == widget.task).firstOrNull;

  @override
  void initState() {
    super.initState();
    steps = widget.tasks.seenSteps(widget.task);
    widget.tasks.addListener(_changed);
    _sync(rebuild: false);
  }

  @override
  void didUpdateWidget(TaskTimeline old) {
    super.didUpdateWidget(old);
    final sameTasks = identical(old.tasks, widget.tasks);
    if (!sameTasks) {
      old.tasks.removeListener(_changed);
      widget.tasks.addListener(_changed);
    }
    if (!sameTasks || old.task != widget.task) {
      // Another task: nothing read for the old one carries over.
      timer?.cancel();
      timer = null;
      steps = widget.tasks.seenSteps(widget.task);
      asked = null;
      reach = _Reach.asking;
      error = null;
      _sync(rebuild: false);
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    widget.tasks.removeListener(_changed);
    super.dispose();
  }

  /// Asks while the task runs, and once more when it ends (the executor
  /// keeps the last steps a while), so the folded line shows how each step
  /// really ended. Not while the chat is hidden (a full-screen call).
  void _changed() => _sync(rebuild: true);

  void _sync({required bool rebuild}) {
    final state = card?.state;
    final live = state == TaskCardState.running;
    if (live && timer == null) {
      timer = Timer.periodic(widget.refresh, (_) {
        if (mounted && TickerMode.valuesOf(context).enabled) unawaited(_ask());
      });
    } else if (!live) {
      timer?.cancel();
      timer = null;
    }
    const started = {
      TaskCardState.running,
      TaskCardState.unknown,
      TaskCardState.done,
      TaskCardState.failed,
      TaskCardState.cancelled,
    };
    if (state != asked && started.contains(state)) {
      asked = state;
      unawaited(_ask());
    } else if (rebuild && mounted) {
      setState(() {});
    }
  }

  Future<void> _ask() async {
    final c = card;
    if (c == null) return;
    if (asking) {
      askAgain = true;
      return;
    }
    asking = true;
    final tasks = widget.tasks;
    final task = widget.task;
    TaskProgress? got;
    try {
      got = await tasks.progress(c);
    } catch (_) {
      got = null;
    } finally {
      asking = false;
    }
    if (askAgain) {
      askAgain = false;
      if (mounted) {
        unawaited(_ask());
      } else {
        // The chat let this timeline go (the task ended before any step
        // was seen): ask anyway, so steps found bring it back.
        final again = tasks.cards().where((c) => c.task == task).firstOrNull;
        if (again != null) unawaited(tasks.progress(again));
      }
    }
    if (!mounted) return;
    // Asked for a task this timeline no longer shows.
    if (!identical(tasks, widget.tasks) || task != widget.task) return;
    setState(() {
      reach = got == null
          ? _Reach.unreachable
          : got.unsupported
          ? _Reach.unsupported
          : _Reach.ok;
      if (got != null && (got.steps.isNotEmpty || steps == null)) {
        steps = got.steps;
      }
    });
  }

  void _act(bool Function() action) {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    var ok = false;
    try {
      ok = action();
    } on StateError {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      if (!ok) error = t('没有送出，请稍后再试', 'Couldn’t send. Try again later.');
    });
  }

  Future<void> _swap(TaskCard c, List<DelegateTarget> others) async {
    final target = others.length == 1
        ? others.single
        : await showNovaSheet<DelegateTarget>(
            context,
            builder: (context) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final o in others)
                    ListTile(
                      title: Text(o.name),
                      onTap: () => Navigator.pop(context, o),
                    ),
                ],
              ),
            ),
          );
    if (target == null || !mounted) return;
    _act(() => widget.tasks.reassign(c.task, target.device) != null);
  }

  Widget _link(String label, VoidCallback onPressed) => TextButton(
    onPressed: busy ? null : onPressed,
    style: TextButton.styleFrom(
      minimumSize: const Size(44, 32),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const TextStyle(fontSize: 13),
    ),
    child: Text(label),
  );

  /// Where a task not ended stands, in one quiet line with its 取消 /
  /// 换一台; null when there is nothing to say.
  Widget? _statusLine(TaskCard c, String where) {
    final now = (widget.now ?? DateTime.now)();
    String? text;
    final actions = <Widget>[];
    void cancel() => actions.add(
      _link(t('取消', 'Cancel'), () => _act(() => widget.tasks.cancel(c.task))),
    );
    switch (c.state) {
      case TaskCardState.waiting:
        text = widget.online?.call(c.executor) ?? true
            ? t('正在分配至 $where…', 'Assigning to $where…')
            : t(
                '上线后自动开始 · 24 小时内有效',
                'Starts when it comes online · valid for 24 hours',
              );
        final others = c.mine && !c.cancelRequested
            ? [
                for (final o
                    in widget.targets?.call() ?? const <DelegateTarget>[])
                  if (o.device != c.executor) o,
              ]
            : const <DelegateTarget>[];
        if (others.isNotEmpty) {
          actions.add(
            _link(t('换一台', 'Use another device'), () => _swap(c, others)),
          );
        }
        if (c.mine && !c.cancelRequested) cancel();
      case TaskCardState.running:
        final since = DateTime.tryParse(c.since ?? '');
        final minutes = since == null
            ? null
            : (now.difference(since).inSeconds / 60).round().clamp(1, 1 << 30);
        text = c.cancelRequested
            ? t('正在停下…', 'Stopping…')
            : minutes == null
            ? t('在 $where 上做', 'On $where')
            : t('在 $where 上做 · $minutes 分钟', 'On $where · $minutes min');
        if (c.mine && !c.cancelRequested) cancel();
      default:
        return null;
    }
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 2),
          child: Text(text, style: novaProcessText(color: Nova.tertiary)),
        ),
        ...actions,
      ],
    );
  }

  /// What needs the person: start after a long wait, or redo one whose
  /// result is unknown or that expired. Null for the rest.
  Widget? _decision(TaskCard c, String where) {
    if (_dismissed.contains(c.task)) return null;
    final now = (widget.now ?? DateTime.now)();
    Widget dismiss() => IconButton(
      tooltip: t('收起', 'Dismiss'),
      visualDensity: VisualDensity.compact,
      icon: Icon(Icons.close, size: 16, color: Nova.tertiary),
      onPressed: () => setState(() => _dismissed.add(c.task)),
    );
    String? title;
    final String text;
    var color = Nova.amber;
    final actions = <Widget>[];
    Widget? close;
    switch (c.state) {
      case TaskCardState.confirm:
        final created = DateTime.tryParse(c.created) ?? now;
        final hours = (now.difference(created).inMinutes / 60).round().clamp(
          1,
          1 << 30,
        );
        text = t(
          '$where 上线了。这个任务排了 $hours 小时，还要做吗？',
          '$where is online. This task waited $hours h. Still want it?',
        );
        actions
          ..add(
            FilledButton(
              onPressed: busy
                  ? null
                  : () => _act(() => widget.tasks.confirm(c.task, true)),
              child: Text(t('开始', 'Start')),
            ),
          )
          ..add(
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => _act(() => widget.tasks.confirm(c.task, false)),
              child: Text(t('不用了', 'No thanks')),
            ),
          );
      case TaskCardState.unknown:
        title = t('结果未知', 'Result unknown');
        text = t(
          '$where 中途断开，不知道做到哪一步。做过的操作不会重放。',
          '$where disconnected midway; it’s unclear how far it got. Steps already done won’t be replayed.',
        );
        if (c.mine) {
          actions.add(
            FilledButton(
              onPressed: busy
                  ? null
                  : () => _act(() => widget.tasks.redo(c.task) != null),
              child: Text(t('重新做', 'Redo')),
            ),
          );
        }
        close = dismiss();
      case TaskCardState.expired:
        color = Nova.tertiary;
        title = t('已过期', 'Expired');
        text = t(
          '$where 24 小时内没有上线',
          '$where didn’t come online within 24 hours',
        );
        if (c.mine) {
          actions.add(
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => _act(() => widget.tasks.redo(c.task) != null),
              child: Text(t('重新交代', 'Hand it over again')),
            ),
          );
        }
        close = dismiss();
      default:
        return null;
    }
    final style = TextStyle(color: Nova.text, fontSize: 14, height: 1.45);
    return Container(
      key: ValueKey('task-${c.task}'),
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 8),
      decoration: BoxDecoration(
        color: Nova.sheetCell.withValues(alpha: .75),
        border: Border.all(color: Nova.separator),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        if (title != null)
                          TextSpan(
                            text: '$title：',
                            style: TextStyle(
                              color: color,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        TextSpan(text: text),
                      ],
                    ),
                    style: style,
                  ),
                  if (actions.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(spacing: 8, children: actions),
                    ),
                ],
              ),
            ),
          ),
          ?close,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = card;
    final state = c?.state;
    final running = state == TaskCardState.running;
    final where = c == null ? '' : widget.names()[c.executor] ?? c.executor;
    // Not started yet: no steps to show, only where it stands.
    final started = !{
      TaskCardState.waiting,
      TaskCardState.confirm,
      TaskCardState.expired,
    }.contains(state);
    final shown = started ? steps ?? const <TaskStep>[] : const <TaskStep>[];
    final status = c == null ? null : _statusLine(c, where);
    final decision = c == null ? null : _decision(c, where);
    String? note;
    if (started && (running || state == TaskCardState.unknown)) {
      note = switch (reach) {
        _Reach.asking when shown.isEmpty => t(
          '正在问 $where 做到哪一步…',
          'Asking $where how far it got…',
        ),
        _Reach.unreachable => t(
          '$where 暂时连不上，${shown.isEmpty ? '看不到进展' : '下面是上次看到的进展'}。任务还在它那里继续做，做完结果会发回这里。',
          '$where can’t be reached right now${shown.isEmpty ? ', so progress isn’t available' : '; these are the last steps seen'}. The task keeps running there and the result will come back here.',
        ),
        _Reach.unsupported => t(
          '$where 的版本较旧，看不到实时进展。',
          '$where runs an older version, so live progress isn’t available.',
        ),
        _ when shown.isEmpty && running => t(
          '$where 已开始，还没有步骤',
          '$where has started; no steps yet',
        ),
        _ => null,
      };
    }
    if (shown.isEmpty && note == null && status == null && decision == null) {
      return const SizedBox.shrink();
    }
    final end = switch (state) {
      TaskCardState.running => TaskTimelineEnd.running,
      TaskCardState.done => TaskTimelineEnd.done,
      TaskCardState.unknown => TaskTimelineEnd.unknown,
      _ => TaskTimelineEnd.stopped,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        container: true,
        liveRegion: running,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (shown.isNotEmpty)
              ToolTimeline(
                steps: taskStepsToToolSteps(
                  shown,
                  end: end,
                  language: widget.language,
                ),
                running: running,
                scrolls: true,
                leads: taskStepLeads(shown),
              ),
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(note, style: novaProcessText(color: Nova.tertiary)),
              ),
            if (status != null)
              Padding(padding: const EdgeInsets.only(top: 2), child: status),
            ?decision,
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  error!,
                  style: TextStyle(color: Nova.red, fontSize: 13),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
