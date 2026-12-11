import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/agent_core/scheduled_agent_runner.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/ui/artifacts_page.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/conversation_home.dart';
import 'package:nova_mobile/ui/local_schedules_page.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

Map<String, dynamic> _message(String role, String content, DateTime at) => {
  'role': role,
  'content': content,
  'time': at.toUtc().toIso8601String(),
};

Map<String, dynamic> _conversation(
  String id,
  String title,
  List<Map<String, dynamic>> messages,
) => {'id': id, 'backend': 'local', 'title': title, 'messages': messages};

Future<ConversationStore> _openStore(
  List<Map<String, dynamic>> conversations,
) async {
  final persistence = MemoryLifePersistence()
    ..value = jsonEncode({'schema_version': 1, 'conversations': conversations});
  final store = ConversationStore(persistence);
  await store.open();
  return store;
}

Widget _home(
  AgentCoreHost host, {
  ScheduledAgentRunner? schedules,
  String language = 'zh',
  String? activeConversationId,
  ValueChanged<String>? onOpen,
  VoidCallback? onNew,
  AgentWorkspace? workspace,
}) => MaterialApp(
  home: Scaffold(
    body: ConversationHome(
      host: host,
      language: language,
      schedules: schedules,
      activeConversationId: activeConversationId,
      onOpen: onOpen ?? (_) {},
      onNew: onNew ?? () {},
      workspace: workspace,
    ),
  ),
);

