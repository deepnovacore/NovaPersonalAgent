import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/sync/space_tasks.dart';
import 'package:nova_mobile/voice/phone_voice_session.dart';
import 'package:nova_mobile/voice/voice_provider.dart';
import 'package:nova_mobile/voice/voice_remote_tasks.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'phone_voice_session_test.dart'
    show FactBridge, TestVoiceProvider, VoiceAudio, settle;

/// The Space's hand-over as the call sees it: one computer, cards set by the
/// test.
class FakeRemote extends ChangeNotifier implements VoiceRemoteTasks {
  FakeRemote({this.online = true});
  bool online;
  final handed = <({String goal, String device, String conversation})>[];
  final cancelled = <String>[];
  final asked = <(String, String)>[];
  List<TaskCard> list = [];

  @override
  List<VoiceRemoteDevice> devices() => [(name: '电脑', online: online)];

  @override
  Future<Map<String, dynamic>> handOver({
    required String goal,
    required String device,
    required String conversation,
  }) async {
    handed.add((goal: goal, device: device, conversation: conversation));
    return {'status': 'completed', 'task': 't1', 'device': device};
  }

  @override
  bool cancel(String task) {
    cancelled.add(task);
    return true;
  }

  @override
  Future<Map<String, dynamic>> progress(
    String task,
    String conversation,
  ) async {
    asked.add((task, conversation));
    return {'status': 'completed', 'task': task, 'state': 'running'};
  }

  @override
  List<TaskCard> cards() => list;

  @override
  Listenable get changes => this;

  @override
  String deviceName(String id) => id == 'mac' ? '电脑' : id;

