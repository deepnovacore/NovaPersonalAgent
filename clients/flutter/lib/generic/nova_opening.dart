import 'shared_ideas.dart';

/// What Nova says first in an empty main chat: a greeting, then one topic at a
/// time. The topics are written in the user's voice, so Nova offers one and
/// the user's tap sends it; [topics] holds the few it can be swapped for.
class NovaOpening {
  const NovaOpening({
    required this.intro,
    required this.topics,
    this.lead = '',
    this.index = 0,
    this.at,
  });

  factory NovaOpening.compose(
    List<SharedIdea> ideas, {
    required String language,
    required DateTime now,
  }) => NovaOpening(
    intro: _greeting(now, language == 'zh'),
    lead: language == 'zh'
        ? '我刚想到一个话题，要不要从这儿聊起？'
        : 'Something just came to mind. Shall we start here?',
    topics: ideas.take(3).toList(),
    at: now,
  );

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
      intro: intro,
      topics: topics,
      lead: lead is String ? lead : '',
      index: index is int && index >= 0 && index < topics.length ? index : 0,
      at: at is String ? DateTime.tryParse(at) : null,
    );
  }

  final String intro, lead;
  final List<SharedIdea> topics;
  final int index;
  final DateTime? at;

  SharedIdea get topic => topics[index];

  /// The same opening with its next topic.
  NovaOpening get next => NovaOpening(
    intro: intro,
    topics: topics,
    lead: lead,
    index: (index + 1) % topics.length,
    at: at,
  );

  String get text =>
      [intro, if (lead.isNotEmpty) lead, topic.text].join('\n\n');

  Map<String, dynamic> toJson() => {
    'opening': {
      'intro': intro,
      if (lead.isNotEmpty) 'lead': lead,
      'topics': [
        for (final topic in topics) {'id': topic.id, 'text': topic.text},
      ],
      'index': index,
      if (at case final at?) 'at': at.toUtc().toIso8601String(),
    },
  };

  static String _greeting(DateTime now, bool zh) => switch (now.hour) {
    >= 5 && < 11 => zh ? '早上好呀。' : 'Good morning.',
    >= 11 && < 14 => zh ? '中午好，记得好好吃饭。' : 'Hello. Don’t forget lunch.',
    >= 14 && < 18 => zh ? '下午好呀。' : 'Good afternoon.',
    >= 18 && < 23 => zh ? '晚上好呀。' : 'Good evening.',
    _ => zh ? '夜深了，还没睡呀。' : 'It’s late. Still up?',
  };
}
