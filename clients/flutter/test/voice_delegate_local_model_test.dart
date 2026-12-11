import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_client.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/voice/voice_delegate.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'support/local_model_fixture.dart';

final _local = ModelConfiguration(
  endpoint: localModelEndpoint,
  model: iosLocalLlmId,
  key: '',
  protocol: ModelProtocol.local,
);
final _support = ModelConfiguration(
  endpoint: 'https://support.example/v1',
  model: 'support',
  key: 'k',
);

/// On-device chat selected; [support] stands in for a configured support route.
class _LocalChat extends ModelSettings {
  _LocalChat({this.support});
  final ModelConfiguration? support;
  @override
  Future<ModelConfiguration?> read() async => _local;
  @override
  Future<ModelConfiguration?> readForPurpose(ModelPurpose purpose) async =>
      purpose == ModelPurpose.support
      ? support ?? await super.readForPurpose(purpose)
      : read();
}

/// Answers [read] from [reads] in turn (the last one repeats); a callback may throw.
class _Scripted extends ModelSettings {
  _Scripted(this.reads, {this.support});
  final List<ModelConfiguration? Function()> reads;
  final ModelConfiguration? support;
  int count = 0;
  @override
  Future<ModelConfiguration?> read() async =>
      reads[count++ < reads.length ? count - 1 : reads.length - 1]();
  @override
  Future<ModelConfiguration?> readForPurpose(ModelPurpose purpose) async {
    if (purpose != ModelPurpose.support) return read();
    if (support != null) return support;
    final conversation = await read();
    return conversation?.isLocal == true ? null : conversation;
  }
}

ModelConfiguration _cloudKey(String key) => ModelConfiguration(
  endpoint: 'https://chat.example/v1',
  model: 'chat',
  key: key,
);

final _experience = ModelConfiguration(
  endpoint: 'https://experience.example/v1',
  model: 'experience',
  key: 'x',
);

