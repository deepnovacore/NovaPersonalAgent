import '../conversation/local_chat_panel.dart';
import '../agent_core/model_settings.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'components.dart';
import 'local_task_request.dart';
import 'glass.dart';
import 'theme.dart';
import 'reason_copy.dart';
import '../agent/local_agent.dart';
import '../agent/task_todo_completion.dart';
import '../personal/local_life.dart';

/// User-facing task phase; an unknown phase never leaks its internal key.
String _phaseText(Object? phase) =>
    const {
      'running': '执行中',
      'waiting_approval': '等待批准',
      'verifying': '等你确认',
      'completed': '已完成',
      'cancelled': '已停止',
      'interrupted': '已暂停',
    }[phase] ??
    '处理中';

TextStyle get _titleStyle => TextStyle(
  color: Nova.text,
  fontSize: 16,
  fontWeight: FontWeight.w600,
  height: 1.3,
);
TextStyle get _metaStyle =>
    TextStyle(color: Nova.secondary, fontSize: 13, height: 1.4);

NovaTone _phaseTone(Object? phase) => switch (phase) {
  'running' => NovaTone.active,
  'completed' => NovaTone.success,
  'waiting_approval' || 'verifying' || 'interrupted' => NovaTone.warning,
  _ => NovaTone.neutral,
};

class LocalTasksPage extends StatefulWidget {
  const LocalTasksPage({
    super.key,
    this.agent = const NativeLocalAgent(),
    this.life,
    this.language = 'zh',
  });
  final String language;
  final LocalAgent agent;
  final LocalLife? life;
  @override
  State<LocalTasksPage> createState() => _LocalTasksPageState();
}

