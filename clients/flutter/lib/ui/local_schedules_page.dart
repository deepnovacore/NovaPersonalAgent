import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../agent_core/scheduled_agent_runner.dart';
import 'components.dart';
import 'scheduled_tasks_page.dart' show scheduleRuleText;
import 'theme.dart';
import 'reason_copy.dart';

/// Standalone phone-schedule screen. Set [embedded] when the Tasks tab renders
/// it in place: the host supplies the title and page chrome, so this page keeps
/// only its list and the create action.
class LocalSchedulesPage extends StatefulWidget {
  const LocalSchedulesPage({
    super.key,
    required this.runner,
    this.embedded = false,
  });
  final ScheduledAgentRunner runner;
  final bool embedded;
  @override
  State<LocalSchedulesPage> createState() => _LocalSchedulesPageState();
}

class _LocalSchedulesPageState extends State<LocalSchedulesPage> {
  String? error;
  bool busy = false;
  Future<void> _result(Map<String, dynamic> run) async {
    final text = await widget.runner.result(run['run_id']);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(run['definition']['title']),
        content: SingleChildScrollView(
          child: SelectableText(
            '${_runStatus(run['status'])}\n${humanReason(run['reason'])}\n\n$text',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) setState(() => error = null);
    } catch (e) {
      if (mounted) {
        setState(
          () => error =
              '操作未完成：${e is PlatformException
                  ? humanReason(e.message ?? e.code, fallback: '请稍后再试')
                  : e is StateError
                  ? humanReason(e.message, fallback: '请稍后再试')
                  : '请稍后再试'}',
        );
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
    if (!mounted) return;
    final input = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => _ScheduleForm(existing: existing, zone: zone),
    );
    if (input == null) return;
    final model = await widget.runner.models.read();
    // The on-device model is foreground chat only; a schedule runs unattended.
    if (model == null || model.isLocal) throw StateError('model_required');
    // Saving is the authorization, so it binds the model in use now.
    input['provider'] = '${model.endpoint}|${model.model}';
    existing == null
        ? await widget.runner.repository.create(input)
        : await widget.runner.repository.update(
            existing['id'],
            existing['revision'],
            input,
          );
  }

