// The iPhone writes its Reminders app with reminders_save, one confirmed
// EventKit write like calendar_save, instead of a native chat task.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/native_item_titles.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/ui/connector_approval.dart';
import 'package:nova_mobile/ui/native_abilities.dart';

class _Agent implements LocalAgent {
  _Agent([this.refuse]);
  final String? refuse;
  final calls = <(String, Map<String, dynamic>)>[];
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add((method, input));
    if (refuse != null) throw PlatformException(code: refuse!);
    return {'id': 'r1', 'title': 'Buy milk', 'version': 'v1'};
  }
}

ToolRegistry _registry(_Agent agent) => ToolRegistry(
  snapshot: () => {},
  mutate: (_, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  automaticExecution: true,
  writeNative: (input) => saveNativeCalendar(agent, input),
);

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    NativeItemTitles.clear();
  });

  test('only the iPhone has it, and it always asks first', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect([
      for (final t in _registry(_Agent()).definitions) t.name,
    ], isNot(contains('reminders.save')));
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final tool = _registry(
      _Agent(),
    ).definitions.singleWhere((t) => t.name == 'reminders.save');
    expect(tool.alwaysConfirm, isTrue);
    expect(
      tool.wire['function']['description'],
      contains('only when the user names that app'),
    );
    // calendar_save points Reminders app items here, not at a phone task.
    final calendar = _registry(
      _Agent(),
    ).definitions.singleWhere((t) => t.name == 'calendar.save');
    expect(
      calendar.wire['function']['description'],
      contains('reminders_save'),
    );
    expect(
      calendar.wire['function']['description'],
      isNot(contains('device_run_task')),
    );
  });

  test(
    'it writes once through the native save with the reminders scope',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final agent = _Agent();
      final registry = _registry(agent);
      final args = {
        'op': 'create',
        'title': 'Buy milk',
        'due': '2026-12-10T09:00:00+08:00',
      };
      final tool = registry.resolve('reminders_save', args);
      final result = await registry.execute(tool, args, 'op-1');
      expect(agent.calls, hasLength(1));
      expect(agent.calls.single.$1, 'save');
      expect(agent.calls.single.$2, {
        'scope': 'reminders',
        'action': {'tool': 'reminders', 'input': args},
      });
      expect(result['status'], 'completed');
      expect(result['reminder']['id'], 'r1');
    },
  );

  test('a refusal before the write says nothing changed', () async {
    final result = await saveNativeCalendar(
      _Agent('permission_required_in_settings'),
      {'scope': 'reminders', 'action': <String, dynamic>{}},
    );
    expect(result, {
      'status': 'failed',
      'reason': 'permission_required_in_settings',
      'effects': 'none',
    });
  });

  test('the confirmation card names the list, due time and change', () {
    final create = connectorApproval('reminders.save', {
      'op': 'create',
      'title': 'Buy milk',
      'due': '2026-12-10T09:00:00+08:00',
    }, 'en')!;
    expect(create.title, 'Add “Buy milk” to Reminders?');
    expect(create.verb, 'Add');
    expect(create.preview, contains('Due:'));
    final done = connectorApproval('reminders.save', {
      'op': 'update',
      'id': 'r1',
      'expected_version': 'v1',
      'completed': true,
    }, 'zh')!;
    expect(done.title, '修改提醒事项里的这一项？');
    expect(done.preview, contains('提醒编号：r1'));
    expect(done.preview, contains('标记为已完成'));
  });

  test('an update card names the item the phone last listed', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final registry = ToolRegistry(
      snapshot: () => {},
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      automaticExecution: true,
      queryNative: (input) async => input['scope'] == 'reminders'
          ? {
              'items': [
                {
                  'id': 'r1',
                  'title': 'Buy milk',
                  'calendar_id': 'L1',
                  'version': 'v1',
                },
              ],
              'calendars': [
                {'id': 'L1', 'title': 'Groceries'},
              ],
            }
          : {
              'items': [
                {
                  'id': 'e1',
                  'title': 'Dentist',
                  'calendar_id': 'C1',
                  'version': 'v1',
                },
              ],
              'calendars': [
                {'id': 'C1', 'title': 'Home'},
              ],
            },
      writeNative: (input) async => {},
    );
    for (final name in ['reminders_list', 'calendar_list']) {
      await registry.execute(registry.resolve(name, {}), {}, 'op-$name');
    }
    ConnectorApproval card(
      String tool,
      String id,
      String language, {
      String version = 'v1',
    }) => connectorApproval(
      tool,
      {
        'op': 'update',
        'id': id,
        'expected_version': version,
        'title': 'Model says this',
      },
      language,
      nativeItem: NativeItemTitles.lookup(
        tool == 'reminders.save' ? 'reminders' : 'calendar',
        id,
        version,
      ),
    )!;
    final reminder = card('reminders.save', 'r1', 'zh');
    expect(reminder.preview, contains('提醒：「Buy milk」（列表：Groceries，编号：r1）'));
    expect(reminder.preview, isNot(contains('提醒编号')));
    // The new title the model asked for is the change, not the target.
    expect(reminder.preview, contains('标题改为：Model says this'));
    expect(
      card('reminders.save', 'r1', 'en').preview,
      contains('Reminder: “Buy milk” (list: Groceries, ID: r1)'),
    );
    expect(
      card('calendar.save', 'e1', 'zh').preview,
      contains('日程：「Dentist」（日历：Home，编号：e1）'),
    );
    // Not listed in this run: the id, as before.
    expect(card('reminders.save', 'r9', 'zh').preview, contains('提醒编号：r9'));
    // Changed since the list (a later version): the id, not the old title.
    expect(
      card('reminders.save', 'r1', 'zh', version: 'v2').preview,
      contains('提醒编号：r1'),
    );
    // Ids are kept per app: a reminder id does not name an event.
    expect(card('calendar.save', 'r1', 'zh').preview, contains('日程编号：r1'));
  });
}
