import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/task_notifications.dart';

import 'agent_chat_test.dart' show FakeNative;
import 'agent_core_test.dart' show MemoryPersistence;

class ScriptedModel extends ModelClient {
  ScriptedModel({this.reply = 'Booked the table for two at 7pm.', this.fail});
  final String reply;
  final Object? fail;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    if (fail != null) throw fail!;
    yield {'content': reply};
  }
}

class HeldModel extends ModelClient {
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    entered.complete();
    await release.future;
    yield {'content': 'late'};
  }

  @override
  void cancel() {
    // Like ModelClient: a forced close surfaces as a cancellation.
    if (!release.isCompleted) {
      release.completeError(const AgentFailure('cancelled'));
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ConversationStore store;
  late ModelSettings settings;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    store = ConversationStore(MemoryPersistence());
    await store.open();
    settings = ModelSettings(native: FakeNative());
    await settings.save(endpoint: 'https://example.com', model: 'm', key: 'k');
  });

  ({AgentCoreHost host, List<TaskNotice> posted, List<TaskNotice> shown})
  harness(ModelClient model, {bool foreground = false}) {
    final host = AgentCoreHost(
      store: store,
      settings: settings,
      clientFactory: () => model,
    );
    final posted = <TaskNotice>[], shown = <TaskNotice>[];
    final notifier = TaskOutcomeNotifier(
      host,
      onForeground: shown.add,
      post: posted.add,
      isForeground: () => foreground,
    );
    addTearDown(() {
      notifier.dispose();
      host.dispose();
    });
    return (host: host, posted: posted, shown: shown);
  }

  test('a completed task in the background posts its reply', () async {
    final h = harness(ScriptedModel());
    final id = await store.create();
    await h.host.send(id, 'Book dinner for two tonight');
    expect(h.shown, isEmpty);
    expect(h.posted, hasLength(1));
    expect(h.posted.single.id, id);
    expect(h.posted.single.title, '任务完成：Book dinner for two tonight');
    expect(h.posted.single.body, 'Booked the table for two at 7pm.');
  });

  test('in the foreground the notice goes to the app, not the OS', () async {
    final h = harness(ScriptedModel(), foreground: true);
    final id = await store.create();
    await h.host.send(id, 'Book dinner');
    expect(h.posted, isEmpty);
    expect(h.shown.single.id, id);
  });

  test('a task started in the foreground asks for notifications once; '
      'the main chat and background starts do not', () async {
    final host = AgentCoreHost(
      store: store,
      settings: settings,
      clientFactory: () => ScriptedModel(),
    );
    var foreground = true, asked = 0;
    final notifier = TaskOutcomeNotifier(
      host,
      onForeground: (_) {},
      post: (_) {},
      isForeground: () => foreground,
      onTaskStarted: () => asked++,
    );
    addTearDown(() {
      notifier.dispose();
      host.dispose();
    });
    await store.ensureMain();
    await host.send(ConversationStore.mainId, 'hello');
    expect(asked, 0);
    final id = await store.create();
    await host.send(id, 'Book dinner');
    expect(asked, 1);
    foreground = false;
    await host.send(await store.create(), 'Book lunch');
    expect(asked, 1);
  });

  test('the main chat is not a task', () async {
    final h = harness(ScriptedModel());
    await store.ensureMain();
    await h.host.send(ConversationStore.mainId, 'hello');
    expect(h.posted, isEmpty);
  });

  test('a failed task says it did not finish', () async {
    final h = harness(ScriptedModel(fail: StateError('boom')));
    final id = await store.create();
    await h.host.send(id, 'Book dinner');
    expect(h.posted.single.title, '任务没完成：Book dinner');
    expect(h.posted.single.body, isNotEmpty);
  });

  test('a stop the user asked for is not announced', () async {
    final model = HeldModel();
    final h = harness(model);
    final id = await store.create();
    final run = h.host.send(id, 'Book dinner');
    await model.entered.future;
    h.host.cancel();
    await run;
    expect(h.host.error, 'cancelled');
    expect(h.posted, isEmpty);
  });

  test('background expiry and stored titles', () {
    final notice = taskOutcomeNotice(
      conversationId: 't1',
      conversation: {
        'title': 'Weekly report',
        'messages': [
          {'role': 'user', 'content': 'ignored'},
        ],
      },
      completed: false,
      error: 'background_expired',
    )!;
    expect(notice.title, '任务已暂停：Weekly report');
    expect(
      taskOutcomeNotice(
        conversationId: 't1',
        conversation: {'messages': []},
        completed: true,
        error: null,
        language: 'en',
      )!.title,
      'Task done: Task',
    );
  });
}
