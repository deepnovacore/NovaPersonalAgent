import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_entries.dart';
import 'package:nova_mobile/context/profile_writer.dart';

final _now = DateTime.utc(2026, 10, 20, 4);

Map<String, dynamic> _record(
  String id, {
  String relation = 'self',
  String chat = 'c1',
  int minute = 0,
  String text = '本人推进示例项目的接口整理',
}) => {
  'evidence_id': id,
  'chat': chat,
  'relation': relation,
  'created_at': DateTime.utc(2026, 10, 19, 8, minute).toIso8601String(),
  'text': text,
};

ProfileWriter _writer(
  ProfileCompletion complete, {
  DateTime? now,
  Future<void> Function(String, Map<String, int>)? onProfilePublish,
}) => ProfileWriter(
  complete: complete,
  now: () => now ?? _now,
  onProfilePublish: onProfilePublish,
);

List<Map<String, dynamic>> _decode(String encoded) =>
    (jsonDecode(encoded) as List).cast<Map<String, dynamic>>();

Map<String, dynamic>? _section(List<Map<String, dynamic>> entries, String key) {
  for (final entry in entries) {
    if (entry['key'] == key) return entry;
  }
  return null;
}

void main() {
  group('batch candidates', () {
    final messages = [
      _record('e1'),
      _record('e2', relation: 'participant', minute: 1),
    ];
    test('a malformed response asks for repair; bad items are dropped', () {
      for (final bad in [
        'not a map',
        {'facts': []},
        {'work': 'not a list'},
      ]) {
        expect(
          ProfileWriter.batchCandidates(bad, messages).error,
          'invalid_profile_observations',
        );
      }
      final result = ProfileWriter.batchCandidates({
        'work': [
          {
            'title': '示例项目',
            'text': '整理接口',
            'refs': ['e1', 'e2'],
          },
          // Only someone else's message: never the user's item.
          {
            'title': '他人项目',
            'text': '对方的工作',
            'refs': ['e2'],
          },
          // A reference outside this batch.
          {
            'title': '外部项目',
            'text': '无据',
            'refs': ['e9'],
          },
          {'title': '缺引用', 'text': '无据'},
        ],
        'interests': [
          {
            'label': '甲' * 25,
            'refs': ['e1'],
          },
          {
            'label': '接口设计',
            'refs': ['e1'],
          },
        ],
        'keywords': [
          {
            'text': '2026-10-19',
            'refs': ['e1'],
          },
          {
            'text': 'v1.2.3',
            'refs': ['e1'],
          },
          {
            'text': 'Web3',
            'refs': ['e1'],
          },
        ],
      }, messages);
      expect(result.error, isNull);
      expect(result.items, [
        {
          'section': 'work',
          'title': '示例项目',
          'text': '整理接口',
          'refs': ['e1', 'e2'],
        },
        {
          'section': 'interests',
          'label': '接口设计',
          'detail': '',
          'refs': ['e1'],
        },
        {
          'section': 'keywords',
          'text': 'Web3',
          'refs': ['e1'],
        },
      ]);
    });
    test('observation batches keep one chat together in time order', () {
      final records = [
        _record('a2', chat: 'b', minute: 2),
        _record('b1', chat: 'a', minute: 1),
        _record('a1', chat: 'b', minute: 1),
        _record('b0', chat: 'a', minute: 0),
      ];
      expect(
        ProfileWriter.observationBatches(
          records,
        ).map((b) => b.map((r) => r['evidence_id']).toList()),
        [
          ['b0', 'b1', 'a1', 'a2'],
        ],
      );
      // Under a tight budget each chat becomes its own batch, newest first.
      final size = jsonEncode(records.first).length;
      expect(
        ProfileWriter.observationBatches(
          records,
          maxCharacters: size * 2,
        ).map((b) => b.map((r) => r['evidence_id']).toList()),
        [
          ['a1', 'a2'],
          ['b0', 'b1'],
        ],
      );
    });
  });

  group('append', () {
    test(
      'new items get ids and added_at; normalized repeats are ignored',
      () async {
        final prompts = <Map<String, dynamic>>[];
        final writer = _writer((stage, instructions, input) async {
          if (stage == 'observations') {
            prompts.add(input);
            return {
              'work': [
                {
                  'title': '示例　项目',
                  'text': '再次说明',
                  'refs': ['e1'],
                },
                {
                  'title': '新服务',
                  'text': '本人整理接口',
                  'refs': ['e1'],
                },
                {
                  'title': '新服务',
                  'text': '同批重复',
                  'refs': ['e1'],
                },
              ],
              'keywords': [
                {
                  'text': 'Interface',
                  'refs': ['e1'],
                },
              ],
            };
          }
          return {};
        });
        final prior = [
          {
            'key': 'work',
            'kind': 'profile',
            'text': '示例 项目：早先的工作',
            'evidence_ids': ['e1'],
            'items': [
              {
                'id': profileItemBaseId('work', '示例 项目'),
                'title': '示例 项目',
                'text': '早先的工作',
                'refs': ['e1'],
                'added_at': '2026-10-01T00:00:00.000Z',
              },
            ],
          },
        ];
        final entries = _decode(
          await writer.generate(
            [_record('e1')],
            priorProfile: prior,
            // Compacted today with nothing pending: no compaction this run.
            priorProfileState: {
              'seen_ids': [profileItemBaseId('keywords', 'interface')],
              'compacted_on': '2026-10-20',
              'appended_since_compaction': 0,
            },
          ),
        );
        expect(prompts.single['existing'], ['示例 项目']);
        final work = _section(entries, 'work')!;
        expect(work['items'], [
          (prior.single['items'] as List).single,
          {
            'id': profileItemBaseId('work', '新服务'),
            'title': '新服务',
            'text': '本人整理接口',
            'refs': ['e1'],
            'added_at': _now.toIso8601String(),
          },
        ]);
        expect(work['items'][1]['id'], matches(RegExp(r'^w_[0-9a-f]{12}$')));
        // A keyword seen before (e.g. removed by compaction) is not re-added.
        expect(_section(entries, 'keywords'), isNull);
        expect(writer.coverage['profile_appended_items'], 1);
        expect(writer.coverage['profile_compacted'], 0);
        expect(writer.profileState, {
          'seen_ids': [
            profileItemBaseId('keywords', 'interface'),
            profileItemBaseId('work', '新服务'),
          ],
          'compacted_on': '2026-10-20',
          'appended_since_compaction': 1,
        });
      },
    );
    test('an item needs at least one message the user sent', () async {
      final writer = _writer((stage, _, input) async {
        if (stage == 'observations') {
          return {
            'interests': [
              {
                'label': '接口设计',
                'detail': '多次讨论',
                'refs': ['p1', 'e1'],
              },
              {
                'label': '他人偏好',
                'refs': ['p1'],
              },
            ],
          };
        }
        return {};
      });
      final entries = _decode(
        await writer.generate([
          _record('e1'),
          _record('p1', relation: 'participant', minute: 1),
        ]),
      );
      final interests = _section(entries, 'interests')!;
      expect((interests['items'] as List).single['label'], '接口设计');
      expect((interests['items'] as List).single['refs'], ['p1', 'e1']);
    });
    test('prior items citing an unreadable message are dropped', () async {
      final writer = _writer((stage, _, _) async => {'work': []});
      final entries = _decode(
        await writer.generate(
          [_record('e1')],
          priorProfile: [
            {
              'key': 'keywords',
              'kind': 'profile',
              'items': [
                {
                  'id': 'k_000000000001',
                  'text': '接口',
                  'refs': ['e1'],
                },
                {
                  'id': 'k_000000000003',
                  'text': '部分来源已删除',
                  'refs': ['gone', 'e1'],
                },
                {
                  'id': 'k_000000000002',
                  'text': '已删除',
                  'refs': ['gone'],
                },
              ],
            },
          ],
          priorProfileState: {
            'compacted_on': '2026-10-20',
            'appended_since_compaction': 0,
          },
        ),
      );
      expect(_section(entries, 'keywords')!['items'], [
        {
          'id': 'k_000000000001',
          'text': '接口',
          'refs': ['e1'],
        },
      ]);
    });
    test(
      'a section whose prior items all lost their evidence is reported invalidated',
      () async {
        final writer = _writer((stage, _, _) async => {'work': []});
        final entries = _decode(
          await writer.generate(
            [_record('e1')],
            priorProfile: [
              {
                'key': 'work',
                'kind': 'profile',
                'items': [
                  {
                    'id': 'w_000000000001',
                    'title': '旧采购',
                    'text': '本人负责采购',
                    'refs': ['gone'],
                  },
                ],
              },
              {
                'key': 'keywords',
                'kind': 'profile',
                'items': [
                  {
                    'id': 'k_000000000001',
                    'text': '接口',
                    'refs': ['e1'],
                  },
                ],
              },
            ],
            priorProfileState: {
              'compacted_on': '2026-10-20',
              'appended_since_compaction': 0,
            },
          ),
        );
        expect(_section(entries, 'work'), isNull);
        expect(writer.invalidatedProfileSections, {'work'});
      },
    );
    test('a malformed batch is retried, then counted incomplete', () async {
      var calls = 0;
      final writer = _writer((stage, _, input) async {
        if (stage != 'observations') return {};
        calls++;
        if (calls > 1) expect(input['validation_error'], isNotNull);
        return {'facts': []};
      });
      await expectLater(
        writer.generate([_record('e1')]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'code',
            'insufficient_profile_evidence',
          ),
        ),
      );
      expect(calls, 3);
      expect(writer.incompleteBatches, 1);
    });
  });

  group('compaction', () {
    Map<String, dynamic> observed(String title) => {
      'work': [
        {
          'title': title,
          'text': '本人整理',
          'refs': ['e1'],
        },
      ],
    };

    Future<int> compactions({
      Map<String, dynamic>? state,
      bool force = false,
      List<Map<String, dynamic>> prior = const [],
      String title = '新事项',
    }) async {
      var count = 0;
      await _writer((stage, _, _) async {
        if (stage == 'profile_compact') {
          count++;
          return {};
        }
        return observed(title);
      }).generate(
        [_record('e1')],
        priorProfile: prior,
        priorProfileState: state,
        forceCompaction: force,
      );
      return count;
    }

    test(
      'runs on first generation, once a day, on overflow or retry',
      () async {
        expect(await compactions(), 1);
        final today = {'compacted_on': '2026-10-20'};
        // Same day: new items wait for tomorrow.
        expect(
          await compactions(state: {...today, 'appended_since_compaction': 5}),
          0,
        );
        // A later day with pending items.
        expect(
          await compactions(
            state: {
              'compacted_on': '2026-10-19',
              'appended_since_compaction': 0,
            },
          ),
          1,
        );
        // A later day with nothing new: nothing to do.
        expect(
          await compactions(
            state: {
              'compacted_on': '2026-10-19',
              'appended_since_compaction': 0,
            },
            title: '示例',
            prior: [
              {
                'key': 'work',
                'kind': 'profile',
                'items': [
                  {
                    'id': profileItemBaseId('work', '示例'),
                    'title': '示例',
                    'text': '',
                    'refs': ['e1'],
                  },
                ],
              },
            ],
          ),
          0,
        );
        // An explicit retry.
        expect(
          await compactions(
            state: {...today, 'appended_since_compaction': 0},
            force: true,
          ),
          1,
        );
        // A section above twice its display cap.
        final cap = profileDisplayCaps['work']!;
        expect(
          await compactions(
            state: {...today, 'appended_since_compaction': 0},
            prior: [
              {
                'key': 'work',
                'kind': 'profile',
                'items': [
                  for (var i = 0; i < 2 * cap; i++)
                    {
                      'id': profileItemBaseId('work', '事项$i'),
                      'title': '事项$i',
                      'text': '',
                      'refs': ['e1'],
                    },
                ],
              },
            ],
          ),
          1,
        );
      },
    );

    test('merges by source ids, caps sections and rewrites about', () async {
      Map<String, dynamic>? compactInput;
      final writer = _writer((stage, instructions, input) async {
        if (stage == 'observations') {
          return {
            'work': [
              {
                'title': '接口整理',
                'text': '本人整理接口',
                'refs': ['e2'],
              },
            ],
            'keywords': [
              for (final word in ['接口', '文档', '测试', '部署', '监控', '设计', '评审'])
                {
                  'text': word,
                  'refs': ['e1'],
                },
            ],
          };
        }
        expect(stage, 'profile_compact');
        compactInput = input;
        final work = input['work'] as List;
        return {
          'about': '本人近期主要整理接口与文档。',
          'work': [
            {
              'title': '接口与文档',
              'text': '整理接口并补充文档',
              'from': [for (final item in work) item['id']],
            },
          ],
          'keywords': [
            // The model keeps the newest within the cap; more than the cap
            // would fail the section.
            for (final item in (input['keywords'] as List).take(
              profileDisplayCaps['keywords']!,
            ))
              {
                'text': item['text'],
                'from': [item['id']],
              },
          ],
        };
      });
      final prior = [
        {
          'key': 'work',
          'kind': 'profile',
          'items': [
            {
              'id': profileItemBaseId('work', '文档补充'),
              'title': '文档补充',
              'text': '本人补充文档',
              'refs': ['e1'],
              'added_at': '2026-10-02T00:00:00.000Z',
            },
          ],
        },
        // Earlier keywords plus the four appended ones exceed the cap.
        {
          'key': 'keywords',
          'kind': 'profile',
          'items': [
            for (final word in ['排期', '复盘', '巡检'])
              {
                'id': profileItemBaseId('keywords', word),
                'text': word,
                'refs': ['e1'],
                'added_at': '2026-10-02T00:00:00.000Z',
              },
          ],
        },
      ];
      final entries = _decode(
        await writer.generate(
          [_record('e1'), _record('e2', minute: 1)],
          priorProfile: prior,
          priorProfileState: {
            'compacted_on': '2026-10-19',
            'appended_since_compaction': 0,
          },
        ),
      );
      // The model sees items without their references.
      expect(jsonEncode(compactInput), isNot(contains('refs')));
      final work = _section(entries, 'work')!;
      expect(work['items'], [
        {
          'id': profileItemBaseId('work', '接口与文档'),
          'title': '接口与文档',
          'text': '整理接口并补充文档',
          // The union of the merged items' references, newest item first.
          'refs': ['e2', 'e1'],
          'added_at': '2026-10-02T00:00:00.000Z',
        },
      ]);
      final keywords = _section(entries, 'keywords')!['items'] as List;
      expect(keywords, hasLength(profileDisplayCaps['keywords']));
      expect(_section(entries, 'about')!['text'], '本人近期主要整理接口与文档。');
      expect(entries.first['key'], 'about');
      expect(writer.coverage['profile_compacted'], 1);
      expect(writer.profileState!['compacted_on'], '2026-10-20');
      expect(writer.profileState!['appended_since_compaction'], 0);
    });

    test('a failed compaction keeps the appended profile', () async {
      final writer = _writer((stage, _, _) async {
        if (stage == 'observations') return observed('新事项');
        throw const ProfileResponseFormatFailure();
      });
      final entries = _decode(await writer.generate([_record('e1')]));
      expect(_section(entries, 'work')!['items'], hasLength(1));
      expect(writer.coverage['profile_compaction_failed'], 1);
      // Still due: the next run tries again.
      expect(writer.profileState!.containsKey('compacted_on'), isFalse);
      expect(writer.profileState!['appended_since_compaction'], 1);
    });
  });

  group('projection', () {
    test(
      'structured sections get program-owned identifiers and source dates',
      () {
        final value =
            jsonDecode(
                  ProfileWriter.encodeEntries(
                    {
                      'timeline': [
                        {
                          'text': '提出核对计划。',
                          'evidence_ids': ['e1'],
                          'time_ref': 'e1',
                        },
                      ],
                      'profile': {
                        'about': {
                          'text': '关注依据。',
                          'evidence_ids': ['e1'],
                        },
                        'work': {
                          'text': '反复核对项目依据。',
                          'evidence_ids': ['e1'],
                        },
                        'interests': null,
                      },
                    },
                    [
                      {
                        'evidence_id': 'e1',
                        'relation': 'self',
                        'created_at': '2026-10-17T00:00:00Z',
                      },
                    ],
                  ),
                )
                as List;
        expect(value.map((e) => e['key']), ['timeline_1', 'about', 'work']);
        expect(value.first['kind'], 'timeline');
        expect(value.first['observed_at'], '2026-10-17T00:00:00Z');
        expect(value.last['kind'], 'profile');
        expect(value.last['text'], '反复核对项目依据。');
      },
    );
    test('structured sections retain citation and attribution validation', () {
      for (final relation in ['self', 'participant']) {
        final output = {
          'timeline': <Object>[],
          'profile': {
            'about': {
              'text': '关注依据。',
              'evidence_ids': [relation == 'self' ? 'forged' : 'e1'],
            },
          },
        };
        expect(
          () => ProfileWriter.encodeEntries(output, [
            {
              'evidence_id': 'e1',
              'relation': relation,
              'created_at': '2026-10-17T00:00:00Z',
            },
          ]),
          throwsStateError,
        );
      }
    });
    test('structured sections reject unknown or injected identifiers', () {
      for (final profile in [
        {
          'about': {
            'text': '关注依据。',
            'evidence_ids': ['e1'],
          },
          'work_projects': {
            'text': '项目',
            'evidence_ids': ['e1'],
          },
        },
        {
          'work': {
            'key': 'about',
            'text': '项目',
            'evidence_ids': ['e1'],
          },
        },
      ]) {
        expect(
          () => ProfileWriter.encodeEntries(
            {'timeline': [], 'profile': profile},
            [
              {
                'evidence_id': 'e1',
                'relation': 'self',
                'created_at': '2026-10-17T00:00:00Z',
              },
            ],
          ),
          throwsStateError,
        );
      }
    });
  });
}
