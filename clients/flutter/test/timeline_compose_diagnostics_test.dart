import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/profile_writer.dart';
import 'package:nova_mobile/context/timeline_brief.dart';
import 'package:nova_mobile/context/timeline_pipeline.dart';

// Timeline only reads the last 14 days relative to the wall clock, so fixtures must be relative too.
final recentIso = DateTime.now()
    .toUtc()
    .subtract(const Duration(days: 1))
    .toIso8601String();

const source = '本人完成接口验收，完整原文仅作为证据。';
List<Map<String, dynamic>> records() => [
  for (final id in ['e0', 'e1'])
    {
      'evidence_id': id,
      'text': source,
      'relation': 'self',
      'created_at': recentIso,
      'chat': 'c1',
      'speaker': 'p1',
    },
];
Map<String, dynamic> brief() => {
  'kind': 'progress',
  'category': '进展',
  'title': '接口验收完成',
  'status_label': '完成',
  'facts': [
    <String, dynamic>{'text': '本人完成接口验收', 'ref': 'e0', 'quote': '本人完成接口验收'},
  ],
  'why_now': '核验结果已经明确',
  'next_steps': [],
  'uncertainty': '',
  'temporal': {'kind': 'unknown', 'dates': []},
};
Map<String, dynamic> output() => {
  'timeline': [
    {
      'brief': brief(),
      'evidence_ids': ['e0'],
      'time_ref': 'e0',
    },
  ],
};
void detail(
  void Function() action,
  String reason,
  String path, {
  String code = 'ungrounded_projection',
}) {
  expect(
    action,
    throwsA(
      isA<ProfileValidationFailure>()
          .having((e) => e.message, 'outer code', code)
          .having((e) => e.detail, 'content-free detail', {
            'reason': reason,
            'path': path,
          }),
    ),
  );
}

