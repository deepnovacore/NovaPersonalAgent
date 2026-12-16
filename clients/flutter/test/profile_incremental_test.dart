import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/connectors/feishu/host.dart';
import 'package:nova_mobile/context/evidence_source.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/context/profile_generation_coordinator.dart';
import 'package:nova_mobile/context/profile_pipeline_checkpoint.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/profile_stage_events.dart';
import 'package:nova_mobile/context/profile_writer.dart';
import 'package:nova_mobile/context/secure_persistence.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/context/timeline_groups.dart';
import 'package:nova_mobile/context/timeline_pipeline.dart';
import 'package:nova_mobile/personal/local_diary.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'local_life_test.dart' show MemoryLifePersistence;
import 'timeline_pipeline_test.dart' show fixture, normalComplete;

class _Fixed implements EvidenceSource {
  _Fixed(this.rows);
  final List<Map<String, dynamic>> rows;
  @override
  String get id => 'chat';
  @override
  String name(String language) => '对话';
  @override
  bool get ready => true;
  @override
  Duration? get retention => null;
  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      rows;
  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) => [
    for (final row in rows)
      if (ids.contains(row['evidence_id'])) row,
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('line reader', () {
    test('hands over each line as soon as it is complete', () {
      final reader = ProfileLineReader();
      expect(reader.add('{"a":'), isEmpty);
      expect(reader.add('1}\n{"b"'), [
        {'a': 1},
      ]);
      expect(reader.add(':2}\n\n'), [
        {'b': 2},
      ]);
      expect(reader.finish('{"a":1}\n{"b":2}\n\n{"c":3}'), isEmpty);
      // The last line needs no newline.
      final tail = ProfileLineReader()..add('{"a":1}\n{"c":3}');
      expect(tail.finish('{"a":1}\n{"c":3}'), [
        {'c': 3},
      ]);
    });

    test('a fenced or single-object reply is still read', () {
      const whole = '```json\n{"timeline":[{"x":1},{"x":2}]}\n```';
      final reader = ProfileLineReader();
      expect(reader.add(whole), isEmpty);
      expect(reader.finish(whole), [
        {'x': 1},
        {'x': 2},
      ]);
      // Cards on their own lines inside a wrapper are read as they come;
      // the wrapper's brackets are not cards.
      const pretty = '{\n  "timeline": [\n    {"x": 1},\n    {"x": 2}\n  ]\n}';
      final second = ProfileLineReader();
      expect(second.add(pretty), [
        {'x': 1},
        {'x': 2},
      ]);
      expect(second.finish(pretty), isEmpty);
    });

    test('a broken line is reported on its own; a replay starts over', () {
      final reader = ProfileLineReader();
      expect(reader.add('{"a":1}\n{broken\n'), [
        {'a': 1},
      ]);
      expect(reader.finish('{"a":1}\n{broken\n'), ['{broken']);
      // Many broken fragments are one card to ask for again, not one each.
      final shards = ProfileLineReader();
      const torn = '{"a":1}\n{broken\nnot json\n{also";\n';
      expect(shards.add(torn), [
        {'a': 1},
      ]);
      expect(shards.finish(torn), ['{broken\nnot json\n{also";']);
      reader.reset();
      expect(reader.add('{"a":1}\n'), [
        {'a': 1},
      ]);
    });
  });

  group('timeline writing', () {
    test(
      'each card is published as it arrives; a bad line is retried alone and '
      'the review updates in place',
      () async {
        final data = fixture(2);
        final log = <String>[];
        final events = <Map<String, dynamic>>[];
        final publications = <List<dynamic>>[];
        final repairs = <Map<String, dynamic>>[];
        late final List<dynamic> rows;
        final pipeline = TimelinePipeline(
          cacheScope: 'lines',
          authorize: () async {},
          onEvent: events.add,
          onPublish: (result) async {
            final entries = jsonDecode(result.entries) as List;
            publications.add(entries);
            log.add('publish ${entries.length}');
            return null;
          },
          complete: (stage, instructions, input) async {
            if (stage == 'timeline_review') {
              log.add('review');
              final draft =
                  jsonDecode(jsonEncode(input['draft']))
                      as Map<String, dynamic>;
              // Every drafted card names itself, so the review can keep keys.
              expect(
                (draft['timeline'] as List).every(
                  (row) => row['prior_id'] is String,
                ),
                isTrue,
              );
              (draft['timeline'] as List).first['brief']['why_now'] = '复核后的判断';
              return draft;
            }
            expect(stage, 'timeline_compose');
            log.add('repair');
            repairs.add(input);
            return {
              'timeline': [rows[1]],
            };
          },
          completeLines: (stage, instructions, input, onRow) async {
            expect(stage, 'timeline_compose');
            expect(instructions, contains('每张卡单独占一行'));
            rows =
                (await normalComplete(stage, instructions, input))['timeline']
                    as List;
            expect(rows, hasLength(2));
            log.add('line 1');
            await onRow(rows[0]);
            log.add('line 2');
            // An internal alias: this card alone fails validation.
            final broken =
                jsonDecode(jsonEncode(rows[1])) as Map<String, dynamic>;
            broken['brief']['title'] = '与p99核验未公开标题';
            await onRow(broken);
            log.add('stream end');
          },
        );
        final result = await pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        );
        // The first card was out before the second line was even read.
        expect(log.indexOf('publish 1'), lessThan(log.indexOf('line 2')));
        expect(log.where((entry) => entry == 'repair'), hasLength(1));
        expect(log.indexOf('repair'), lessThan(log.indexOf('review')));
        // Only the failed card went back, with the reason, not the good one.
        expect(
          (repairs.single['previous_response']['timeline'] as List),
          hasLength(1),
        );
        expect(repairs.single['validation_detail']['reason'], 'internal_alias');
        final entries = jsonDecode(result.entries) as List;
        expect(entries, hasLength(2));
        expect(result.partial, isFalse);
        expect(result.retractedKeys, isEmpty);
        // Same keys before and after the review; the text changed in place.
        final written = publications
            .firstWhere((entries) => entries.length == 2)
            .map((entry) => entry['key'])
            .toSet();
        expect(entries.map((entry) => entry['key']).toSet(), written);
        expect(
          entries.where((entry) => entry['brief']['why_now'] == '复核后的判断'),
          hasLength(1),
        );
        // Events carry validated titles only.
        final titles = [
          for (final event in events)
            if (event['stage'] == 'timeline_card') event['title'],
        ];
        expect(titles, hasLength(2));
        expect(titles, isNot(contains('与p99核验未公开标题')));
        expect(jsonEncode(events), isNot(contains(data.records.first['text'])));
        expect(
          events.map((event) => event['stage']).toSet(),
          containsAll(['timeline_compose', 'timeline_card', 'timeline_review']),
        );
      },
    );

    test(
      'a card that cannot be repaired is dropped; the others stay',
      () async {
        final data = fixture(2);
        final pipeline = TimelinePipeline(
          cacheScope: 'dropped',
          authorize: () async {},
          complete: (stage, instructions, input) async {
            if (stage == 'timeline_review') {
              return Map<String, dynamic>.from(input['draft'] as Map);
            }
            return {'timeline': []};
          },
          completeLines: (stage, instructions, input, onRow) async {
            final rows =
                (await normalComplete(stage, instructions, input))['timeline']
                    as List;
            await onRow(rows[0]);
            await onRow('{not json');
          },
        );
        final result = await pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        );
        expect(jsonDecode(result.entries), hasLength(1));
        expect(result.partial, isTrue);
        expect(result.coverage['timeline_dropped_cards'], 1);
        expect(result.coverage['timeline_repair_requests'], 1);
      },
    );

    test('a reply full of broken cards asks again only a few times', () async {
      final data = fixture(2);
      final pipeline = TimelinePipeline(
        cacheScope: 'repair-cap',
        authorize: () async {},
        complete: (stage, instructions, input) async {
          if (stage == 'timeline_review') {
            return Map<String, dynamic>.from(input['draft'] as Map);
          }
          return {'timeline': []};
        },
        completeLines: (stage, instructions, input, onRow) async {
          final rows =
              (await normalComplete(stage, instructions, input))['timeline']
                  as List;
          await onRow(rows[0]);
          for (var i = 0; i < 6; i++) {
            await onRow('{not json $i');
          }
        },
      );
      final result = await pipeline.generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      expect(jsonDecode(result.entries), hasLength(1));
      expect(result.coverage['timeline_dropped_cards'], 6);
      expect(
        result.coverage['timeline_repair_requests'] as int,
        lessThanOrEqualTo(3),
      );
    });

    test(
      'a reply that starts over voids what the first attempt wrote',
      () async {
        final data = fixture(2);
        final publications = <TimelinePipelineResult>[];
        final pipeline = TimelinePipeline(
          cacheScope: 'restart',
          authorize: () async {},
          onPublish: (result) async => publications.add(result),
          complete: (stage, instructions, input) async =>
              Map<String, dynamic>.from(input['draft'] as Map),
          completeLines: (stage, instructions, input, onRow) async {
            final rows =
                (await normalComplete(stage, instructions, input))['timeline']
                    as List;
            await onRow(rows[0]);
            await onRow(timelineStreamReset);
            // The second attempt writes only the other card.
            await onRow(rows[1]);
          },
        );
        final result = await pipeline.generate(
          data.observations,
          data.records,
          now: DateTime(2026, 10, 30),
          historyComplete: true,
        );
        final entries = jsonDecode(result.entries) as List;
        expect(entries, hasLength(1));
        final first = (jsonDecode(publications.first.entries) as List).single;
        expect(entries.single['key'], isNot(first['key']));
        // The first attempt's card was taken back, not left as history.
        expect(result.retractedKeys, [first['key']]);
      },
    );

    test(
      'a reply with neither a card nor "none" leaves the batch undone',
      () async {
        final data = fixture(2), cache = <String, Map<String, dynamic>>{};
        final pipeline = TimelinePipeline(
          cacheScope: 'cut-short',
          authorize: () async {},
          loadCheckpoint: (key) async => cache[key],
          saveCheckpoint: (key, value, _) async => cache[key] = value,
          complete: (stage, instructions, input) async => {'timeline': []},
          completeLines: (stage, instructions, input, onRow) async {},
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
        // No stage is saved for the undone batch. The group index alone is:
        // it is written before writing starts (07), so the paid grouping
        // is not bought again and the unwritten group stays pending.
        expect(cache, hasLength(1));
        final index = cache.values.single['response'] as Map;
        expect(index['schema_version'], timelineGroupIndexVersion);
        expect(
          (index['groups'] as List).every(
            (group) => group['published_refs_hash'] == null,
          ),
          isTrue,
        );
        expect(pipeline.coverage['timeline_completed_batches'], 0);
        expect(pipeline.completedEvidenceIds, isEmpty);

        // Saying there is nothing to write is an answer.
        final none =
            await TimelinePipeline(
              cacheScope: 'none',
              authorize: () async {},
              complete: (stage, instructions, input) async => {'timeline': []},
              completeLines: (stage, instructions, input, onRow) =>
                  onRow({'none': true}),
            ).generate(
              data.observations,
              data.records,
              now: DateTime(2026, 10, 30),
              historyComplete: true,
            );
        expect(none.partial, isFalse);
        expect(none.entries, '[]');
      },
    );

    test('a revision the review rejects puts the earlier card back', () async {
      final data = fixture(2);
      Map<String, dynamic>? prior;
      Future<TimelinePipelineResult> run({required bool reject}) =>
          TimelinePipeline(
            cacheScope: 'revise-$reject',
            authorize: () async {},
            complete: (stage, instructions, input) async {
              if (stage == 'timeline_review') {
                final draft =
                    jsonDecode(jsonEncode(input['draft']))
                        as Map<String, dynamic>;
                if (reject) (draft['timeline'] as List).removeAt(0);
                return draft;
              }
              final response = await normalComplete(stage, instructions, input);
              if (prior != null) {
                final first = response['timeline'][0] as Map;
                first['prior_id'] = prior['key'];
                first['brief']['why_now'] = '被复核否决的改写';
              }
              return response;
            },
          ).generate(
            data.observations,
            data.records,
            now: DateTime(2026, 10, 30),
            historyComplete: true,
            priorCards: [?prior],
          );
      final first = await run(reject: false);
      prior = Map<String, dynamic>.from(
        (jsonDecode(first.entries) as List).first as Map,
      );
      final second = await run(reject: true);
      final entries = jsonDecode(second.entries) as List;
      final kept = entries.singleWhere((e) => e['key'] == prior!['key']);
      // The earlier card as it was, not the rejected rewrite.
      expect(kept['brief']['why_now'], prior['brief']['why_now']);
      expect(jsonEncode(entries), isNot(contains('被复核否决的改写')));
      expect(second.retractedKeys, isEmpty);
    });

    test('a group whose revision the review rejected still owns the card '
        'and revises it next round', () async {
      final data = fixture(2), cache = <String, Map<String, dynamic>>{};
      final offered = <List<String>>[];
      // An edit changes the record's text, so the writing request is new (a
      // saved stage would otherwise answer it).
      List<Map<String, dynamic>> edited(String id, int round) => [
        for (final record in data.records)
          record['evidence_id'] == id
              ? {...record, 'text': '${record['text']}（第$round次更新）'}
              : record,
      ];
      Future<TimelinePipelineResult> run({
        required bool reject,
        List<Map<String, dynamic>> priorCards = const [],
        String? changed,
        int round = 1,
      }) =>
          TimelinePipeline(
            cacheScope: 'keeps-owner',
            authorize: () async {},
            loadCheckpoint: (key) async => cache[key],
            saveCheckpoint: (key, value, _) async => cache[key] =
                jsonDecode(jsonEncode(value)) as Map<String, dynamic>,
            complete: (stage, instructions, input) async {
              if (stage == 'timeline_compose') {
                offered.add([
                  for (final card
                      in (input['context']['prior_cards'] as List?) ?? const [])
                    card['id'] as String,
                ]);
              }
              if (stage == 'timeline_review') {
                final draft =
                    jsonDecode(jsonEncode(input['draft']))
                        as Map<String, dynamic>;
                if (reject) (draft['timeline'] as List).clear();
                return draft;
              }
              final response = await normalComplete(stage, instructions, input);
              if (priorCards.isNotEmpty) {
                for (final row in response['timeline'] as List) {
                  (row as Map)['prior_id'] = priorCards.first['key'];
                }
              }
              return response;
            },
          ).generate(
            data.observations,
            changed == null ? data.records : edited(changed, round),
            now: DateTime(2026, 10, 30),
            historyComplete: true,
            priorCards: priorCards,
            newInputIds: changed == null ? null : [changed],
            changedInputIds: changed == null ? null : [changed],
          );
      List<Map> groups() {
        final saved = cache.values.singleWhere(
          (value) =>
              (value['response'] as Map?)?['schema_version'] ==
              timelineGroupIndexVersion,
        );
        return [for (final g in saved['response']['groups'] as List) g as Map];
      }

      // Round one publishes the cards and records each under its group.
      final first = await run(reject: false);
      final prior = Map<String, dynamic>.from(
        (jsonDecode(first.entries) as List).first as Map,
      );
      final key = prior['key'] as String;
      final owner = groups().singleWhere(
        (g) => (g['card_ids'] as List).contains(key),
      );
      final ref = (owner['refs'] as List).first as String;
      // Round two edits that group's original and offers the card; the
      // review rejects the revision, so the card stands as it was and its
      // group still owns it.
      final second = await run(
        reject: true,
        priorCards: [prior],
        changed: ref,
        round: 2,
      );
      expect(offered.last, contains(key));
      expect(
        (jsonDecode(second.entries) as List).singleWhere(
          (e) => e['key'] == key,
        )['brief'],
        prior['brief'],
      );
      expect(second.retractedKeys, isEmpty);
      expect(
        groups().singleWhere(
          (g) => g['group_id'] == owner['group_id'],
        )['card_ids'],
        contains(key),
      );
      // Round three edits it again: the card is offered for revision again.
      await run(reject: false, priorCards: [prior], changed: ref, round: 3);
      expect(offered.last, contains(key));
    });

    test('a saved stage is reused only for the very records it read', () async {
      final data = fixture(2), cache = <String, Map<String, dynamic>>{};
      var calls = 0;
      TimelinePipeline create(Map<String, String> digests) => TimelinePipeline(
        cacheScope: 'digests',
        authorize: () async {},
        evidenceDigests: digests,
        loadCheckpoint: (key) async => cache[key],
        saveCheckpoint: (key, value, _) async {
          cache[key] = jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
        },
        complete: (stage, instructions, input) async {
          calls++;
          return normalComplete(stage, instructions, input);
        },
      );
      Future<void> run(Map<String, String> digests) => create(digests).generate(
        data.observations,
        data.records,
        now: DateTime(2026, 10, 30),
        historyComplete: true,
      );
      final digests = {
        for (final record in data.records)
          record['evidence_id'] as String: 'd-${record['evidence_id']}',
      };
      await run(digests);
      final paid = calls;
      expect(paid, greaterThan(0));
      // Nothing changed: nothing is asked again.
      await run(digests);
      expect(calls, paid);
      // Same visible input, another message behind an alias: asked again.
      await run({...digests, data.records.first['evidence_id'] as String: 'x'});
      expect(calls, greaterThan(paid));
    });
  });

  group('profile', () {
    test(
      'each observed batch is appended and published before the end',
      () async {
        Map<String, dynamic> record(String id, String chat) => {
          'evidence_id': id,
          'chat': chat,
          'relation': 'self',
          'created_at': '2026-10-2${id.substring(1)}T08:00:00.000Z',
          'local_date': '2026-10-2${id.substring(1)}',
          'text': '本人在整理${id == 'e1' ? '装机清单' : '显卡电源'}' * 2000,
        };
        final published = <List<String>>[];
        final events = <Map<String, dynamic>>[];
        final second = Completer<void>();
        var observed = 0;
        final writer = ProfileWriter(
          now: () => DateTime.utc(2026, 10, 30),
          onEvent: events.add,
          onProfilePublish: (entries, _) async {
            published.add([
              for (final entry in jsonDecode(entries) as List)
                if (entry['key'] == 'keywords')
                  for (final item in entry['items'] as List)
                    item['text'] as String,
            ]);
            if (published.length == 1 && !second.isCompleted) second.complete();
          },
          complete: (stage, instructions, input) async {
            if (stage == 'profile_compact') {
              return {
                'about': '在自己装机。',
                'work': [],
                'interests': [],
                'keywords': [
                  for (final item in input['keywords'] as List)
                    {
                      'text': item['text'],
                      'from': [item['id']],
                    },
                ],
              };
            }
            final ref = (input['allowed_evidence_ids'] as List).first as String;
            // The second batch answers only after the first was published.
            if (++observed == 2) await second.future;
            return {
              'work': [],
              'interests': [],
              'keywords': [
                {
                  'text':
                      (input['messages'] as List).first['text']
                          .toString()
                          .contains('装机清单')
                      ? '装机'
                      : '显卡电源',
                  'refs': [ref],
                },
              ],
            };
          },
        );
        await writer.generate([record('e1', 'c1'), record('e2', 'c2')]);
        expect(published.length, greaterThanOrEqualTo(3));
        expect(published.first, hasLength(1));
        expect(published[1].toSet(), {'装机', '显卡电源'});
        // The compacted profile replaces what was appended.
        expect(published.last.toSet(), {'装机', '显卡电源'});
        expect(writer.coverage['profile_compacted'], 1);
        final labels = [
          for (final event in events)
            if (event['stage'] == 'profile_items') ...event['labels'] as List,
        ];
        expect(labels.toSet(), {'装机', '显卡电源'});
        expect(
          events.where((event) => event['stage'] == 'observing').last['done'],
          2,
        );
        expect(jsonEncode(events), isNot(contains('本人在整理')));
      },
    );
  });

  group('new messages', () {
    Map<String, dynamic> message(String id, String text) => {
      'message_id': id,
      'sender': {'id_type': 'open_id', 'id': 'self'},
      'create_time': '${DateTime.utc(2026, 10, 19).millisecondsSinceEpoch}',
      'msg_type': 'text',
      'body': {
        'content': jsonEncode({'text': text}),
      },
    };

    test(
      'a result of the run that started earlier is still published',
      () async {
        final now = DateTime.utc(2026, 10, 19);
        final source = SourceStore(MemoryLifePersistence(), now: () => now);
        await source.bind('fixture:self', 1);
        await source.select('chat', DateTime.utc(1970));
        Future<void> ingest(String id, String text) => source.ingestPage(
          source.fence('chat'),
          [message(id, text)],
          nextPage: null,
          windowEnd: now,
        );
        await ingest('first', 'original');
        await source.grantProcessing('p', 'profile', true);
        final publication = LocalPublicationContext(MemoryLifePersistence());
        await publication.open();
        final repository = ProfileRepository(
          MemoryLifePersistence(),
          publication,
          source,
        );
        final started = source.revision;
        final ref = source.messages('chat').single['evidence_id'];
        await ingest('second', 'arrived during the run');
        expect(source.revision, isNot(started));
        await repository.publish(
          jsonEncode([
            {
              'key': 'event',
              'kind': 'timeline',
              'policy_revision': 2,
              'text': 'from the snapshot',
              'evidence_ids': [ref],
              'observed_at': now.toIso8601String(),
            },
          ]),
          sourceRevision: started,
          consentRevision: source.processingRevision,
          provider: 'p',
        );
        final value = repository.value!;
        expect((value['entries'] as List).single['text'], 'from the snapshot');
        // It is current as of the messages it was checked against.
        expect(value['source_revision'], source.revision);
        expect(value['historical'], isFalse);
      },
    );

    test(
      'an original removed during the run fails that publication only',
      () async {
        final now = DateTime.utc(2026, 10, 19);
        final source = SourceStore(MemoryLifePersistence(), now: () => now);
        await source.bind('fixture:self', 1);
        await source.select('chat', DateTime.utc(1970));
        await source.ingestPage(
          source.fence('chat'),
          [message('first', 'original')],
          nextPage: null,
          windowEnd: now,
        );
        await source.grantProcessing('p', 'profile', true);
        final publication = LocalPublicationContext(MemoryLifePersistence());
        await publication.open();
        final repository = ProfileRepository(
          MemoryLifePersistence(),
          publication,
          source,
        );
        final started = source.revision;
        final ref = source.messages('chat').single['evidence_id'];
        await source.ingestPage(
          source.fence('chat'),
          [
            {...message('first', ''), 'deleted': true},
          ],
          nextPage: null,
          windowEnd: now,
        );
        await expectLater(
          repository.publish(
            jsonEncode([
              {
                'key': 'event',
                'kind': 'timeline',
                'policy_revision': 2,
                'text': 'cites a removed message',
                'evidence_ids': [ref],
                'observed_at': now.toIso8601String(),
              },
            ]),
            sourceRevision: started,
            consentRevision: source.processingRevision,
            provider: 'p',
          ),
          throwsA(
            isA<StateError>().having((e) => e.message, 'code', 'stale_inputs'),
          ),
        );
        expect(repository.value, isNull);
      },
    );

    test(
      'saved pipeline stages outlive new messages, not a permission change',
      () async {
        FlutterSecureStorage.setMockInitialValues({});
        final disk = SecureContextPersistence(
          ProfilePipelineCheckpoint.storageKey,
        );
        await disk.write('{"kept":true}');
        await FeishuHost.invalidateDerivedProfile(preserveObservations: true);
        expect(await disk.read(), '{"kept":true}');
        await FeishuHost.invalidateDerivedProfile();
        expect(await disk.read(), 'null');
      },
    );
  });

  group('edits and accounts', () {
    Map<String, dynamic> message(String id, String text) => {
      'message_id': id,
      'sender': {'id_type': 'open_id', 'id': 'self'},
      'create_time': '${DateTime.utc(2026, 10, 19).millisecondsSinceEpoch}',
      'msg_type': 'text',
      'body': {
        'content': jsonEncode({'text': text}),
      },
    };

    test(
      'a record edited during the run is never published under its new text',
      () async {
        final now = DateTime.utc(2026, 10, 19);
        final source = SourceStore(MemoryLifePersistence(), now: () => now);
        await source.bind('fixture:self', 1);
        await source.select('chat', DateTime.utc(1970));
        Future<void> ingest(String text) => source.ingestPage(
          source.fence('chat'),
          [message('first', text)],
          nextPage: null,
          windowEnd: now,
        );
        await ingest('Project A');
        await source.grantProcessing('p', 'profile', true);
        final publication = LocalPublicationContext(MemoryLifePersistence());
        await publication.open();
        final repository = ProfileRepository(
          MemoryLifePersistence(),
          publication,
          source,
        );
        final original = source.messages('chat').single;
        final started = {
          original['evidence_id'] as String:
              ProfileRepository.evidenceFingerprint(original),
        };
        Future<void> publish() => repository.publish(
          jsonEncode([
            {
              'key': 'event',
              'kind': 'timeline',
              'policy_revision': 2,
              'text': 'about Project A',
              'evidence_ids': [original['evidence_id']],
              'observed_at': now.toIso8601String(),
            },
          ]),
          sourceRevision: source.revision,
          consentRevision: source.processingRevision,
          provider: 'p',
          expectedFingerprints: started,
        );
        await publish();
        expect(repository.value, isNotNull);
        await repository.clear();
        // Same id, time and author; only what it says changed.
        await ingest('Project B');
        await expectLater(
          publish(),
          throwsA(
            isA<StateError>().having((e) => e.message, 'code', 'stale_inputs'),
          ),
        );
        expect(repository.value, isNull);
      },
    );

    test(
      'what one account forgot is not shown or applied under another',
      () async {
        final now = DateTime.utc(2026, 10, 19);
        final source = SourceStore(MemoryLifePersistence(), now: () => now);
        await source.bind('fixture:first', 1);
        final publication = LocalPublicationContext(MemoryLifePersistence());
        await publication.open();
        final local = localEvidenceRecord(
          source: 'chat',
          id: 'm1',
          chat: 'main',
          relation: 'self',
          at: now,
          text: '本人在装机',
        );
        final repository = ProfileRepository(
          MemoryLifePersistence(),
          publication,
          source,
          localSources: [
            _Fixed([local]),
          ],
        );
        await repository.publish(
          jsonEncode([
            {
              'key': 'about',
              'kind': 'profile',
              'text': '在自己装机。',
              'evidence_ids': [local['evidence_id']],
            },
          ]),
          sourceRevision: source.revision,
          consentRevision: source.processingRevision,
          provider: 'p',
          withFeishu: false,
        );
        await repository.suppress('keywords', ['私密关键词']);
        expect(repository.suppressedRows, hasLength(1));
        await source.bind('fixture:second', 2);
        // The entry built on this phone stays; the first account's list does not.
        expect(repository.value, isNotNull);
        expect(repository.suppressedRows, isEmpty);
        expect(repository.suppressedNames, isEmpty);
        await repository.publish(
          '[]',
          sourceRevision: source.revision,
          consentRevision: source.processingRevision,
          provider: 'p',
          withFeishu: false,
        );
        await source.bind('fixture:first', 3);
        expect(repository.suppressedRows, isEmpty);
      },
    );
  });

  group('coordinator', () {
    ProfileGenerationCoordinator create(
      MemoryLifePersistence disk, {
      required Future<void> Function() generate,
      bool Function()? yieldTo,
      void Function()? onInspect,
    }) => ProfileGenerationCoordinator(
      persistence: disk,
      autoSchedule: false,
      retryBase: Duration.zero,
      roundDelay: Duration.zero,
      yieldTo: yieldTo,
      inspect: () async {
        onInspect?.call();
        return const ProfileGenerationSnapshot(
          scope: 'scope',
          complete: false,
          hasResult: false,
          covered: 0,
          total: 10,
        );
      },
      generate: ({required savedObservationsOnly, required maxNewBatches}) =>
          generate(),
      cancel: () {},
      failureCode: (error) => error is AgentFailure ? error.code : '$error',
    );

    test(
      'a failure while the app is in the background is not counted',
      () async {
        final disk = MemoryLifePersistence();
        late ProfileGenerationCoordinator coordinator;
        var rounds = 0;
        coordinator = create(
          disk,
          generate: () async {
            rounds++;
            // The app leaves the foreground mid-round; the connection drops.
            coordinator.setForeground(false);
            await Future<void>.delayed(Duration.zero);
            coordinator.setForeground(true);
            throw const AgentFailure('model_stream_interrupted');
          },
        );
        await coordinator.start();
        for (var round = 0; round < 5; round++) {
          await coordinator.poll();
          expect(coordinator.phase, ProfileGenerationPhase.continuing);
          expect(coordinator.code, isNull);
        }
        expect(rounds, 5);
        final record = jsonDecode(disk.value!) as Map;
        expect(record['retry_count'] ?? 0, 0);
        expect(record.containsKey('terminal_code'), isFalse);
        coordinator.dispose();
      },
    );

    test(
      'the same failure in the foreground still stops after three',
      () async {
        final disk = MemoryLifePersistence();
        final coordinator = create(
          disk,
          generate: () async =>
              throw const AgentFailure('model_stream_interrupted'),
        );
        await coordinator.start();
        for (var round = 0; round < 3; round++) {
          await coordinator.poll();
        }
        expect(coordinator.phase, ProfileGenerationPhase.blocked);
        expect(coordinator.code, 'model_stream_interrupted');
        coordinator.dispose();
      },
    );

    test('a failure the background does not explain still counts', () async {
      final disk = MemoryLifePersistence();
      late ProfileGenerationCoordinator coordinator;
      coordinator = create(
        disk,
        generate: () async {
          coordinator.setForeground(false);
          coordinator.setForeground(true);
          throw const AgentFailure('invalid_profile_json');
        },
      );
      await coordinator.start();
      for (var round = 0; round < 3; round++) {
        await coordinator.poll();
      }
      expect(coordinator.phase, ProfileGenerationPhase.blocked);
      coordinator.dispose();
    });

    test('a permission failure counts wherever the app is', () async {
      final disk = MemoryLifePersistence();
      late ProfileGenerationCoordinator coordinator;
      coordinator = create(
        disk,
        generate: () async {
          coordinator.setForeground(false);
          coordinator.setForeground(true);
          throw const AgentFailure('processing_consent_required');
        },
      );
      await coordinator.start();
      await coordinator.poll();
      expect(coordinator.phase, ProfileGenerationPhase.blocked);
      coordinator.dispose();
    });

    test(
      'a round the system ended in the background is not an attempt',
      () async {
        final disk = MemoryLifePersistence();
        final running = Completer<void>(), never = Completer<void>();
        var coordinator = create(
          disk,
          generate: () {
            running.complete();
            return never.future;
          },
        );
        await coordinator.start();
        unawaited(coordinator.poll());
        await running.future;
        coordinator.setForeground(false);
        await Future<void>.delayed(Duration.zero);
        expect(jsonDecode(disk.value!)['backgrounded'], isTrue);
        // The process dies here; three such launches must not block it.
        for (var launch = 0; launch < 3; launch++) {
          final saved = jsonDecode(disk.value!) as Map
            ..['status'] = 'running'
            ..['backgrounded'] = true;
          disk.value = jsonEncode(saved);
          coordinator = create(disk, generate: () async {});
          await coordinator.start();
          final record = jsonDecode(disk.value!) as Map;
          expect(record['retry_count'] ?? 0, 0);
          expect(record.containsKey('terminal_code'), isFalse);
          coordinator.dispose();
        }
      },
    );

    test('no round starts while a reply is streaming to the user', () async {
      final disk = MemoryLifePersistence();
      var chatting = true, inspected = 0, rounds = 0;
      final coordinator = create(
        disk,
        yieldTo: () => chatting,
        onInspect: () => inspected++,
        generate: () async => rounds++,
      );
      await coordinator.start();
      await coordinator.poll();
      expect(inspected, 0);
      expect(rounds, 0);
      chatting = false;
      await coordinator.poll();
      expect(rounds, 1);
      coordinator.dispose();
    });
  });

  group('diary', () {
    test(
      'a paragraph shows as soon as its line is written and checked',
      () async {
        final now = DateTime(2026, 11, 25, 9);
        final disk = MemoryLifePersistence();
        final source = DiarySource(
          id: 'message:a',
          kind: 'user_message',
          text: '今天把显卡电源装好了',
          time: now.subtract(const Duration(days: 1)),
        );
        final shown = <String>[];
        final release = Completer<void>();
        late final LocalDiary diary;
        diary = LocalDiary(
          persistence: disk,
          now: () => now,
          material: () =>
              DiaryMaterial(ids: {source.id}, sources: () => [source]),
          model: (_, _) async => throw StateError('unused'),
          streamModel: (messages, cancelled, onText) async {
            expect(messages.first['content'], contains('每段单独占一行'));
            const first = '{"text":"你今天把显卡电源装好了。","refs":["s1"]}\n';
            onText(first.substring(0, 20));
            expect(diary.entries, isEmpty);
            onText(first);
            shown.add(diary.entries.single.text);
            // Shown, but not yet an entry anything else may read.
            expect(diary.writtenEntries, isEmpty);
            // Nothing is saved until the entry is whole.
            expect(disk.value ?? '', isNot(contains('显卡电源装好了。')));
            await release.future;
            const second = '{"text":"我替你高兴。","refs":["s1"]}';
            onText('$first{broken\n$second\n');
            shown.add(diary.entries.single.text);
            return '$first{broken\n$second';
          },
        );
        await diary.open();
        final checking = diary.check();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        release.complete();
        await checking;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(shown.first, '你今天把显卡电源装好了。');
        // The broken line cost only itself.
        expect(shown.last, '你今天把显卡电源装好了。\n\n我替你高兴。');
        expect(diary.state, 'written');
        expect(diary.entries.single.text, shown.last);
        expect(disk.value, contains('我替你高兴。'));
        diary.dispose();
      },
    );
  });
}