  void set(
    String task,
    String conversation,
    TaskCardState state, {
    String? text,
    String? created,
    String? since,
    String? confirm,
  }) {
    list = [
      for (final c in list)
        if (c.task != task) c,
      TaskCard(
        task: task,
        by: 'phone',
        executor: 'mac',
        title: '修 lint',
        conversation: conversation,
        state: state,
        created: created ?? DateTime.now().toIso8601String(),
        expires: DateTime.now()
            .add(const Duration(hours: 24))
            .toIso8601String(),
        cancelRequested: false,
        mine: true,
        text: text,
        since: since,
        confirm: confirm,
      ),
    ];
    notifyListeners();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ConversationStore store;
  late String conversation;
  late VoiceAudio audio;
  late TestVoiceProvider provider;
  late FakeRemote remote;
  late PhoneVoiceSession session;
  late AgentCoreHost host;
  late FactBridge bridge;

  setUp(() async {
    store = ConversationStore(MemoryPersistence());
    await store.open();
    conversation = await store.create();
    audio = VoiceAudio();
    provider = TestVoiceProvider();
    remote = FakeRemote();
    session = PhoneVoiceSession(
      audio: audio,
      requestMicrophone: () async => true,
      store: store,
      remote: remote,
    );
    host = AgentCoreHost(store: store, settings: ModelSettings());
    bridge = FactBridge(host);
    session.attachDelegates(bridge);
  });

  tearDown(() async {
    await session.stop();
    session.dispose();
    bridge.dispose();
    host.dispose();
    await bridge.facts.close();
    await provider.controller.close();
    await audio.controller.close();
  });

  Future<void> start() =>
      session.start(provider: provider, conversation: conversation);

  /// The user says [said]; the front brain answers with [tool]([args]).
  Future<void> call(
    String said,
    String tool,
    Map<String, dynamic> args, {
    String id = 'r1',
  }) async {
    await session.submitText(said);
    provider.emit(VoiceEventKind.responseStart, id: id, hostOrigin: false);
    provider.controller.add(
      VoiceEvent(
        VoiceEventKind.toolCall,
        epoch: provider.epoch,
        responseId: id,
        callId: 'call-$id',
        name: tool,
        arguments: args,
      ),
    );
    await settle();
    provider.emit(VoiceEventKind.responseEnd, id: id);
    await settle();
  }

  test('the call offers the other devices and task_progress', () async {
    await start();
    final names = [
      for (final t in provider.toolDefinitions) t['function']['name'],
    ];
    expect(names, ['delegate_task', 'cancel_delegate', 'task_progress']);
    final device = provider
        .toolDefinitions
        .first['function']['parameters']['properties']['device'];
    expect(device['enum'], ['电脑']);
    expect(provider.instructions, contains('"name":"电脑"'));
  });

  test('without another device the tools stay as they were', () async {
    final alone = PhoneVoiceSession(
      audio: audio,
      requestMicrophone: () async => true,
      store: store,
    )..attachDelegates(bridge);
    try {
      await alone.start(provider: provider, conversation: conversation);
      expect(provider.toolDefinitions, voiceDelegateTools);
    } finally {
      await alone.stop();
      alone.dispose();
    }
  });

  test(
    'a device task goes straight to that device, not the phone lane',
    () async {
      await start();
      // Gone offline during the call: the receipt says so.
      remote.online = false;
      await call('让电脑把 lint 修了', 'delegate_task', {
        'request': '修掉仓库的 lint 报错',
        'device': '电脑',
      });
      expect(bridge.starts, 0);
      expect(remote.handed.single.device, '电脑');
      expect(remote.handed.single.conversation, conversation);
      expect(remote.handed.single.goal, contains('修掉仓库的 lint 报错'));
      expect(remote.handed.single.goal, contains('让电脑把 lint 修了'));
      final receipt = provider.injectedText.firstWhere(
        (t) => t.startsWith('Handed to 电脑'),
      );
      expect(receipt, contains('offline'));
    },
  );

  test('a device the call does not know is refused', () async {
    await start();
    await call('让平板去做', 'delegate_task', {'request': '做点什么', 'device': '平板'});
    expect(remote.handed, isEmpty);
    expect(
      provider.injectedText,
      contains(startsWith('Task was not handed to 平板 (unknown_device)')),
    );
  });

  test('device and task_id together are refused', () async {
    await start();
    await call('接着在电脑上改', 'delegate_task', {
      'request': '继续',
      'device': '电脑',
      'task_id': 'x',
    });
    expect(remote.handed, isEmpty);
    expect(bridge.starts, 0);
    expect(
      provider.injectedText,
      contains('Rejected invalid or unavailable tool.'),
    );
  });

  test('confirmation and the result are spoken once each', () async {
    await start();
    await call('让电脑把 lint 修了', 'delegate_task', {
      'request': '修掉仓库的 lint 报错',
      'device': '电脑',
    });
    // Nova speaks the hand-over receipt.
    provider.emit(VoiceEventKind.responseStart, id: 'ack', hostOrigin: true);
    provider.emit(VoiceEventKind.text, id: 'ack', text: '好，交给电脑了。');
    provider.emit(VoiceEventKind.responseEnd, id: 'ack');
    await settle();
    remote.set('t1', conversation, TaskCardState.waiting);
    remote.set('t1', conversation, TaskCardState.running);
    await settle();
    // Started right away: nothing to say yet.
    expect(provider.injected.where((i) => i.startsWith('t1')), isEmpty);
    remote.set('t1', conversation, TaskCardState.confirm);
    await settle();
    expect(
      provider.injectedText.last,
      allOf(contains('"修 lint" on 电脑'), contains('confirm')),
    );
    provider.emit(VoiceEventKind.responseStart, id: 'r2', hostOrigin: true);
    provider.emit(VoiceEventKind.responseEnd, id: 'r2');
    await settle();
    remote.set('t1', conversation, TaskCardState.done, text: '修好了 12 处');
    await settle();
    remote.set('t1', conversation, TaskCardState.done, text: '修好了 12 处');
    await settle();
    expect(provider.injected.where((i) => i == 't1:terminal'), hasLength(1));
    expect(provider.injectedText.last, contains('修好了 12 处'));
  });

  test('cancel and progress reach the device task by its id', () async {
    await start();
    await call('让电脑把 lint 修了', 'delegate_task', {
      'request': '修掉仓库的 lint 报错',
      'device': '电脑',
    });
    remote.set('t1', conversation, TaskCardState.running);
    await call('电脑那边怎么样了', 'task_progress', {}, id: 'r2');
    expect(remote.asked.single, ('t1', conversation));
    await call('停掉电脑那个', 'cancel_delegate', {'id': 't1'}, id: 'r3');
    expect(remote.cancelled, ['t1']);
  });

  test(
    'a phone task of this call that hands work on is followed too',
    () async {
      await start();
      final child = await store.delegateTask(
        origin: conversation,
        task: 'phone-task',
        request: '修 lint',
        language: 'zh',
      );
      remote.set('t9', child, TaskCardState.running);
      await settle();
      remote.set('t9', child, TaskCardState.done, text: '电脑上跑完了');
      await settle();
      expect(provider.injected, contains('t9:terminal'));
      // A card from before the call is not this call's.
      remote.set(
        'old',
        conversation,
        TaskCardState.done,
        created: DateTime.now()
            .subtract(const Duration(hours: 1))
            .toIso8601String(),
      );
      await settle();
      expect(provider.injected, isNot(contains('old:terminal')));
    },
  );

  test('a task that waited for its device says when it starts', () async {
    await start();
    await call('让电脑把 lint 修了', 'delegate_task', {
      'request': '修掉仓库的 lint 报错',
      'device': '电脑',
    });
    provider.emit(VoiceEventKind.responseStart, id: 'ack', hostOrigin: true);
    provider.emit(VoiceEventKind.responseEnd, id: 'ack');
    await settle();
    final waited = DateTime.now()
        .subtract(const Duration(seconds: 30))
        .toIso8601String();
    remote.set('t1', conversation, TaskCardState.waiting, created: waited);
    remote.set('t1', conversation, TaskCardState.running, created: waited);
    await settle();
    expect(provider.injectedText.last, contains('"修 lint" on 电脑 has started'));
  });

  test('a request the device cannot keep whole is sent back', () async {
    await start();
    await call('让电脑做', 'delegate_task', {
      'request': 'x' * 4001,
      'device': '电脑',
    });
    expect(remote.handed, isEmpty);
    expect(provider.injectedText, contains(contains('Shorten it')));
  });

  test(
    'a task that started at once says nothing more, even heard late',
    () async {
      await start();
      await call('让电脑把 lint 修了', 'delegate_task', {
        'request': '修掉仓库的 lint 报错',
        'device': '电脑',
      });
      provider.emit(VoiceEventKind.responseStart, id: 'ack', hostOrigin: true);
      provider.emit(VoiceEventKind.responseEnd, id: 'ack');
      await settle();
      final created = DateTime.now().subtract(const Duration(seconds: 30));
      remote.set(
        't1',
        conversation,
        TaskCardState.running,
        created: created.toIso8601String(),
        since: created.add(const Duration(seconds: 2)).toIso8601String(),
      );
      await settle();
      expect(
        provider.injectedText.where((t) => t.contains('has started')),
        isEmpty,
      );
    },
  );

  test('a second confirmation on the same task is spoken too', () async {
    await start();
    await call('让电脑把 lint 修了', 'delegate_task', {
      'request': '修掉仓库的 lint 报错',
      'device': '电脑',
    });
    provider.emit(VoiceEventKind.responseStart, id: 'ack', hostOrigin: true);
    provider.emit(VoiceEventKind.responseEnd, id: 'ack');
    await settle();
    remote.set('t1', conversation, TaskCardState.confirm, confirm: 'a1');
    await settle();
    provider.emit(VoiceEventKind.responseStart, id: 'c1', hostOrigin: true);
    provider.emit(VoiceEventKind.responseEnd, id: 'c1');
    await settle();
    remote.set('t1', conversation, TaskCardState.confirm, confirm: 'a2');
    await settle();
    expect(
      provider.injectedText.where((t) => t.contains('confirm a step')),
      hasLength(2),
    );
  });

  test(
    'cancel and progress right after the hand-over wait for its card',
    () async {
      await start();
      await call('让电脑把 lint 修了', 'delegate_task', {
        'request': '修掉仓库的 lint 报错',
        'device': '电脑',
      });
      await call('电脑那边怎么样了', 'task_progress', {'id': 't1'}, id: 'r2');
      expect(remote.asked, isEmpty);
      expect(provider.injectedText.last, contains('handing_over'));
      await call('算了停掉', 'cancel_delegate', {'id': 't1'}, id: 'r3');
      expect(remote.cancelled, isEmpty);
      expect(provider.injectedText.last, startsWith('Cancellation requested'));
      remote.set('t1', conversation, TaskCardState.waiting);
      await settle();
      expect(remote.cancelled, ['t1']);
    },
  );
}