void main() {
  test('safe diagnostics reject prose paths and discard all extra values', () {
    final good = ProfileValidationFailure('ungrounded_projection', {
      'reason': 'fact_quote_not_exact',
      'path': 'timeline[2].brief.facts[1].quote',
      'source': source,
      'quote': 'private-model-marker',
      'ref': 'private-ref-marker',
    });
    expect(safeTimelineValidationDetail(good), {
      'reason': 'fact_quote_not_exact',
      'path': 'timeline[2].brief.facts[1].quote',
    });
    for (final bad in [
      {'reason': 'private-model-marker', 'path': 'timeline[0]'},
      {'reason': 'entry_schema', 'path': 'timeline[0].private-model-marker'},
      {'reason': 'entry_schema', 'path': 'timeline[private-ref-marker]'},
      {'reason': 'entry_schema', 'path': 'timeline[0].brief.facts[-1].quote'},
      {'reason': 'entry_schema', 'path': 'profile.private-model-marker'},
    ]) {
      expect(
        safeTimelineValidationDetail(
          ProfileValidationFailure('ungrounded_projection', bad),
        ),
        isNull,
      );
    }
  });
  test('a card without its temporal block is told exactly that', () {
    final value = output();
    (value['timeline'][0]['brief'] as Map).remove('temporal');
    detail(
      () => ProfileWriter.encodeEntries(value, records(), requireBrief: true),
      'temporal_missing',
      'timeline[0].brief.temporal',
      code: 'timeline_time_not_grounded',
    );
    for (final reason in [
      'temporal_missing',
      'invalid_temporal',
      'brief_kind',
      'brief_category',
    ]) {
      expect(
        safeTimelineValidationDetail(
          ProfileValidationFailure('ungrounded_projection', {
            'reason': reason,
            'path':
                'timeline[0].brief.${reason == 'brief_kind'
                    ? 'kind'
                    : reason == 'brief_category'
                    ? 'category'
                    : 'temporal'}',
          }),
        ),
        isNotNull,
      );
    }
  });
  // A fact whose ref is not real evidence of this input is dropped; a card
  // left without facts is rejected at the first fact's ref.
  for (final entry in {
    'fact_ref_type': 7,
    'fact_ref_not_cited': 'private-ref-marker',
  }.entries) {
    test('writer drops a fact with ${entry.key}; no fact left rejects', () {
      final value = output();
      value['timeline'][0]['brief']['facts'][0]['ref'] = entry.value;
      detail(
        () => ProfileWriter.encodeEntries(value, records(), requireBrief: true),
        'fact_source_missing',
        'timeline[0].brief.facts[0].ref',
      );
      final kept = output();
      (kept['timeline'][0]['brief']['facts'] as List).add({
        'text': '另一条事实',
        'ref': entry.value,
      });
      final entries = jsonDecode(
        ProfileWriter.encodeEntries(kept, records(), requireBrief: true),
      );
      expect(entries[0]['brief']['facts'], [
        {'text': '本人完成接口验收', 'ref': 'e0', 'quote': '本人完成接口验收'},
      ]);
    });
  }
  // A quote that is not usable verbatim text is removed; fact and card stay.
  for (final entry in {
    'type': 7,
    'empty': '  ',
    'too_long': '甲' * 601,
    'not_exact': 'private-model-marker',
  }.entries) {
    test('writer drops a ${entry.key} quote and keeps the fact', () {
      final value = output();
      value['timeline'][0]['brief']['facts'][0]['quote'] = entry.value;
      final encoded = ProfileWriter.encodeEntries(
        value,
        records(),
        requireBrief: true,
      );
      expect(encoded, isNot(contains('private-model-marker')));
      expect(jsonDecode(encoded)[0]['brief']['facts'], [
        {'text': '本人完成接口验收', 'ref': 'e0'},
      ]);
    });
  }
  test('sensitive exact quote is dropped without echoing it', () {
    final value = output(), originals = records();
    const token = 'sk-abcdefghijklmnopqrstuvwxyz1234567890';
    originals[0]['text'] = token;
    value['timeline'][0]['brief']['facts'][0]['quote'] = token;
    final encoded = ProfileWriter.encodeEntries(
      value,
      originals,
      requireBrief: true,
    );
    expect(encoded, isNot(contains(token)));
  });
  for (final entry in {
    'missing': null,
    'text_type': {'text': 7},
  }.entries) {
    test('brief rejects a fact whose source is ${entry.key}', () {
      detail(
        () => normalizeTimelineBrief(brief(), ['e0'], {'e0': entry.value}),
        'fact_source_missing',
        'brief.facts[0].ref',
      );
    });
  }
  test('unknown reference is identified without reference value', () {
    final value = output();
    value['timeline'][0]['evidence_ids'] = ['private-ref-marker'];
    detail(
      () => ProfileWriter.encodeEntries(value, records()),
      'evidence_id_unknown',
      'timeline[0].evidence_ids[0]',
    );
  });
  test('cross-topic refs retain grounding rejection', () {
    final value = output();
    value['timeline'][0]['evidence_ids'] = ['e0', 'e1'];
    detail(
      () => ProfileWriter.encodeEntries(
        value,
        records(),
        timelineGroups: [
          ['e0'],
          ['e1'],
        ],
      ),
      'timeline_refs_cross_topic',
      'timeline[0].evidence_ids',
    );
  });
  test('schema rejection never reflects untrusted field names', () {
    final value = output();
    value['timeline'][0]['private-model-marker'] = source;
    detail(
      () => ProfileWriter.encodeEntries(value, records()),
      'entry_schema',
      'timeline[0]',
    );
  });
  test('brief schema keeps outer invalid_projection code', () {
    final value = output();
    value['timeline'][0]['brief']['facts'][0]['private-model-marker'] = source;
    detail(
      () => ProfileWriter.encodeEntries(value, records()),
      'fact_schema',
      'timeline[0].brief.facts[0]',
      code: 'invalid_projection',
    );
  });
  test('repository reports derived text mismatch without generated text', () {
    final entries =
        jsonDecode(ProfileWriter.encodeEntries(output(), records())) as List;
    entries[0]['text'] = 'private-model-marker';
    detail(
      () => validateProfileEntries(entries, {
        for (final record in records())
          record['evidence_id']: {
            ...record,
            'created_at': DateTime.parse(
              record['created_at'] as String,
            ).millisecondsSinceEpoch,
          },
      }),
      'brief_text_mismatch',
      'entries[0].text',
    );
  });
  test('valid projection remains identical and fully grounded', () {
    final entries = jsonDecode(
      ProfileWriter.encodeEntries(output(), records(), requireBrief: true),
    );
    expect(entries[0]['text'], '接口验收完成\n本人完成接口验收');
    // A brief without contract fields reads as kind `insight` with an empty
    // category; everything the writer produced is kept unchanged.
    expect(entries[0]['brief'], {
      ...brief(),
      'kind': 'progress',
      'category': '进展',
    });
  });
  for (final reason in ['internal_alias']) {
    test('pipeline repair and diagnostics retain safe $reason path', () async {
      var compose = 0;
      final pipeline = TimelinePipeline(
        authorize: () async {},
        cacheScope: 'diagnostic-test',
        complete: (stage, instructions, input) async {
          if (stage == 'timeline_select') {
            return {
              'topics': [
                {
                  'title': '接口验收',
                  'observation_indices': [0],
                },
              ],
            };
          }
          if (stage == 'timeline_reconcile') return {'groups': []};
          if (stage == 'timeline_compose') {
            compose++;
            if (compose == 2) {
              if (reason == 'internal_alias') {
                expect(instructions, contains('pN/cN内部别名'));
                expect(instructions, contains('不能编造名字'));
              }
              expect(input['validation_detail'], {
                'stage': 'timeline_compose',
                'reason': reason,
                'path': reason == 'internal_alias'
                    ? 'timeline[0].brief.title'
                    : 'timeline[0].brief.facts[0].quote',
              });
            }
            final value = output();
            if (reason == 'internal_alias') {
              value['timeline'][0]['brief']['title'] = '与p99完成验收';
            } else {
              value['timeline'][0]['brief']['facts'][0]['quote'] =
                  'private-model-marker';
            }
            return value;
          }
          throw StateError('unexpected-stage');
        },
      );
      await expectLater(
        pipeline.generate(
          [
            {
              'text': '本人完成验收',
              'refs': ['e0'],
            },
          ],
          records(),
          historyComplete: false,
        ),
        throwsA(
          isA<TimelinePipelineValidationFailure>().having(
            (e) => e.message,
            'outer code',
            'profile_timeline_invalid',
          ),
        ),
      );
      expect(compose, 2);
      expect(pipeline.validationDiagnostics!['last']['reason'], reason);
      final diagnostics = jsonEncode(pipeline.validationDiagnostics);
      expect(diagnostics, isNot(contains('private-model-marker')));
      expect(diagnostics, isNot(contains(source)));
    });
  }
  // Desktop parity: an invented date reference drops the card, while a real
  // reference whose date cannot be verified only loses that claim.
  test('a date claim citing an unknown input drops only that card', () {
    final value = output();
    value['timeline'][0]['brief']['temporal'] = {
      'kind': 'deadline',
      'dates': [
        {
          'role': 'deadline',
          'date': '2026-11-30',
          'ref': 'not-an-input',
          'quote': '本人完成接口验收',
        },
      ],
    };
    final drops = <String>[];
    final encoded = ProfileWriter.encodeEntries(
      value,
      records(),
      requireBrief: true,
      onTimelineDrop: (reason, _) => drops.add(reason),
    );
    expect(jsonDecode(encoded), isEmpty);
    expect(drops, ['unknown_reference']);
  });
  test('an unverifiable date claim on a real input keeps the card', () {
    final value = output();
    value['timeline'][0]['brief']['temporal'] = {
      'kind': 'deadline',
      'dates': [
        {
          'role': 'deadline',
          'date': '2026-11-30',
          'ref': 'e0',
          'quote': '本人完成接口验收',
        },
      ],
    };
    final entries = jsonDecode(
      ProfileWriter.encodeEntries(value, records(), requireBrief: true),
    );
    expect(entries, hasLength(1));
    expect(entries[0]['brief']['temporal'], {'kind': 'ongoing', 'dates': []});
  });
}
