import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/timeline_time.dart';

/// Date expressions a quoted span supports, resolved against the message's
/// own local day (the device timezone already produced `local_date`).
/// Weeks start on Monday. Mirrors the shared dates fixture of the desktop
/// timeline-time; see the case comments for the weekday conversion rule.
void main() {
  const cases = <(String quote, String reported, Set<String> dates)>[
    // Existing relative words, including the three-day forms.
    ('今天上线', '2026-11-25', {'2026-11-25'}),
    ('明天发', '2026-12-31', {'2027-01-01'}),
    ('昨天完成', '2026-01-01', {'2025-12-31'}),
    ('大后天交付', '2028-02-26', {'2028-02-29'}),
    ('后天评审', '2028-02-27', {'2028-02-29'}),
    ('大前天讨论过', '2026-11-25', {'2026-11-22'}),
    // 本周X / 这周X: that day of the message's week (Monday first).
    ('本周五前提交', '2026-11-25', {'2026-11-27'}),
    ('这周一已经同步', '2026-11-25', {'2026-11-23'}),
    ('这个星期六', '2026-11-25', {'2026-11-28'}),
    // Bare 周X / 星期X / 礼拜X: the message's week; a day already past in that
    // week may also mean the coming week's day.
    ('周五演示', '2026-11-25', {'2026-11-27'}),
    ('周三碰一下', '2026-11-25', {'2026-11-25'}),
    ('周一前发我', '2026-11-25', {'2026-11-23', '2026-11-30'}),
    ('星期日休息', '2026-11-25', {'2026-11-29'}),
    ('礼拜天加班', '2026-11-25', {'2026-11-29'}),
    // 下周X: next calendar week (runtime understanding-products evidenceDate).
    ('下周一上线', '2026-11-25', {'2026-11-30'}),
    ('下周日之前', '2026-11-25', {'2026-12-06'}),
    ('下个礼拜二', '2026-11-25', {'2026-12-01'}),
    ('下星期三开会', '2026-11-25', {'2026-12-02'}),
    // Cross-week: Sunday is the last day of its week.
    ('周一复盘', '2026-11-29', {'2026-11-23', '2026-11-30'}),
    ('本周一', '2026-11-29', {'2026-11-23'}),
    ('下周一', '2026-11-29', {'2026-11-30'}),
    // Cross-year.
    ('下周一开工', '2026-12-30', {'2027-01-04'}),
    ('周五放假', '2026-12-30', {'2027-01-01'}),
    ('1号前给结论', '2026-12-30', {'2026-12-01', '2027-01-01'}),
    ('1月3日截止', '2026-12-28', {'2026-01-03', '2027-01-03'}),
    ('11月3日完成', '2026-11-25', {'2026-11-03'}),
    // N号 / N日 in the message's month, or the next month once passed.
    ('28号评审', '2026-11-25', {'2026-11-28'}),
    ('28日发布', '2026-11-25', {'2026-11-28'}),
    ('3号对齐过', '2026-11-25', {'2026-11-03', '2026-12-03'}),
    ('11月28日上线', '2026-11-25', {'2026-11-28'}),
    // 29 February.
    ('29号提交', '2028-02-10', {'2028-02-29'}),
    ('29号提交', '2027-02-10', {'2027-03-29'}),
    ('2月29日', '2028-02-10', {'2028-02-29'}),
    ('2月29日', '2027-02-10', <String>{}),
    // English relative words and weekdays.
    ('Ship it today', '2026-11-25', {'2026-11-25'}),
    ('Tomorrow works', '2026-11-25', {'2026-11-26'}),
    ('done yesterday', '2026-11-25', {'2026-11-24'}),
    ('Friday demo', '2026-11-25', {'2026-11-27'}),
    ('this Fri', '2026-11-25', {'2026-11-27'}),
    ('next Monday launch', '2026-11-25', {'2026-11-30'}),
    ('next tue', '2026-12-30', {'2027-01-05'}),
    ('Mon sync', '2026-11-25', {'2026-11-23', '2026-11-30'}),
    // Not dates.
    ('上周五已完成', '2026-11-25', <String>{}),
    ('last Friday', '2026-11-25', <String>{}),
    ('升级到v1.2', '2026-11-25', <String>{}),
    ('版本 10.15.2 已发布', '2026-11-25', <String>{}),
    ('11.28 截止', '2026-11-25', <String>{}),
    ('Monitor the job', '2026-11-25', <String>{}),
    ('weekday planning', '2026-11-25', <String>{}),
  ];

  for (final (quote, reported, dates) in cases) {
    test('$quote @ $reported', () {
      expect(supportedTimelineDates(quote, reported), dates);
    });
  }

  test('without a message day only absolute calendar dates resolve', () {
    expect(supportedTimelineDates('2026年10月29日 明天 周五 3号', null), {
      '2026-10-29',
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
}
