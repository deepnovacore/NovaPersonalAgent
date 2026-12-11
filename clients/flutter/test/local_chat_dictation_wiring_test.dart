import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/failed_send.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/dictation_composer.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'support/fake_audio.dart';
import 'package:nova_mobile/ui/nova_notice.dart';

class _ComposerFixture {
  final audio = LiveFakeAudio();
  final owner = AudioOwner();
  final key = GlobalKey<LocalChatPanelState>();
  late final ConversationStore store;
  late final AgentCoreHost host;
  late final String first, second;
  int microphoneRequests = 0;

  Future<void> open() async {
    store = ConversationStore(MemoryPersistence());
    await store.open();
    first = await store.create();
    second = await store.create();
    host = AgentCoreHost(store: store, settings: ModelSettings());
  }

  Widget panel(
    String conversation, {
    Future<void> Function(String, ToolApproval)? onTaskText,
  }) => MaterialApp(
    home: Scaffold(
      body: LocalChatPanel(
        key: key,
        host: host,
        conversationId: conversation,
        onTaskText: onTaskText,
        audioOwner: owner,
        dictationAudio: audio,
        requestMicrophone: () async {
          microphoneRequests++;
          return true;
        },
      ),
    ),
  );

  Future<void> openPad(WidgetTester tester) async {
    await tester.tap(find.byTooltip('语音输入'));
    await tester.pumpAndSettle();
  }

  Future<TestGesture> record(WidgetTester tester) async {
    if (find.byType(DictationPad).evaluate().isEmpty) await openPad(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(DictationPad)),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(key.currentState!.dictation!.recording, true);
    return gesture;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    host.dispose();
    await audio.controller.close();
  }
}

