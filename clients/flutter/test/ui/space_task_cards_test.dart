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

Future<void> _pump(WidgetTester tester, SpaceTasks tasks) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SpaceTaskCards(
          tasks: tasks,
          names: () => {'mac': 'MacBook Pro', 'pad': 'iPad'},
          conversation: () => 'chat:main',
          targets: () => [
            (device: 'mac', name: 'MacBook Pro', kind: 'desktop'),
            (device: 'pad', name: 'iPad', kind: 'phone'),
          ],
          now: () => _now,
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('running: where and how long; the creator moves or cancels it', (
    tester,
  ) async {
    final (model, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    await _pump(tester, tasks);
    expect(find.text('升级 nova-site 依赖'), findsOneWidget);
    expect(find.text('在 MacBook Pro 上做 · 3 分钟'), findsOneWidget);
    await tester.tap(find.text('换一台'));
    await tester.pump();
    // Running: the old run is cancelled and the task handed over afresh.
    final sent = model.state['unsent'] as List;
    expect([for (final op in sent) op['type']], ['task.cancel', 'task.create']);
    expect(sent.last['executor'], 'pad');
  });

  testWidgets('waiting and the long-wait question', (tester) async {
    final (model, tasks) = await _phone([(_create('t1'), 'phone')]);
    await _pump(tester, tasks);
    expect(find.text('等 MacBook Pro 上线'), findsOneWidget);
    expect(find.text('上线后自动开始 · 24 小时内有效'), findsOneWidget);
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
    await _pump(tester, asking);
    expect(find.text('MacBook Pro 上线了'), findsOneWidget);
    expect(find.text('这个任务排了 3 小时，还要做吗？'), findsOneWidget);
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

  testWidgets('unknown and expired keep a card; done shows none', (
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
    await _pump(tester, tasks);
    expect(find.text('结果未知'), findsOneWidget);
    expect(find.text('重新做'), findsOneWidget);
    expect(find.text('已过期'), findsOneWidget);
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
        }),
        '查看（memory.recall）',
      );
      expect(
        phoneStep(const ToolDefinition('shell.execute', 'external', true, {}), {
          'command': 'ls -la',
        }),
        '运行命令：ls -la',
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

  testWidgets('查看进展 asks the executor when opened and says when it '
      'cannot be reached', (tester) async {
    final (_, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    var asked = 0;
    List<TaskStep>? answer = [
      (text: '读取文件：package.json', at: '2026-12-04T03:01:00.000Z'),
      (text: '运行命令：npm install', at: '2026-12-04T03:02:00.000Z'),
    ];
    tasks.askProgress = (executor, task) async {
      asked++;
      return answer;
    };
    await _pump(tester, tasks);
    expect(find.text('查看进展'), findsOneWidget);
    expect(asked, 0, reason: 'nothing is asked while closed');
    await tester.tap(find.text('查看进展'));
    await tester.pump();
    await tester.pump();
    expect(asked, 1);
    expect(find.text('读取文件：package.json'), findsOneWidget);
    expect(find.text('运行命令：npm install'), findsOneWidget);
    expect(find.textContaining('· 刚刚'), findsOneWidget);
    await tester.pump(progressRefresh);
    expect(asked, 2, reason: 'asked again while open');
    await tester.tap(find.text('收起进展'));
    await tester.pump();
    expect(find.text('读取文件：package.json'), findsNothing);
    await tester.pump(progressRefresh * 2);
    expect(asked, 2, reason: 'closing stops it');
    answer = null;
    await tester.tap(find.text('查看进展'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('暂时连不上，看不到进展'), findsOneWidget);
    expect(find.textContaining('上线后自动刷新'), findsOneWidget);
    await tester.tap(find.text('收起进展'));
    await tester.pump();
  });

  testWidgets('查看进展 on an executor too old to answer says so, with the '
      'steps it still wrote to the log', (tester) async {
    final (model, tasks) = await _phone([
      (_create('t1'), 'phone'),
      ({'type': 'task.claim', 'task': 't1'}, 'mac'),
    ]);
    tasks.askProgress = (_, _) async =>
        throw const DeviceCallError('unknown_method');
    await _pump(tester, tasks);
    await tester.tap(find.text('查看进展'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('版本较旧，看不到实时进展'), findsOneWidget);
    expect(find.textContaining('暂时连不上'), findsNothing);
    expect(find.textContaining('· 刚刚'), findsNothing);
    await tester.tap(find.text('收起进展'));
    await tester.pump();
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
    await tester.tap(find.text('查看进展'));
    await tester.pump();
    await tester.pump();
    expect(find.text('运行命令：npm install'), findsOneWidget);
    expect(find.text('MacBook Pro 早先报告的步骤'), findsOneWidget);
    // The assistant's tool tells the same apart from "unreachable".
    final out = await SpaceDelegateSource(
      tasks: tasks,
      targets: () => [(device: 'mac', name: 'MacBook Pro', kind: 'desktop')],
      conversation: () => 'chat:main',
    ).execute('space.task_progress', {});
    expect(out['reachable'], isTrue);
    expect(out['live'], isFalse);
    expect(out['steps'], [
      {'text': '运行命令：npm install', 'at': '2026-12-04T10:58:00.000Z'},
    ]);
    await tester.tap(find.text('收起进展'));
    await tester.pump();
  });

  testWidgets('the unsupported note in English', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TaskProgressPanel(
            load: () async => const TaskProgress([], unsupported: true),
            where: 'MacBook Pro',
            unknown: false,
            language: 'en',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.textContaining('MacBook Pro runs an older version'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });
}

class _Memory implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String data) async => value = data;
}
