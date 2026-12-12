import '../persona/persona.dart'
    show activeAssistantName, assistantNameIn, named;
import '../persona/user_name.dart' show activeUserName;
import 'shared_ideas.dart';

/// What an opening is for. [intro] is the first meeting: NearSide introduces
/// itself and asks what to call the user, which is answered, not swapped.
/// [topic] greets and offers one shared topic that can be swapped.
enum OpeningKind { intro, topic }

/// What NearSide says first in an empty main chat: a greeting, then one topic at a
/// time. The topics are written in the user's voice, so NearSide offers one and
/// the user's tap sends it; [topics] holds the few it can be swapped for.
class NovaOpening {
  const NovaOpening({
    required this.intro,
    required this.topics,
    this.kind = OpeningKind.topic,
    this.lead = '',
    this.index = 0,
    this.at,
  });

  factory NovaOpening.compose(
    List<SharedIdea> ideas, {
    required String language,
    required DateTime now,
    String? userName,
    String? assistantName,
  }) {
    final zh = language == 'zh';
    final user = (userName ?? activeUserName).trim();
    if (user.isEmpty) {
      return NovaOpening(
        kind: OpeningKind.intro,
        intro: _askName(
          assistantNameIn(assistantName ?? activeAssistantName, language),
          zh,
        ),
        topics: ideas.take(3).toList(),
        at: now,
      );
    }
    return NovaOpening(
      intro: _greeting(now, zh, user),
      lead: _lead(now, zh),
      topics: ideas.take(3).toList(),
      at: now,
    );
  }

  /// Null for anything that is not an opening with ideas, including the
  /// idea-less welcomes of earlier versions.
  static NovaOpening? from(Object? value) {
    if (value is! Map || value['opening'] is! Map) return null;
    final opening = value['opening'] as Map;
    final intro = opening['intro'], rows = opening['topics'];
    if (intro is! String || intro.isEmpty || rows is! List) return null;
    final topics = <SharedIdea>[
      for (final row in rows)
        if (row is Map && row['id'] is String && row['text'] is String)
          (id: row['id'] as String, text: row['text'] as String),
    ];
    if (topics.isEmpty) return null;
    final lead = opening['lead'], index = opening['index'], at = opening['at'];
    return NovaOpening(
      kind: opening['kind'] == 'intro' ? OpeningKind.intro : OpeningKind.topic,
      intro: intro,
      topics: topics,
      lead: lead is String ? lead : '',
      index: index is int && index >= 0 && index < topics.length ? index : 0,
      at: at is String ? DateTime.tryParse(at) : null,
    );
  }

  final OpeningKind kind;
  final String intro, lead;
  final List<SharedIdea> topics;
  final int index;
  final DateTime? at;

  SharedIdea get topic => topics[index];

  /// The same opening with its next topic.
  NovaOpening get next => NovaOpening(
    kind: kind,
    intro: intro,
    topics: topics,
    lead: lead,
    index: (index + 1) % topics.length,
    at: at,
  );

  /// The first meeting shows no topic: it only asks for a name.
  bool get offersTopic => kind == OpeningKind.topic;

  String get text => offersTopic
      ? [intro, if (lead.isNotEmpty) lead, topic.text].join('\n\n')
      : intro;

  Map<String, dynamic> toJson() => {
    'opening': {
      if (kind == OpeningKind.intro) 'kind': 'intro',
      'intro': intro,
      if (lead.isNotEmpty) 'lead': lead,
      'topics': [
        for (final topic in topics) {'id': topic.id, 'text': topic.text},
      ],
      'index': index,
      if (at case final at?) 'at': at.toUtc().toIso8601String(),
    },
  };

  /// Hands the topic over without pretending NearSide just thought of it: the
  /// topics come from a shared list and are worded as the user's own question.
  /// Picked by the hour, so one opening keeps its line when redrawn.
  static String _lead(DateTime now, bool zh) {
    const zhLeads = [
      '有人在聊这个，你好奇吗？',
      '随口一问：',
      '要不要一起琢磨琢磨这个？',
      '没想好聊什么的话，可以从这个开始：',
      '有个小问题想跟你聊聊：',
      '这个你想过吗？',
    ];
    const enLeads = [
      'People have been asking this. Curious?',
      'A small question for today:',
      'Want to puzzle over this together?',
      'If nothing comes to mind, we could start here:',
      'Here’s one to chew on:',
      'Ever wondered about this?',
    ];
    final leads = zh ? zhLeads : enLeads;
    final hours = now.difference(DateTime(2000)).inHours;
    return leads[hours % leads.length];
  }

  /// Before the user has said what to call them, NearSide introduces itself and
  /// asks; the answer is picked up by the chat (see `userNameFrom`).
  static String _askName(String assistant, bool zh) => zh
      ? named('嗨，我是 NearSide，以后就在这儿陪你。怎么称呼你？', assistant)
      : 'Hi, I’m $assistant. I’ll be here from now on. What should I call you?';

  /// Addressed to the user by name, so it reads as said to them.
  static String _greeting(DateTime now, bool zh, String user) =>
      switch (now.hour) {
        >= 5 && < 11 => zh ? '$user，早上好～' : 'Good morning, $user.',
        >= 11 && < 14 =>
          zh ? '$user，中午好，记得好好吃饭。' : 'Hi $user. Don’t forget lunch.',
        >= 14 && < 18 => zh ? '$user，下午好～' : 'Good afternoon, $user.',
        >= 18 && < 23 => zh ? '$user，晚上好～' : 'Good evening, $user.',
        _ => zh ? '$user，夜深了，还没睡呀。' : 'It’s late, $user. Still up?',
      };
}
