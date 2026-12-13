// Layout and collapse rules adapted from Mika (https://github.com/wangzan101/Mika,
// Apache-2.0, commit 5f630d9), Copyright 2026 wangzan101. Modified by NearSide:
// reimplemented in Flutter on NearSide tool messages (ChatViewModel.rows, StepLine,
// DoneLine; no Mika code or assets are copied).
import 'motion.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'theme.dart';
import 'tool_step.dart';

/// Dot state of a timeline row. Only the last row of a run carries a live
/// state; every earlier row is [ok] (its own failure shows as the subtitle).
enum ToolStepState { ok, run, wait, dim }

/// Minimum height of anything the user can tap.
const _tapTargetHeight = 44.0;

/// While a run is going, only this many of its latest rows are listed.
const toolTimelineVisibleSteps = 5;

/// The model's per-step sentence is clipped to this many characters.
const toolNarrationMaxChars = 80;

const _observeTools = {
  'file_read',
  'web_fetch',
  'web_search',
  'browser',
  'browser_open',
  'browser_observe',
  'browser_read',
  'observe',
  'computer_screenshot',
};

/// Read-only tools: consecutive calls on one target are one timeline row.
bool isObserveTool(String name) => _observeTools.contains(name);

/// Where a tool call acted. [label] is display-safe (a file name or host,
/// never the full path, URL, query or any other argument); [key] is the
/// undisplayed raw identity (full path or host) used to merge repeated reads,
/// so equal basenames in different directories stay apart.
class ToolTarget {
  const ToolTarget({required this.label, required this.key});
  final String label, key;
}

final _pathSeparator = RegExp(r'[\\/]');

/// Last component of a POSIX or Windows path; null when it has none.
String? pathBaseName(String path) {
  final parts = path.split(_pathSeparator).where((part) => part.isNotEmpty);
  return parts.isEmpty ? null : parts.last;
}

/// Target of a tool call, or null when unknown.
ToolTarget? toolTarget(String name, Object? arguments) {
  Object? decoded = arguments;
  if (decoded is String) {
    try {
      decoded = jsonDecode(decoded);
    } catch (_) {
      return null;
    }
  }
  if (decoded is! Map) return null;
  switch (name) {
    case 'file_read' || 'file_write' || 'file_edit':
      final raw = decoded['path'];
      final path = raw is String ? raw.trim() : null;
      final label = path == null || path.isEmpty ? null : pathBaseName(path);
      return label == null || label.trim().isEmpty
          ? null
          : ToolTarget(label: label, key: path!);
    case 'web_fetch' || 'browser' || 'browser_open' || 'browser_navigate':
      final url = decoded['url'];
      final host = url is String ? Uri.tryParse(url)?.host : null;
      return host == null || host.isEmpty
          ? null
          : ToolTarget(label: host, key: host);
    case 'computer_screenshot':
      final application = decoded['application'];
      final label = application is String ? application.trim() : '';
      return label.isEmpty ? null : ToolTarget(label: label, key: label);
  }
  return null;
}

/// Display-safe target label of a tool call; see [ToolTarget.label].
String? toolTargetLabel(String name, Object? arguments) =>
    toolTarget(name, arguments)?.label;

/// Stored messages are deep-copied on every read, so parsed targets are kept
/// by call content. Bounded, least recently used first out; oversized
/// arguments (file bodies) are parsed each time instead of being retained.
const _targetCacheLimit = 256;
const _targetCacheMaxArgumentChars = 4096;
final _targetCache = <String, ToolTarget?>{};

ToolTarget? _cachedTarget(String name, Object? arguments) {
  if (arguments is! String || arguments.length > _targetCacheMaxArgumentChars) {
    return toolTarget(name, arguments);
  }
  final key = '$name\u0000$arguments';
  if (_targetCache.containsKey(key)) {
    final hit = _targetCache.remove(key);
    _targetCache[key] = hit;
    return hit;
  }
  final target = toolTarget(name, arguments);
  _targetCache[key] = target;
  if (_targetCache.length > _targetCacheLimit) {
    _targetCache.remove(_targetCache.keys.first);
  }
  return target;
}