class _Cloud extends ModelClient {
  final calls = <ModelConfiguration>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    calls.add(configuration);
    yield {'content': 'Done in the cloud'};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late FakeLlm llm;
  late LocalRuntime runtime;
  late _Cloud cloud;
  late ConversationStore store;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
    root = Directory.systemTemp.createTempSync('delegate-local');
    llm = FakeLlm();
    runtime = fakeRuntime(
      installedManager(root, installed: [iosLocalLlmId]),
      llm: llm,
    );
    cloud = _Cloud();
    store = ConversationStore(MemoryPersistence());
    await store.open();
  });
  tearDown(() {
    runtime.dispose();
    root.deleteSync(recursive: true);
  });

  VoiceDelegateBridge bridgeFor(
    ModelSettings settings, {
    Future<ModelConfiguration> Function()? experience,
  }) {
    // The primary host as the app builds it: its client can run the on-device model.
    final primary = AgentCoreHost(
      store: store,
      settings: settings,
      experienceModel: experience,
      clientFactory: LocalModelClient.wrap(() => cloud, runtime: runtime),
    );
    final bridge = VoiceDelegateBridge(
      primary: primary,
      worker: VoiceDelegateBridge.workerFor(primary),
    );
    addTearDown(bridge.dispose);
    addTearDown(primary.dispose);
    return bridge;
  }

  test('a delegated task is told to return navigation as a link', () async {
    final primary = AgentCoreHost(
      store: store,
      settings: _LocalChat(),
      additionalContext: (_) async => 'personal context',
    );
    addTearDown(primary.dispose);
    final worker = VoiceDelegateBridge.workerFor(primary);
    addTearDown(worker.dispose);
    final note = await worker.additionalContext!(
      ModelConfiguration(endpoint: 'https://x.test', model: 'm', key: 'k'),
    );
    expect(note, startsWith('personal context'));
    expect(note, contains(delegateTaskNote));
    expect(delegateTaskNote, contains('Never call maps_open'));
    expect(delegateTaskNote, contains('https://maps.apple.com/?daddr='));
    expect(delegateTaskNote, contains('https://uri.amap.com/navigation'));
  });

  test('the task lane can never run the on-device model', () {
    final bridge = bridgeFor(_LocalChat());
    expect(bridge.worker.clientFactory(), same(cloud));
    expect(bridge.primary.clientFactory(), isA<LocalModelClient>());
  });

  test(
    'with only on-device chat selected a delegation is refused before it is recorded',
    () async {
      final bridge = bridgeFor(_LocalChat());
      final conversation = await store.create();
      final before =
          (store.conversation(conversation)['messages'] as List).length;
      await expectLater(
        bridge.start(
          conversation: conversation,
          callId: 'call',
          request: '帮我订机票',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'model_settings_required',
          ),
        ),
      );
      expect(bridge.busy, isFalse);
      expect(
        store.conversations.where((c) => c['delegate_origin'] != null),
        isEmpty,
        reason: 'no task conversation',
      );
      expect(
        (store.conversation(conversation)['messages'] as List).length,
        before,
        reason: 'no "task created" receipt',
      );
      expect(llm.loads, isEmpty);
      expect(llm.generations, isEmpty);
      expect(cloud.calls, isEmpty);
    },
  );

  test(
    'with a support route the task runs there, never on the device',
    () async {
      final bridge = bridgeFor(_LocalChat(support: _support));
      final conversation = await store.create();
      final finished = bridge.updates.firstWhere((u) => u.terminal);
      await bridge.start(
        conversation: conversation,
        callId: 'call',
        request: 'look something up',
      );
      expect((await finished).text, contains('Done in the cloud'));
      expect(cloud.calls.map((c) => c.endpoint), [_support.endpoint]);
      expect(llm.generations, isEmpty);
    },
  );

  Future<String> taskConversation(VoiceDelegateBridge bridge) async {
    final origin = await store.create();
    return store.delegateTask(
      origin: origin,
      task: 'earlier',
      request: 'earlier request',
      language: 'zh',
    );
  }

  int receipts(String conversation) =>
      (store.conversation(conversation)['messages'] as List)
          .where((m) => m['delegate_status'] == 'dispatched')
          .length;

  test(
    'the task runs on the route decided before its receipt, read afresh',
    () async {
      final settings = _Scripted([
        () => _cloudKey('k1'),
        () => _cloudKey('k2'),
      ], support: _support);
      final bridge = bridgeFor(settings);
      final conversation = await store.create();
      final finished = bridge.updates.firstWhere((u) => u.terminal);
      await bridge.start(conversation: conversation, callId: 'c', request: 'r');
      await finished;
      // The conversation slot, re-read when the task ran (refreshed key), not the support route.
      expect(cloud.calls.map((c) => (c.endpoint, c.key)), [
        ('https://chat.example/v1', 'k2'),
      ]);
    },
  );

  test(
    'a switch to on-device chat after the receipt fails the task instead of rerouting it',
    () async {
      final settings = _Scripted([
        () => _cloudKey('k1'),
        () => _local,
      ], support: _support);
      final bridge = bridgeFor(settings);
      final conversation = await store.create();
      final finished = bridge.updates.firstWhere((u) => u.terminal);
      await bridge.start(conversation: conversation, callId: 'c', request: 'r');
      expect((await finished).text, isNotEmpty);
      expect(bridge.worker.error, 'model_settings_required');
      expect(cloud.calls, isEmpty, reason: 'not moved to the support route');
      expect(llm.loads, isEmpty);
      expect(llm.generations, isEmpty);
    },
  );

  test('an unenrolled experience model does not count as a route', () async {
    var asked = 0;
    final bridge = bridgeFor(
      _LocalChat(),
      experience: () async {
        asked++;
        throw const AgentFailure('experience_enrollment_required');
      },
    );
    final task = await taskConversation(bridge);
    final origin = store.conversation(task)['delegate_origin'] as String;
    await expectLater(
      bridge.continueTask(task, '帮我查一下'),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'model_settings_required',
        ),
      ),
    );
    expect(asked, 1);
    expect(receipts(origin), 0, reason: 'no "task continued" receipt');
    expect(cloud.calls, isEmpty);
  });

  test('a usable experience model runs the user\'s own task', () async {
    final bridge = bridgeFor(_LocalChat(), experience: () async => _experience);
    final task = await taskConversation(bridge);
    await bridge.continueTask(task, '帮我查一下');
    expect(cloud.calls.map((c) => c.endpoint), [_experience.endpoint]);
    expect(llm.generations, isEmpty);
  });

  test('a settings failure keeps its own code', () async {
    final bridge = bridgeFor(
      _Scripted([() => throw const AgentFailure('chatgpt_account_changed')]),
    );
    final conversation = await store.create();
    await expectLater(
      bridge.start(conversation: conversation, callId: 'c', request: 'r'),
      throwsA(
        isA<AgentFailure>().having(
          (e) => e.code,
          'code',
          'chatgpt_account_changed',
        ),
      ),
    );
    expect(receipts(conversation), 0);
    expect(bridge.busy, isFalse);
  });
}
