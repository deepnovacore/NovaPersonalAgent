import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_writer.dart'
    show ProfileResponseFormatFailure;
import 'package:nova_mobile/context/timeline_groups.dart';
import 'package:nova_mobile/context/timeline_pipeline.dart';
import 'package:nova_mobile/context/profile_agent.dart';

void main() {
  for (final finalValid in [true, false]) {
    test(
      'writing repairs distinct validation failures within a hard cap: $finalValid',
      () async {
        final data = fixture(1);
        var compose = 0;
        final pipeline = TimelinePipeline(
          cacheScope: 'distinct-repair',
          authorize: () async {},
          complete: (stage, instructions, input) async {
            final response = await normalComplete(stage, instructions, input);
            if (stage == 'timeline_compose') {
              compose++;
              final brief = response['timeline'][0]['brief'] as Map;
              if (compose == 1) {
                brief['facts'] = List.generate(
                  4,
                  (_) => Map.of((brief['facts'] as List).single as Map),
                );
              } else if (compose == 2) {
                expect(input['validation_detail']['reason'], 'facts_too_many');
                brief['title'] = '与p99完成核验';
              } else {
                expect(input['validation_detail']['reason'], 'internal_alias');
                // A bad quote is only dropped; a fact citing no evidence of
                // this input is still a distinct failure past the cap.
                if (!finalValid) brief['facts'][0]['ref'] = 'missing';
              }
            }
            return response;
          },
        );
        final run = pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        );
        if (finalValid) {
          expect(jsonDecode((await run).entries), isNotEmpty);
        } else {
          await expectLater(
            run,
            throwsA(isA<TimelinePipelineValidationFailure>()),
          );
        }
        expect(compose, 3);
        expect(pipeline.coverage['timeline_repair_requests'], 2);
      },
    );
  }

  test('every Timeline stage supplies the JSON mode prompt contract', () async {
    final data = screeningFixture(2);
    final stages = <String>{};
    final pipeline = TimelinePipeline(
      maxWritingRecords: 2,
      cacheScope: 'json-contract',
      authorize: () async {},
      complete: (stage, instructions, input) async {
        stages.add(stage);
        expect(instructions.toLowerCase(), contains('json'), reason: stage);
        return normalComplete(stage, instructions, input);
      },
    );
    await pipeline.generate(
      data.observations,
      data.records,
      now: DateTime(2026, 10, 30),
      historyComplete: true,
    );
    expect(
      stages,
      containsAll([
        'timeline_select',
        'timeline_reconcile',
        'timeline_compose',
        'timeline_review',
      ]),
    );
  });
  for (final invalid in ['', 'not-json', '42']) {
    test(
      'pipeline repairs model JSON once and settles each completion: $invalid',
      () async {
        final data = screeningFixture(1);
        var calls = 0, settled = 0;
        final pipeline = TimelinePipeline(
          maxWritingRecords: 1,
          cacheScope: 'format-repair',
          authorize: () async {},
          complete: (stage, instructions, input) async {
            if (stage == 'timeline_select') {
              calls++;
              if (calls == 1) {
                return decodeCompletedProfileResponse(
                  invalid,
                  validate: () async {},
                  settleUsage: () async {
                    settled++;
                  },
                );
              }
              expect(input['validation_detail']['reason'], 'invalid_json');
              expect(instructions, contains('JSON'));
            }
            if (stage == 'timeline_compose' || stage == 'timeline_review') {
              for (final cap in [
                'title≤96',
                'status_label≤18',
                'facts.text≤160',
                'quote≤600',
                'why_now≤160',
                'next_steps.title≤40',
                'next_steps.detail≤100',
                'uncertainty≤160',
              ]) {
                expect(instructions, contains(cap));
              }
              expect(instructions, contains('next_steps可为空，至多1项'));
              expect(instructions, contains('next_steps与正文不输出文件路径'));
            }
            final response = await normalComplete(stage, instructions, input);
            return decodeCompletedProfileResponse(
              jsonEncode(response),
              validate: () async {},
              settleUsage: () async {
                settled++;
              },
            );
          },
        );
        await pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        );
        expect(calls, 2);
        expect(pipeline.coverage['timeline_repair_requests'], 1);
        expect(settled, 4);
      },
    );
  }
  test(
    'a second malformed model JSON stops after one bounded repair',
    () async {
      final data = screeningFixture(1);
      var calls = 0, settled = 0;
      final pipeline = TimelinePipeline(
        maxWritingRecords: 1,
        cacheScope: 'format-terminal',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          calls++;
          return decodeCompletedProfileResponse(
            '',
            validate: () async {},
            settleUsage: () async {
              settled++;
            },
          );
        },
      );
      await expectLater(
        pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        ),
        throwsA(isA<TimelinePipelineValidationFailure>()),
      );
      expect(calls, 2);
      expect(settled, 2);
    },
  );
  pipelineIntegrationTests();
  pipelineScopeTests();
  pipelineTitleRepairTests();
  reconcileRepairTests();
  reconcileTooLargeTests();
  reconcileUnreadableRepairTests();
  hostFallbackTests();
  test(
    'all 624 complete observations retain their global indices across batches',
    () {
      final index = List.generate(
        624,
        (i) => <String, dynamic>{
          'index': i,
          'text': '完整中文观察$i${'甲' * 100}',
          'from': '2026-01-01',
          'to': '2026-10-19',
          'relations': ['self'],
          'groups': ['c1'],
        },
      );
      final batches = timelineSelectionBatches(index);
      expect(batches.expand((b) => b).toList(), index);
      expect(batches.length, greaterThan(1));
      for (final batch in batches) {
        expect(batch.length, lessThanOrEqualTo(80));
        expect(jsonEncode(batch).length, lessThanOrEqualTo(16000));
        expect(utf8.encode(jsonEncode(batch)).length, lessThanOrEqualTo(48000));
      }
    },
  );
  test('screening batches repeat when the window slides a day', () {
    Map<String, dynamic> row(int i) => {
      'key': i,
      'group': 'c${i % 5}',
      'at': DateTime.utc(2026, 10, 1 + i ~/ 40, 9, i % 40).toIso8601String(),
      'text': '消息$i${'甲' * 200}',
    };
    final before = timelineSelectionBatches(
      [for (var i = 0; i < 14 * 40; i++) row(i)],
      maxCharacters: 48000,
      maxBytes: 160000,
    );
    // The oldest day leaves, a new message arrives; positions in the window
    // all move, so batches are compared by their records' text.
    final after = timelineSelectionBatches(
      [for (var i = 40; i < 14 * 40 + 1; i++) row(i)],
      maxCharacters: 48000,
      maxBytes: 160000,
    );
    String text(List<Map<String, dynamic>> batch) =>
        batch.map((row) => row['text']).join('|');
    final earlier = before.map(text).toSet();
    expect(after.where((batch) => !earlier.contains(text(batch))).length, 1);
    for (final batch in before) {
      expect(
        batch.map((row) => (row['at'] as String).substring(0, 10)).toSet(),
        hasLength(1),
      );
    }
  });
  test(
    'writing capacity applies per batch; a giant topic keeps its newest part',
    () {
      final records = List.generate(
        260,
        (i) => <String, dynamic>{
          'evidence_id': 'e$i',
          'text': '完整原文$i',
          'created_at': DateTime.utc(
            2026,
            10,
            1,
          ).add(Duration(minutes: i)).toIso8601String(),
        },
      );
      final topics = [
        TimelinePipelineTopic('甲', [0], [for (var i = 0; i < 100; i++) 'e$i']),
        TimelinePipelineTopic(
          '乙',
          [1],
          [for (var i = 100; i < 200; i++) 'e$i'],
        ),
        TimelinePipelineTopic(
          '过大事项',
          [2],
          [for (var i = 0; i < 260; i++) 'e$i'],
        ),
      ];
      final plan = timelineWritingPlan(topics, records);
      expect(plan.batches.length, 3);
      expect(plan.batches.take(2).expand((b) => b).toList(), topics.take(2));
      expect(plan.deferred, isEmpty);
      expect(plan.batches.first.single.refs.length, 100);
      expect(plan.batches[1].single.refs.length, 100);
      // Only the newest 120 originals of the giant topic are written, in
      // their original order; the topic is marked truncated.
      final part = plan.batches.last.single;
      expect(part.title, '过大事项');
      expect(part.refs, [for (var i = 140; i < 260; i++) 'e$i']);
      expect(plan.truncated.single, same(part));
      // A record that alone exceeds the budget is the only deferral left.
      final huge = [
        <String, dynamic>{'evidence_id': 'x', 'text': '长' * 50000},
      ];
      final only = timelineWritingPlan([
        TimelinePipelineTopic('单条过大', [0], ['x']),
      ], huge);
      expect(only.batches, isEmpty);
      expect(only.deferred.single.title, '单条过大');
    },
  );
  test('shared background never unions independent writing topics', () {
    final records = [
      for (final id in ['shared', 'a', 'b'])
        <String, dynamic>{'evidence_id': id, 'text': id},
    ];
    final a = TimelinePipelineTopic('甲交付', [0], ['shared', 'a']);
    final b = TimelinePipelineTopic('乙交付', [1], ['shared', 'b']);
    expect(timelineWritingPlan([a, b], records).batches.single, [a, b]);
  });
}

