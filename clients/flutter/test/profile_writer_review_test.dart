import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/context/profile_entries.dart';
import 'package:nova_mobile/context/profile_observation_checkpoint.dart';
import 'package:nova_mobile/context/profile_writer.dart';

final _now = DateTime.utc(2026, 10, 20, 4);
final _today = _now.toLocal().toIso8601String().substring(0, 10);

Map<String, dynamic> _record(
  String id, {
  String relation = 'self',
  String text = '本人推进示例项目的接口整理',
  int minute = 0,
}) => {
  'evidence_id': id,
  'chat': 'c1',
  'relation': relation,
  'created_at': DateTime.utc(2026, 10, 19, 8, minute).toIso8601String(),
  'text': text,
};

List<Map<String, dynamic>> _decode(String encoded) =>
    (jsonDecode(encoded) as List).cast<Map<String, dynamic>>();

Map<String, dynamic>? _section(List<Map<String, dynamic>> entries, String key) {
  for (final entry in entries) {
    if (entry['key'] == key) return entry;
  }
  return null;
}

Map<String, dynamic> _item(
  String section,
  String name, {
  List<String> refs = const ['e1'],
  String? id,
  bool stale = false,
}) => {
  'id': id ?? profileItemBaseId(section, name),
  if (section == 'work') ...{'title': name, 'text': '本人整理'},
  if (section == 'interests') ...{'label': name, 'detail': ''},
  if (section == 'keywords') 'text': name,
  'refs': refs,
  'added_at': '2026-10-02T00:00:00.000Z',
  if (stale) 'stale': true,
};

Map<String, dynamic> _entry(String section, List<Map<String, dynamic>> items) =>
    {'key': section, 'kind': 'profile', 'items': items};

/// Echoes every input item back under its own id (a faithful compaction).
Map<String, dynamic> _echo(Map<String, dynamic> input, {String about = ''}) => {
  'about': about,
  for (final section in profileItemSections.keys)
    section: [
      for (final item in input[section] as List)
        {
          ...Map<String, dynamic>.from(item as Map)
            ..remove('id')
            ..remove('added_at'),
          'from': [item['id']],
        },
    ],
};

const _quiet = {'compacted_on': '2026-10-20', 'appended_since_compaction': 0};

