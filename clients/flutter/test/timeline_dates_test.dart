import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/timeline_time.dart';

/// Date expressions a quoted span supports, read from the fixture the
/// runtime timeline-time test also reads. The device resolves the message
/// day itself, so each case's `message_date` stands in for observed_at in
/// its timezone; sources without a message day pass null.
void main() {
  final fixture =
      jsonDecode(
            File(
              '../../tests/fixtures/personal-agent/v1/contract/dates.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final cases = (fixture['cases'] as List).cast<Map<String, dynamic>>();

  test('the shared fixture is present', () {
    expect(cases.length, greaterThanOrEqualTo(30));
    // Pending cases record known misreadings; they are not asserted here.
    expect(fixture['pending_cases'], isA<List>());
  });

  for (final item in cases) {
    test('${item['name']}: ${item['quote']} @ ${item['message_date']}', () {
      final reported = const {'im', 'mail'}.contains(item['source_kind'])
          ? item['message_date'] as String
          : null;
      expect(
        supportedTimelineDates(item['quote'] as String, reported).toList()
          ..sort(),
        (item['dates'] as List).cast<String>(),
      );
    });
  }

  test('a weekday quote grounds a deadline claim end to end', () {
    final time = resolveTimelineTime(
      {
        'kind': 'deadline',
        'dates': [
          {
            'role': 'deadline',
            'date': '2026-11-30',
            'ref': 'e1',
            'quote': '下周一前提交',
          },
        ],
      },
      [
        {'evidence_id': 'e1', 'text': '方案下周一前提交', 'local_date': '2026-11-25'},
      ],
      localDate: '2026-11-25',
    )!;
    expect(time['due_on'], '2026-11-30');
    expect(time['kind'], 'deadline');
  });

  group('recent window (desktop timeline-brief outsideWindow)', () {
    Map<String, dynamic> time({
      String? anchor,
      String? reported,
      String? due,
      String? scheduled,
    }) => {
      'anchor_date': anchor,
      'last_reported_on': reported,
      'due_on': due,
      'scheduled_on': scheduled,
    };
    const since = '2026-11-09';

    test('a card with no dates stays', () {
      expect(timelineTimeOutsideWindow(time(), since), isFalse);
    });
    test('an old report without an anchor ages out', () {
      expect(
        timelineTimeOutsideWindow(time(reported: '2026-11-01'), since),
        isTrue,
      );
    });
    test('any recent date keeps the card', () {
      expect(
        timelineTimeOutsideWindow(
          time(anchor: '2026-10-01', reported: '2026-11-09'),
          since,
        ),
        isFalse,
      );
      expect(
        timelineTimeOutsideWindow(
          time(anchor: '2026-10-01', due: '2026-12-01'),
          since,
        ),
        isFalse,
      );
    });
    test('every date before the window drops the card', () {
      expect(
        timelineTimeOutsideWindow(
          time(anchor: '2026-10-01', reported: '2026-11-08'),
          since,
        ),
        isTrue,
      );
    });
  });
}
