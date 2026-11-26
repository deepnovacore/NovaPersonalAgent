import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'agent_core_test.dart' show MemoryPersistence;

ToolRegistry _registry({
  bool find = true,
  bool call = true,
  Future<Map<String, dynamic>> Function(Map<String, dynamic>, String)? onFind,
}) => ToolRegistry(
  snapshot: () => {},
  mutate: (_, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  automaticExecution: true,
  placeCall: call ? (_) async => {'status': 'declined'} : null,
  findNumber: find
      ? (onFind ?? (_, _) async => {'status': 'completed', 'candidates': []})
      : null,
);

List<String> _issues(
  String tool,
  Map<String, dynamic> args, [
  ToolRegistry? r,
]) {
  try {
    (r ?? _registry()).resolve(tool, args);
  } on ToolArgumentsInvalid catch (failure) {
    return failure.issues.map((e) => '$e').toList();
  }
  return [];
}

void main() {
  const call = {'number': '+15555550100', 'goal': '订位'};
  const candidate = {'name': '小店', 'number': '+15555550100', 'address': '一号路'};

  test('phone_find_number exists only with its callback', () {
    expect(
      _registry().definitions.map((e) => e.wireName),
      contains('phone_find_number'),
    );
    expect(
      _registry(find: false).definitions.map((e) => e.wireName),
      isNot(contains('phone_find_number')),
    );
    final tool = _registry().definitions.singleWhere(
      (e) => e.name == 'phone.find_number',
    );
    expect(tool.risk, 'read');
    expect(tool.eachApproval, isFalse);
    expect(tool.wire['function']['description'], contains('read-only'));
  });

  test('find_number arguments are validated', () {
    const t = 'phone_find_number';
    expect(_issues(t, {'business': '小店'}), isEmpty);
    expect(
      _issues(t, {'business': '小店', 'area': '上海', 'app_name': '高德地图'}),
      isEmpty,
    );
    expect(_issues(t, {}), ['business:missing']);
    expect(_issues(t, {'business': 'x' * 81}), [
      'business:too_long(string,81)',
    ]);
    expect(_issues(t, {'business': '小店', 'app_name': 'x' * 41}), [
      'app_name:too_long(string,41)',
    ]);
    expect(_issues(t, {'business': '小店', 'number': '1'}), [
      'number:unknown_field(string)',
    ]);
  });

  test('phone_call description points to find_number, not a web search', () {
    final description =
        _registry().definitions
                .singleWhere((e) => e.name == 'phone.call')
                .wire['function']['description']
            as String;
    expect(description, contains('phone_find_number'));
    expect(description, contains('candidates'));
    expect(description, isNot(contains('bing')));
  });

  test('phone_call accepts well-formed candidates', () {
    expect(
      _issues('phone_call', {
        ...call,
        'candidates': [candidate],
      }),
      isEmpty,
    );
    expect(
      _issues('phone_call', {
        ...call,
        'candidates': [
          {'name': '甲', 'number': '1'},
          candidate,
          candidate,
        ],
      }),
      isEmpty,
    );
  });

  test('phone_call rejects malformed candidates before anything runs', () {
    List<String> bad(Object? candidates) =>
        _issues('phone_call', {...call, 'candidates': candidates});
    expect(bad('+15555550100'), ['candidates:wrong_type(string)']);
    expect(bad([candidate, candidate, candidate, candidate]), [
      'candidates:out_of_range(array)',
    ]);
    expect(bad(['+15555550100']), ['candidates:wrong_type(array)']);
    expect(
      bad([
        {'name': '甲'},
      ]),
      ['candidates:wrong_type(array)'],
    );
    expect(
      bad([
        {'name': '', 'number': '1'},
      ]),
      ['candidates:wrong_type(array)'],
    );
    expect(
      bad([
        {...candidate, 'extra': 'x'},
      ]),
      ['candidates:wrong_type(array)'],
    );
    expect(
      bad([
        {...candidate, 'number': 5},
      ]),
      ['candidates:wrong_type(array)'],
    );
    expect(
      bad([
        {...candidate, 'name': 'x' * 81},
      ]),
      ['candidates:wrong_type(array)'],
    );
    expect(
      bad([
        {...candidate, 'address': 'x' * 121},
      ]),
      ['candidates:wrong_type(array)'],
    );
  });

  for (final tool in ['phone_find_number', 'phone_call']) {
    testWidgets('$tool is not cut off by the 65 second tool timeout', (
      tester,
    ) async {
      final journal = ToolJournal(MemoryPersistence());
      await journal.open();
      final registry = _registry(
        onFind: (_, _) async {
          await Future<void>.delayed(const Duration(seconds: 120));
          return {'status': 'completed', 'candidates': []};
        },
      );
      final registryWithSlowCall = ToolRegistry(
        snapshot: () => {},
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        automaticExecution: true,
        placeCall: (_) async {
          await Future<void>.delayed(const Duration(seconds: 120));
          return {'status': 'completed'};
        },
      );
      final runner = ToolRunner(
        registry: tool == 'phone_call' ? registryWithSlowCall : registry,
        journal: journal,
      );
      final future = runner.run(
        turnId: 't',
        callId: 'c',
        name: tool,
        arguments: tool == 'phone_call' ? call : {'business': '小店'},
        approve: (_) async => true,
      );
      await tester.pump(const Duration(seconds: 70));
      await tester.pump(const Duration(seconds: 60));
      final result = await future;
      expect(result['status'], 'completed');
    });
  }
}