({List<Map<String, dynamic>> records, List<Map<String, dynamic>> observations})
fixture(int count) => (
  records: List.generate(
    count,
    (i) => <String, dynamic>{
      'evidence_id': 'e$i',
      'chat': 'c1',
      'author': {'key': 'self', 'kind': 'person', 'is_user': true},
      'local_date': '2026-10-19',
      'relation': 'self',
      'created_at': '2026-10-19T00:00:00Z',
      'text': '本人完成核验$i',
    },
  ),
  observations: List.generate(
    count,
    (i) => <String, dynamic>{
      'text': '【事】本人完成核验$i',
      'refs': ['e$i'],
    },
  ),
);
// One unselected original puts the input above the test's explicit writing cap.
({List<Map<String, dynamic>> records, List<Map<String, dynamic>> observations})
screeningFixture(int count) {
  final data = fixture(count + 1);
  data.records.last['text'] = '无关背景';
  return data;
}

Map<String, dynamic> written(Map<String, dynamic> input) {
  final originals = {
    for (final r in input['messages'] as List) r['evidence_id']: r,
  };
  return {
    'timeline': [
      for (final topic in input['timeline_topics'] as List)
        for (final ref
            in topic['title'] == '近期独立事项'
                ? topic['evidence_ids'] as List
                : [(topic['evidence_ids'] as List).last])
          (() {
            return {
              'evidence_ids': [ref],
              'time_ref': ref,
              'brief': {
                'kind': 'progress',
                'category': '进展',
                'title': topic['title'],
                'status_label': '已核验',
                'facts': [
                  {
                    'text': originals[ref]['text'],
                    'ref': ref,
                    'quote': originals[ref]['text'],
                  },
                ],
                'why_now': '本人关注的核验结果已经明确。',
                'next_steps': [],
                'uncertainty': '',
                'temporal': {'kind': 'unknown', 'dates': []},
              },
            };
          })(),
    ],
  };
}

Future<Map<String, dynamic>> normalComplete(
  String stage,
  String _,
  Map<String, dynamic> input,
) async {
  if (stage == 'timeline_select') {
    final rows = (input['records'] as List)
        .where((r) => r['text'] != '无关背景')
        .toList();
    final middle = (rows.length / 2).ceil();
    return {
      'topics': [
        {
          'title': '甲交付核验',
          'observation_indices': rows
              .take(middle)
              .map((r) => r['key'])
              .toList(),
        },
        if (rows.length > middle)
          {
            'title': '乙交付核验',
            'observation_indices': rows
                .skip(middle)
                .map((r) => r['key'])
                .toList(),
          },
      ],
    };
  }
  if (stage == 'timeline_reconcile') {
    final topics = input['topics'] as List;
    return {
      'new_groups': [
        if (topics.length == 4) ...[
          {
            'members': ['n0', 'n2'],
          },
          {
            'members': ['n1'],
          },
          {
            'members': ['n3'],
          },
        ] else
          for (final topic in topics)
            {
              'members': [topic['id']],
            },
      ],
    };
  }
  return written(input);
}

