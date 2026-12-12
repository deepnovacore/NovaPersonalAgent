import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/generic/nova_opening.dart';
import 'package:nova_mobile/generic/shared_ideas.dart';
import 'package:nova_mobile/persona/user_name.dart'
    show activeUserName, askedForUserName;
import 'package:nova_mobile/ui/shared_idea_suggestions.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

const _catalog =
    '{"version":1,"language":"en","topics":[{"id":"one","text":"First idea"},{"id":"two","text":"Second idea"}]}';

class _Model extends ModelClient {
  final prompts = <List<Map<String, dynamic>>>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    prompts.add(messages);
    yield {'content': 'Sure.'};
  }
}

Future<({AgentCoreHost host, SharedIdeas ideas, _Model model})> _pump(
  WidgetTester tester, {
  Future<String> Function(String)? read,
  AgentCoreHost? reuse,
}) async {
  final model = _Model();
  AgentCoreHost host;
  if (reuse != null) {
    host = reuse;
  } else {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    await store.ensureMain();
    host = AgentCoreHost(
      store: store,
      settings: FixtureSettings(),
      clientFactory: () => model,
    );
    addTearDown(host.dispose);
  }
  final ideas = SharedIdeas(read: read ?? (_) async => _catalog);
  addTearDown(ideas.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SharedIdeasScope(
          key: UniqueKey(),
          notifier: ideas,
          child: LocalChatPanel(
            host: host,
            conversationId: ConversationStore.mainId,
            language: 'en',
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (host: host, ideas: ideas, model: model);
}

List<dynamic> _messages(AgentCoreHost host) =>
    host.store.conversation(ConversationStore.mainId)['messages'] as List;

void main() {
  // Topics follow the first meeting; most tests start after it.
  setUp(() => activeUserName = 'Sam');
  tearDown(() => activeUserName = '');

  testWidgets('NearSide opens an empty chat once and a tapped idea is sent', (
    tester,
  ) async {
    final f = await _pump(tester);
    expect(_messages(f.host), hasLength(1));
    expect(_messages(f.host).single['nova_welcome'], true);
    // A message, not a control: nothing to rate, copy or press beside it.
    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byTooltip('Like'), findsNothing);
    final again = await _pump(tester, reuse: f.host);
    expect(_messages(again.host), hasLength(1));

    NovaOpening opening() => NovaOpening.from(_messages(f.host).first)!;
    final first = opening().topic, second = opening().next.topic;
    Finder topic(String id) => find.byKey(ValueKey('nova-opening:$id'));
    // One topic at a time; the other waits its turn and the choice is kept.
    expect(topic(first.id), findsOneWidget);
    expect(topic(second.id), findsNothing);
    await tester.tap(find.byKey(const ValueKey('nova-opening-next')));
    await tester.pumpAndSettle();
    expect(topic(first.id), findsNothing);
    expect(topic(second.id), findsOneWidget);
    expect(opening().topic, second);
    expect(_messages(f.host).single['content'], contains(second.text));
    expect(_messages(f.host).single['content'], isNot(contains(first.text)));

    await tester.tap(find.byKey(const ValueKey('nova-opening-send')));
    await tester.pumpAndSettle();
    expect(_messages(f.host)[1]['role'], 'user');
    expect(_messages(f.host)[1]['content'], second.text);
    // Answered: plain history, and the topic can no longer change.
    expect(find.byKey(const ValueKey('nova-opening-send')), findsNothing);
    expect(find.byKey(const ValueKey('nova-opening-next')), findsNothing);
    expect(topic(second.id), findsOneWidget);
    expect(await f.host.store.setOpeningIndex(0), isFalse);

    // The model is told what was brought up, but not as its own turn.
    final prompt = f.model.prompts.single;
    final data = prompt
        .where((row) => row['role'] == 'system')
        .map((row) => row['content'] as String)
        .singleWhere((text) => text.contains(second.text));
    expect(data, isNot(contains(first.text)));
    expect(prompt.where((row) => row['role'] == 'assistant'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a reply to the first meeting is not told about a topic', (
    tester,
  ) async {
    activeUserName = '';
    final f = await _pump(tester);
    expect(NovaOpening.from(_messages(f.host).first)!.offersTopic, isFalse);
    await f.host.send(ConversationStore.mainId, 'Sam');
    await tester.pumpAndSettle();
    final system = f.model.prompts.single
        .where((row) => row['role'] == 'system')
        .map((row) => row['content'] as String)
        .singleWhere((text) => text.contains('Before the user wrote'));
    expect(system, contains('asking what to call the user'));
    expect(system, isNot(contains('First idea')));
    expect(system, isNot(contains('Second idea')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the first meeting asks a name with nothing to tap', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NovaOpeningMessage(
            opening: NovaOpening.compose(
              const [(id: 'a', text: 'A topic'), (id: 'b', text: 'B topic')],
              language: 'zh',
              now: DateTime(2026, 11, 30, 9),
              userName: '',
              assistantName: '芽芽',
            ),
            language: 'zh',
            onSend: (_) {},
            onNext: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('怎么称呼你'), findsOneWidget);
    expect(find.text('A topic'), findsNothing);
    expect(find.byKey(const ValueKey('nova-opening-send')), findsNothing);
    expect(find.byKey(const ValueKey('nova-opening-next')), findsNothing);
  });

  testWidgets('nothing can be tapped before it is seen', (tester) async {
    final sent = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NovaOpeningMessage(
            opening: NovaOpening.compose(
              const [(id: 'a', text: 'A topic')],
              language: 'en',
              now: DateTime.now(),
            ),
            language: 'en',
            onSend: sent.add,
          ),
        ),
      ),
    );
    final button = find.byKey(const ValueKey('nova-opening-send'));
    await tester.tap(button, warnIfMissed: false);
    expect(sent, isEmpty);
    await tester.pumpAndSettle();
    await tester.tap(button);
    expect(sent, ['A topic']);
  });

  testWidgets('a failed catalogue writes nothing and a cleared chat reopens', (
    tester,
  ) async {
    var offline = true;
    Future<String> read(String _) async =>
        offline ? throw StateError('offline') : _catalog;
    final f = await _pump(tester, read: read);
    expect(_messages(f.host), isEmpty);
    expect(find.text('Start here.'), findsOneWidget);
    offline = false;
    await _pump(tester, read: read, reuse: f.host);
    expect(_messages(f.host), hasLength(1));
    await f.host.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'Hi',
    });
    await tester.pumpAndSettle();
    expect(_messages(f.host), hasLength(2));
    await f.host.store.clearConversation(ConversationStore.mainId);
    await tester.pumpAndSettle();
    expect(_messages(f.host).single['nova_welcome'], true);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'the lead varies by hour, stays put within it, never claims a thought',
    () {
      String lead(int hour, [int minute = 0, String language = 'zh']) =>
          NovaOpening.compose(
            [(id: 'one', text: 'First idea')],
            language: language,
            now: DateTime(2026, 11, 27, hour, minute),
          ).lead;
      expect(lead(15), lead(15, 59));
      expect({for (var h = 0; h < 24; h++) lead(h)}.length, greaterThan(3));
      for (var h = 0; h < 24; h++) {
        expect(lead(h), isNot(contains('想到')));
        expect(lead(h, 0, 'en'), isNot(contains('came to mind')));
        expect(lead(h, 0, 'en'), isNotEmpty);
      }
    },
  );

  test('before the name is known, the opening asks for it', () {
    NovaOpening open(
      String language, {
      String user = '',
      String nova = 'NearSide',
    }) => NovaOpening.compose(
      [(id: 'one', text: 'First idea')],
      language: language,
      now: DateTime(2026, 11, 25, 20),
      userName: user,
      assistantName: nova,
    );
    expect(open('zh').intro, '嗨，我是 NearSide，以后就在这儿陪你。怎么称呼你？');
    expect(
      open('en').intro,
      'Hi, I’m NearSide. I’ll be here from now on. What should I call you?',
    );
    expect(open('zh', nova: '芽芽').intro, '嗨，我是芽芽，以后就在这儿陪你。怎么称呼你？');
    expect(open('zh', user: '小雨').intro, '小雨，晚上好～');
    // Asking a name is answered, not swapped: no topic rides along.
    expect(open('zh').kind, OpeningKind.intro);
    expect(open('zh').offersTopic, isFalse);
    expect(open('zh').text, isNot(contains('First idea')));
    expect(NovaOpening.from(open('zh').toJson())!.kind, OpeningKind.intro);
    expect(open('zh', user: '小雨').kind, OpeningKind.topic);
    // The chat then reads 我是小雨 as the answer.
    expect(askedForUserName(open('zh').text), isTrue);
    expect(askedForUserName(open('en').text), isTrue);
    expect(askedForUserName(open('zh', user: '小雨').text), isFalse);
  });

  test('the opening never joins a chat that already has messages', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final opening = NovaOpening.compose(
      [(id: 'one', text: 'First idea')],
      language: 'zh',
      now: DateTime(2026, 11, 25, 20),
      userName: '小雨',
    );
    expect(opening.text, startsWith('小雨，晚上好'));
    expect(await store.writeOpening(opening), isFalse);
    await store.ensureMain();
    final both = await Future.wait([
      store.writeOpening(opening),
      store.writeOpening(opening),
    ]);
    expect(both, [true, false]);
    expect(
      store.conversation(ConversationStore.mainId)['messages'],
      hasLength(1),
    );
    // Openings written before there was a lead or an index still read.
    final old = NovaOpening.from({
      'opening': {
        'intro': 'Hi',
        'topics': [
          {'id': 'one', 'text': 'First idea'},
        ],
        'index': 9,
      },
    })!;
    expect((old.lead, old.index, old.topic.text), ('', 0, 'First idea'));
    expect(old.next.index, 0);
    expect(await store.setOpeningIndex(3), isFalse);
    // A damaged opening cannot be turned, and does not break the store.
    final disk = MemoryPersistence(), writer = ConversationStore(disk);
    await writer.open();
    await writer.ensureMain();
    await writer.writeOpening(opening);
    final raw = jsonDecode(disk.value!) as Map;
    final main = (raw['conversations'] as List).single as Map;
    ((main['messages'] as List).single['opening'] as Map).remove('intro');
    disk.value = jsonEncode(raw);
    final damaged = ConversationStore(disk);
    await damaged.open();
    expect(await damaged.setOpeningIndex(0), isFalse);
    // Earlier welcomes carried no ideas.
    expect(NovaOpening.from({'nova_welcome': true}), isNull);
  });
}
