import 'dart:async';
import '../ui/motion.dart';
import 'package:flutter/cupertino.dart'
    show CupertinoDatePickerMode, CupertinoSlidingSegmentedControl;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'home_header.dart' show novaPageBar, novaPageBody;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../agent_core/schedule_tools.dart' show scheduleDefaultAcceptance;
import '../agent_core/schedule_tools.dart' as tools show scheduleWhen;
import '../agent_core/scheduled_agent_runner.dart';
import '../permissions/system_permissions.dart';
import '../sync/schedule_view.dart';
import 'components.dart';
import 'approval_card.dart';
import 'connector_approval.dart';
import 'schedule_detail_page.dart';
import 'goal_card.dart';
import 'nova_notice.dart';
import 'date_wheel.dart';
import 'theme.dart';
import 'reason_copy.dart';

/// A ready-made schedule offered under 「推荐任务」: the card's [name] and
/// [line], and what one tap on its plus creates once confirmed.
typedef SchedulePreset = ({
  IconData icon,
  String name,
  String line,
  String goal,
  String kind,
  String time,
  List<int> weekdays,
  bool life,
  // Connected messages (Feishu and the like), read where they are synced.
  bool messages,
  bool web,
});

List<SchedulePreset> schedulePresets(String language) => language == 'zh'
    ? const [
        (
          icon: LucideIcons.sun,
          name: '晨间简报',
          line: '每天 8:00 汇报当日日程、天气与出行提醒',
          goal: '跟我说今天的日程、天气和要带的东西',
          kind: 'daily',
          time: '08:00',
          weekdays: <int>[],
          life: true,
          web: true,
          messages: false,
        ),
        (
          icon: LucideIcons.languages,
          name: '英语陪练',
          line: '每天 7:30 英语练习：3 个地道表达与一道练习题',
          goal: '当我的英语老师：教 3 个地道表达，再考我一句',
          kind: 'daily',
          time: '07:30',
          weekdays: <int>[],
          life: false,
          web: false,
          messages: false,
        ),
        (
          icon: LucideIcons.brain,
          name: '逆向复盘',
          line: '每天 22:00 用逆向思维复盘当日一项决定',
          goal: '用芒格的逆向思考帮我复盘今天的一个决定',
          kind: 'daily',
          time: '22:00',
          weekdays: <int>[],
          life: true,
          web: false,
          messages: false,
        ),
        (
          icon: LucideIcons.notebookPen,
          name: '飞书周报',
          line: '每周五 18:00 汇总本周飞书消息并生成周报',
          goal: '只读这周的飞书消息，帮我写一份周报：这周做了什么、各项进展、还要跟进的事。每条写明出自哪个会话；读不全时说明缺了哪部分。',
          kind: 'weekly',
          time: '18:00',
          weekdays: <int>[5],
          life: true,
          web: false,
          messages: true,
        ),
        (
          icon: LucideIcons.trendingUp,
          name: '港股盯盘',
          line: '每天 10:30 汇总港股互联网板块行情',
          goal: '查看港股互联网板块的最新行情并汇总',
          kind: 'daily',
          time: '10:30',
          weekdays: <int>[],
          life: false,
          web: true,
          messages: false,
        ),
        (
          icon: LucideIcons.newspaper,
          name: 'AI 新闻',
          line: '每天 21:00 精选三条 AI 新闻并附理由',
          goal: '挑三条值得读的 AI 新闻并说说为什么',
          kind: 'daily',
          time: '21:00',
          weekdays: <int>[],
          life: false,
          web: true,
          messages: false,
        ),
      ]
    : const [
        (
          icon: LucideIcons.sun,
          name: 'Morning brief',
          line: 'Daily at 8:00: today’s schedule, weather and what to bring',
          goal: 'Tell me today’s plans, the weather and what to bring',
          kind: 'daily',
          time: '08:00',
          weekdays: <int>[],
          life: true,
          web: true,
          messages: false,
        ),
        (
          icon: LucideIcons.languages,
          name: 'English practice',
          line:
              'Daily at 7:30: 3 natural English phrases and one practice question',
          goal:
              'Be my English teacher: teach me 3 natural phrases, then quiz me',
          kind: 'daily',
          time: '07:30',
          weekdays: <int>[],
          life: false,
          web: false,
          messages: false,
        ),
        (
          icon: LucideIcons.brain,
          name: 'Inversion review',
          line: 'Daily at 22:00: review one decision of the day by inversion',
          goal: 'Use Munger’s inversion to review one decision I made today',
          kind: 'daily',
          time: '22:00',
          weekdays: <int>[],
          life: true,
          web: false,
          messages: false,
        ),
        (
          icon: LucideIcons.notebookPen,
          name: 'Feishu weekly report',
          line:
              'Fridays at 18:00: summarize the week’s Feishu messages into a weekly report',
          goal:
              'Read only this week\'s Feishu messages and draft my weekly report: what I did, progress on each item, and what still needs follow-up. Say which chat each point comes from; if the read is incomplete, say what is missing.',
          kind: 'weekly',
          time: '18:00',
          weekdays: <int>[5],
          life: true,
          web: false,
          messages: true,
        ),
        (
          icon: LucideIcons.trendingUp,
          name: 'HK stock watch',
          line: 'Daily at 10:30: a summary of the Hong Kong internet sector',
          goal:
              'Check and summarize the latest Hong Kong internet sector prices',
          kind: 'daily',
          time: '10:30',
          weekdays: <int>[],
          life: false,
          web: true,
          messages: false,
        ),
        (
          icon: LucideIcons.newspaper,
          name: 'AI news',
          line: 'Daily at 21:00: three AI stories worth reading, with reasons',
          goal: 'Pick three AI stories worth reading and say why',
          kind: 'daily',
          time: '21:00',
          weekdays: <int>[],
          life: false,
          web: true,
          messages: false,
        ),
      ];

