import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/dictation_composer.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/personal/life_reducer.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_chat_test.dart' show FakeNative;
import 'agent_core_test.dart' show MemoryPersistence;
import 'support/fake_audio.dart';

final _asr = jsonEncode(
  const VoiceConfiguration(
    asr: VoiceServiceConfiguration(
      endpoint: 'https://example.com/v1beta',
      model: 'fixture-asr',
      key: 'fixture-key',
    ),
  ).toJson(),
);

/// Replies once [release] completes; with [tool] it first asks to create a
/// todo, which needs the user's approval.
class _HeldModel extends ModelClient {
  _HeldModel({this.tool = false});
  final bool tool;
  var release = Completer<void>();
  int rounds = 0;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    if (tool && rounds++ == 0) {
      yield {
        'tool_calls': [
          {
            'index': 0,
            'id': 'todo',
            'function': {
              'name': 'life_create',
              'arguments': jsonEncode({'kind': 'todo', 'title': 'Buy milk'}),
            },
          },
        ],
      };
      return;
    }
    await release.future;
    yield {'content': 'Sure'};
  }

  /// A stop ends the wait, as a cancelled request would.
  @override
  void cancel() {
    if (!release.isCompleted) release.complete();
  }
}

class _Fixture {
  _Fixture({this.voice = true, this.tool = false});
  final bool voice, tool;
  final audio = FakeAudio();
  final owner = AudioOwner();
  final key = GlobalKey<LocalChatPanelState>();
  late final ConversationStore store;
  late final AgentCoreHost host;
  late final _HeldModel model = _HeldModel(tool: tool);
  late final String first, second;
  int writes = 0, approvals = 0;

  Future<void> open() async {
    FlutterSecureStorage.setMockInitialValues({
      if (voice) VoiceSettings.storageKey: _asr,
    });
    store = ConversationStore(MemoryPersistence());
    await store.open();
    first = await store.create();
    second = await store.create();
    final settings = ModelSettings(native: FakeNative());
    await settings.save(
      endpoint: 'https://example.com',
      model: 'm',
      key: 'secret',
    );
    final journal = ToolJournal(MemoryPersistence());
    await journal.open();
    host = AgentCoreHost(
      store: store,
      settings: settings,
      clientFactory: () => model,
      tools: ToolRunner(
        registry: ToolRegistry(
          snapshot: emptyLife,
          hasConflict: () => false,
          mutate: (input, {required operationId}) async {
            writes++;
            return {};
          },
          fetch: (_) async => {},
        ),
        journal: journal,
      ),
    );
  }

  Widget panel(String conversation) => MaterialApp(
    home: Scaffold(
      body: LocalChatPanel(
        key: key,
        host: host,
        conversationId: conversation,
        audioOwner: owner,
        dictationAudio: audio,
        requestMicrophone: () async => true,
      ),
    ),
  );

  LocalChatPanelState get state => key.currentState!;
  List get messages => store.conversation(first)['messages'] as List;

  /// What PhoneDictation hands over when a release was recognized.
  Future<void> speak(WidgetTester tester, String text) async {
    state.dictation!.onText(text);
    await tester.pump();
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    model.cancel();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    host.dispose();
    await audio.controller.close();
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('composer mode', () {
    testWidgets('opens on the pad when dictation is set up and nothing waits', (
      tester,
    ) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      expect(find.byType(DictationPad), findsOneWidget);
      expect(find.text('按住说话'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byTooltip('键盘输入'), findsOneWidget);
      // Nothing to send: no send key beside the bar.
      expect(find.byTooltip('发送'), findsNothing);
      await fixture.close(tester);
    });

    testWidgets('keeps the text field when dictation is not set up', (
      tester,
    ) async {
      final fixture = _Fixture(voice: false);
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(DictationPad), findsNothing);
      // The mic key still opens the pad, which explains what is missing.
      await tester.tap(find.byTooltip('语音输入'));
      await _settle(tester);
      expect(find.byType(DictationPad), findsOneWidget);
      await fixture.close(tester);
    });

    testWidgets('a restored draft keeps the text field', (tester) async {
      final fixture = _Fixture();
      await fixture.open();
      await fixture.store.saveDraft(fixture.first, 'half a thought');
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      expect(find.byType(DictationPad), findsNothing);
      expect(find.text('half a thought'), findsOneWidget);
      await fixture.close(tester);
    });

    testWidgets('a pending attachment keeps the text field', (tester) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.second));
      await _settle(tester);
      expect(find.byType(DictationPad), findsOneWidget);
      fixture.state.attachmentDrafts[fixture.first] = [
        {'kind': 'document', 'path': '/workspace/inbox/a.pdf'},
      ];
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      expect(find.byType(DictationPad), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      await fixture.close(tester);
    });