/// Targets of every tool call in [messages], by call id.
Map<String, ToolTarget> toolTargetsByCallId(List messages) {
  final targets = <String, ToolTarget>{};
  for (final message in messages) {
    if (message is! Map || message['role'] != 'assistant') continue;
    final calls = message['tool_calls'];
    if (calls is! List) continue;
    for (final call in calls) {
      if (call is! Map || call['id'] is! String || call['function'] is! Map) {
        continue;
      }
      final function = call['function'] as Map;
      final target = _cachedTarget(
        function['name'] as String? ?? '',
        function['arguments'],
      );
      if (target != null) targets[call['id'] as String] = target;
    }
  }
  return targets;
}

/// One-line, length-limited form of a model sentence for use as a row title.
String clipNarration(String text) {
  final line = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  final runes = line.runes.toList();
  return runes.length <= toolNarrationMaxChars
      ? line
      : '${String.fromCharCodes(runes.take(toolNarrationMaxChars - 1))}…';
}

/// The single line a finished run collapses to. Keeps NearSide's established
/// wording: "查看了 N 个文件 · N 次工具调用" plus an incomplete-step count.
String toolTimelineSummary({
  required String language,
  required List<ToolStep> steps,
  bool incomplete = false,
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final files = {
    for (final step in steps)
      if (step.name == 'file_read' &&
          step.completed &&
          step.completedReadPath != null)
        step.completedReadPath!,
  };
  final unfinished = steps.where((step) => !step.completed).length;
  final warned = steps.where((step) => step.warned).length;
  return [
    if (files.isNotEmpty)
      t('查看了 ${files.length} 个文件', 'Read ${files.length} files'),
    t('${steps.length} 次工具调用', '${steps.length} tool calls'),
    if (incomplete)
      t(
        '有 $unfinished 步没完成或需要你确认',
        unfinished == 1
            ? '1 step incomplete or needs your confirmation'
            : '$unfinished steps incomplete or need your confirmation',
      ),
    if (warned > 0)
      t(
        '$warned 步部分报错',
        warned == 1 ? '1 step partly failed' : '$warned steps partly failed',
      ),
  ].join(' · ');
}

/// The "N earlier steps" link shown while a run is going.
String earlierStepsLabel(String language, int count) => language == 'zh'
    ? '更早的 $count 步'
    : count == 1
    ? '1 earlier step'
    : '$count earlier steps';

/// How many leading rows are folded into the "earlier steps" link.
int hiddenEarlierSteps(
  int rowCount, {
  required bool running,
  bool showAll = false,
}) =>
    running && !showAll ? math.max(0, rowCount - toolTimelineVisibleSteps) : 0;

/// A displayable timeline row.
class ToolTimelineRow {
  const ToolTimelineRow({
    required this.step,
    required this.title,
    required this.text,
    this.narration,
    this.subtitle = '',
    this.state = ToolStepState.ok,
    this.count = 1,
    this.detail,
    this.refLabel,
    this.frame,
  });

  /// The agent's own step number when it supplies one, else list position.
  final int step;

  /// What the tool did: `label · target`.
  final String title;

  /// What the row says: the model's [narration] when present, else [title]
  /// (with the repeat count for merged reads).
  final String text;
  final String? narration;

  /// Why the step did not succeed; empty for completed steps.
  final String subtitle;
  final ToolStepState state;

  /// How many consecutive observe calls this row stands for.
  final int count;

  /// Longer model text shown when the row is tapped.
  final String? detail;
  final String? refLabel;
  final Future<Uint8List?> Function()? frame;
}

class _Draft {
  _Draft(this.index, this.first) : last = first, members = [first];
  final int index;
  final ToolStep first;
  final List<ToolStep> members;
  ToolStep last;
  int count = 1;
}

ToolStepState _liveState(String status, bool running) => switch (status) {
  'completed' => running ? ToolStepState.run : ToolStepState.ok,
  'running' || 'executing' || 'prepared' => ToolStepState.run,
  'awaiting_approval' || 'outcome_unknown' => ToolStepState.wait,
  _ => ToolStepState.dim,
};

String? _narrationOf(ToolStep step) {
  final text = clipNarration(step.narration ?? '');
  return text.isEmpty ? null : text;
}

/// Turns one run's chronological tool steps into timeline rows.
///
/// * Consecutive observe-like calls of the same tool, target, status and
///   narration merge into one row with a count.
/// * The model's narration wins over the tool label as the row text.
/// * Other tools read `label · target`.
/// * Only the last row carries a live [ToolStepState]; [running] says whether the
///   run is still going.
/// * With [mergeRuns] (a delegated task's timeline, board 1212 B), every run
///   of one tool after a clean step is one row too, whatever it acted on:
///   「执行命令 ×3 · npm, find, ls」, its steps' details listed when tapped.
///   A step that failed or partly failed ends its run, so it keeps its row.
List<ToolTimelineRow> buildToolSteps(
  List<ToolStep> steps, {
  bool running = false,
  bool mergeRuns = false,
}) {
  if (steps.isEmpty) return const [];
  String t(String zh, String en) => steps.first.language == 'zh' ? zh : en;
  final drafts = <_Draft>[];
  for (var i = 0; i < steps.length; i++) {
    final step = steps[i];
    final previous = drafts.isEmpty ? null : drafts.last;
    if (mergeRuns &&
        previous != null &&
        step.name == previous.last.name &&
        _narrationOf(step) == _narrationOf(previous.last) &&
        _cleanOrLive(previous.last) &&
        _cleanOrLive(step)) {
      previous
        ..members.add(step)
        ..last = step
        ..count += 1;
    } else if (!mergeRuns &&
        previous != null &&
        isObserveTool(step.name) &&
        step.name == previous.first.name &&
        step.mergeKey != null &&
        step.mergeKey == previous.first.mergeKey &&
        step.status == previous.last.status &&
        step.explanation == previous.last.explanation &&
        _narrationOf(step) == _narrationOf(previous.first)) {
      previous
        ..members.add(step)
        ..last = step
        ..count += 1;
    } else {
      drafts.add(_Draft(i, step));
    }
  }
  return [
    for (var i = 0; i < drafts.length; i++)
      () {
        final draft = drafts[i], first = draft.first, last = draft.last;
        final narration = _narrationOf(first);
        final target = first.target;
        final title = target == null ? first.label : '${first.label} · $target';
        final reasoning = first.reasoning?.trim();
        final run = mergeRuns && draft.count > 1;
        final runDetail = run
            ? draft.members
                  .map((m) => (m.reasoning ?? m.target ?? '').trim())
                  .where((d) => d.isNotEmpty)
                  .join('\n')
            : null;
        return ToolTimelineRow(
          step: first.stepIndex ?? draft.index + 1,
          title: title,
          narration: narration,
          text: run
              ? _runText(narration ?? first.label, draft.members)
              : narration ??
                    (draft.count > 1
                        ? '$title · ${t('${draft.count} 次', '×${draft.count}')}'
                        : title),
          subtitle: [
            if (!last.completed || last.warned) last.state,
            if (last.explanation.isNotEmpty) last.explanation,
          ].join(' · '),
          state: i == drafts.length - 1
              ? _liveState(last.status, running)
              : ToolStepState.ok,
          count: draft.count,
          detail: run
              ? (runDetail!.isEmpty ? null : runDetail)
              : reasoning == null || reasoning.isEmpty
              ? null
              : reasoning,
          refLabel: last.refLabel ?? first.refLabel,
          frame: last.frame ?? first.frame,
        );
      }(),
  ];
}

/// A step that may share a merged run: done cleanly, or still going. One
/// that failed or partly failed keeps its own row.
bool _cleanOrLive(ToolStep step) => step.completed
    ? !step.warned
    : const {'running', 'executing', 'prepared'}.contains(step.status);

/// A merged run of one tool: 「执行命令 ×3 · npm, find, ls」, at most three
/// of the places it acted on.
String _runText(String label, List<ToolStep> members) {
  final places = <String>{
    for (final m in members)
      if (m.target case final target? when target.isNotEmpty) target,
  }.toList();
  final shown = places.take(3).join(', ');
  return [
    '$label ×${members.length}',
    if (places.isNotEmpty) places.length > 3 ? '$shown…' : shown,
  ].join(' · ');
}

/// A run's steps: the live rail while running, one expandable line when done.
class ToolTimeline extends StatefulWidget {
  const ToolTimeline({
    super.key,
    required this.steps,
    this.running = false,
    this.fromLive,
    this.scrolls = false,
    this.leads,
  });
  final List<ToolStep> steps;
  final bool running;

  /// What the model said before a step, by its place in [steps] (a
  /// delegated task, board task-narration-1213 B): the rail breaks there and
  /// the words stand as their own paragraph above the steps that follow.
  final List<String?>? leads;

  /// A delegated task's timeline (board 1212 A+B): runs of one tool merge
  /// into a row, and the rail, live or opened from its line, scrolls inside
  /// a card about [toolTimelineVisibleSteps] rows tall that follows the
  /// newest step, instead of an "earlier steps" link and a rail that
  /// grows with the run.
  final bool scrolls;

  /// Asked once: true when, built done, the steps were just now seen
  /// running elsewhere (they moved into the reply's card as the run ended),
  /// so it opens as the live rail and folds into its line in place and the
  /// reader sees where the rail went. A timeline that ran here asks it too
  /// as it folds, so the claim never outlives the run.
  final bool Function()? fromLive;

  @override
  State<ToolTimeline> createState() => _ToolTimelineState();
}

class _ToolTimelineState extends State<ToolTimeline> {
  bool open = false, showAll = false;

  /// Shown as the live rail: while running, and for the first frame of a
  /// rail that just finished elsewhere.
  late bool _live = widget.running || (widget.fromLive?.call() ?? false);

  /// Rows already on screen: only a row that lands later rises in.
  final _arrived = <String>{};
  bool _settled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _settled = true;
      if (_live && !widget.running) setState(() => _live = false);
    });
  }

  @override
  void didUpdateWidget(covariant ToolTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.running) {
      _live = true;
    } else if (oldWidget.running) {
      _live = false;
      widget.fromLive?.call();
    }
  }

  bool _claim(String key) => _arrived.add(key) && _settled;

  @override
  Widget build(BuildContext context) {
    if (widget.steps.isEmpty) return const SizedBox.shrink();
    final live = _live;
    final rows = buildToolSteps(
      widget.steps,
      running: live,
      mergeRuns: widget.scrolls,
    );
    final language = widget.steps.first.language;
    final leads = widget.leads;
    final Widget rail = widget.scrolls
        ? ScrollingRail(
            language: language,
            child: leads != null && leads.any((l) => l != null)
                ? _ledRail(leads, live, language)
                : StepRail(
                    rows: rows,
                    language: language,
                    claim: live ? _claim : null,
                  ),
          )
        : StepRail(
            rows: rows,
            language: language,
            hiddenCount: hiddenEarlierSteps(
              rows.length,
              running: live,
              showAll: showAll,
            ),
            onShowEarlier: () => setState(() => showAll = true),
            claim: live ? _claim : null,
          );
    // The live rail folds into its line in place: one fades as the other
    // comes, and the height follows. This one size animation also carries
    // every change inside (a row landing, the line opening), so nothing
    // nested animates height against it.
    return NovaSwitcher(
      sized: true,
      style: NovaSwitch.fade,
      alignment: Alignment.topLeft,
      child: live
          ? Padding(
              key: const ValueKey('tool-timeline.live'),
              // The rail shows each step as it lands, straight on the ground.
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: rail,
            )
          : KeyedSubtree(
              key: const ValueKey('tool-timeline.done'),
              child: _done(context, rail),
            ),
    );
  }

  /// The steps in groups, each after what the model said before it.
  Widget _ledRail(List<String?> leads, bool live, String language) {
    final groups = <(String?, List<ToolStep>)>[];
    for (final (i, step) in widget.steps.indexed) {
      final lead = i < leads.length ? leads[i]?.trim() : null;
      if (groups.isEmpty || (lead != null && lead.isNotEmpty)) {
        groups.add((lead != null && lead.isNotEmpty ? lead : null, [step]));
      } else {
        groups.last.$2.add(step);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (g, (lead, steps)) in groups.indexed) ...[
          if (lead != null)
            NovaEnter(
              key: ValueKey('tool-lead:$g.in'),
              animate: live && _claim('tool-lead:$g'),
              child: Padding(
                padding: EdgeInsets.only(top: g == 0 ? 2 : 10, bottom: 4),
                child: Text(
                  lead,
                  key: ValueKey('tool-lead:$g'),
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 14,
                    height: 1.45,
                  ),
                ),
              ),
            ),
          StepRail(
            rows: buildToolSteps(
              steps,
              running: live && g == groups.length - 1,
              mergeRuns: true,
            ),
            language: language,
            keyPrefix: 'tool-step:$g',
            claim: live ? _claim : null,
          ),
        ],
      ],
    );
  }

  Widget _done(BuildContext context, Widget rail) {
    final language = widget.steps.first.language;
    String t(String zh, String en) => language == 'zh' ? zh : en;
    final incomplete = !widget.steps.every((step) => step.completed);
    final body = open
        ? Padding(
            padding: widget.scrolls
                ? const EdgeInsets.only(top: 4, bottom: 2)
                : const EdgeInsets.fromLTRB(8, 8, 8, 2),
            child: rail,
          )
        : const SizedBox(width: double.infinity);
    final summary = toolTimelineSummary(
      language: language,
      steps: widget.steps,
      incomplete: incomplete,
    );
    void toggle() => setState(() => open = !open);
    // Done, it folds into one quiet line; a run that left steps unfinished
    // or waiting on the reader says so with a red mark.
    final stuck = Nova.red;
    final capsule = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          expanded: open,
          label: summary,
          excludeSemantics: true,
          onTap: toggle,
          onTapHint: open ? t('收起步骤', 'Hide steps') : t('展开步骤', 'Show steps'),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: toggle,
            child: novaChipTarget(
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: novaProcessChip(),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      incomplete ? LucideIcons.info : LucideIcons.circleCheck,
                      size: 14,
                      color: incomplete ? stuck : Nova.tertiary,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        summary,
                        style: novaProcessText(
                          color: incomplete ? Nova.text : Nova.secondary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    NovaChevron(open: open, size: 12, color: Nova.tertiary),
                  ],
                ),
              ),
            ),
          ),
        ),
        // The timeline's switcher animates the height.
        body,
      ],
    );
    // The whole line toggles.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: toggle,
      child: Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        child: capsule,
      ),
    );
  }
}