void pipelineIntegrationTests() {
  test(
    '160 originals span writing batches, publish each card as written and resume without paid replay',
    () async {
      final data = fixture(160), cache = <String, Map<String, dynamic>>{};
      final requests = <String>[];
      final publications = <TimelinePipelineResult>[];
      var pause = true;
      TimelinePipeline create() => TimelinePipeline(
        cacheScope: 'account-source-model-recipe',
        authorize: () async {},
        loadCheckpoint: (key) async => cache[key],
        saveCheckpoint: (key, value, _) async {
          cache[key] = jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
        },
        onPublish: (result) async {
          publications.add(result);
          if (pause) throw StateError('cancelled');
          return null;
        },
        complete: (stage, instructions, input) async {
          requests.add(stage);
          if (stage == 'timeline_compose') {
            final messages = input['messages'] as List;
            expect(messages.length, lessThanOrEqualTo(120));
            expect(
              messages.every(
                (r) =>
                    r['text'] ==
                    data.records[int.parse(
                      (r['evidence_id'] as String).substring(1),
                    )]['text'],
              ),
              true,
            );
            if (messages.any((r) => r['evidence_id'] == 'e0')) {
              expect(messages.any((r) => r['evidence_id'] == 'e119'), true);
            }
          }
          return normalComplete(stage, instructions, input);
        },
      );
      await expectLater(
        create().generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        ),
        throwsStateError,
      );
      expect(requests, [
        'timeline_select',
        'timeline_select',
        'timeline_reconcile',
        'timeline_compose',
      ]);
      // The first card is published as soon as it is written, before its
      // batch is reviewed.
      expect(publications.single.completedBatches, 0);
      expect(publications.single.pendingBatches, 2);
      expect(publications.single.partial, true);
      // With the 07 size cap (rolling grouping on) the first batch holds one
      // 80-original topic; without it, the 120-original merge the reply asks.
      expect(
        publications.single.coverage['final_original_records'],
        timelineRollingReconcile ? 80 : 120,
      );
      pause = false;
      final result = await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      // Screening and reconciliation replay from the checkpoint; the
      // interrupted writing batch and the next one are written and reviewed.
      // Four groups now (the capped merge stays apart), so one more batch.
      expect(result.coverage['final_original_records'], 160);
      expect(result.coverage['timeline_cached_stages'], 3);
      expect(result.completedBatches, result.totalBatches);
      expect(result.pendingBatches, 0);
      expect(result.partial, false);
      // One card per group: four groups with the size cap, three without.
      final groupsWritten = timelineRollingReconcile ? 4 : 3;
      expect((jsonDecode(result.entries) as List).length, groupsWritten);
      expect(
        (jsonDecode(result.entries) as List)
            .map((e) => e['key'])
            .toSet()
            .length,
        groupsWritten,
      );
    },
  );
  test(
    'cached output is reauthorized and corrupted quotes cannot reach publication',
    () async {
      final data = fixture(2), cache = <String, Map<String, dynamic>>{};
      var denied = false, calls = 0, published = 0;
      TimelinePipeline create() => TimelinePipeline(
        cacheScope: 'scope',
        authorize: () async {
          if (denied) throw StateError('authorization_changed');
        },
        loadCheckpoint: (key) async => cache[key],
        saveCheckpoint: (key, value, _) async {
          cache[key] = value;
        },
        onPublish: (_) async {
          published++;
          return null;
        },
        complete: (stage, instructions, input) async {
          calls++;
          return normalComplete(stage, instructions, input);
        },
      );
      await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: false,
      );
      final previousCalls = calls, previousPublications = published;
      denied = true;
      await expectLater(
        create().generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: false,
        ),
        throwsStateError,
      );
      expect(calls, previousCalls);
      expect(published, previousPublications);
      denied = false;
      // The reviewed output is the last stage; corrupting it needs no rerun.
      final cached = cache.values.lastWhere(
        (v) => (v['response'] as Map).containsKey('timeline'),
      );
      cached['response']['timeline'][0]['brief']['facts'][0]['quote'] =
          'invented';
      // A non-verbatim quote is dropped on replay; the fact and card stay.
      final replay = await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: false,
      );
      expect(calls, previousCalls);
      expect(replay.entries, isNot(contains('invented')));
      final facts =
          (jsonDecode(replay.entries) as List).first['brief']['facts'];
      expect((facts as List).first.containsKey('quote'), isFalse);
    },
  );
  test(
    'an index outside its screening batch is rejected twice, then that batch waits for the next round',
    () async {
      final data = fixture(121);
      var badCalls = 0;
      Object? firstBatch;
      late int outside;
      final pipeline = TimelinePipeline(
        cacheScope: 'scope',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          if (stage != 'timeline_select') {
            return normalComplete(stage, instructions, input);
          }
          // Keys are batch-local; the second batch cites one past its end.
          final records = input['records'] as List;
          firstBatch ??= records.first['text'];
          if (records.first['text'] != firstBatch) {
            badCalls++;
            outside = records.length;
            return {
              'topics': [
                {
                  'title': '错误索引',
                  'observation_indices': [outside],
                },
              ],
            };
          }
          return normalComplete(stage, instructions, input);
        },
      );
      final result = await pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      // The request and its one repair both fail; the batch is left, not the
      // round.
      expect(badCalls, 2);
      expect(result.partial, isTrue);
      expect(result.coverage['timeline_failed_selection_batches'], 1);
      expect(jsonDecode(result.entries), isNotEmpty);
      final diagnostic = pipeline.validationDiagnostics!;
      expect(diagnostic['first']['reason'], 'index_outside_batch');
      expect(diagnostic['last']['reason'], 'index_outside_batch');
      expect(diagnostic['last']['stage'], 'timeline_select');
      expect(diagnostic['last']['invalid_index'], outside);
      expect(diagnostic['last'].keys.toSet(), {
        'stage',
        'reason',
        'path',
        'invalid_index',
      });
      expect(jsonEncode(diagnostic), isNot(contains('错误索引')));
      await pipeline.generate(
        [],
        [],
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(pipeline.validationDiagnostics, isNull);
    },
  );
  test(
    'reconciliation lists only confident merges and preserves unlisted themes with shared refs',
    () async {
      final data = screeningFixture(3),
          cache = <String, Map<String, dynamic>>{};
      final requests = <String>[];
      TimelinePipeline create() => TimelinePipeline(
        maxWritingRecords: 3,
        cacheScope: 'sparse-reconcile',
        authorize: () async {},
        loadCheckpoint: (key) async => cache[key] == null
            ? null
            : jsonDecode(jsonEncode(cache[key])) as Map<String, dynamic>,
        saveCheckpoint: (key, value, _) async {
          cache[key] = jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
        },
        complete: (stage, instructions, input) async {
          requests.add(stage);
          if (stage == 'timeline_select') {
            return {
              'topics': [
                for (var i = 0; i < 3; i++)
                  {
                    'title': '独立事项$i',
                    'observation_indices': i == 2 ? [1, 2] : [i],
                  },
              ],
            };
          }
          if (stage == 'timeline_reconcile') {
            return {
              'new_groups': [
                {
                  'members': ['n0', 'n1'],
                },
              ],
            };
          }
          // The caller's historyComplete=false reaches the writer unchanged.
          expect(input['history_complete'], false);
          expect(
            (input['timeline_topics'] as List)
                .map((t) => t['evidence_ids'])
                .toList(),
            [
              ['e0', 'e1'],
              ['e1', 'e2'],
            ],
          );
          expect(input['timeline_topics'][1]['title'], '独立事项2');
          return normalComplete(stage, instructions, input);
        },
      );
      final first = await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: false,
      );
      expect(first.coverage['timeline_reconcile_unlisted_topics'], 1);
      expect(first.coverage['timeline_selected_topics'], 2);
      expect(first.coverage['timeline_repair_requests'], 0);
      expect(requests.where((s) => s == 'timeline_reconcile').length, 1);
      final prior = requests.length;
      final replay = await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: false,
      );
      expect(requests.length, prior);
      expect(replay.coverage['timeline_reconcile_unlisted_topics'], 1);
      expect(replay.entries, first.entries);
    },
  );
  test(
    'empty reconciliation preserves all 239 candidates in deterministic writing order',
    () async {
      final data = fixture(239);
      final written = <String>[];
      var reconciliations = 0;
      final pipeline = TimelinePipeline(
        cacheScope: 'all-singletons',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          if (stage == 'timeline_select') {
            return {
              'topics': [
                for (final row in input['records'] as List)
                  {
                    'title': '独立事项${row['key']}',
                    'observation_indices': [row['key']],
                  },
              ],
            };
          }
          if (stage == 'timeline_reconcile') {
            reconciliations++;
            return {'new_groups': []};
          }
          if (stage == 'timeline_compose') {
            written.addAll(
              (input['timeline_topics'] as List)
                  .expand((t) => t['evidence_ids'] as List)
                  .cast<String>(),
            );
          }
          return normalComplete(stage, instructions, input);
        },
      );
      final result = await pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: false,
      );
      // 07 step 2 (paused): 239 topics in one call; rolling would take ten.
      expect(reconciliations, timelineRollingReconcile ? 10 : 1);
      // Changed groups are written in group id order (earliest original's
      // id and date), so the order does not depend on the reply (07).
      expect(
        written,
        List.generate(239, (i) => 'e$i')
          ..sort((a, b) => '$a@'.compareTo('$b@')),
      );
      expect(result.coverage['timeline_reconcile_unlisted_topics'], 239);
      expect(result.coverage['timeline_selected_topics'], 239);
      expect(result.completedBatches, result.totalBatches);
      expect(result.totalBatches, greaterThanOrEqualTo(60));
      expect(result.coverage['timeline_repair_requests'], 0);
    },
  );
  test(
    'a merged group over writing capacity is written from its latest originals, not re-split',
    () async {
      final data = fixture(2);
      var reconciliations = 0;
      final pipeline = TimelinePipeline(
        cacheScope: 'sparse-capacity',
        authorize: () async {},
        maxWritingRecords: 1,
        complete: (stage, instructions, input) async {
          if (stage == 'timeline_select') {
            return normalComplete(stage, instructions, input);
          }
          if (stage == 'timeline_reconcile') {
            // 07: a group only grows, so a long matter outgrowing one writing
            // request is truncated to its latest originals instead of being
            // sent back to the model to split.
            reconciliations++;
            return {
              'new_groups': [
                {
                  'members': ['n0', 'n1'],
                },
              ],
            };
          }
          expect((input['messages'] as List).length, 1);
          expect(input['history_complete'], false);
          return normalComplete(stage, instructions, input);
        },
      );
      final result = await pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(reconciliations, 1);
      expect(result.coverage['timeline_reconcile_unlisted_topics'], 0);
      expect(result.coverage['timeline_truncated_topics'], 1);
      expect(result.completedBatches, 1);
      expect(result.coverage['timeline_repair_requests'], 0);
      expect(result.coverage['timeline_reconcile_host_fallback'], 0);
    },
  );
  for (final members in <List<List<Object?>>>[
    [[]],
    [
      [42],
    ],
    [
      [null],
    ],
    [
      ['n0'],
      ['foreign'],
    ],
    [
      ['n0', 'n00'],
    ],
  ]) {
    test('host fallback discards malformed reconciliation: $members', () async {
      final data = screeningFixture(2);
      var calls = 0;
      final pipeline = TimelinePipeline(
        maxWritingRecords: 2,
        cacheScope: 'scope',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          calls++;
          if (stage == 'timeline_select') {
            return normalComplete(stage, instructions, input);
          }
          if (stage == 'timeline_reconcile') {
            return {
              'new_groups': [
                for (final ids in members) {'members': ids},
              ],
            };
          }
          expect((input['timeline_topics'] as List).length, 2);
          return normalComplete(stage, instructions, input);
        },
      );
      final result = await pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(calls, 5);
      expect(result.coverage['timeline_reconcile_host_fallback'], 1);
      expect(result.coverage['timeline_repair_requests'], 1);
      expect(result.coverage['timeline_reconcile_unlisted_topics'], 2);
    });
  }
  test('a topic listed twice keeps its first place without a repair', () async {
    final data = screeningFixture(2);
    var reconciles = 0;
    final pipeline = TimelinePipeline(
      maxWritingRecords: 2,
      cacheScope: 'scope',
      authorize: () async {},
      complete: (stage, instructions, input) async {
        if (stage == 'timeline_reconcile') {
          reconciles++;
          return {
            'new_groups': [
              {
                'members': ['n0', 'n1'],
              },
              {
                'members': ['n0'],
              },
            ],
          };
        }
        return normalComplete(stage, instructions, input);
      },
    );
    final result = await pipeline.generate(
      data.observations,
      data.records,
      now: DateTime(2026, 10, 30),
      historyComplete: true,
    );
    expect(reconciles, 1);
    expect(result.coverage['timeline_reconcile_repeated_kept_first'], 1);
    expect(result.coverage['timeline_reconcile_host_fallback'], 0);
    expect(result.coverage['timeline_group_count'], 1);
  });
  test(
    'oversized complete topic keeps its newest part after one refinement',
    () async {
      final data = fixture(3);
      final selects = <int>[];
      final written = <Map<String, dynamic>>[];
      final observations = [
        <String, dynamic>{
          'text': '【事】一个不可分割事项',
          'refs': data.records.map((r) => r['evidence_id']).toList(),
        },
      ];
      final pipeline = TimelinePipeline(
        maxWritingRecords: 2,
        cacheScope: 'scope',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          if (stage == 'timeline_select') {
            selects.add(selects.length);
            return {
              'topics': [
                {
                  'title': '完整不可分割事项',
                  'observation_indices': [0, 1, 2],
                },
              ],
            };
          }
          if (stage == 'timeline_compose') written.add(input);
          return normalComplete(stage, instructions, input);
        },
      );
      final result = await pipeline.generate(
        observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(selects.length, 2);
      // The newest two originals are written; the older one is left out and
      // the writer is told the history is incomplete. Nothing is terminal.
      expect(written.single['timeline_topics'].single['evidence_ids'], [
        'e1',
        'e2',
      ]);
      expect(written.single['history_complete'], false);
      expect(result.coverage['timeline_truncated_topics'], 1);
      expect(result.coverage['timeline_deferred_batches'], 0);
      expect(result.coverage['timeline_pending_batches'], 0);
      expect(result.coverage['timeline_completed_batches'], 1);
    },
  );
  test('empty reviewed timeline never invokes publication', () async {
    final data = screeningFixture(1);
    var published = 0;
    final pipeline = TimelinePipeline(
      maxWritingRecords: 1,
      cacheScope: 'scope',
      authorize: () async {},
      onPublish: (_) async {
        published++;
        return null;
      },
      complete: (stage, instructions, input) async {
        if (stage == 'timeline_select') {
          return normalComplete(stage, instructions, input);
        }
        return {'timeline': []};
      },
    );
    final result = await pipeline.generate(
      data.observations,
      data.records,
      now: DateTime(2026, 10, 30),
      historyComplete: true,
    );
    expect(result.entries, '[]');
    expect(published, 0);
    expect(result.partial, false);
  });
  test('timeout and budget failure never trigger contract repair', () async {
    for (final code in [
      'model_timeout',
      'profile_budget_exhausted',
      'authorization_changed',
    ]) {
      final data = fixture(1);
      var calls = 0;
      final pipeline = TimelinePipeline(
        cacheScope: 'scope',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          calls++;
          throw StateError(code);
        },
      );
      await expectLater(
        pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'code', code)),
      );
      expect(calls, 1);
    }
  });
}

