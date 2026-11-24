import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/timeline_brief.dart';
import 'package:nova_mobile/context/profile_agent.dart';

final records = <Map<String, dynamic>>[
  {
    'evidence_id': 'e0',
    'chat': 'c1',
    'speaker': 'p1',
    'relation': 'self',
    'created_at': '2026-10-19T00:00:00Z',
    'text': '本人完成核验',
  },
];
final observations = <Map<String, dynamic>>[
  {
    'text': '【事】本人完成核验',
    'relevance': 'ongoing_work',
    'refs': ['e0'],
  },
];
void main() {
  test('invalid scalar detail contains no model prose', () {
    try {
      timelineSelectedGroups({
        'topics': [
          {
            'observation_indices': ['private text'],
          },
        ],
      }, observations);
      fail('accepted invalid scalar');
    } on TimelineSelectionFailure catch (error) {
      expect(error.message, 'profile_selection_invalid');
      expect(error.detail['reason'], 'index_not_integer');
      expect(error.detail['path'], 'topics[0].observation_indices[0]');
      expect(error.detail.containsKey('invalid_index'), false);
      expect(jsonEncode(error.detail), isNot(contains('private text')));
    }
  });
  test('fixed selection failure remains a trusted agent code', () {
    expect(
      profileRunErrorCode(StateError('profile_selection_invalid')),
      'profile_selection_invalid',
    );
  });
}