/// Height of a [ScrollingRail]: about [toolTimelineVisibleSteps] tappable
/// rows.
const scrollingRailHeight = toolTimelineVisibleSteps * _tapTargetHeight;

/// A rail in a card of at most [scrollingRailHeight] that scrolls inside
/// (board 1212 A). It stays on the newest row as rows land; once the reader
/// scrolls up it stays put, and 「回到最新」 takes it back down and on.
class ScrollingRail extends StatefulWidget {
  const ScrollingRail({super.key, required this.child, this.language = 'zh'});
  final Widget child;
  final String language;

  @override
  State<ScrollingRail> createState() => _ScrollingRailState();
}

class _ScrollingRailState extends State<ScrollingRail> {
  final controller = ScrollController();

  /// Kept on the newest row as the rail grows.
  bool follow = true;

  /// Rows above the view (the top fades) and below it (「回到最新」).
  bool above = false, below = false;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _toEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !follow || !controller.hasClients) return;
      final end = controller.position.maxScrollExtent;
      if (controller.offset != end) controller.jumpTo(end);
    });
  }

  void _measure(ScrollMetrics m) {
    final nowAbove = m.pixels > 1;
    final nowBelow = m.pixels < m.maxScrollExtent - 1;
    if (nowAbove != above || nowBelow != below) {
      setState(() {
        above = nowAbove;
        below = nowBelow;
      });
    }
  }

  bool _onScroll(Notification n) {
    if (n is UserScrollNotification) {
      // The reader took over: follow again only once they leave it at the
      // newest row.
      follow =
          n.direction == ScrollDirection.idle &&
          n.metrics.pixels >= n.metrics.maxScrollExtent - 1;
    }
    if (n is ScrollMetricsNotification) {
      _measure(n.metrics);
      // The rail grew (a row landed, a row opened).
      _toEnd();
    } else if (n is ScrollUpdateNotification || n is ScrollEndNotification) {
      _measure((n as ScrollNotification).metrics);
    }
    // The card's own scrolling stays in the card: the chat list around it
    // would read a drag here as its own (and drop the keyboard).
    return n is ScrollNotification || n is ScrollMetricsNotification;
  }

  void _latest() {
    follow = true;
    if (!controller.hasClients) return;
    final end = controller.position.maxScrollExtent;
    if (NovaMotion.of(context).reduced) {
      controller.jumpTo(end);
    } else {
      unawaited(
        controller.animateTo(
          end,
          duration: NovaMotion.quick,
          curve: NovaMotion.standard,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    _toEnd();
    final label = widget.language == 'zh' ? '回到最新' : 'Latest';
    Widget list = SingleChildScrollView(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(10, 4, 12, 4),
      child: widget.child,
    );
    // The top fades while there is more above. The mask is always there,
    // so the scroll view keeps its place in the tree (and its position).
    list = ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (rect) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(above ? 0x00000000 : 0xff000000),
          const Color(0xff000000),
        ],
        stops: const [0, .18],
      ).createShader(rect),
      child: list,
    );
    return Container(
      key: const ValueKey('scrolling-rail'),
      decoration: BoxDecoration(
        color: Nova.cell,
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: scrollingRailHeight),
        child: NotificationListener<Notification>(
          onNotification: _onScroll,
          child: Stack(
            children: [
              list,
              if (below && !follow)
                PositionedDirectional(
                  end: 8,
                  bottom: 6,
                  child: Semantics(
                    button: true,
                    label: label,
                    excludeSemantics: true,
                    onTap: _latest,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _latest,
                      child: novaChipTarget(
                        Container(
                          key: const ValueKey('scrolling-rail.latest'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: Nova.page,
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x1f000000),
                                blurRadius: 8,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.arrowDown,
                                size: 13,
                                color: Nova.accent,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                label,
                                style: TextStyle(
                                  color: Nova.accent,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The vertical rail: a 1.5dp line through one dot per row, with the
/// "earlier steps" link on top when [hiddenCount] rows are folded away.
class StepRail extends StatelessWidget {
  const StepRail({
    super.key,
    required this.rows,
    this.hiddenCount = 0,
    this.onShowEarlier,
    this.language = 'zh',
    this.claim,
    this.keyPrefix = 'tool-step',
  });
  final List<ToolTimelineRow> rows;

  /// Sets apart the rows of one rail among several in one timeline.
  final String keyPrefix;
  final int hiddenCount;
  final VoidCallback? onShowEarlier;
  final String language;

  /// Asked once per row key: true lets a row that just landed open in.
  final bool Function(String key)? claim;

  @override
  Widget build(BuildContext context) {
    final shown = rows.skip(hiddenCount).toList();
    final link = hiddenCount > 0 && onShowEarlier != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (link)
          _RailRow(
            first: true,
            last: shown.isEmpty,
            state: ToolStepState.dim,
            onTap: onShowEarlier,
            semanticsLabel: earlierStepsLabel(language, hiddenCount),
            child: Text(
              earlierStepsLabel(language, hiddenCount),
              style: TextStyle(color: Nova.accent, fontSize: 13),
            ),
          ),
        for (var i = 0; i < shown.length; i++)
          () {
            final key = '$keyPrefix:${shown[i].step}:${i + hiddenCount}';
            // The timeline's own size follows the new row; the row itself
            // only rises and fades in.
            return NovaEnter(
              key: ValueKey('$key.in'),
              animate: claim?.call(key) ?? false,
              child: _StepTile(
                key: ValueKey(key),
                row: shown[i],
                first: i == 0 && !link,
                last: i == shown.length - 1,
                language: language,
              ),
            );
          }(),
      ],
    );
  }
}

class _StepTile extends StatefulWidget {
  const _StepTile({
    super.key,
    required this.row,
    required this.first,
    required this.last,
    required this.language,
  });
  final ToolTimelineRow row;
  final bool first, last;
  final String language;
  @override
  State<_StepTile> createState() => _StepTileState();
}

class _StepTileState extends State<_StepTile> {
  bool showDetail = false, showFrame = false;
  Future<Uint8List?>? frameBytes;

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    String t(String zh, String en) => widget.language == 'zh' ? zh : en;
    final current =
        row.state == ToolStepState.run || row.state == ToolStepState.wait;
    final detail = showDetail ? row.detail : null;
    return _RailRow(
      first: widget.first,
      last: widget.last,
      state: row.state,
      onTap: row.detail == null
          ? null
          : () => setState(() => showDetail = !showDetail),
      semanticsLabel: [
        row.text,
        if (row.subtitle.isNotEmpty) row.subtitle,
      ].join(' · '),
      extra: row.frame == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _FrameButton(
                  key: ValueKey('tool-step-frame:${row.step}'),
                  label: showFrame
                      ? t('收起当时的画面', 'Hide that screen')
                      : t('查看当时的画面', 'View that screen'),
                  expanded: showFrame,
                  onTap: () => setState(() {
                    showFrame = !showFrame;
                    frameBytes ??= row.frame!();
                  }),
                ),
                if (showFrame && frameBytes != null)
                  _FramePreview(bytes: frameBytes!, language: widget.language),
              ],
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AnimatedDefaultTextStyle(
            duration: NovaMotion.quick,
            curve: NovaMotion.standard,
            style: TextStyle(
              fontSize: 13,
              height: 1.35,
              fontWeight: current ? FontWeight.w600 : FontWeight.w400,
              color: current ? Nova.text : Nova.secondary,
            ),
            child: Text(row.text, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          if (row.subtitle.isNotEmpty || row.refLabel != null)
            Text(
              [
                if (row.subtitle.isNotEmpty) row.subtitle,
                ?row.refLabel,
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: Nova.tertiary),
            ),
          if (detail != null)
            NovaEnter(
              animate: true,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  detail,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: Nova.tertiary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The per-step "view that screen" toggle. It sits beside the row's own
/// button semantics, not inside them, so a screen reader reaches it, and it is
/// at least [_tapTargetHeight] tall.
class _FrameButton extends StatelessWidget {
  const _FrameButton({
    super.key,
    required this.label,
    required this.expanded,
    required this.onTap,
  });
  final String label;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    expanded: expanded,
    label: label,
    excludeSemantics: true,
    onTap: onTap,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: _tapTargetHeight,
          minWidth: _tapTargetHeight,
        ),
        child: Align(
          alignment: Alignment.centerLeft,
          widthFactor: 1,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: Nova.accent,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ),
    ),
  );
}

class _FramePreview extends StatelessWidget {
  const _FramePreview({required this.bytes, required this.language});
  final Future<Uint8List?> bytes;
  final String language;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: FutureBuilder<Uint8List?>(
      future: bytes,
      builder: (context, snapshot) {
        final data = snapshot.data;
        // Loading becomes the picture by crossfade; the timeline's size
        // follows the height.
        return NovaSwitcher(
          style: NovaSwitch.fade,
          alignment: Alignment.topLeft,
          child: snapshot.connectionState != ConnectionState.done
              ? NovaSpinner(
                  key: const ValueKey('frame.loading'),
                  size: 24,
                  semanticLabel: language == 'zh' ? '正在载入画面' : 'Loading',
                )
              : data == null || data.isEmpty
              ? Text(
                  language == 'zh' ? '画面已不可用' : 'Screen no longer available',
                  key: const ValueKey('frame.gone'),
                  style: TextStyle(fontSize: 12, color: Nova.tertiary),
                )
              : ConstrainedBox(
                  key: const ValueKey('frame.image'),
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.memory(
                      data,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    ),
                  ),
                ),
        );
      },
    ),
  );
}

const _railLeading = 14.0;

class _RailRow extends StatelessWidget {
  const _RailRow({
    required this.first,
    required this.last,
    required this.state,
    required this.child,
    required this.semanticsLabel,
    this.onTap,
    this.extra,
  });
  final bool first, last;
  final ToolStepState state;
  final Widget child;
  final String semanticsLabel;
  final VoidCallback? onTap;

  /// Interactive content below [child] that must stay reachable on its own;
  /// [child] alone is folded into the row's single button semantics.
  final Widget? extra;

  Widget _button(Widget child) => Semantics(
    button: true,
    label: semanticsLabel,
    excludeSemantics: true,
    onTap: onTap,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    Widget content = Align(alignment: Alignment.centerLeft, child: child);
    // With [extra] below, only the content is the row's button, and it keeps
    // the full tap height.
    if (onTap != null && extra != null) {
      content = _button(
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _tapTargetHeight),
          child: content,
        ),
      );
    }
    Widget row = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: onTap == null ? 28 : _tapTargetHeight,
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: _railLeading,
              // A step finishing eases its dot to the new colour and lets its
              // halo go, rather than snapping.
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: StepRailPainter.haloOf(state)),
                duration: NovaMotion.of(context).reduced
                    ? Duration.zero
                    : NovaMotion.quick,
                curve: NovaMotion.standard,
                builder: (context, halo, _) => TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: StepRailPainter.dotColor(state)),
                  duration: NovaMotion.of(context).reduced
                      ? Duration.zero
                      : NovaMotion.quick,
                  curve: NovaMotion.standard,
                  builder: (context, color, _) => CustomPaint(
                    painter: StepRailPainter(
                      state: state,
                      first: first,
                      last: last,
                      color: color,
                      halo: halo,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [content, ?extra],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    // Without [extra] the whole 44 dp row, rail included, is the button.
    if (onTap != null && extra == null) row = _button(row);
    return row;
  }
}

/// Paints one row's slice of the rail (1.5dp line) and its dot: 8dp solid,
/// with a 7dp-radius halo for the live states.
class StepRailPainter extends CustomPainter {
  const StepRailPainter({
    required this.state,
    required this.first,
    required this.last,
    this.color,
    this.halo,
  });
  final ToolStepState state;
  final bool first, last;

  /// The dot's colour and halo (0 none, 1 full) while easing between states;
  /// at rest they are [dotColor] and [haloOf] of [state].
  final Color? color;
  final double? halo;

  static double haloOf(ToolStepState state) =>
      state == ToolStepState.run || state == ToolStepState.wait ? 1 : 0;

  static Color dotColor(ToolStepState state) => switch (state) {
    ToolStepState.run => Nova.accent,
    ToolStepState.wait => Nova.amber,
    ToolStepState.ok => Nova.secondary,
    ToolStepState.dim => Nova.tertiary.withValues(alpha: .5),
  };

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final line = Paint()
      ..color = Nova.separator
      ..strokeWidth = 1.5;
    if (!first) canvas.drawLine(Offset(center.dx, 0), center, line);
    if (!last) canvas.drawLine(center, Offset(center.dx, size.height), line);
    final color = this.color ?? dotColor(state);
    final halo = this.halo ?? haloOf(state);
    if (halo > 0) {
      // Cover the line first so the translucent halo stays clean.
      canvas.drawCircle(
        center,
        7,
        Paint()..color = Nova.page.withValues(alpha: halo),
      );
      canvas.drawCircle(
        center,
        7,
        Paint()..color = color.withValues(alpha: .18 * halo),
      );
    }
    canvas.drawCircle(center, 4, Paint()..color = color);
  }

  @override
  bool shouldRepaint(StepRailPainter old) =>
      old.state != state ||
      old.first != first ||
      old.last != last ||
      old.color != color ||
      old.halo != halo;
}