void pipelineScopeTests() {
  test(
    'smaller configured writing batches retain every complete theme',
    () async {
      final data = fixture(2);
      var compositionCalls = 0;
      final pipeline = TimelinePipeline(
        cacheScope: 'scope',
        authorize: () async {},
        maxWritingRecords: 1,
        maxWritingCharacters: 1000,
        complete: (stage, instructions, input) async {
          if (stage == 'timeline_compose') {
            compositionCalls++;
            expect((input['messages'] as List).length, 1);
          }
          return normalComplete(stage, instructions, input);
        },
      );
      final result = await pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(result.completedBatches, 2);
      expect(compositionCalls, 2);
      expect(result.coverage['final_original_records'], 2);
      expect(result.partial, false);
    },
  );

  test(
    'changed cache scope never reuses an authorized old-account stage',
    () async {
      final data = screeningFixture(1),
          cache = <String, Map<String, dynamic>>{};
      var calls = 0;
      TimelinePipeline create(String scope) => TimelinePipeline(
        maxWritingRecords: 1,
        cacheScope: scope,
        authorize: () async {},
        loadCheckpoint: (key) async => cache[key],
        saveCheckpoint: (key, value, _) async {
          cache[key] = value;
        },
        complete: (stage, instructions, input) async {
          calls++;
          return normalComplete(stage, instructions, input);
        },
      );
      await create('account-a-source-model').generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(calls, 3);
      await create('account-b-source-model').generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(calls, 6);
    },
  );
  test(
    'authorization revoked by cache read blocks validation and publication',
    () async {
      final data = fixture(1);
      var denied = false, calls = 0, published = 0;
      final pipeline = TimelinePipeline(
        cacheScope: 'scope',
        authorize: () async {
          if (denied) throw StateError('authorization_changed');
        },
        loadCheckpoint: (key) async {
          denied = true;
          return null;
        },
        onPublish: (_) async {
          published++;
          return null;
        },
        complete: (stage, instructions, input) async {
          calls++;
          return normalComplete(stage, instructions, input);
        },
      );
      await expectLater(
        pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        ),
        throwsStateError,
      );
      expect(calls, 0);
      expect(published, 0);
    },
  );
  test(
    'oversized-topic refinement cannot silently drop selected observations',
    () async {
      final data = fixture(3);
      var calls = 0;
      final observations = [
        <String, dynamic>{
          'text': '【事】完整事项',
          'refs': data.records.map((r) => r['evidence_id']).toList(),
        },
      ];
      final pipeline = TimelinePipeline(
        maxWritingRecords: 2,
        cacheScope: 'scope',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          calls++;
          return calls == 1
              ? {
                  'topics': [
                    {
                      'title': '完整事项',
                      'observation_indices': [0, 1, 2],
                    },
                  ],
                }
              : {'topics': []};
        },
      );
      await expectLater(
        pipeline.generate(
          observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        ),
        throwsA(
          isA<TimelinePipelineValidationFailure>().having(
            (e) => e.detail['reason'],
            'reason',
            'refinement_changed_selected_observations',
          ),
        ),
      );
      expect(calls, 2);
      expect(
        pipeline.validationDiagnostics!['first']['reason'],
        'topic_exceeds_writing_capacity',
      );
      expect(
        pipeline.validationDiagnostics!['last']['reason'],
        'refinement_changed_selected_observations',
      );
      expect(
        jsonEncode(pipeline.validationDiagnostics),
        isNot(contains('完整事项')),
      );
    },
  );
}

