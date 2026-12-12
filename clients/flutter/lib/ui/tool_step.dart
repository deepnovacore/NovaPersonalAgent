import 'dart:typed_data';
import '../persona/persona.dart' show named;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'theme.dart';
import 'tool_timeline.dart';
import 'reason_copy.dart';
import 'motion.dart';

/// Tool payloads stay in storage; the conversation shows only safe metadata.
///
/// The optional fields feed the trajectory timeline (`tool_timeline.dart`).
/// They carry display-safe text only (file name, host, app name; never raw
/// payloads). Phone steps map in directly: `step` -> [stepIndex], `tool` ->
/// [name], `label` -> [narration], `ref` -> [refLabel], and the status of the
/// step event -> [status] using this class's vocabulary ('completed', 'failed',
/// ...). A step screenshot arrives lazily through [frame].
class ToolStep extends StatelessWidget {
  const ToolStep({
    super.key,
    required this.name,
    required this.status,
    this.completedReadPath,
    this.language = 'zh',
    this.target,
    this.targetKey,
    this.narration,
    this.reasoning,
    this.stepIndex,
    this.refLabel,
    this.frame,
    this.data,
    this.note,
  });
  final String name, status, language;

  /// A short word on how the step ended beyond its status: a warning on a
  /// completed step ("部分目录无权限"), or the cause of a failed one ("出错").
  /// Shown in place of the generic state words.
  final String? note;

  /// Completed, but with a warning the reader should see.
  bool get warned => completed && note != null;
  final String? completedReadPath;

  /// The tool message's result data, used only for its human explanation.
  final Map? data;
  String get explanation => toolResultCopy(data, language: language);

  /// Where the tool acted (file name, host, app name). Equal consecutive
  /// targets of observe-like tools merge into one timeline row.
  final String? target;

  /// Undisplayed raw identity of [target] (full path, host); merging compares
  /// it so equal names in different places stay separate rows.
  final String? targetKey;

  /// What equal consecutive observe steps are compared by.
  String? get mergeKey => targetKey ?? target;

  /// The model's own one-line description of this step; wins over the tool
  /// label as the row title.
  final String? narration;

  /// Longer model text behind [narration]; shown when the row is tapped.
  final String? reasoning;

  /// The agent's own step number (phone loops); defaults to list position.
  final int? stepIndex;

  /// Element reference the step acted on, e.g. `@e12`.
  final String? refLabel;

  /// Loads the screen as it was at this step (JPEG/PNG bytes), or null.
  final Future<Uint8List?> Function()? frame;

  /// Whether the step carries nothing the timeline would add to the legacy
  /// single-line rendering.
  bool get isPlain =>
      narration == null &&
      reasoning == null &&
      stepIndex == null &&
      refLabel == null &&
      frame == null;

  ToolStep withNarration({String? narration, String? reasoning}) => ToolStep(
    key: key,
    name: name,
    status: status,
    completedReadPath: completedReadPath,
    language: language,
    target: target,
    targetKey: targetKey,
    narration: narration ?? this.narration,
    reasoning: reasoning ?? this.reasoning,
    stepIndex: stepIndex,
    refLabel: refLabel,
    frame: frame,
    data: data,
    note: note,
  );
  bool get completed => status == 'completed';

  /// The earlier phone task this step was refused for, until the user checks it.
  String? get priorTaskId {
    final d = data;
    if (d == null || d['reason'] != 'prior_task_unverified') return null;
    final id = (d['prior_task'] as Map?)?['task_id'];
    return id is String && id.isNotEmpty ? id : null;
  }

  String get label => toolLabel(name, language: language);

  String get state {
    String t(String zh, String en) => language == 'zh' ? zh : en;
    final note = this.note;
    if (note != null) return completed ? t('已完成 · $note', 'Done · $note') : note;
    if (knownStepsStopped(data) &&
        ['outcome_unknown', 'failed', 'error'].contains(status)) {
      return t('中途停止', 'Stopped partway through');
    }
    return switch (status) {
      'completed' => t('已完成', 'Completed'),
      'running' || 'executing' || 'prepared' => t('进行中', 'In progress'),
      'awaiting_approval' => t('等你允许', 'Waiting for your approval'),
      'cancelled' => t('已取消', 'Cancelled'),
      'timed_out' => t('已超时', 'Timed out'),
      'blocked' ||
      'blocked_by_unresolved_prior_action' ||
      'prior_task_unverified' => t(
        '已跳过：先核对上一步',
        'Skipped: check the previous step first',
      ),
      'cancelled_before_execution' => t('未执行', 'Not executed'),
      'device_busy' => t('手机正忙，未执行', 'Phone busy; not executed'),
      'denied' => t('你未允许，未执行', 'Not executed because you did not allow it'),
      'rejected' => named(t('NearSide 未执行', 'NearSide did not execute this')),
      'outcome_unknown' => t('无法确认结果', 'Unable to confirm the result'),
      'unrecorded' => t('结果未保存', 'Result not saved'),
      'failed' || 'error' => t('未完成', 'Failed'),
      _ => t('未完成', 'Incomplete'),
    };
  }

