import 'timeline_brief.dart' show timelineCardKinds, timelineFactTones;

/// Reader for the shared display contract
/// (runtime/src/personal-agent/display-contract.ts, exported as JSON Schema
/// under tests/fixtures/personal-agent/v1/contract/). Values that break the
/// contract throw [FormatException]; unknown keys are ignored so a newer
/// producer does not break an older client.
Map<String, dynamic> parseTimelineCardContract(Object? value) {
  final card = _map(value, 'card');
  final facts = _list(card['facts'], 'facts', min: 1, max: 3);
  final steps = _list(card['next_steps'], 'next_steps', max: 3);
  if (!timelineCardKinds.contains(card['kind'])) _fail('kind');
  return {
    'kind': card['kind'],
    'category': _text(card['category'], 'category', max: 40, empty: true),
    'status_label': _text(
      card['status_label'],
      'status_label',
      max: 18,
      empty: true,
    ),
    'title': _text(card['title'], 'title', max: 96),
    'facts': [
      for (final raw in facts)
        (() {
          final fact = _map(raw, 'fact');
          if (fact.containsKey('tone') &&
              !timelineFactTones.contains(fact['tone'])) {
            _fail('fact.tone');
          }
          return {
            'text': _text(fact['text'], 'fact.text', max: 160),
            if (fact.containsKey('label'))
              'label': _text(fact['label'], 'fact.label', max: 32, empty: true),
            if (fact.containsKey('tone')) 'tone': fact['tone'],
            if (fact.containsKey('quote'))
              'quote': _text(
                fact['quote'],
                'fact.quote',
                max: 600,
                trim: false,
              ),
          };
        })(),
    ],
    'why_now': _text(card['why_now'], 'why_now', max: 160),
    'next_steps': [
      for (final raw in steps)
        (() {
          final step = _map(raw, 'next_step');
          return {
            'title': _text(step['title'], 'next_step.title', max: 40),
            if (step.containsKey('detail'))
              'detail': _text(step['detail'], 'next_step.detail', max: 100),
          };
        })(),
    ],
    'uncertainty': _text(
      card['uncertainty'],
      'uncertainty',
      max: 160,
      empty: true,
      trim: false,
    ),
    if (card.containsKey('people'))
      'people': [
        for (final raw in _list(card['people'], 'people', max: 8))
          {'name': _text(_map(raw, 'person')['name'], 'person.name', max: 60)},
      ],
    if (card.containsKey('actions'))
      'actions': [
        for (final raw in _list(card['actions'], 'actions', max: 2))
          (() {
            final action = _map(raw, 'action');
            if (!const {'discuss', 'draft'}.contains(action['kind'])) {
              _fail('action.kind');
            }
            return {
              'label': _text(action['label'], 'action.label', max: 40),
              'kind': action['kind'],
            };
          })(),
      ],
    if (card.containsKey('question'))
      'question': (() {
        final question = _map(card['question'], 'question');
        return {
          'text': _text(question['text'], 'question.text', max: 80),
          'options': [
            for (final raw in _list(
              question['options'],
              'question.options',
              min: 2,
              max: 3,
            ))
              {
                'label': _text(
                  _map(raw, 'question.option')['label'],
                  'question.option.label',
                  max: 16,
                ),
              },
          ],
        };
      })(),
    if (card.containsKey('closing'))
      'closing': _text(card['closing'], 'closing', max: 60),
    'time': _time(card['time']),
    'observed_at': _instant(card['observed_at'], 'observed_at'),
  };
}

/// The whole timeline: an optional opening line and its cards.
Map<String, dynamic> parseTimelineFeedContract(Object? value) {
  final feed = _map(value, 'timeline');
  return {
    if (feed.containsKey('opening'))
      'opening': _text(feed['opening'], 'opening', max: 80),
    'cards': [
      for (final card in _list(feed['cards'], 'cards'))
        parseTimelineCardContract(card),
    ],
  };
}

Map<String, dynamic> parseProfileContract(Object? value) {
  final profile = _map(value, 'profile');
  Map<String, dynamic> entry(Object? raw, String path) {
    final item = _map(raw, path);
    return {
      'id': _text(item['id'], '$path.id', max: 128),
      if (item.containsKey('added_at'))
        'added_at': _instant(item['added_at'], '$path.added_at'),
    };
  }

  return {
    'about': _text(
      profile['about'],
      'about',
      max: 5000,
      empty: true,
      trim: false,
    ),
    'work': [
      for (final raw in _list(profile['work'], 'work', max: 6))
        {
          ...entry(raw, 'work'),
          'title': _text((raw as Map)['title'], 'work.title', max: 80),
          'text': _text(raw['text'], 'work.text', max: 500),
        },
    ],
    'interests': [
      for (final raw in _list(profile['interests'], 'interests', max: 8))
        {
          ...entry(raw, 'interests'),
          'label': _text((raw as Map)['label'], 'interests.label', max: 24),
          'detail': _text(
            raw['detail'],
            'interests.detail',
            max: 120,
            empty: true,
          ),
        },
    ],
    'keywords': [
      for (final raw in _list(profile['keywords'], 'keywords', max: 6))
        {
          ...entry(raw, 'keywords'),
          'text': _text((raw as Map)['text'], 'keywords.text', min: 2, max: 24),
        },
    ],
  };
}

Never _fail(String path) =>
    throw FormatException('display_contract_invalid', path);

Map<String, dynamic> _map(Object? value, String path) =>
    value is Map ? Map<String, dynamic>.from(value) : _fail(path);

List _list(Object? value, String path, {int min = 0, int? max}) =>
    value is List && value.length >= min && (max == null || value.length <= max)
    ? value
    : _fail(path);

String _text(
  Object? value,
  String path, {
  required int max,
  int min = 1,
  bool empty = false,
  bool trim = true,
}) {
  if (value is! String) _fail(path);
  final text = trim ? value.trim() : value;
  if (text.length > max || (!empty && text.length < min)) _fail(path);
  return text;
}

final _isoInstant = RegExp(
  r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:\d{2})$',
);

String _instant(Object? value, String path) =>
    value is String &&
        _isoInstant.hasMatch(value) &&
        DateTime.tryParse(value) != null
    ? value
    : _fail(path);

const _timeDates = [
  'anchor_date',
  'occurred_on',
  'started_on',
  'due_on',
  'scheduled_on',
  'last_reported_on',
  'evidence_from',
  'evidence_to',
];

Map<String, dynamic> _time(Object? value) {
  final time = _map(value, 'time');
  bool date(Object? day) =>
      day is String &&
      RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day) &&
      DateTime.tryParse(day) != null;
  if (!const {
        'event',
        'ongoing',
        'deadline',
        'scheduled',
        'synthesis',
        'background',
        'unknown',
      }.contains(time['kind']) ||
      !const {
        'occurred',
        'deadline',
        'scheduled',
        'reported',
        'unknown',
      }.contains(time['anchor_basis']) ||
      !date(time['as_of']) ||
      _timeDates.any(
        (key) =>
            !time.containsKey(key) || time[key] != null && !date(time[key]),
      )) {
    _fail('time');
  }
  return {
    'kind': time['kind'],
    'anchor_basis': time['anchor_basis'],
    for (final key in _timeDates) key: time[key],
    'as_of': time['as_of'],
  };
}
