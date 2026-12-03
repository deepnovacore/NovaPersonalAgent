import 'support/profile_writer_fixtures.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';

List<Map<String, dynamic>> records() => List.generate(
  3,
  (i) => {
    'evidence_id': 'e$i',
    'chat': 'c',
    'relation': 'self',
    'created_at': '2026-10-17T00:0$i:00Z',
    'text': '原文${'甲' * 13000}',
  },
);

Map<String, dynamic> keyword(String text, String ref) => {
  'section': 'keywords',
  'text': text,
  'refs': [ref],
};

void main() {
  test(
    'bounded observation budget starts with the newest chat batch',
    () async {
      final input = <Map<String, dynamic>>[
        {
          ...records().first,
          'evidence_id': 'old',
          'chat': 'aaa',
          'created_at': '2026-09-01T00:00:00Z',
          'text': '旧背景${'甲' * 12500}',
        },
        {
          ...records().first,
          'evidence_id': 'newest',
          'chat': 'zzz',
          'created_at': '2026-10-19T00:00:00Z',
          'text': '最新进展${'甲' * 7000}',
        },
        {
          ...records().first,
          'evidence_id': 'recent',
          'chat': 'zzz',
          'created_at': '2026-10-18T00:00:00Z',
          'text': '近期背景${'甲' * 7000}',
        },
      ];
      final observed = <String>[];
      final writer = fixtureProfileWriter(
        complete: (stage, _, material) async {
          if (stage == 'observations') {
            observed.addAll(
              (material['messages'] as List).map(
                (m) => m['evidence_id'] as String,
              ),
            );
            return {
              'keywords': [
                {
                  'text': '核对依据',
                  'refs': ['newest'],
                },
              ],
            };
          }
          return {};
        },
      );
      await writer.generate(input, maxNewBatches: 1);
      // One chat's messages stay together, in time order.
      expect(observed, ['recent', 'newest']);
      expect(writer.validatedObservationRecordCount, 2);
      expect(writer.observedRecordCount, 2);
      expect(writer.coverage['unobserved_records'], 1);
    },
  );
  test(
    'bounded rounds process only two misses and still include cached batches',
    () async {
      final input = List.generate(
        7,
        (i) => {
          ...records().first,
          'evidence_id': 'e$i',
          'created_at': '2026-10-17T00:0$i:00Z',
        },
      );
      final observed = <String>[];
      final loaded = <String>[];
      final writer = fixtureProfileWriter(
        loadValidatedBatch: (batch) async {
          final id = batch.single['evidence_id'] as String;
          loaded.add(id);
          if (id == 'e0') return <Map<String, dynamic>>[];
          return id == 'e6' ? [keyword('项目计划', 'e6')] : null;
        },
        saveValidatedBatch: (batch, facts) async {},
        complete: (stage, _, material) async {
          if (stage == 'observations') {
            final id = (material['allowed_evidence_ids'] as List).first;
            observed.add(id as String);
            return {
              'keywords': [
                {
                  'text': '补充计划$id',
                  'refs': [id],
                },
              ],
            };
          }
          return {};
        },
      );
      final output = jsonDecode(await writer.generate(input, maxNewBatches: 2));
      // Newest misses first; the cached newest batch still contributes.
      expect(observed, ['e5', 'e4']);
      expect(loaded, hasLength(7));
      expect(writer.validatedObservationRecordCount, 4);
      expect(writer.coverage['deferred_batches'], 3);
      final keywords = (output as List).singleWhere(
        (e) => e['key'] == 'keywords',
      );
      expect((keywords['items'] as List).map((i) => i['text']).toSet(), {
        '项目计划',
        '补充计划e5',
        '补充计划e4',
      });
    },
  );

  test(
    'saved-only scans all batches and never observes missing batches',
    () async {
      final stages = <String>[];
      final looked = <String>[];
      final writer = fixtureProfileWriter(
        loadValidatedBatch: (messages) async {
          final id = messages.single['evidence_id'] as String;
          looked.add(id);
          if (id == 'e0') return <Map<String, dynamic>>[];
          if (id == 'e2') return [keyword('项目计划', 'e2')];
          return null;
        },
        complete: (stage, instructions, input) async {
          stages.add(stage);
          return {};
        },
      );
      final output = jsonDecode(
        await writer.generate(records(), savedObservationsOnly: true),
      );
      expect(looked, containsAll(['e0', 'e1', 'e2']));
      // Only the first-generation compaction asks the model.
      expect(stages, ['profile_compact']);
      expect(output.single['key'], 'keywords');
      expect(output.single['evidence_ids'], ['e2']);
      expect(writer.coverage['deferred_batches'], 1);
      expect(writer.coverage['unobserved_records'], 1);
      expect(writer.observedRecordCount, 0);
      expect(writer.reusedObservationRecordCount, 2);
      expect(writer.isPartial, true);
    },
  );
  test(
    'saved-only without valid checkpoint does not send any model request',
    () async {
      final writer = fixtureProfileWriter(
        complete: (stage, _, input) async {
          fail('unexpected model request');
        },
      );
      await expectLater(
        writer.generate(records(), savedObservationsOnly: true),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'code',
            'profile_no_saved_observations',
          ),
        ),
      );
    },
  );
}