  Future<void> _delete(Map<String, dynamic> item) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除“${item['title']}”？'),
        content: const Text('这条规则和它的运行记录、结果都会从这台手机删除，无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (accepted == true) {
      await widget.runner.deleteSchedule(item['id'], item['revision']);
    }
  }

  String _runStatus(Object? status) => switch (status) {
    'completed' => '已执行完毕，请核对结果',
    'claimed' => '等待执行',
    'running' => '执行中',
    'waiting_approval' => '等待你确认',
    'deferred' => '回到前台后继续',
    'outcome_unknown' => '结果没有回执，我没有重试',
    'cancelled' => '已取消',
    'failed' => '未完成',
    _ => '已绑定任务',
  };

  NovaTone _runTone(Object? status) => switch (status) {
    'completed' => NovaTone.success,
    'running' || 'claimed' => NovaTone.active,
    'waiting_approval' || 'deferred' || 'outcome_unknown' => NovaTone.warning,
    'failed' => NovaTone.danger,
    _ => NovaTone.neutral,
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.runner,
    builder: (context, _) {
      final items = widget.runner.repository.items;
      final runs = widget.runner.repository.runs.reversed.toList();
      final approval = widget.runner.pendingApproval;
      final create = IconButton(
        tooltip: '新建定时任务',
        onPressed: busy ? null : () => _run(_edit),
        icon: const Icon(LucideIcons.plus),
      );
      final list = ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Text(
              '任务由这台手机负责执行。完成记录表示 Agent 已返回结果，实际效果仍需你核对。',
              style: TextStyle(
                color: Nova.secondary,
                fontSize: 13,
                height: 1.5,
              ),
            ),
          ),
          if (approval != null)
            NovaCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const NovaStatusChip('等待确认', tone: NovaTone.warning),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          approval.tool,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    approval.arguments.toString(),
                    style: TextStyle(color: Nova.secondary, fontSize: 13),
                  ),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: () => widget.runner.approve(false),
                        child: const Text('拒绝'),
                      ),
                      FilledButton(
                        onPressed: () => widget.runner.approve(true),
                        child: const Text('允许这一步'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (items.isEmpty)
            const EmptyNote(
              '还没有定时的事。比如「每天早上 8 点告诉我天气」，点右上角 + 试试。',
              icon: LucideIcons.clock,
            )
          else
            NovaSection(
              header: '规则',
              surface: Nova.sheetCell,
              children: [
                for (final item in items)
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: item['title'],
                    subtitle: Text(
                      [
                        [
                          scheduleRuleText(
                            Map<String, dynamic>.from(item['rule']),
                            'zh-CN',
                          ),
                          _permissionLabels[item['permission']] ?? '只读',
                          if ((item['missed_count'] ?? 0) > 0)
                            '错过 ${item['missed_count']} 次',
                        ].join(' · '),
                        if (item['permission_migrated'] == true)
                          '升级后已按更谨慎的权限处理，可点铅笔修改',
                      ].join('\n'),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '编辑 ${item['title']}',
                          onPressed: busy
                              ? null
                              : () => _run(() => _edit(item)),
                          icon: const Icon(LucideIcons.pencil, size: 18),
                        ),
                        IconButton(
                          tooltip: '删除 ${item['title']}',
                          onPressed: busy
                              ? null
                              : () => _run(() => _delete(item)),
                          icon: const Icon(LucideIcons.trash2, size: 18),
                        ),
                        CupertinoSwitch(
                          value: item['enabled'] == true,
                          activeTrackColor: Nova.accent,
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
                  ),
              ],
            ),
          if (runs.isNotEmpty)
            NovaSection(
              header: '运行记录',
              surface: Nova.sheetCell,
              children: [
                for (final run in runs)
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: run['definition']['title'],
                    subtitle: Text(
                      relativeTime('${run['slot']['scheduled_at']}', 'zh'),
                    ),
                    onTap: () => _run(() => _result(run)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        NovaStatusChip(
                          _runStatus(run['status']),
                          tone: _runTone(run['status']),
                        ),
                        if (!['completed', 'cancelled'].contains(run['status']))
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => _run(
                                    () => widget.runner.cancel(
                                      run['run_id'],
                                      run['control_revision'],
                                    ),
                                  ),
                            child: const Text('取消'),
                          ),
                      ],
                    ),
                  ),
              ],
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
      if (!widget.embedded) {
        return NovaPage(title: '手机定时任务', actions: [create], body: list);
      }
      // The Tasks tab supplies the page chrome; keep the list and its action.
      return Column(
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: create,
            ),
          ),
          Expanded(child: list),
        ],
      );
    },
  );
}

const _permissionLabels = {
  'read_only': '只读',
  'confirm': '每次确认',
  'auto': '自动执行',
};
const _permissionNotes = {
  'read_only': '只能读取所选范围内的内容，不会修改事项、文件，也不会运行命令。访问网页前仍会先问你；应用在后台时会暂停并通知你回到前台继续。',
  'confirm': '修改事项、写文件、运行命令和访问网页前都会先问你。应用在后台时会暂停这次任务，并通知你回到前台继续。',
  'auto':
      '所选范围内的修改事项、写文件、运行命令和访问网页都会直接执行，前台后台都不再询问（后台唤醒时不能修改本机事项）。请只在信任这项任务时选择。',
};

/// Owns the form's controllers so they outlive the dialog's exit animation.
class _ScheduleForm extends StatefulWidget {
  const _ScheduleForm({required this.existing, required this.zone});
  final Map<String, dynamic>? existing;
  final String zone;
  @override
  State<_ScheduleForm> createState() => _ScheduleFormState();
}

