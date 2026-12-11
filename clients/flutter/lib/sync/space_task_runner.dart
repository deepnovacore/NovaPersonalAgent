import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../agent_core/agent_core_host.dart';
import '../agent_core/tool_registry.dart';
import '../conversation/local_conversation_store.dart';
import 'device_mention.dart';
import 'space_approvals.dart';
import 'space_tasks.dart';

// 15 §P4 on the phone: the main chat's handle on delegated tasks. The phone
// hands work to another device (above all the computer: 2026-12-04, the phone
// asks the computer only through delegation) with the `space.delegate` tool;
// a task handed to the phone runs in the foreground in a conversation of its
// own, with the chat's tools (calendar and the other phone permissions).

/// Another member device that can take a task.
typedef DelegateTarget = ({String device, String name, String kind});

/// The `space.delegate` tool of the main chat.
class SpaceDelegateSource implements ExternalToolSource {
  SpaceDelegateSource({
    required this.tasks,
    required this.targets,
    required this.conversation,
  });
  final SpaceTasks tasks;
  final List<DelegateTarget> Function() targets;

  /// The conversation the model is answering in; the result goes back there.
  final String Function() conversation;

  static const name = 'space.delegate';

  /// Board space-task-progress-1207 C: how a handed-over task is going.
  static const progressName = 'space.task_progress';

  /// Devices "@" can name: none while no task can be handed over.
  List<DelegateTarget> mentionTargets() =>
      tasks.model == null || tasks.runningHere ? const [] : targets();

  /// "@设备名 …" typed in a chat: the message and the hand-over reply are
  /// written to [store] as one exchange and the task goes to that device; the
  /// model is not asked. False when [text] names no device.
  Future<bool> handOffMention(
    ConversationStore store,
    String conversationId,
    String text,
  ) async {
    final mention = parseDeviceMention(text, mentionTargets());
    if (mention == null) return false;
    final history = [
      for (final m
          in store.conversation(conversationId)['messages'] as List? ??
              const [])
        if (m is Map &&
            (m['role'] == 'user' || m['role'] == 'assistant') &&
            m['content'] is String)
          (role: m['role'] as String, text: m['content'] as String),
    ];
    final goal = mention.goal;
    final result = await execute(name, {
      'goal': mentionGoal(goal, history),
      'title': goal.length > 40 ? goal.substring(0, 40) : goal,
      'device': mention.target.device,
    }, conversationOverride: conversationId);
    final failed = result['status'] != 'completed';
    await store.append(conversationId, {
      'role': 'user',
      'content': text.trim(),
    });
    await store.append(conversationId, {
      'role': 'assistant',
      'content': mentionReply(
        goal,
        mention.target.name,
        failed ? '${result['code'] ?? 'failed'}' : null,
      ),
      // Its steps' timeline sits under this reply (feedback 12-10).
      if (!failed && result['task'] is String) 'space_task': result['task'],
    });
    return true;
  }

  @override
  List<ToolDefinition> get definitions {
    final all = targets();
    // A task run here does not hand work on again (as on the computer).
    if (all.isEmpty || tasks.model == null || tasks.runningHere) {
      return const [];
    }
    final list = all
        .map((t) => '${t.name} (${t.kind == 'phone' ? 'phone' : 'computer'})')
        .join(', ');
    return [
      ToolDefinition(
        name,
        'write',
        false,
        {
          'type': 'object',
          'properties': {
            'goal': {
              'type': 'string',
              'description':
                  'The complete, already confirmed task; the other device does not re-plan it.',
            },
            'acceptance': {
              'type': 'array',
              'items': {'type': 'string'},
            },
            'title': {
              'type': 'string',
              'description': 'A short name for the task card.',
            },
            'device': {
              'type': 'string',
              'enum': [for (final t in all) t.name],
            },
          },
          'required': ['goal'],
          'additionalProperties': false,
        },
        description:
            'Hand a task to another of the user\'s devices; that device\'s own assistant runs it and the result comes back to this conversation later (do not wait for it). Use it for anything that needs the computer: coding, running commands, files and projects there, long jobs. Never for something to happen at a set time or again and again (every day at 7:30, each Friday): create that here as a scheduled task instead. If the device is offline the task waits until it comes online (24 hours at most). Devices: $list.',
      ),
      const ToolDefinition(
        progressName,
        'read',
        false,
        {
          'type': 'object',
          'properties': {
            'task': {
              'type': 'string',
              'description':
                  'The task id from space.delegate; omit for the most recent one.',
            },
          },
          'additionalProperties': false,
        },
        description:
            'How a task this conversation handed to another of the user\'s devices is going: its state and the latest steps, asked of that device now. Without `task` it looks at the most recent unfinished one. When the device cannot be reached only the state is known: say so plainly and do not guess the progress. `live: false` means the device runs an older version that cannot report live progress: say so, and any `steps` then are older ones it reported earlier. Mention which device answered.',
      ),
    ];
  }

