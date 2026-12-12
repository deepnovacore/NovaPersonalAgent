import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/shell_jobs.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/agent_core/workspace_shell.dart';
import 'package:nova_mobile/conversation/shell_job_pill.dart';
import 'package:nova_mobile/personal/life_reducer.dart';

import 'agent_core_test.dart' show MemoryPersistence;

const _job = {
  'job_id': 'job-1a2b3c4d',
  'command': 'python3 -m http.server 8000 --bind 127.0.0.1',
  'cwd': '/workspace',
  'pid': 12,
  'port': 8000,
  'url': 'http://localhost:8000/',
  'log_path': '/workspace/.nova/logs/x',
  'started_at_ms': 0,
  'expires_at_ms': 1800000,
};

void main() {
  late Directory root;
  late AgentWorkspace workspace;
  final calls = <(String, Map<String, dynamic>)>[];

  Future<Map<String, dynamic>> native(
    String method,
    Map<String, dynamic> args,
  ) async {
    calls.add((method, args));
    return switch (method) {
      'initialize' => {'ready': true},
      'start_job' => {
        'status': 'running',
        'stdout': '',
        'stderr': 'Serving HTTP on 127.0.0.1 port 8000',
        'exit_code': null,
        'truncated': false,
        'listening': true,
        ..._job,
        // Native keeps the command it ran, setup line included.
        'command': args['command'],
      },
      'list_jobs' => {
        'jobs': [_job],
      },
      'stop_job' => {'stopped': args['job_id'] != 'job-other'},
      'restart_job' => {'status': 'running', ..._job},
      _ => {
        'status': 'completed',
        'stdout': '',
        'stderr': '',
        'exit_code': 0,
        'truncated': false,
      },
    };
  }

  ToolRegistry registry({required bool keep, bool browser = true}) =>
      ToolRegistry(
        snapshot: emptyLife,
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        workspace: workspace,
        shell: WorkspaceShell(workspace, native: native, keepRunning: keep),
        browser: browser ? (_, _, _, _) async => {} : null,
      );

  String description(ToolRegistry r, String name) =>
      (r.definitions.firstWhere((d) => d.name == name).wire['function']
              as Map)['description']
          as String;

  Map properties(ToolRegistry r, String name) =>
      (r.definitions.firstWhere((d) => d.name == name).wire['function']
              as Map)['parameters']['properties']
          as Map;

  setUp(() async {
    calls.clear();
    root = await Directory.systemTemp.createTemp('keep-running-');
    workspace = AgentWorkspace(root);
    await workspace.initialize();
  });
  tearDown(() async => root.delete(recursive: true));

  group('tool definitions', () {
    test('keep_running, port and shell_jobs exist only where allowed', () {
      final ios = registry(keep: true);
      expect(properties(ios, 'shell.execute'), contains('keep_running'));
      expect(properties(ios, 'shell.execute'), contains('port'));
      expect(ios.definitions.map((d) => d.wireName), contains('shell_jobs'));
      expect(description(ios, 'shell.execute'), contains('keep_running=true'));
      expect(description(ios, 'shell.execute'), contains('30 minutes'));
      expect(description(ios, 'shell.execute'), contains('browser_navigate'));

      final scheduled = registry(keep: false);
      expect(
        properties(scheduled, 'shell.execute'),
        isNot(contains('keep_running')),
      );
      expect(
        scheduled.definitions.map((d) => d.wireName),
        isNot(contains('shell_jobs')),
      );
      expect(
        description(scheduled, 'shell.execute'),
        isNot(contains('keep_running')),
      );
    });

    test('browser points to localhost only when servers can stay up', () {
      final kept = description(registry(keep: true), 'browser.navigate');
      expect(kept, contains('nova-file:///workspace'));
      expect(kept, contains('http://localhost:8000/'));
      expect(kept, contains('keep_running'));
      expect(kept, isNot(contains('stops when that command ends')));

      final plain = description(registry(keep: false), 'browser.navigate');
      expect(plain, contains('stops when that command ends'));
      expect(plain, isNot(contains('localhost')));
    });

    test('port is range checked before native dispatch', () {
      final r = registry(keep: true);
      for (final port in [80, 65536]) {
        expect(
          () => r.resolve('shell_execute', {
            'command': 'x',
            'keep_running': true,
            'port': port,
          }),
          throwsA(anything),
        );
      }
    });
  });

  group('WorkspaceShell', () {
    test('keep_running starts a job with its port and returns it', () async {
      final shell = WorkspaceShell(
        workspace,
        native: native,
        keepRunning: true,
      );
      final result = await shell.run({
        'command': 'python3 -m http.server 8000 --bind 127.0.0.1',
        'keep_running': true,
        'port': 8000,
        'timeout': 30,
      }, 'call1');
      expect(result['status'], 'running');
      expect(result['url'], 'http://localhost:8000/');
      expect(result['command'], 'python3 -m http.server 8000 --bind 127.0.0.1');
      final start = calls.firstWhere((c) => c.$1 == 'start_job').$2;
      expect(start['port'], 8000);
      expect(start['timeout_ms'], 30000);
      expect(start['command'], endsWith('--bind 127.0.0.1'));
      expect(calls.where((c) => c.$1 == 'execute'), isEmpty);
    });

    test(
      'a server reachable from the network comes back with a warning',
      () async {
        final shell = WorkspaceShell(
          workspace,
          native: (method, args) async => method == 'start_job'
              ? {
                  ...await native(method, args),
                  'network_reachable': true,
                  'warning': 'anyone on the same Wi-Fi can open it',
                }
              : native(method, args),
          keepRunning: true,
        );
        final result = await shell.run({
          'command': 'python3 -m http.server 8000',
          'keep_running': true,
          'port': 8000,
        }, 'call9');
        expect(result['status'], 'running');
        expect(result['warning'], contains('Wi-Fi'));
      },
    );

    test('without keep_running nothing goes to the job path', () async {
      final shell = WorkspaceShell(
        workspace,
        native: native,
        keepRunning: true,
      );
      await shell.run({'command': 'true'}, 'call2');
      expect(calls.map((c) => c.$1), contains('execute'));
      expect(calls.map((c) => c.$1), isNot(contains('start_job')));
    });

    test('refuses keep_running where it is not allowed', () async {
      final shell = WorkspaceShell(workspace, native: native);
      await expectLater(
        shell.run({'command': 'x', 'keep_running': true}, 'call3'),
        throwsA(
          isA<AgentFailure>().having(
            (e) => e.code,
            'code',
            'keep_running_unavailable',
          ),
        ),
      );
      expect(calls, isEmpty);
    });

    test('cancelling a kept start stops only that request', () async {
      final started = Completer<void>();
      final release = Completer<Map<String, dynamic>>();
      final shell = WorkspaceShell(
        workspace,
        keepRunning: true,
        native: (method, args) async {
          calls.add((method, args));
          if (method == 'start_job') {
            started.complete();
            return release.future;
          }
          return native(method, args);
        },
      );
      final run = shell.run({
        'command': 'python3 -m http.server 8000 --bind 127.0.0.1',
        'keep_running': true,
        'port': 8000,
      }, 'call-a');
      await started.future;
      await shell.cancel();
      final request = calls.firstWhere((c) => c.$1 == 'start_job').$2['id'];
      final stop = calls.lastWhere((c) => c.$1 == 'stop_job').$2;
      expect(stop['request_id'], request);
      expect(stop.containsKey('job_id'), isFalse);
      release.complete({
        'status': 'cancelled',
        'stdout': '',
        'stderr': '',
        'exit_code': null,
        'truncated': false,
      });
      expect((await run)['status'], 'cancelled');
    });

    test('a port without keep_running is invalid', () async {
      final shell = WorkspaceShell(
        workspace,
        native: native,
        keepRunning: true,
      );
      await expectLater(
        shell.run({'command': 'x', 'port': 8000}, 'call4'),
        throwsA(isA<AgentFailure>()),
      );
      expect(calls, isEmpty);
    });
  });

  group('shell_jobs tool', () {
    late ToolRunner runner;
    setUp(() async {
      final journal = ToolJournal(MemoryPersistence());
      await journal.open();
      runner = ToolRunner(registry: registry(keep: true), journal: journal);
    });
    Future<Map<String, dynamic>> run(String call, Map<String, dynamic> args) =>
        runner.run(
          turnId: 'turn',
          callId: call,
          name: 'shell_jobs',
          arguments: args,
          approve: (_) async => true,
        );

    test('list returns the running job', () async {
      final result = await run('a', {'action': 'list'});
      expect(result['status'], 'completed');
      expect(result['data']['jobs'], [_job]);
    });

    test('stop stops it, and says so when nothing matched', () async {
      final stopped = await run('b', {
        'action': 'stop',
        'job_id': 'job-1a2b3c4d',
      });
      expect(stopped['data']['stopped'], true);
      final missed = await run('c', {'action': 'stop', 'job_id': 'job-other'});
      expect(missed['status'], 'failed');
      expect(missed['data']['stopped'], false);
      expect(missed['data']['error'], 'no_matching_job');
    });

    test('a stop that cannot confirm cleanup is not reported done', () async {
      final journal = ToolJournal(MemoryPersistence());
      await journal.open();
      final shell = WorkspaceShell(
        workspace,
        keepRunning: true,
        native: (method, args) async => method == 'stop_job'
            ? {'stopped': false, 'status': 'cleanup_unconfirmed'}
            : native(method, args),
      );
      final unconfirmed = ToolRunner(
        registry: ToolRegistry(
          snapshot: emptyLife,
          mutate: (_, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          workspace: workspace,
          shell: shell,
          browser: (_, _, _, _) async => {},
        ),
        journal: journal,
      );
      final result = await unconfirmed.run(
        turnId: 'turn',
        callId: 'd',
        name: 'shell_jobs',
        arguments: {'action': 'stop'},
        approve: (_) async => true,
      );
      expect(result['status'], 'outcome_unknown');
      expect(result['data']['error'], 'cleanup_unconfirmed');
    });

    test('a list the platform could not give is unknown, not empty', () async {
      final journal = ToolJournal(MemoryPersistence());
      await journal.open();
      final failing = ToolRunner(
        registry: ToolRegistry(
          snapshot: emptyLife,
          mutate: (_, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          workspace: workspace,
          shell: WorkspaceShell(
            workspace,
            keepRunning: true,
            native: (method, args) async => method == 'list_jobs'
                ? throw PlatformException(code: 'boom')
                : native(method, args),
          ),
          browser: (_, _, _, _) async => {},
        ),
        journal: journal,
      );
      final result = await failing.run(
        turnId: 'turn',
        callId: 'e',
        name: 'shell_jobs',
        arguments: {'action': 'list'},
        approve: (_) async => true,
      );
      expect(result['status'], 'outcome_unknown');
      expect(result['data']['jobs'], isNull);
    });

    test('a kept start refused for a taken port is recorded failed', () async {
      final journal = ToolJournal(MemoryPersistence());
      await journal.open();
      final refusing = ToolRunner(
        registry: ToolRegistry(
          snapshot: emptyLife,
          mutate: (_, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          workspace: workspace,
          shell: WorkspaceShell(
            workspace,
            keepRunning: true,
            native: (method, args) async => method == 'start_job'
                ? {
                    'status': 'failed',
                    'stdout': '',
                    'stderr': 'Port 8000 is already in use.',
                    'exit_code': null,
                    'truncated': false,
                  }
                : native(method, args),
          ),
          browser: (_, _, _, _) async => {},
        ),
        journal: journal,
      );
      final result = await refusing.run(
        turnId: 'turn',
        callId: 'f',
        name: 'shell_execute',
        arguments: {
          'command': 'python3 -m http.server 8000 --bind 127.0.0.1',
          'keep_running': true,
          'port': 8000,
        },
        approve: (_) async => true,
      );
      expect(result['status'], 'failed');
      expect(result['data']['stderr'], contains('in use'));
    });
  });

  group('ShellJobs', () {
    test('a list no platform answered is unknown, not empty', () async {
      final jobs = ShellJobs(
        (method, args) async => throw MissingPluginException(),
      );
      expect(await jobs.refresh(), isNull);
    });

    test('mirrors native lists and clears on stop', () async {
      final jobs = ShellJobs(native);
      expect(jobs.value, isNull);
      jobs.update([_job]);
      expect(jobs.value?.url, 'http://localhost:8000/');
      expect(jobs.value?.port, 8000);
      expect(await jobs.stop(jobs.value!.id), true);
      expect(jobs.value, isNull);
      jobs.update(const []);
      expect(jobs.value, isNull);
    });

    test('shows the command without NearSide\'s own setup line', () async {
      const setup = 'chmod 700 /workspace/.nova/bin/nova-browser || exit \$?\n';
      final stored = {..._job, 'command': '${setup}npm run dev'};
      final jobs = ShellJobs(
        (method, args) async => {
          'jobs': [stored],
        },
      );
      jobs.update([stored]);
      expect(jobs.value?.command, 'npm run dev');
      final listed = await jobs.refresh();
      expect(listed?.single['command'], 'npm run dev');
    });

    test('says what leaving the Space would stop', () {
      final jobs = ShellJobs(native);
      expect(jobs.leaveLoss('zh'), isNull);
      jobs.update([_job]);
      expect(jobs.leaveLoss('zh'), '正在运行的本地服务会停止。');
      expect(jobs.leaveLoss('en'), contains('local server'));
      jobs.update([
        {'job_id': 'job-2', 'command': 'python3 worker.py'},
      ]);
      expect(jobs.leaveLoss('en'), contains('command'));
    });
  });

  group('ShellJobPill', () {
    Widget app(ShellJobs jobs, {ValueChanged<String>? onOpen}) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: ShellJobPill(jobs: jobs, onOpen: onOpen),
        ),
      ),
    );

    testWidgets('shows nothing without a job', (tester) async {
      await tester.pumpWidget(app(ShellJobs(native)));
      expect(find.byKey(const ValueKey('shellJob.label')), findsNothing);
      expect(find.byKey(const ValueKey('shellJob.stop')), findsNothing);
    });

    testWidgets('a server opens in the browser on tap', (tester) async {
      final jobs = ShellJobs(native)..update([_job]);
      String? opened;
      await tester.pumpWidget(app(jobs, onOpen: (url) => opened = url));
      expect(find.textContaining('本地服务运行中'), findsOneWidget);
      expect(find.textContaining('localhost:8000'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('shellJob.label')));
      expect(opened, 'http://localhost:8000/');
    });

    testWidgets('a server still starting shows no address', (tester) async {
      final jobs = ShellJobs(native)
        ..update([
          {
            'job_id': 'job-3',
            'command': 'python3 -m http.server 8000',
            'port': 8000,
            'starting': true,
          },
        ]);
      String? opened;
      await tester.pumpWidget(app(jobs, onOpen: (url) => opened = url));
      expect(find.textContaining('localhost:8000'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('shellJob.label')));
      expect(opened, isNull);
    });

    testWidgets('a command without a port says so', (tester) async {
      final jobs = ShellJobs(native)
        ..update([
          {'job_id': 'job-2', 'command': 'python3 worker.py'},
        ]);
      await tester.pumpWidget(app(jobs));
      expect(find.textContaining('后台命令运行中'), findsOneWidget);
      expect(find.textContaining('python3 worker.py'), findsOneWidget);
    });

    testWidgets('× stops at once, offers a restart, then leaves', (
      tester,
    ) async {
      final jobs = ShellJobs(native)..update([_job]);
      await tester.pumpWidget(app(jobs));
      await tester.tap(find.byKey(const ValueKey('shellJob.stop')));
      await tester.pumpAndSettle();
      expect(calls.last.$1, 'stop_job');
      expect(find.text('已停止'), findsOneWidget);
      expect(find.byKey(const ValueKey('shellJob.restart')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('shellJob.restart')));
      await tester.pumpAndSettle();
      expect(calls.last.$1, 'restart_job');
      expect(find.text('已停止'), findsNothing);

      jobs.update([_job]);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shellJob.stop')));
      await tester.pumpAndSettle();
      await tester.pump(shellJobUndoWindow);
      await tester.pumpAndSettle();
      expect(find.text('已停止'), findsNothing);
      expect(find.byKey(const ValueKey('shellJob.restart')), findsNothing);
    });

    testWidgets('a restart that fails says so and can be retried', (
      tester,
    ) async {
      var refuse = true;
      final jobs = ShellJobs((method, args) async {
        calls.add((method, args));
        if (method == 'restart_job' && refuse) {
          return {
            'status': 'failed',
            'stdout': '',
            'stderr': 'Port 8000 is already in use.',
          };
        }
        return native(method, args);
      })..update([_job]);
      await tester.pumpWidget(app(jobs));
      await tester.tap(find.byKey(const ValueKey('shellJob.stop')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shellJob.restart')));
      await tester.pumpAndSettle();
      expect(find.text('没能重新启动'), findsOneWidget);
      expect(find.byKey(const ValueKey('shellJob.restart')), findsOneWidget);

      refuse = false;
      await tester.tap(find.byKey(const ValueKey('shellJob.restart')));
      await tester.pumpAndSettle();
      expect(calls.last.$1, 'restart_job');
      expect(find.text('没能重新启动'), findsNothing);
      expect(find.text('已停止'), findsNothing);
      await tester.pump(shellJobUndoWindow);
    });

    testWidgets('reports its height, so the browser picture keeps clear', (
      tester,
    ) async {
      final jobs = ShellJobs(native);
      await tester.pumpWidget(app(jobs));
      await tester.pump();
      expect(jobs.pillExtent.value, 0);
      jobs.update([
        {
          'job_id': 'job-2',
          'command': List.filled(12, 'python3 worker.py --flag').join(' '),
        },
      ]);
      await tester.pumpAndSettle();
      final row = jobs.pillExtent.value;
      expect(row, greaterThan(36));
      // Expanded to several lines, it reports the taller height.
      await tester.tap(find.byKey(const ValueKey('shellJob.label')));
      await tester.pumpAndSettle();
      expect(jobs.pillExtent.value, greaterThan(row + 10));
      await tester.tap(find.byKey(const ValueKey('shellJob.stop')));
      await tester.pumpAndSettle();
      // Restart sits where the picture would; it stays clear until it goes.
      expect(jobs.pillExtent.value, greaterThan(0));
      await tester.pump(shellJobUndoWindow);
      await tester.pumpAndSettle();
      expect(jobs.pillExtent.value, 0);
    });

    testWidgets('offers the restart only once the stop answers', (
      tester,
    ) async {
      final answer = Completer<Map<String, dynamic>>();
      final jobs = ShellJobs(
        (method, args) async =>
            method == 'stop_job' ? answer.future : native(method, args),
      )..update([_job]);
      await tester.pumpWidget(app(jobs));
      await tester.tap(find.byKey(const ValueKey('shellJob.stop')));
      await tester.pump();
      expect(find.byKey(const ValueKey('shellJob.restart')), findsNothing);
      expect(find.textContaining('本地服务运行中'), findsOneWidget);
      answer.complete({'stopped': false, 'status': 'cleanup_unconfirmed'});
      await tester.pumpAndSettle();
      expect(find.text('已停止，但没能确认进程都已退出'), findsOneWidget);
      expect(find.byKey(const ValueKey('shellJob.restart')), findsOneWidget);
      await tester.pump(shellJobUndoWindow);
    });

    testWidgets('a long note wraps and keeps Restart on a narrow screen', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final jobs = ShellJobs(
        (method, args) async => method == 'stop_job'
            ? {'stopped': false, 'status': 'cleanup_unconfirmed'}
            : native(method, args),
      )..update([_job]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ShellJobPill(jobs: jobs, language: 'en'),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('shellJob.stop')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.text('Stopped, but not every process was confirmed gone'),
        findsOneWidget,
      );
      final restart = tester.getRect(
        find.byKey(const ValueKey('shellJob.restart')),
      );
      expect(restart.right, lessThanOrEqualTo(320));
      expect(restart.width, greaterThan(40));
      await tester.pump(shellJobUndoWindow);
    });

    testWidgets('a stop that did not happen leaves it running', (tester) async {
      final jobs = ShellJobs(
        (method, args) async => method == 'stop_job'
            ? throw PlatformException(code: 'boom')
            : native(method, args),
      )..update([_job]);
      await tester.pumpWidget(app(jobs));
      await tester.tap(find.byKey(const ValueKey('shellJob.stop')));
      await tester.pumpAndSettle();
      expect(find.textContaining('本地服务运行中'), findsOneWidget);
      expect(find.text('已停止'), findsNothing);
    });

    testWidgets('a job ending on its own just leaves', (tester) async {
      final jobs = ShellJobs(native)..update([_job]);
      await tester.pumpWidget(app(jobs));
      jobs.update(const []);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('shellJob.label')), findsNothing);
      expect(find.text('已停止'), findsNothing);
    });
  });
}
