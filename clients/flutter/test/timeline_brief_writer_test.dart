import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/timeline_brief.dart';

Map<String, dynamic> brief(String ref, String quote) => {
  'title': '项目已完成核验',
  'status_label': '已完成',
  'facts': [
    {'text': '原计划已完成，后续验证通过。', 'ref': ref, 'quote': quote},
  ],
  'why_now': '本人等待的验证结果已经明确，可以据此安排后续交付。',
  'next_steps': [],
  'uncertainty': '',
  'temporal': {'kind': 'unknown', 'dates': []},
};

void main() {
  test('shared observations preserve distinct complete topic refs', () {
    final observations = <Map<String, dynamic>>[
      {
        'text': '【事】共同背景',
        'relevance': 'ongoing_work',
        'refs': ['shared-1', 'shared-2'],
      },
      {
        'text': '【事】甲完成',
        'relevance': 'ongoing_work',
        'refs': ['a-plan', 'a-done'],
      },
      {
        'text': '【事】乙取消',
        'relevance': 'ongoing_work',
        'refs': ['b-plan', 'b-cancelled'],
      },
    ];
    final metrics = <String, int>{};
    expect(timelineSelectionInstructions, contains('跨主题复用'));
    expect(
      timelineSelectedGroups(
        {
          'topics': [
            {
              'observation_indices': [0, 1, 0],
            },
            {
              'observation_indices': [0, 2],
            },
            {
              'observation_indices': [1, 0],
            },
          ],
        },
        observations,
        onMetrics: metrics.addAll,
      ),
      [
        ['shared-1', 'shared-2', 'a-plan', 'a-done'],
        ['shared-1', 'shared-2', 'b-plan', 'b-cancelled'],
      ],
    );
    expect(metrics, {
      'raw_topic_count': 3,
      'shared_observation_count': 2,
      'within_topic_duplicate_count': 1,
      'selection_invalid_type_count': 0,
      'selection_out_of_range_count': 0,
    });
  });

  test('selection still rejects malformed topic structures', () {
    for (final response in <Map<String, dynamic>>[
      {'topics': [], 'extra': 1},
      {'topics': {}},
      {
        'topics': [null],
      },
      {
        'topics': [
          {'observation_indices': [], 'extra': 1},
        ],
      },
      {
        'topics': [
          {'observation_indices': []},
        ],
      },
      {
        'topics': [
          {'observation_indices': '0'},
        ],
      },
    ]) {
      expect(() => timelineSelectedGroups(response, []), throwsStateError);
    }
  });

  test(
    'shared background refs do not union independent deliveries or their later outcomes',
    () {
      final observations = <Map<String, dynamic>>[
        {
          'text': '【事】交付甲计划',
          'relevance': 'ongoing_work',
          'refs': ['shared', 'a-plan'],
        },
        {
          'text': '【事】交付甲完成',
          'relevance': 'ongoing_work',
          'refs': ['a-done'],
        },
        {
          'text': '【事】交付乙计划',
          'relevance': 'ongoing_work',
          'refs': ['shared', 'b-plan'],
        },
        {
          'text': '【事】交付乙取消',
          'relevance': 'ongoing_work',
          'refs': ['b-cancelled'],
        },
        {
          'text': '【事】甲事项重复观察',
          'relevance': 'ongoing_work',
          'refs': ['a-done', 'shared', 'a-plan'],
        },
      ];
      final groups = timelineSelectedGroups({
        'topics': [
          {
            'observation_indices': [0, 1],
          },
          {
            'observation_indices': [2, 3],
          },
          {
            'observation_indices': [4],
          },
        ],
      }, observations);
      expect(groups, [
        ['shared', 'a-plan', 'a-done'],
        ['shared', 'b-plan', 'b-cancelled'],
      ]);
      final records = [
        for (final id in [
          'shared',
          'a-plan',
          'a-done',
          'b-plan',
          'b-cancelled',
        ])
          <String, dynamic>{'evidence_id': id, 'text': id},
      ];
      final fit = fitTimelineGroups(groups, records, maxRecords: 4);
      expect(fit.groups, [
        ['shared', 'a-plan', 'a-done'],
      ]);
      expect(fit.skipped, 1);
    },
  );

  test('at most one next step survives; malformed steps still fail', () {
    final source = <String, dynamic>{
      'e1': {'text': '周五前提交审批，复核已经完成。'},
    };
    final steps = [
      {'title': '周五前提交审批', 'detail': '原文给出明确期限。'},
      {'title': '复核已完成', 'detail': '已完成进展不凑行动。'},
    ];
    final kept =
        normalizeTimelineBrief(
              {...brief('e1', '复核已经完成。'), 'next_steps': steps},
              ['e1'],
              source,
            )['next_steps']
            as List;
    expect(kept, hasLength(1));
    expect(kept.single['title'], '周五前提交审批');
    expect(
      () => normalizeTimelineBrief(
        {
          ...brief('e1', '复核已经完成。'),
          'next_steps': [
            {'title': '缺少 detail'},
          ],
        },
        ['e1'],
        source,
      ),
      throwsStateError,
    );
    expect(
      () => normalizeTimelineBrief(
        {
          ...brief('e1', '复核已经完成。'),
          'next_steps': [
            for (var index = 0; index < 4; index++)
              {'title': '行动$index', 'detail': '说明'},
          ],
        },
        ['e1'],
        source,
      ),
      throwsStateError,
    );
  });

  test('brief quotes stay verbatim or are dropped; refs stay per card', () {
    final source = <String, dynamic>{
      'e1': {'text': '验证通过，已完成。'},
      'e2': {'text': '其他事项'},
    };
    expect(
      normalizeTimelineBrief(brief('e1', '验证通过'), ['e1'], source)['facts'],
      [
        {'text': '原计划已完成，后续验证通过。', 'ref': 'e1', 'quote': '验证通过'},
      ],
    );
    // A non-verbatim quote is removed; the fact is kept.
    final loose = normalizeTimelineBrief(
      brief('e1', '验证已经通过'),
      ['e1'],
      source,
    );
    expect((loose['facts'] as List).single.containsKey('quote'), isFalse);
    expect(
      () => normalizeTimelineBrief(brief('e2', '其他事项'), ['e1'], source),
      throwsStateError,
    );
    final sanitized = normalizeTimelineBrief(
      {...brief('e1', '验证通过'), 'why_now': '核对结果 password=private-value'},
      ['e1'],
      source,
    );
    expect(sanitized['why_now'], isNot(contains('private-value')));
  });
  test(
    'cross-date observation indices restore all originals and reject invented indices',
    () {
      final observations = [
        {
          'text': '【事】本人计划',
          'relevance': 'ongoing_work',
          'refs': ['e1'],
        },
        {
          'text': '【事】后续完成',
          'relevance': 'ongoing_work',
          'refs': ['e2'],
        },
      ];
      expect(
        timelineSelectedGroups({
          'topics': [
            {
              'observation_indices': [0, 1],
            },
          ],
        }, observations),
        [
          ['e1', 'e2'],
        ],
      );
      expect(
        () => timelineSelectedGroups({
          'topics': [
            {
              'observation_indices': [2],
            },
          ],
        }, observations),
        throwsStateError,
      );
    },
  );
  test(
    'oversized topic is skipped whole by timeline group fitting',
    () {
      final records = [
        {'evidence_id': 'e1', 'created_at': '2026-01-01', 'text': 'a' * 48000},
        {'evidence_id': 'e2', 'created_at': '2026-01-02', 'text': 'completed'},
        {'evidence_id': 'e3', 'created_at': '2026-01-03', 'text': 'new topic'},
      ];
      final fitted = fitTimelineGroups([
        ['e1', 'e2'],
        ['e3'],
      ], records);
      expect(fitted.groups, [
        ['e3'],
      ]);
      expect(fitted.skipped, 1);
    },
  );
}
