import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/timeline_time.dart';

void main() {
  const today = '2026-10-30';
  Map<String, dynamic> record(String text, {String? day = today}) => {
    'evidence_id': 'e1',
    'text': text,
    'local_date': ?day,
  };
  Map<String, dynamic> claim(String role, String date, String quote) => {
    'role': role,
    'date': date,
    'ref': 'e1',
    'quote': quote,
  };
  Map<String, dynamic>? resolve(
    String kind,
    List<Map<String, dynamic>> dates,
    Map<String, dynamic> source,
  ) => resolveTimelineTime(
    {'kind': kind, 'dates': dates},
    [source],
    localDate: today,
  );

  for (final item in [
    ('大后天', '2026-11-02', '2026-11-01'),
    ('大前天', '2026-10-27', '2026-10-28'),
    ('后天', '2026-11-01', '2026-11-02'),
    ('前天', '2026-10-28', '2026-10-27'),
  ]) {
    test('relative expression ${item.$1} is not a shorter embedded token', () {
      expect(
        resolve('scheduled', [
          claim('scheduled', item.$2, item.$1),
        ], record(item.$1))?['scheduled_on'],
        item.$2,
      );
      // An unsupported date drops only that claim; without its scheduled
      // date the card falls back to its report day.
      final fallback = resolve('scheduled', [
        claim('scheduled', item.$3, item.$1),
      ], record(item.$1))!;
      expect(fallback['scheduled_on'], isNull);
      expect(fallback['kind'], 'ongoing');
      expect(fallback['anchor_basis'], 'reported');
    });
  }

  test('relative dates use source local day across month/year boundaries', () {
    final time = resolve('event', [
      claim('occurred', '2025-12-31', '昨天完成'),
    ], record('昨天完成', day: '2026-01-01'))!;
    expect(time['anchor_date'], '2025-12-31');
    expect(time['anchor_basis'], 'occurred');
    expect(time['last_reported_on'], '2026-01-01');
  });
  test(
    'date formats and source-year shorthand are grounded in exact quote',
    () {
      for (final quote in [
        '2026-10-29完成',
        '2026/10/29完成',
        '2026年10月29日完成',
        '10月29日完成',
      ]) {
        expect(
          resolve('event', [
            claim('occurred', '2026-10-29', quote),
          ], record(quote))?['occurred_on'],
          '2026-10-29',
        );
      }
      expect(
        resolve('event', [
          claim('occurred', '2026-10-29', '完成'),
        ], record('10月29日完成'))!['occurred_on'],
        isNull,
      );
      expect(
        resolve('event', [
          claim('occurred', '2026-10-29', '昨天完成'),
        ], record('昨天完成', day: null))!['occurred_on'],
        isNull,
      );
    },
  );
  test('message metadata does not prove occurrence', () {
    final time = resolve('event', [
      claim('occurred', today, '完成'),
    ], record('完成'))!;
    expect(time['occurred_on'], isNull);
    expect(time['anchor_basis'], 'reported');
    expect(time['anchor_date'], today);
  });
  test(
    'invalid days, future occurrence, duplicates and ordering drop only that claim',
    () {
      expect(
        resolve('event', [
          claim('occurred', '2026-02-30', '2026-02-30完成'),
        ], record('2026-02-30完成'))!['occurred_on'],
        isNull,
      );
      expect(
        resolve('event', [
          claim('occurred', '2026-10-31', '明天完成'),
        ], record('明天完成'))!['occurred_on'],
        isNull,
      );
      final duplicate = resolve('event', [
        claim('occurred', today, '今天'),
        claim('occurred', today, '今天'),
      ], record('今天'))!;
      expect(duplicate['occurred_on'], today);
      final ordering = resolve('event', [
        claim('started', today, '今天开始'),
        claim('occurred', '2026-10-29', '昨天完成'),
      ], record('今天开始，昨天完成'))!;
      expect(ordering['started_on'], isNull);
      expect(ordering['occurred_on'], '2026-10-29');
    },
  );
  test('deadline and scheduled require their own grounded date role', () {
    for (final kind in ['deadline', 'scheduled']) {
      // Without its own date the card stays, anchored on its report day.
      for (final fallback in [
        resolve(kind, [], record('计划'))!,
        resolve(kind, [claim('occurred', today, '今天')], record('今天'))!,
      ]) {
        expect(fallback['kind'], 'ongoing');
        expect(fallback['anchor_basis'], 'reported');
        expect(fallback['anchor_date'], today);
      }
      final time = resolve(kind, [
        claim(kind, '2026-10-31', '明天'),
      ], record('明天'))!;
      expect(time['anchor_basis'], 'reported');
      expect(time['anchor_date'], today);
      expect(
        time[kind == 'deadline' ? 'due_on' : 'scheduled_on'],
        '2026-10-31',
      );
    }
  });
  test(
    'future activities place on reports and keep activity dates in the window',
    () {
      for (final item in [
        ('scheduled', '2026-12-11', '2026-10-28'),
        ('deadline', '2026-11-24', '2026-10-27'),
      ]) {
        final time = resolve(item.$1, [
          claim(item.$1, item.$2, item.$2),
        ], record(item.$2, day: item.$3))!;
        expect(time['anchor_date'], item.$3);
        expect(time['anchor_basis'], 'reported');
        expect(
          time[item.$1 == 'deadline' ? 'due_on' : 'scheduled_on'],
          item.$2,
        );
        expect(timelineTimeOutsideWindow(time, '2026-11-01'), isFalse);
      }
    },
  );
  test(
    'past and today activities and activities without a report keep their dates',
    () {
      for (final kind in ['scheduled', 'deadline']) {
        for (final date in ['2026-10-29', today]) {
          final time = resolve(kind, [claim(kind, date, date)], record(date))!;
          expect(time['anchor_basis'], kind);
          expect(time['anchor_date'], date);
        }
        final time = resolve(kind, [
          claim(kind, '2026-12-11', '2026-12-11'),
        ], record('2026-12-11', day: null))!;
        expect(time['anchor_basis'], kind);
        expect(time['anchor_date'], '2026-12-11');
      }
    },
  );
  test(
    'effectiveTimelineAnchor repairs legacy placement using saved as_of only',
    () {
      for (final basis in ['scheduled', 'deadline']) {
        final time = {
          'anchor_basis': basis,
          'anchor_date': '2026-12-11',
          'as_of': '2026-11-02',
          'last_reported_on': '2026-10-28',
        };
        expect(effectiveTimelineAnchor(time), {
          'anchor_date': '2026-10-28',
          'anchor_basis': 'reported',
        });
        expect(time['anchor_date'], '2026-12-11');
        for (final patch in [
          {'anchor_date': '2026-11-01'},
          {'anchor_date': '2026-11-02'},
          {'as_of': null},
          {'last_reported_on': null},
          {'anchor_basis': 'occurred'},
        ]) {
          final unchanged = {...time, ...patch};
          expect(effectiveTimelineAnchor(unchanged), {
            'anchor_date': unchanged['anchor_date'],
            'anchor_basis': unchanged['anchor_basis'],
          });
        }
      }
      expect(effectiveTimelineAnchor(null), {
        'anchor_date': null,
        'anchor_basis': 'unknown',
      });
    },
  );
  test('malformed temporal structure is rejected', () {
    for (final temporal in [
      null,
      {},
      {'kind': 'invented', 'dates': []},
      {'kind': 'event', 'dates': [], 'extra': true},
      {
        'kind': 'event',
        'dates': List.filled(4, claim('occurred', today, '今天')),
      },
    ]) {
      expect(
        resolveTimelineTime(temporal, [record('今天')], localDate: today),
        isNull,
      );
    }
  });
  test('an ungrounded date claim is dropped and the card kept', () {
    for (final bad in [
      claim('occurred', today, '今天')..['extra'] = true,
      claim('occurred', today, '今天')..['ref'] = 'e2',
      claim('occurred', today, '明天'),
      claim('occurred', today, 'x' * 601),
      claim('invented', today, '今天'),
    ]) {
      final temporal = {
        'kind': 'event',
        'dates': [bad],
      };
      final time = resolveTimelineTime(temporal, [
        record('今天'),
      ], localDate: today)!;
      expect(time['occurred_on'], isNull);
      expect(time['anchor_basis'], 'reported');
      expect(
        groundTimelineTemporal(temporal, [record('今天')], localDate: today),
        {'kind': 'event', 'dates': <dynamic>[]},
      );
    }
  });
  test('grounding keeps valid claims and degrades a dateless deadline', () {
    final grounded = groundTimelineTemporal(
      {
        'kind': 'deadline',
        'dates': [
          claim('deadline', '2026-11-30', '11月30日'),
          claim('occurred', today, '今天'),
        ],
      },
      [record('今天确认，11月30日交付')],
      localDate: today,
    )!;
    expect(grounded['kind'], 'deadline');
    expect(grounded['dates'], hasLength(2));
    expect(
      groundTimelineTemporal(
        {
          'kind': 'deadline',
          'dates': [claim('deadline', '2026-11-29', '11月30日')],
        },
        [record('11月30日交付')],
        localDate: today,
      ),
      {'kind': 'ongoing', 'dates': <dynamic>[]},
    );
  });
  test('background drops; unknown has no anchor; future reports excluded', () {
    expect(resolve('background', [], record('背景')), isNull);
    expect(resolve('unknown', [], record('状态'))?['anchor_date'], isNull);
    expect(
      resolve(
        'ongoing',
        [],
        record('状态', day: '2026-10-31'),
      )?['last_reported_on'],
      isNull,
    );
  });
  test(
    'old event drops unless a later report, deadline or schedule exists',
    () {
      final time = resolve('event', [
        claim('occurred', '2026-10-01', '2026-10-01'),
      ], record('2026-10-01', day: '2026-10-02'))!;
      expect(time['last_reported_on'], '2026-10-02');
      expect(timelineTimeOutsideWindow(time, '2026-10-16'), isTrue);
      for (final key in ['due_on', 'scheduled_on', 'last_reported_on']) {
        expect(
          timelineTimeOutsideWindow({...time, key: '2026-10-16'}, '2026-10-16'),
          isFalse,
        );
      }
      // Desktop parity: without an anchor the old report still ages the card
      // out; only a card with no dates at all stays.
      expect(
        timelineTimeOutsideWindow({...time, 'anchor_date': null}, '2026-10-16'),
        isTrue,
      );
      expect(
        timelineTimeOutsideWindow({
          ...time,
          'anchor_date': null,
          'last_reported_on': null,
        }, '2026-10-16'),
        isFalse,
      );
    },
  );

  group('weekday ranges', () {
    // 2026-10-30 is a Friday.
    test('周五到三楼 is a Friday meeting on the third floor, not a range', () {
      const text = '周五到三楼开会';
      expect(supportedTimelineDates(text, today), {'2026-10-30'});
      expect(supportedTimelineDates('周五', today, text: text), {'2026-10-30'});
    });
    test('a range ending in a bare weekday still names no single day', () {
      expect(supportedTimelineDates('周一到五值班', today), isEmpty);
      expect(supportedTimelineDates('周一至周五值班', today), isEmpty);
    });
    test('English weekday ranges name no single day', () {
      for (final text in [
        'Mon–Fri standup',
        'Mon-Fri standup',
        'Monday to Friday standup',
        'mon through fri standup',
      ]) {
        expect(supportedTimelineDates(text, today), isEmpty, reason: text);
      }
      expect(
        supportedTimelineDates('Fri', today, text: 'Mon–Fri standup'),
        isEmpty,
      );
      expect(supportedTimelineDates('Fri to discuss', today), {'2026-10-30'});
      expect(supportedTimelineDates('monitor to sunset on Fri', today), {
        '2026-10-30',
      });
    });
  });
}