void pipelineTitleRepairTests() {
  test(
    'routing title redaction preserves themes and safe reusable checkpoints without repair',
    () async {
      final data = screeningFixture(2),
          cache = <String, Map<String, dynamic>>{};
      final calls = <String>[];
      TimelinePipeline create() => TimelinePipeline(
        maxWritingRecords: 2,
        cacheScope: 'safe-routing',
        authorize: () async {},
        loadCheckpoint: (key) async => cache[key] == null
            ? null
            : jsonDecode(jsonEncode(cache[key])) as Map<String, dynamic>,
        saveCheckpoint: (key, value, _) async {
          cache[key] = jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
        },
        complete: (stage, instructions, input) async {
          calls.add(stage);
          expect(jsonEncode(input), isNot(contains('synthetic-private-value')));
          if (stage == 'timeline_select') {
            expect(input.containsKey('previous_response'), false);
            return {
              'topics': [
                {
                  'title': '接口 api_key=synthetic-private-value 已核验',
                  'observation_indices': [0],
                },
                {
                  'title': '另一个独立事项',
                  'observation_indices': [1],
                },
              ],
            };
          }
          if (stage == 'timeline_reconcile') {
            // Only the new topics, by request-local id; never the members.
            expect((input['topics'] as List).map((t) => t['id']).toList(), [
              'n0',
              'n1',
            ]);
            expect(jsonEncode(input), isNot(contains('observation_indices')));
            expect(input['topics'][0]['title'], '接口 [redacted] 已核验');
          }
          return normalComplete(stage, instructions, input);
        },
      );
      final first = await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(calls.where((stage) => stage == 'timeline_select').length, 1);
      expect(first.coverage['timeline_repair_requests'], 0);
      expect((jsonDecode(first.entries) as List).length, 2);
      expect(jsonEncode(cache), isNot(contains('synthetic-private-value')));
      final count = calls.length;
      final second = await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(calls.length, count);
      expect(second.coverage['timeline_cached_stages'], 4);
      // Even a legacy cache title must be made safe before routing it downstream.
      final selectionKey = cache.keys.firstWhere(
        (key) => cache[key]!['response']['topics'] is List,
      );
      cache[selectionKey]!['response']['topics'][0]['title'] =
          '接口 api_key=synthetic-private-value 已核验';
      cache.removeWhere((key, _) => key != selectionKey);
      await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(calls.where((stage) => stage == 'timeline_select').length, 1);
      expect(
        jsonEncode(
          cache.entries
              .where((entry) => entry.key != selectionKey)
              .map((entry) => entry.value)
              .toList(),
        ),
        isNot(contains('synthetic-private-value')),
      );
    },
  );
  for (final invalid in <String, Object>{
    'index_not_integer': '0',
    'topic_title_type': {'token': 'synthetic-private-value'},
    'topic_title_too_long': 'token=synthetic-private-value ${'甲' * 161}',
  }.entries) {
    test(
      'routing repair redacts titles without hiding ${invalid.key}',
      () async {
        final data = screeningFixture(2);
        var selections = 0;
        final pipeline = TimelinePipeline(
          maxWritingRecords: 2,
          cacheScope: 'safe-repair',
          authorize: () async {},
          complete: (stage, instructions, input) async {
            if (stage != 'timeline_select') {
              return normalComplete(stage, instructions, input);
            }
            selections++;
            if (selections == 1) {
              return {
                'topics': [
                  {
                    'title': invalid.key == 'index_not_integer'
                        ? 'token=synthetic-private-value'
                        : invalid.value,
                    'observation_indices': [
                      invalid.key == 'index_not_integer' ? invalid.value : 0,
                    ],
                  },
                  {
                    'title': '接口 api_key=synthetic-private-value 已核验',
                    'observation_indices': [1],
                  },
                ],
              };
            }
            expect(input['validation_detail']['reason'], invalid.key);
            expect(
              jsonEncode(input['previous_response']),
              isNot(contains('synthetic-private-value')),
            );
            expect(
              input['previous_response']['topics'][1]['observation_indices'],
              [1],
            );
            return {
              'topics': [
                {
                  'title': '甲事项',
                  'observation_indices': [0],
                },
                {
                  'title': '乙事项',
                  'observation_indices': [1],
                },
              ],
            };
          },
        );
        final result = await pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        );
        expect(selections, 2);
        expect((jsonDecode(result.entries) as List).length, 2);
      },
    );
  }
  test(
    'routing title expansion trims checkpoint titles before cache replay',
    () async {
      final data = screeningFixture(1),
          cache = <String, Map<String, dynamic>>{};
      var calls = 0;
      TimelinePipeline create() => TimelinePipeline(
        maxWritingRecords: 1,
        cacheScope: 'expanded-title',
        authorize: () async {},
        loadCheckpoint: (key) async => cache[key] == null
            ? null
            : jsonDecode(jsonEncode(cache[key])) as Map<String, dynamic>,
        saveCheckpoint: (key, value, _) async {
          cache[key] = jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
        },
        complete: (stage, instructions, input) async {
          calls++;
          if (stage == 'timeline_select') {
            return {
              'topics': [
                {
                  'title': '${' ' * 155}PIN=1',
                  'observation_indices': [0],
                },
              ],
            };
          }
          return {'timeline': []};
        },
      );
      await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      final before = calls;
      expect(
        cache.values.first['response']['topics'][0]['title'],
        '[redacted]',
      );
      await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(calls, before);
    },
  );
  test(
    'routing title redaction cannot store an expanded overlength title',
    () async {
      final data = screeningFixture(1);
      var calls = 0, saves = 0;
      final pipeline = TimelinePipeline(
        maxWritingRecords: 1,
        cacheScope: 'expanded-overlength',
        authorize: () async {},
        saveCheckpoint: (_, _, _) async {
          saves++;
        },
        complete: (stage, instructions, input) async {
          calls++;
          if (calls == 2) {
            expect(
              input['validation_detail']['reason'],
              'topic_title_too_long',
            );
          }
          return {
            'topics': [
              {
                'title': '${'甲' * 154} PIN=1',
                'observation_indices': [0],
              },
            ],
          };
        },
      );
      await expectLater(
        pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        ),
        throwsA(
          isA<TimelinePipelineValidationFailure>().having(
            (e) => e.detail['reason'],
            'reason',
            'topic_title_too_long',
          ),
        ),
      );
      expect(calls, 2);
      expect(saves, 0);
    },
  );
  final invalidTitles = <String, Object>{
    'topic_title_type': 42,
    'topic_title_empty': '  \t ',
    'topic_title_too_long': '甲' * 161,
  };
  for (final invalid in invalidTitles.entries) {
    test(
      '${invalid.key} is content-free and repairs the same theme members once',
      () async {
        final data = screeningFixture(2);
        var selectionCalls = 0;
        final pipeline = TimelinePipeline(
          maxWritingRecords: 2,
          cacheScope: 'title-scope',
          authorize: () async {},
          complete: (stage, instructions, input) async {
            if (stage == 'timeline_select') {
              selectionCalls++;
              if (selectionCalls == 1) {
                expect(input.containsKey('previous_response'), false);
                return {
                  'topics': [
                    {
                      'title': invalid.value,
                      'observation_indices': [0],
                    },
                    {
                      'title': '乙事项已核验',
                      'observation_indices': [1],
                    },
                  ],
                };
              }
              expect(input['validation_detail'], {
                'stage': 'timeline_select',
                'reason': invalid.key,
                'path': 'topics[0].title',
              });
              expect(instructions, contains('≤160'));
              expect(instructions, contains('非空的自然语言字符串'));
              expect(instructions, contains('凭据'));
              return {
                'topics': [
                  {
                    'title': '乙事项已核验',
                    'observation_indices': [1],
                  },
                  {
                    'title': '甲事项已核验',
                    'observation_indices': [0, 0],
                  },
                ],
              };
            }
            return normalComplete(stage, instructions, input);
          },
        );
        final result = await pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        );
        expect(selectionCalls, 2);
        expect(result.partial, false);
        expect((jsonDecode(result.entries) as List).length, 2);
        expect(pipeline.validationDiagnostics!['first'], {
          'stage': 'timeline_select',
          'reason': invalid.key,
          'path': 'topics[0].title',
        });
      },
    );
    test(
      '${invalid.key} repair cannot delete a theme while preserving the index union',
      () async {
        final data = screeningFixture(2);
        var calls = 0;
        final pipeline = TimelinePipeline(
          maxWritingRecords: 2,
          cacheScope: 'title-scope',
          authorize: () async {},
          complete: (stage, instructions, input) async {
            calls++;
            expect(stage, 'timeline_select');
            return calls == 1
                ? {
                    'topics': [
                      {
                        'title': invalid.value,
                        'observation_indices': [0],
                      },
                      {
                        'title': '乙事项',
                        'observation_indices': [1],
                      },
                    ],
                  }
                : {
                    'topics': [
                      {
                        'title': '合并全部事项',
                        'observation_indices': [0, 1],
                      },
                    ],
                  };
          },
        );
        await expectLater(
          pipeline.generate(
            data.observations,
            data.records,
            now: DateTime(2026, 10, 30),
            historyComplete: true,
          ),
          throwsA(
            isA<TimelinePipelineValidationFailure>().having(
              (e) => e.detail['reason'],
              'reason',
              'title_repair_changed_topic_members',
            ),
          ),
        );
        expect(calls, 2);
      },
    );
  }
  test('title repair never coerces an unvalidated observation index', () async {
    final data = screeningFixture(1);
    var calls = 0;
    final pipeline = TimelinePipeline(
      maxWritingRecords: 1,
      cacheScope: 'title-scope',
      authorize: () async {},
      complete: (stage, instructions, input) async {
        calls++;
        if (calls == 2) {
          expect(input['validation_detail']['reason'], 'index_not_integer');
        }
        return {
          'topics': [
            {
              'title': 42,
              'observation_indices': ['0'],
            },
          ],
        };
      },
    );
    await expectLater(
      pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      ),
      throwsA(
        isA<TimelinePipelineValidationFailure>().having(
          (e) => e.detail['reason'],
          'reason',
          'index_not_integer',
        ),
      ),
    );
    expect(calls, 2);
  });
}