void main() {
  setUp(() {
    // These start from typing: a user who chose the keyboard. The voice-first
    // default is covered in voice_first_composer_test.dart.
    SharedPreferences.setMockInitialValues({'composer_voice': false});
    FlutterSecureStorage.setMockInitialValues({
      VoiceSettings.storageKey: jsonEncode(
        const VoiceConfiguration(
          asr: VoiceServiceConfiguration(
            endpoint: 'https://example.com/v1beta',
            model: 'fixture-asr',
            key: 'fixture-key',
          ),
        ).toJson(),
      ),
    });
  });

  testWidgets('opening the local composer never requests microphone access', (
    tester,
  ) async {
    final fixture = _ComposerFixture();
    await fixture.open();
    await tester.pumpWidget(fixture.panel(fixture.first));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('composer.voiceWaves')), findsOneWidget);
    expect(fixture.microphoneRequests, 0);
    expect(fixture.audio.startCount, 0);
    expect(fixture.key.currentState!.dictation!.busy, false);
    expect(fixture.store.conversation(fixture.first)['messages'], isEmpty);
    await fixture.close(tester);
  });

  testWidgets('a pad tap shows an inline hint without covering the composer', (
    tester,
  ) async {
    final fixture = _ComposerFixture();
    await fixture.open();
    await tester.pumpWidget(fixture.panel(fixture.first));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Keep my draft');
    await fixture.openPad(tester);
    expect(find.text('按住继续说'), findsOneWidget);
    await tester.tap(find.byType(DictationPad));
    await tester.pumpAndSettle();
    final hint = find.text('按住说话，松开转文字');
    expect(hint, findsOneWidget);
    expect(find.byKey(NovaFloatingNotice.key), findsNothing);
    expect(
      tester.getBottomLeft(hint).dy,
      lessThan(tester.getTopLeft(find.byType(DictationPad)).dy),
    );
    final send = find.widgetWithIcon(IconButton, LucideIcons.arrowUp);
    expect(tester.widget<IconButton>(send).onPressed, isNotNull);
    // Whatever the tap started on contact was let go at once.
    expect(fixture.audio.stopCount, fixture.audio.startCount);
    expect(fixture.key.currentState!.input.text, 'Keep my draft');
    final gesture = await fixture.record(tester);
    expect(hint, findsNothing);
    await fixture.key.currentState!.cancelDictation();
    await gesture.up();
    await tester.pumpAndSettle();
    await fixture.close(tester);
  });

  testWidgets('typed text folds the voice key away until it is cleared', (
    tester,
  ) async {
    final fixture = _ComposerFixture();
    await fixture.open();
    await tester.pumpWidget(fixture.panel(fixture.first));
    await tester.pumpAndSettle();
    final voice = find.byTooltip('语音输入');
    expect(tester.getSize(voice).width, greaterThan(0));
    fixture.key.currentState!.input.text = 'hello';
    await tester.pumpAndSettle();
    expect(find.byTooltip('语音输入').hitTestable(), findsNothing);
    fixture.key.currentState!.input.text = '';
    await tester.pumpAndSettle();
    expect(find.byTooltip('语音输入').hitTestable(), findsOneWidget);
    await fixture.close(tester);
  });

  testWidgets('recording disables sending an existing draft without autosend', (
    tester,
  ) async {
    final fixture = _ComposerFixture();
    await fixture.open();
    await tester.pumpWidget(fixture.panel(fixture.first));
    await tester.pumpAndSettle();
    // The draft lands as the voice key is tapped, before the key folds away.
    fixture.key.currentState!.input.text = 'Keep my existing draft';
    final gesture = await fixture.record(tester);
    final send = find.widgetWithIcon(IconButton, LucideIcons.arrowUp);
    expect(tester.widget<IconButton>(send).onPressed, isNull);
    expect(fixture.key.currentState!.input.text, 'Keep my existing draft');
    expect(fixture.store.conversation(fixture.first)['messages'], isEmpty);
    expect(fixture.host.busy, false);
    await fixture.key.currentState!.cancelDictation();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(fixture.audio.stopCount, 1);
    expect(fixture.key.currentState!.input.text, 'Keep my existing draft');
    expect(fixture.store.conversation(fixture.first)['messages'], isEmpty);
    expect(tester.widget<IconButton>(send).onPressed, isNotNull);
    await fixture.close(tester);
  });

  testWidgets('switching chats cancels recording and preserves each draft', (
    tester,
  ) async {
    final fixture = _ComposerFixture();
    await fixture.open();
    await tester.pumpWidget(fixture.panel(fixture.second));
    await tester.pumpAndSettle();
    fixture.key.currentState!.input.text = 'Second chat draft';
    await tester.pumpWidget(fixture.panel(fixture.first));
    await tester.pumpAndSettle();
    fixture.key.currentState!.input.text = 'First chat draft';
    final gesture = await fixture.record(tester);
    await tester.pumpWidget(fixture.panel(fixture.second));
    expect(fixture.key.currentState!.dictation!.busy, false);
    await tester.pumpAndSettle();
    expect(fixture.audio.stopCount, 1);
    expect(find.byType(TextField), findsOneWidget);
    expect(fixture.key.currentState!.input.text, 'Second chat draft');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(fixture.key.currentState!.input.text, 'Second chat draft');
    expect(fixture.store.conversation(fixture.first)['messages'], isEmpty);
    expect(fixture.store.conversation(fixture.second)['messages'], isEmpty);
    await tester.pumpWidget(fixture.panel(fixture.first));
    await tester.pumpAndSettle();
    expect(fixture.key.currentState!.input.text, 'First chat draft');
    expect(fixture.microphoneRequests, 1);
    expect(fixture.audio.startCount, 1);
    await fixture.close(tester);
  });

  testWidgets('a spoken draft that fails to send stays in the chat to resend', (
    tester,
  ) async {
    final fixture = _ComposerFixture();
    await fixture.open();
    final sent = <String>[];
    var refuse = true;
    await tester.pumpWidget(
      fixture.panel(
        fixture.first,
        onTaskText: (text, _) async {
          if (refuse) throw StateError('offline');
          sent.add(text);
        },
      ),
    );
    await tester.pumpAndSettle();
    await fixture.openPad(tester);
    final state = fixture.key.currentState!;
    state.dictation!.onText('讲完的话');
    await tester.pumpAndSettle();
    expect(find.byType(DictationPad), findsNothing);
    expect(state.input.text, '讲完的话');
    expect(fixture.store.conversation(fixture.first)['messages'], isEmpty);
    // A failed send keeps the spoken words in the chat, ready to resend.
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FailedSend, '讲完的话'), findsOneWidget);
    expect(state.input.text, isEmpty);
    refuse = false;
    // The failure notice floats over the composer until dismissed.
    NovaFloatingNotice.dismiss();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('failed.resend')));
    await tester.pump();
    expect(sent, ['讲完的话']);
    expect(find.byType(DictationPad), findsOneWidget);
    await tester.pumpAndSettle();
    await fixture.close(tester);
  });

  testWidgets('a card that fills the draft leaves the pad', (tester) async {
    final fixture = _ComposerFixture();
    await fixture.open();
    await tester.pumpWidget(fixture.panel(fixture.first));
    await tester.pumpAndSettle();
    await fixture.openPad(tester);
    fixture.key.currentState!.prefill('From a card');
    await tester.pumpAndSettle();
    expect(find.text('From a card'), findsOneWidget);
    expect(find.byType(DictationPad), findsNothing);
    await fixture.close(tester);
  });

  testWidgets('the send key only sends; live voice is in the header', (
    tester,
  ) async {
    final fixture = _ComposerFixture();
    await fixture.open();
    await tester.pumpWidget(fixture.panel(fixture.first));
    await tester.pumpAndSettle();
    expect(find.byTooltip('实时语音'), findsNothing);
    // An empty composer shows no send key; it appears with the first word.
    expect(find.byTooltip('发送'), findsNothing);
    await tester.enterText(find.byType(TextField), '你好');
    await tester.pumpAndSettle();
    expect(find.byTooltip('实时语音'), findsNothing);
    expect(find.byTooltip('发送'), findsOneWidget);
    await fixture.close(tester);
  });

  testWidgets('typing keeps most of a narrow composer', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixture = _ComposerFixture();
    await fixture.open();
    await tester.pumpWidget(fixture.panel(fixture.first));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(TextField)).width,
      greaterThanOrEqualTo(170),
    );
    await fixture.close(tester);
  });
}
