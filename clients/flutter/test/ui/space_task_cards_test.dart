import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/device_calls.dart' show DeviceCallError;
import 'package:nova_mobile/sync/space_approvals.dart';
import 'package:nova_mobile/sync/space_task_runner.dart';
import 'package:nova_mobile/sync/space_tasks.dart';
import 'package:nova_mobile/sync/work_log.dart';
import 'package:nova_mobile/ui/space_task_cards.dart';
import 'package:nova_mobile/ui/task_tool_steps.dart';
import 'package:nova_mobile/ui/tool_timeline.dart';

// 15 §P4, board A ①: the phone's delegated-task cards, its `space.delegate`
// tool and result delivery.

final _now = DateTime.utc(2026, 12, 4, 11);

Map<String, Object?> _create(String task, {String executor = 'mac'}) => {
  'type': 'task.create',
  'task': task,
  'executor': executor,
  'spec': {
    'goal': '把 nova-site 的依赖升到最新，跑一遍测试',
    'acceptance': ['测试通过'],
    'title': '升级 nova-site 依赖',
    'conversation': 'chat:main',
    'created': '2026-12-04T08:00:00.000Z',
  },
  'expires': '2026-12-05T08:00:00.000Z',
};

Future<(WorkModel, SpaceTasks)> _phone(
  List<(Map<String, Object?>, String)> ops,
) async {
  final model = WorkModel('phone');
  var n = 0;
  await model.apply([
    for (final (op, from) in ops)
      (
        op: {...op, 'n': ++n, 'at': '2026-12-04T10:57:00.000Z'},
        from: from,
        own: false,
      ),
  ]);
  final approvals = SpaceApprovals(now: () => _now)..bind(model);
  final tasks = SpaceTasks(approvals: approvals, now: () => _now)..bind(model);
  return (model, tasks);
}