    testWidgets('shared content is shown, not hidden behind the pad', (
      tester,
    ) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      // Busy elsewhere, so the shared item waits in the composer.
      unawaited(
        fixture.host.send(fixture.second, 'other', approve: (_) async => true),
      );
      await _settle(tester);
      expect(
        await fixture.state.acceptShared('', [
          {'kind': 'document', 'path': '/workspace/inbox/b.pdf'},
        ]),
        isTrue,
      );
      await _settle(tester);
      expect(find.byType(DictationPad), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('b.pdf'), findsOneWidget);
      await fixture.close(tester);
    });

    testWidgets('the choice persists; automatic fallbacks never change it', (
      tester,
    ) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      fixture.state.prefill('From a card');
      await _settle(tester);
      expect(find.byType(DictationPad), findsNothing);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getBool('composer_voice'), isNull);

      fixture.state.input.clear();
      await tester.tap(find.byTooltip('语音输入'));
      await _settle(tester);
      expect(preferences.getBool('composer_voice'), isTrue);
      await tester.tap(find.byTooltip('键盘输入'));
      await _settle(tester);
      expect(preferences.getBool('composer_voice'), isFalse);
      // One tap reaches typing with the keyboard up.
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(DictationPad), findsNothing);
      await fixture.close(tester);
    });
  });

  group('release sends', () {
    testWidgets('through the normal send path and back to the pad', (
      tester,
    ) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      await fixture.speak(tester, '明天提醒我买牛奶');
      expect(find.byType(TextField), findsNothing);
      await _settle(tester);
      expect(fixture.messages.first['content'], '明天提醒我买牛奶');
      expect(find.byType(DictationPad), findsOneWidget);
      expect(find.text('已发送'), findsOneWidget);
      expect(find.text('撤回'), findsOneWidget);
      // While the agent runs the stop key stays.
      expect(find.byTooltip('停止'), findsOneWidget);
      fixture.model.cancel();
      await _settle(tester);
      expect(fixture.messages.last['content'], 'Sure');
      await fixture.close(tester);
    });

    testWidgets('a draft typed before speaking is never sent on release', (
      tester,
    ) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      await tester.tap(find.byTooltip('键盘输入'));
      await _settle(tester);
      await tester.enterText(find.byType(TextField), 'Dear');
      await tester.tap(find.byTooltip('语音输入'));
      await _settle(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(DictationPad)),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await _settle(tester);
      expect(find.text('松开转文字 · 上滑取消'), findsOneWidget);
      await fixture.state.cancelDictation();
      await gesture.up();
      await _settle(tester);
      fixture.state.dictation!.onText('team');
      await _settle(tester);
      expect(fixture.state.input.text, 'Dear\nteam');
      expect(fixture.messages, isEmpty);
      await fixture.close(tester);
    });

    testWidgets('the held pad says release sends', (tester) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(DictationPad)),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await _settle(tester);
      expect(fixture.state.dictation!.recording, isTrue);
      expect(find.text('松开发送 · 上滑取消'), findsOneWidget);
      await fixture.state.cancelDictation();
      await gesture.up();
      await _settle(tester);
      await fixture.close(tester);
    });
  });

  group('undo', () {
    testWidgets('removes the turn and gives the words back to edit', (
      tester,
    ) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      await fixture.speak(tester, '给王总打电话');
      await _settle(tester);
      expect(fixture.messages, isNotEmpty);
      await tester.tap(find.text('撤回'));
      await _settle(tester);
      expect(fixture.messages, isEmpty);
      expect(fixture.host.busy, isFalse);
      expect(fixture.host.error, isNull);
      expect(find.byType(TextField), findsOneWidget);
      expect(fixture.state.input.text, '给王总打电话');
      expect(tester.testTextInput.isVisible, isTrue);
      expect(find.text('这条回复没说完'), findsNothing);
      await fixture.close(tester);
    });

    testWidgets('says so when it is too late, losing nothing', (tester) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      await fixture.speak(tester, '你好');
      fixture.model.cancel();
      await _settle(tester);
      // Another conversation took a turn since.
      await fixture.host.send(
        fixture.second,
        'elsewhere',
        approve: (_) async => true,
      );
      await _settle(tester);
      await tester.tap(find.text('撤回'));
      await _settle(tester);
      expect(find.text('来不及撤回了'), findsOneWidget);
      expect(fixture.messages.first['content'], '你好');
      expect(find.byType(DictationPad), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('来不及撤回了'), findsNothing);
      await fixture.close(tester);
    });

    testWidgets('goes away after five seconds', (tester) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      await fixture.speak(tester, '你好');
      await _settle(tester);
      expect(find.text('撤回'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(find.text('撤回'), findsNothing);
      await fixture.close(tester);
    });

    testWidgets('ends when a new recording starts', (tester) async {
      final fixture = _Fixture();
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      await fixture.speak(tester, '你好');
      fixture.model.cancel();
      await _settle(tester);
      expect(find.text('撤回'), findsOneWidget);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(DictationPad)),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await _settle(tester);
      expect(find.text('撤回'), findsNothing);
      await fixture.state.cancelDictation();
      await gesture.up();
      await _settle(tester);
      await fixture.close(tester);
    });

    testWidgets('a spoken message asks before a tool acts, which ends undo', (
      tester,
    ) async {
      final fixture = _Fixture(tool: true);
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      await fixture.speak(tester, '记一下买牛奶');
      await _settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(fixture.writes, 0);
      expect(find.text('撤回'), findsNothing);
      await tester.tap(find.text('拒绝'));
      fixture.model.cancel();
      await _settle(tester);
      expect(fixture.writes, 0);
      await fixture.close(tester);
    });
  });

  group('retract', () {
    late ConversationStore store;
    late AgentCoreHost host;
    late _HeldModel model;
    late String id, other;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      store = ConversationStore(MemoryPersistence());
      await store.open();
      id = await store.create();
      other = await store.create();
      final settings = ModelSettings(native: FakeNative());
      await settings.save(
        endpoint: 'https://example.com',
        model: 'm',
        key: 'secret',
      );
      model = _HeldModel();
      host = AgentCoreHost(
        store: store,
        settings: settings,
        clientFactory: () => model,
      );
    });
    tearDown(() {
      model.cancel();
      host.dispose();
    });

    List messages(String id) => store.conversation(id)['messages'] as List;

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(done(), isTrue);
    }

    test('stops the running turn and removes only it', () async {
      model.release.complete();
      await host.send(id, 'first', approve: (_) async => true);
      model.release = Completer<void>();
      final run = host.send(id, 'second', approve: (_) async => true);
      await until(() => messages(id).length == 3);
      expect(await host.retract(id, 'second'), isTrue);
      await run;
      expect([for (final m in messages(id)) m['content']], ['first', 'Sure']);
      expect(store.conversation(id)['active_turn'], isNull);
      expect(host.error, isNull);
    });

    test('a finished turn can be taken back, an earlier one never', () async {
      model.release.complete();
      await host.send(id, 'same', approve: (_) async => true);
      await host.send(id, 'same', approve: (_) async => true);
      expect(await host.retract(id, 'same'), isTrue);
      expect([for (final m in messages(id)) m['content']], ['same', 'Sure']);
      // The remaining turn is an earlier one: not this host's newest.
      expect(await host.retract(id, 'same'), isFalse);
      expect(messages(id), hasLength(2));
    });

    test('refuses after a later turn elsewhere or a different text', () async {
      model.release.complete();
      await host.send(id, 'mine', approve: (_) async => true);
      expect(await host.retract(id, 'not mine'), isFalse);
      expect(await host.retract(other, 'mine'), isFalse);
      await host.send(other, 'later', approve: (_) async => true);
      expect(await host.retract(id, 'mine'), isFalse);
      expect(messages(id), hasLength(2));
    });

    test('never runs while another conversation owns the lane', () async {
      model.release.complete();
      await host.send(id, 'mine', approve: (_) async => true);
      model.release = Completer<void>();
      final run = host.send(other, 'busy', approve: (_) async => true);
      await until(() => messages(other).isNotEmpty);
      expect(await host.retract(id, 'mine'), isFalse);
      expect(await host.retract(other, 'mine'), isFalse);
      expect(host.busy, isTrue);
      model.cancel();
      await run;
      expect(messages(id), hasLength(2));
      expect(messages(other), hasLength(2));
    });

    test('keeps what arrived from outside during the turn', () async {
      model.release.complete();
      await host.send(id, 'ask', approve: (_) async => true);
      await store.append(id, {
        'role': 'assistant',
        'content': 'call summary',
      }, external: true);
      expect(await host.retract(id, 'ask'), isTrue);
      expect([for (final m in messages(id)) m['content']], ['call summary']);
    });
  });

  group('ConversationStore.retractTurn', () {
    test(
      'removes from the newest user message, keeping outside rows',
      () async {
        final store = ConversationStore(MemoryPersistence());
        await store.open();
        final id = await store.create();
        await store.append(id, {'role': 'user', 'content': 'a'});
        await store.append(id, {'role': 'assistant', 'content': 'b'});
        await store.append(id, {'role': 'user', 'content': 'c'});
        await store.checkpointTurn(id, {'draft': ''});
        await store.append(id, {
          'role': 'assistant',
          'content': 'task done',
          'delegate_id': 't',
          'delegate_status': 'completed',
        }, external: true);
        await store.append(id, {'role': 'assistant', 'content': 'd'});
        final messages = store.conversation(id)['messages'] as List;
        final first = messages[0]['time'] as String;
        final newest = messages[2]['time'] as String;
        expect(await store.retractTurn(id, first), isFalse);
        expect(store.conversation(id)['messages'], hasLength(5));
        expect(await store.retractTurn(id, newest), isTrue);
        expect(
          [
            for (final m in store.conversation(id)['messages'] as List)
              m['content'],
          ],
          ['a', 'b', 'task done'],
        );
        expect(store.conversation(id)['active_turn'], isNull);
      },
    );
  });

  testWidgets('the send key icon stays a stop square while running', (
    tester,
  ) async {
    // Guard for the pad layout: the only key right of the bar besides "+"
    // is the stop key of a running turn.
    final fixture = _Fixture();
    await fixture.open();
    await tester.pumpWidget(fixture.panel(fixture.first));
    await _settle(tester);
    await fixture.speak(tester, '在吗');
    await _settle(tester);
    expect(find.widgetWithIcon(IconButton, LucideIcons.square), findsOneWidget);
    await fixture.close(tester);
  });
}
