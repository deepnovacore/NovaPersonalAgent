import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../agent_core/scheduled_agent_runner.dart';
import '../sync/schedule_view.dart';
import 'components.dart';
import 'reason_copy.dart';
import 'scheduled_tasks_page.dart' show scheduleRuleText;
import 'theme.dart';
import 'motion.dart';

// Board B ④ 改后 · 详情: time, what it does each time, permission, which
// device (only with more than one), and the latest runs.

/// "完成", "补做", … for one line of "最近".
String scheduleEntryStatus(
  Map<String, dynamic> item,
  ScheduleEntry entry,
  ScheduleSpaceView space,
  String language,
) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  return switch (entry.status) {
    'completed' when scheduleTookOver(entry, space) => t('补做', 'Made up'),
    'completed' => t('完成', 'Done'),
    'failed' => t('没做完', 'Didn’t finish'),
    'outcome_unknown' => t('结果未知，请核对', 'Outcome unknown, please check'),
    'missed' => t('错过', 'Missed'),
    'skipped' => t('交给了别的设备', 'Left to another device'),
    'running' || 'bound' => t('正在做', 'Running'),
    'claimed' => t('等待开始', 'Queued'),
    'waiting_approval' => t('等你确认', 'Waiting for you'),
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
      '$when 没做：${space.name(owner, language)} 不在线',
      '$when not run: ${space.name(owner, language)} was offline',
    ),
    'missed' => t('$when 没做：到点时没有设备在运行', '$when not run in time'),
    'failed' when where != null => t(
      '$when 在 $where 上没做完',
      '$when didn’t finish on $where',
    ),
    'failed' => t('$when 没做完', '$when didn’t finish'),
    'waiting_approval' => t('$when 等你确认', '$when is waiting for you'),
    'deferred' => t(
      '$when 打开 App 后继续',
      '$when continues when you open the app',
    ),
    _ => t('$when 结果未知，请核对', '$when outcome unknown, please check'),
  };
}

class ScheduleDetailPage extends StatefulWidget {
  const ScheduleDetailPage({
    super.key,
    required this.runner,
    required this.id,
    required this.space,
    required this.permissionLabel,
    required this.onEdit,
    required this.onResult,
    this.changes,
    this.language = 'zh',
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;
  final ScheduledAgentRunner runner;
  final String id;
  final ScheduleSpaceView Function() space;
  final String Function(String permission) permissionLabel;

  /// Opens the form for [item]; throws to say why it could not be saved.
  final Future<void> Function(Map<String, dynamic> item) onEdit;
  final Future<void> Function(Map<String, dynamic> run) onResult;

  /// The Space's changes (the work log, members), besides the runner's.
  final Listenable? changes;
  final String language;
  final DateTime Function() now;

  @override
  State<ScheduleDetailPage> createState() => _ScheduleDetailPageState();
}

class _ScheduleDetailPageState extends State<ScheduleDetailPage> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  bool busy = false;
  String? error;

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) setState(() => error = null);
    } catch (e) {
      if (!mounted) return;
      final later = t('请稍后再试', 'Please try again later');
      final reason = switch (e) {
        PlatformException() => humanReason(
          e.message ?? e.code,
          language: widget.language,
          fallback: later,
        ),
        StateError() => humanReason(
          e.message,
          language: widget.language,
          fallback: later,
        ),
        _ => later,
      };
      setState(() => error = t('操作未完成：$reason', 'That didn’t work: $reason'));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _delete(Map<String, dynamic> item) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('删除“${item['title']}”？', 'Delete “${item['title']}”?')),
        content: Text(
          t(
            '这条定时任务和它在这台手机上的运行记录、结果都会删除，无法恢复。',
            'This schedule, its runs and their results on this phone are deleted. This can’t be undone.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(t('删除', 'Delete')),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    await widget.runner.deleteSchedule(item['id'], item['revision']);
    // Already left (back during the wait): never pop the list instead.
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      Navigator.of(context).pop();
    }
  }

  /// "自动（现在是 MacBook Pro）" or the pinned device.
  String _executorText(String executor, ScheduleSpaceView space) {
    if (executor != 'auto') return space.name(executor, widget.language);
    final owner = space.owner;
    return owner == null
        ? t('自动', 'Automatic')
        : t(
            '自动（现在是 ${space.name(owner, widget.language)}）',
            'Automatic (now ${space.name(owner, widget.language)})',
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
          header: t('在哪台做', 'Runs on'),
          footer: t(
            '自动：由常开的设备做，它不在线超过 30 分钟时别的设备补这一次。',
            'Automatic: the always-on device runs it; if it is offline for '
                'over 30 minutes another device makes up that run.',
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
      final recent = scheduleRecent(item, runs, space);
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
                    title: t('每次要做', 'Each time'),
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
                    title: t('在哪台做', 'Runs on'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(child: _value(_executorText(executor, space))),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right,
                          size: 18,
                          color: Nova.tertiary,
                        ),
                      ],
                    ),
                    onTap: busy ? null : () => _pickExecutor(item, space),
                  ),
              ],
            ),
            if (recent.isNotEmpty)
              NovaSection(
                header: t('最近', 'Recent'),
                surface: Nova.sheetCell,
                children: [
                  for (final entry in recent)
                    NovaTile(
                      surface: Nova.sheetCell,
                      title: scheduleWhen(entry.at, now, widget.language),
                      subtitle: Text(
                        [
                          if (entry.device != null && space.shared)
                            space.name(entry.device!, widget.language),
                          scheduleEntryStatus(
                            item,
                            entry,
                            space,
                            widget.language,
                          ),
                        ].join(' · '),
                      ),
                      onTap: entry.run == null
                          ? null
                          : () => _run(() => widget.onResult(entry.run!)),
                      trailing: _cancel(entry.run),
                    ),
                ],
              ),
            NovaSection(
              surface: Nova.sheetCell,
              children: [
                NovaSwitchRow(
                  key: const ValueKey('schedule.enabled'),
                  title: t('到点运行', 'Run on schedule'),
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
            Center(
              child: TextButton(
                key: const ValueKey('schedule.delete'),
                onPressed: busy ? null : () => _run(() => _delete(item)),
                child: Text(
                  t('删除这个定时任务', 'Delete this schedule'),
                  style: TextStyle(color: Nova.red, fontSize: 15),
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