  /// The named task, or the most recent unfinished one of [conversationId],
  /// with its state and the steps asked of its executor (board C).
  Future<Map<String, dynamic>> _progress(
    Object? task,
    String conversationId,
  ) async {
    const active = {
      TaskCardState.waiting,
      TaskCardState.confirm,
      TaskCardState.running,
      TaskCardState.unknown,
    };
    final card = tasks
        .cards()
        .where(
          (c) =>
              c.conversation == conversationId &&
              (task is String ? c.task == task : active.contains(c.state)),
        )
        .lastOrNull;
    if (card == null) return {'status': 'failed', 'code': 'not_found'};
    final device =
        targets().where((t) => t.device == card.executor).firstOrNull?.name ??
        card.executor;
    final base = <String, dynamic>{
      'status': 'completed',
      'task': card.task,
      'title': card.title,
      'device': device,
      'state': card.state.name,
      if (card.since != null) 'since': card.since,
    };
    if (card.state != TaskCardState.running &&
        card.state != TaskCardState.unknown) {
      return base;
    }
    final got = await tasks.progress(card);
    final unsupported = got?.unsupported ?? false;
    return {
      ...base,
      'reachable': got != null,
      // An older executor is there but cannot report live steps: the
      // assistant says so instead of "unreachable".
      if (unsupported) 'live': false,
      if (got != null && (!unsupported || got.steps.isNotEmpty))
        'steps': [for (final s in got.steps) s.toJson()],
    };
  }

  @override
  Future<Map<String, dynamic>> execute(
    String tool,
    Map<String, dynamic> arguments, {
    String? conversationOverride,
  }) async {
    if (tool == progressName) {
      return _progress(
        arguments['task'],
        conversationOverride ?? conversation(),
      );
    }
    final goal = arguments['goal'];
    if (tasks.runningHere) return {'status': 'failed', 'code': 'not_allowed'};
    if (tool != name || goal is! String || goal.trim().isEmpty) {
      return {'status': 'failed', 'code': 'invalid_params'};
    }
    final all = targets(), device = arguments['device'];
    final target = device is String
        // A device id wins over a display name that happens to equal it.
        ? all.where((t) => t.device == device).firstOrNull ??
              all.where((t) => t.name == device).firstOrNull
        : all.where((t) => t.kind == 'desktop').firstOrNull ?? all.firstOrNull;
    if (target == null) return {'status': 'failed', 'code': 'device_not_found'};
    final acceptance = arguments['acceptance'];
    try {
      final task = tasks.create(
        goal: goal,
        acceptance: acceptance is List
            ? [
                for (final a in acceptance)
                  if (a is String) a,
              ]
            : const [],
        title: arguments['title'] is String
            ? arguments['title'] as String
            : null,
        conversation: conversationOverride ?? conversation(),
        executor: target.device,
      );
      return {
        'status': 'completed',
        'task': task,
        'device': target.name,
        'message':
            'Handed over. The task card shows its progress; the result will arrive in this conversation. Do not wait for it.',
      };
    } on StateError catch (e) {
      return {'status': 'failed', 'code': e.message};
    }
  }
}

