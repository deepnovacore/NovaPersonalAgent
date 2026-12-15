import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/device_calls.dart' show DeviceCallError;
import 'package:nova_mobile/sync/op_log.dart';
import 'package:nova_mobile/sync/space_approvals.dart';
import 'package:nova_mobile/sync/space_tasks.dart';
import 'package:nova_mobile/sync/task_mode.dart';
import 'package:nova_mobile/sync/work_log.dart';

import '../support/sync_fake_hub.dart';

// 15 §P4 on the phone: delegated tasks between devices on the work log, over
// the in-process hub. Mirrors runtime/test/space-tasks.test.ts.

class _Run {
  _Run(this.task, this.spec, this.cancelled, this.approve, this.progress);
  final void Function(TaskStep) progress;
  final String task;
  final TaskSpec spec;
  final Future<void> cancelled;
  final Future<bool> Function(ApprovalAsk, bool) approve;
  final done = Completer<TaskRunResult>();
  bool aborted = false;
}

class _Executor implements TaskExecutor {
  final runs = <_Run>[];
  void Function(String task)? onRun;
  @override
  Future<TaskRunResult> run({
    required String task,
    required TaskSpec spec,
    required Future<void> cancelled,
    required Future<bool> Function(ApprovalAsk ask, bool critical) approve,
    required void Function(TaskStep step) progress,
  }) {
    onRun?.call(task);
    final run = _Run(task, spec, cancelled, approve, progress);
    runs.add(run);
    cancelled.then((_) {
      run.aborted = true;
      if (!run.done.isCompleted) run.done.completeError(StateError('aborted'));
    });
    return run.done.future;
  }
}

class _Delivered implements DeliveredTasks {
  final ids = <String>{};
  @override
  bool has(String task) => ids.contains(task);
  @override
  void add(String task) => ids.add(task);
}

class _Parked implements ParkedTasks {
  final map = <String, String>{};
  @override
  String? operator [](String task) => map[task];
  @override
  void operator []=(String task, String approval) => map[task] = approval;
  @override
  void remove(String task) => map.remove(task);
}

const _names = {'mac': 'MacBook Pro', 'phone': 'iPhone', 'pad': 'iPad'};

class _Device {
  _Device(
    this.hub,
    Keyring keys,
    this.name, {
    bool executor = false,
    DateTime Function()? now,
    Map<String, dynamic>? file,
    Duration hold = approvalHold,
    int failDeliver = 0,
    ParkedTasks? parked,
    TaskMode Function()? mode,
  }) : _failures = failDeliver,
       model = WorkModel(
         name,
         state: file == null
             ? null
             : Map<String, dynamic>.from(file['model'] as Map),
       ) {
    approvals = SpaceApprovals(hold: hold, now: now)..bind(model);
    this.executor = executor ? _Executor() : null;
    tasks = SpaceTasks(
      executor: this.executor,
      approvals: approvals,
      canRun: () => canRun,
      deliver: (m) {
        if (_failures > 0) {
          _failures--;
          throw StateError('disk_full');
        }
        messages.add(m);
      },
      delivered: _Delivered(),
      parked: parked,
      name: (d) => _names[d] ?? d,
      now: now,
      mode: mode,
    )..bind(model);
    log = OpLog.open(
      name: 'work',
      space: hub.space,
      model: model,
      file: file == null
          ? null
          : Map<String, dynamic>.from(jsonDecode(jsonEncode(file)) as Map),
      options: OpLogOptions(
        identity: FakeIdentity(name, keys),
        save: (_) {},
        maxEntryBytes: hub.maxEntryBytes,
      ),
    );
  }
  final FakeHub hub;
  final String name;
  final WorkModel model;
  late final SpaceApprovals approvals;
  late final SpaceTasks tasks;
  late final _Executor? executor;
  late final OpLog log;
  final messages = <TaskResultMessage>[];
  int _failures;
  bool canRun = true;
  Future<void> round() => log.sync(hub.as(name));
  Map<String, dynamic> get file =>
      Map<String, dynamic>.from(jsonDecode(jsonEncode(log.file)) as Map);
  void close() {
    tasks.bind(null);
    approvals.bind(null);
  }
}

Future<void> _tick() => Future<void>.delayed(Duration.zero);

