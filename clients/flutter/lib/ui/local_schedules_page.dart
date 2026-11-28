import 'package:flutter/cupertino.dart'
    show
        CupertinoButton,
        CupertinoDatePicker,
        CupertinoDatePickerMode,
        CupertinoSlidingSegmentedControl,
        CupertinoSwitch,
        showCupertinoModalPopup;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../agent_core/schedule_tools.dart' show scheduleDefaultAcceptance;
import '../agent_core/scheduled_agent_runner.dart';
import 'components.dart';
import 'scheduled_tasks_page.dart' show scheduleRuleText;
import 'theme.dart';
import 'reason_copy.dart';

/// Things to say in chat to set a schedule up, offered as a tap each.
List<(IconData, String)> scheduleExamples(String language) => language == 'zh'
    ? const [
        (LucideIcons.sun, '每天早上 8 点，跟我说今天的日程和天气'),
        (LucideIcons.notebookPen, '每周五 17:00，帮我整理这周做了什么'),
        (LucideIcons.bell, '明天上午 10 点提醒我交报销'),
        (LucideIcons.newspaper, '每天晚上 9 点，挑几条值得读的 AI 新闻'),
      ]
    : const [
        (
          LucideIcons.sun,
          'Every morning at 8, tell me today’s plans and weather',
        ),
        (
          LucideIcons.notebookPen,
          'Every Friday at 17:00, sum up what I did this week',
        ),
        (LucideIcons.bell, 'Tomorrow at 10 am, remind me to file my expenses'),
        (
          LucideIcons.newspaper,
          'Every evening at 9, pick a few AI stories worth reading',
        ),
      ];

/// Standalone phone-schedule screen. Set [embedded] when the Tasks tab renders
/// it in place: the host supplies the title and page chrome, so this page keeps
/// only its list.
///
/// Schedules are made by saying so in chat: [onAsk] starts a chat with one of
/// [scheduleExamples] written in the composer, not sent. The form behind
/// "手动添加" stays for setting one up by hand.
class LocalSchedulesPage extends StatefulWidget {
  const LocalSchedulesPage({
    super.key,
    required this.runner,
    this.embedded = false,
    this.onAsk,
    this.language = 'zh',
  });
  final ScheduledAgentRunner runner;
  final bool embedded;
  final ValueChanged<String>? onAsk;
  final String language;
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
    final input = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (context) => _ScheduleForm(existing: existing, zone: zone),
      ),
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
      final ask = widget.onAsk;
      final examples = ask == null
          ? null
          : NovaSection(
              key: const ValueKey('schedule.examples'),
              header: widget.language == 'zh'
                  ? '在对话里说一句就行'
                  : 'Just say it in chat',
              surface: Nova.sheetCell,
              children: [
                for (final (icon, text) in scheduleExamples(widget.language))
                  NovaTile(
                    key: ValueKey('schedule.example:$text'),
                    surface: Nova.sheetCell,
                    leading: Icon(icon, size: 20, color: Nova.secondary),
                    title: text,
                    trailing: Icon(
                      LucideIcons.messageCirclePlus,
                      size: 18,
                      color: Nova.accent,
                    ),
                    onTap: () => ask(text),
                  ),
              ],
            );
      final list = ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Text(
              '说好什么时候、做什么，到点由这台手机去做。做完会通知你，结果请核对。',
              style: TextStyle(
                color: Nova.secondary,
                fontSize: 13,
                height: 1.5,
              ),
            ),
          ),
          if (items.isEmpty) ?examples,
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
          if (items.isEmpty && examples == null)
            const EmptyNote('还没有定时的事。', icon: LucideIcons.clock)
          else if (items.isNotEmpty)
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
                          _permissionLabels[item['permission']] ?? '只看不改',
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
          if (items.isNotEmpty) ?examples,
          Center(
            child: TextButton(
              key: const ValueKey('schedule.manual'),
              onPressed: busy ? null : () => _run(_edit),
              child: Text(
                '手动添加',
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
      return widget.embedded ? list : NovaPage(title: '手机定时任务', body: list);
    },
  );
}

const _permissionLabels = {
  'read_only': '只看不改',
  'confirm': '改动前先问我',
  'auto': '直接执行',
};
const _permissionHints = {
  'read_only': '只读取所选内容，不改动任何东西',
  'confirm': '修改、写文件、运行命令前先问你',
  'auto': '所选范围内直接执行，不再询问',
};
const _permissionNotes = {
  'read_only': '只能读取所选范围内的内容，不会修改事项、文件，也不会运行命令。访问网页前仍会先问你；应用在后台时会暂停并通知你回到前台继续。',
  'confirm': '修改事项、写文件、运行命令和访问网页前都会先问你。应用在后台时会暂停这次任务，并通知你回到前台继续。',
  'auto':
      '所选范围内的修改事项、写文件、运行命令和访问网页都会直接执行，前台后台都不再询问（后台唤醒时不能修改本机事项）。请只在信任这项任务时选择。',
};
const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

