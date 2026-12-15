import '../sync/space_tasks.dart';
import 'tool_step.dart';

/// How a delegated task stands, for its steps' timeline: still going, or how
/// it ended.
enum TaskTimelineEnd { running, done, unknown, stopped }

/// A delegated task's steps (`task.progress`) in the vocabulary of the chat
/// timeline (feedback 12-10), like `phone_tool_steps.dart` for phone runs.
/// `tool` -> [ToolStep.name], `status` -> [ToolStep.status], a short place
/// (a file's name, the program a command starts) -> [ToolStep.target], and
/// the raw command or path -> [ToolStep.reasoning], shown when the row is
/// tapped. A step from an executor older than 12-10 carries only its line
/// ("运行命令：npm install"): its words before "：" become the row, the rest
/// its detail. A step still marked running in a task that ended reads as the
/// task ended: done, or unknown.
List<ToolStep> taskStepsToToolSteps(
  List<TaskStep> steps, {
  required TaskTimelineEnd end,
  String language = 'zh',
}) => [
  for (final (i, step) in steps.indexed)
    _toolStep(step, last: i == steps.length - 1, end: end, language: language),
];

/// What the model said before each step (board task-narration-1213 B), by
/// place: a paragraph above the steps from there on.
List<String?> taskStepLeads(List<TaskStep> steps) => [
  for (final step in steps) step.narration,
];

ToolStep _toolStep(
  TaskStep step, {
  required bool last,
  required TaskTimelineEnd end,
  required String language,
}) {
  final cut = step.text.indexOf('：');
  final head = cut > 0 ? step.text.substring(0, cut).trim() : step.text.trim();
  final tail = cut > 0 ? step.text.substring(cut + 1).trim() : '';
  final tool = step.tool;
  final detail = step.detail ?? (tool == null && tail.isNotEmpty ? tail : null);
  final generic = tool == null || toolLabel(tool) == toolLabel('');
  final status = switch (step.status) {
    'done' => 'completed',
    'failed' => switch (step.reason) {
      'timeout' => 'timed_out',
      'denied' => 'denied',
      'cancelled' => 'cancelled',
      'unknown' => 'outcome_unknown',
      _ => 'failed',
    },
    'running' => _unfinished(end),
    // An older executor says nothing of a step's status: each one before
    // the last is over; the last runs while the task does.
    _ => last ? _unfinished(end) : 'completed',
  };
  return ToolStep(
    name: tool ?? '',
    status: status,
    language: language,
    // The executor's own words where this phone has none for its tool.
    narration: generic && head.isNotEmpty ? head : null,
    target: generic ? null : _target(tool, detail),
    reasoning: detail,
    note: _note(step, language),
  );
}

/// The words a step's reason adds (feedback 12-11): a done step that answered
/// but met errors on the way, and a failed one that errored, say so; a
/// timeout, refusal or cancellation reads by its own status.
String? _note(TaskStep step, String language) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  return switch ((step.status, step.reason)) {
    ('done', 'no_permission') => t('部分目录无权限', 'some folders not readable'),
    ('done', 'partial') => t('部分报错', 'some errors'),
    ('failed', 'error') => t('出错', 'Error'),
    _ => null,
  };
}

String _unfinished(TaskTimelineEnd end) => switch (end) {
  TaskTimelineEnd.running => 'running',
  TaskTimelineEnd.done => 'completed',
  TaskTimelineEnd.unknown => 'outcome_unknown',
  TaskTimelineEnd.stopped => 'cancelled',
};

/// Where a step acted, in a word: a file's name, the program a command
/// starts, or what another tool looked for (a search, an address). Null when
/// there is no such word.
String? _target(String tool, String? detail) {
  final d = detail?.trim();
  if (d == null || d.isEmpty) return null;
  final name = tool.replaceAll('.', '_');
  if (name.startsWith('file_')) {
    final parts = d.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty);
    return parts.isEmpty ? null : _clip(parts.last);
  }
  if (name == 'shell_execute' || name == 'workspace_shell') {
    // Past `cd x &&` and `VAR=1`: the program the command is about.
    final words = d.split(RegExp(r'\s*(?:&&|\|\||;)\s*')).last.split(' ');
    final program = words.firstWhere(
      (w) => w.isNotEmpty && !w.contains('='),
      orElse: () => '',
    );
    final base = program.split('/').last.replaceAll(RegExp('''["'`]'''), '');
    return base.isEmpty ? null : _clip(base);
  }
  return _clip(d.replaceAll(RegExp(r'\s+'), ' '));
}

String _clip(String s) => s.length > 32 ? '${s.substring(0, 31)}…' : s;
