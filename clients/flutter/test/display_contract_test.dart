import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/display_contract.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/timeline_brief.dart';

// The same fixtures the runtime contract test reads.
final _root = Directory('../../tests/fixtures/personal-agent/v1/contract');

Object? _read(File file) => jsonDecode(file.readAsStringSync());

List<File> _fixtures(String dir) =>
    Directory('${_root.path}/$dir')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

Map<String, dynamic> Function(Object?) _parserFor(File file) {
  final name = file.uri.pathSegments.last;
  if (name.startsWith('card-')) return parseTimelineCardContract;
  if (name.startsWith('feed-')) return parseTimelineFeedContract;
  if (name.startsWith('profile-')) return parseProfileContract;
  throw StateError('unclassified fixture $name');
}

void main() {
  test('valid display-contract fixtures are accepted', () {
    final valid = _fixtures('valid');
    expect(valid.length, greaterThanOrEqualTo(11));
    for (final file in valid) {
      expect(
        () => _parserFor(file)(_read(file)),
        returnsNormally,
        reason: file.path,
      );
    }
  });

  test('invalid display-contract fixtures are rejected', () {
    final invalid = _fixtures('invalid');
    expect(invalid.length, greaterThanOrEqualTo(7));
    for (final file in invalid) {
      expect(
        () => _parserFor(file)(_read(file)),
        throwsFormatException,
        reason: file.path,
      );
    }
  });

  test('optional companion fields survive parsing and stay optional', () {
    final full = parseTimelineCardContract(
      _read(File('${_root.path}/valid/card-pc-full.json')),
    );
    expect(full['question']['options'], hasLength(3));
    expect(full['closing'], isNotEmpty);
    expect(full['people'], [
      {'name': 'Alex'},
      {'name': 'Sam'},
    ]);
    final minimal = parseTimelineCardContract(
      _read(File('${_root.path}/valid/card-mobile-minimal.json')),
    );
    for (final key in ['question', 'closing', 'people', 'actions']) {
      expect(minimal.containsKey(key), isFalse, reason: key);
    }
    final feed = parseTimelineFeedContract(
      _read(File('${_root.path}/valid/feed-with-opening.json')),
    );
    expect(feed['opening'], isNotEmpty);
    final profile = parseProfileContract(
      _read(File('${_root.path}/valid/profile-full.json')),
    );
    expect((profile['keywords'] as List).first['added_at'], isNotNull);
  });

  group('local timeline briefs read the contract fields', () {
    final originals = <String, dynamic>{
      'e1': {'text': 'Alex shared the sample draft for review.'},
    };
    Map<String, dynamic> legacy() => {
      'title': 'Sample draft shared',
      'status_label': '',
      'facts': [
        {
          'text': 'The draft is out for review.',
          'ref': 'e1',
          'quote': 'shared the sample draft',
        },
      ],
      'why_now': 'Review started today.',
      'next_steps': [],
      'uncertainty': '',
    };

    test('a legacy brief reads as insight with an empty category', () {
      final brief = normalizeTimelineBrief(legacy(), ['e1'], originals);
      expect(brief['kind'], 'insight');
      expect(brief['category'], '');
      expect(brief.containsKey('people'), isFalse);
    });

    test('contract fields are kept and the fact quote may be omitted', () {
      final brief = normalizeTimelineBrief(
        {
          ...legacy(),
          'kind': 'attention',
          'category': 'Sample',
          'people': [
            {'name': 'Alex', 'quote': 'Alex shared', 'ref': 'e1'},
          ],
          'actions': [
            {'label': 'Talk it through', 'kind': 'discuss'},
          ],
          'facts': [
            {
              'text': 'The draft is out for review.',
              'ref': 'e1',
              'label': 'Shared',
              'tone': 'warning',
            },
          ],
          'question': {
            'text': 'Who reviews it?',
            'options': [
              {'label': 'Me'},
              {'label': 'Alex'},
            ],
          },
          'closing': 'Review finished.',
        },
        ['e1'],
        originals,
      );
      expect(
        brief.containsKey('closing'),
        isFalse,
        reason: 'no quote says the matter ended',
      );
      expect(brief['kind'], 'attention');
      expect(brief['people'], [
        {'name': 'Alex'},
      ]);
      expect(brief['facts'][0], {
        'text': 'The draft is out for review.',
        'label': 'Shared',
        'tone': 'warning',
        'ref': 'e1',
      });
      expect(brief['question']['options'], hasLength(2));
    });

    test('out-of-contract values are rejected', () {
      for (final mutate in <void Function(Map<String, dynamic>)>[
        (b) => b['kind'] = 'reminder',
        (b) => b['facts'][0]['tone'] = 'urgent',
        (b) => b['question'] = {
          'text': 'One option',
          'options': [
            {'label': 'Only'},
          ],
        },
        (b) => b['closing'] = 'x' * 61,
        (b) => b['actions'] = [
          {'label': 'Run', 'kind': 'execute'},
        ],
      ]) {
        final value = legacy();
        mutate(value);
        expect(
          () => normalizeTimelineBrief(value, ['e1'], originals),
          throwsA(isA<ProfileValidationFailure>()),
        );
      }
    });
  });

  group('local profile entries accept keywords and structured interests', () {
    final originals = {
      'e1': {
        'text': 'I keep weekly plans and sample reports.',
        'relation': 'self',
      },
    };
    Map<String, dynamic> entry(String key, Object? items) => {
      'key': key,
      'text': 'Weekly plans and sample reports.',
      'evidence_ids': ['e1'],
      'items': items,
    };

    test('valid structured items pass', () {
      expect(
        () => validateProfileEntries([
          entry('interests', [
            {'label': 'Planning', 'detail': 'Keeps weekly plans'},
            {
              'id': 'i_1',
              'label': 'Reports',
              'added_at': '2026-03-02T08:00:00Z',
            },
          ]),
          entry('keywords', [
            {'text': 'Reports'},
            {'text': 'B2B', 'id': 'k_1'},
          ]),
        ], originals),
        returnsNormally,
      );
    });

    test('legacy-shaped or misplaced items are rejected', () {
      for (final entries in [
        [
          entry('interests', [
            {'text': 'Planning: weekly'},
          ]),
        ],
        [
          entry('keywords', [
            {'text': 'x'},
          ]),
        ],
        [
          entry('about', [
            {'text': 'Reports'},
          ]),
        ],
      ]) {
        expect(
          () => validateProfileEntries(entries, originals),
          throwsA(isA<ProfileValidationFailure>()),
        );
      }
    });
  });

  test('the kind and tone palette covers the contract enums', () {
    final palette = _read(File('${_root.path}/kind-tone-palette.json')) as Map;
    expect((palette['kind'] as Map).keys.toSet(), timelineCardKinds);
    expect((palette['tone'] as Map).keys.toSet(), timelineFactTones);
  });

  test('profile entry ids follow the vectors shared with the runtime', () {
    final vectors =
        _read(File('${_root.path}/profile-entry-ids.json'))
            as Map<String, dynamic>;
    final prefixes = vectors['prefixes'] as Map;
    final cases = (vectors['cases'] as List).cast<Map>();
    expect(cases.length, greaterThanOrEqualTo(6));
    for (final item in cases) {
      final names = (item['names'] as List).cast<String>();
      expect(
        profileEntryIds(prefixes[item['kind']] as String, names),
        item['ids'],
        reason: item['name'] as String,
      );
    }
  });

  // The sentences the runtime's affirmsCompletion test reads too.
  test('a closing needs a quote that says the matter ended', () {
    final sentences = _read(File('${_root.path}/completion.json')) as Map;
    expect(sentences['affirms'], hasLength(greaterThanOrEqualTo(6)));
    expect(sentences['does_not_affirm'], hasLength(greaterThanOrEqualTo(18)));
    for (final quote in sentences['affirms'] as List) {
      expect(affirmsCompletion(quote as String), isTrue, reason: quote);
    }
    for (final quote in sentences['does_not_affirm'] as List) {
      expect(affirmsCompletion(quote as String), isFalse, reason: quote);
    }
  });

  test('a long legacy interest keeps its first clause as the label', () {
    final long = legacyInterestParts('一个相当长的关注点描述，后面还有更多细节说明它为什么重要以及持续了多久');
    expect(long.label, '一个相当长的关注点描述');
    expect(long.detail, startsWith('一个相当长'));
    expect(legacyInterestParts('Planning：weekly plans'), (
      label: 'Planning',
      detail: 'weekly plans',
    ));
  });
}
