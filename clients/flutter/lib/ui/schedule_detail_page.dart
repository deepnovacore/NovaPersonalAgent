import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/scheduled_agent_runner.dart';
import '../conversation/local_conversation_store.dart' show shownMessages;
import '../conversation/proactive_message_view.dart' show showMessageReader;
import '../sync/device_calls.dart' show DeviceCallError;
import '../sync/schedule_view.dart';
import 'assistant_text.dart';
import 'components.dart';
import 'markdown_plain.dart';
import 'nova_notice.dart';
import 'pending_delete.dart';
import 'reason_copy.dart';
import 'scheduled_tasks_page.dart' show scheduleRuleText;
import 'theme.dart';
import 'motion.dart';

// Board B ④ 改后 · 详情, with schedule-detail-1209 C: time, what it does
// each time, permission, which device (only with more than one), the chat it
// was set up in, and each run with its result.

/// "已完成", "补执行", … for one line of "最近".
String scheduleEntryStatus(
  Map<String, dynamic> item,
  ScheduleEntry entry,
  ScheduleSpaceView space,
  String language,
) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  return switch (entry.status) {
    'completed' when scheduleTookOver(entry, space) => t('补执行', 'Catch-up run'),
    'completed' => t('已完成', 'Done'),
    'failed' => t('未完成', 'Didn’t finish'),
    'outcome_unknown' => t('结果未知，请核对', 'Outcome unknown, please check'),
    'missed' => t('已错过', 'Missed'),
    'skipped' => t('已由其他设备执行', 'Run by another device'),
    'running' || 'bound' => t('执行中', 'Running'),
    'claimed' => t('等待执行', 'Queued'),
    'waiting_approval' => t('待确认', 'Awaiting confirmation'),
    'deferred' => t('打开 App 后继续', 'Continues when you open the app'),
    'cancelled' => t('已取消', 'Cancelled'),
    _ => t('处理中', 'In progress'),
  };
}

/// The list's line for a run that went wrong (board B ④: "今天 17:00 没做：
/// MacBook Pro 不在线").
String scheduleProblemText(
  Map<String, dynamic> item,
  ScheduleEntry entry,
  ScheduleSpaceView space,
  DateTime now,
  String language,
) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final when = scheduleWhen(entry.at, now, language);
  // Only a slot of an `auto` task waited on the owner (as it was then).
  final owner = entry.executor == 'auto' ? space.owner : null;
  final elsewhere = entry.device != null && entry.device != space.self;
  final where = elsewhere ? space.name(entry.device!, language) : null;
  return switch (entry.status) {
    'missed' when space.shared && owner != null && owner != space.self => t(
      '$when 未执行：${space.name(owner, language)} 不在线',
      '$when not run: ${space.name(owner, language)} was offline',
    ),
    'missed' => t(
      '$when 未执行：计划时间无设备执行',
      '$when not run: no device ran it in time',
    ),
    'failed' when where != null => t(
      '$when 在 $where 上未完成',
      '$when didn’t finish on $where',
    ),
    'failed' => t('$when 未完成', '$when didn’t finish'),
    'waiting_approval' => t('$when 待确认', '$when awaiting confirmation'),
    'deferred' => t(
      '$when 打开 App 后继续',
      '$when continues when you open the app',
    ),
    _ => t('$when 结果未知，请核对', '$when outcome unknown, please check'),
  };
}

/// Schedules deleted and still inside their undo window.
final scheduleDeletes = PendingDelete();

/// Its key in [scheduleDeletes]: ids are only unique within one runner.
String scheduleDeleteKey(ScheduledAgentRunner runner, String id) =>
    '${identityHashCode(runner)}:$id';

/// The action sheet before a scheduled task is deleted, then the delete with
/// its undo window. True when the user chose 删除.
Future<bool> confirmScheduleDelete(
  BuildContext context, {
  required ScheduledAgentRunner runner,
  required Map<String, dynamic> item,
  required String language,
}) async {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final title = '${item['title']}';
  final choice = await showNovaActions(
    context,
    language: language,
    title: t('删除定时任务「$title」？', 'Delete the scheduled task “$title”?'),
    actions: [(value: 'delete', label: t('删除', 'Delete'), destructive: true)],
    cancelLabel: t('取消', 'Cancel'),
  );
  if (choice != 'delete' || !context.mounted) return false;
  final id = item['id'] as String, revision = item['revision'];
  scheduleDeletes.deleteWithUndo(
    context,
    key: scheduleDeleteKey(runner, id),
    commit: () => runner.deleteSchedule(id, revision),
    title: t('已删除定时任务「$title」', 'Deleted “$title”'),
    language: language,
  );
  return true;
}

