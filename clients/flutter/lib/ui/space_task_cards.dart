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
    // "查看进展": the executor's latest steps, live while it runs, kept when it
    // broke off (board A ①).
    final expanded = open.contains(c.task);
    final canView =
        c.progress.isNotEmpty &&
        (c.state == TaskCardState.running || c.state == TaskCardState.unknown);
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
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final (i, step) in c.progress.indexed)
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
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                Expanded(
                                  child: Text(
                                    step.text,
                                    style: TextStyle(
                                      color: i == c.progress.length - 1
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
                      ],
                    ),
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

/// A step's time as the clock shows it (local hours and minutes).
String? _clock(String? at) {
  final t = at == null ? null : DateTime.tryParse(at)?.toLocal();
  if (t == null) return null;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}';
}
