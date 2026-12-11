import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/approval_card.dart';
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
  final audio = LiveFakeAudio();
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

      // The voice key folds away under a draft; once it is gone the
      // voice-first pad comes back without anything being saved.
      fixture.state.input.clear();
      await _settle(tester);
      expect(find.byType(DictationPad), findsOneWidget);
      expect(preferences.getBool('composer_voice'), isNull);
      await tester.tap(find.byTooltip('键盘输入'));
      await _settle(tester);
      expect(preferences.getBool('composer_voice'), isFalse);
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
      // Sent is sent: no take-back offer lingers over the pad.
      expect(find.text('撤回'), findsNothing);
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

  group('spoken messages', () {
    testWidgets('a spoken message asks before a tool acts', (tester) async {
      final fixture = _Fixture(tool: true);
      await fixture.open();
      await tester.pumpWidget(fixture.panel(fixture.first));
      await _settle(tester);
      await fixture.speak(tester, '记一下买牛奶');
      await _settle(tester);
      expect(find.byType(ApprovalCard), findsOneWidget);
      expect(fixture.writes, 0);
      await tester.tap(find.byKey(const ValueKey('approval.deny')));
      fixture.model.cancel();
      await _settle(tester);
      expect(fixture.writes, 0);
      await fixture.close(tester);
    });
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