class ScheduleDetailPage extends StatefulWidget {
  const ScheduleDetailPage({
    super.key,
    required this.runner,
    required this.id,
    required this.space,
    required this.permissionLabel,
    required this.onEdit,
    this.changes,
    this.conversationOf,
    this.onOpenConversation,
    this.runElsewhere,
    this.language = 'zh',
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;
  final ScheduledAgentRunner runner;
  final String id;
  final ScheduleSpaceView Function() space;
  final String Function(String permission) permissionLabel;

  /// Opens the form for [item]; throws to say why it could not be saved.
  final Future<void> Function(Map<String, dynamic> item) onEdit;

  /// The Space's changes (the work log, members), besides the runner's.
  final Listenable? changes;

  /// The stored conversation the schedule was set up in, and how to open it.
  final Map<String, dynamic>? Function(String id)? conversationOf;
  final ValueChanged<String>? onOpenConversation;

  /// Asks [device] to run the schedule once now (`schedule.run_now` over the
  /// Space); null outside a Space, where "立即执行" always runs here.
  final Future<void> Function(String device, String scheduleId)? runElsewhere;
  final String language;
  final DateTime Function() now;

  @override
  State<ScheduleDetailPage> createState() => _ScheduleDetailPageState();
}

class _ScheduleDetailPageState extends State<ScheduleDetailPage> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  bool busy = false;
  String? error;

  /// Results of this phone's own runs, read once per run and status (a run
  /// still going is read again once it settles).
  final _texts = <String, String?>{};

  String? _localText(Map<String, dynamic>? run) {
    if (run == null) return null;
    final id = run['run_id'] as String;
    final key = '$id|${run['status']}';
    if (!_texts.containsKey(key)) {
      _texts[key] = null;
      widget.runner
          .storedResult(id)
          .then((text) {
            if (mounted && text != null) setState(() => _texts[key] = text);
          })
          .catchError((_) {});
    }
    return _texts[key];
  }

  /// The setup chat's row: its first words and when it began.
  Widget? _setup(Map<String, dynamic> item) {
    final id = item['setup_conversation'];
    final open = widget.onOpenConversation;
    final row = id is String ? widget.conversationOf?.call(id) : null;
    if (row == null || open == null) return null;
    final messages = (row['messages'] as List? ?? const []).whereType<Map>();
    // What the user sees in the chat: their words and the answers, not tool
    // calls, tool results or messages deleted from the chat.
    final visible = shownMessages(row).whereType<Map>();
    final shown = visible
        .where(
          (m) =>
              (m['role'] == 'user' || m['role'] == 'assistant') &&
              m['content'] is String &&
              (m['content'] as String).trim().isNotEmpty,
        )
        .length;
    final first = visible
        .where((m) => m['role'] == 'user' && m['content'] is String)
        .map((m) => (m['content'] as String).trim())
        .firstOrNull;
    final started = DateTime.tryParse('${messages.firstOrNull?['time']}');
    return NovaSection(
      header: t('创建来源', 'Created from'),
      surface: Nova.sheetCell,
      children: [
        NovaTile(
          key: const ValueKey('schedule.setup'),
          surface: Nova.sheetCell,
          leading: Icon(
            Icons.chat_bubble_outline,
            size: 20,
            color: Nova.accent,
          ),
          title: first ?? '${row['title'] ?? t('设置对话', 'Setup chat')}',
          titleLines: 1,
          subtitle: Text(
            [
              if (started != null)
                scheduleWhen(started, widget.now(), widget.language),
              t('$shown 条消息', '$shown messages'),
            ].join(' · '),
          ),
          trailing: Icon(Icons.chevron_right, size: 18, color: Nova.tertiary),
          onTap: () {
            Navigator.of(context).pop();
            open(id as String);
          },
        ),
      ],
    );
  }

  /// [entry]'s result full screen, under one line of when, where and how.
  Future<void> _openResult(String meta, String body) => showMessageReader(
    context,
    language: widget.language,
    child: Column(
      key: const ValueKey('schedule.result'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(meta, style: TextStyle(color: Nova.tertiary, fontSize: 13)),
        const SizedBox(height: 12),
        AssistantText(body),
      ],
    ),
  );

  /// One run in "执行记录": when, where and how, then its result.
  Widget _entry(
    Map<String, dynamic> item,
    ScheduleEntry entry,
    ScheduleSpaceView space,
    DateTime now,
  ) {
    // This phone's own run has the whole answer; the log keeps 2000
    // characters for a run elsewhere.
    final text = _localText(entry.run) ?? entry.text;
    final key = entry.at.toIso8601String();
    // Left to another device whose result has not reached this phone.
    final pending = text == null && entry.status == 'skipped';
    final reason = entry.run?['reason'];
    // A run of this phone's that ended without an answer says why; one that
    // failed or whose outcome is unknown says why above what it did write.
    final why = !pending && reason is String && reason.isNotEmpty
        ? scheduleReasonText(
            reason,
            entry.run?['reason_detail'],
            language: widget.language,
          )
        : null;
    final unfinished =
        entry.status == 'failed' || entry.status == 'outcome_unknown';
    final body = text == null
        ? why
        : unfinished && why != null && why.isNotEmpty
        ? '$why\n\n$text'
        : text;
    final status = [
      if (entry.device != null && space.shared)
        space.name(entry.device!, widget.language),
      scheduleEntryStatus(item, entry, space, widget.language),
    ].join(' · ');
    final good = entry.status == 'completed';
    final when = scheduleWhen(entry.at, now, widget.language);
    final shown =
        body ??
        (pending
            ? entry.device == null
                  ? t(
                      '由其他设备执行，结果尚未同步',
                      'Run by another device; the result hasn’t synced yet',
                    )
                  : t(
                      '已在 ${space.name(entry.device!, widget.language)} 上执行，结果尚未同步',
                      'Ran on ${space.name(entry.device!, widget.language)}; '
                          'the result hasn’t synced yet',
                    )
            : null);
    return NovaTile(
      key: ValueKey('schedule.run:$key'),
      surface: Nova.sheetCell,
      title: when,
      titleDetail: status,
      titleLines: 1,
      subtitle: shown == null
          ? null
          : Text(
              // A preview: the reply's words without its markdown marks; a
              // tap opens it rendered (board ui-walkthrough-1212 ①).
              markdownPlain(shown).replaceAll(RegExp(r'\n+'), '\n'),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: good ? Nova.text : Nova.secondary,
                fontSize: 14.5,
                height: 1.45,
              ),
            ),
      // The whole result, full screen.
      onTap: body == null ? null : () => _openResult('$when · $status', body),
      trailing: _cancel(entry.run),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) setState(() => error = null);
    } catch (e) {
      if (mounted) setState(() => error = _failure(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String _failure(Object e) {
    final later = t('请稍后再试', 'Please try again later');
    final reason = switch (e) {
      PlatformException() => humanReason(
        e.message ?? e.code,
        language: widget.language,
        fallback: later,
      ),
      // Paused on another device since this page read it.
      StateError(message: 'schedule_paused') => t(
        '此任务已暂停',
        'This task is paused',
      ),
      // Changed elsewhere and not taken in here yet: the old one is not run.
      StateError(message: 'schedule_version_changed') => t(
        '任务已在其他设备上修改，正在同步最新版本，请稍后重试',
        'This task was changed on another device. Syncing the new version; try again shortly.',
      ),
      StateError(message: 'schedule_unsupported') => t(
        '此任务由较新版本的应用修改，请更新应用后再执行',
        'This task was changed by a newer app version. Update the app to run it.',
      ),
      StateError() => humanReason(
        e.message,
        language: widget.language,
        fallback: later,
      ),
      DeviceCallError() => humanReason(
        e.code,
        language: widget.language,
        fallback: later,
      ),
      _ => later,
    };
    return t('操作未完成：$reason', 'That didn’t work: $reason');
  }

  /// A local "立即执行" still on its way (claimed, then run to the end).
  bool _starting = false;

  /// Another device accepted "立即执行": the keys "执行记录" had then, until
  /// a new run of that device shows there or two minutes pass.
  ({String device, Set<String>? before})? _asked;
  Timer? _askedTimer;

  @override
  void dispose() {
    _askedTimer?.cancel();
    super.dispose();
  }

  /// Where "立即执行" runs: another device only when the task is pinned to
  /// one, or `auto` while another one is the owner, that is in the Space
  /// and this phone can ask it.
  String? _elsewhere(String executor, ScheduleSpaceView space) {
    final target = executor == 'auto' ? space.owner : executor;
    // An `auto` owner known to be another phone cannot take the call: the
    // task runs here instead (a pinned one still asks, and says why not).
    final kind = target == null ? null : space.kinds[target];
    return widget.runElsewhere == null ||
            target == null ||
            (executor == 'auto' && kind != null && kind != 'desktop') ||
            target == space.self ||
            !space.shared ||
            !space.devices.contains(target)
        ? null
        : target;
  }

  static const _unsettled = {
    'claimed',
    'bound',
    'running',
    'waiting_approval',
    'deferred',
  };

  bool _running(List<ScheduleEntry> recent) {
    if (_starting || _asked != null) return true;
    if (widget.runner.repository.runs.any(
      (r) => r['schedule_id'] == widget.id && _unsettled.contains(r['status']),
    )) {
      return true;
    }
    return const {
      'running',
      'bound',
      'claimed',
    }.contains(recent.firstOrNull?.status);
  }

  void _started() {
    if (!mounted) return;
    NovaFloatingNotice.show(
      context,
      title: t(
        '正在执行，结果将显示在「执行记录」中',
        'Running. The result will appear under “Run history”.',
      ),
      duration: const Duration(seconds: 3),
    );
  }

  /// Why the last "立即执行" did not start, shown under its button.
  String? _runError;

  /// [auto]: the device is the owner of an `auto` task, which need not be a
  /// computer: one that cannot take "立即执行" (a phone answers
  /// `unknown_method`) or was not reached leaves it to this phone.
  Future<void> _runNow(
    String? device,
    List<ScheduleEntry> recent, {
    bool auto = false,
  }) async {
    setState(() => _runError = null);
    if (device == null) {
      setState(() => _starting = true);
      _started();
      // runNow waits for the whole run; the page follows it through the
      // runner's changes.
      unawaited(
        widget.runner
            .runNow(widget.id)
            .then<void>(
              (_) {},
              onError: (Object e) {
                if (mounted) setState(() => _runError = _failure(e));
              },
            )
            .whenComplete(() {
              if (mounted) setState(() => _starting = false);
            }),
      );
      return;
    }
    final space = widget.space();
    setState(() => _asked = (device: device, before: null));
    try {
      await widget.runElsewhere!(device, widget.id);
      if (!mounted) return;
      setState(
        () => _asked = (
          device: device,
          before: {for (final e in recent) e.at.toIso8601String()},
        ),
      );
      _askedTimer?.cancel();
      _askedTimer = Timer(const Duration(minutes: 2), () {
        if (mounted) setState(() => _asked = null);
      });
      _started();
    } catch (e) {
      if (!mounted) return;
      // Never delivered there (or not served): nobody else runs it.
      if (auto &&
          e is DeviceCallError &&
          const {'unknown_method', 'offline'}.contains(e.code)) {
        setState(() => _asked = null);
        return _runNow(null, recent);
      }
      setState(() {
        _asked = null;
        _runError =
            e is DeviceCallError &&
                const {
                  'offline',
                  'timeout',
                  'disconnected',
                  'unavailable',
                }.contains(e.code)
            ? t(
                '${space.name(device, widget.language)} 当前不在线，请在其上线后重试',
                '${space.name(device, widget.language)} is offline. Try again once it is back online.',
              )
            // The Space moved it to another device since this page read it.
            : e is DeviceCallError && e.code == 'not_executor'
            ? t(
                '${space.name(device, widget.language)} 已不再执行此任务，请稍后重试',
                '${space.name(device, widget.language)} no longer runs this task. Try again shortly.',
              )
            // The task changed since this phone read it; the page refreshes
            // with the new version.
            : e is DeviceCallError && e.code == 'schedule_version_changed'
            ? t(
                '任务已在其他设备上修改，已刷新为最新版本，请确认后重试',
                'This task was changed on another device. It has been refreshed; check it and try again.',
              )
            // Pinned to another phone: phones do not take "立即执行".
            : e is DeviceCallError && e.code == 'unknown_method'
            ? t(
                '${space.name(device, widget.language)} 不支持立即执行，请改为在本机执行',
                '${space.name(device, widget.language)} doesn’t support Run now. '
                    'Choose this device under “Runs on”.',
              )
            : _failure(e);
      });
    }
  }

  /// "立即执行" and where it runs (board schedule-run-now-1212 ②–④).
  List<Widget> _runNowButton(
    String executor,
    ScheduleSpaceView space,
    List<ScheduleEntry> recent,
  ) {
    // The run asked of another device has reached "执行记录".
    // Not while the call is out: nothing to compare with yet.
    final asked = _asked, before = asked?.before;
    if (asked != null &&
        before != null &&
        recent.any(
          (e) =>
              e.device == asked.device &&
              !before.contains(e.at.toIso8601String()),
        )) {
      _asked = null;
      _askedTimer?.cancel();
    }
    final device = _elsewhere(executor, space);
    final running = _running(recent);
    final color = running ? Nova.tertiary : Nova.accent;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: SizedBox(
          height: 44,
          child: TextButton(
            key: const ValueKey('schedule.runNow'),
            style: TextButton.styleFrom(
              // Grey while running (board ③), not the page's white cell.
              backgroundColor: running
                  ? Nova.tertiary.withValues(alpha: 0.1)
                  : Nova.accent.withValues(alpha: 0.12),
              disabledBackgroundColor: Nova.tertiary.withValues(alpha: 0.1),
              foregroundColor: color,
              disabledForegroundColor: color,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: running
                ? null
                : () => _runNow(device, recent, auto: executor == 'auto'),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (running)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Nova.tertiary,
                    ),
                  )
                else
                  Icon(LucideIcons.circlePlay, size: 18, color: color),
                const SizedBox(width: 8),
                Text(
                  running ? t('正在执行…', 'Running…') : t('立即执行', 'Run now'),
                  style: TextStyle(
                    color: color,
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(28, 6, 28, 4),
        child: Text(
          device == null
              ? t(
                  '在本机立即执行一次，不影响计划执行',
                  'Runs once now on this device. The schedule is unchanged.',
                )
              : t(
                  '在 ${space.name(device, widget.language)} 上立即执行一次，结果将同步到本机',
                  'Runs once now on ${space.name(device, widget.language)}. '
                      'The result syncs to this device.',
                ),
          key: const ValueKey('schedule.runNow.caption'),
          style: TextStyle(color: Nova.tertiary, fontSize: 12),
        ),
      ),
      if (_runError != null)
        NovaNotice(_runError!, key: const ValueKey('schedule.runNow.error')),
    ];
  }

  /// Asks first; then leaves, the list no longer shows it, and the delete is
  /// written after the undo window.
  Future<void> _delete(Map<String, dynamic> item) async {
    final runner = widget.runner;
    if (!await confirmScheduleDelete(
      context,
      runner: runner,
      item: item,
      language: widget.language,
    )) {
      return;
    }
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.of(context).pop();
  }

  /// "自动（当前：MacBook Pro）" or the pinned device.
  String _executorText(String executor, ScheduleSpaceView space) {
    if (executor != 'auto') return space.name(executor, widget.language);
    final owner = space.owner;
    return owner == null
        ? t('自动', 'Automatic')
        : t(
            '自动（当前：${space.name(owner, widget.language)}）',
            'Automatic (currently ${space.name(owner, widget.language)})',
          );
  }

  Future<void> _pickExecutor(
    Map<String, dynamic> item,
    ScheduleSpaceView space,
  ) async {
    final current = (item['space'] as Map?)?['executor'] as String? ?? 'auto';
    final picked = await showNovaSheet<String>(
      context,
      useSafeArea: true,
      backgroundColor: Nova.sheet,
      builder: (sheet) => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: NovaSection(
          header: t('执行设备', 'Runs on'),
          infoLabel: t('说明', 'Explain'),
          footer: t(
            '自动：由持续在线的设备执行；离线超过 30 分钟时，由其他设备补执行本次。',
            'Automatic: an always-on device runs it. If it is offline for '
                'over 30 minutes, another device makes up that run.',
          ),
          surface: Nova.sheetCell,
          children: [
            for (final option in ['auto', ...space.devices])
              NovaTile(
                key: ValueKey('schedule.executor:$option'),
                surface: Nova.sheetCell,
                title: option == 'auto'
                    ? _executorText('auto', space)
                    : space.name(option, widget.language),
                trailing: option == current
                    ? Icon(Icons.check, size: 18, color: Nova.accent)
                    : null,
                onTap: () => Navigator.pop(sheet, option),
              ),
          ],
        ),
      ),
    );
    if (picked == null || picked == current) return;
    await _run(
      () => widget.runner.repository.setExecutor(
        item['id'],
        item['revision'],
        picked,
      ),
    );
  }

  /// Cancel, while a local run has not settled.
  Widget? _cancel(Map<String, dynamic>? run) {
    // As the repository allows: anything not yet done or cancelled.
    if (run == null ||
        !const {
          'claimed',
          'bound',
          'running',
          'waiting_approval',
          'deferred',
          'outcome_unknown',
        }.contains(run['status'])) {
      return null;
    }
    return TextButton(
      onPressed: busy
          ? null
          : () => _run(
              () =>
                  widget.runner.cancel(run['run_id'], run['control_revision']),
            ),
      child: Text(t('取消', 'Cancel')),
    );
  }

  Widget _value(String text) => Text(
    text,
    style: TextStyle(color: Nova.secondary, fontSize: 15),
    textAlign: TextAlign.end,
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.runner, ?widget.changes]),
    builder: (context, _) {
      final item = widget.runner.repository.items
          .where((i) => i['id'] == widget.id)
          .firstOrNull;
      if (item == null) {
        return NovaPage(
          title: t('定时任务', 'Scheduled task'),
          body: EmptyNote(t('这个定时任务已经删除。', 'This schedule was deleted.')),
        );
      }
      final space = widget.space(), now = widget.now();
      final runs = widget.runner.repository.runs;
      final recent = scheduleRecent(item, runs, space, now: now);
      final executor =
          (item['space'] as Map?)?['executor'] as String? ?? 'auto';
      final goal = '${item['goal'] ?? ''}'.trim();
      return NovaPage(
        title: '${item['title']}',
        actions: [
          TextButton(
            key: const ValueKey('schedule.edit'),
            onPressed: busy ? null : () => _run(() => widget.onEdit(item)),
            child: Text(t('编辑', 'Edit')),
          ),
        ],
        body: ListView(
          padding: const EdgeInsets.only(top: 12, bottom: 32),
          children: [
            NovaSection(
              surface: Nova.sheetCell,
              children: [
                NovaTile(
                  surface: Nova.sheetCell,
                  title: t('时间', 'Time'),
                  trailing: _value(
                    scheduleRuleText(
                      Map<String, dynamic>.from(item['rule']),
                      widget.language,
                    ),
                  ),
                ),
                if (goal.isNotEmpty)
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: t('执行内容', 'Instructions'),
                    titleLines: 1,
                    subtitle: Text(goal),
                  ),
                NovaTile(
                  surface: Nova.sheetCell,
                  title: t('权限', 'Permission'),
                  trailing: _value(
                    widget.permissionLabel(
                      '${item['permission'] ?? 'read_only'}',
                    ),
                  ),
                ),
                // Only one device: nothing to choose (board B ④).
                if (space.shared)
                  NovaTile(
                    key: const ValueKey('schedule.executor'),
                    surface: Nova.sheetCell,
                    title: t('执行设备', 'Runs on'),
                    // Capped, so a long device name cannot push the title
                    // off the row.
                    trailing: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * 0.55,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: _value(_executorText(executor, space)),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.chevron_right,
                            size: 18,
                            color: Nova.tertiary,
                          ),
                        ],
                      ),
                    ),
                    onTap: busy ? null : () => _pickExecutor(item, space),
                  ),
              ],
            ),
            NovaSection(
              surface: Nova.sheetCell,
              children: [
                NovaSwitchRow(
                  key: const ValueKey('schedule.enabled'),
                  title: t('按计划执行', 'Run on schedule'),
                  surface: Nova.sheetCell,
                  value: item['enabled'] == true,
                  onChanged: busy
                      ? null
                      : (v) => _run(
                          () => widget.runner.repository.setEnabled(
                            item['id'],
                            item['revision'],
                            v,
                          ),
                        ),
                ),
              ],
            ),
            ..._runNowButton(executor, space, recent),
            ?_setup(item),
            NovaSection(
              key: const ValueKey('schedule.results'),
              header: t('执行记录', 'Run history'),
              surface: Nova.sheetCell,
              children: [
                for (final entry in recent) _entry(item, entry, space, now),
                if (recent.isEmpty)
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: scheduleNext(item, now, widget.language),
                    subtitle: Text(
                      t(
                        '执行结果将显示在此处，并发送通知。',
                        'Results appear here after each run, with a notification.',
                      ),
                    ),
                  ),
              ],
            ),
            Center(
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: IconButton.filledTonal(
                  key: const ValueKey('schedule.delete'),
                  tooltip: t('删除定时任务', 'Delete schedule'),
                  style: IconButton.styleFrom(
                    backgroundColor: Nova.red.withValues(alpha: 0.1),
                    foregroundColor: Nova.red,
                    minimumSize: const Size(44, 44),
                  ),
                  onPressed: busy ? null : () => unawaited(_delete(item)),
                  icon: const Icon(LucideIcons.trash2, size: 20),
                ),
              ),
            ),
            if (error != null) NovaNotice(error!),
            if (busy)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      );
    },
  );
}