class _ScheduleFormState extends State<_ScheduleForm> {
  late final Map<String, dynamic>? existing = widget.existing;
  late final Map? rule = existing?['rule'] as Map?;
  late final Map? scopes = existing?['context'] as Map?;
  late final title = TextEditingController(text: existing?['title'] as String?),
      goal = TextEditingController(text: existing?['goal'] as String?),
      zone = TextEditingController(text: widget.zone),
      time = TextEditingController(text: rule?['time'] as String? ?? '09:00'),
      date = TextEditingController(
        text:
            rule?['date'] as String? ??
            DateTime.now().toIso8601String().substring(0, 10),
      );
  late var kind = rule?['kind'] as String? ?? 'daily',
      life = scopes?['life'] == true,
      web = scopes?['web'] == true,
      workspace = scopes?['workspace'] == true,
      permission = existing?['permission'] as String? ?? 'read_only';
  late final weekdays = <int>{
    ...(rule?['weekdays'] as List?)?.cast<int>() ?? const [1],
  };
  void setLocal(VoidCallback change) => setState(change);

  Map<String, dynamic> _input() => {
    'title': title.text.trim(),
    'goal': goal.text.trim(),
    'acceptance': existing?['acceptance'] ?? '说明完成的内容、依据和未完成部分，等待用户核对。',
    'context': {'life': life, 'web': web, 'workspace': workspace},
    'permission': permission,
    'rule': {
      'kind': kind,
      'timezone': zone.text.trim(),
      'time': time.text.trim(),
      if (kind == 'once') 'date': date.text.trim(),
      if (kind == 'weekly') 'weekdays': weekdays.toList()..sort(),
    },
  };

  @override
  void dispose() {
    for (final controller in [title, goal, zone, time, date]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(existing == null ? '手机定时任务' : '编辑定时任务'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('由这台手机负责。前台到时执行；后台由系统择机唤醒。错过超过 2 小时会记录为错过。'),
          TextField(
            controller: title,
            decoration: const InputDecoration(labelText: '名称'),
          ),
          TextField(
            controller: goal,
            maxLines: 3,
            decoration: const InputDecoration(labelText: '具体要做什么'),
          ),
          DropdownButton<String>(
            borderRadius: BorderRadius.circular(NovaRadius.panel),
            dropdownColor: Nova.inset,
            value: kind,
            items: const [
              DropdownMenuItem(value: 'once', child: Text('一次')),
              DropdownMenuItem(value: 'daily', child: Text('每天')),
              DropdownMenuItem(value: 'weekly', child: Text('每周')),
            ],
            onChanged: (v) => setLocal(() => kind = v!),
          ),
          if (kind == 'once')
            TextField(
              controller: date,
              decoration: const InputDecoration(labelText: '日期 YYYY-MM-DD'),
            ),
          if (kind == 'weekly')
            Wrap(
              children: [
                for (var n = 1; n <= 7; n++)
                  FilterChip(
                    label: Text('周$n'),
                    selected: weekdays.contains(n),
                    onSelected: (v) => setLocal(() {
                      v ? weekdays.add(n) : weekdays.remove(n);
                    }),
                  ),
              ],
            ),
          TextField(
            controller: time,
            decoration: const InputDecoration(labelText: '时间 HH:mm'),
          ),
          TextField(
            controller: zone,
            decoration: const InputDecoration(labelText: '时区，例如 Asia/Shanghai'),
          ),
          SwitchListTile(
            title: const Text('本机事项'),
            value: life,
            onChanged: (v) => setLocal(() => life = v),
          ),
          SwitchListTile(
            title: const Text('工作区文件与命令'),
            subtitle: const Text('只读时仅能读取文件；其余权限可改文件、装软件包、运行命令'),
            value: workspace,
            onChanged: (v) => setLocal(() => workspace = v),
          ),
          SwitchListTile(
            title: const Text('网页访问'),
            value: web,
            onChanged: (v) => setLocal(() => web = v),
          ),
          const SizedBox(height: 8),
          const Text('执行权限'),
          DropdownButton<String>(
            borderRadius: BorderRadius.circular(NovaRadius.panel),
            dropdownColor: Nova.inset,
            value: permission,
            items: [
              for (final entry in _permissionLabels.entries)
                DropdownMenuItem(value: entry.key, child: Text(entry.value)),
            ],
            onChanged: (v) => setLocal(() => permission = v!),
          ),
          Text(
            _permissionNotes[permission]!,
            style: TextStyle(
              color: permission == 'auto' ? Nova.red : Nova.secondary,
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _input()),
        child: Text(existing == null ? '授权并创建' : '保存'),
      ),
    ],
  );
}
