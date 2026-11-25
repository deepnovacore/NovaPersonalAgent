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

  // Known misreadings the clients now resolve: asserted under either the
  // fixture's former `pending_cases` name or its `strict_cases` name.
  final strict = [
    for (final group in ['pending_cases', 'strict_cases'])
      ...(fixture[group] as List? ?? const []).cast<Map<String, dynamic>>(),
  ];

  test('the shared fixture is present', () {
    expect(cases.length, greaterThanOrEqualTo(30));
    expect(strict, isNotEmpty);
  });

  for (final item in strict) {
    final claim = item['claim'] as Map?;
    if (claim == null) continue;
    test('${item['name']}: ${item['quote']} claims ${claim['date']}', () {
      final time = resolveTimelineTime(
        {
          'kind': claim['role'],
          'dates': [
            {
              'role': claim['role'],
              'date': claim['date'],
              'ref': 'e1',
              'quote': item['quote'],
            },
          ],
        },
        [
          {
            'evidence_id': 'e1',
            'text': item['quote'],
            'local_date': item['message_date'],
          },
        ],
        localDate: item['message_date'] as String,
      );
      // The card stays on its report day; only the claim is gone.
      expect(time, isNotNull);
      expect(time!['due_on'], isNull);
      expect(time['scheduled_on'], isNull);
      expect(time['anchor_basis'], 'reported');
      expect(time['anchor_date'], item['message_date']);
    });
  }

  for (final item in [...cases, ...strict]) {
    test('${item['name']}: ${item['quote']} @ ${item['message_date']}', () {
      final reported = const {'im', 'mail'}.contains(item['source_kind'])
          ? item['message_date'] as String
          : null;
      expect(
        supportedTimelineDates(
          item['quote'] as String,
          reported,
          text: item['text'] as String?,
        ).toList()..sort(),
        (item['dates'] as List).cast<String>(),
      );
    });
  }

  group('a quote is read where it stands in the original', () {
    Map<String, dynamic>? due(String text, String quote, String date) =>
        resolveTimelineTime(
          {
            'kind': 'deadline',
            'dates': [
              {'role': 'deadline', 'date': date, 'ref': 'e1', 'quote': quote},
            ],
          },
          [
            {'evidence_id': 'e1', 'text': text, 'local_date': '2026-11-23'},
          ],
          localDate: '2026-11-23',
        );
    test('a part of 下下周一 is not 下周一', () {
      expect(due('下下周一上线', '下周一上线', '2026-11-30')!['due_on'], isNull);
      expect(due('下下周一上线', '下下周一上线', '2026-12-07')!['due_on'], '2026-12-07');
    });
    test('the end of a weekday range is not a single day', () {
      expect(due('下周一至周五集中测试', '周五集中测试', '2026-11-27')!['due_on'], isNull);
      expect(due('下周一至周五集中测试', '周五集中测试', '2026-12-04')!['due_on'], isNull);
    });
    test('a day number inside a name is not a date', () {
      expect(due('坐13号线过去', '3号线', '2026-11-03')!['due_on'], isNull);
      expect(due('工单第12号已关闭', '12号', '2026-11-12')!['due_on'], isNull);
    });
    test('a whole expression in context still grounds', () {
      expect(due('方案下周一前提交', '下周一前提交', '2026-11-30')!['due_on'], '2026-11-30');
      expect(due('请在25号前提交', '25号前提交', '2026-11-25')!['due_on'], '2026-11-25');
    });
  });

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
