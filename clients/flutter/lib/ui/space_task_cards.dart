import 'dart:async';

import 'package:flutter/material.dart';

import '../sync/space_task_runner.dart' show DelegateTarget;
import '../sync/space_tasks.dart';
import 'theme.dart';
import 'motion.dart';

/// 15 §P4, board A ①: tasks handed to another device of the Space, for the
/// conversation they came from. A card says where it runs or what it waits
/// for; a finished task is an ordinary result message, so only a result that
/// needs the person (unknown, expired) keeps its card. Only the device that
/// handed it over moves or cancels it; any device answers "still want it?".
class SpaceTaskCards extends StatefulWidget {
  const SpaceTaskCards({
    super.key,
    required this.tasks,
    required this.names,
    required this.conversation,
    required this.targets,
    this.language = 'zh',
    this.now,
    this.margin = const EdgeInsets.fromLTRB(16, 4, 16, 8),
  });
  final SpaceTasks tasks;
  final Map<String, String> Function() names;

  /// The conversation on screen; cards of other conversations stay out.
  final String? Function() conversation;
  final List<DelegateTarget> Function() targets;
  final String language;
  final DateTime Function()? now;
  final EdgeInsetsGeometry margin;

  @override
  State<SpaceTaskCards> createState() => _SpaceTaskCardsState();
}

