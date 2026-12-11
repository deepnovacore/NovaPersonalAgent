import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/space_tasks.dart';
import 'package:nova_mobile/ui/task_tool_steps.dart';
import 'package:nova_mobile/ui/tool_step.dart';
import 'package:nova_mobile/ui/tool_timeline.dart';

// Feedback 12-10: a desktop task's memory steps read "执行操作 · 未完成" on the
// phone. The steps below are the ones a desktop executor reported for a real
// task (runtime/test/fixtures/space-task-steps-1210.json, redacted).

List<TaskStep> _steps(List<Map<String, Object>> raw) => [
  for (final e in raw) TaskStep.fromJson(e)!,
];

void main() {
  test('a desktop task\'s memory steps read as memory steps', () {
    // As a fixed executor reports them: only the command that exited 1 failed.
    final steps = taskStepsToToolSteps(
      _steps([
        {
          'text': '读取文件：.',
          'tool': 'file_read',
          'status': 'done',
          'index': 0,
          'detail': '.',
        },
        {
          'text': '运行命令：ls -la ..',
          'tool': 'shell_execute',
          'status': 'failed',
          'index': 1,
          'detail': 'ls -la ..',
        },
        {
          'text': '查看记忆',
          'tool': 'memory__lookup',
          'status': 'done',
          'index': 4,
        },
        {
          'text': '检索记忆：项目 资料',
          'tool': 'memory__recall',
          'status': 'done',
          'index': 5,
          'detail': '项目 资料',
        },
        {
          'text': '搜索网络：vitest mock',
          'tool': 'search__search',
          'status': 'done',
          'index': 6,
          'detail': 'vitest mock',
        },
        {'text': '收尾', 'tool': 'finish_build', 'status': 'done', 'index': 10},
      ]),
      end: TaskTimelineEnd.done,
    );
    final rows = buildToolSteps(steps);
    expect(
      [for (final r in rows) r.text],
      [
        '读取文件 · .',
        '执行命令 · ls',
        '查看记忆',
        '召回记忆 · 项目 资料',
        '搜索网络 · vitest mock',
        '收尾',
      ],
    );
    expect([for (final r in rows) r.subtitle], ['', '未完成', '', '', '', '']);
    expect(
      toolTimelineSummary(language: 'zh', steps: steps, incomplete: true),
      contains('有 1 步没完成'),
    );
  });

  test('an executor from before the fix still names its memory steps', () {
    // Its words are the generic "执行操作"; the phone knows the tool.
    final step = taskStepsToToolSteps(
      _steps([
        {
          'text': '执行操作',
          'tool': 'memory__recall',
          'status': 'failed',
          'index': 5,
        },
      ]),
      end: TaskTimelineEnd.done,
    ).single;
    expect(step.narration, isNull);
    expect(step.label, '召回记忆');
  });

  test('provider wire names get the phone\'s words', () {
    expect(toolLabel('memory__recall'), '召回记忆');
    expect(toolLabel('memory__lookup'), '查看记忆');
    expect(toolLabel('search__search'), '搜索网络');
    expect(toolLabel('mcp__notion__search'), '使用外部服务');
    expect(toolLabel('memory.recall'), '召回记忆');
    expect(toolLabel('something__new'), '使用工具');
  });

  test('a command that answered but exited non-zero reads done with a warning; a timeout says so (feedback 12-11)', () {
    final steps = taskStepsToToolSteps(
      _steps([
        {
          'text': '运行命令：du -sh ~/Library/Caches 2>/dev/null',
          'tool': 'shell_execute',
          'status': 'done',
          'index': 0,
          'detail': 'du -sh ~/Library/Caches 2>/dev/null',
          'reason': 'no_permission',
        },
        {
          'text': '运行命令：npm test',
          'tool': 'shell_execute',
          'status': 'failed',
          'index': 1,
          'detail': 'npm test',
          'reason': 'timeout',
        },
        {
          'text': '运行命令：make',
          'tool': 'shell_execute',
          'status': 'failed',
          'index': 2,
          'detail': 'make',
          'reason': 'error',
        },
        {
          'text': '运行命令：ls',
          'tool': 'shell_execute',
          'status': 'done',
          'index': 3,
          'reason': 'bogus',
        },
      ]),
      end: TaskTimelineEnd.done,
    );
    expect(steps.map((s) => s.state).toList(), [
      '已完成 · 部分目录无权限',
      '已超时',
      '出错',
      '已完成',
    ]);
    expect(steps.first.completed, isTrue);
    expect(steps.first.warned, isTrue);
    final rows = buildToolSteps(steps);
    expect(rows.first.subtitle, '已完成 · 部分目录无权限');
    expect(
      toolTimelineSummary(language: 'zh', steps: steps, incomplete: true),
      '4 次工具调用 · 有 2 步没完成或需要你确认 · 1 步部分报错',
    );
  });
}