/// The repository input for [preset] at [time] in [timezone]; [provider]
/// is the cloud model it is authorized with.
Map<String, dynamic> schedulePresetInput(
  SchedulePreset preset, {
  required String time,
  required String timezone,
  required String provider,
}) => {
  'title': preset.name,
  'goal': preset.goal,
  'acceptance': scheduleDefaultAcceptance,
  'context': {
    'life': preset.life,
    'web': preset.web,
    'workspace': false,
    if (preset.messages) 'messages': true,
  },
  'permission': 'read_only',
  'provider': provider,
  'rule': {
    'kind': preset.kind,
    'timezone': timezone,
    'time': time,
    if (preset.kind == 'weekly') 'weekdays': preset.weekdays,
  },
};

/// An iOS wheel in a bottom sheet; the value changes only on 完成.
Future<DateTime?> showScheduleWheel(
  BuildContext context,
  CupertinoDatePickerMode mode,
  DateTime initial,
  String language,
) => showNovaDateWheel(
  context,
  mode: mode,
  initial: initial,
  language: language,
  minimum: mode == CupertinoDatePickerMode.date
      ? DateUtils.dateOnly(DateTime.now())
      : null,
  doneKey: const ValueKey('schedule.wheel.done'),
);

/// Standalone phone-schedule screen. Set [embedded] when the Tasks tab renders
/// it in place: the host supplies the title and page chrome, so this page keeps
/// only its list.
///
/// A schedule is made from one of [schedulePresets] (a sheet to confirm),
/// by saying so in chat, or by hand behind "手动添加".
class LocalSchedulesPage extends StatefulWidget {
  const LocalSchedulesPage({
    super.key,
    required this.runner,
    this.embedded = false,
    this.language = 'zh',
    this.conversationOf,
    this.onOpenConversation,
    this.space,
    this.spaceChanges,
    this.permissions,
    this.runElsewhere,
    this.openRequest,
    this.deviceFilter,
  });
  final ScheduledAgentRunner runner;

  /// The Tasks tab's device filter: null for all, `''` for this device, else
  /// a device id. A schedule counts for the device that runs it.
  final String? Function()? deviceFilter;

  /// A schedule to open in its own page, set from outside (a tap on a
  /// result in the main conversation); the page clears it once opened.
  final ValueNotifier<String?>? openRequest;

  /// Asks another device of the Space to run a schedule now; null outside
  /// a Space (see [ScheduleDetailPage.runElsewhere]).
  final Future<void> Function(String device, String scheduleId)? runElsewhere;

  /// Who else is in the Space, for who ran what (board B ④); none: alone.
  final ScheduleSpaceView Function()? space;
  final Listenable? spaceChanges;

  /// For the "turn on notifications" banner.
  final PermissionCoordinator? permissions;
  final bool embedded;
  final String language;

  /// The stored conversation a schedule was set up in, by id; null when it
  /// is gone. With [onOpenConversation], the detail page links back to it.
  final Map<String, dynamic>? Function(String id)? conversationOf;
  final ValueChanged<String>? onOpenConversation;
  @override
  State<LocalSchedulesPage> createState() => _LocalSchedulesPageState();
}