String _create(_Device d, {String executor = 'mac', String? title}) =>
    d.tasks.create(
      goal: '把 nova-site 的依赖升到最新，跑一遍测试',
      acceptance: const ['测试通过'],
      title: title ?? '升级 nova-site 依赖',
      conversation: 'chat:main',
      origin: 'm1',
      executor: executor,
    );

void main() {
  test(
    'the executor starts only after its claim reads back; the creator delivers the result once',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final phone = _Device(hub, keys, 'phone');
      final mac = _Device(hub, keys, 'mac', executor: true);
      final task = _create(phone);
      expect(phone.tasks.cards(), isEmpty);
      await phone.round();
      expect(phone.tasks.cards().single.state, TaskCardState.waiting);
      final standings = <ClaimStanding?>[];
      mac.executor!.onRun = (t) =>
          standings.add(mac.model.claim(taskKey(t)).standing);
      hub.dropAck.add('mac');
      await mac.round().catchError((_) {});
      expect(mac.executor!.runs, isEmpty, reason: 'claimed, not read back');
      await mac.round();
      await mac.round();
      expect(mac.executor!.runs, hasLength(1));
      expect(standings, [ClaimStanding.won]);
      await phone.round();
      final running = phone.tasks.cards().single;
      expect(running.state, TaskCardState.running);
      expect(running.since, isNotNull);

      mac.executor!.runs.single.done.complete((
        status: 'done',
        text: '依赖已升级，42 个测试全部通过。',
      ));
      await _tick();
      await mac.round();
      expect(mac.messages, isEmpty);
      await phone.round();
      expect(phone.tasks.cards().single.state, TaskCardState.done);
      expect(phone.messages, hasLength(1));
      final m = phone.messages.single;
      expect(m.id, resultMessageId(task));
      expect(m.conversation, 'chat:main');
      // Just the answer (feedback 12-11).
      expect(m.text, '依赖已升级，42 个测试全部通过。');
      phone.tasks.poke();
      expect(phone.messages, hasLength(1));
    },
  );

  test(
    'an expired task never runs; a queued one runs once the executor may',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      var clock = DateTime.utc(2026, 12, 4, 8);
      final phone = _Device(hub, keys, 'phone', now: () => clock);
      _create(phone);
      await phone.round();
      var macClock = clock.add(taskExpiry + const Duration(milliseconds: 1));
      final mac = _Device(
        hub,
        keys,
        'mac',
        executor: true,
        now: () => macClock,
      );
      await mac.round();
      await mac.round();
      expect(mac.executor!.runs, isEmpty);
      await phone.round();
      expect(phone.tasks.cards().single.state, TaskCardState.expired);
      expect(phone.messages.single.text, contains('已过期'));

      mac.canRun = false;
      clock = clock.add(const Duration(minutes: 10));
      final later = _create(phone);
      await phone.round();
      await mac.round();
      macClock = clock.add(const Duration(minutes: 10));
      mac.canRun = true;
      mac.tasks.poke();
      await mac.round();
      await mac.round();
      expect(mac.executor!.runs.single.task, later);
    },
  );

  test(
    'a task that waited over an hour asks once more; any device answers',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      var clock = DateTime.utc(2026, 12, 4, 8);
      final phone = _Device(hub, keys, 'phone', now: () => clock);
      final yes = _create(phone), no = _create(phone, title: '整理本周周报');
      await phone.round();
      clock = clock.add(taskReconfirm * 3);
      final mac = _Device(hub, keys, 'mac', executor: true, now: () => clock);
      await mac.round();
      await mac.round();
      expect(mac.executor!.runs, isEmpty);
      await phone.round();
      expect(phone.tasks.cards().map((c) => c.state), [
        TaskCardState.confirm,
        TaskCardState.confirm,
      ]);
      expect(phone.approvals.cards().every((c) => c.kind == 'start'), isTrue);
      expect(phone.approvals.cards().first.ask.detail, contains('排了 3 小时'));
      expect(phone.tasks.confirm(yes, true), isTrue);
      expect(phone.tasks.confirm(no, false), isTrue);
      await phone.round();
      await mac.round();
      await mac.round();
      expect(mac.executor!.runs.single.task, yes);
      await phone.round();
      expect(
        phone.tasks.cards().firstWhere((c) => c.task == no).state,
        TaskCardState.cancelled,
      );
      expect(phone.messages, isEmpty);
    },
  );

  test('cancel and "换一台"', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    final phone = _Device(hub, keys, 'phone');
    final mac = _Device(hub, keys, 'mac', executor: true);
    final pad = _Device(hub, keys, 'pad', executor: true);
    mac.canRun = false;
    final waiting = _create(phone), moving = _create(phone);
    await phone.round();
    expect(phone.tasks.cancel(waiting), isTrue);
    expect(phone.tasks.reassign(moving, 'pad'), moving);
    await phone.round();
    mac.canRun = true;
    await mac.round();
    await pad.round();
    await pad.round();
    await mac.round();
    expect(mac.executor!.runs, isEmpty);
    expect(pad.executor!.runs.single.task, moving);
    expect(pad.tasks.cancel(moving), isFalse, reason: 'only the creator');
    await phone.round();
    final again = phone.tasks.reassign(moving, 'mac');
    expect(again, isNot(moving));
    await phone.round();
    await pad.round();
    await mac.round();
    await mac.round();
    expect(pad.executor!.runs.single.aborted, isTrue);
    expect(mac.executor!.runs.single.task, again);
    await _tick();
    await pad.round();
    await phone.round();
    final states = {for (final c in phone.tasks.cards()) c.task: c.state};
    expect(states[waiting], TaskCardState.cancelled);
    expect(states[moving], TaskCardState.cancelled);
    expect(phone.messages, isEmpty);
  });

  test(
    'task mode: auto asks for nothing ordinary; confirm asks and "这个任务里都允许" covers the rest; read_only refuses without a card',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      var mode = TaskMode.auto;
      final phone = _Device(hub, keys, 'phone');
      final mac = _Device(hub, keys, 'mac', executor: true, mode: () => mode);
      _create(phone);
      await phone.round();
      await mac.round();
      await mac.round();
      final run = mac.executor!.runs.single;
      ApprovalAsk step(String detail) =>
          (summary: '运行命令', title: null, detail: detail);
      expect(await run.approve(step('npm test'), false), isTrue);
      await mac.round();
      await phone.round();
      expect(phone.approvals.cards(), isEmpty, reason: 'auto: no card');

      // Changed mid-run: the next step reads it.
      mode = TaskMode.confirm;
      final first = run.approve(step('npm install -D vitest@3'), false);
      await mac.round();
      await phone.round();
      final card = phone.approvals.cards().single;
      expect(card.critical, isFalse);
      expect(
        phone.approvals.answer(card.approval, 'approve', forTask: true),
        isNull,
      );
      await phone.round();
      await mac.round();
      expect(await first, isTrue);
      expect(await run.approve(step('npm test'), false), isTrue);
      await mac.round();
      await phone.round();
      expect(phone.approvals.cards(), hasLength(1), reason: 'covered');

      mode = TaskMode.readOnly;
      expect(await run.approve(step('npm test'), false), isFalse);
      expect(
        await run.approve((
          summary: '删除 12 个文件',
          title: null,
          detail: null,
        ), true),
        isFalse,
      );
      await mac.round();
      await phone.round();
      expect(phone.approvals.cards(), hasLength(1), reason: 'no new card');
    },
  );

  test(
    'a task never asks for an ordinary step; a critical one asks; a released one parks and reruns',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final phone = _Device(hub, keys, 'phone');
      final mac = _Device(
        hub,
        keys,
        'mac',
        executor: true,
        hold: const Duration(milliseconds: 50),
      );
      _create(phone);
      await phone.round();
      await mac.round();
      await mac.round();
      final run = mac.executor!.runs.single;
      // Decided 12-09: ordinary steps (python -c included) just run.
      for (final detail in ['python3 -c "import json"', 'npm test']) {
        expect(
          await run.approve((
            summary: '运行命令',
            title: null,
            detail: detail,
          ), false),
          isTrue,
        );
      }
      await mac.round();
      await phone.round();
      expect(phone.approvals.cards(), isEmpty);

      final critical = run.approve((
        summary: '删除 12 个文件',
        title: null,
        detail: null,
      ), true);
      await mac.round();
      await expectLater(critical, throwsA(isA<ApprovalReleased>()));
      // The executor stops and passes the release on (Q18).
      run.done.completeError(const ApprovalReleased('a'));
      await _tick();
      await phone.round();
      expect(phone.tasks.cards().single.state, TaskCardState.running);
      final released = phone.approvals.cards().firstWhere((c) => c.critical);
      expect(phone.approvals.answer(released.approval, 'approve'), isNull);
      await phone.round();
      await mac.round();
      expect(mac.executor!.runs, hasLength(2));
    },
  );

  test('an answer given while the executor was away still reruns a parked task '
      'after its restart', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    final parked = _Parked();
    final phone = _Device(hub, keys, 'phone');
    final mac = _Device(
      hub,
      keys,
      'mac',
      executor: true,
      hold: const Duration(milliseconds: 50),
      parked: parked,
    );
    _create(phone);
    await phone.round();
    await mac.round();
    await mac.round();
    final run = mac.executor!.runs.single;
    final asked = run.approve((
      summary: '删除 12 个文件',
      title: null,
      detail: null,
    ), true);
    await mac.round();
    await expectLater(asked, throwsA(isA<ApprovalReleased>()));
    run.done.completeError(const ApprovalReleased('a'));
    await _tick();
    final file = mac.file;
    mac.close();
    // Answered while the executor is not running.
    await phone.round();
    final card = phone.approvals.cards().firstWhere((c) => c.critical);
    phone.approvals.answer(card.approval, 'approve');
    await phone.round();
    final again = _Device(
      hub,
      keys,
      'mac',
      executor: true,
      file: file,
      parked: parked,
    );
    await again.round();
    await again.round();
    expect(again.executor!.runs, hasLength(1));
    await phone.round();
    expect(phone.tasks.cards().single.state, TaskCardState.running);
  });

  test('an executor that restarted mid-run reports "result unknown"', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    final phone = _Device(hub, keys, 'phone');
    final mac = _Device(hub, keys, 'mac', executor: true);
    _create(phone);
    await phone.round();
    await mac.round();
    await mac.round();
    expect(mac.executor!.runs, hasLength(1));
    final file = mac.file;
    mac.close();
    final again = _Device(hub, keys, 'mac', executor: true, file: file);
    await again.round();
    await again.round();
    expect(again.executor!.runs, isEmpty);
    await phone.round();
    expect(phone.tasks.cards().single.state, TaskCardState.unknown);
    expect(phone.messages.single.text, contains('结果未知：MacBook Pro中途断开'));
    final redo = phone.tasks.redo(phone.tasks.cards().single.task);
    await phone.round();
    await again.round();
    await again.round();
    expect(again.executor!.runs.single.task, redo);
  });

  test(
    'a run that ends with a result after its release is not restarted',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final phone = _Device(hub, keys, 'phone');
      final mac = _Device(
        hub,
        keys,
        'mac',
        executor: true,
        hold: const Duration(milliseconds: 50),
      );
      final task = _create(phone);
      await phone.round();
      await mac.round();
      await mac.round();
      final run = mac.executor!.runs.single;
      final asked = run.approve((
        summary: '删除 12 个文件',
        title: null,
        detail: null,
      ), true);
      await mac.round();
      await expectLater(asked, throwsA(isA<ApprovalReleased>()));
      run.done.complete((status: 'failed', text: '没有完成'));
      await _tick();
      await phone.round();
      final card = phone.approvals.cards().firstWhere((c) => c.critical);
      phone.approvals.answer(card.approval, 'approve');
      await phone.round();
      await mac.round();
      await mac.round();
      expect(mac.executor!.runs, hasLength(1));
      expect(mac.model.item(taskKey(task))?['status'], 'failed');
    },
  );

  test('after a restart, a question inside its hold means the run broke off; '
      'past it the run is parked, and a cancel ends it', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    var now = DateTime.utc(2026, 12, 4, 10);
    DateTime clock() => now;
    final phone = _Device(hub, keys, 'phone', now: clock);
    final mac = _Device(hub, keys, 'mac', executor: true, now: clock);
    const ask = (summary: '删除 12 个文件', title: null, detail: null);
    _create(phone);
    await phone.round();
    await mac.round();
    await mac.round();
    mac.executor!.runs.single.approve(ask, true).ignore();
    await mac.round();
    now = now.add(const Duration(minutes: 1));
    var file = mac.file;
    mac.close();
    var again = _Device(
      hub,
      keys,
      'mac',
      executor: true,
      now: clock,
      file: file,
    );
    await again.round();
    await again.round();
    await phone.round();
    expect(again.executor!.runs, isEmpty);
    expect(phone.tasks.cards().single.state, TaskCardState.unknown);

    final second = _create(phone);
    await phone.round();
    await again.round();
    await again.round();
    again.executor!.runs.single.approve(ask, true).ignore();
    await again.round();
    now = now.add(const Duration(minutes: 16));
    file = again.file;
    again.close();
    again = _Device(hub, keys, 'mac', executor: true, now: clock, file: file);
    await again.round();
    await phone.round();
    TaskCardState state() =>
        phone.tasks.cards().firstWhere((c) => c.task == second).state;
    expect(state(), TaskCardState.running, reason: 'parked');
    expect(phone.tasks.cancel(second), isTrue);
    await phone.round();
    await again.round();
    await again.round();
    await phone.round();
    expect(state(), TaskCardState.cancelled);
    expect(again.executor!.runs, isEmpty);
  });

  test('queued tasks run one at a time; a failed delivery is retried; '
      'a second "换一台" makes no copy', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    final phone = _Device(hub, keys, 'phone', failDeliver: 1);
    final mac = _Device(hub, keys, 'mac', executor: true);
    final pad = _Device(hub, keys, 'pad', executor: true);
    mac.canRun = false;
    final first = _create(phone), second = _create(phone);
    await phone.round();
    mac.canRun = true;
    mac.tasks.poke();
    for (var i = 0; i < 3; i++) {
      await mac.round();
    }
    expect([for (final r in mac.executor!.runs) r.task], [first]);
    mac.executor!.runs.single.done.complete((status: 'done', text: '好了'));
    await _tick();
    for (var i = 0; i < 3; i++) {
      await mac.round();
    }
    expect([for (final r in mac.executor!.runs) r.task], [first, second]);
    await phone.round();
    expect(phone.messages, isEmpty, reason: 'the first write failed');
    phone.tasks.poke();
    await _tick();
    expect([for (final m in phone.messages) m.task], [first]);

    final moved = phone.tasks.reassign(second, 'pad');
    expect(moved, isNotNull);
    expect(phone.tasks.reassign(second, 'pad'), isNull);
    await phone.round();
    await pad.round();
    await pad.round();
    expect([for (final r in pad.executor!.runs) r.task], [moved]);
  });

  test('the executor keeps its steps to itself and answers progressOf with '
      'the latest few; a result ends them', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    final phone = _Device(hub, keys, 'phone');
    final mac = _Device(hub, keys, 'mac', executor: true);
    _create(phone);
    await phone.round();
    await mac.round();
    await mac.round();
    final run = mac.executor!.runs.single;
    for (final step in [
      '读取文件：package.json',
      '运行命令：npm   outdated',
      '运行命令：npm outdated',
      '运行命令：npm install',
      'a',
      'b',
      'c',
    ]) {
      run.progress(TaskStep(step));
    }
    await mac.round();
    await phone.round();
    final task = phone.tasks.cards().single.task;
    expect(mac.model.item(taskKey(task))?['progress'], isNull);
    expect(
      [for (final p in mac.tasks.progressOf(task)!) p.text],
      [
        '读取文件：package.json',
        '运行命令：npm outdated',
        '运行命令：npm install',
        'a',
        'b',
        'c',
      ],
      reason: 'repeats folded, spaces collapsed',
    );
    expect(mac.tasks.progressOf(task)!.first.at, isNotNull);
    expect(phone.tasks.progressOf(task), isNull, reason: 'only the executor');
    // The creator asks the executor through askProgress.
    phone.tasks.askProgress = (executor, t) async =>
        executor == 'mac' ? mac.tasks.progressOf(t) : null;
    final card = phone.tasks.cards().single;
    final live = await phone.tasks.progress(card);
    expect(live!.steps, hasLength(6));
    expect(
      phone.tasks.seenSteps(task),
      hasLength(6),
      reason: 'kept for the timeline',
    );
    expect(live.unsupported, isFalse);
    phone.tasks.askProgress = (_, _) async => throw StateError('offline');
    expect(await phone.tasks.progress(card), isNull, reason: 'unreachable');
    // An executor from before the call: reachable, but too old to answer.
    phone.tasks.askProgress = (_, _) async =>
        throw const DeviceCallError('unknown_method');
    final old = await phone.tasks.progress(card);
    expect(old!.unsupported, isTrue);
    expect(old.steps, isEmpty, reason: 'nothing of it is on the log');
    // Under the old rule it wrote its steps to the log: those are shown.
    expect(
      mac.model.write({
        'type': 'task.progress',
        'task': task,
        'step': '旧版写的一步',
      }),
      isTrue,
    );
    await mac.round();
    await phone.round();
    final logged = (await phone.tasks.progress(card))!;
    expect(logged.unsupported, isTrue);
    expect([for (final s in logged.steps) s.text], ['旧版写的一步']);
    expect(logged.steps.single.at, isNotNull, reason: 'its time, as written');
    phone.tasks.askProgress = (_, _) async =>
        throw const DeviceCallError('timeout');
    expect(await phone.tasks.progress(card), isNull, reason: 'other codes');
    run.done.complete((status: 'done', text: '好了'));
    await Future<void>.delayed(Duration.zero);
    await mac.round();
    expect(
      mac.tasks.progressOf(task),
      hasLength(6),
      reason: 'kept for the creator to fold its timeline',
    );
  });

  test('readTaskSteps keeps the latest well-formed steps, structured or '
      'plain', () {
    expect(readTaskSteps(null), isNull);
    expect(readTaskSteps({'steps': 1}), isNull);
    expect(
      [
        for (final s in readTaskSteps({
          'steps': [
            for (var i = 0; i < taskStepsKeep + 2; i++)
              {'text': 's$i', 'at': 'x'},
            {'oops': true},
          ],
        })!)
          s.text,
      ],
      [for (var i = 2; i < taskStepsKeep + 2; i++) 's$i'],
    );
    final read = readTaskSteps({
      'steps': [
        {'text': '旧格式', 'at': 'x'},
        {
          'text': '运行命令：npm test',
          'at': 'y',
          'tool': 'shell_execute',
          'status': 'failed',
          'index': 3,
          'detail': 'npm test',
          'narration': '  先跑一遍测试。 ',
        },
        // Junk in the structured fields is dropped, the line kept.
        {
          'text': '查看目录',
          'tool': 7,
          'status': 'bogus',
          'index': -1.5,
          'narration': '  ',
        },
        {'text': '长', 'narration': 'x' * 3000},
      ],
    })!;
    expect(
      [for (final s in read) s.toJson()],
      [
        {'text': '旧格式', 'at': 'x'},
        {
          'text': '运行命令：npm test',
          'at': 'y',
          'tool': 'shell_execute',
          'status': 'failed',
          'index': 3,
          'detail': 'npm test',
          'narration': '先跑一遍测试。',
        },
        {'text': '查看目录'},
        {'text': '长', 'narration': 'x' * 2000},
      ],
    );
  });

  test('a later status of a step replaces it in place and keeps its start; '
      'plain lines still fold repeats', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    final phone = _Device(hub, keys, 'phone');
    final mac = _Device(hub, keys, 'mac', executor: true);
    _create(phone);
    await phone.round();
    await mac.round();
    await mac.round();
    final run = mac.executor!.runs.single;
    final task = phone.tasks.cards().single.task;
    run.progress(const TaskStep('旧'));
    run.progress(const TaskStep('旧'));
    run.progress(
      const TaskStep(
        '运行命令：npm   test',
        tool: 'shell_execute',
        status: 'running',
        index: 0,
        detail: 'npm test',
        narration: '先跑一遍测试。',
      ),
    );
    final started = mac.tasks.progressOf(task)!.last.at;
    run.progress(
      const TaskStep(
        '运行命令：npm test',
        tool: 'shell_execute',
        status: 'done',
        index: 0,
        detail: 'npm test',
      ),
    );
    run.progress(
      const TaskStep('写入文件', tool: 'file_write', status: 'running', index: 1),
    );
    final steps = mac.tasks.progressOf(task)!;
    expect(
      [for (final s in steps) (s.text, s.status, s.index)],
      [('旧', null, null), ('运行命令：npm test', 'done', 0), ('写入文件', 'running', 1)],
    );
    expect(steps[1].at, started);
    // The finished report says nothing of the narration: the step keeps it.
    expect(steps[1].narration, '先跑一遍测试。');
    expect(steps[2].narration, isNull);
  });
}