/// The confirmed task as the run's first message: no re-planning (Q17).
String phoneTaskPrompt(TaskSpec spec) {
  final acceptance = spec.acceptance.isEmpty
      ? ''
      : '\n\n验收标准：\n${spec.acceptance.map((a) => '- $a').join('\n')}';
  return '${spec.goal}$acceptance\n\n这是用户在另一台设备上交给这台手机的任务，已经确认过，不要重新规划，也不要等用户回复。做完后写清结果；被拒绝的操作或结果不明的操作不算完成。';
}

/// Runs a task handed to the phone with the main chat's agent, in a new
/// conversation, only in the foreground (15 §P4).
class PhoneTaskExecutor implements TaskExecutor {
  PhoneTaskExecutor({
    required this.host,
    required this.foreground,
    this.language,
  });
  final AgentCoreHost? Function() host;
  final bool Function() foreground;
  final Future<String> Function()? language;

  bool get canRun {
    final h = host();
    return h != null && !h.busy && foreground();
  }

  @override
  Future<TaskRunResult> run({
    required String task,
    required TaskSpec spec,
    required Future<void> cancelled,
    required Future<bool> Function(ApprovalAsk ask, bool critical) approve,
    required void Function(TaskStep step) progress,
  }) async {
    final h = host();
    if (h == null || h.busy) throw StateError('agent_unavailable');
    var stopped = false, sending = false;
    ApprovalReleased? released;
    unawaited(
      cancelled.then((_) {
        stopped = true;
        if (sending) h.cancel();
      }),
    );
    final id = await h.store.create();
    await h.store.setAutoTitle(id, spec.title);
    final registry = h.tools?.registry;
    final lang = await language?.call();
    if (stopped) throw StateError('cancelled');
    // The person may have started a turn meanwhile; `send` would then return
    // without running ours. Checked and sent in the same synchronous step.
    if (h.busy) throw StateError('agent_unavailable');
    var steps = 0;
    registry
      ?..delegatedRun = true
      ..onDelegatedStep = (tool, args) {
        final index = steps++;
        progress(phoneStep(tool, args, index: index));
        return (result) => progress(
          phoneStep(
            tool,
            args,
            index: index,
            status: phoneStepFailed(result) ? 'failed' : 'done',
          ),
        );
      };
    sending = true;
    try {
      await h.send(
        id,
        phoneTaskPrompt(spec),
        language: lang,
        userAuthored: false,
        approve: (offer) async {
          try {
            return await approve((
              summary: _summary(offer.tool),
              title: spec.title,
              detail: _detail(offer.arguments),
            ), offer.alwaysConfirm || _critical(offer.tool, offer.arguments));
          } on ApprovalReleased catch (e) {
            released = e;
            h.cancel();
            return false;
          }
        },
      );
    } finally {
      sending = false;
      registry
        ?..delegatedRun = false
        ..onDelegatedStep = null;
    }
    if (released != null) throw released!;
    if (stopped) throw StateError('cancelled');
    final messages = h.store.conversation(id)['messages'] as List? ?? const [];
    final reply =
        messages.lastWhere(
              (m) => m is Map && m['role'] == 'assistant',
              orElse: () => const {},
            )['content']
            as String? ??
        '';
    return h.lastTurnCompleted && h.error == null
        ? (status: 'done', text: reply)
        : (status: 'failed', text: reply.isNotEmpty ? reply : h.error ?? '');
  }

  static String _summary(String tool) => summary(tool);

  /// What a tool does, in the words of approval cards and steps.
  static String summary(String tool) => switch (tool.split('.').first) {
    'calendar' => '修改日历',
    'reminders' => '修改提醒事项',
    'life' => '修改待办',
    'file' => '修改文件',
    'shell' => '运行命令',
    'web' => '访问网页',
    _ => '执行操作',
  };