void reconcileRepairTests() {
  test(
    'a corrected merge proposal is kept instead of the host fallback',
    () async {
      final data = screeningFixture(2);
      var reconciles = 0;
      final pipeline = TimelinePipeline(
        maxWritingRecords: 2,
        cacheScope: 'scope',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          if (stage == 'timeline_reconcile') {
            reconciles++;
            if (reconciles == 1) {
              return {
                'new_groups': [
                  {
                    'members': ['n0', 'made-up'],
                  },
                ],
              };
            }
            expect(
              input['validation_detail']['reason'],
              'member_unknown_or_repeated',
            );
            return {
              'new_groups': [
                {
                  'members': ['n0', 'n1'],
                },
              ],
            };
          }
          if (stage == 'timeline_compose') {
            expect((input['timeline_topics'] as List), hasLength(1));
          }
          return normalComplete(stage, instructions, input);
        },
      );
      final result = await pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(reconciles, 2);
      expect(result.coverage['timeline_reconcile_host_fallback'], 0);
      expect(result.coverage['timeline_repair_requests'], 1);
    },
  );
}

void reconcileUnreadableRepairTests() {
  test('a correction that is not even JSON still keeps every topic', () async {
    final data = screeningFixture(2);
    var reconciles = 0;
    final pipeline = TimelinePipeline(
      maxWritingRecords: 2,
      cacheScope: 'scope',
      authorize: () async {},
      complete: (stage, instructions, input) async {
        if (stage == 'timeline_reconcile') {
          reconciles++;
          if (reconciles == 1) {
            return {
              'new_groups': [
                {
                  'members': ['n0', 'n9'],
                },
              ],
            };
          }
          throw const ProfileResponseFormatFailure();
        }
        return normalComplete(stage, instructions, input);
      },
    );
    final result = await pipeline.generate(
      data.observations,
      data.records,
      now: DateTime(2026, 10, 30),
      historyComplete: true,
    );
    expect(reconciles, 2);
    expect(result.coverage['timeline_reconcile_host_fallback'], 1);
    expect(result.coverage['timeline_reconcile_unlisted_topics'], 2);
  });
}

