import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/schedule_wake.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/context/secure_persistence.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/agent_core/scheduled_agent_runner.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/background_owner.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/proactive_inbox.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'local_life_test.dart' show MemoryLifePersistence;

/// 15 §3.2: a synced Space's decision, scripted.
class _Gate implements ScheduleSpaceGate {
  String next = 'wait';
  final reported = <(String, String?)>[];
  @override
  Future<String> gate(
    Map<String, dynamic> run, {
    required bool foreground,
  }) async => next;
  @override
  Future<void> finished(
    Map<String, dynamic> run,
    Future<String?> Function() result,
  ) async {
    if (reported.any((r) => r.$1 == run['run_id'])) return;
    reported.add((run['run_id'] as String, await result()));
  }

  String? refuse;
  final asked = <String>[], claimed = <String>[];
  @override
  Future<String?> beforeManual(String scheduleId) async {
    asked.add(scheduleId);
    return refuse;
  }

  @override
  void claimManual(Map<String, dynamic> run) =>
      claimed.add(run['run_id'] as String);
}

class FixtureSettings extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => ModelConfiguration(
    endpoint: 'https://model.invalid',
    model: 'fixture',
    key: 'fixture-key',
  );
}

/// Leaves the app while a request is in flight.
class _Leaving extends ScheduleModel {
  void Function()? leave;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration config,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) {
    leave?.call();
    return super.stream(config, messages, tools: tools);
  }
}

class ScheduleModel extends ModelClient {
  int calls = 0;
  bool write = false;
  String? tool, arguments;
  List<String> advertised = [];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration config,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    advertised = tools.map((t) => t['function']['name'] as String).toList();
    calls++;
    if (calls == 1) {
      yield {
        'tool_calls': [
          {
            'index': 0,
            'id': 'call',
            'function': {
              'name': tool ?? (write ? 'life_create' : 'life_list'),
              'arguments':
                  arguments ??
                  (write
                      ? '{"kind":"todo","title":"Needs approval"}'
                      : '{"kind":"todo"}'),
            },
          },
        ],
      };
    } else {
      yield {'content': 'Read the authorized local tasks.'};
    }
  }
}

class LocalSettings extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => ModelConfiguration(
    endpoint: localModelEndpoint,
    model: 'qwen3.5-2b-mlx',
    key: '',
    protocol: ModelProtocol.local,
  );
}

class BrokenSettings extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => throw StateError('keychain');
}

class RecordingWake extends ScheduleWake {
  int waiting = 0;
  final waitingReasons = <String?>[];
  final results = <(String, String, String)>[];
  @override
  Future<void> notifyWaiting({String? reason}) async {
    waiting++;
    waitingReasons.add(reason);
  }

  @override
  Future<void> notifyResult(
    String id,
    String title,
    String body, {
    String? remind,
    String? message,
  }) async {
    results.add((id, title, body));
    reminds.add(remind);
    messages.add(message);
  }

  final reminds = <String?>[];
  final messages = <String?>[];
}