  static String _detail(Map<String, dynamic> args) {
    final text = jsonEncode(args);
    return text.length > 2000 ? text.substring(0, 2000) : text;
  }

  /// Q16 critical operations, which an approval for the whole task never
  /// covers: deleting, forgetting and paying, calling someone or handing
  /// work to another device, and shell commands that delete files, escalate
  /// privileges or rewrite git history (as on the computer). Everything
  /// else a command does, inline code and pipes included, is covered once
  /// the user allows the whole task. Connector writes that always confirm
  /// are added by the caller.
  @visibleForTesting
  static bool critical(String tool, Map<String, dynamic> args) =>
      _critical(tool, args);
  static bool _critical(String tool, Map<String, dynamic> args) =>
      tool.contains('delete') ||
      tool.contains('forget') ||
      tool.contains('remove') ||
      tool.contains('pay') ||
      tool.contains('purchase') ||
      const {'phone.call', 'device.run_task'}.contains(tool) ||
      // Resuming a rule wakes whatever permission it was saved with.
      tool == 'schedule.set_enabled' && args['enabled'] != false ||
      tool == 'shell.execute' &&
          (args['command'] is! String ||
              _destructive.hasMatch(args['command'] as String) ||
              gitRewritesHistory(args['command'] as String));

  /// Better to ask once too often (decided 12-09): a command that mentions
  /// git anywhere, together with `clean`, `reset … --hard`, `commit --amend`, a rebase or `push` with a
  /// force flag or `+ref`, is critical, however it is quoted, nested or
  /// continued. Mirrors the runtime's `gitRewritesHistory`.
  @visibleForTesting
  static bool gitRewritesHistory(String command) {
    bool has(String pattern) =>
        RegExp(pattern, caseSensitive: false).hasMatch(command);
    if (!has(r'\bgit(\.exe)?\b')) return false;
    return has(r'\bclean\b') ||
        has(r'\breset\b') && has(r'--hard\b') ||
        has(
          r'\bcommit\b[^\n]*--amend\b|\b(rebase|filter-branch|filter-repo)\b',
        ) ||
        has(r'\bpush\b') &&
            has(r'''(^|\s)(-[a-z]*f[a-z]*|--force\S*|\+\S+)(?=\s|$|["'])''');
  }

  // A quote before a name still counts (`bash -c "rm -rf x"`, `'rm' x`), so
  // a quoted word in plain text can ask once too: safer than missing one.
  static final _destructive = RegExp(
    r'''(^|[\s;&|(/`"'])(rm|rmdir|unlink|shred|mkfs|dd|sudo|su|doas)["']?(\s|$)'''
    r'|\bfind\s.*\s-delete\b',
    caseSensitive: false,
  );
}

/// One step of a phone run as its creator sees it live (its timeline). A
/// read shows only which tool ran: its arguments (a memory query, a profile
/// lookup) stay on this phone; a write shows the command or path its
/// approval card already shows, as [TaskStep.detail] too. [index] is the
/// step's place in the run, so its [status] later replaces the running one.
TaskStep phoneStep(
  ToolDefinition tool,
  Map<String, dynamic> args, {
  int? index,
  String status = 'running',
}) {
  final wire = tool.name.replaceAll('.', '_');
  if (tool.risk == 'read') {
    return TaskStep(
      '查看（${tool.name}）',
      tool: wire,
      status: status,
      index: index,
    );
  }
  final what = PhoneTaskExecutor.summary(tool.name);
  final detail = [args['command'], args['path']]
      .whereType<String>()
      .map((d) => d.replaceAll(RegExp(r'\s+'), ' ').trim())
      .where((d) => d.isNotEmpty)
      .firstOrNull;
  final text = detail == null ? '$what（${tool.name}）' : '$what：$detail';
  return TaskStep(
    text.length > 200 ? text.substring(0, 200) : text,
    tool: wire,
    status: status,
    index: index,
    detail: detail == null || detail.length <= 500
        ? detail
        : detail.substring(0, 500),
  );
}