class _SpaceTaskCardsState extends State<SpaceTaskCards> {
  final closed = <String>{}, busy = <String>{}, open = <String>{};
  final errors = <String, String>{};
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    widget.tasks.addListener(_changed);
  }

  @override
  void didUpdateWidget(SpaceTaskCards old) {
    super.didUpdateWidget(old);
    if (!identical(old.tasks, widget.tasks)) {
      old.tasks.removeListener(_changed);
      widget.tasks.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.tasks.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _act(TaskCard card, bool Function() action) {
    if (busy.contains(card.task)) return;
    setState(() {
      busy.add(card.task);
      errors.remove(card.task);
    });
    var ok = false;
    try {
      ok = action();
    } on StateError {
      ok = false;
    }
    setState(() {
      busy.remove(card.task);
      if (!ok) {
        errors[card.task] = t('没有送出，请稍后再试', 'Couldn’t send. Try again later.');
      }
    });
  }

  Future<void> _swap(TaskCard card, List<DelegateTarget> others) async {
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
    _act(card, () => widget.tasks.reassign(card.task, target.device) != null);
  }

  @override
  Widget build(BuildContext context) {
    final conversation = widget.conversation();
    const states = {
      TaskCardState.waiting,
      TaskCardState.confirm,
      TaskCardState.running,
      TaskCardState.unknown,
      TaskCardState.expired,
    };
    final shown = [
      for (final c in widget.tasks.cards())
        if (c.conversation == conversation &&
            states.contains(c.state) &&
            !closed.contains(c.task))
          c,
    ];
    if (shown.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: widget.margin,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .35,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [for (final c in shown) _card(c)],
          ),
        ),
      ),
    );
  }

  Widget _card(TaskCard c) {
    final where = widget.names()[c.executor] ?? c.executor;
    final now = (widget.now ?? DateTime.now)();
    final waiting = busy.contains(c.task);
    final others = c.mine
        ? [
            for (final o in widget.targets())
              if (o.device != c.executor) o,
          ]
        : const <DelegateTarget>[];
    final swap =
        others.isNotEmpty &&
        !c.cancelRequested &&
        (c.state == TaskCardState.waiting || c.state == TaskCardState.running);
    late final String status;
    String? note;
    var color = Nova.accent;
    final actions = <Widget>[];
    Widget link(String label, VoidCallback onPressed) =>
        TextButton(onPressed: waiting ? null : onPressed, child: Text(label));
    Widget dismiss() => IconButton(
      tooltip: t('收起', 'Dismiss'),
      icon: Icon(Icons.close, size: 18, color: Nova.tertiary),
      onPressed: () => setState(() => closed.add(c.task)),
    );
    // "查看进展": asked of the executor while open (board
    // space-task-progress-1207 A); nothing of it is on the log.
    final expanded = open.contains(c.task);
    final canView =
        c.state == TaskCardState.running || c.state == TaskCardState.unknown;
    if (canView) {
      actions.add(
        TextButton(
          onPressed: () => setState(() {
            if (!open.remove(c.task)) open.add(c.task);
          }),
          child: Text(
            expanded ? t('收起进展', 'Hide progress') : t('查看进展', 'View progress'),
          ),
        ),
      );
    }
    switch (c.state) {
      case TaskCardState.running:
        final since = DateTime.tryParse(c.since ?? '');
        final minutes = since == null
            ? null
            : (now.difference(since).inSeconds / 60).round().clamp(1, 1 << 30);
        status = minutes == null
            ? t('在 $where 上做', 'On $where')
            : t('在 $where 上做 · $minutes 分钟', 'On $where · $minutes min');
        if (c.cancelRequested) note = t('正在停下…', 'Stopping…');
        if (swap) {
          actions.add(
            link(t('换一台', 'Use another device'), () => _swap(c, others)),
          );
        }
        if (c.mine && !c.cancelRequested) {
          actions.add(
            link(
              t('取消', 'Cancel'),
              () => _act(c, () => widget.tasks.cancel(c.task)),
            ),
          );
        }
      case TaskCardState.waiting:
        color = Nova.amber;
        status = t('等 $where 上线', 'Waiting for $where to come online');
        note = t(
          '上线后自动开始 · 24 小时内有效',
          'Starts when it comes online · valid for 24 hours',
        );
        if (swap) {
          actions.add(
            link(t('换一台', 'Use another device'), () => _swap(c, others)),
          );
        }
        if (c.mine) {
          actions.add(
            link(
              t('取消', 'Cancel'),
              () => _act(c, () => widget.tasks.cancel(c.task)),
            ),
          );
        }
      case TaskCardState.confirm:
        final created = DateTime.tryParse(c.created) ?? now;
        final hours = (now.difference(created).inMinutes / 60).round().clamp(
          1,
          1 << 30,
        );
        status = t('$where 上线了', '$where is online');
        note = t(
          '这个任务排了 $hours 小时，还要做吗？',
          'This task waited $hours h. Still want it?',
        );
        actions
          ..add(
            FilledButton(
              onPressed: waiting
                  ? null
                  : () => _act(c, () => widget.tasks.confirm(c.task, true)),
              child: Text(t('开始', 'Start')),
            ),
          )
          ..add(
            OutlinedButton(
              onPressed: waiting
                  ? null
                  : () => _act(c, () => widget.tasks.confirm(c.task, false)),
              child: Text(t('不用了', 'No thanks')),
            ),
          );
      case TaskCardState.unknown:
        color = Nova.amber;
        status = t('结果未知', 'Result unknown');
        note = t(
          '$where 中途断开，不知道做到哪一步。做过的操作不会重放。',
          '$where disconnected midway; it’s unclear how far it got. Steps already done won’t be replayed.',
        );
        if (c.mine) {
          actions.add(
            FilledButton(
              onPressed: waiting
                  ? null
                  : () => _act(c, () => widget.tasks.redo(c.task) != null),
              child: Text(t('重新做', 'Redo')),
            ),
          );
        }
        actions.add(dismiss());
      default:
        color = Nova.tertiary;
        status = t('已过期', 'Expired');
        note = t(
          '$where 24 小时内没有上线',
          '$where didn’t come online within 24 hours',
        );
        if (c.mine) {
          actions.add(
            OutlinedButton(
              onPressed: waiting
                  ? null
                  : () => _act(c, () => widget.tasks.redo(c.task) != null),
              child: Text(t('重新交代', 'Hand it over again')),
            ),
          );
        }
        actions.add(dismiss());
    }
    final error = errors[c.task];
    return Padding(
      key: ValueKey('task-${c.task}'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        container: true,
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Nova.inset,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  c.title,
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        margin: const EdgeInsets.only(right: 6),
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      Flexible(
                        child: Text(
                          status,
                          style: TextStyle(color: color, fontSize: 14),
                        ),
                      ),
                    ],
                  ),
                ),
                if (note != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      note,
                      style: TextStyle(color: Nova.secondary, fontSize: 14),
                    ),
                  ),
                if (canView && expanded)
                  TaskProgressPanel(
                    key: ValueKey('progress-${c.task}'),
                    load: () => widget.tasks.progress(c),
                    where: where,
                    unknown: c.state == TaskCardState.unknown,
                    language: widget.language,
                  ),
                if (actions.isNotEmpty || error != null)
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ...actions,
                      if (error != null)
                        Text(
                          error,
                          style: TextStyle(color: Nova.red, fontSize: 13),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// While a card is open it asks again this often; closing it stops (board
/// space-task-progress-1207 A ③).
const progressRefresh = Duration(seconds: 15);

/// The executor's latest steps, asked of it now (board A ②③). An executor
/// that cannot be reached says so without an error or a retry button; the
/// next ask fills it in once it is back (board B ④⑤). One too old to answer
/// says that instead, with any steps the log still holds from it.
class TaskProgressPanel extends StatefulWidget {
  const TaskProgressPanel({
    super.key,
    required this.load,
    required this.where,
    required this.unknown,
    this.language = 'zh',
    this.refresh = progressRefresh,
  });
  final Future<TaskProgress?> Function() load;
  final String where;
  final bool unknown;
  final String language;
  final Duration refresh;

  @override
  State<TaskProgressPanel> createState() => _TaskProgressPanelState();
}

class _TaskProgressPanelState extends State<TaskProgressPanel> {
  TaskProgress? steps;
  bool loading = true;
  Timer? timer;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _ask();
    timer = Timer.periodic(widget.refresh, (_) => _ask());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _ask() async {
    TaskProgress? got;
    try {
      got = await widget.load();
    } catch (_) {
      got = null;
    }
    if (!mounted) return;
    setState(() {
      loading = false;
      steps = got;
    });
  }

  @override
  Widget build(BuildContext context) {
    final where = widget.where;
    Widget note(String text) => Text(
      text,
      style: TextStyle(color: Nova.secondary, fontSize: 14, height: 1.45),
    );
    Widget meta(String text, {bool live = false}) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          if (live)
            Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.only(right: 6),
              decoration: BoxDecoration(color: Nova.ok, shape: BoxShape.circle),
            ),
          Text(text, style: TextStyle(color: Nova.tertiary, fontSize: 12.5)),
        ],
      ),
    );
    final List<Widget> body;
    final got = steps;
    if (loading) {
      body = [
        Row(
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Nova.accent,
              ),
            ),
            const SizedBox(width: 8),
            note(t('正在问 $where…', 'Asking $where…')),
          ],
        ),
      ];
    } else if (got == null) {
      body = [
        note(
          widget.unknown
              ? t(
                  '$where 上线后可以在这里看它做到了哪一步。',
                  'Once $where is back online, you can see here how far it got.',
                )
              : t(
                  '$where 暂时连不上，看不到进展。任务还在它那里继续做，做完结果会发回这里。',
                  '$where can’t be reached right now, so progress isn’t available. The task keeps running there and the result will come back here.',
                ),
        ),
        if (!widget.unknown)
          meta(t('$where 上线后自动刷新', 'Refreshes when $where is back online')),
      ];
    } else {
      final list = [
        for (final (i, step) in got.steps.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_clock(step.at) case final at?)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      at,
                      style: TextStyle(
                        color: Nova.tertiary,
                        fontSize: 13,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                Expanded(
                  child: Text(
                    step.text,
                    style: TextStyle(
                      color: i == got.steps.length - 1
                          ? Nova.text
                          : Nova.secondary,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ];
      body = got.unsupported
          ? [
              note(
                widget.unknown
                    ? t(
                        '$where 的版本较旧，看不到它做到了哪一步。',
                        '$where runs an older version, so it can’t show how far it got.',
                      )
                    : t(
                        '$where 的版本较旧，看不到实时进展。任务还在它那里继续做，做完结果会发回这里。',
                        '$where runs an older version, so live progress isn’t available. The task keeps running there and the result will come back here.',
                      ),
              ),
              if (list.isNotEmpty) ...[
                const SizedBox(height: 6),
                ...list,
                meta(t('$where 早先报告的步骤', 'Steps $where reported earlier')),
              ],
            ]
          : [
              if (list.isEmpty) note(t('还没有可以看的步骤', 'No steps to show yet')),
              ...list,
              meta(t('来自 $where · 刚刚', 'From $where · just now'), live: true),
            ];
    }
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Nova.separator, width: .5)),
      ),
      child: Semantics(
        liveRegion: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: body,
        ),
      ),
    );
  }
}

/// A step's time as the clock shows it (local hours and minutes).
String? _clock(String? at) {
  final t = at == null ? null : DateTime.tryParse(at)?.toLocal();
  if (t == null) return null;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}';
}
