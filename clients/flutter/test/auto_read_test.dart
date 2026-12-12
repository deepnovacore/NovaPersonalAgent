import 'dart:async';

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
import 'package:nova_mobile/ui/nova_notice.dart';

class _Model extends ModelClient {
  _Model(this.reply);
  final String reply;

  /// While set, the reply is held back, so a turn stays in flight.
  Completer<void>? hold;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    await hold?.future;
    yield {'content': reply};
  }
}

class _Speech extends SpeechPlayer {
  _Speech({this.outcome = SpeechOutcome.completed})
    : super(audio: SpeechAudio(), owner: AudioOwner());
  final spoken = <String>[];
  SpeechOutcome outcome;

  /// When set, the next clip waits for it, so a test can act mid-reading.
  Completer<void>? gate;

  /// With [gate] set: the clip starts only after it, and only if still wanted.
  bool queued = false;
  @override
  Future<SpeechResult> speak(
    Object ownerTag,
    String text, {
    String? id,
    dynamic config,
    bool Function()? proceed,
  }) async {
    if (queued) {
      // Waits behind an earlier clip, as the real player does.
      queued = false;
      await gate!.future;
      gate = null;
      if (proceed?.call() == false) {
        return const SpeechResult(SpeechOutcome.stopped);
      }
    }
    spoken.add(text);
    final wait = gate;
    if (wait != null) {
      gate = null;
      await wait.future;
    }
    return SpeechResult(outcome, outcome == SpeechOutcome.failed ? 'x' : null);
  }
}

/// Settings whose model can be taken away, so a turn fails before it stores
/// anything.
class _Settings extends FixtureSettings {
  bool broken = false;
  @override
  Future<ModelConfiguration?> read() async => broken
      ? throw const AgentFailure('model_settings_required')
      : super.read();
}

class _Chat {
  _Chat(
    this.model,
    this.tester,
    this.host,
    this.speech,
    this.settings,
    this.conversation,
    this.otherId,
    this.active,
  );
  final _Model model;
  final WidgetTester tester;
  final AgentCoreHost host;
  final _Speech speech;
  final _Settings settings;
  final ValueNotifier<String> conversation;
  final String otherId;
  final ValueNotifier<bool> active;

  Future<void> send(String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
  }
}

Future<_Chat> _open(
  WidgetTester tester,
  String reply, {
  SpeechOutcome outcome = SpeechOutcome.completed,
  bool autoRead = true,
}) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  await store.ensureMain();
  final other = await store.create();
  final settings = _Settings();
  final model = _Model(reply);
  final host = AgentCoreHost(
    store: store,
    settings: settings,
    clientFactory: () => model,
  );
  addTearDown(host.dispose);
  final speech = _Speech(outcome: outcome);
  final conversation = ValueNotifier(ConversationStore.mainId);
  final active = ValueNotifier(true);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: Listenable.merge([conversation, active]),
          builder: (context, _) => LocalChatPanel(
            host: host,
            conversationId: conversation.value,
            active: active.value,
            language: 'en',
            speech: speech,
            autoRead: autoRead,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return _Chat(
    model,
    tester,
    host,
    speech,
    settings,
    conversation,
    other,
    active,
  );
}