/// Whether a phone step's result says it did not do what it was asked:
/// none at all (it threw), refused, denied, cancelled, failed or unknown, or
/// a command that exited non-zero.
bool phoneStepFailed(Map<String, dynamic>? result) {
  if (result == null) return true;
  // The runner wraps a tool's own output in `data`: a command that exited
  // non-zero or a tool that reported failure there failed too.
  bool failed(Map r) {
    final status = r['status'];
    if (status is String && status != 'completed' && status != 'running') {
      return true;
    }
    final exit = r['exit_code'];
    return exit is num && exit != 0 || r['error'] != null;
  }

  final data = result['data'];
  return failed(result) || data is Map && failed(data);
}

/// Puts a finished task's result into the conversation it came from, once.
Future<void> deliverTaskResult(
  ConversationStore store,
  TaskResultMessage message,
) async {
  final row = store.conversations
      .where((c) => c['id'] == message.conversation)
      .firstOrNull;
  if (row == null) return;
  final messages = row['messages'] as List? ?? const [];
  if (messages.any((m) => m is Map && m['id'] == message.id)) return;
  await store.append(message.conversation, {
    'id': message.id,
    'role': 'assistant',
    'content': message.text,
    'proactive': {
      'v': 1,
      'kind': 'task_result',
      'source': {'type': 'space_task', 'id': message.task},
      'admission': 'exempt',
      'urgency': 'low',
    },
  }, external: true);
}

/// `delivered` kept beside the Space's files: the last 2000 task ids.
/// [open] points it at the bound Space's directory.
class FileDeliveredTasks implements DeliveredTasks {
  File? _file;
  final _ids = <String>[];
  final _set = <String>{};

  void open(File? file) {
    if (file?.path == _file?.path) return;
    _file = file;
    _ids.clear();
    _set.clear();
    if (file == null) return;
    try {
      final saved = jsonDecode(file.readAsStringSync());
      if (saved is List) _ids.addAll(saved.whereType<String>());
    } catch (_) {}
    _set.addAll(_ids);
  }

  @override
  bool has(String task) => _set.contains(task);

  @override
  void add(String task) {
    if (!_set.add(task)) return;
    _ids.add(task);
    if (_ids.length > 2000) {
      _set.removeAll(_ids.sublist(0, _ids.length - 2000));
      _ids.removeRange(0, _ids.length - 2000);
    }
    final file = _file;
    if (file == null) return;
    try {
      final tmp = File('${file.path}.tmp')..writeAsStringSync(jsonEncode(_ids));
      tmp.renameSync(file.path);
    } catch (_) {
      // Delivered again after a restart at worst; its id keeps the
      // conversation from holding two.
    }
  }
}

/// [ParkedTasks] in a file of the Space directory, written through.
class FileParkedTasks implements ParkedTasks {
  File? _file;
  final _map = <String, String>{};

  void open(File? file) {
    if (file?.path == _file?.path) return;
    _file = file;
    _map.clear();
    if (file == null) return;
    try {
      final saved = jsonDecode(file.readAsStringSync());
      if (saved is Map) {
        for (final e in saved.entries) {
          if (e.key is String && e.value is String) _map[e.key] = e.value;
        }
      }
    } catch (_) {}
  }

  @override
  String? operator [](String task) => _map[task];

  @override
  void operator []=(String task, String approval) {
    if (_map[task] == approval) return;
    _map[task] = approval;
    _save();
  }

  @override
  void remove(String task) {
    if (_map.remove(task) != null) _save();
  }

  void _save() {
    final file = _file;
    if (file == null) return;
    try {
      final tmp = File('${file.path}.tmp')..writeAsStringSync(jsonEncode(_map));
      tmp.renameSync(file.path);
    } catch (_) {
      // Lost on a restart at worst: the task then reads as interrupted.
    }
  }
}