class _LocalSchedulesPageState extends State<LocalSchedulesPage> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    widget.openRequest?.addListener(_openRequested);
    _openRequested();
  }

  @override
  void didUpdateWidget(LocalSchedulesPage old) {
    super.didUpdateWidget(old);
    if (old.openRequest != widget.openRequest) {
      old.openRequest?.removeListener(_openRequested);
      widget.openRequest?.addListener(_openRequested);
      _openRequested();
    }
  }

  @override
  void dispose() {
    widget.openRequest?.removeListener(_openRequested);
    super.dispose();
  }

  /// Opens the schedule asked for after this frame; one deleted meanwhile
  /// leaves the list showing.
  void _openRequested() {
    final request = widget.openRequest, id = request?.value;
    if (request == null || id == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || request.value != id) return;
      request.value = null;
      final item = widget.runner.repository.items
          .where((i) => i['id'] == id)
          .firstOrNull;
      if (item != null) unawaited(_open(Map<String, dynamic>.from(item)));
    });
    // Set between frames (a notifier, not a build): ask for one.
    WidgetsBinding.instance.scheduleFrame();
  }

  String? error;
  bool busy = false;
  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) setState(() => error = null);
    } catch (e) {
      if (mounted) {
        final later = t('请稍后再试', 'Please try again later');
        final reason = e is PlatformException
            ? humanReason(
                e.message ?? e.code,
                language: widget.language,
                fallback: later,
              )
            : e is StateError
            ? humanReason(e.message, language: widget.language, fallback: later)
            : later;
        setState(() => error = t('操作未完成：$reason', 'That didn’t work: $reason'));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// Creates a rule, or edits [existing] in place.
  Future<void> _edit([Map<String, dynamic>? existing]) async {
    final zone = existing == null
        ? await widget.runner.repository.clock.localTimezone()
        : existing['rule']['timezone'] as String;
    // The on-device model is foreground chat only; a schedule runs
    // unattended. Known before the form opens, so nothing typed is lost.
    final model = await widget.runner.resolveModel();
    if (model == null || model.isLocal) throw StateError('model_required');
    if (!mounted) return;
    await Navigator.of(context).push<bool>(
      novaRoute(
        fullscreenDialog: true,
        (context) => _ScheduleForm(
          existing: existing,
          zone: zone,
          language: widget.language,
          // The form stays open until the write lands.
          save: (input) async {
            final model = await widget.runner.resolveModel();
            if (model == null || model.isLocal) {
              throw StateError('model_required');
            }
            // Saving is the authorization, so it binds the model in use now.
            input['provider'] = '${model.endpoint}|${model.model}';
            if (existing == null) {
              final created = await widget.runner.repository.create(input);
              if (context.mounted) _announceCreated(context, created);
              return;
            }
            await widget.runner.repository.update(
              existing['id'],
              existing['revision'],
              input,
            );
          },
        ),
      ),
    );
  }

  ScheduleSpaceView get _space =>
      widget.space?.call() ?? ScheduleSpaceView.alone;

  bool get notificationsOff =>
      switch (widget.permissions?.status(SystemPermission.notifications)) {
        PermissionStatus.notDetermined || PermissionStatus.denied => true,
        _ => false,
      };

  Future<void> _enableNotifications() async {
    final permissions = widget.permissions;
    if (permissions == null) return;
    if (permissions.status(SystemPermission.notifications) ==
        PermissionStatus.notDetermined) {
      await permissions.request(SystemPermission.notifications);
    } else {
      await openAppSystemSettings();
    }
  }

  /// A red line only when the latest run went wrong.
  Widget? _itemProblem(
    Map<String, dynamic> item,
    List<Map<String, dynamic>> runs,
    ScheduleSpaceView space,
    DateTime now,
  ) {
    final problem = scheduleProblem(item, runs, space);
    if (problem == null) return null;
    return Text(
      scheduleProblemText(item, problem, space, now, widget.language),
      key: ValueKey('schedule.problem:${item['id']}'),
      style: TextStyle(color: Nova.red),
    );
  }

  /// Confirms [preset] in a sheet; once created, opens it.
  Future<void> _addPreset(SchedulePreset preset) async {
    final model = await widget.runner.resolveModel();
    if (!mounted) return;
    final created = await showNovaSheet<Map<String, dynamic>>(
      context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Nova.sheet,
      builder: (_) => _PresetSheet(
        preset: preset,
        language: widget.language,
        shared: _space.shared,
        // New tasks are automatic: the owner runs them, this phone without one.
        remindsHere: (_space.owner ?? _space.self) == _space.self,
        cloud: model != null && !model.isLocal,
        save: (time) async {
          final model = await widget.runner.resolveModel();
          if (model == null || model.isLocal) {
            throw StateError('model_required');
          }
          final repository = widget.runner.repository;
          return repository.create(
            schedulePresetInput(
              preset,
              time: time,
              timezone: await repository.clock.localTimezone(),
              provider: '${model.endpoint}|${model.model}',
            ),
          );
        },
      ),
    );
    if (created != null && mounted) {
      _announceCreated(context, created);
      await _open(created);
    }
  }

  /// A new schedule is confirmed in place, with when it first runs.
  void _announceCreated(BuildContext context, Map<String, dynamic> item) {
    final at = DateTime.tryParse(
      '${(item['next_slot'] as Map?)?['scheduled_at']}',
    );
    final when = at == null
        ? null
        : scheduleWhen(at, DateTime.now(), widget.language);
    NovaFloatingNotice.show(
      context,
      title: t('定时任务已创建', 'Scheduled task created'),
      detail: when == null
          ? null
          // A phone runs it only once the user opens the reminder.
          : scheduleRunsOn(item, _space) == ''
          ? t(
              '$when 到点会提醒你执行',
              'First run $when. You get a reminder to run it.',
            )
          : t('$when 将按计划自动执行', 'First run $when'),
      tone: NovaNoticeTone.success,
    );
  }

  Future<void> _confirmDelete(Map<String, dynamic> item) async {
    unawaited(HapticFeedback.selectionClick());
    await confirmScheduleDelete(
      context,
      runner: widget.runner,
      item: item,
      language: widget.language,
    );
  }

  Future<void> _open(Map<String, dynamic> item) =>
      Navigator.of(context).push<void>(
        novaRoute(
          (_) => ScheduleDetailPage(
            runner: widget.runner,
            id: item['id'],
            space: () => _space,
            changes: widget.spaceChanges,
            permissionLabel: (key) =>
                _permission(_permissionLabels, key, widget.language),
            onEdit: _edit,
            conversationOf: widget.conversationOf,
            onOpenConversation: widget.onOpenConversation,
            runElsewhere: widget.runElsewhere,
            language: widget.language,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.runner,
      ?widget.spaceChanges,
      ?widget.permissions,
      scheduleDeletes,
    ]),
    builder: (context, _) {
      final items = [
        for (final item in widget.runner.repository.items)
          if (!scheduleDeletes.isHidden(
            scheduleDeleteKey(widget.runner, item['id'] as String),
          ))
            item,
      ];
      final runs = widget.runner.repository.runs;
      final space = _space, now = DateTime.now();
      final approval = widget.runner.pendingApproval;
      // Starter cards, a plus each; one already set up is not offered again.
      final titles = {for (final item in items) item['title']};
      final filter = widget.deviceFilter?.call();
      final shown = filter == null
          ? items
          : [
              for (final item in items)
                if (scheduleRunsOn(item, space) == filter) item,
            ];
      final presets = [
        for (final preset in schedulePresets(widget.language))
          if (!titles.contains(preset.name)) preset,
      ];
      final examples = presets.isEmpty
          ? null
          : Column(
              key: const ValueKey('schedule.examples'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (items.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
                    child: Text(
                      t('推荐任务', 'Suggested tasks'),
                      style: TextStyle(
                        color: Nova.tertiary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                for (final preset in presets)
                  GoalCard(
                    key: ValueKey('schedule.example:${preset.name}'),
                    icon: preset.icon,
                    title: preset.name,
                    line: preset.line,
                    trailing: const GoalCardPlus(),
                    onTap: busy ? null : () => _addPreset(preset),
                  ),
              ],
            );
      final list = ListView(
        padding: EdgeInsets.only(
          top: 8 + MediaQuery.paddingOf(context).top,
          bottom: 32,
        ),
        children: [
          if (items.isEmpty) ?examples,
          if (approval != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: ApprovalCard(
                key: ObjectKey(approval),
                ask: approvalAskFor(
                  approval.tool,
                  approval.arguments,
                  widget.language,
                  described: connectorApproval(
                    approval.tool,
                    approval.arguments,
                    widget.language,
                    priorUnknown: approval.priorUnknown,
                  ),
                ),
                language: widget.language,
                onAllow: () => widget.runner.approve(true),
                onDeny: () => widget.runner.approve(false),
              ),
            ),
          if (items.isEmpty && examples == null)
            EmptyNote(
              t('暂无定时任务。', 'No scheduled tasks.'),
              icon: LucideIcons.clock,
            )
          else if (items.isNotEmpty) ...[
            // Board B ④: only while notifications are off.
            if (notificationsOff)
              NovaSection(
                key: const ValueKey('schedule.notifications'),
                surface: Nova.sheetCell,
                children: [
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: t(
                      '开启通知后，可在计划时间收到提醒',
                      'Turn on notifications to get reminders at the scheduled time',
                    ),
                    trailing: TextButton(
                      onPressed: _enableNotifications,
                      child: Text(t('打开', 'Turn on')),
                    ),
                  ),
                ],
              ),
            if (shown.isEmpty)
              EmptyNote(
                t('这台设备上没有定时任务。', 'No scheduled tasks on this device.'),
                icon: LucideIcons.clock,
              ),
            for (final item in shown)
              Dismissible(
                key: ValueKey('schedule.swipe:${item['id']}'),
                direction: DismissDirection.endToStart,
                // Asks first; the list hides the item once the delete is
                // pending, so the card itself never slides away.
                confirmDismiss: (_) async {
                  await _confirmDelete(item);
                  return false;
                },
                background: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Nova.red,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 24),
                        child: Text(
                          t('删除', 'Delete'),
                          style: TextStyle(
                            color: Nova.onAccent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                child: Semantics(
                  customSemanticsActions: {
                    CustomSemanticsAction(label: t('删除', 'Delete')): () =>
                        unawaited(_confirmDelete(item)),
                  },
                  child: GoalCard(
                    key: ValueKey('schedule.item:${item['id']}'),
                    icon: LucideIcons.clock,
                    title: '${item['title']}',
                    line: scheduleNext(item, now, widget.language),
                    below: _itemProblem(item, runs, space, now),
                    trailing: SizedBox.square(
                      dimension: 44,
                      child: Icon(
                        LucideIcons.chevronRight,
                        size: 20,
                        color: Nova.tertiary,
                      ),
                    ),
                    onTap: () => _open(item),
                    onLongPress: () => unawaited(_confirmDelete(item)),
                  ),
                ),
              ),
            // A phone runs a task only once the user opens it, in a Space too.
            if (shown.any((item) => _phoneMayRun(item, space)))
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  t(
                    '计划时间到达时发送提醒，点按即可执行。',
                    'A reminder is sent at the scheduled time. Tap it to run.',
                  ),
                  style: TextStyle(color: Nova.secondary, fontSize: 13),
                ),
              ),
          ],
          if (items.isNotEmpty) ?examples,
          Center(
            child: TextButton(
              key: const ValueKey('schedule.manual'),
              onPressed: busy ? null : () => _run(_edit),
              child: Text(
                t('手动添加', 'Add manually'),
                style: TextStyle(color: Nova.secondary, fontSize: 14),
              ),
            ),
          ),
          if (error != null) NovaNotice(error!),
          if (widget.runner.wakeError != null)
            NovaNotice(widget.runner.wakeError!, tone: NovaTone.warning),
          if (busy)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: LinearProgressIndicator(),
            ),
        ],
      );
      // The Tasks tab supplies the page chrome; keep the list.
      return widget.embedded
          ? list
          : NovaPage(title: t('定时任务', 'Scheduled tasks'), body: list);
    },
  );
}

/// Permission copy per level as (Chinese, English).
const _permissionLabels = {
  'read_only': ('只读', 'Read only'),
  'confirm': ('修改前确认', 'Confirm before changes'),
  'auto': ('自动执行', 'Run automatically'),
};
const _permissionHints = {
  'read_only': (
    '仅读取所选内容，不做任何修改',
    'Reads only the selected content; makes no changes',
  ),
  'confirm': (
    '修改、写入文件或运行命令前需确认',
    'Confirmation required before changes, file writes or commands',
  ),
  'auto': (
    '在所选范围内自动执行，不再确认',
    'Runs within the selected scope without confirmation',
  ),
};
const _permissionNotes = {
  'read_only': (
    '仅读取所选范围内的内容，不修改事项与文件，不运行命令。访问网页前需确认；App 在后台时将暂停，并通知返回前台继续。',
    'It can only read within what you picked: no changes to items or files, and no commands. It still asks before opening web pages; in the background it pauses and notifies you to come back.',
  ),
  'confirm': (
    '修改事项、写入文件、运行命令和访问网页前均需确认。App 在后台时将暂停本次任务，并通知返回前台继续。',
    'It asks before changing items, writing files, running commands or opening web pages. In the background it pauses the run and notifies you to come back.',
  ),
  'auto': (
    '在所选范围内自动修改事项、写入文件、运行命令和访问网页，前台与后台均不再确认（后台唤醒时无法修改本机事项）。请仅在信任此任务时选择。',
    'Within what you picked, it changes items, writes files, runs commands and opens web pages without asking, in the foreground or background (a background wake can’t change items on this phone). Choose this only for a task you trust.',
  ),
};

String _permission(
  Map<String, (String, String)> copy,
  String key,
  String language,
) {
  final (zh, en) = copy[key] ?? copy['read_only']!;
  return language == 'zh' ? zh : en;
}

const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
const _weekdaysEn = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String _two(int value) => value.toString().padLeft(2, '0');
String _day(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

/// A schedule set up by hand, as a page of groups: what to do, when, what
/// it may use and how far it may go. Returns the repository input.
class _ScheduleForm extends StatefulWidget {
  const _ScheduleForm({
    required this.existing,
    required this.zone,
    required this.language,
    required this.save,
  });
  final Map<String, dynamic>? existing;
  final String zone;
  final String language;
  final Future<void> Function(Map<String, dynamic> input) save;
  @override
  State<_ScheduleForm> createState() => _ScheduleFormState();
}

class _ScheduleFormState extends State<_ScheduleForm> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  bool _saving = false;
  String? _saveError;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.save(_input());
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      final later = t('请稍后再试', 'Please try again later');
      final reason = e is PlatformException
          ? humanReason(
              e.message ?? e.code,
              language: widget.language,
              fallback: later,
            )
          : e is StateError
          ? humanReason(e.message, language: widget.language, fallback: later)
          : later;
      setState(() => _saveError = t('保存失败：$reason', 'Save failed: $reason'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  late final Map<String, dynamic>? existing = widget.existing;
  late final Map? rule = existing?['rule'] as Map?;
  late final Map? scopes = existing?['context'] as Map?;
  late final title = TextEditingController(text: existing?['title'] as String?),
      goal = TextEditingController(text: existing?['goal'] as String?),
      zone = TextEditingController(text: widget.zone);
  late var kind = rule?['kind'] as String? ?? 'daily',
      time = rule?['time'] as String? ?? '09:00',
      date =
          rule?['date'] as String? ??
          _day(DateTime.now().add(const Duration(days: 1))),
      life = scopes?['life'] == true,
      web = scopes?['web'] == true,
          // Off unless chosen: a task that reads connected messages waits for
          // a device that holds them. An edit keeps what it had.
          messages =
          existing != null && scopes?['messages'] == true,
      workspace = scopes?['workspace'] == true,
      permission = existing?['permission'] as String? ?? 'read_only';
  late final weekdays = <int>{
    ...(rule?['weekdays'] as List?)?.cast<int>() ?? const [1],
  };
  bool _zoneOpen = false;

  @override
  void initState() {
    super.initState();
    for (final field in [title, goal, zone]) {
      field.addListener(() => setState(() {}));
    }
  }

  bool get _ready =>
      title.text.trim().isNotEmpty &&
      goal.text.trim().isNotEmpty &&
      zone.text.trim().isNotEmpty &&
      (kind != 'weekly' || weekdays.isNotEmpty);

  Map<String, dynamic> _input() => {
    'title': title.text.trim(),
    'goal': goal.text.trim(),
    'acceptance': existing?['acceptance'] ?? scheduleDefaultAcceptance,
    'context': {
      'life': life,
      'web': web,
      'workspace': workspace,
      if (messages) 'messages': true,
    },
    'permission': permission,
    'rule': {
      'kind': kind,
      'timezone': zone.text.trim(),
      'time': time,
      if (kind == 'once') 'date': date,
      if (kind == 'weekly') 'weekdays': weekdays.toList()..sort(),
    },
  };

  Future<DateTime?> _wheel(CupertinoDatePickerMode mode, DateTime initial) =>
      showScheduleWheel(context, mode, initial, widget.language);

  Future<void> _pickTime() async {
    final [hour, minute] = time.split(':').map(int.parse).toList();
    final picked = await _wheel(
      CupertinoDatePickerMode.time,
      DateTime(2000, 1, 1, hour, minute),
    );
    if (picked != null && mounted) {
      setState(() => time = '${_two(picked.hour)}:${_two(picked.minute)}');
    }
  }

  Future<void> _pickDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final current = DateTime.tryParse(date);
    final picked = await _wheel(
      CupertinoDatePickerMode.date,
      current == null || current.isBefore(today) ? today : current,
    );
    if (picked != null && mounted) setState(() => date = _day(picked));
  }

  @override
  void dispose() {
    for (final controller in [title, goal, zone]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    int lines = 1,
  }) => Material(
    color: Nova.sheetCell,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: TextField(
        controller: controller,
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        minLines: lines,
        maxLines: lines == 1 ? 1 : 6,
        style: TextStyle(color: Nova.text, fontSize: 16),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
      ),
    ),
  );

  Widget _value(String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(text, style: TextStyle(color: Nova.secondary, fontSize: 16)),
      const SizedBox(width: 4),
      Icon(LucideIcons.chevronRight, size: 16, color: Nova.tertiary),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Nova.sheet,
    appBar: novaPageBar(
      language: widget.language,
      AppBar(
        backgroundColor: Nova.sheet,
        centerTitle: true,
        leadingWidth: 76,
        leading: TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('取消', 'Cancel')),
        ),
        title: Text(
          existing == null
              ? t('新的定时任务', 'New schedule')
              : t('编辑定时任务', 'Edit schedule'),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: [
          TextButton(
            key: const ValueKey('schedule.save'),
            onPressed: _ready && !_saving ? _save : null,
            child: Text(
              existing == null ? t('创建', 'Create') : t('保存', 'Save'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
    ),
    body: novaPageBody(
      ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 40),
        children: [
          if (_saveError != null) NovaNotice(_saveError!),
          NovaSection(
            header: t('任务名称', 'Task'),
            surface: Nova.sheetCell,
            children: [
              _field(
                title,
                t('名称', 'Name'),
                hint: t('例如：早间简报', 'e.g. Morning brief'),
              ),
              _field(
                goal,
                t('任务说明', 'Instructions'),
                hint: t(
                  '例如：看看今天的日程和天气，用三句话告诉我',
                  'e.g. Check today’s plans and weather and tell me in three sentences',
                ),
                lines: 3,
              ),
            ],
          ),
          NovaSection(
            header: t('执行时间', 'When'),
            infoLabel: t('说明', 'Explain'),
            footer: t(
              'App 在前台时按时执行；在后台时由系统择机唤醒，延迟超过 2 小时记为错过。',
              'With the app in the foreground it runs on time. In the background the system wakes it when it can; a delay of more than 2 hours counts as missed.',
            ),
            surface: Nova.sheetCell,
            children: [
              Container(
                color: Nova.sheetCell,
                padding: const EdgeInsets.all(10),
                child: CupertinoSlidingSegmentedControl<String>(
                  key: const ValueKey('schedule.kind'),
                  groupValue: kind,
                  children: {
                    'once': Text(t('一次', 'Once')),
                    'daily': Text(t('每天', 'Daily')),
                    'weekly': Text(t('每周', 'Weekly')),
                  },
                  onValueChanged: (value) =>
                      setState(() => kind = value ?? kind),
                ),
              ),
              if (kind == 'once')
                NovaTile(
                  key: const ValueKey('schedule.date'),
                  surface: Nova.sheetCell,
                  title: t('日期', 'Date'),
                  trailing: _value(date),
                  onTap: _pickDate,
                ),
              if (kind == 'weekly')
                Container(
                  color: Nova.sheetCell,
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (var n = 1; n <= 7; n++)
                        FilterChip(
                          label: Text(
                            (widget.language == 'zh'
                                ? _weekdays
                                : _weekdaysEn)[n - 1],
                          ),
                          showCheckmark: false,
                          selected: weekdays.contains(n),
                          onSelected: (v) => setState(() {
                            v ? weekdays.add(n) : weekdays.remove(n);
                          }),
                        ),
                    ],
                  ),
                ),
              NovaTile(
                key: const ValueKey('schedule.time'),
                surface: Nova.sheetCell,
                title: t('时间', 'Time'),
                trailing: _value(time),
                onTap: _pickTime,
              ),
              NovaTile(
                key: const ValueKey('schedule.zone'),
                surface: Nova.sheetCell,
                title: t('时区', 'Time zone'),
                trailing: _value(zone.text),
                onTap: () => setState(() => _zoneOpen = !_zoneOpen),
              ),
              if (_zoneOpen)
                _field(
                  zone,
                  t('时区，例如 Asia/Shanghai', 'Time zone, e.g. America/New_York'),
                ),
            ],
          ),
          NovaSection(
            header: t('允许访问', 'Allowed access'),
            surface: Nova.sheetCell,
            children: [
              NovaSwitchRow(
                surface: Nova.sheetCell,
                title: t('本机事项', 'Items on this phone'),
                subtitle: t('读取待办、想法和目标', 'Reads to-dos, ideas and goals'),
                value: life,
                onChanged: (v) => setState(() => life = v),
              ),
              NovaSwitchRow(
                key: const ValueKey('schedule.messages'),
                surface: Nova.sheetCell,
                title: t('已连接的消息', 'Connected messages'),
                subtitle: t(
                  '飞书等来源中已选择的会话',
                  'Selected chats in Feishu and other sources',
                ),
                value: messages,
                onChanged: (v) => setState(() => messages = v),
              ),
              NovaSwitchRow(
                surface: Nova.sheetCell,
                title: t('网页', 'Web'),
                subtitle: t('访问网页检索资料', 'Opens web pages to look things up'),
                value: web,
                onChanged: (v) => setState(() => web = v),
              ),
              NovaSwitchRow(
                surface: Nova.sheetCell,
                title: t('工作区文件与命令', 'Workspace files and commands'),
                subtitle: t('读写文件、安装软件包、运行命令', 'Files, packages and commands'),
                value: workspace,
                onChanged: (v) => setState(() => workspace = v),
              ),
            ],
          ),
          NovaSection(
            header: t('权限级别', 'Permission level'),
            surface: Nova.sheetCell,
            children: [
              for (final key in _permissionLabels.keys)
                NovaTile(
                  key: ValueKey('schedule.permission.$key'),
                  surface: Nova.sheetCell,
                  title: _permission(_permissionLabels, key, widget.language),
                  subtitle: Text(
                    _permission(_permissionHints, key, widget.language),
                  ),
                  trailing: NovaCheck(
                    on: permission == key,
                    size: 20,
                    icon: Icon(LucideIcons.check, size: 20, color: Nova.accent),
                  ),
                  onTap: () => setState(() => permission = key),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 0, 32, 0),
            child: Text(
              _permission(_permissionNotes, permission, widget.language),
              style: TextStyle(
                color: permission == 'auto' ? Nova.red : Nova.secondary,
                fontSize: 13,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Confirms a preset: its time (changeable here), what it does, and the
/// narrowest permission. [save] creates it at the time shown and returns it.
/// Whether this phone may run [item]: pinned here, or automatic (it takes
/// over while the owner is away).
bool _phoneMayRun(Map<String, dynamic> item, ScheduleSpaceView space) {
  final executor = (item['space'] as Map?)?['executor'];
  return executor == null ||
      executor == 'auto' ||
      scheduleRunsOn(item, space) == '';
}

class _PresetSheet extends StatefulWidget {
  const _PresetSheet({
    required this.preset,
    required this.language,
    required this.shared,
    required this.remindsHere,
    required this.cloud,
    required this.save,
  });
  final SchedulePreset preset;
  final String language;

  /// More than one device in the Space: who runs it is shown.
  final bool shared;

  /// This phone would run it: it reminds the user rather than running alone.
  final bool remindsHere;

  /// A cloud model is in use; a schedule cannot run on the on-device one.
  final bool cloud;
  final Future<Map<String, dynamic>> Function(String time) save;
  @override
  State<_PresetSheet> createState() => _PresetSheetState();
}

class _PresetSheetState extends State<_PresetSheet> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  late String time = widget.preset.time;
  bool saving = false;
  String? error;

  Future<void> _pickTime() async {
    final [hour, minute] = time.split(':').map(int.parse).toList();
    final picked = await showScheduleWheel(
      context,
      CupertinoDatePickerMode.time,
      DateTime(2000, 1, 1, hour, minute),
      widget.language,
    );
    if (picked != null && mounted) {
      setState(() => time = '${_two(picked.hour)}:${_two(picked.minute)}');
    }
  }

  Future<void> _start() async {
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final created = await widget.save(time);
      if (mounted) Navigator.pop(context, created);
    } catch (e) {
      if (!mounted) return;
      final later = t('请稍后再试', 'Please try again later');
      final reason = e is StateError
          ? humanReason(e.message, language: widget.language, fallback: later)
          : later;
      setState(() => error = t('创建失败：$reason', 'Creation failed: $reason'));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget _value(String text) => Text(
    text,
    style: TextStyle(color: Nova.secondary, fontSize: 15),
    textAlign: TextAlign.end,
  );

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final rule = {
      'kind': preset.kind,
      'time': time,
      if (preset.kind == 'weekly') 'weekdays': preset.weekdays,
    };
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(0, 20, 0, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            preset.name,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Nova.text,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
            child: Text(
              widget.remindsHere
                  ? t(
                      '到点会提醒你执行，每次结果保存在此任务中',
                      'You get a reminder to run it. Each result is saved with this task.',
                    )
                  : t(
                      '按计划自动执行，每次结果保存在此任务中',
                      'Runs on schedule. Each result is saved with this task.',
                    ),
              textAlign: TextAlign.center,
              style: TextStyle(color: Nova.tertiary, fontSize: 14),
            ),
          ),
          NovaSection(
            surface: Nova.sheetCell,
            children: [
              NovaTile(
                key: const ValueKey('schedule.preset.time'),
                surface: Nova.sheetCell,
                title: t('时间', 'Time'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _value(tools.scheduleWhen(rule, widget.language)),
                    const SizedBox(width: 4),
                    Icon(
                      LucideIcons.chevronRight,
                      size: 16,
                      color: Nova.tertiary,
                    ),
                  ],
                ),
                onTap: saving ? null : _pickTime,
              ),
              NovaTile(
                surface: Nova.sheetCell,
                title: t('执行内容', 'Instructions'),
                titleLines: 1,
                subtitle: Text(preset.goal),
              ),
              NovaTile(
                surface: Nova.sheetCell,
                title: t('权限', 'Permission'),
                trailing: _value(
                  _permission(_permissionLabels, 'read_only', widget.language),
                ),
              ),
              if (widget.shared)
                NovaTile(
                  surface: Nova.sheetCell,
                  title: t('执行设备', 'Runs on'),
                  trailing: _value(t('自动', 'Automatic')),
                ),
            ],
          ),
          if (!widget.cloud)
            NovaNotice(
              t(
                '定时任务需使用云端模型，请先在「设置 › 模型服务」中选择。',
                'Scheduled tasks need a cloud model. Choose one in Settings › Model service first.',
              ),
              tone: NovaTone.warning,
            ),
          if (error != null) NovaNotice(error!),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: FilledButton(
              key: const ValueKey('schedule.preset.start'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: widget.cloud && !saving ? _start : null,
              child: Text(
                t('创建', 'Create'),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
