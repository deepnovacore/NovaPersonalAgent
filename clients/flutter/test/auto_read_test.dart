import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/voice/auto_read.dart';
import 'package:nova_mobile/voice/speech_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;
import 'support/speech_fixture.dart';

class _Model extends ModelClient {
  _Model(this.reply);
  final String reply;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    yield {'content': reply};
  }
}

class _Speech extends SpeechPlayer {
  _Speech() : super(audio: SpeechAudio(), owner: AudioOwner());
  final spoken = <String>[];
  @override
  Future<SpeechResult> speak(
    Object ownerTag,
    String text, {
    String? id,
    dynamic config,
  }) async {
    spoken.add(text);
    return const SpeechResult(SpeechOutcome.completed);
  }
}

Future<_Speech> _chat(WidgetTester tester, String reply) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  await store.ensureMain();
  final host = AgentCoreHost(
    store: store,
    settings: FixtureSettings(),
    clientFactory: () => _Model(reply),
  );
  addTearDown(host.dispose);
  final speech = _Speech();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LocalChatPanel(
          host: host,
          conversationId: ConversationStore.mainId,
          language: 'en',
          speech: speech,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), 'hello');
  await tester.pump();
  await tester.tap(find.byTooltip('Send'));
  await tester.pumpAndSettle();
  return speech;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AutoRead.reset();
  });

  testWidgets('a finished reply is read aloud while the switch is on', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final speech = await _chat(
      tester,
      '**Hi** there. See [docs](https://x.y).',
    );
    expect(speech.spoken, ['Hi there. See docs.']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('nothing is read while the switch is off', (tester) async {
    final speech = await _chat(tester, 'Hi there.');
    expect(speech.spoken, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  test('spoken text drops markdown and code', () {
    expect(
      AutoRead.spoken('# Title\n- one\n- two\n```\ncode\n```\nUse `ls` now'),
      'Title\none\ntwo\n \nUse ls now',
    );
  });

  test('long replies split at sentence ends under the limit', () {
    final text = List.filled(30, '这是一句话。').join();
    final pieces = AutoRead.pieces(text, max: 40);
    expect(pieces.every((p) => p.length <= 40), isTrue);
    expect(pieces.join().replaceAll(' ', ''), text);
    expect(AutoRead.pieces('  '), isEmpty);
    expect(AutoRead.pieces('x' * 50, max: 20).map((p) => p.length), [
      20,
      20,
      10,
    ]);
  });
}
