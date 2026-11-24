import 'dart:convert';

import 'package:crypto/crypto.dart';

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
  for (final key in ['historical', 'sources_available']) {
    if (card.containsKey(key) && card[key] is! bool) _fail(key);
  }
  return {
    for (final key in ['historical', 'sources_available'])
      if (card.containsKey(key)) key: card[key],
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

  Map<String, dynamic> interest(Object? raw, String path) => {
    ...entry(raw, path),
    'label': _text((raw as Map)['label'], '$path.label', max: 24),
    'detail': _text(raw['detail'], '$path.detail', max: 120, empty: true),
  };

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
    // New hosts send structured `interest_items` beside the legacy `string[]`
    // `interests`; prefer the items and convert legacy strings otherwise.
    'interests': profile.containsKey('interest_items')
        ? [
            for (final raw in _list(
              profile['interest_items'],
              'interest_items',
              max: 8,
            ))
              interest(raw, 'interest_items'),
          ]
        : _legacyInterests(
            profile.containsKey('interests')
                ? _list(profile['interests'], 'interests', max: 8)
                : const [],
            interest,
          ),
    'keywords': [
      for (final raw in _list(profile['keywords'], 'keywords', max: 6))
        {
          ...entry(raw, 'keywords'),
          'text': _text((raw as Map)['text'], 'keywords.text', min: 2, max: 24),
        },
    ],
  };
}

final _legacySeparator = RegExp(r'[：:]');
final _legacyClauseEnd = RegExp('[，,；;。]');

/// A legacy one-line interest as label and detail, the same way as the
/// runtime's `legacyInterestParts`: "label：detail" when the label fits;
/// otherwise a short line is the label alone, and a long one keeps its first
/// clause as the label and the whole line as the detail.
({String label, String detail}) legacyInterestParts(String text) {
  String cut(String value, int max) =>
      (value.length > max ? value.substring(0, max) : value).trim();
  final colon = text.indexOf(_legacySeparator);
  if (colon > 0) {
    final label = text.substring(0, colon).trim();
    if (label.isNotEmpty && label.length <= 24) {
      return (label: label, detail: cut(text.substring(colon + 1).trim(), 120));
    }
  }
  if (text.length <= 24) return (label: text, detail: '');
  final clause = text.split(_legacyClauseEnd).first.trim();
  return (
    label: clause.isNotEmpty && clause.length <= 24 ? clause : cut(text, 24),
    detail: cut(text, 120),
  );
}

/// Older hosts sent interests as strings ("label：detail"); structured maps
/// from earlier builds of this field still parse strictly.
List<Map<String, dynamic>> _legacyInterests(
  List raw,
  Map<String, dynamic> Function(Object?, String) structured,
) {
  final strings = <({String label, String detail})>[];
  final result = <Map<String, dynamic>?>[];
  for (final item in raw) {
    if (item is Map) {
      result.add(structured(item, 'interests'));
      continue;
    }
    if (item is! String) _fail('interests');
    final text = item.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) continue;
    strings.add(legacyInterestParts(text));
    result.add(null);
  }
  final ids = profileEntryIds('i', [for (final s in strings) s.label]);
  var next = 0;
  return [
    for (final item in result)
      item ??
          (() {
            final value = strings[next];
            return {
              'id': ids[next++],
              'label': value.label,
              'detail': value.detail,
            };
          })(),
  ];
}

/// Display lines for a host profile snapshot's interests: structured
/// `interest_items` first, else the legacy `interests` strings (or maps).
/// Malformed values are skipped, never thrown.
List<String> profileInterestTexts(Map snapshot) {
  String line(Object? item) {
    if (item is String) return item.trim();
    if (item is Map && item['label'] is String) {
      final label = (item['label'] as String).trim();
      final detail = item['detail'] is String
          ? (item['detail'] as String).trim()
          : '';
      return label.isEmpty || detail.isEmpty ? label : '$label：$detail';
    }
    return '';
  }

  final items = snapshot['interest_items'];
  final source = items is List && items.isNotEmpty
      ? items
      : snapshot['interests'] is List
      ? snapshot['interests'] as List
      : const [];
  return [
    for (final item in source)
      if (line(item).isNotEmpty) line(item),
  ];
}

/// The shared entry-id key (runtime display-contract `profileEntryKey`):
/// full-width ASCII and the ideographic space folded to ASCII, whitespace
/// runs collapsed, trimmed and lower-cased. Both ends use exactly this fold,
/// not NFKC (no Unicode normalizer ships with the app); vectors live in
/// tests/fixtures/personal-agent/v1/contract/profile-entry-ids.json.
String profileEntryKey(String text) => String.fromCharCodes(
  text.runes.map(
    (c) => c >= 0xff01 && c <= 0xff5e
        ? c - 0xfee0
        : c == 0x3000
        ? 0x20
        : c,
  ),
).replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

/// Runtime display-contract `profileEntryIds`: `prefix_` plus the first 12
/// hex digits of sha256 over the normalized key; repeats get `-2`, `-3`.
List<String> profileEntryIds(String prefix, List<String> keys) {
  final seen = <String, int>{};
  return [
    for (final key in keys)
      (() {
        final base =
            '${prefix}_${sha256.convert(utf8.encode(profileEntryKey(key))).toString().substring(0, 12)}';
        final count = (seen[base] ?? 0) + 1;
        seen[base] = count;
        return count == 1 ? base : '$base-$count';
      })(),
  ];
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
  r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(?:Z|[+-](\d{2}):(\d{2}))$',
);

/// An ISO instant with an offset whose fields name a real moment.
/// DateTime.tryParse would roll 2026-02-30 over to 2 March; reject it.
String _instant(Object? value, String path) {
  final match = value is String ? _isoInstant.firstMatch(value) : null;
  if (match == null) _fail(path);
  int field(int index) => int.parse(match[index] ?? '0');
  final year = field(1), month = field(2), day = field(3);
  final calendar = DateTime.utc(year, month, day);
  if (calendar.year != year ||
      calendar.month != month ||
      calendar.day != day ||
      field(4) > 23 ||
      field(5) > 59 ||
      field(6) > 59 ||
      field(7) > 23 ||
      field(8) > 59 ||
      DateTime.tryParse(value as String) == null) {
    _fail(path);
  }
  return value;
}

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
  // A real calendar day: DateTime.tryParse would roll 2026-02-30 over.
  bool date(Object? day) {
    if (day is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day)) {
      return false;
    }
    final parsed = DateTime.tryParse('${day}T00:00:00Z');
    return parsed != null && parsed.toIso8601String().substring(0, 10) == day;
  }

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