String _two(int value) => value.toString().padLeft(2, '0');
String _day(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

/// A schedule set up by hand, as a page of groups: what to do, when, what
/// it may use and how far it may go. Returns the repository input.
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
      zone = TextEditingController(text: widget.zone);
  late var kind = rule?['kind'] as String? ?? 'daily',
      time = rule?['time'] as String? ?? '09:00',
      date =
          rule?['date'] as String? ??
          _day(DateTime.now().add(const Duration(days: 1))),
      life = scopes?['life'] == true,
      web = scopes?['web'] == true,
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
    'context': {'life': life, 'web': web, 'workspace': workspace},
    'permission': permission,
    'rule': {
      'kind': kind,
      'timezone': zone.text.trim(),
      'time': time,
      if (kind == 'once') 'date': date,
      if (kind == 'weekly') 'weekdays': weekdays.toList()..sort(),
    },
  };

  /// An iOS wheel in a bottom sheet; the value changes only on 完成.
  Future<DateTime?> _wheel(CupertinoDatePickerMode mode, DateTime initial) {
    var picked = initial;
    return showCupertinoModalPopup<DateTime>(
      context: context,
      builder: (context) => Container(
        height: 300,
        color: Nova.sheet,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  CupertinoButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  CupertinoButton(
                    key: const ValueKey('schedule.wheel.done'),
                    onPressed: () => Navigator.pop(context, picked),
                    child: const Text('完成'),
                  ),
                ],
              ),
              Expanded(
                child: CupertinoDatePicker(
                  mode: mode,
                  use24hFormat: true,
                  initialDateTime: initial,
                  minimumDate: mode == CupertinoDatePickerMode.date
                      ? DateUtils.dateOnly(DateTime.now())
                      : null,
                  onDateTimeChanged: (value) => picked = value,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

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
    appBar: AppBar(
      backgroundColor: Nova.sheet,
      centerTitle: true,
      leadingWidth: 76,
      leading: TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      title: Text(
        existing == null ? '新的定时任务' : '编辑定时任务',
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      ),
      actions: [
        TextButton(
          key: const ValueKey('schedule.save'),
          onPressed: _ready ? () => Navigator.pop(context, _input()) : null,
          child: Text(
            existing == null ? '创建' : '保存',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: 4),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 40),
      children: [
        NovaSection(
          header: '做什么',
          surface: Nova.sheetCell,
          children: [
            _field(title, '名称', hint: '比如：早间简报'),
            _field(goal, '具体要做什么', hint: '比如：看看今天的日程和天气，用三句话告诉我', lines: 3),
          ],
        ),
        NovaSection(
          header: '什么时候',
          footer: '在前台时到点就做；在后台由系统择机唤醒，晚了 2 小时以上记为错过。',
          surface: Nova.sheetCell,
          children: [
            Container(
              color: Nova.sheetCell,
              padding: const EdgeInsets.all(10),
              child: CupertinoSlidingSegmentedControl<String>(
                key: const ValueKey('schedule.kind'),
                groupValue: kind,
                children: const {
                  'once': Text('一次'),
                  'daily': Text('每天'),
                  'weekly': Text('每周'),
                },
                onValueChanged: (value) => setState(() => kind = value ?? kind),
              ),
            ),
            if (kind == 'once')
              NovaTile(
                key: const ValueKey('schedule.date'),
                surface: Nova.sheetCell,
                title: '日期',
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
                        label: Text(_weekdays[n - 1]),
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
              title: '时间',
              trailing: _value(time),
              onTap: _pickTime,
            ),
            NovaTile(
              key: const ValueKey('schedule.zone'),
              surface: Nova.sheetCell,
              title: '时区',
              trailing: _value(zone.text),
              onTap: () => setState(() => _zoneOpen = !_zoneOpen),
            ),
            if (_zoneOpen) _field(zone, '时区，例如 Asia/Shanghai'),
          ],
        ),
        NovaSection(
          header: '允许它用',
          surface: Nova.sheetCell,
          children: [
            NovaSwitchRow(
              surface: Nova.sheetCell,
              title: '本机事项',
              subtitle: '读你的待办、想法和目标',
              value: life,
              onChanged: (v) => setState(() => life = v),
            ),
            NovaSwitchRow(
              surface: Nova.sheetCell,
              title: '网页',
              subtitle: '打开网页查资料',
              value: web,
              onChanged: (v) => setState(() => web = v),
            ),
            NovaSwitchRow(
              surface: Nova.sheetCell,
              title: '工作区文件与命令',
              subtitle: '只看不改时仅能读文件；其余可改文件、装软件包、运行命令',
              value: workspace,
              onChanged: (v) => setState(() => workspace = v),
            ),
          ],
        ),
        NovaSection(
          header: '它能做到哪一步',
          surface: Nova.sheetCell,
          children: [
            for (final MapEntry(:key, :value) in _permissionLabels.entries)
              NovaTile(
                key: ValueKey('schedule.permission.$key'),
                surface: Nova.sheetCell,
                title: value,
                subtitle: Text(_permissionHints[key]!),
                trailing: permission == key
                    ? Icon(LucideIcons.check, size: 20, color: Nova.accent)
                    : null,
                onTap: () => setState(() => permission = key),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 0, 32, 0),
          child: Text(
            _permissionNotes[permission]!,
            style: TextStyle(
              color: permission == 'auto' ? Nova.red : Nova.secondary,
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ),
      ],
    ),
  );
}
