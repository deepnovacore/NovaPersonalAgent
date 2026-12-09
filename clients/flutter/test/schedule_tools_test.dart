import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/agent_core/schedule_tools.dart';
import 'package:nova_mobile/agent_core/scheduled_agent_runner.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/ui/connector_approval.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'local_life_test.dart' show MemoryLifePersistence;

class _Settings extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => ModelConfiguration(
    endpoint: 'https://model.invalid',
    model: 'fixture',
    key: 'fixture-key',
  );
}

const _morning = {
  'title': '早间简报',
  'goal': '看看今天的日程和天气，用三句话告诉我',
  'kind': 'daily',
  'time': '08:00',
  'life': true,
};

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<ScheduledAgentRunner> open(WidgetTester tester) async {
    // Fixture hosts can only compute UTC calendars.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      ScheduleClock.channel,
      (call) async => call.method == 'localTimezone' ? 'UTC' : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        ScheduleClock.channel,
        null,
      ),
    );
    final life = LifeHost(
      repository: LocalLife(MemoryLifePersistence()),
      backgroundReader: true,
    );
    final repository = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'phone',
      clock: ScheduleClock(),
    );
    await life.open();
    await repository.open();
    final runner = ScheduledAgentRunner(repository, life, _Settings());
    addTearDown(() {
      runner.dispose();
      repository.dispose();
      life.dispose();
    });
    return runner;
  }

  test('chat input becomes the same rule the manual form saves', () {
    final input = scheduleInputFromTool({
      ..._morning,
      'kind': 'weekly',
      'weekdays': [5, 1, 5, 9],
    }, 'Asia/Shanghai');
    expect(input['rule'], {
      'kind': 'weekly',
      'timezone': 'Asia/Shanghai',
      'time': '08:00',
      'weekdays': [1, 5],
    });
    expect(input['permission'], 'read_only');
    expect(input['context'], {'life': true, 'web': false, 'workspace': false});
    expect(input['acceptance'], scheduleDefaultAcceptance);
    expect(
      () => scheduleInputFromTool({..._morning, 'time': '8点'}, 'UTC'),
      throwsStateError,
    );
    expect(
      () => scheduleInputFromTool({..._morning, 'kind': 'weekly'}, 'UTC'),
      throwsStateError,
    );
  });

  test('create and delete always confirm; a chat cannot grant auto', () {
    final registry = ToolRegistry(
      snapshot: () => {},
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      automaticExecution: true,
      schedules: (_, _) async => {},
    );
    final tools = {for (final t in registry.definitions) t.name: t};
    expect(tools['schedule.create']!.alwaysConfirm, isTrue);
    expect(tools['schedule.delete']!.alwaysConfirm, isTrue);
    expect(registry.needsApproval(tools['schedule.create']!, _morning), isTrue);
    expect(
      () => registry.resolve('schedule_create', {
        ..._morning,
        'permission': 'auto',
      }),
      throwsA(isA<ToolArgumentsInvalid>()),
    );
  });

  test(
    'delete and resume cards show the saved rule, not the model\'s words',
    () {
      const rule = {
        'id': 'r1',
        'title': '周报',
        'goal': '整理这周做了什么',
        'permission': 'auto',
        'rule': {
          'kind': 'weekly',
          'timezone': 'UTC',
          'time': '17:00',
          'weekdays': [5],
        },
      };
      final delete = connectorApproval(
        'schedule.delete',
        {'id': 'r1'},
        'zh',
        schedule: rule,
      )!;
      expect(delete.title, '删除定时任务「周报」？');
      expect(delete.preview, contains('时间：每周五 17:00'));
      expect(delete.preview, contains('整理这周做了什么'));
      final resume = connectorApproval(
        'schedule.set_enabled',
        {'id': 'r1', 'enabled': true},
        'zh',
        schedule: rule,
      )!;
      expect(resume.preview, contains('会直接执行，不再询问'));
      // Without the saved rule there is no card to show.
      expect(connectorApproval('schedule.delete', {'id': 'r1'}, 'zh'), isNull);
    },
  );

  test('the card says when, what it uses and what it may change', () {
    final card = connectorApproval('schedule.create', {
      ..._morning,
      'kind': 'weekly',
      'weekdays': [1, 5],
    }, 'zh')!;
    expect(card.title, '新建定时任务「早间简报」？');
    expect(card.preview, contains('时间：每周一、五 08:00'));
    expect(card.preview, contains('会用到：本机事项'));
    expect(card.preview, contains('只读，不会改动任何东西'));
    expect(card.preview, contains('用三句话告诉我'));
    expect(card.verb, '允许');
  });

  testWidgets('nothing is saved until the user allows it', (tester) async {
    final runner = await open(tester);
    final journal = ToolJournal(MemoryPersistence());
    await journal.open();
    final tools = ToolRunner(
      registry: ToolRegistry(
        snapshot: () => {},
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        automaticExecution: true,
        schedules: (tool, args) => runScheduleTool(runner, tool, args),
      ),
      journal: journal,
    );
    final denied = await tools.run(
      turnId: 't1',
      callId: 'c',
      name: 'schedule_create',
      arguments: _morning,
      approve: (_) async => false,
    );
    expect(denied['status'], 'denied');
    expect(runner.repository.items, isEmpty);

    final allowed = await tools.run(
      turnId: 't2',
      callId: 'c',
      name: 'schedule_create',
      arguments: _morning,
      approve: (_) async => true,
    );
    expect(allowed['data']['status'], 'created');
    final item = runner.repository.items.single;
    expect(item['provider'], 'https://model.invalid|fixture');
    expect(item['rule']['timezone'], 'UTC');

    // An unknown rule is refused, and the step says so.
    final missing = await tools.run(
      turnId: 't3',
      callId: 'c',
      name: 'schedule_delete',
      arguments: {'id': 'nope'},
      approve: (_) async => true,
    );
    expect(missing['status'], 'failed');
    expect(runner.repository.items, hasLength(1));

    // Pausing runs at once; resuming asks, and a denial leaves it paused.
    await tools.run(
      turnId: 't4',
      callId: 'pause',
      name: 'schedule_set_enabled',
      arguments: {'id': item['id'], 'enabled': false},
      approve: (_) async => fail('pausing needs no card'),
    );
    expect(runner.repository.items.single['enabled'], isFalse);
    final resume = await tools.run(
      turnId: 't4',
      callId: 'resume',
      name: 'schedule_set_enabled',
      arguments: {'id': item['id'], 'enabled': true},
      approve: (_) async => false,
    );
    expect(resume['status'], 'denied');
    expect(runner.repository.items.single['enabled'], isFalse);

    // The same call in one turn runs again rather than replaying.
    final before = await tools.run(
      turnId: 't5',
      callId: 'a',
      name: 'schedule_list',
      arguments: {},
      approve: (_) async => true,
    );
    await runScheduleTool(runner, 'schedule.delete', {'id': item['id']});
    final after = await tools.run(
      turnId: 't5',
      callId: 'b',
      name: 'schedule_list',
      arguments: {},
      approve: (_) async => true,
    );
    expect(before['data']['items'], hasLength(1));
    expect(after['data']['items'], isEmpty);
  });

  test('without the scheduler the tools say so', () async {
    expect(await runScheduleTool(null, 'schedule.list', {}), {
      'available': false,
      'reason': 'schedules_unavailable',
    });
  });

  testWidgets('a schedule made in a task chat keeps that chat', (tester) async {
    final runner = await open(tester);
    final inTask = await runScheduleTool(
      runner,
      'schedule.create',
      Map.of(_morning),
      conversation: 'chat:task',
    );
    final inMain = await runScheduleTool(runner, 'schedule.create', {
      ..._morning,
      'title': '晚间',
    });
    Map item(Object? id) =>
        runner.repository.items.singleWhere((e) => e['id'] == id);
    expect(item(inTask['id'])['setup_conversation'], 'chat:task');
    expect(item(inMain['id']).containsKey('setup_conversation'), isFalse);
  });
}