Future<_Speech> _chat(WidgetTester tester, String reply) async {
  final chat = await _open(tester, reply);
  await chat.send('hello');
  return chat.speech;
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

  testWidgets('a task conversation is not read aloud (feedback 12-10)', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, 'Hi there.', autoRead: false);
    await chat.send('hello');
    expect(chat.speech.spoken, isEmpty);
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

  // Three sentences, each too long to share a piece with another.
  final threePieces = [
    for (final w in ['One', 'Two', 'Three']) '$w ${'word ' * 28}.',
  ].join(' ');

  testWidgets('a turn that fails before storing anything never re-reads the '
      'old reply', (tester) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, 'First reply.');
    await chat.send('hello');
    expect(chat.speech.spoken, ['First reply.']);

    chat.settings.broken = true;
    await chat.send('again');
    expect(chat.host.lastTurnCompleted, isFalse);
    expect(chat.speech.spoken, ['First reply.']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('switching conversation keeps reading', (tester) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, threePieces);
    final gate = Completer<void>();
    chat.speech.gate = gate;
    await chat.send('hello');
    expect(chat.speech.spoken, hasLength(1));

    chat.conversation.value = chat.otherId;
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();
    expect(chat.speech.spoken, hasLength(3));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('leaving the chat for another tab keeps reading', (tester) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, threePieces);
    final gate = Completer<void>();
    chat.speech.gate = gate;
    await chat.send('hello');
    expect(chat.speech.spoken, hasLength(1));

    chat.active.value = false;
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();
    expect(chat.speech.spoken, hasLength(3));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a reply is read from its menu, ringed, and stopped by its '
      'pill, with the switch off (board read-aloud-1212 A)', (tester) async {
    final chat = await _open(tester, threePieces);
    await chat.send('hello');
    expect(chat.speech.spoken, isEmpty);

    final gate = Completer<void>();
    chat.speech.gate = gate;
    await tester.longPress(find.textContaining('One word').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('message.read')));
    await tester.pump();
    expect(chat.speech.spoken, hasLength(1));
    expect(find.byKey(const ValueKey('message.reading.stop')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('message.reading.stop')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('message.reading.stop')), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    // The rest stays unread.
    expect(chat.speech.spoken, hasLength(1));
    expect(AutoRead.enabled.value, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an automatic reading switched off drops its ring and pill', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, threePieces);
    final gate = Completer<void>();
    chat.speech.gate = gate;
    await chat.send('hello');
    await tester.pump();
    expect(find.byKey(const ValueKey('message.reading.stop')), findsOneWidget);
    await tester.runAsync(() => AutoRead.set(false));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('message.reading.stop')), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(chat.speech.spoken, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('only the reply held is read, not the whole turn (12-12)', (
    tester,
  ) async {
    final chat = await _open(tester, 'unused');
    final store = chat.host.store, id = chat.conversation.value;
    await tester.runAsync(() async {
      await store.append(id, {'role': 'user', 'content': 'q'});
      await store.append(id, {'role': 'assistant', 'content': 'First part.'});
      await store.append(id, {'role': 'assistant', 'content': 'Second part.'});
    });
    await tester.pumpAndSettle();
    await tester.longPress(find.textContaining('Second part').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('message.read')));
    await tester.pumpAndSettle();
    expect(chat.speech.spoken, ['Second part.']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a reply read to the end drops its pill', (tester) async {
    final chat = await _open(tester, 'Hi there.');
    await chat.send('hello');
    await tester.longPress(find.textContaining('Hi there').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('message.read')));
    await tester.pumpAndSettle();
    expect(chat.speech.spoken, ['Hi there.']);
    expect(find.byKey(const ValueKey('message.reading.stop')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a turn running in another conversation does not read here', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, 'Reply.');
    await chat.send('hello');
    expect(chat.speech.spoken, ['Reply.']);
    chat.conversation.value = chat.otherId;
    await tester.pumpAndSettle();
    // Back on the first one: nothing new is read for being there.
    chat.conversation.value = ConversationStore.mainId;
    await tester.pumpAndSettle();
    expect(chat.speech.spoken, ['Reply.']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a regenerated reply is read although the count is the same', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, 'First reply.');
    await chat.send('hello');
    expect(chat.speech.spoken, ['First reply.']);

    final id = ConversationStore.mainId;
    final last =
        (chat.host.store.conversation(id)['messages'] as List).last as Map;
    // Stored times are to the millisecond; the new reply must differ.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    final rerun = chat.host.regenerate(id, last['time'] as String);
    await tester.pumpAndSettle();
    await rerun;
    expect(chat.speech.spoken, ['First reply.', 'First reply.']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a clip still queued behind another never starts once the '
      'switch is off', (tester) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, 'A reply.');
    final gate = Completer<void>();
    chat.speech
      ..gate = gate
      ..queued = true;
    await chat.send('hello');
    expect(chat.speech.spoken, isEmpty);

    await tester.runAsync(() => AutoRead.set(false));
    gate.complete();
    await tester.pumpAndSettle();
    expect(chat.speech.spoken, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('leaving a conversation while its reply is still being written '
      'reads nothing', (tester) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, 'A reply.');
    chat.model.hold = Completer<void>();
    unawaited(chat.host.send(ConversationStore.mainId, 'hello'));
    await tester.pump();
    expect(chat.host.busy, isTrue);

    chat.conversation.value = chat.otherId;
    await tester.pump();
    chat.model.hold!.complete();
    await tester.pumpAndSettle();
    expect(chat.host.busy, isFalse);
    expect(chat.speech.spoken, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('turning the switch off stops the reading at once', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, threePieces);
    final gate = Completer<void>();
    chat.speech.gate = gate;
    await chat.send('hello');
    expect(chat.speech.spoken, hasLength(1));

    await tester.runAsync(() => AutoRead.set(false));
    gate.complete();
    await tester.pumpAndSettle();
    expect(chat.speech.spoken, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a failed reading says so once and logs', (tester) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final logs = <String>[];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    try {
      final chat = await _open(
        tester,
        'A reply.',
        outcome: SpeechOutcome.unavailable,
      );
      await chat.send('one');
      expect(find.byKey(NovaFloatingNotice.key), findsOneWidget);
      expect(logs.where((l) => l.startsWith('[NovaSpeech]')), hasLength(1));

      NovaFloatingNotice.dismiss();
      await tester.pumpAndSettle();
      await chat.send('two');
      // Logged again, but the chat is not told twice.
      expect(logs.where((l) => l.startsWith('[NovaSpeech]')), hasLength(2));
      expect(find.byKey(NovaFloatingNotice.key), findsNothing);
    } finally {
      debugPrint = original;
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a stopped or busy reading is not reported as a failure', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: true});
    final chat = await _open(tester, 'A reply.', outcome: SpeechOutcome.inUse);
    await chat.send('one');
    expect(find.byKey(NovaFloatingNotice.key), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'a mute left by the old speaker key switches reading off once',
    () async {
      SharedPreferences.setMockInitialValues({
        AutoRead.prefsKey: true,
        'nova.chat.autoRead.muted.v1': true,
      });
      await AutoRead.load();
      expect(AutoRead.enabled.value, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(AutoRead.prefsKey), isFalse);
      expect(prefs.containsKey('nova.chat.autoRead.muted.v1'), isFalse);
    },
  );

  test('a switch made before the saved one is read wins', () async {
    SharedPreferences.setMockInitialValues({AutoRead.prefsKey: false});
    final loading = AutoRead.load();
    await AutoRead.set(true);
    await loading;
    expect(AutoRead.enabled.value, isTrue);
    expect(
      (await SharedPreferences.getInstance()).getBool(AutoRead.prefsKey),
      isTrue,
    );
  });

  test(
    'English full stops end a piece, but not inside numbers or addresses',
    () {
      const text = 'It costs 3.14 dollars. Visit a.b.com today. Done.';
      expect(AutoRead.pieces(text, max: 25), [
        'It costs 3.14 dollars.',
        'Visit a.b.com today.',
        'Done.',
      ]);
      // Several sentences share a piece while they fit.
      expect(AutoRead.pieces('Hi. Yes. Wait... ok'), ['Hi. Yes. Wait... ok']);
      expect(AutoRead.pieces('v1.2.3 is out'), ['v1.2.3 is out']);
    },
  );

  test('a long sentence is cut between characters, never inside an emoji', () {
    final family = '👨‍👩‍👧';
    final text = List.filled(50, '😀').join();
    final pieces = AutoRead.pieces(text, max: 20);
    expect(pieces.map((p) => p.characters.length), [20, 20, 10]);
    expect(pieces.join(), text);
    final joined = List.filled(7, family).join();
    final cut = AutoRead.pieces(joined, max: 3);
    expect(cut, [family * 3, family * 3, family]);
    for (final piece in cut) {
      expect(piece.runes.every((r) => r < 0xD800 || r > 0xDFFF), isTrue);
    }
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