  @override
  Widget build(BuildContext context) => ToolStepGroup(steps: [this]);
}

/// One run's tool steps. A lone plain step keeps the compact legacy line
/// (`label · target · state`);
/// anything longer renders as a [ToolTimeline]: while [running] the last
/// [toolTimelineVisibleSteps] rows, once finished one expandable summary line
/// in the established "查看了 N 个文件 · N 次工具调用" wording.
class ToolStepGroup extends StatelessWidget {
  const ToolStepGroup({
    super.key,
    required this.steps,
    this.running = false,
    this.canConfirmChecked,
    this.onConfirmChecked,
    this.onCard = false,
    this.fromLive,
  });
  final List<ToolStep> steps;
  final bool running;

  /// Done now, but seen running a moment ago: see [ToolTimeline.fromLive].
  final bool Function()? fromLive;

  /// On top of a reply card the group sits tight against what follows;
  /// alone on the ground it keeps the process gap below it.
  final bool onCard;

  /// Whether a refused phone task still waits for the user's check, and the
  /// callback that confirms exactly that task.
  final bool Function(String taskId)? canConfirmChecked;
  final void Function(String taskId)? onConfirmChecked;

  @override
  Widget build(BuildContext context) {
    final body = _body(context);
    final confirm = onConfirmChecked;
    if (confirm == null || steps.isEmpty) return body;
    final ids = {
      for (final s in steps)
        if (s.priorTaskId != null &&
            (canConfirmChecked?.call(s.priorTaskId!) ?? true))
          s.priorTaskId!,
    };
    if (ids.isEmpty) return body;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        body,
        for (final id in ids)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: OutlinedButton(
              onPressed: () => confirm(id),
              child: Text(
                steps.first.language == 'zh'
                    ? '我核对过了，可以重新做'
                    : 'I checked it; it can run again',
              ),
            ),
          ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    if (steps.isEmpty) return const SizedBox.shrink();
    if (steps.length > 1 || !steps.first.isPlain) {
      return Padding(
        padding: EdgeInsets.only(bottom: onCard ? 0 : 8),
        child: ToolTimeline(
          steps: steps,
          running: running,
          fromLive: fromLive,
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(bottom: onCard ? 0 : 8),
      child: ToolStepChip(step: steps.first),
    );
  }
}

/// What a tool does, in words; never its raw name. Accepts the wire name
/// (`device_run_task`), the registry name (`device.run_task`) or a desktop
/// provider's wire name (`memory__recall`, as a delegated task's steps carry
/// it).
String toolLabel(String raw, {String language = 'zh'}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final name = raw.replaceAll('.', '_').replaceAll(RegExp('_{2,}'), '_');
  if (name.startsWith('mcp_')) return t('使用外部服务', 'Use an online service');
  return switch (name) {
    'memory_remember' => t('保存记忆', 'Save memory'),
    'memory_recall' => t('召回记忆', 'Recall memory'),
    'memory_forget' => t('忘记记忆', 'Forget memory'),
    'memory_lookup' => t('查看记忆', 'Look up memory'),
    'memory_evidence' => t('读取原文', 'Read the source'),
    'search_search' => t('搜索网络', 'Search the web'),
    'source_process' => t('处理资料', 'Process sources'),
    'app_context' => t('读取应用上下文', 'Read app context'),
    'profile_read' => t('读取个人资料', 'Read profile'),
    'messages_read' => t('读取飞书等消息', 'Read connected messages'),
    'file_read' => t('读取文件', 'Read file'),
    'file_write' => t('写入文件', 'Write file'),
    'file_edit' => t('修改文件', 'Edit file'),
    'shell_execute' => t('执行命令', 'Run command'),
    'shell_jobs' => t('管理本地服务', 'Manage local server'),
    'web_fetch' => t('读取网页', 'Read webpage'),
    'browser' || 'browser_open' => t('检查网页', 'Check webpage'),
    'browser_navigate' => t('打开网页', 'Open webpage'),
    'browser_observe' => t('查看网页', 'Look at page'),
    'browser_read' => t('阅读网页', 'Read page'),
    'browser_tap' => t('点击网页', 'Tap on page'),
    'browser_type' => t('在网页输入', 'Type on page'),
    'browser_scroll' => t('滚动网页', 'Scroll page'),
    'browser_back' => t('返回上一页', 'Go back'),
    'browser_hand_to_user' => t('需要你操作网页', 'Action needed on the page'),
    'web_search' => t('搜索网页', 'Search the web'),
    'computer_screenshot' => t('查看屏幕', 'View screen'),
    'computer_click' => t('点击屏幕', 'Tap screen'),
    'computer_type' => t('输入文字', 'Type text'),
    'computer_scroll' => t('滚动屏幕', 'Scroll screen'),
    'computer_key' => t('按键', 'Press keys'),
    // Phone-control steps (`nova/phone/events`).
    'observe' => t('查看屏幕', 'View screen'),
    'tap' => t('点击', 'Tap'),
    'type' => t('输入文字', 'Type text'),
    'scroll' => t('滚动', 'Scroll'),
    'swipe' => t('滑动', 'Swipe'),
    'open_app' => t('打开 App', 'Open app'),
    'back' => t('返回', 'Go back'),
    'submit' => t('提交', 'Submit'),
    'hand_to_user' => t('请你接手', 'Hand over to you'),
    'device_run_task' => t('操作手机', 'Use your phone'),
    'device_list_apps' => t('查看已装 App', 'List apps'),
    'phone_call' => t('打电话', 'Make a call'),
    'phone_find_number' => t('查电话号码', 'Look up a number'),
    'calendar_list' => t('读取日历', 'Read calendar'),
    'calendar_save' => t('写入日历', 'Save to calendar'),
    'reminders_list' => t('读取提醒事项', 'Read reminders'),
    'reminders_save' => t('写入提醒事项', 'Save to Reminders'),
    'weather_now' => t('看天气', 'Check the weather'),
    'schedule_list' => t('查看定时任务', 'Read scheduled tasks'),
    'schedule_create' => t('新建定时任务', 'Add a scheduled task'),
    'schedule_set_enabled' => t('暂停或恢复定时任务', 'Pause or resume a task'),
    'schedule_delete' => t('删除定时任务', 'Delete a scheduled task'),
    'life_create' => t('新建事项', 'Add an item'),
    'life_update' => t('修改事项', 'Update an item'),
    'life_get' || 'life_list' => t('查看事项', 'Read items'),
    'source_read' => t('读取资料', 'Read sources'),
    'profile_publish' => t('更新个人资料', 'Update profile'),
    'workspace_shell' => t('执行命令', 'Run command'),
    'github_search' => t('搜索 GitHub', 'Search GitHub'),
    'github_read' => t('读取 GitHub', 'Read GitHub'),
    'github_create_issue' => t('创建 GitHub issue', 'Create GitHub issue'),
    'github_comment' => t('评论 GitHub', 'Comment on GitHub'),
    'notion_search' => t('搜索 Notion', 'Search Notion'),
    'notion_fetch' => t('读取 Notion 页面', 'Read Notion page'),
    'notion_append' => t('追加到 Notion', 'Add to Notion'),
    'notion_create_page' => t('新建 Notion 页面', 'Create Notion page'),
    _ => t('使用工具', 'Use tool'),
  };
}

/// A lone plain step as one quiet pill (`label · target · state`), the same
/// shape as a folded run; its explanation, when it has one, opens under it.
class ToolStepChip extends StatefulWidget {
  const ToolStepChip({super.key, required this.step});
  final ToolStep step;

  @override
  State<ToolStepChip> createState() => _ToolStepChipState();
}

class _ToolStepChipState extends State<ToolStepChip> {
  // A step that did not finish says why up front.
  late bool open = !widget.step.completed;

  @override
  Widget build(BuildContext context) {
    final step = widget.step;
    final more = step.explanation.isNotEmpty;
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: novaProcessChip(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          NovaSwitcher.icon(
            child: Icon(
              step.completed ? LucideIcons.circleCheck : LucideIcons.info,
              key: ValueKey(step.completed),
              size: 14,
              color: Nova.tertiary,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              [step.label, ?step.target, step.state].join(' · '),
              style: novaProcessText(),
            ),
          ),
          if (more) ...[
            const SizedBox(width: 4),
            AnimatedRotation(
              // The one arrow turns rather than swapping for another.
              turns: open ? .5 : 0,
              duration: NovaMotion.of(context).reduced
                  ? Duration.zero
                  : NovaMotion.quick,
              curve: NovaMotion.standard,
              child: Icon(
                LucideIcons.chevronDown,
                size: 12,
                color: Nova.tertiary,
              ),
            ),
          ],
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        more
            ? Semantics(
                button: true,
                expanded: open,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => open = !open),
                  child: novaChipTarget(pill),
                ),
              )
            : novaChipTarget(pill),
        if (more && open)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 8, 4),
            child: Text(
              step.explanation,
              style: novaProcessText(color: Nova.tertiary),
            ),
          ),
      ],
    );
  }
}
