import 'package:flutter/widgets.dart';

import '../agent_core/agent_core_host.dart';
import '../agent_core/schedule_wake.dart';
import '../conversation/local_conversation_store.dart';
import 'reason_copy.dart';
import 'tool_step.dart' show toolLabel;

/// One user-facing notice about how a task ended.
class TaskNotice {
  const TaskNotice(this.id, this.title, this.body, {this.failed = false});
  final String id, title, body;

  /// The task did not finish (as opposed to finished or merely paused).
  final bool failed;
}

typedef TaskNoticeSink = void Function(TaskNotice notice);

bool appInForeground() =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

String _clip(String text, int max) {
  final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return flat.length <= max ? flat : '${flat.substring(0, max - 1)}…';
}

/// Same rule as the conversation list: stored title, else first request.
String taskTitle(Map<String, dynamic> row, String language) {
  final user = (row['messages'] as List? ?? [])
      .where((m) => m is Map && m['role'] == 'user')
      .firstOrNull;
  final title = row['title'] as String? ?? user?['content'] as String? ?? '';
  final clipped = _clip(title, 40);
  return clipped.isEmpty ? (language == 'zh' ? '任务' : 'Task') : clipped;
}

/// The notice for a finished task turn, or null when nobody should be told:
/// the main chat is not a task, and a stop the user asked for is not news.
TaskNotice? taskOutcomeNotice({
  required String conversationId,
  required Map<String, dynamic> conversation,
  required bool completed,
  required String? error,
  String language = 'zh',
}) {
  if (conversationId == ConversationStore.mainId || error == 'cancelled') {
    return null;
  }
  final zh = language == 'zh';
  final name = taskTitle(conversation, language);
  if (completed) {
    final reply = (conversation['messages'] as List? ?? [])
        .where(
          (m) =>
              m is Map &&
              m['role'] == 'assistant' &&
              (m['content'] as String? ?? '').trim().isNotEmpty,
        )
        .lastOrNull;
    final body = _clip(reply?['content'] as String? ?? '', 120);
    return TaskNotice(
      conversationId,
      zh ? '任务完成：$name' : 'Task done: $name',
      body.isNotEmpty
          ? body
          : (zh ? '打开 NearSide 查看结果' : 'Open NearSide to see the result'),
    );
  }
  if (error == 'background_expired') {
    return TaskNotice(
      conversationId,
      zh ? '任务已暂停：$name' : 'Task paused: $name',
      zh
          ? '系统结束了后台执行，回到 NearSide 查看进展'
          : 'The system ended background work. Open NearSide to see progress.',
    );
  }
  return TaskNotice(
    conversationId,
    zh ? '任务没完成：$name' : 'Task did not finish: $name',
    reasonCopy(error, language: language),
    failed: true,
  );
}

/// Tells the user when a task turn of [host] ends: a system notification while
/// Nova is in the background, otherwise [onForeground] decides what to show.
class TaskOutcomeNotifier {
  TaskOutcomeNotifier(
    this.host, {
    required this.onForeground,
    TaskNoticeSink? post,
    bool Function()? isForeground,
    String Function()? language,
    this.onTaskStarted,
  }) : post = post ?? _postSystem,
       isForeground = isForeground ?? appInForeground,
       language = language ?? (() => 'zh') {
    host.addListener(_changed);
  }

  final AgentCoreHost host;
  final TaskNoticeSink onForeground, post;
  final bool Function() isForeground;
  final String Function() language;

  /// A task (not the main chat) started in the foreground: one that may end
  /// with a notification, so the shell can ask for permission now.
  final VoidCallback? onTaskStarted;
  String? _running;

  static void _postSystem(TaskNotice notice) =>
      ScheduleWake.notify(notice.id, notice.title, notice.body);

  /// For an approval that waits while Nova is in the background.
  static TaskNotice approvalNotice(
    String conversationId,
    String tool,
    String language,
  ) {
    final action = toolLabel(tool, language: language);
    return language == 'zh'
        ? TaskNotice(
            conversationId,
            '任务需要你确认',
            '「$action」等你批准，两分钟内回到 NearSide 处理',
          )
        : TaskNotice(
            conversationId,
            'A task needs your approval',
            '“$action” is waiting. Open NearSide within two minutes.',
          );
  }

  void _changed() {
    if (host.busy) {
      // Cleared in the same frame busy drops, so remember it while running.
      final started = _running == null;
      _running = host.activeConversationId ?? _running;
      final id = _running;
      if (started &&
          id != null &&
          id != ConversationStore.mainId &&
          isForeground()) {
        onTaskStarted?.call();
      }
      return;
    }
    final id = _running;
    _running = null;
    // A task deleted mid-turn has nothing left to open.
    final row = id == null
        ? null
        : host.store.conversations.where((c) => c['id'] == id).firstOrNull;
    if (id == null || row == null) return;
    final notice = taskOutcomeNotice(
      conversationId: id,
      conversation: row,
      completed: host.lastTurnCompleted,
      error: host.error,
      language: language(),
    );
    if (notice == null) return;
    isForeground() ? onForeground(notice) : post(notice);
  }

  void dispose() => host.removeListener(_changed);
}
