import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/display_contract.dart';

/// Host snapshots: `interests` stays `string[]` for older clients; new hosts
/// add structured `interest_items`. Readers prefer `interest_items`.
void main() {
  const items = [
    {
      'id': 'i_sample01',
      'label': 'Note taking',
      'detail': 'Keeps structured notes.',
      'added_at': '2026-03-04T10:15:00+08:00',
    },
    {'id': 'i_sample02', 'label': 'Planning', 'detail': ''},
  ];
  Map<String, dynamic> profile(Map<String, dynamic> interests) => {
    'about': 'You coordinate a small sample project.',
    'work': const [],
    'keywords': const [
      {'id': 'k_sample01', 'text': 'Reports'},
    ],
    ...interests,
  };

  group('a new host with both fields', () {
    final snapshot = profile({
      'interests': ['Note taking：Keeps structured notes.', 'Planning'],
      'interest_items': items,
    });
    test('the contract reader takes the structured items', () {
      final parsed = parseProfileContract(snapshot);
      expect((parsed['interests'] as List).map((e) => e['id']), [
        'i_sample01',
        'i_sample02',
      ]);
      expect(parsed['interests'][0]['added_at'], '2026-03-04T10:15:00+08:00');
    });
    test('the workbench text uses the structured items', () {
      expect(profileInterestTexts(snapshot), [
        'Note taking：Keeps structured notes.',
        'Planning',
      ]);
    });
  });

  group('an old host with strings only', () {
    final snapshot = profile({
      'interests': ['Note taking：Keeps structured notes.', 'Planning'],
    });
    test('the contract reader converts strings without failing', () {
      final parsed = parseProfileContract(snapshot);
      final interests = parsed['interests'] as List;
      expect(interests.map((e) => e['label']), ['Note taking', 'Planning']);
      expect(interests[0]['detail'], 'Keeps structured notes.');
      expect(interests[1]['detail'], '');
      expect(
        interests.map((e) => e['id']),
        everyElement(startsWith('i_')),
      );
    });
    test('the workbench text keeps the strings', () {
      expect(profileInterestTexts(snapshot), [
        'Note taking：Keeps structured notes.',
        'Planning',
      ]);
    });
  });

  group('a host with interest_items only', () {
    final snapshot = profile({'interest_items': items});
    test('the contract reader parses it', () {
      expect(parseProfileContract(snapshot)['interests'], hasLength(2));
    });
    test('the workbench text is derived from it', () {
      expect(profileInterestTexts(snapshot), hasLength(2));
    });
  });

  test('a snapshot without interests reads as empty', () {
    expect(parseProfileContract(profile({}))['interests'], isEmpty);
    expect(profileInterestTexts(const {}), isEmpty);
    expect(profileInterestTexts({'interests': 7, 'interest_items': 'x'}), isEmpty);
  });

  test('ids must be non-blank after trimming', () {
    expect(
      () => parseProfileContract(
        profile({
          'interest_items': [
            {'id': '   ', 'label': 'Planning', 'detail': ''},
          ],
        }),
      ),
      throwsFormatException,
    );
  });

  test('timestamps naming a day that does not exist are rejected', () {
    for (final at in [
      '2026-02-30T12:00:00Z',
      '2026-13-01T00:00:00Z',
      '2026-04-31T08:00:00+08:00',
      '2026-03-01T24:00:00Z',
    ]) {
      expect(
        () => parseProfileContract(
          profile({
            'interest_items': [
              {'id': 'i_1', 'label': 'Planning', 'detail': '', 'added_at': at},
            ],
          }),
        ),
        throwsFormatException,
        reason: at,
      );
    }
    expect(
      parseProfileContract(
        profile({
          'interest_items': [
            {
              'id': 'i_1',
              'label': 'Planning',
              'detail': '',
              'added_at': '2028-02-29T23:59:59.5+08:00',
            },
          ],
        }),
      )['interests'],
      hasLength(1),
    );
  });

  test('entry ids follow the runtime profileEntryIds rule', () {
    final ids = profileEntryIds('k', ['Web3', ' web3 ', 'ＷＥＢ３', 'B2B']);
    // sha256('web3') and sha256('产品规划'), first 12 hex digits.
    expect(ids[0], 'k_a0636392b8ed');
    expect(profileEntryIds('i', ['产品规划']), ['i_301f1c942dc9']);
    expect(ids[1], '${ids[0]}-2');
    expect(ids[2], '${ids[0]}-3');
    expect(ids[3], isNot(startsWith(ids[0])));
  });
}