Future<ScheduledAgentRunner> _runner() async {
  final life = LifeHost(
    repository: LocalLife(MemoryLifePersistence()),
    backgroundReader: true,
  );
  await life.open();
  addTearDown(life.dispose);
  final repository = ScheduleRepository(
    MemoryLifePersistence(),
    deviceId: 'phone',
    clock: ScheduleClock(),
  );
  await repository.open();
  addTearDown(repository.dispose);
  final runner = ScheduledAgentRunner(repository, life, ModelSettings());
  addTearDown(runner.dispose);
  return runner;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('the last-updated time is compact and layered by distance', () {
    final now = DateTime(2026, 12, 7, 21, 15); // a Monday
    String at(DateTime d, [String lang = 'zh']) =>
        compactUpdatedTime(d, now, lang);
    expect(at(DateTime(2026, 12, 7, 9, 5)), '09:05');
    expect(at(DateTime(2026, 12, 6, 23, 59)), '昨天');
    expect(at(DateTime(2026, 12, 6, 23, 59), 'en'), 'Yesterday');
    expect(at(DateTime(2026, 12, 2, 8)), '周三');
    expect(at(DateTime(2026, 12, 2, 8), 'en'), 'Wed');
    expect(at(DateTime(2026, 11, 20)), '11/20');
    expect(at(DateTime(2025, 12, 5)), '2025/12/5');
  });

  testWidgets(
    'unsent conversations stay out of history until a message is saved',
    (tester) async {
      final store = ConversationStore(MemoryLifePersistence());
      await store.open();
      final first = await store.create();
      await store.create();
      await store.create();
      final host = AgentCoreHost(store: store, settings: ModelSettings());
      addTearDown(host.dispose);
      await tester.pumpWidget(_home(host));
      expect(find.text('新的对话'), findsNothing);
      expect(find.text('想专门办的事，放这儿'), findsOneWidget);
      expect(store.conversations, hasLength(3));
      await store.append(first, {
        'role': 'user',
        'content': 'Synthetic first message',
      });
      await tester.pumpWidget(_home(host));
      await tester.pump();
      expect(find.text('Synthetic first message'), findsWidgets);
      expect(find.byType(NovaTile), findsOneWidget);
      expect(find.text('今天'), findsOneWidget);
      expect(find.text('想专门办的事，放这儿'), findsNothing);
      expect(store.conversations, hasLength(3));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'delegated task status refreshes and opens while another lane is busy',
    (tester) async {
      final store = await _openStore([]);
      final origin = await store.ensureMain();
      final child = await store.delegateTask(
        origin: origin,
        task: 'run',
        request: 'Build a game',
        language: 'en',
      );
      final host = AgentCoreHost(store: store, settings: ModelSettings())
        ..busy = true;
      String? opened;
      await tester.pumpWidget(
        _home(host, language: 'en', onOpen: (id) => opened = id),
      );
      // The status is the dot on the icon, read out by its word.
      Finder status(String label) => find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == label,
      );
      expect(status('Running'), findsOneWidget);
      await tester.tap(find.text('Build a game').first);
      expect(opened, child);
      await store.delegateStatus(child, 'run', 'cancelled');
      await tester.pump();
      expect(status('Stopped'), findsOneWidget);
      expect(status('Running'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      host.dispose();
    },
  );
  testWidgets(
    'task rows group by last-message day and show when they last moved',
    (tester) async {
      final now = DateTime.now();
      final noon = DateTime(now.year, now.month, now.day, 12);
      final store = await _openStore([
        _conversation('chat:a', 'Morning plan', [
          _message('user', 'Morning plan', noon),
          _message(
            'assistant',
            'Leave the afternoon open.',
            noon.add(const Duration(minutes: 3, seconds: 20)),
          ),
        ]),
        _conversation('chat:b', 'Long read', [
          _message('user', 'Long read', noon),
          _message(
            'assistant',
            'One hour later.',
            noon.add(const Duration(hours: 1, minutes: 5)),
          ),
        ]),
        _conversation('chat:c', 'Older note', [
          _message(
            'user',
            'Older note',
            noon.subtract(const Duration(days: 2)),
          ),
        ]),
        // An in-progress draft with no saved message still belongs to today.
        _conversation('chat:d', 'Unsaved draft', []),
      ]);
      final host = AgentCoreHost(store: store, settings: ModelSettings());
      addTearDown(host.dispose);
      await tester.pumpWidget(_home(host, activeConversationId: 'chat:d'));
      expect(find.text('今天'), findsOneWidget);
      expect(find.text('更早'), findsOneWidget);
      // Each row says when it last moved: a clock time today, a weekday
      // within the week.
      final now2 = DateTime.now();
      expect(
        find.text(
          compactUpdatedTime(
            noon.add(const Duration(minutes: 3, seconds: 20)),
            now2,
            'zh',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          compactUpdatedTime(
            noon.subtract(const Duration(days: 2)),
            now2,
            'zh',
          ),
        ),
        findsOneWidget,
      );
      expect(find.byType(NovaTile), findsNWidgets(4));
      final draftY = tester.getTopLeft(find.text('Unsaved draft')).dy;
      expect(draftY, lessThan(tester.getTopLeft(find.text('更早')).dy));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'tasks and schedules segments switch and explain missing runner',
    (tester) async {
      final store = await _openStore([
        _conversation('chat:a', 'Morning plan', [
          _message('user', 'Morning plan', DateTime.now()),
        ]),
      ]);
      final host = AgentCoreHost(store: store, settings: ModelSettings());
      addTearDown(host.dispose);
      await tester.pumpWidget(_home(host, language: 'en'));
      expect(find.text('All'), findsOneWidget);
      expect(find.text('Scheduled'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'New task'), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);
      await tester.tap(find.text('Scheduled'));
      await tester.pumpAndSettle();
      expect(find.text('Schedules are not ready yet'), findsOneWidget);
      expect(find.byType(NovaTile), findsNothing);
      expect(find.widgetWithText(FilledButton, 'New task'), findsNothing);
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      expect(find.text('Schedules are not ready yet'), findsNothing);
      expect(find.byType(NovaTile), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'New task'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('two segments switch; works are no longer a segment', (
    tester,
  ) async {
    final store = await _openStore([
      _conversation('chat:a', 'Morning plan', [
        _message('user', 'Morning plan', DateTime.now()),
      ]),
    ]);
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    await tester.pumpWidget(_home(host));
    for (final label in ['全部', '定时']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('作品'), findsNothing);
    expect(find.byType(ArtifactsPage), findsNothing);
    await tester.tap(find.text('定时'));
    await tester.pumpAndSettle();
    expect(find.text('定时任务尚未就绪'), findsOneWidget);
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(find.byType(NovaTile), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('device names and the device filter follow the Space', (
    tester,
  ) async {
    final space = ValueNotifier(0);
    addTearDown(space.dispose);
    var names = {'d1': 'MacBook'};
    String? filter = 'd1';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationHome(
            changes: ValueNotifier(0),
            conversations: () => [
              {'id': 'chat:a', 'title': 'Handed over', 'preview': 'x'},
              {'id': 'chat:b', 'title': 'Done here', 'preview': 'y'},
            ],
            showSchedules: false,
            onNew: null,
            onOpen: (_) {},
            deviceOf: (c) => c == 'chat:a' ? 'd1' : null,
            deviceName: (d) => names[d] ?? d,
            deviceFilter: () => filter,
            deviceChanges: space,
          ),
        ),
      ),
    );
    expect(find.text('Handed over'), findsOneWidget);
    expect(find.text('Done here'), findsNothing);
    expect(find.textContaining('MacBook ·'), findsOneWidget);

    // Renamed, then removed (the filter falls back to all): no rebuild from
    // above, only the Space's change.
    names = {'d1': 'Work Mac'};
    filter = null;
    space.value++;
    await tester.pump();
    expect(find.textContaining('Work Mac ·'), findsOneWidget);
    expect(find.text('Done here'), findsOneWidget);
  });

  testWidgets('each task row shows where it came from, and a status dot', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationHome(
            changes: ValueNotifier(0),
            conversations: () => [
              {
                'id': 'chat:todo',
                'title': 'From a to-do',
                'preview': 'x',
                'source_todo': {'id': 't1', 'version': 1},
              },
              {
                'id': 'chat:call',
                'title': 'From a call',
                'preview': 'x',
                'delegate_status': 'dispatched',
              },
              {'id': 'chat:mac', 'title': 'On the Mac', 'preview': 'x'},
              {'id': 'chat:here', 'title': 'Plain chat', 'preview': 'x'},
            ],
            showSchedules: false,
            onNew: null,
            onOpen: (_) {},
            deviceOf: (c) => c == 'chat:mac' ? 'd1' : null,
            deviceName: (d) => 'MacBook',
          ),
        ),
      ),
    );
    for (final kind in ['todo', 'delegate', 'device', 'chat']) {
      expect(find.byKey(ValueKey('task.icon.$kind')), findsOneWidget);
    }
    // Only the handed-over task has a status: a dot, no chip.
    expect(find.byKey(const ValueKey('task.status.dot')), findsOneWidget);
    expect(find.text('进行中'), findsNothing);
    expect(find.text('Running'), findsNothing);
  });

  testWidgets('a Space client still has no phone-only segments', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationHome(
            changes: ValueNotifier(0),
            conversations: () => [
              {'id': 'chat:a', 'title': 'On the computer', 'preview': 'x'},
            ],
            showSchedules: false,
            onNew: null,
            onOpen: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('On the computer'), findsOneWidget);
    for (final label in ['全部', '定时', '作品']) {
      expect(find.text(label), findsNothing);
    }
  });

  testWidgets('the schedules segment embeds the phone scheduler page', (
    tester,
  ) async {
    final store = await _openStore([
      _conversation('chat:a', 'Morning plan', [
        _message('user', 'Morning plan', DateTime.now()),
      ]),
    ]);
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    final runner = await _runner();
    await tester.pumpWidget(_home(host, schedules: runner));
    await tester.tap(find.text('定时'));
    await tester.pumpAndSettle();
    expect(find.byType(LocalSchedulesPage), findsOneWidget);
    // The host owns the page chrome: no nested app bar or duplicate title.
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('手机定时任务'), findsNothing);
    expect(find.text('定时任务尚未就绪'), findsNothing);
    // The list and the manual entry survive the embedded layout.
    expect(find.textContaining('到点由这台手机去做'), findsNothing);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('schedule.manual')),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.byKey(const ValueKey('schedule.manual')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a schedule\'s setup chat leaves the task list while the '
      'schedule lasts', (tester) async {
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
    final now = DateTime.now();
    final store = await _openStore([
      _conversation('chat:setup', 'AI news', [
        _message('user', '每天晚上 9 点挑三条 AI 新闻', now),
      ]),
      _conversation('chat:other', 'Garden list', [
        _message('user', 'Garden list', now),
      ]),
    ]);
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    final runner = await _runner();
    final created = await runner.repository.create({
      'title': 'AI 新闻',
      'goal': '挑三条值得读的 AI 新闻',
      'acceptance': 'Summary',
      'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '21:00'},
      'provider': 'https://model.invalid|fixture',
      'context': {'life': false, 'web': true},
    }, setupConversation: 'chat:setup');
    expect(created['setup_conversation'], 'chat:setup');
    await tester.pumpWidget(_home(host, schedules: runner));
    await tester.pumpAndSettle();
    expect(find.text('AI news'), findsNothing);
    expect(find.text('Garden list'), findsWidgets);
    // Still in view while it is the chat open now.
    await tester.pumpWidget(
      _home(host, schedules: runner, activeConversationId: 'chat:setup'),
    );
    await tester.pumpAndSettle();
    expect(find.text('AI news'), findsWidgets);
    // Deleted: the chat is an ordinary task again.
    await tester.pumpWidget(_home(host, schedules: runner));
    await runner.deleteSchedule(created['id'], created['revision']);
    await tester.pumpAndSettle();
    expect(find.text('AI news'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the standalone schedules page keeps its own title and action', (
    tester,
  ) async {
    final runner = await _runner();
    await tester.pumpWidget(
      MaterialApp(home: LocalSchedulesPage(runner: runner)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('定时任务'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('schedule.manual')),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.byKey(const ValueKey('schedule.manual')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('search filters grouped tasks, then clears to the full list', (
    tester,
  ) async {
    final now = DateTime.now();
    final noon = DateTime(now.year, now.month, now.day, 12);
    final store = await _openStore([
      _conversation('chat:a', 'Morning plan', [
        _message('user', 'Morning plan', noon),
        _message('assistant', 'Leave the afternoon open.', noon),
      ]),
      _conversation('chat:b', 'Garden list', [
        _message('user', 'Garden list', noon.subtract(const Duration(days: 1))),
      ]),
    ]);
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    await tester.pumpWidget(_home(host));
    expect(find.byType(NovaTile), findsNWidgets(2));
    await tester.tap(find.byTooltip('搜索任务'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Garden');
    await tester.pumpAndSettle();
    expect(find.text('Morning plan'), findsNothing);
    expect(find.text('Garden list'), findsWidgets);
    expect(find.text('今天'), findsNothing);
    expect(find.text('更早'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pumpAndSettle();
    expect(find.text('没有找到任务'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(find.byType(NovaTile), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('new task and opening a row still reach the app callbacks', (
    tester,
  ) async {
    final store = await _openStore([
      _conversation('chat:a', 'Morning plan', [
        _message('user', 'Morning plan', DateTime.now()),
      ]),
    ]);
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    String? opened;
    var created = false;
    await tester.pumpWidget(
      _home(
        host,
        language: 'en',
        onOpen: (id) => opened = id,
        onNew: () => created = true,
      ),
    );
    expect(find.widgetWithText(FilledButton, 'New task'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'New task'));
    expect(created, isTrue);
    await tester.tap(find.text('Morning plan').first);
    expect(opened, 'chat:a');
    await tester.pumpWidget(const SizedBox());
  });
}