void main() {
  group('prior profile verification', () {
    test(
      'a stale item is not sent to the model, is not republished and may be observed again',
      () async {
        final inputs = <String, Map<String, dynamic>>{};
        final writer = ProfileWriter(
          now: () => _now,
          complete: (stage, _, input) async {
            inputs[stage] = input;
            if (stage == 'observations') {
              return {
                'keywords': [
                  {
                    'text': '已删除',
                    'refs': ['e1'],
                  },
                ],
              };
            }
            return _echo(input);
          },
        );
        final staleId = profileItemBaseId('keywords', '已删除');
        final entries = _decode(
          await writer.generate(
            [_record('e1')],
            priorProfile: [
              _entry('keywords', [
                _item('keywords', '接口'),
                // A source of this item was deleted or edited.
                _item('keywords', '已删除', stale: true),
              ]),
            ],
            priorProfileState: {
              ..._quiet,
              'seen_ids': [staleId],
            },
            forceCompaction: true,
          ),
        );
        expect(inputs['observations']!['existing'], ['接口']);
        expect(
          [
            for (final item in inputs['profile_compact']!['keywords'])
              item['text'],
          ],
          ['已删除', '接口'],
        );
        // The re-observed item is new evidence, not the stale copy.
        final keywords = _section(entries, 'keywords')!['items'] as List;
        final readded = keywords.singleWhere((i) => i['text'] == '已删除');
        expect(readded['added_at'], _now.toIso8601String());
      },
    );

    test('an item citing an unreadable message is dropped whole', () async {
      final writer = ProfileWriter(
        now: () => _now,
        complete: (stage, _, _) async => {'work': []},
      );
      final entries = _decode(
        await writer.generate(
          [_record('e1')],
          priorProfile: [
            _entry('keywords', [
              _item('keywords', '接口'),
              _item('keywords', '混合', refs: ['gone', 'e1']),
            ]),
          ],
          priorProfileState: _quiet,
        ),
      );
      expect(
        [for (final i in _section(entries, 'keywords')!['items']) i['text']],
        ['接口'],
      );
    });

    test(
      'a verified about keeps its own references instead of the sections',
      () async {
        final writer = ProfileWriter(
          now: () => _now,
          complete: (stage, _, _) async => {'work': []},
        );
        final entries = _decode(
          await writer.generate(
            [_record('e1'), _record('e2', minute: 1)],
            priorProfile: [
              {
                'key': 'about',
                'kind': 'profile',
                'text': '本人推进示例项目。',
                'evidence_ids': ['e1'],
              },
              _entry('keywords', [
                _item('keywords', '接口', refs: ['e2']),
              ]),
            ],
            priorProfileState: _quiet,
          ),
        );
        expect(_section(entries, 'about')!['evidence_ids'], ['e1']);
      },
    );

    test(
      'a stale about is never sent to the model and is regenerated',
      () async {
        final inputs = <String, Map<String, dynamic>>{};
        final writer = ProfileWriter(
          now: () => _now,
          complete: (stage, _, input) async {
            inputs[stage] = input;
            if (stage == 'observations') return {'work': []};
            return _echo(input, about: '本人关注接口。');
          },
        );
        final entries = _decode(
          await writer.generate(
            [_record('e1')],
            priorProfile: [
              {
                'key': 'about',
                'kind': 'profile',
                'text': '来自已删除聊天的概况。',
                'evidence_ids': ['e1'],
                'stale': true,
              },
              _entry('keywords', [_item('keywords', '接口')]),
            ],
            // Compacted today: only the stale about makes compaction due.
            priorProfileState: _quiet,
          ),
        );
        expect(inputs['profile_compact']!['about'], '');
        expect(jsonEncode(inputs), isNot(contains('已删除聊天')));
        expect(_section(entries, 'about')!['text'], '本人关注接口。');
      },
    );
  });

  group('compaction response validation', () {
    final work = [for (var i = 0; i < 13; i++) _item('work', '事项$i')];
    Future<(List<Map<String, dynamic>>, ProfileWriter)> run(
      Map<String, dynamic> Function(Map<String, dynamic>) response, {
      List<Map<String, dynamic>>? prior,
    }) async {
      final writer = ProfileWriter(
        now: () => _now,
        complete: (stage, _, input) async =>
            stage == 'observations' ? {'work': []} : response(input),
      );
      final entries = _decode(
        await writer.generate(
          [_record('e1')],
          priorProfile:
              prior ??
              [
                _entry('work', work),
                _entry('keywords', [_item('keywords', '接口')]),
              ],
          priorProfileState: {
            'compacted_on': '2026-10-18',
            'appended_since_compaction': 4,
          },
        ),
      );
      return (entries, writer);
    }

    test('an empty object keeps every section and stays due', () async {
      final (entries, writer) = await run((_) => {});
      expect(_section(entries, 'work')!['items'], hasLength(13));
      expect(writer.coverage['profile_compaction_failed'], 1);
      expect(writer.profileState!['compacted_on'], '2026-10-18');
      expect(writer.profileState!['appended_since_compaction'], 4);
      expect(writer.profileState!['compaction_failures'], 1);
    });

    test(
      'a section citing another section or an unknown id keeps its input',
      () async {
        final (entries, writer) = await run(
          (input) => {
            'about': '本人推进多个事项。',
            'work': [
              {
                'title': '合并事项',
                'text': '本人整理',
                // A keyword id is not a work source.
                'from': [(input['keywords'] as List).single['id']],
              },
            ],
            'keywords': [
              {
                'text': '接口',
                'from': ['k_unknown'],
              },
            ],
          },
        );
        expect(_section(entries, 'work')!['items'], hasLength(13));
        expect(
          [for (final i in _section(entries, 'keywords')!['items']) i['text']],
          ['接口'],
        );
        expect(writer.profileState!['compacted_on'], '2026-10-18');
      },
    );

    test('one failed section does not discard a valid one', () async {
      final (entries, writer) = await run(
        (input) => {
          'about': '本人推进多个事项。',
          'work': [
            {
              'title': '合并事项',
              'text': '本人整理',
              'from': [for (final item in input['work'] as List) item['id']],
            },
          ],
          'keywords': 'not a list',
        },
      );
      expect(_section(entries, 'work')!['items'], hasLength(1));
      expect(_section(entries, 'keywords')!['items'], hasLength(1));
      // Not a complete compaction: it is still due.
      expect(writer.profileState!['compacted_on'], '2026-10-18');
      expect(writer.coverage['profile_compaction_failed'], 1);
    });

    test('an empty input section may be omitted', () async {
      final (entries, writer) = await run(
        (input) => _echo(input, about: '本人关注接口。')..remove('interests'),
        prior: [
          _entry('keywords', [_item('keywords', '接口')]),
        ],
      );
      expect(_section(entries, 'keywords')!['items'], hasLength(1));
      expect(writer.profileState!['compacted_on'], _today);
      expect(writer.profileState!['appended_since_compaction'], 0);
    });

    test(
      'a merged item keeps the id of the source it is named after',
      () async {
        final (entries, _) = await run(
          (input) => {
            'about': '本人推进多个事项。',
            'work': [
              {
                'title': '事项0',
                'text': '合并后的说明',
                'from': [for (final item in input['work'] as List) item['id']],
              },
            ],
            'keywords': [
              {
                'text': '接口',
                'from': [(input['keywords'] as List).single['id']],
              },
            ],
          },
          prior: [
            _entry('work', [
              _item('work', '事项0', id: 'w_legacy000000'),
              _item('work', '事项1'),
            ]),
            _entry('keywords', [_item('keywords', '接口')]),
          ],
        );
        // `added_at` is when an item first entered the profile; a merge keeps
        // the earliest.
        expect(_section(entries, 'work')!['items'], [
          {
            'id': 'w_legacy000000',
            'title': '事项0',
            'text': '合并后的说明',
            'refs': ['e1'],
            'added_at': '2026-10-02T00:00:00.000Z',
          },
        ]);
      },
    );
  });

  group('compaction failures', () {
    Future<ProfileWriter> fail(
      Object error, {
      Map<String, dynamic>? state,
    }) async {
      final writer = ProfileWriter(
        now: () => _now,
        complete: (stage, _, _) async {
          if (stage == 'observations') {
            return {
              'work': [
                {
                  'title': '新事项',
                  'text': '本人整理',
                  'refs': ['e1'],
                },
              ],
            };
          }
          throw error;
        },
      );
      await writer.generate([_record('e1')], priorProfileState: state);
      return writer;
    }

    for (final error in [
      const AgentFailure('model_timeout'),
      const AgentFailure('model_stream_interrupted'),
      const ModelRequestFailure('server_error', status: 503),
      const ModelRequestFailure('rate_limited', status: 429),
    ]) {
      test(
        'a transient model failure ($error) keeps the appended items',
        () async {
          final published = <String>[];
          final writer = ProfileWriter(
            now: () => _now,
            onProfilePublish: (entries, _) async => published.add(entries),
            complete: (stage, _, _) async {
              if (stage == 'observations') {
                return {
                  'work': [
                    {
                      'title': '新事项',
                      'text': '本人整理',
                      'refs': ['e1'],
                    },
                  ],
                };
              }
              throw error;
            },
          );
          final entries = _decode(await writer.generate([_record('e1')]));
          expect(_section(entries, 'work')!['items'], hasLength(1));
          // Once when the batch's item was appended, once at the end.
          expect(published, hasLength(2));
          expect(writer.coverage['profile_compaction_failed'], 1);
          expect(writer.profileState!['appended_since_compaction'], 1);
        },
      );
    }

    for (final error in [
      const AgentFailure('cancelled'),
      const ModelRequestFailure('unauthorized', status: 401),
      StateError('authorization_changed'),
    ]) {
      test('$error still stops the run', () async {
        await expectLater(fail(error), throwsA(anything));
      });
    }

    test('repeated failures back off until the next day', () async {
      var calls = 0;
      Future<ProfileWriter> run(
        Map<String, dynamic> state, {
        bool force = false,
      }) async {
        final writer = ProfileWriter(
          now: () => _now,
          complete: (stage, _, _) async {
            if (stage == 'observations') return {'work': []};
            calls++;
            throw const AgentFailure('model_timeout');
          },
        );
        await writer.generate(
          [_record('e1')],
          priorProfile: [
            _entry('keywords', [_item('keywords', '接口')]),
          ],
          priorProfileState: state,
          forceCompaction: force,
        );
        return writer;
      }

      final due = {'appended_since_compaction': 2};
      var writer = await run({
        ...due,
        'compaction_failures': 2,
        'compaction_failed_on': _today,
      });
      expect(calls, 1);
      expect(writer.profileState!['compaction_failures'], 3);
      // Third failure today: wait.
      await run(writer.profileState!);
      expect(calls, 1);
      expect(ProfileWriter.compactionDue(writer.profileState, _today), isFalse);
      // An explicit retry still tries.
      await run(writer.profileState!, force: true);
      expect(calls, 2);
      // A new day tries again.
      expect(
        ProfileWriter.compactionDue(writer.profileState, '2026-10-21'),
        isTrue,
      );
    });
  });

  group('replay deduplication', () {
    test(
      'a compacted-away candidate stays out while it can be replayed, past 2000 marks',
      () async {
        final removed = profileItemBaseId('keywords', '旧词');
        final state = {
          ..._quiet,
          'seen_ids': [
            removed,
            for (var i = 0; i < 2100; i++) 'k_${i.toString().padLeft(12, '0')}',
          ],
        };
        ProfileWriter writer() => ProfileWriter(
          now: () => _now,
          complete: (stage, _, _) async => {'work': []},
          // The checkpoint still holds the candidate compaction removed.
          loadReusableObservations: (records) async => ProfileObservationReuse(
            {'e1'},
            [
              {
                'section': 'keywords',
                'text': '旧词',
                'refs': ['e1'],
              },
            ],
          ),
        );
        final first = writer();
        await first.generate(
          [_record('e1')],
          priorProfile: [
            _entry('keywords', [_item('keywords', '接口')]),
          ],
          priorProfileState: state,
        );
        expect(first.coverage['profile_appended_items'], 0);
        expect(first.profileState!['seen_ids'], contains(removed));
        final second = writer();
        await second.generate(
          [_record('e1')],
          priorProfile: [
            _entry('keywords', [_item('keywords', '接口')]),
          ],
          priorProfileState: first.profileState,
        );
        expect(second.coverage['profile_appended_items'], 0);
      },
    );

    test('more than 2000 replayable candidates keep every mark', () async {
      final words = [for (var i = 0; i < 2100; i++) '旧词$i'];
      final marks = [for (final w in words) profileItemBaseId('keywords', w)];
      ProfileWriter writer() => ProfileWriter(
        now: () => _now,
        complete: (stage, _, _) async => {'work': []},
        loadReusableObservations: (records) async => ProfileObservationReuse(
          {'e1'},
          [
            for (final word in words)
              {
                'section': 'keywords',
                'text': word,
                'refs': ['e1'],
              },
          ],
        ),
      );
      var state = <String, dynamic>{
        ..._quiet,
        // Older marks of candidates that can no longer be replayed come first.
        'seen_ids': [
          for (var i = 0; i < 50; i++) 'k_${i.toString().padLeft(12, '0')}',
          ...marks,
        ],
      };
      for (var run = 0; run < 2; run++) {
        final next = writer();
        await next.generate(
          [_record('e1')],
          priorProfile: [
            _entry('keywords', [_item('keywords', '接口')]),
          ],
          priorProfileState: state,
        );
        expect(next.coverage['profile_appended_items'], 0);
        state = next.profileState!;
        expect(state['seen_ids'], marks);
      }
    });

    test('symbols inside a word keep items apart', () async {
      final writer = ProfileWriter(
        now: () => _now,
        complete: (stage, _, input) async => stage == 'observations'
            ? {
                'keywords': [
                  for (final word in ['C++', 'C#', '.NET', 'c++'])
                    {
                      'text': word,
                      'refs': ['e1'],
                    },
                ],
              }
            : _echo(input),
      );
      final entries = _decode(
        await writer.generate([
          _record('e1', text: '本人用C++、C#和.NET开发'),
        ], priorProfileState: _quiet),
      );
      expect(
        [for (final i in _section(entries, 'keywords')!['items']) i['text']],
        ['C++', 'C#', '.NET'],
      );
    });

    test(
      'a digest collision gets its own id; a legacy id is kept by name',
      () async {
        final writer = ProfileWriter(
          now: () => _now,
          complete: (stage, _, input) async => {
            'keywords': [
              for (final word in ['新词', '接口'])
                {
                  'text': word,
                  'refs': ['e1'],
                },
            ],
          },
        );
        final entries = _decode(
          await writer.generate(
            [_record('e1')],
            priorProfile: [
              _entry('keywords', [
                // Stored under the id a different name now hashes to.
                _item(
                  'keywords',
                  '旧词',
                  id: profileItemBaseId('keywords', '新词'),
                ),
                _item('keywords', '接口', id: 'k_legacy000000'),
              ]),
            ],
            priorProfileState: _quiet,
          ),
        );
        final items = _section(entries, 'keywords')!['items'] as List;
        expect([for (final i in items) i['text']], ['旧词', '接口', '新词']);
        expect(items[1]['id'], 'k_legacy000000');
        expect(items[2]['id'], '${profileItemBaseId('keywords', '新词')}-2');
      },
    );
  });

  group('observation responses', () {
    final messages = [_record('e1')];
    test('an empty or null response is malformed, not "no candidates"', () {
      for (final bad in [
        <String, dynamic>{},
        {'work': null},
        {'work': [], 'keywords': null},
      ]) {
        expect(
          ProfileWriter.batchCandidates(bad, messages).error,
          'invalid_profile_observations',
          reason: jsonEncode(bad),
        );
      }
      final empty = ProfileWriter.batchCandidates({
        'work': [],
        'interests': [],
        'keywords': [],
      }, messages);
      expect(empty.error, isNull);
      expect(empty.items, isEmpty);
    });

    test('a malformed batch is not checkpointed', () async {
      final saved = <List>[];
      final writer = ProfileWriter(
        now: () => _now,
        complete: (stage, _, _) async => {},
        saveValidatedBatch: (messages, facts) async => saved.add(facts),
      );
      await expectLater(writer.generate([_record('e1')]), throwsStateError);
      expect(saved, isEmpty);
      expect(writer.incompleteBatches, 1);
      expect(writer.validatedObservationRecordCount, 0);
    });
  });

  test('a role never becomes a management ability, now or on replay', () async {
    final records = [
      _record('role', text: '我是图书管理员。'),
      _record('catalog', text: '今天完成了目录检索功能开发。', minute: 1),
    ];
    final candidates = {
      'keywords': [
        {
          'text': '图书管理员',
          'refs': ['role'],
        },
        // An overreaching inference from a single job title.
        {
          'text': '善于管理团队',
          'refs': ['role'],
        },
      ],
    };
    String? observationPrompt;
    ProfileWriter writer() => ProfileWriter(
      now: () => _now,
      complete: (stage, instructions, input) async {
        if (stage == 'observations') {
          observationPrompt = instructions;
          return candidates;
        }
        expect(instructions, contains('不从职位'));
        // A compaction that follows the rules keeps the grounded role only.
        return {
          'about': '本人是图书管理员。',
          'keywords': [
            for (final item in input['keywords'] as List)
              if (item['text'] == '图书管理员')
                {
                  'text': item['text'],
                  'from': [item['id']],
                },
          ],
        };
      },
    );
    final first = writer();
    final once = await first.generate(records);
    expect(observationPrompt, contains('不从职位'));
    expect(once, isNot(contains('管理团队')));
    expect(once, contains('图书管理员'));
    // Replaying the same candidates does not bring the inference back.
    final second = writer();
    final twice = await second.generate(
      records,
      priorProfile: _decode(once),
      priorProfileState: {...first.profileState!, 'compacted_on': _today},
    );
    expect(twice, isNot(contains('管理团队')));
    expect(twice, contains('图书管理员'));
  });
}
