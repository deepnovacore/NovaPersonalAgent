import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/space/chat_message.dart';
import 'package:nova_mobile/space/client_state.dart';
import 'package:nova_mobile/space/voice_message.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/speech_player.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'space_client_test.dart' show MemorySpacePersistence;
import 'support/speech_fixture.dart';

const _voice = {'script': '早上好，今天有三件事。', 'duration_ms': 4600};
Map<String, dynamic> _message({Object? voice = _voice, String id = 'm1'}) => {
  'id': id,
  'role': 'assistant',
  'status': 'completed',
  'text': '原始通知内容',
  'voice': ?voice,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SpeechAudio audio;
  late AudioOwner owner;
  late FakeTts tts;
  VoiceConfiguration? config;
  SpaceVoiceMessages? built;

  Future<void> pumpMessage(
    WidgetTester tester,
    Map<String, dynamic> message, {
    bool withVoices = true,
    String language = 'zh',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpaceChatMessage(
            message: message,
            language: language,
            voiceMessages: withVoices ? built : null,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester, [int steps = 4]) async {
    for (var i = 0; i < steps; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    audio = SpeechAudio();
    tts = FakeTts(chunks: [pcm(4800)]);
    config = speakable();
  });
  SpaceVoiceMessages build({int maxHeard = 512}) {
    // Created in the test body: a future made in setUp would need a real turn.
    owner = AudioOwner();
    return built = SpaceVoiceMessages(
      SpeechPlayer(
        audio: audio,
        owner: owner,
        readConfiguration: () async => config,
        createTts: (_) => tts,
        endGrace: const Duration(milliseconds: 30),
      ),
      maxHeard: maxHeard,
    );
  }

  tearDown(() {
    built?.dispose();
    built = null;
  });

  testWidgets('a spoken message is a voice bubble with an approximate length', (
    tester,
  ) async {
    build();
    await pumpMessage(tester, _message());
    expect(find.byKey(const ValueKey('voice.bubble')), findsOneWidget);
    expect(find.text('约 5″'), findsOneWidget);
    expect(find.byKey(const ValueKey('voice.unheard')), findsOneWidget);
    expect(find.byKey(const ValueKey('voice.play')), findsOneWidget);
    expect(find.text('原始通知内容'), findsNothing);
    expect(find.text('早上好，今天有三件事。'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('语音消息，约5秒，未听')), findsOneWidget);
  });

  testWidgets('English labels', (tester) async {
    build();
    await pumpMessage(tester, _message(), language: 'en');
    expect(find.text('~5s'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('Voice message, about 5 seconds, unheard')),
      findsOneWidget,
    );
  });

  testWidgets('without phone speech the message is plain text as before', (
    tester,
  ) async {
    config = null;
    build();
    await pumpMessage(tester, _message());
    expect(find.byKey(const ValueKey('voice.bubble')), findsNothing);
    expect(find.text('原始通知内容'), findsOneWidget);
    await pumpMessage(tester, _message(), withVoices: false);
    expect(find.byKey(const ValueKey('voice.bubble')), findsNothing);
    expect(find.text('原始通知内容'), findsOneWidget);
  });

  testWidgets('malformed voice data is ignored', (tester) async {
    build();
    for (final bad in <Object?>[
      'text',
      {'script': 1, 'duration_ms': 1000},
      {'script': 'a', 'duration_ms': '5'},
      {'script': 'a', 'duration_ms': -1},
      {'script': '   ', 'duration_ms': 1000},
      {'script': 'x' * 401, 'duration_ms': 1000},
      {'duration_ms': 1000},
    ]) {
      await pumpMessage(tester, _message(voice: bad));
      expect(find.byKey(const ValueKey('voice.bubble')), findsNothing);
      expect(find.text('原始通知内容'), findsOneWidget);
    }
  });

  testWidgets('tap synthesizes, plays, clears the dot and caches the clip', (
    tester,
  ) async {
    build();
    await pumpMessage(tester, _message());
    await tester.tap(find.byKey(const ValueKey('voice.bubble')));
    await settle(tester);
    expect(find.byKey(const ValueKey('voice.stop')), findsOneWidget);
    expect(find.byKey(const ValueKey('voice.unheard')), findsNothing);
    await settle(tester, 20);
    expect(find.byKey(const ValueKey('voice.play')), findsOneWidget);
    expect(tts.calls, 1);
    expect(
      (await SharedPreferences.getInstance()).getStringList(
        SpaceVoiceMessages.heardKey,
      ),
      ['m1'],
    );
    await tester.tap(find.byKey(const ValueKey('voice.bubble')));
    await settle(tester, 20);
    expect(tts.calls, 1, reason: 'replay uses the in-memory clip');
    expect(audio.starts, 2);
  });

  testWidgets('a bubble shows loading while synthesizing and stops on tap', (
    tester,
  ) async {
    tts = FakeTts(hang: true);
    build();
    await pumpMessage(tester, _message());
    await tester.tap(find.byKey(const ValueKey('voice.bubble')));
    await tester.pump();
    expect(find.byKey(const ValueKey('voice.loading')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('voice.bubble')));
    await settle(tester);
    expect(find.byKey(const ValueKey('voice.play')), findsOneWidget);
    expect(find.byKey(const ValueKey('voice.notice')), findsNothing);
    expect(tts.cancelled, true);
    expect(owner.busy, false);
  });

  testWidgets('tapping a playing bubble stops it', (tester) async {
    build();
    await pumpMessage(tester, _message());
    await tester.tap(find.byKey(const ValueKey('voice.bubble')));
    await settle(tester, 2);
    expect(owner.busy, true);
    await tester.tap(find.byKey(const ValueKey('voice.bubble')));
    await settle(tester, 2);
    expect(find.byKey(const ValueKey('voice.play')), findsOneWidget);
    expect(owner.busy, false);
  });

  testWidgets('a failed synthesis expands the text with a short error', (
    tester,
  ) async {
    tts = FakeTts(error: const CascadeFailure('tts_http_failed'));
    build();
    await pumpMessage(tester, _message());
    await tester.tap(find.byKey(const ValueKey('voice.bubble')));
    await settle(tester);
    expect(find.byKey(const ValueKey('voice.notice')), findsOneWidget);
    expect(find.textContaining('语音合成失败'), findsOneWidget);
    final transcript = tester.widget<SelectableText>(
      find.byKey(const ValueKey('voice.transcript')),
    );
    expect(transcript.data, '早上好，今天有三件事。\n\n原始通知内容');
    // The dot stays: nothing was heard.
    expect(find.byKey(const ValueKey('voice.unheard')), findsOneWidget);
  });

  testWidgets('audio in use is reported without expanding or taking over', (
    tester,
  ) async {
    build();
    final call = Object();
    await owner.acquire(call, () async {});
    await pumpMessage(tester, _message());
    await tester.tap(find.byKey(const ValueKey('voice.bubble')));
    await settle(tester);
    expect(find.textContaining('正在通话或语音输入'), findsOneWidget);
    expect(find.byKey(const ValueKey('voice.transcript')), findsNothing);
    expect(owner.owns(call), true);
    expect(tts.calls, 0);
  });

  testWidgets('long press offers transcript and copy', (tester) async {
    build();
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpMessage(tester, _message());
    await tester.longPress(find.byKey(const ValueKey('voice.bubble')));
    await tester.pumpAndSettle();
    expect(find.text('转文本'), findsOneWidget);
    expect(find.text('复制文本'), findsOneWidget);
    await tester.tap(find.text('转文本'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('voice.transcript')), findsOneWidget);
    expect(find.byKey(const ValueKey('voice.unheard')), findsNothing);
    expect(find.textContaining('早上好，今天有三件事。'), findsOneWidget);
    expect(find.textContaining('原始通知内容'), findsOneWidget);
    await tester.longPress(find.byKey(const ValueKey('voice.bubble')));
    await tester.pumpAndSettle();
    expect(find.text('收起文本'), findsOneWidget);
    await tester.tap(find.text('复制文本'));
    await tester.pumpAndSettle();
    expect(copied, '早上好，今天有三件事。');
    await tester.longPress(find.byKey(const ValueKey('voice.bubble')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('收起文本'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('voice.transcript')), findsNothing);
  });

  testWidgets('heard messages persist and the list is bounded', (tester) async {
    SharedPreferences.setMockInitialValues({
      SpaceVoiceMessages.heardKey: ['m1'],
    });
    build(maxHeard: 3);
    await pumpMessage(tester, _message());
    expect(find.byKey(const ValueKey('voice.unheard')), findsNothing);
    await pumpMessage(tester, _message(id: 'm2'));
    expect(find.byKey(const ValueKey('voice.unheard')), findsOneWidget);
    for (final id in ['m2', 'm3', 'm4']) {
      await built!.markHeard(id);
    }
    expect(
      (await SharedPreferences.getInstance()).getStringList(
        SpaceVoiceMessages.heardKey,
      ),
      ['m2', 'm3', 'm4'],
    );
    expect(built!.isHeard('m1'), false);
  });

  testWidgets('marking one heard while loading keeps the saved list', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      SpaceVoiceMessages.heardKey: ['m1'],
    });
    build();
    await built!.markHeard('m2');
    expect(
      (await SharedPreferences.getInstance()).getStringList(
        SpaceVoiceMessages.heardKey,
      ),
      ['m1', 'm2'],
    );
  });

  test('chat.final keeps the script only for the same text', () async {
    final state = SpaceClientState(MemorySpacePersistence());
    state.messages.add({
      'id': 'm1',
      'role': 'assistant',
      'text': 'same',
      'voice': _voice,
    });
    Map<String, dynamic> done(String text) => {
      'v': 1,
      'type': 'chat.final',
      'op_id': 'op',
      'message_id': 'm1',
      'conversation_id': 'chat:main',
      'text': text,
      'status': 'completed',
    };
    await state.apply(done('same'));
    expect(state.messages.single['voice'], _voice);
    await state.apply(done('edited'));
    expect(state.messages.single.containsKey('voice'), false);
  });
}