class _LocalTasksPageState extends State<LocalTasksPage>
    with WidgetsBindingObserver {
  List<dynamic> tasks = [];
  Map<String, dynamic> capabilities = {};
  String? error;
  Timer? timer;
  bool refreshing = false, foreground = true;
  final Map<String, String> todoErrors = {};
  final Set<String> completedTodos = {};
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
    timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (foreground) unawaited(_refresh());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) unawaited(_refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _refresh() async {
    if (refreshing) return;
    refreshing = true;
    try {
      final caps = await widget.agent.call('capabilities') as Map;
      final rows = await widget.agent.call('tasks') as List;
      for (final task in rows) {
        if (widget.life == null ||
            task['phase'] != 'completed' ||
            task['todo_ref'] == null ||
            completedTodos.contains(task['id']) ||
            todoErrors.containsKey(task['id'])) {
          continue;
        }
        try {
          await completeTaskTodo(widget.life!, task as Map);
          completedTodos.add(task['id']);
        } catch (_) {
          todoErrors[task['id']] = '任务已完成，但关联待办已修改或正在解决同步冲突。请在待办页核对，未覆盖新版本。';
        }
      }
      if (mounted) {
        setState(() {
          capabilities = Map<String, dynamic>.from(caps);
          // Native Android overlays own approval. Keep our own target screen
          // stable so displaying a proposal cannot invalidate its observation.
          tasks = rows.map((row) {
            if (caps['platform'] == 'android' &&
                caps['host_package'] != null &&
                row['target_package'] == caps['host_package'] &&
                row['phase'] == 'waiting_approval') {
              return Map<String, dynamic>.from(row as Map)
                ..['phase'] = 'running'
                ..remove('proposal');
            }
            return row;
          }).toList();
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      refreshing = false;
    }
  }

  Future<void> _command(String method, Map<String, dynamic> args) async {
    try {
      final result = await widget.agent.call(method, args);
      if (method == 'approve' && result?['accepted'] != true) {
        throw StateError('这项审批已失效，请查看最新任务状态。');
      }
      if (mounted) setState(() => error = null);
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _settings() async {
    try {
      await showLocalModelSettings(
        context,
        ModelSettings(native: widget.agent),
        language: widget.language,
      );
      await _refresh();
    } catch (_) {
      if (mounted) {
        setState(
          () => error = widget.language == 'zh'
              ? '无法读取模型设置'
              : 'Could not read the model settings',
        );
      }
    }
  }

  bool get _canDelegate =>
      capabilities['model_configured'] == true &&
      (capabilities['accessibility'] == true ||
          capabilities['platform'] == 'ios');

  Future<void> _newTask() async {
    try {
      final value = await requestLocalTask(
        context,
        agent: widget.agent,
        life: widget.life,
      );
      if (value != null) await _command('run', value);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Nova.page,
    appBar: AppBar(
      title: Text(widget.language == 'zh' ? '执行记录' : 'Activity'),
      centerTitle: true,
      actions: [
        IconButton(
          tooltip: widget.language == 'zh' ? '模型设置' : 'Model settings',
          onPressed: _settings,
          icon: const Icon(LucideIcons.settings2),
        ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.only(top: 8),
      children: [
        if (capabilities['platform'] == 'android' &&
            capabilities['accessibility'] != true)
          NovaSection(
            children: [
              NovaTile(
                leading: NovaIconTile(LucideIcons.hand, color: Nova.amber),
                title: '需要开启 Nova 无障碍服务',
                trailing: TextButton(
                  onPressed: () => _command('accessibilitySettings', {}),
                  child: const Text('去设置'),
                ),
              ),
            ],
          ),
        if (capabilities['model_configured'] != true)
          const NovaNotice('请先在模型设置中配置服务。', tone: NovaTone.warning),
        if (error != null) NovaNotice(error!),
        if (tasks.isEmpty)
          const EmptyNote(
            '交给我在手机上办的事会出现在这里，做完等你过目。',
            icon: LucideIcons.badgeCheck,
          ),
        for (final task in tasks)
          NovaCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(task['goal'] as String, style: _titleStyle),
                    ),
                    const SizedBox(width: 8),
                    NovaStatusChip(
                      _phaseText(task['phase']),
                      tone: _phaseTone(task['phase']),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text('完成标准：${task['acceptance']}', style: _metaStyle),
                if (task['phase'] == 'interrupted' &&
                    hasReasonCopy(task['reason'] ?? task['cause']) &&
                    reasonCopy(task['reason'] ?? task['cause']) !=
                        humanReason(task['summary'])) ...[
                  const SizedBox(height: 4),
                  Text(
                    reasonCopy(task['reason'] ?? task['cause']),
                    style: _metaStyle,
                  ),
                ],
                if (task['summary'] != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${task['phase'] == 'verifying' ? '等你确认：' : ''}${humanReason(task['summary'])}',
                    style: _metaStyle,
                  ),
                ],
                if (task['evidence'] is String &&
                    (task['evidence'] as String).trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '依据：${humanReason(task['evidence'])}',
                    style: _metaStyle,
                  ),
                ],
                if (task['todo_ref'] != null) ...[
                  const SizedBox(height: 4),
                  Text('核验完成后更新关联待办；待办有新修改时会提示你核对。', style: _metaStyle),
                ],
                if (todoErrors[task['id']] != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    todoErrors[task['id']]!,
                    style: TextStyle(color: Nova.amber, fontSize: 13),
                  ),
                ],
                if (task['proposal'] != null) ...[
                  const SizedBox(height: 8),
                  Text('拟执行：${task['proposal']['summary']}'),
                  SelectableText(
                    '${task['proposal']['action']}',
                    style: _metaStyle,
                  ),
                  if (capabilities['platform'] == 'ios')
                    Wrap(
                      children: [
                        TextButton(
                          onPressed: () => _command('approve', {
                            'id': task['id'],
                            'proposal_id': task['proposal']['id'],
                            'allow': false,
                          }),
                          child: const Text('拒绝'),
                        ),
                        FilledButton(
                          onPressed: () => _command('approve', {
                            'id': task['id'],
                            'proposal_id': task['proposal']['id'],
                            'allow': true,
                          }),
                          child: const Text('批准此操作'),
                        ),
                      ],
                    )
                  else
                    Text(
                      '可在目标 App 上的 Nova 提示中批准；回到任务页面会使原界面审批失效。',
                      style: _metaStyle,
                    ),
                ],
                if (task['phase'] == 'verifying')
                  TextButton(
                    onPressed: () => _command('verify', {'id': task['id']}),
                    child: const Text('对，已完成'),
                  ),
                if ([
                  'running',
                  'waiting_approval',
                  'verifying',
                ].contains(task['phase']))
                  TextButton(
                    onPressed: () => _command('stop', {'id': task['id']}),
                    child: const Text('停止任务'),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 80),
      ],
    ),
    floatingActionButton: NovaGlass(
      fallback: const BoxDecoration(),
      tint: _canDelegate ? Nova.accent : Nova.accent.withValues(alpha: .25),
      child: FloatingActionButton.extended(
        onPressed: _canDelegate ? _newTask : null,
        // On glass the tint is the glass's own colour.
        backgroundColor: novaGlassAvailable ? Colors.transparent : null,
        shape: novaGlassAvailable ? const StadiumBorder() : null,
        label: const Text('委托任务'),
        icon: const Icon(LucideIcons.plus),
      ),
    ),
  );
}