void reconcileTooLargeTests() {
  test(
    'a large topic index is one call while rolling is paused, chunks once on',
    () async {
      // 120 distinct originals, so no topic falls inside another's group.
      final data = screeningFixture(120);
      var reconciles = 0;
      final topicsPerCall = <int>[];
      final pipeline = TimelinePipeline(
        cacheScope: 'scope',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          if (stage == 'timeline_select') {
            final keys = (input['allowed_indices'] as List).cast<int>();
            // Long titles: one request could not hold all their summaries.
            return {
              'topics': [
                for (final key in keys)
                  {
                    'title': '事项$key ${'很长的标题' * 17}',
                    'observation_indices': [key],
                  },
              ],
            };
          }
          if (stage == 'timeline_reconcile') {
            reconciles++;
            topicsPerCall.add((input['topics'] as List).length);
            return {'new_groups': <Object>[]};
          }
          // The writing stages have nothing to say: this test is about the
          // grouping requests alone.
          return {'timeline': <Object>[]};
        },
      );
      final result = await pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      if (!timelineRollingReconcile) {
        // 07 step 2 is paused: every new topic is placed in one call, as in
        // step 1, unless that one request would exceed its limit; then they
        // stand alone (the 120 long titles here fit).
        expect(reconciles, 1);
        expect(result.coverage['timeline_reconcile_chunks'], 1);
        return;
      }
      expect(reconciles, greaterThan(1));
      expect(result.coverage['timeline_reconcile_chunks'], reconciles);
      expect(topicsPerCall.every((n) => n <= timelineChunkTopics), isTrue);
      expect(result.coverage['timeline_reconcile_skipped_too_large'], isNull);
    },
  );
}