const _writeFile = '{"path":"note.txt","content":"written"}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  for (final grantWorkspace in [false, true]) {
    test(
      'scheduled workspace tools require explicit grant: $grantWorkspace',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'schedule-workspace-',
        );
        addTearDown(() => root.delete(recursive: true));
        var now = DateTime.utc(2026, 10, 17, 8);
        final life = LifeHost(repository: LocalLife(MemoryLifePersistence()));
        await life.open();
        life.didChangeAppLifecycleState(AppLifecycleState.paused);
        addTearDown(life.dispose);
        final repo = ScheduleRepository(
          MemoryLifePersistence(),
          deviceId: 'phone',
          clock: ScheduleClock(),
          now: () => now,
        );
        await repo.open();
        await repo.create({
          'title': 'Fixture',
          'goal': 'Read tasks',
          'acceptance': 'Summary',
          'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
          'provider': 'https://model.invalid|fixture',
          'context': {
            'life': true,
            'web': false,
            if (grantWorkspace) 'workspace': true,
          },
          'permission': 'auto',
        });
        final model = ScheduleModel();
        final runner = ScheduledAgentRunner(
          repo,
          life,
          FixtureSettings(),
          workspace: AgentWorkspace(root),
          clientFactory: () => model,
        );
        addTearDown(runner.dispose);
        now = DateTime.utc(2026, 10, 17, 9);
        await runner.wake();
        for (final name in [
          'file_read',
          'file_write',
          'file_edit',
          'shell_execute',
        ]) {
          expect(model.advertised.contains(name), grantWorkspace, reason: name);
        }
        expect(model.advertised, isNot(contains('web_fetch')));
        expect(model.advertised, isNot(contains('web_search')));
        expect(model.advertised.where((n) => n.startsWith('memory_')), isEmpty);
        expect(repo.runs.single['status'], 'completed');
      },
    );
  }
  test(
    'in a synced Space a queued run waits for the gate, runs once it says so, '
    'and is settled when another device has it',
    () async {
      BackgroundGate.shared = () => true;
      addTearDown(BackgroundGate.reset);
      var now = DateTime.utc(2026, 10, 17, 8);
      final life = LifeHost(repository: LocalLife(MemoryLifePersistence()));
      await life.open();
      final repo = ScheduleRepository(
        MemoryLifePersistence(),
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => now,
      );
      await repo.open();
      final input = {
        'title': 'Fixture',
        'goal': 'Read local tasks',
        'acceptance': 'Summary',
        'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
        'provider': ScheduleRepository.spaceProvider,
        'context': {'life': true, 'web': false},
      };
      await repo.create(input);
      final model = ScheduleModel(),
          runner = ScheduledAgentRunner(
            repo,
            life,
            FixtureSettings(),
            clientFactory: () => model,
          );
      now = DateTime.utc(2026, 10, 17, 9);
      // No Space link (the headless engine, a cold start): nothing is
      // collected or started.
      await runner.wake();
      expect(repo.runs, isEmpty);
      final gate = _Gate();
      runner.space = gate;
      await runner.wake();
      expect(repo.runs.single['status'], 'claimed');
      expect(model.calls, 0);
      // Won: it runs on the phone's current model, and the result is reported.
      gate.next = 'run';
      await runner.wake();
      expect(repo.runs.single['status'], 'completed');
      expect(gate.reported.single.$1, repo.runs.single['run_id']);
      // The next day another device has it.
      gate.next = 'skip';
      now = DateTime.utc(2026, 10, 18, 9);
      await runner.wake();
      expect(repo.runs.last['status'], 'skipped');
      expect(repo.runs.last['reason'], 'ran_elsewhere');
      runner.dispose();
      life.dispose();
    },
  );
  test('"立即执行" in a synced Space reads the log first, is refused when '
      'paused there, and otherwise claims its slot and reports', () async {
    BackgroundGate.shared = () => true;
    addTearDown(BackgroundGate.reset);
    final life = LifeHost(repository: LocalLife(MemoryLifePersistence()));
    await life.open();
    addTearDown(life.dispose);
    final repo = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => DateTime.utc(2026, 10, 17, 8, 0, 0, 1, 1),
    );
    await repo.open();
    final id =
        (await repo.create({
              'title': 'Fixture',
              'goal': 'Read local tasks',
              'acceptance': 'Summary',
              'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
              'provider': ScheduleRepository.spaceProvider,
              'context': {'life': true, 'web': false},
            }))['id']
            as String;
    final model = ScheduleModel(),
        runner = ScheduledAgentRunner(
          repo,
          life,
          FixtureSettings(),
          clientFactory: () => model,
        );
    addTearDown(runner.dispose);
    final gate = _Gate()..refuse = 'schedule_paused';
    runner.space = gate;
    await expectLater(runner.runNow(id), throwsA(isA<StateError>()));
    expect(gate.asked, [id]);
    expect(repo.runs, isEmpty);
    expect(model.calls, 0);
    gate.refuse = null;
    final runId = await runner.runNow(id);
    expect(gate.claimed, [runId]);
    final run = repo.runs.single;
    expect(run['status'], 'completed');
    // A whole-millisecond slot, as the log's claims name it.
    expect(run['slot']['scheduled_at'], '2026-10-17T08:00:00.001Z');
    // Reported by the check that follows the run.
    await runner.wake();
    expect(gate.reported.single.$1, runId);
  });
  test(
    'due task invokes the ordinary model and journal once, then persists its terminal receipt',
    () async {
      var now = DateTime.utc(2026, 10, 17, 8);
      final life = LifeHost(repository: LocalLife(MemoryLifePersistence()));
      await life.open();
      life.didChangeAppLifecycleState(AppLifecycleState.paused);
      final repo = ScheduleRepository(
        MemoryLifePersistence(),
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => now,
      );
      await repo.open();
      await repo.create({
        'title': 'Fixture',
        'goal': 'Read local tasks',
        'acceptance': 'Summary',
        'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
        'provider': 'https://model.invalid|fixture',
        'context': {'life': true, 'web': false},
      });
      final model = ScheduleModel(),
          runner = ScheduledAgentRunner(
            repo,
            life,
            FixtureSettings(),
            clientFactory: () => model,
          );
      now = DateTime.utc(2026, 10, 17, 9);
      await runner.wake();
      expect(model.calls, 2);
      expect(repo.runs.single['status'], 'completed');
      expect(repo.runs.single['task_id'], isNotNull);
      expect(
        await runner.result(repo.runs.single['run_id'] as String),
        contains('Read the authorized local tasks.'),
      );
      await runner.wake();
      expect(model.calls, 2);

      final runId = repo.runs.single['run_id'] as String;
      final told = scheduleOutcomeMessage(
        repo.runs.single['definition'] as Map,
        'outcome_unknown',
      );
      // Its stored result holds no answer, or is gone: the page shows a
      // placeholder; the main conversation an unknown outcome and a shared
      // Space's log nothing.
      for (final empty in [true, false]) {
        final stored = SecureContextPersistence('nova.schedule.task.$runId');
        if (empty) {
          await stored.write(
            jsonEncode({
              'conversations': [
                {
                  'messages': [
                    {'role': 'user', 'content': 'Read local tasks'},
                  ],
                },
              ],
            }),
          );
        } else {
          await stored.delete();
        }
        expect(await runner.storedResult(runId), isNull);
        expect(
          await runner.result(runId),
          empty ? '暂无完整回复，请参考任务状态。' : '暂无已保存的结果。',
        );
        BackgroundGate.shared = () => true;
        addTearDown(BackgroundGate.reset);
        final gate = _Gate();
        runner.space = gate;
        await runner.wake();
        runner.space = null;
        BackgroundGate.reset();
        expect(gate.reported, [(runId, null)]);
        final dir = Directory.systemTemp.createTempSync('inbox');
        addTearDown(() => dir.deleteSync(recursive: true));
        final store = ConversationStore(MemoryPersistence());
        await store.open();
        final inbox = ScheduledResultsInbox(
          File('${dir.path}/proactive-delivered-v1.json'),
          now: () => now,
        );
        await inbox.sync(store, repo.runs, runner.storedResult);
        final message =
            (store.conversation(ConversationStore.mainId)['messages'] as List)
                .firstWhere((m) => m['id'] == 'scheduled-result:$runId');
        expect(message['proactive']['kind'], 'task_outcome');
        expect(message['content'], told);
      }
      runner.dispose();
      life.dispose();
    },
  );
  test(
    'cancel while awaiting approval persists control revision before a late acceptance',
    () async {
      var now = DateTime.utc(2026, 10, 17, 8);
      final life = LifeHost(repository: LocalLife(MemoryLifePersistence()));
      await life.open();
      life.didChangeAppLifecycleState(AppLifecycleState.paused);
      final repo = ScheduleRepository(
        MemoryLifePersistence(),
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => now,
      );
      await repo.open();
      await repo.create({
        'title': 'Fixture',
        'goal': 'Create a task',
        'acceptance': 'Pending',
        'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
        'provider': 'https://model.invalid|fixture',
        'context': {'life': true, 'web': false},
        'permission': 'confirm',
      });
      final model = ScheduleModel()..write = true;
      final runner = ScheduledAgentRunner(
        repo,
        life,
        FixtureSettings(),
        clientFactory: () => model,
      );
      final waiting = Completer<void>();
      runner.addListener(() {
        if (runner.pendingApproval != null && !waiting.isCompleted) {
          waiting.complete();
        }
      });
      now = DateTime.utc(2026, 10, 17, 9);
      final running = runner.wake();
      await waiting.future;
      final run = repo.runs.single;
      await runner.cancel(run['run_id'], 0);
      runner.approve(true);
      await running;
      expect(repo.runs.single['status'], 'cancelled');
      expect(life.snapshot()['todos'], isEmpty);
      runner.dispose();
      life.dispose();
    },
  );
  group('permission modes', () {
    late Directory root;
    late LifeHost life;
    late ScheduleRepository repo;
    late DateTime now;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('schedule-permission-');
      now = DateTime.utc(2026, 10, 17, 8);
      life = LifeHost(repository: LocalLife(MemoryLifePersistence()));
      await life.open();
      life.didChangeAppLifecycleState(AppLifecycleState.paused);
      repo = ScheduleRepository(
        MemoryLifePersistence(),
        deviceId: 'phone',
        clock: ScheduleClock(),
        now: () => now,
        purgeRun: purgeScheduleRunStorage,
      );
      await repo.open();
    });
    tearDown(() async {
      life.dispose();
      await root.delete(recursive: true);
    });
    Future<void> create(
      String? permission, {
      bool life = true,
      bool messages = false,
    }) => repo.create({
      'title': 'Fixture',
      'goal': 'Work',
      'acceptance': 'Summary',
      'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
      'provider': 'https://model.invalid|fixture',
      'context': {
        'life': life,
        'web': true,
        'workspace': true,
        if (messages) 'messages': true,
      },
      'permission': ?permission,
    });
    ScheduledAgentRunner runner(
      ScheduleModel model, {
      bool headless = false,
      ScheduleWake? wake,
      ModelSettings? settings,
    }) {
      final value = ScheduledAgentRunner(
        repo,
        life,
        settings ?? FixtureSettings(),
        workspace: AgentWorkspace(root),
        clientFactory: () => model,
        headless: headless,
        nativeWake: wake,
      );
      addTearDown(value.dispose);
      return value;
    }

    Future<ApprovalOffer> approval(ScheduledAgentRunner runner) {
      final waiting = Completer<ApprovalOffer>();
      runner.addListener(() {
        if (runner.pendingApproval != null && !waiting.isCompleted) {
          waiting.complete(runner.pendingApproval);
        }
      });
      return waiting.future;
    }

    File note() => File('${root.path}/note.txt');
    const writes = [
      'file_write',
      'file_edit',
      'shell_execute',
      'life_create',
      'life_update',
    ];

    // What NovaBackgroundExecution answers: no first lease off screen.
    List<String> nativeLease({required bool onScreen}) {
      const channel = MethodChannel('nova/execution/v1');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'begin'
            ? {'mode': onScreen ? 'background_network' : 'foreground_required'}
            : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      return calls;
    }

    void onIos() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
    }

    for (final headless in [true, false]) {
      test('an OS wake runs without a lease (headless: $headless)', () async {
        onIos();
        final calls = nativeLease(onScreen: false);
        await create(null);
        final value = runner(ScheduleModel(), headless: headless);
        // The headless engine gets no lifecycle callbacks.
        headless
            ? value.start()
            : value.didChangeAppLifecycleState(AppLifecycleState.paused);
        now = DateTime.utc(2026, 10, 17, 9);
        await value.osWake();
        expect(repo.runs.single['status'], 'completed');
        expect(calls, isEmpty);
      });
    }
    for (final state in [
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
    ]) {
      test('a run started while ${state.name} takes the iOS lease', () async {
        onIos();
        final calls = nativeLease(onScreen: true);
        await create(null);
        final value = runner(ScheduleModel());
        value.didChangeAppLifecycleState(state);
        now = DateTime.utc(2026, 10, 17, 9);
        await value.wake();
        expect(calls.first, 'begin');
        expect(calls.last, 'end');
      });
    }
    test('off screen without an OS wake, a queued iOS run waits', () async {
      onIos();
      nativeLease(onScreen: true);
      await create(null);
      await create(null);
      final model = _Leaving();
      final value = runner(model);
      model.leave = () =>
          value.didChangeAppLifecycleState(AppLifecycleState.paused);
      now = DateTime.utc(2026, 10, 17, 9);
      await value.wake();
      expect(repo.runs.map((r) => r['status']), ['completed', 'claimed']);
      // A Space sync wakes the runner off screen too.
      await value.wake();
      expect(repo.runs.last['status'], 'claimed');
      model.leave = null;
      value.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await value.wake();
      expect(repo.runs.last['status'], 'completed');
    });
    test('a task with the messages scope is offered messages.read, read '
        'where they are (board connector-read-1211)', () async {
      await create(null, messages: true);
      final model = ScheduleModel()
        ..tool = 'messages_read'
        ..arguments = '{}';
      String? provider;
      final value = runner(model)
        ..readMessages = (args, p) async {
          provider = p;
          return {'available': true, 'messages': const []};
        };
      now = DateTime.utc(2026, 10, 17, 9);
      await value.wake();
      expect(model.advertised, contains('messages_read'));
      expect(provider, 'https://model.invalid|fixture');
      expect(repo.runs.single['status'], 'completed');
      // Without the messages scope a task does not read them, as on the
      // computer.
      await create(null);
      final plain = ScheduleModel();
      final other = runner(plain)..readMessages = (_, _) async => {};
      now = DateTime.utc(2026, 10, 18, 9);
      await other.wake();
      expect(plain.advertised, isNot(contains('messages_read')));
    });
    test('the background engine, which cannot read messages, defers a task '
        'that needs them; the app resumes it', () async {
      await create(null, messages: true);
      final background = ScheduleModel();
      final wake = RecordingWake();
      now = DateTime.utc(2026, 10, 17, 9);
      await runner(background, headless: true, wake: wake).wake();
      expect(repo.runs.single['status'], 'deferred');
      expect(repo.runs.single['reason'], 'messages_require_foreground');
      // The notice says to open the app, not that a confirmation waits.
      expect(wake.waitingReasons, ['messages_require_foreground']);
      expect(background.advertised, isEmpty, reason: 'no request was made');
      final front = ScheduleModel()
        ..tool = 'messages_read'
        ..arguments = '{}';
      final value = runner(front)
        ..readMessages = (_, _) async => {
          'available': true,
          'messages': const [],
        };
      await value.wake();
      expect(front.advertised, contains('messages_read'));
      expect(repo.runs.single['status'], 'completed');
    });
    test('the background engine runs a task that reads no messages at '
        'once', () async {
      await create(null);
      final background = ScheduleModel();
      now = DateTime.utc(2026, 10, 17, 9);
      await runner(background, headless: true).wake();
      expect(repo.runs.single['status'], 'completed');
      expect(background.advertised, isNot(contains('messages_read')));
    });
    test('read-only (the default) advertises no writing tool', () async {
      await create(null);
      final model = ScheduleModel();
      now = DateTime.utc(2026, 10, 17, 9);
      await runner(model).wake();
      expect(model.advertised, containsAll(['file_read', 'life_list']));
      // The web scope covers looking things up as well as reading a page.
      expect(model.advertised, containsAll(['web_search', 'web_fetch']));
      for (final name in writes) {
        expect(model.advertised, isNot(contains(name)), reason: name);
      }
      expect(repo.runs.single['status'], 'completed');
    });
    test('a run searches through the search the app gave it', () async {
      await create('auto');
      final model = ScheduleModel()
        ..tool = 'web_search'
        ..arguments = '{"query":"今日要闻"}';
      final asked = <String>[];
      final value = runner(model)
        ..search = (query, count) async {
          asked.add(query);
          return {'status': 'completed', 'results': []};
        };
      now = DateTime.utc(2026, 10, 17, 9);
      await value.wake();
      expect(asked, ['今日要闻']);
      expect(repo.runs.single['status'], 'completed');
    });
    test('confirm asks before every non-read tool, then runs it', () async {
      await create('confirm');
      final model = ScheduleModel()
        ..tool = 'file_write'
        ..arguments = _writeFile;
      final value = runner(model);
      final asked = approval(value);
      now = DateTime.utc(2026, 10, 17, 9);
      final running = value.wake();
      expect((await asked).tool, 'file.write');
      expect(model.advertised, containsAll(writes));
      expect(note().existsSync(), false);
      value.approve(true);
      await running;
      expect(note().readAsStringSync(), 'written');
      expect(repo.runs.single['status'], 'completed');
    });
    test('automatic execution never asks, for files or life writes', () async {
      await create('auto');
      final model = ScheduleModel()
        ..tool = 'file_write'
        ..arguments = _writeFile;
      final value = runner(model, headless: true);
      var asked = false;
      value.addListener(() => asked |= value.pendingApproval != null);
      now = DateTime.utc(2026, 10, 17, 9);
      await value.wake();
      expect(asked, false);
      expect(note().readAsStringSync(), 'written');
      expect(repo.runs.single['status'], 'completed');
      final lifeModel = ScheduleModel()..write = true;
      final front = runner(lifeModel);
      front.addListener(() => asked |= front.pendingApproval != null);
      now = DateTime.utc(2026, 10, 18, 9);
      await front.wake();
      expect(asked, false);
      expect((life.snapshot()['todos'] as List).length, 1);
      // The background engine cannot write Life, so it is not offered there.
      final background = ScheduleModel();
      now = DateTime.utc(2026, 10, 19, 9);
      await runner(background, headless: true).wake();
      expect(background.advertised, contains('file_write'));
      expect(background.advertised, isNot(contains('life_create')));
    });
    test(
      'a headless wake defers instead of waiting, and the foreground resumes it',
      () async {
        await create('confirm');
        final model = ScheduleModel()
          ..tool = 'file_write'
          ..arguments = _writeFile;
        final wake = RecordingWake();
        final background = runner(model, headless: true, wake: wake);
        now = DateTime.utc(2026, 10, 17, 9);
        await background.wake().timeout(const Duration(seconds: 20));
        expect(wake.waiting, 1);
        expect(wake.results, isEmpty);
        expect(note().existsSync(), false);
        expect(repo.runs.single['status'], 'deferred');
        expect(repo.runs.single['reason'], 'approval_requires_foreground');
        // Another background wake leaves it parked and silent.
        await background.wake();
        expect(wake.waiting, 1);
        final resumed = ScheduleModel()
          ..tool = 'file_write'
          ..arguments = _writeFile;
        final front = runner(resumed);
        final asked = approval(front);
        now = DateTime.utc(2026, 10, 17, 9, 20);
        final running = front.wake();
        await Future.any([asked, running]);
        expect(front.wakeError, isNull);
        front.approve(true);
        await running;
        expect(note().readAsStringSync(), 'written');
        expect(repo.runs.single['status'], 'completed');
      },
    );
    test('a backgrounded app parks the run until it is resumed', () async {
      await create('confirm');
      final model = ScheduleModel()
        ..tool = 'file_write'
        ..arguments = _writeFile;
      final wake = RecordingWake();
      final value = runner(model, wake: wake);
      value.didChangeAppLifecycleState(AppLifecycleState.paused);
      now = DateTime.utc(2026, 10, 17, 9);
      await value.wake().timeout(const Duration(seconds: 20));
      expect(repo.runs.single['status'], 'deferred');
      expect(wake.waiting, 1);
      model.calls = 0;
      final asked = approval(value);
      value.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await asked;
      value.approve(true);
      await value.wake();
      expect(note().readAsStringSync(), 'written');
      expect(repo.runs.single['status'], 'completed');
    });
    test('leaving the app before the first answer parks the run', () async {
      await create('confirm');
      final model = ScheduleModel()
        ..tool = 'file_write'
        ..arguments = _writeFile;
      final wake = RecordingWake();
      final value = runner(model, wake: wake);
      final asked = approval(value);
      now = DateTime.utc(2026, 10, 17, 9);
      final running = value.wake();
      await asked;
      value.didChangeAppLifecycleState(AppLifecycleState.paused);
      await running.timeout(const Duration(seconds: 20));
      expect(repo.runs.single['status'], 'deferred');
      expect(wake.waiting, 1);
      expect(note().existsSync(), false);
    });
    test('an unknown stored permission offers no writing tool', () async {
      await create('auto');
      now = DateTime.utc(2026, 10, 17, 9);
      final run = (await repo.claimDue()).single;
      (run['definition'] as Map)['permission'] = 'everything';
      final model = ScheduleModel();
      await runner(model).executeForTest(run);
      expect(model.advertised, contains('file_read'));
      for (final name in writes) {
        expect(model.advertised, isNot(contains(name)), reason: name);
      }
    });
    test(
      'an unreadable run fails alone and later runs still execute',
      () async {
        await create('auto');
        await create('auto');
        now = DateTime.utc(2026, 10, 17, 9);
        final claimed = await repo.claimDue();
        await SecureContextPersistence(
          'nova.schedule.task.${claimed.first['run_id']}',
        ).write('not json');
        await runner(ScheduleModel()).wake();
        expect(repo.run(claimed.first['run_id'])['status'], 'failed');
        expect(repo.run(claimed.last['run_id'])['status'], 'completed');
      },
    );
    test('a deferred run too old to resume is closed, not executed', () async {
      await create('confirm');
      final model = ScheduleModel()
        ..tool = 'file_write'
        ..arguments = _writeFile;
      final background = runner(model, headless: true, wake: RecordingWake());
      now = DateTime.utc(2026, 10, 17, 9);
      await background.wake();
      final late = ScheduleModel();
      now = DateTime.utc(2026, 10, 17, 12);
      await runner(late).wake();
      expect(late.calls, 0);
      expect(repo.runs.single['status'], 'failed');
    });
    test('a run that ends in the background says how it ended', () async {
      await create('auto');
      final wake = RecordingWake();
      now = DateTime.utc(2026, 10, 17, 9);
      await runner(ScheduleModel(), headless: true, wake: wake).wake();
      expect(repo.runs.single['status'], 'completed');
      final (id, title, body) = wake.results.single;
      expect(id, 'schedule.${repo.runs.single['run_id']}');
      expect(
        wake.messages.single,
        'scheduled-result:${repo.runs.single['run_id']}',
      );
      expect(title, contains('Fixture'));
      expect(body, isNotEmpty);
      final failed = RecordingWake();
      now = DateTime.utc(2026, 10, 18, 9);
      await runner(
        ScheduleModel(),
        headless: true,
        wake: failed,
        settings: BrokenSettings(),
      ).wake();
      expect(repo.runs.last['status'], 'failed');
      expect(failed.results.single.$2, isNot(wake.results.single.$2));
    });
    test('a run the system\'s time cut off says so, not a stop', () async {
      await create('auto');
      final model = _Leaving();
      final value = runner(model, headless: true);
      model.leave = () {
        model.leave = null;
        value.expire();
      };
      now = DateTime.utc(2026, 10, 17, 9);
      await value.wake();
      expect(repo.runs.single['status'], isNot('completed'));
      expect(repo.runs.single['reason'], 'background_expired');
    });
    test('a run that ends on screen posts no notification', () async {
      await create('auto');
      final wake = RecordingWake();
      now = DateTime.utc(2026, 10, 17, 9);
      await runner(ScheduleModel(), wake: wake).wake();
      expect(repo.runs.single['status'], 'completed');
      expect(wake.results, isEmpty);
    });
    test('an initialization error after binding fails the run', () async {
      await create('auto');
      final value = runner(ScheduleModel(), settings: BrokenSettings());
      now = DateTime.utc(2026, 10, 17, 9);
      await value.wake();
      expect(repo.runs.single['status'], 'failed');
      expect(repo.runs.single['reason'], 'initialization_failed');
      expect(value.wakeError, isNull);
    });
    for (final (name, provider, settings) in [
      (
        'bound to the on-device model',
        '$localModelEndpoint|qwen3.5-2b-mlx',
        LocalSettings(),
      ),
      (
        'whose selected model is now on-device',
        'https://model.invalid|fixture',
        LocalSettings(),
      ),
    ]) {
      test('a schedule $name fails before any task exists', () async {
        await repo.create({
          'title': 'Fixture',
          'goal': 'Work',
          'acceptance': 'Summary',
          'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
          'provider': provider,
          'context': {'life': true, 'web': false},
        });
        final model = ScheduleModel();
        now = DateTime.utc(2026, 10, 17, 9);
        await runner(model, settings: settings).wake();
        final run = repo.runs.single;
        expect(run['status'], 'failed');
        expect(run['reason'], 'local_model_unsupported');
        expect(run['task_id'], isNull, reason: 'no task created or bound');
        expect(model.calls, 0);
        final id = run['run_id'] as String;
        expect(
          await SecureContextPersistence('nova.schedule.task.$id').read(),
          isNull,
        );
      });
    }
    test('deleting a rule removes each run\'s keychain entries', () async {
      await create('auto');
      final value = runner(ScheduleModel());
      now = DateTime.utc(2026, 10, 17, 9);
      await value.wake();
      final id = repo.runs.single['run_id'] as String;
      Future<List<String?>> stored() => Future.wait([
        SecureContextPersistence('nova.schedule.task.$id').read(),
        SecureContextPersistence('nova.schedule.tools.$id').read(),
      ]);
      expect(await stored(), everyElement(isNotNull));
      final item = repo.items.single;
      await value.deleteSchedule(item['id'], item['revision']);
      expect(repo.items, isEmpty);
      expect(await stored(), everyElement(isNull));
    });
  });
  test('ordinary chat approval is unchanged without a caller policy', () async {
    final root = await Directory.systemTemp.createTemp('chat-approval-');
    addTearDown(() => root.delete(recursive: true));
    ToolRegistry registry({
      bool automatic = false,
      bool Function(ToolDefinition, Map<String, dynamic>)? policy,
    }) => ToolRegistry(
      snapshot: () => {},
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      workspace: AgentWorkspace(root),
      automaticExecution: automatic,
      requireApproval: policy,
    );
    Map<String, bool> asks(ToolRegistry registry) => {
      for (final tool in registry.definitions)
        if ([
          'file.read',
          'file.write',
          'file.edit',
          'life.list',
          'life.create',
          'web.fetch',
        ].contains(tool.name))
          tool.name: registry.needsApproval(tool, {
            'url': 'https://example.com/',
          }),
    };
    const chat = {
      'file.read': false,
      'file.write': false,
      'file.edit': false,
      'life.list': false,
      'life.create': true,
      'web.fetch': true,
    };
    expect(asks(registry()), chat);
    bool nonRead(ToolDefinition tool, Map<String, dynamic> _) =>
        tool.risk != 'read';
    expect(asks(registry(policy: nonRead)), {
      ...chat,
      'file.write': true,
      'file.edit': true,
    });
    // Automatic execution stays the chat meaning: nothing asks.
    expect(
      asks(registry(automatic: true, policy: nonRead)).values,
      everyElement(false),
    );
  });
}