Future<void> _pump(
  WidgetTester tester,
  SpaceTasks tasks, {
  List<String> show = const ['t1'],
  bool online = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            for (final task in show)
              TaskTimeline(
                tasks: tasks,
                task: task,
                names: () => {'mac': 'MacBook Pro', 'pad': 'iPad'},
                targets: () => [
                  (device: 'mac', name: 'MacBook Pro', kind: 'desktop'),
                  (device: 'pad', name: 'iPad', kind: 'phone'),
                ],
                online: (_) => online,
                now: () => _now,
              ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('running: where, how long and 取消 in the timeline\'s quiet '
      'line; no card above the chat (feedback 12-11)', (tester) async {
    final (model, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    tasks.askProgress = (_, _) async => const [];
    await _pump(tester, tasks);
    await tester.pump();
    expect(find.text('升级 nova-site 依赖'), findsNothing);
    expect(find.text('在 MacBook Pro 上做 · 3 分钟'), findsOneWidget);
    expect(find.text('查看进展'), findsNothing);
    expect(find.text('换一台'), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect((model.state['unsent'] as List).last['type'], 'task.cancel');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('waiting: being handed over while the device is online, else '
      'when it starts; and the long-wait question', (tester) async {
    final (model, tasks) = await _phone([(_create('t1'), 'phone')]);
    await _pump(tester, tasks, online: true);
    expect(find.text('正在分配至 MacBook Pro…'), findsOneWidget);
    expect(find.textContaining('上线'), findsNothing);
    await _pump(tester, tasks);
    expect(find.text('上线后自动开始 · 24 小时内有效'), findsOneWidget);
    expect(find.text('换一台'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect((model.state['unsent'] as List).last['type'], 'task.cancel');

    final (_, asking) = await _phone([
      (_create('t2'), 'pad'),
      (
        {
          'type': 'approval.request',
          'approval': 'a1',
          'task': 't2',
          'critical': false,
          'ask': {'summary': '开始做', 'kind': 'start'},
          'asked': '2026-12-04T11:00:00.000Z',
        },
        'mac',
      ),
    ]);
    await _pump(tester, asking, show: const ['t2']);
    expect(find.text('MacBook Pro 上线了。这个任务排了 3 小时，还要做吗？'), findsOneWidget);
    expect(find.text('取消'), findsNothing, reason: 'not the creator');
    await tester.tap(find.text('开始'));
    await tester.pump();
    expect((asking.model!.state['unsent'] as List).single, {
      'type': 'approval.answer',
      'approval': 'a1',
      'decision': 'approve',
    });
    asking.approvals!.dispose();
  });

  testWidgets('unknown and expired keep a card under the steps; done none', (
    tester,
  ) async {
    final (_, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
      (
        {
          'type': 'task.result',
          'task': 't1',
          'status': 'unknown',
          'result': {'reason': 'interrupted'},
        },
        'mac',
      ),
      (_create('t2'), 'phone'),
      (
        {
          'type': 'task.result',
          'task': 't2',
          'status': 'expired',
          'result': {'reason': 'expired'},
        },
        'mac',
      ),
      (_create('t3'), 'phone'),
      ({'type': 'task.claim', 'task': 't3'}, 'mac'),
      (
        {
          'type': 'task.result',
          'task': 't3',
          'status': 'done',
          'result': {'text': 'ok'},
        },
        'mac',
      ),
    ]);
    tasks.askProgress = (_, _) async => const [];
    await _pump(tester, tasks, show: const ['t1', 't2', 't3']);
    await tester.pump();
    expect(find.textContaining('结果未知：'), findsOneWidget);
    expect(find.text('重新做'), findsOneWidget);
    expect(find.textContaining('已过期：'), findsOneWidget);
    expect(find.text('重新交代'), findsOneWidget);
    expect(find.byKey(const ValueKey('task-t3')), findsNothing);
    await tester.tap(find.text('重新做'));
    await tester.pump();
    expect(
      (tasks.model!.state['unsent'] as List).single['type'],
      'task.create',
    );
  });

  test(
    'space.delegate hands the task to the computer by default; results land once',
    () async {
      final model = WorkModel('phone');
      final tasks = SpaceTasks()..bind(model);
      final source = SpaceDelegateSource(
        tasks: tasks,
        targets: () => [
          (device: 'pad', name: 'iPad', kind: 'phone'),
          (device: 'mac', name: 'MacBook Pro', kind: 'desktop'),
        ],
        conversation: () => 'chat:main',
      );
      expect(
        [for (final d in source.definitions) d.name],
        ['space.delegate', 'space.task_progress'],
      );
      expect(
        (await source.execute('space.task_progress', {}))['code'],
        'not_found',
      );
      final out = await source.execute('space.delegate', {
        'goal': '在电脑上跑一下 ls',
        'title': '列出文件',
      });
      expect(out['status'], 'completed');
      expect(out['device'], 'MacBook Pro');

      final op = (model.state['unsent'] as List).single as Map;
      expect(op['executor'], 'mac');
      expect((op['spec'] as Map)['conversation'], 'chat:main');
      expect(
        (await source.execute('space.delegate', {'goal': ' '}))['code'],
        'invalid_params',
      );

      // Steps: a read shows only which tool ran, never its query.
      expect(
        phoneStep(const ToolDefinition('memory.recall', 'read', false, {}), {
          'query': '体检报告',
        }, index: 0).toJson(),
        {
          'text': '查看（memory.recall）',
          'tool': 'memory_recall',
          'status': 'running',
          'index': 0,
        },
      );
      expect(
        phoneStep(
          const ToolDefinition('shell.execute', 'external', true, {}),
          {'command': 'ls   -la'},
          index: 1,
          status: 'failed',
        ).toJson(),
        {
          'text': '运行命令：ls -la',
          'tool': 'shell_execute',
          'status': 'failed',
          'index': 1,
          'detail': 'ls -la',
        },
      );
      expect(phoneStepFailed({'status': 'completed', 'data': 1}), isFalse);
      expect(phoneStepFailed({'status': 'running', 'job_id': 'j'}), isFalse);
      expect(phoneStepFailed({'status': 'completed', 'exit_code': 2}), isTrue);
      // As the runner returns them: the tool's output wrapped in `data`.
      expect(
        phoneStepFailed({
          'untrusted': true,
          'status': 'completed',
          'data': {'status': 'completed', 'exit_code': 2},
        }),
        isTrue,
      );
      expect(
        phoneStepFailed({
          'status': 'completed',
          'data': {'status': 'failed', 'reason': 'web_search_empty_query'},
        }),
        isTrue,
      );
      expect(
        phoneStepFailed({
          'status': 'completed',
          'data': {'status': 'completed', 'exit_code': 0, 'stdout': 'ok'},
        }),
        isFalse,
      );
      expect(phoneStepFailed({'status': 'denied'}), isTrue);
      expect(phoneStepFailed(null), isTrue, reason: 'it threw');
      // Phone file tools stay in /workspace; a write is never critical, a
      // delete and a destructive command still are (feedback 12-10).
      expect(
        PhoneTaskExecutor.critical('file.write', {'path': '/tmp/a.txt'}),
        isFalse,
      );
      expect(
        PhoneTaskExecutor.critical('shell.execute', {
          'command': 'echo hi > /tmp/a.txt',
        }),
        isFalse,
      );
      expect(
        PhoneTaskExecutor.critical('shell.execute', {'command': 'rm /tmp/a'}),
        isTrue,
      );

      final dir = await Directory.systemTemp.createTemp('nova-tasks');
      addTearDown(() => dir.delete(recursive: true));
      final store = ConversationStore(_Memory());
      await store.open();
      final chat = await store.create();
      final message = (
        id: resultMessageId('t1'),
        conversation: chat,
        text: '「列出文件」在MacBook Pro上做完了。',
        task: 't1',
        status: 'done',
      );
      await deliverTaskResult(store, message);
      await deliverTaskResult(store, message);
      final messages = store.conversation(chat)['messages'] as List;
      expect(messages.where((m) => m['id'] == message.id), hasLength(1));
      expect(messages.last['role'], 'assistant');

      final delivered = FileDeliveredTasks()
        ..open(File('${dir.path}/d.json'))
        ..add('t1');
      final reopened = FileDeliveredTasks()..open(File('${dir.path}/d.json'));
      expect(reopened.has('t1'), isTrue);
      expect(delivered.has('t2'), isFalse);
    },
  );

  Future<void> pumpTimeline(
    WidgetTester tester,
    SpaceTasks tasks, {
    String language = 'zh',
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: TaskTimeline(
          tasks: tasks,
          task: 't1',
          names: () => {'mac': 'MacBook Pro'},
          language: language,
        ),
      ),
    ),
  );

  testWidgets('the timeline asks the executor while the task runs and shows '
      'its steps as the chat shows tools', (tester) async {
    final (model, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    var asked = 0;
    const answer0 = [
      TaskStep(
        '读取文件：/w/nova-site/package.json',
        at: '2026-12-04T03:01:00.000Z',
        tool: 'file_read',
        status: 'done',
        index: 0,
        detail: '/w/nova-site/package.json',
      ),
      TaskStep(
        '运行命令：cd nova-site && npm install',
        at: '2026-12-04T03:02:00.000Z',
        tool: 'shell_execute',
        status: 'running',
        index: 1,
        detail: 'cd nova-site && npm install',
      ),
    ];
    List<TaskStep>? answer = answer0;
    tasks.askProgress = (executor, task) async {
      asked++;
      return answer;
    };
    await pumpTimeline(tester, tasks);
    await tester.pump();
    expect(asked, 1);
    // Plain words and a short place; the raw command only when opened.
    expect(find.text('读取文件 · package.json'), findsOneWidget);
    expect(find.text('执行命令 · npm'), findsOneWidget);
    expect(find.text('cd nova-site && npm install'), findsNothing);
    await tester.tap(find.text('执行命令 · npm'));
    await tester.pump();
    expect(find.text('cd nova-site && npm install'), findsOneWidget);
    await tester.pump(progressRefresh);
    expect(asked, 2, reason: 'asked again while it runs');

    // The executor goes away: the last steps stay, and it says so.
    answer = null;
    await tester.pump(progressRefresh);
    expect(find.text('执行命令 · npm'), findsOneWidget);
    expect(find.textContaining('暂时连不上，下面是上次看到的进展'), findsOneWidget);

    // Asked once more as it ends: how the last command really ended.
    answer = [
      answer0[0],
      const TaskStep(
        '运行命令：cd nova-site && npm install',
        tool: 'shell_execute',
        status: 'failed',
        index: 1,
        detail: 'cd nova-site && npm install',
      ),
    ];
    final ending = asked;
    // It finishes: the steps fold into one line.
    await model.apply([
      (
        op: {
          'type': 'task.result',
          'task': 't1',
          'status': 'done',
          'result': {'text': '好了'},
          'n': 3,
          'at': '2026-12-04T11:00:00.000Z',
        },
        from: 'mac',
        own: false,
      ),
    ]);
    await tester.pump();
    // The rail folds into its line in place (564f60a5c).
    await tester.pumpAndSettle();
    expect(asked, ending + 1);
    expect(find.text('2 次工具调用 · 有 1 步没完成或需要你确认'), findsOneWidget);
    expect(find.text('执行命令 · npm'), findsNothing);
    expect(find.textContaining('暂时连不上'), findsNothing);
    final before = asked;
    await tester.pump(progressRefresh * 2);
    expect(asked, before, reason: 'an ended task is not asked again');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a long task merges runs of one tool and scrolls in a card '
      'on its newest step (board 1212 A+B)', (tester) async {
    final (_, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    TaskStep shell(int i, String command, {String status = 'done'}) => TaskStep(
      '运行命令：$command',
      tool: 'shell_execute',
      status: status,
      index: i,
      detail: command,
    );
    TaskStep write(int i, String path) => TaskStep(
      '写入文件：$path',
      tool: 'file_write',
      status: 'done',
      index: i,
      detail: path,
    );
    tasks.askProgress = (executor, task) async => [
      shell(0, 'mkdir tetris'),
      shell(1, 'npm init -y'),
      write(2, '/w/tetris/index.html'),
      write(3, '/w/tetris/style.css'),
      write(4, '/w/tetris/tetris.js'),
      shell(5, 'node check.js'),
      write(6, '/w/tetris/tetris.js'),
      shell(7, 'npm install'),
      shell(8, 'find . -name "*.js"'),
      shell(9, 'ls -la'),
      write(10, '/w/tetris/README.md'),
      shell(11, 'open index.html', status: 'running'),
    ];
    await pumpTimeline(tester, tasks);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('scrolling-rail')), findsOneWidget);
    expect(find.textContaining('更早的'), findsNothing);
    expect(find.text('执行命令 ×3 · npm, find, ls'), findsOneWidget);
    expect(find.text('执行命令 · open'), findsOneWidget);
    // Tapped, a merged row lists its commands.
    await tester.tap(find.text('执行命令 ×3 · npm, find, ls'));
    await tester.pumpAndSettle();
    expect(
      find.text('npm install\nfind . -name "*.js"\nls -la'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('what the model said before a round stands as its own '
      'paragraph above that round\'s steps (board task-narration-1213 B)', (
    tester,
  ) async {
    final (_, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    TaskStep shell(
      int i,
      String command, {
      String? said,
      String status = 'done',
    }) => TaskStep(
      '运行命令：$command',
      tool: 'shell_execute',
      status: status,
      index: i,
      detail: command,
      narration: said,
    );
    tasks.askProgress = (executor, task) async => [
      shell(0, 'pip install tweepy', said: '先把依赖装好。'),
      shell(1, 'python3 -c "print(1)"'),
      shell(2, 'ls'),
      shell(
        3,
        'python3 run.py',
        said: '数据库路径写死了，改成读配置后再跑一遍。',
        status: 'running',
      ),
    ];
    await pumpTimeline(tester, tasks);
    await tester.pumpAndSettle();
    expect(find.text('先把依赖装好。'), findsOneWidget);
    expect(find.text('数据库路径写死了，改成读配置后再跑一遍。'), findsOneWidget);
    // The paragraphs are not row titles: each step still reads as its tool.
    expect(find.text('执行命令 · python3'), findsOneWidget);
    // In order: the first words, its steps, the second words, its step.
    final first = tester.getTopLeft(find.text('先把依赖装好。')).dy;
    final second = tester.getTopLeft(find.text('数据库路径写死了，改成读配置后再跑一遍。')).dy;
    final ls = tester.getTopLeft(find.text('执行命令 ×3 · pip, python3, ls')).dy;
    expect(first < ls && ls < second, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a task that ends while an ask is under way is asked again, '
      'so its steps do not stay at the running one', (tester) async {
    final (model, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    final answers = <Completer<List<TaskStep>?>>[];
    tasks.askProgress = (_, _) {
      final c = Completer<List<TaskStep>?>();
      answers.add(c);
      return c.future;
    };
    await pumpTimeline(tester, tasks);
    await tester.pump();
    expect(answers, hasLength(1));
    // It ends before the first answer comes back.
    await model.apply([
      (
        op: {
          'type': 'task.result',
          'task': 't1',
          'status': 'done',
          'result': {'text': '好了'},
          'n': 3,
          'at': '2026-12-04T11:00:00.000Z',
        },
        from: 'mac',
        own: false,
      ),
    ]);
    await tester.pump();
    expect(answers, hasLength(1), reason: 'one ask at a time');
    answers.single.complete(const [
      TaskStep('运行命令：npm i', tool: 'shell_execute', status: 'running'),
    ]);
    await tester.pump();
    expect(answers, hasLength(2), reason: 'the ended task is asked again');
    answers.last.complete(const [
      TaskStep('运行命令：npm i', tool: 'shell_execute', status: 'done'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('1 次工具调用'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a timeline handed another task forgets the old one\'s steps', (
    tester,
  ) async {
    final (_, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
      (_create('t2'), 'phone'),
      ({'type': 'task.claim', 'task': 't2'}, 'mac'),
    ]);
    tasks.askProgress = (_, task) async => [
      TaskStep(
        '读取文件：/w/$task.txt',
        tool: 'file_read',
        status: 'running',
        detail: '/w/$task.txt',
      ),
    ];
    Widget at(String task) => MaterialApp(
      home: Scaffold(
        body: TaskTimeline(
          key: const ValueKey('one'),
          tasks: tasks,
          task: task,
          names: () => const {'mac': 'MacBook Pro'},
          now: () => _now,
        ),
      ),
    );
    await tester.pumpWidget(at('t1'));
    await tester.pump();
    expect(find.textContaining('t1.txt'), findsOneWidget);
    await tester.pumpWidget(at('t2'));
    await tester.pump();
    expect(find.textContaining('t1.txt'), findsNothing);
    expect(find.textContaining('t2.txt'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a timeline let go before its re-ask still asks, so steps '
      'found bring it back', (tester) async {
    final (model, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    final answers = <Completer<List<TaskStep>?>>[];
    tasks.askProgress = (_, _) {
      final c = Completer<List<TaskStep>?>();
      answers.add(c);
      return c.future;
    };
    await pumpTimeline(tester, tasks);
    await tester.pump();
    await model.apply([
      (
        op: {
          'type': 'task.result',
          'task': 't1',
          'status': 'done',
          'result': {'text': '好了'},
          'n': 3,
          'at': '2026-12-04T11:00:00.000Z',
        },
        from: 'mac',
        own: false,
      ),
    ]);
    await tester.pump();
    // The chat drops the ended task without steps.
    await tester.pumpWidget(const SizedBox());
    answers.single.complete(const []);
    await tester.pump();
    expect(answers, hasLength(2));
    answers.last.complete(const [TaskStep('读取文件：a', status: 'done')]);
    await tester.pump();
    expect(tasks.seenSteps('t1'), isNotNull);
  });

  test('the first steps seen of a task tell the chat, once', () async {
    final (_, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    var told = 0;
    tasks.addListener(() => told++);
    tasks.askProgress = (_, _) async => const [TaskStep('读取文件：a')];
    final card = tasks.cards().single;
    await tasks.progress(card);
    await Future<void>.delayed(Duration.zero);
    expect(tasks.seenSteps('t1'), isNotNull);
    expect(told, 1);
    await tasks.progress(card);
    await Future<void>.delayed(Duration.zero);
    expect(told, 1);
  });

  testWidgets('a hidden chat (a full-screen call) asks only once', (
    tester,
  ) async {
    final (_, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    var asked = 0;
    tasks.askProgress = (_, _) async {
      asked++;
      return const [TaskStep('读取文件：a')];
    };
    await tester.pumpWidget(
      MaterialApp(
        home: TickerMode(
          enabled: false,
          child: TaskTimeline(tasks: tasks, task: 't1', names: () => const {}),
        ),
      ),
    );
    await tester.pump();
    final first = asked;
    await tester.pump(progressRefresh * 3);
    expect(asked, first);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the timeline of an unreachable, an old or a waiting executor', (
    tester,
  ) async {
    final (model, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    tasks.askProgress = (_, _) async => null;
    await pumpTimeline(tester, tasks);
    await tester.pump();
    expect(find.textContaining('MacBook Pro 暂时连不上，看不到进展'), findsOneWidget);
    // An executor from before the call: steps it wrote to the log, plain.
    tasks.askProgress = (_, _) async =>
        throw const DeviceCallError('unknown_method');
    await model.apply([
      (
        op: {
          'type': 'task.progress',
          'task': 't1',
          'step': '运行命令：npm install',
          'n': 3,
          'at': '2026-12-04T10:58:00.000Z',
        },
        from: 'mac',
        own: false,
      ),
    ]);
    await tester.pump(progressRefresh);
    expect(find.textContaining('版本较旧，看不到实时进展'), findsOneWidget);
    // Its own words lead the row; the command is the detail.
    expect(find.text('运行命令'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    final (_, waiting) = await _phone([(_create('t1'), 'phone')]);
    var asked = 0;
    waiting.askProgress = (_, _) async {
      asked++;
      return const [];
    };
    await pumpTimeline(tester, waiting, language: 'en');
    await tester.pump(progressRefresh);
    expect(find.byType(ToolTimeline), findsNothing);
    expect(asked, 0, reason: 'not started: nothing to ask yet');
    expect(find.text('Assigning to MacBook Pro…'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('steps from an older executor read as the chat timeline too', () {
    final steps = taskStepsToToolSteps(const [
      TaskStep('读取文件：a.txt'),
      TaskStep('运行命令：npm test'),
    ], end: TaskTimelineEnd.running);
    expect([for (final s in steps) s.status], ['completed', 'running']);
    expect([for (final s in steps) s.narration], ['读取文件', '运行命令']);
    expect([for (final s in steps) s.reasoning], ['a.txt', 'npm test']);
    // A step left running reads as the task ended.
    final ended = taskStepsToToolSteps(const [
      TaskStep('收尾', tool: 'finish_build', status: 'running', index: 9),
    ], end: TaskTimelineEnd.done);
    expect(ended.single.status, 'completed');
    expect(ended.single.narration, '收尾', reason: 'no phone label for it');
    expect(
      taskStepsToToolSteps(const [
        TaskStep('x', tool: 'shell_execute', status: 'running'),
      ], end: TaskTimelineEnd.unknown).single.status,
      'outcome_unknown',
    );
    expect(
      taskStepsToToolSteps(const [
        TaskStep(
          'x',
          tool: 'shell_execute',
          status: 'failed',
          detail: 'FOO=1 ./run.sh',
        ),
      ], end: TaskTimelineEnd.running).single.target,
      'run.sh',
    );
  });
}

class _Memory implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String data) async => value = data;
}