void hostFallbackTests() {
  test(
    'host fallback persists explicit provenance and replays without another model request',
    () async {
      final data = screeningFixture(2),
          cache = <String, Map<String, dynamic>>{};
      final requests = <String>[];
      TimelinePipeline create() => TimelinePipeline(
        maxWritingRecords: 2,
        cacheScope: 'host-fallback',
        authorize: () async {},
        loadCheckpoint: (key) async => cache[key] == null
            ? null
            : jsonDecode(jsonEncode(cache[key])) as Map<String, dynamic>,
        saveCheckpoint: (key, value, _) async {
          cache[key] = jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
        },
        complete: (stage, instructions, input) async {
          requests.add(stage);
          if (stage == 'timeline_reconcile') {
            // Discard even the valid merge when any later member is invalid.
            return {
              'new_groups': [
                {
                  'members': ['n0', 'n1'],
                },
                {
                  'members': ['synthetic-invalid-id'],
                },
              ],
            };
          }
          if (stage == 'timeline_compose' || stage == 'timeline_review') {
            expect(
              (input['timeline_topics'] as List)
                  .map((t) => t['evidence_ids'])
                  .toList(),
              [
                ['e0'],
                ['e1'],
              ],
            );
            expect(input['history_complete'], false);
          }
          return normalComplete(stage, instructions, input);
        },
      );
      final result = await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: false,
      );
      final fallbackKey = cache.keys.singleWhere(
        (key) => cache[key]!['outcome'] == 'host_fallback',
      );
      final saved =
          jsonDecode(jsonEncode(cache[fallbackKey])) as Map<String, dynamic>;
      expect(saved, {
        'recipe': TimelinePipeline.recipe,
        'outcome': 'host_fallback',
        'version': 1,
        'reason': 'member_unknown_or_repeated',
        'response': {'new_groups': []},
      });
      expect(jsonEncode(cache), isNot(contains('synthetic-invalid-id')));
      expect(result.coverage['timeline_reconcile_host_fallback'], 1);
      expect(result.coverage['timeline_repair_requests'], 1);
      // The rejected proposal is asked for once more before the host keeps
      // every topic on its own.
      expect(requests, [
        'timeline_select',
        'timeline_reconcile',
        'timeline_reconcile',
        'timeline_compose',
        'timeline_review',
      ]);
      final prior = requests.length;
      final replay = await create().generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: false,
      );
      expect(requests.length, prior);
      expect(replay.entries, result.entries);
      expect(replay.coverage['timeline_reconcile_host_fallback'], 1);
      expect(replay.coverage['timeline_reconcile_unlisted_topics'], 2);
      expect(replay.coverage['timeline_cached_stages'], 4);
      for (final corrupt in <Map<String, dynamic>>[
        {...saved}..remove('outcome'),
        {...saved, 'outcome': 'model_success'},
        {...saved, 'version': 2},
        {...saved, 'version': 1.0},
        {...saved, 'reason': 'profile_budget_exhausted'},
        {...saved, 'unexpected': true},
        {
          ...saved,
          'response': {
            'new_groups': [
              {
                'members': ['n0', 'n1'],
              },
            ],
          },
        },
        {
          ...saved,
          'response': {'new_groups': [], 'unexpected': true},
        },
      ]) {
        cache[fallbackKey] = corrupt;
        await expectLater(
          create().generate(
            data.observations,
            data.records,
            now: DateTime(2026, 10, 30),
            historyComplete: false,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'code',
              'profile_timeline_checkpoint_invalid',
            ),
          ),
        );
        expect(requests.length, prior);
      }
      cache[fallbackKey] = saved;
      final selectionKey = cache.keys.singleWhere(
        (key) => cache[key]!['response']['topics'] is List,
      );
      cache[selectionKey] = saved;
      await expectLater(
        create().generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: false,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'code',
            'profile_timeline_checkpoint_invalid',
          ),
        ),
      );
      expect(requests.length, prior);
    },
  );
  for (final response in <Map<String, dynamic>>[
    {'new_groups': 'invalid'},
    {
      'new_groups': [
        {
          'members': ['n0'],
          'extra': true,
        },
      ],
    },
    {
      'outcome': 'host_fallback',
      'version': 1,
      'reason': 'made-up',
      'new_groups': [],
    },
  ]) {
    test(
      'host fallback is constructed by the host after invalid schema $response',
      () async {
        final data = screeningFixture(2);
        var reconcileCalls = 0;
        Map<String, dynamic>? envelope;
        final pipeline = TimelinePipeline(
          maxWritingRecords: 2,
          cacheScope: 'host-schema',
          authorize: () async {},
          saveCheckpoint: (_, value, _) async {
            if (value['outcome'] == 'host_fallback') {
              envelope = value;
            }
          },
          complete: (stage, instructions, input) async {
            if (stage == 'timeline_reconcile') {
              reconcileCalls++;
              return response;
            }
            return normalComplete(stage, instructions, input);
          },
        );
        final result = await pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        );
        expect(reconcileCalls, 2);
        expect(result.coverage['timeline_repair_requests'], 1);
        expect(
          envelope!['reason'],
          response['new_groups'] is List && !response.containsKey('outcome')
              ? 'members_schema'
              : 'groups_schema',
        );
        expect(envelope!['response'], {'new_groups': []});
      },
    );
  }
  test('a topic with no members is dropped, not failed', () async {
    final data = screeningFixture(2);
    final pipeline = TimelinePipeline(
      maxWritingRecords: 2,
      cacheScope: 'empty-topic',
      authorize: () async {},
      complete: (stage, instructions, input) async {
        final reply = await normalComplete(stage, instructions, input);
        return stage == 'timeline_select'
            ? {
                'topics': [
                  ...reply['topics'] as List,
                  {'title': '空主题', 'observation_indices': []},
                ],
              }
            : reply;
      },
    );
    final result = await pipeline.generate(
      data.observations,
      data.records,
      now: DateTime(2026, 10, 30),
      historyComplete: true,
    );
    expect(result.coverage['timeline_repair_requests'], 0);
  });
  test('an echoed response-format key beside the topics is ignored', () async {
    final data = screeningFixture(2);
    final pipeline = TimelinePipeline(
      maxWritingRecords: 2,
      cacheScope: 'stray-key',
      authorize: () async {},
      complete: (stage, instructions, input) async {
        final reply = await normalComplete(stage, instructions, input);
        return stage == 'timeline_select'
            ? {'type': 'json_object', ...reply}
            : reply;
      },
    );
    final result = await pipeline.generate(
      data.observations,
      data.records,
      now: DateTime(2026, 10, 30),
      historyComplete: true,
    );
    expect(result.coverage['timeline_repair_requests'], 0);
  });
  for (final code in [
    'model_timeout',
    'profile_budget_exhausted',
    'authorization_changed',
    'profile_context_too_large',
    'profile_timeline_checkpoint_invalid',
  ]) {
    test('host fallback does not swallow $code', () async {
      final data = screeningFixture(2);
      var fallbacks = 0;
      final pipeline = TimelinePipeline(
        maxWritingRecords: 2,
        cacheScope: 'host-fail-closed',
        authorize: () async {},
        saveCheckpoint: (_, value, _) async {
          if (value['outcome'] == 'host_fallback') {
            fallbacks++;
          }
        },
        complete: (stage, instructions, input) async {
          if (stage == 'timeline_reconcile') {
            throw StateError(code);
          }
          return normalComplete(stage, instructions, input);
        },
      );
      await expectLater(
        pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'code', code)),
      );
      expect(fallbacks, 0);
    });
  }
  test('host fallback reauthorizes after saving before any writing', () async {
    final data = screeningFixture(2);
    var revoked = false, writes = 0;
    final pipeline = TimelinePipeline(
      maxWritingRecords: 2,
      cacheScope: 'host-revoked',
      authorize: () async {
        if (revoked) {
          throw StateError('authorization_changed');
        }
      },
      saveCheckpoint: (_, value, _) async {
        if (value['outcome'] == 'host_fallback') {
          revoked = true;
        }
      },
      complete: (stage, instructions, input) async {
        if (stage == 'timeline_reconcile') {
          return {
            'new_groups': [
              {
                'members': ['foreign'],
              },
            ],
          };
        }
        if (stage == 'timeline_compose' || stage == 'timeline_review') {
          writes++;
        }
        return normalComplete(stage, instructions, input);
      },
    );
    await expectLater(
      pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'code',
          'authorization_changed',
        ),
      ),
    );
    expect(writes, 0);
  });
  test('host fallback is zero for successful model reconciliation', () async {
    final data = screeningFixture(2);
    final result =
        await TimelinePipeline(
          maxWritingRecords: 2,
          cacheScope: 'model-reconcile',
          authorize: () async {},
          complete: normalComplete,
        ).generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        );
    expect(result.coverage['timeline_reconcile_host_fallback'], 0);
  });
}
