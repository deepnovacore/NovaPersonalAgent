import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/personal/life_reducer.dart';
import 'agent_core_test.dart' show MemoryPersistence;

ToolRegistry _android({void Function()? onRun}) => ToolRegistry(
  snapshot: () => {},
  mutate: (_, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  automaticExecution: true,
  requestDeviceTask: (_, _) async {
    onRun?.call();
    return {'status': 'completed'};
  },
);

ToolRegistry _ios() => ToolRegistry(
  snapshot: () => {},
  mutate: (_, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  automaticExecution: true,
  runChatTask: (_, _) async => {'status': 'completed'},
);

List<String> _issues(ToolRegistry registry, Map<String, dynamic> args) {
  try {
    registry.resolve('device_run_task', args);
  } on ToolArgumentsInvalid catch (failure) {
    expect(failure.code, 'invalid_tool_arguments');
    return failure.issues.map((e) => '$e').toList();
  }
  return [];
}

void main() {
  const valid = {
    'goal': '打开小红书，搜索申琼星',
    'app_name': '小红书',
    'acceptance': '小红书搜索结果页显示申琼星',
  };

  test('valid Android arguments resolve', () {
    expect(_issues(_android(), valid), isEmpty);
    expect(
      _issues(_android(), {...valid, 'target_package': 'com.xingin.xhs'}),
      isEmpty,
    );
  });

  test('each invalid shape names the field and problem, never the value', () {
    final registry = _android();
    expect(
      _issues(registry, {
        ...valid,
        'acceptance': ['已打开', '有结果'],
      }),
      ['acceptance:wrong_type(array)'],
    );
    expect(_issues(registry, {...valid, 'target_package': null}), [
      'target_package:wrong_type(null)',
    ]);
    expect(_issues(registry, {'goal': '打开小红书', 'app_name': '小红书'}), [
      'acceptance:missing',
    ]);
    expect(_issues(registry, {...valid, 'scope': 'nova'}), [
      'scope:unknown_field(string)',
    ]);
    expect(_issues(registry, {...valid, '申琼星': 1}), [
      '<unnamed>:unknown_field(integer)',
    ]);
    expect(_issues(registry, {...valid, 'goal': 'x' * 8001}), [
      'goal:too_long(string,8001)',
    ]);
    // Several problems are all reported, not just the first.
    expect(
      _issues(registry, {'goal': 7, 'app_name': '小红书'}),
      unorderedEquals(['acceptance:missing', 'goal:wrong_type(integer)']),
    );
  });

  test('iOS scope stays an enforced enum', () {
    const request = {
      'goal': 'Read note',
      'scope': 'nova',
      'acceptance': 'Done',
    };
    expect(_issues(_ios(), request), isEmpty);
    expect(_issues(_ios(), {...request, 'scope': 'shell'}), [
      'scope:bad_enum(string)',
    ]);
  });

  test('invalid arguments never write an intent or dispatch', () async {
    var runs = 0;
    final journal = ToolJournal(MemoryPersistence());
    await journal.open();
    final runner = ToolRunner(
      registry: _android(onRun: () => runs++),
      journal: journal,
    );
    Future<Map<String, dynamic>> run(Map<String, dynamic> args) => runner.run(
      turnId: 't',
      callId: 'c',
      name: 'device_run_task',
      arguments: args,
      approve: (_) async => true,
    );
    await expectLater(
      run({
        ...valid,
        'acceptance': ['已打开'],
      }),
      throwsA(isA<ToolArgumentsInvalid>()),
    );
    expect(journal.hasUnresolved, isFalse);
    expect(runs, 0);
    // A corrected call afterwards executes exactly once.
    expect((await run(valid))['status'], 'completed');
    expect((await run(valid))['status'], 'completed');
    expect(runs, 1);
  });

  for (final (platform, registry) in [
    ('android', _android()),
    ('ios', _ios()),
  ]) {
    test('$platform device_run_task description matches its schema', () {
      final tool = registry.definitions.singleWhere(
        (e) => e.name == 'device.run_task',
      );
      final function = tool.wire['function'] as Map;
      final description = function['description'] as String;
      final properties = (tool.parameters['properties'] as Map).keys;
      for (final field in properties) {
        expect(description, contains(field), reason: '$field undocumented');
      }
      for (final field in ['app_name', 'target_package', 'scope']) {
        expect(
          description.contains(field),
          properties.contains(field),
          reason: '$field described on the wrong platform',
        );
      }
      expect(description, contains('never a list'));
    });
  }

  group('life_create domain rules', () {
    List<String> lifeIssues(Map<String, dynamic> args) {
      final registry = ToolRegistry(
        snapshot: emptyLife,
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        automaticExecution: true,
      );
      try {
        registry.resolve('life_create', args);
      } on ToolArgumentsInvalid catch (failure) {
        expect(failure.tool, 'life_create');
        return failure.issues.map((e) => '$e').toList();
      }
      return [];
    }

    test(
      'a goal with a due date names the rule instead of a bare rejection',
      () {
        expect(
          lifeIssues({
            'kind': 'goal',
            'title': '两个月内每周跑步三次',
            'due': '2027-02-13',
            'success_criteria': '连续两个月，每周跑 3 次',
          }),
          ['due:due_only_for_todo(string)'],
        );
        expect(
          lifeIssues({
            'kind': 'idea',
            'title': '跑步',
            'remind_at': '2026-12-14T07:00:00+08:00',
          }),
          ['remind_at:remind_only_for_todo(string)'],
        );
        expect(
          lifeIssues({'kind': 'todo', 'title': '跑步', 'goal_id': 'missing'}),
          ['goal_id:goal_not_found(string)'],
        );
      },
    );

    test(
      'a goal filled out with empty strings names only what is really wrong',
      () {
        // What the model sent on 12-15 (strict calling fills every field).
        final args = <String, dynamic>{
          'importance': 'normal',
          'remind_at': '',
          'note': '',
          'title': '12 月晨跑三次',
          'goal_id': '',
          'kind': 'goal',
          'success_criteria': '2026 年 12 月内累计完成 3 次晨跑',
          'due': '2026-12-31',
        };
        expect(lifeIssues(Map.of(args)), ['due:due_only_for_todo(string)']);
        expect(lifeIssues(Map.of(args)..remove('due')), isEmpty);
      },
    );

    test('every Life rule a call breaks is named at once', () {
      expect(
        lifeIssues({
          'kind': 'idea',
          'title': '跑步',
          'due': '2026-12-31',
          'remind_at': '2026-12-14T07:00:00+08:00',
        }),
        unorderedEquals([
          'due:due_only_for_todo(string)',
          'remind_at:remind_only_for_todo(string)',
        ]),
      );
    });

    test('a field this kind does not take on update is named', () {
      final registry = ToolRegistry(
        snapshot: () => {
          ...emptyLife(),
          'todos': [
            {'id': 't1', 'version': 1, 'title': '跑步', 'status': 'open'},
          ],
        },
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        automaticExecution: true,
      );
      expect(
        () => registry.resolve('life_update', {
          'kind': 'todo',
          'id': 't1',
          'expected_version': 1,
          'success_criteria': '',
        }),
        throwsA(
          isA<ToolArgumentsInvalid>().having(
            (e) => e.issues.map((i) => '$i').toList(),
            'issues',
            ['success_criteria:invalid_field(string)'],
          ),
        ),
      );
    });

    test('a store failure is not reported as bad arguments', () {
      final registry = ToolRegistry(
        snapshot: () => {
          ...emptyLife(),
          'goals': [
            for (var i = 0; i < 200; i++)
              {'id': 'g$i', 'version': 1, 'title': '目标', 'status': 'active'},
          ],
        },
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        automaticExecution: true,
      );
      expect(
        () => registry.resolve('life_create', {'kind': 'goal', 'title': '跑步'}),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'store_capacity',
          ),
        ),
      );
      expect(
        () => ToolRegistry(
          snapshot: () => throw StateError('local_store_not_ready'),
          mutate: (_, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          automaticExecution: true,
        ).resolve('life_create', {'kind': 'goal', 'title': '跑步'}),
        throwsA(isA<StateError>()),
      );
    });

    test('the same goal without a due date resolves', () {
      expect(
        lifeIssues({
          'kind': 'goal',
          'title': '两个月内每周跑步三次',
          'success_criteria': '连续两个月，每周跑 3 次',
        }),
        isEmpty,
      );
    });

    test('the schema tells the model which kinds take due and goal_id', () {
      final registry = ToolRegistry(
        snapshot: emptyLife,
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
      );
      final create = registry.definitions.firstWhere(
        (e) => e.name == 'life.create',
      );
      final props = create.parameters['properties'] as Map;
      expect((props['due'] as Map)['description'], startsWith('Todo only'));
      expect(
        (props['goal_id'] as Map)['description'],
        startsWith('Todo or idea only'),
      );
    });
  });
}
