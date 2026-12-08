import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/connectors/feishu/api.dart';
import 'package:nova_mobile/connectors/feishu/auth.dart';
import 'package:nova_mobile/connectors/feishu/host.dart';
import 'package:nova_mobile/context/profile_agent.dart';
import 'package:nova_mobile/context/profile_generation_coordinator.dart';
import 'package:nova_mobile/context/profile_pipeline_checkpoint.dart';
import 'package:nova_mobile/context/profile_observation_checkpoint.dart';
import 'package:nova_mobile/context/secure_persistence.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

class _Models extends ModelSettings {
  _Models(this.configuration);
  final ModelConfiguration configuration;
  @override
  Future<ModelConfiguration?> read() async => configuration;
}

class _Fixture {
  final counts = <String, int>{};
  final bodies = <String, List<Map<String, dynamic>>>{};
  late HttpServer server;
  late FeishuHost host;
  late SourceStore sources;
  late LocalPublicationContext publication;
  late _Models models;
  bool failSecondCompose = true;
  bool retitle = false;
  bool replacedSecond = false;
  bool failCompaction = false;
  bool invalidCompaction = false;
  bool failSelection = false;
  bool revokeDuringCompaction = false;
  String? profileAtRevocation;
  bool revokeDuringReview = false;
  bool reviewDropsAll = false;
  bool revoked = false;
  final now = DateTime.now().toUtc().subtract(const Duration(minutes: 1));
  String get provider => '${models.configuration.endpoint}|fixture';
  ProfileAgent createAgent() => ProfileAgent(host, publication, models);

  Future<void> open() async {
    FlutterSecureStorage.setMockInitialValues({});
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final auth = FeishuAuth(
      MemoryLifePersistence()
        ..value = jsonEncode({
          'version': 1,
          'generation': 1,
          'app': {
            'brand': 'feishu',
            'app_id': 'fixture',
            'secret': 'synthetic',
          },
          'identity': {'open_id': 'self'},
          'credential': {
            'access_token': 'synthetic',
            'expires_at': now
                .add(const Duration(days: 1))
                .millisecondsSinceEpoch,
          },
        }),
      FeishuApi(),
      now: () => now,
    );
    await auth.open();
    sources = SourceStore(MemoryLifePersistence(), now: () => now);
    await sources.bind(auth.identityKey, auth.generation);
    await sources.select('c', now.subtract(const Duration(days: 1)));
    await sources.ingestPage(
      sources.fence('c'),
      List.generate(
        6,
        (i) => {
          'message_id': 'm$i',
          'sender': {'id_type': 'open_id', 'id': 'self'},
          'create_time': '${now.millisecondsSinceEpoch + i}',
          'msg_type': 'text',
          'body': {
            'content': jsonEncode({
              'text': '本人关注项目核验；本人完成项目核验 $i ${'甲' * 13000}',
            }),
          },
        },
      ),
      nextPage: null,
      windowEnd: now.add(const Duration(minutes: 1)),
    );
    models = _Models(
      ModelConfiguration(
        endpoint: 'http://127.0.0.1:${server.port}/v1',
        model: 'fixture',
        key: 'synthetic',
      ),
    );
    await sources.grantProcessing(provider, 'profile', true);
    publication = LocalPublicationContext(MemoryLifePersistence());
    await publication.open();
    host = FeishuHost(auth: auth, sources: sources);
    addTearDown(host.dispose);
    server.listen((request) async {
      try {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        final messages = body['messages'] as List;
        final input = Map<String, dynamic>.from(
          jsonDecode(messages.last['content'] as String) as Map,
        );
        final instructions = messages.first['content'] as String;
        final stage = input.containsKey('allowed_evidence_ids')
            ? 'observations'
            : input.containsKey('allowed_indices')
            ? 'timeline_select'
            : input.containsKey('topics') && !input.containsKey('messages')
            ? 'timeline_reconcile'
            : input.containsKey('history_complete') &&
                  input.containsKey('messages')
            ? (input.containsKey('draft')
                  ? 'timeline_review'
                  : 'timeline_compose')
            : 'profile_compact';
        counts[stage] = (counts[stage] ?? 0) + 1;
        bodies.putIfAbsent(stage, () => []).add(input);
        if (stage == 'profile_compact' && revokeDuringCompaction) {
          revoked = true;
          profileAtRevocation = await SecureContextPersistence(
            'nova.profile.local.v1',
          ).read();
          await sources.grantProcessing(provider, 'profile', false);
        }
        if (stage == 'profile_compact' && failCompaction ||
            stage == 'timeline_select' && failSelection) {
          request.response.statusCode = 503;
          await request.response.close();
          return;
        }
        Map<String, dynamic> response;
        if (stage == 'observations') {
          final ids = input['allowed_evidence_ids'] as List;
          response = {
            'work': [
              {'title': '项目核验', 'text': '本人完成项目核验', 'refs': ids},
            ],
            'keywords': [
              {'text': '核验', 'refs': ids},
            ],
          };
        } else if (stage == 'timeline_select') {
          final rows = input['records'] as List;
          // Full 13k originals pack three per raw screening batch without truncation.
          expect(rows, hasLength(3));
          expect(
            rows.every((row) => (row['text'] as String).length > 13000),
            true,
          );
          final indices = rows.map((row) => row['key']).toList();
          expect(input['allowed_indices'], indices);
          response = {
            'topics': [
              {'title': '项目核验${indices.first}', 'observation_indices': indices},
            ],
          };
        } else if (stage == 'timeline_reconcile') {
          // Only new topics are asked about (07): two on a first build, one
          // when the other group survived an edit.
          final topics = input['topics'] as List;
          expect(topics.length, inInclusiveRange(1, 2));
          response = {
            'new_groups': [
              for (final topic in topics)
                {
                  'members': [topic['id']],
                },
            ],
          };
        } else if (stage == 'timeline_compose' || stage == 'timeline_review') {
          final originals = input['messages'] as List;
          expect(originals.length, 3);
          expect(
            originals.every((r) => (r['text'] as String).length > 13000),
            true,
          );
          final second = originals.any((r) => r['evidence_id'] == 'e4');
          // Fails the second writing request of the run, whichever batch it
          // is: batches go in group id order (07), which follows durable ids.
          final secondRequest = counts['timeline_compose'] == 2;
          if (stage == 'timeline_compose' &&
              secondRequest &&
              failSecondCompose) {
            request.response.statusCode = 503;
            await request.response.close();
            return;
          }
          if (stage == 'timeline_review' && revokeDuringReview && !revoked) {
            revoked = true;
            profileAtRevocation = await SecureContextPersistence(
              'nova.profile.local.v1',
            ).read();
            await sources.grantProcessing(provider, 'profile', false);
          }
          if (stage == 'timeline_review' && reviewDropsAll) {
            response = {'timeline': <Object>[]};
            request.response.headers.contentType = ContentType(
              'text',
              'event-stream',
            );
            request.response.add(
              utf8.encode(
                'data: ${jsonEncode({
                  'choices': [
                    {
                      'delta': {'content': jsonEncode(response)},
                    },
                  ],
                })}\n\ndata: [DONE]\n\n',
              ),
            );
            await request.response.close();
            return;
          }
          final id = originals.last['evidence_id'];
          final quote = (originals.last['text'] as String)
              .split(' ')
              .take(2)
              .join(' ');
          response = {
            'timeline': [
              {
                'evidence_ids': [id],
                'time_ref': id,
                'brief': {
                  'kind': 'progress',
                  'category': '进展',
                  'title':
                      '${second ? (replacedSecond ? '丙事项已完成核验' : '乙事项已完成核验') : '甲事项已完成核验'}${retitle ? '（复核）' : ''}',
                  'status_label': '已核验',
                  'facts': [
                    {'text': '本人完成了这项项目核验。', 'ref': id, 'quote': quote},
                  ],
                  'why_now': second
                      ? (replacedSecond ? '丙专属背景已经明确。' : '乙专属背景已经明确。')
                      : '本人关注的核验结果已经明确。',
                  'next_steps': [],
                  'uncertainty': '',
                  'temporal': {'kind': 'unknown', 'dates': []},
                },
              },
            ],
          };
        } else if (invalidCompaction) {
          response = {'profile': 'invalid'};
        } else {
          expect(instructions, contains('画像整理'));
          response = {
            'about': '本人关注项目核验。',
            for (final section in ['work', 'interests', 'keywords'])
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
        }
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        request.response.add(
          utf8.encode(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': jsonEncode(response)},
                },
              ],
            })}\n\ndata: [DONE]\n\n',
          ),
        );
        await request.response.close();
      } on HttpException {
        if (!revoked) rethrow;
      } on SocketException {
        if (!revoked) rethrow;
      }
    });
  }

  Future<void> seedProfile(ProfileAgent agent) async {
    await agent.repository.open();
    final original = sources.readAuthorizedEvidence(provider, 'profile').first;
    await agent.repository.publish(
      jsonEncode([
        {
          'kind': 'profile',
          'key': 'about',
          'text': '本人关注项目核验。',
          'evidence_ids': [original['evidence_id']],
        },
      ]),

      sourceRevision: sources.revision,
      consentRevision: sources.processingRevision,
      provider: provider,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final upgradedCache in [false, true]) {
    test(
      'coordinator collects after ${upgradedCache ? 'upgraded' : 'empty'} observation cache miss',
      () async {
        final fixture = _Fixture()..failSecondCompose = false;
        await fixture.open();
        final agent = fixture.createAgent();
        addTearDown(agent.dispose);
        if (upgradedCache) {
          await agent.run(maxNewBatches: 1);
          final storage = SecureContextPersistence(
            ProfileObservationCheckpoint.incrementalStorageKey,
          );
          final legacy = jsonDecode((await storage.read())!) as Map;
          expect(legacy['batches'], isNotEmpty);
          // A cache from the observation-fact recipe never feeds candidates.
          legacy['scope'] = 'profile-observations-v4-relevance';
          for (final batch in (legacy['batches'] as Map).values) {
            for (final fact in batch as List) {
              (fact as Map)
                ..clear()
                ..addAll(<String, dynamic>{
                  'text': '【事】本人完成项目核验',
                  'relevance': 'ongoing_work',
                  'refs': ['e1'],
                });
            }
          }
          await storage.write(jsonEncode(legacy));
        }
        final observationsBefore = fixture.counts['observations'] ?? 0;
        final disk = MemoryLifePersistence();
        var time = DateTime.now();
        final calls = <bool>[];
        final coordinator = ProfileGenerationCoordinator(
          persistence: disk,
          autoSchedule: false,
          now: () => time,
          inspect: agent.inspectGeneration,
          generate:
              ({required savedObservationsOnly, required maxNewBatches}) async {
                calls.add(savedObservationsOnly);
                await agent.run(
                  savedObservationsOnly: savedObservationsOnly,
                  maxNewBatches: maxNewBatches,
                );
              },
          processedRecords: () =>
              agent.lastCoverage['validated_observation_records'] ?? 0,
          cancel: agent.cancel,
          failureCode: profileRunErrorCode,
        );
        addTearDown(coordinator.dispose);
        await coordinator.start();
        await coordinator.poll();
        expect(calls, [true]);
        expect(coordinator.phase, ProfileGenerationPhase.continuing);
        expect(coordinator.code, isNull);
        expect(jsonDecode(disk.value!)['stage'], 'collect');
        expect(
          (agent.repository.value!['entries'] as List).where(
            (e) => e['kind'] == 'timeline',
          ),
          isNotEmpty,
        );
        time = time.add(const Duration(seconds: 5));
        await coordinator.poll();
        expect(calls, [true, false]);
        expect(fixture.counts['observations'], greaterThan(observationsBefore));
        expect(coordinator.phase, isNot(ProfileGenerationPhase.failed));
      },
    );
  }

  for (final metadata in ['links', 'sender']) {
    test('Timeline reconsiders $metadata-only source refresh', () async {
      final fixture = _Fixture()..failSecondCompose = false;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      Future<void> refresh(String sender, {bool forwarded = false}) =>
          fixture.sources.ingestPage(
            fixture.sources.fence('c'),
            [
              {
                'message_id': 'm5',
                'sender': {'id_type': 'open_id', 'id': sender},
                'create_time': '${fixture.now.millisecondsSinceEpoch + 5}',
                'msg_type': 'text',
                if (forwarded) 'upper_message_id': 'm4',
                'body': {
                  'content': jsonEncode({
                    'text': '本人关注项目核验；本人完成项目核验 5 ${'甲' * 13000}',
                  }),
                },
              },
            ],
            nextPage: null,
            windowEnd: fixture.now.add(const Duration(minutes: 1)),
          );
      if (metadata == 'sender') await refresh('other-before');
      await agent.run();
      final before = fixture.counts['timeline_compose']!;
      await refresh(
        metadata == 'sender' ? 'other-after' : 'self',
        forwarded: metadata == 'links',
      );
      await agent.run();
      expect(fixture.counts['timeline_compose'], greaterThan(before));
      expect(
        fixture.bodies['timeline_compose']!.last['context']['new_input_ids'],
        ['e6'],
      );
    });
  }

  test(
    'Timeline input basis detects edits and does not cross consent scopes',
    () async {
      final fixture = _Fixture()..failSecondCompose = false;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      await agent.run();
      expect(agent.repository.value!['timeline_input_basis'], hasLength(6));
      for (final input in fixture.bodies['timeline_compose']!) {
        expect(input['context'].containsKey('prior_cards'), false);
        expect(input['context'].containsKey('new_input_ids'), false);
      }
      final before = Map<String, int>.from(fixture.counts);
      await agent.run();
      expect(fixture.counts, before);
      final firstKeys = (agent.repository.value!['entries'] as List)
          .where((e) => e['kind'] == 'timeline')
          .map((e) => e['key'])
          .toSet();
      await fixture.sources.ingestPage(
        fixture.sources.fence('c'),
        [
          {
            'message_id': 'm0',
            'sender': {'id_type': 'open_id', 'id': 'self'},
            'create_time': '${fixture.now.millisecondsSinceEpoch}',
            'msg_type': 'text',
            'body': {
              'content': jsonEncode({
                'text': '本人关注项目核验；本人完成项目核验 0 已复核 ${'甲' * 13000}',
              }),
            },
          },
        ],
        nextPage: null,
        windowEnd: fixture.now.add(const Duration(minutes: 1)),
      );
      await agent.run();
      final context =
          fixture.bodies['timeline_compose']!.last['context'] as Map;
      expect(context['new_input_ids'], ['e1']);
      // 07: the batch sees only the published cards of its own groups.
      final shown = (context['prior_cards'] as List)
          .map((c) => c['id'])
          .toSet();
      expect(shown, isNotEmpty);
      expect(firstKeys.containsAll(shown), isTrue);
      expect(shown.length, lessThan(firstKeys.length));
      expect(agent.repository.value!['timeline_input_basis'], hasLength(6));
      await fixture.sources.grantProcessing(fixture.provider, 'profile', false);
      await fixture.sources.grantProcessing(fixture.provider, 'profile', true);
      await agent.run();
      expect(
        fixture.bodies['timeline_compose']!.last['context'].containsKey(
          'prior_cards',
        ),
        true,
      );
      final afterConsentCycle = (agent.repository.value!['entries'] as List)
          .where((e) => e['kind'] == 'timeline')
          .toList();
      expect(afterConsentCycle, hasLength(2));
      expect(afterConsentCycle.map((e) => e['key']).toSet(), firstKeys);
      expect(
        fixture.bodies['timeline_compose']!.last['context'].containsKey(
          'new_input_ids',
        ),
        false,
      );
    },
  );

  test(
    'a failed compaction keeps Timeline and the appended profile, and retries',
    () async {
      final fixture = _Fixture()
        ..failSecondCompose = false
        ..invalidCompaction = true;
      await fixture.open();
      final first = fixture.createAgent();
      await first.run();
      expect(fixture.counts, {
        'observations': 6,
        'profile_compact': 1,
        'timeline_select': 2,
        'timeline_reconcile': 1,
        'timeline_compose': 2,
        'timeline_review': 2,
      });
      final published = first.repository.value!;
      final entries = published['entries'] as List;
      expect(entries.where((e) => e['kind'] == 'timeline'), hasLength(2));
      // Appended items are published without the compaction's about.
      expect(
        entries.singleWhere((e) => e['key'] == 'work')['text'],
        contains('项目核验'),
      );
      expect(entries.where((e) => e['key'] == 'about'), isEmpty);
      expect(published['coverage']['profile_compaction_failed'], 1);
      expect(published['coverage']['profile_pending'], 0);
      expect(published['profile_state']['appended_since_compaction'], 2);
      expect(published['profile_state'].containsKey('compacted_on'), isFalse);
      final receipt = jsonDecode(
        (await SecureContextPersistence(ProfileAgent.receiptKey).read())!,
      );
      expect(receipt['status'], 'completed');
      first.dispose();
      fixture.invalidCompaction = false;
      final next = fixture.createAgent();
      addTearDown(next.dispose);
      await next.run(savedObservationsOnly: true);
      expect(fixture.counts['profile_compact'], 2);
      expect(fixture.counts['observations'], 6);
      final compacted = next.repository.value!;
      expect(
        (compacted['entries'] as List).singleWhere(
          (e) => e['key'] == 'about',
        )['text'],
        '本人关注项目核验。',
      );
      expect(compacted['profile_state']['appended_since_compaction'], 0);
      // Compacted today: a further run does not ask again.
      final beforeReplay = Map<String, int>.from(fixture.counts);
      await next.run(savedObservationsOnly: true);
      expect(fixture.counts, beforeReplay);
      // An explicit retry compacts again the same day.
      next.requestCompaction();
      await next.run(savedObservationsOnly: true);
      expect(fixture.counts['profile_compact'], 3);
    },
  );

  test(
    'an explicit retry and a new local day reopen a completed profile through the coordinator',
    () async {
      final fixture = _Fixture()..failSecondCompose = false;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      await agent.run();
      expect((await agent.inspectGeneration())!.complete, true);
      var time = DateTime.now();
      var generations = 0;
      final coordinator = ProfileGenerationCoordinator(
        persistence: MemoryLifePersistence(),
        autoSchedule: false,
        now: () => time,
        inspect: agent.inspectGeneration,
        onExplicitRetry: agent.requestCompaction,
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              generations++;
              await agent.run(
                savedObservationsOnly: savedObservationsOnly,
                maxNewBatches: maxNewBatches,
              );
            },
        processedRecords: () =>
            agent.lastCoverage['validated_observation_records'] ?? 0,
        cancel: agent.cancel,
        failureCode: profileRunErrorCode,
      );
      addTearDown(coordinator.dispose);
      await coordinator.start();
      await coordinator.poll();
      expect(generations, 0);
      expect(coordinator.phase, ProfileGenerationPhase.ready);
      final compactions = fixture.counts['profile_compact']!;

      // The user asks for a tidy-up on a finished profile.
      await coordinator.retry();
      expect((await agent.inspectGeneration())!.complete, false);
      await coordinator.poll();
      expect(generations, 1);
      expect(fixture.counts['profile_compact'], compactions + 1);
      expect(coordinator.phase, ProfileGenerationPhase.ready);
      // The request was consumed once its outcome was saved.
      time = time.add(const Duration(minutes: 1));
      await coordinator.poll();
      expect(generations, 1);

      // Items appended on an earlier local day are compacted with no new input.
      final disk = SecureContextPersistence('nova.profile.local.v1');
      final stored = jsonDecode((await disk.read())!) as Map<String, dynamic>;
      stored['profile_state'] = {
        ...stored['profile_state'] as Map,
        'compacted_on': '2000-01-01',
        'appended_since_compaction': 1,
      };
      await disk.write(jsonEncode(stored));
      await agent.repository.open();
      expect((await agent.inspectGeneration())!.complete, false);
      time = time.add(const Duration(minutes: 1));
      await coordinator.poll();
      expect(generations, 2);
      expect(fixture.counts['profile_compact'], compactions + 2);
      expect(coordinator.phase, ProfileGenerationPhase.ready);
      expect(
        agent.repository.value!['profile_state']['compacted_on'],
        isNot('2000-01-01'),
      );
    },
  );

  test(
    'profile text derived from an edited message never reaches a model again',
    () async {
      final fixture = _Fixture()..failSecondCompose = false;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      await agent.run();
      final before = agent.repository.value!['entries'] as List;
      expect(before.where((e) => e['key'] == 'about'), hasLength(1));
      // Every appended item cites the edited message.
      await fixture.sources.ingestPage(
        fixture.sources.fence('c'),
        [
          {
            'message_id': 'm0',
            'sender': {'id_type': 'open_id', 'id': 'self'},
            'create_time': '${fixture.now.millisecondsSinceEpoch}',
            'msg_type': 'text',
            'body': {
              'content': jsonEncode({'text': '本人改写了这条消息 ${'乙' * 13000}'}),
            },
          },
        ],
        nextPage: null,
        windowEnd: fixture.now.add(const Duration(minutes: 1)),
      );
      final observationsBefore = fixture.bodies['observations']!.length;
      await agent.run();
      final observations = fixture.bodies['observations']!.skip(
        observationsBefore,
      );
      expect(observations, isNotEmpty);
      for (final input in observations) {
        expect(input['existing'], isEmpty);
      }
      final compaction = fixture.bodies['profile_compact']!.last;
      // The old about was derived from the edited message: it is regenerated.
      expect(compaction['about'], '');
    },
  );

  test(
    'a compaction transport failure publishes appended items and Timeline, then backs off',
    () async {
      final fixture = _Fixture()
        ..failSecondCompose = false
        ..failCompaction = true;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      await agent.run();
      var published = agent.repository.value!;
      final entries = published['entries'] as List;
      expect(entries.where((e) => e['kind'] == 'timeline'), hasLength(2));
      expect(entries.where((e) => e['key'] == 'work'), hasLength(1));
      expect(published['profile_state']['compaction_failures'], 1);
      expect((await agent.inspectGeneration())!.complete, false);
      for (var run = 2; run <= 3; run++) {
        await agent.run(savedObservationsOnly: true);
        published = agent.repository.value!;
        expect(published['profile_state']['compaction_failures'], run);
      }
      // Three failures today: the profile counts as done until tomorrow.
      expect((await agent.inspectGeneration())!.complete, true);
      final attempts = fixture.counts['profile_compact'];
      await agent.run(savedObservationsOnly: true);
      expect(fixture.counts['profile_compact'], attempts);
    },
  );

  test(
    'production pipeline preserves first reviewed batch and resumes only unfinished paid stages',
    () async {
      final fixture = _Fixture();
      await fixture.open();
      final first = fixture.createAgent();
      await fixture.seedProfile(first);
      await expectLater(first.run(), throwsA(isA<AgentFailure>()));
      expect(fixture.counts, {
        'observations': 6,
        'timeline_select': 2,
        'timeline_reconcile': 1,
        'timeline_compose': 2,
        'timeline_review': 1,
        'profile_compact': 1,
      });
      final partial = first.repository.value!;
      expect(
        (partial['entries'] as List)
            .where((e) => e['kind'] == 'timeline')
            .length,
        1,
      );
      expect(
        (partial['entries'] as List).singleWhere(
          (e) => e['key'] == 'about',
        )['text'],
        '本人关注项目核验。',
      );
      expect(partial['partial'], true);
      expect(partial['timeline_input_basis'], hasLength(3));
      expect(partial['coverage']['timeline_completed_batches'], 1);
      expect(partial['coverage']['timeline_pending_batches'], 1);
      // The first batch written (group id order) holds three originals; the
      // profile's only reference, the earliest original, is in the other.
      expect(partial['coverage']['final_original_records'], 4);
      final state = await first.inspectGeneration();
      expect(state!.pendingOutput, true);
      expect(state.complete, false);
      final savedObservations = await SecureContextPersistence(
        ProfileObservationCheckpoint.storageKey,
      ).read();
      expect(savedObservations, isNot('null'));
      final savedStages = await SecureContextPersistence(
        ProfilePipelineCheckpoint.storageKey,
      ).read();
      // Timeline stages and the group index (07) only; the appended profile
      // lives in the publication.
      expect((jsonDecode(savedStages!)['entries'] as Map).length, 6);
      first.dispose();
      fixture.failSecondCompose = false;
      final next = fixture.createAgent();
      addTearDown(next.dispose);
      await next.run(savedObservationsOnly: true);
      expect(fixture.counts, {
        'observations': 6,
        'timeline_select': 2,
        'timeline_reconcile': 1,
        'timeline_compose': 3,
        'timeline_review': 2,
        'profile_compact': 1,
      });
      final completed = next.repository.value!;
      expect(
        (completed['entries'] as List)
            .where((e) => e['kind'] == 'timeline')
            .length,
        2,
      );
      expect(
        (completed['entries'] as List).singleWhere(
          (e) => e['key'] == 'about',
        )['text'],
        '本人关注项目核验。',
      );
      expect(
        (completed['entries'] as List).singleWhere(
          (e) => e['key'] == 'work',
        )['text'],
        contains('项目核验'),
      );
      // 07: the resumed round writes only the group still left; the group
      // published in the first round is not even replayed.
      expect(completed['coverage']['timeline_dirty_groups'], 1);
      expect(completed['coverage']['timeline_completed_batches'], 1);
      expect(completed['coverage']['timeline_pending_batches'], 0);
      expect(completed['coverage']['profile_pending'], 0);
      expect(completed['partial'], false);
      final finalState = await next.inspectGeneration();
      expect(finalState!.pendingOutput, false);
      expect(finalState.complete, true);
      final receipt = jsonDecode(
        (await SecureContextPersistence(ProfileAgent.receiptKey).read())!,
      );
      expect(receipt['status'], 'completed');
      expect(receipt['coverage']['timeline_pending_batches'], 0);
    },
  );

  test(
    'first Timeline selection failure leaves fresh Profile durable and cached',
    () async {
      final fixture = _Fixture()
        ..failSelection = true
        ..failSecondCompose = false;
      await fixture.open();
      final first = fixture.createAgent();
      await expectLater(first.run(), throwsA(isA<AgentFailure>()));
      final partial = first.repository.value!;
      expect((partial['entries'] as List).map((e) => e['key']), [
        'about',
        'work',
        'keywords',
      ]);
      expect(partial['partial'], true);
      expect(partial['coverage']['profile_pending'], 0);
      expect(partial['coverage']['timeline_pending'], 1);
      expect(partial['coverage']['timeline_pending_batches'], isNull);
      expect((await first.inspectGeneration())!.pendingOutput, true);
      first.dispose();
      fixture.failSelection = false;
      final next = fixture.createAgent();
      addTearDown(next.dispose);
      await next.run(savedObservationsOnly: true);
      expect(fixture.counts['profile_compact'], 1);
      expect(next.repository.value!['coverage']['timeline_pending'], 0);
      expect(next.repository.value!['partial'], false);
    },
  );

  test(
    'a failed compaction never turns a Timeline network failure terminal',
    () async {
      final fixture = _Fixture()..invalidCompaction = true;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      await expectLater(
        agent.run(),
        throwsA(
          isA<ModelRequestFailure>().having(
            profileRunErrorCode,
            'code',
            'model_http_503',
          ),
        ),
      );
      final receipt = jsonDecode(
        (await SecureContextPersistence(ProfileAgent.receiptKey).read())!,
      );
      expect(receipt['error_code'], 'model_http_503');
      expect(receipt.containsKey('profile_validation_error'), isFalse);
      expect(agent.repository.value!['coverage']['profile_pending'], 0);
      expect(agent.repository.value!['coverage']['timeline_pending'], 1);
    },
  );

  test(
    'revocation during profile compaction prevents publication and Timeline',
    () async {
      final fixture = _Fixture()..revokeDuringCompaction = true;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      await fixture.seedProfile(agent);
      await expectLater(
        agent.run(),
        throwsA(anyOf(isA<AgentFailure>(), isA<StateError>())),
      );
      expect(fixture.revoked, true);
      expect(fixture.counts['timeline_select'], isNull);
      expect(
        await SecureContextPersistence('nova.profile.local.v1').read(),
        fixture.profileAtRevocation,
      );
      expect(
        await SecureContextPersistence(
          ProfilePipelineCheckpoint.storageKey,
        ).read(),
        'null',
      );
    },
  );

  test(
    'production revocation blocks cached processing and unpublished review output',
    () async {
      final fixture = _Fixture()..revokeDuringReview = true;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      await fixture.seedProfile(agent);
      await expectLater(
        agent.run(),
        throwsA(anyOf(isA<AgentFailure>(), isA<StateError>())),
      );
      expect(fixture.revoked, true);
      expect(fixture.counts['timeline_compose'], 1);
      expect(fixture.counts['timeline_review'], 1);
      expect(
        await SecureContextPersistence('nova.profile.local.v1').read(),
        fixture.profileAtRevocation,
      );
      expect(
        await SecureContextPersistence(
          ProfilePipelineCheckpoint.storageKey,
        ).read(),
        'null',
      );
      final previous = Map<String, int>.from(fixture.counts);
      await expectLater(
        agent.run(savedObservationsOnly: true),
        throwsA(isA<StateError>()),
      );
      expect(fixture.counts, previous);
    },
  );

  test(
    'removed chat evidence never reaches model input as prior cards',
    () async {
      final fixture = _Fixture()..failSecondCompose = false;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      await agent.run();
      final cards = (agent.repository.value!['entries'] as List)
          .where((e) => e['kind'] == 'timeline')
          .toList();
      expect(cards, hasLength(2));
      final removed = cards.singleWhere(
        (e) => (e['brief']['title'] as String).startsWith('乙'),
      );
      final removedRefs = (removed['evidence_ids'] as List).toSet();
      final before = {
        for (final entry in fixture.bodies.entries)
          entry.key: entry.value.length,
      };
      // Deleting the source messages makes only that card's evidence unavailable.
      await fixture.sources.ingestPage(
        fixture.sources.fence('c'),
        [
          for (var i = 3; i < 6; i++)
            {
              'message_id': 'm$i',
              'deleted': true,
              'sender': {'id_type': 'open_id', 'id': 'self'},
              'create_time': '${fixture.now.millisecondsSinceEpoch + i}',
              'msg_type': 'text',
            },
        ],
        nextPage: null,
        windowEnd: fixture.now.add(const Duration(minutes: 1)),
      );
      fixture.replacedSecond = true;
      await fixture.sources.ingestPage(
        fixture.sources.fence('c'),
        [
          for (var i = 6; i < 9; i++)
            {
              'message_id': 'm$i',
              'sender': {'id_type': 'open_id', 'id': 'self'},
              'create_time': '${fixture.now.millisecondsSinceEpoch + i}',
              'msg_type': 'text',
              'body': {
                'content': jsonEncode({
                  'text': '本人关注项目核验；本人完成项目核验 $i ${'甲' * 13000}',
                }),
              },
            },
        ],
        nextPage: null,
        windowEnd: fixture.now.add(const Duration(minutes: 2)),
      );
      expect(
        fixture.sources
            .messagesByEvidenceIds(removedRefs)
            .where((m) => m['status'] == 'available'),
        isEmpty,
      );
      await agent.run();
      final later = [
        for (final entry in fixture.bodies.entries)
          ...entry.value.skip(before[entry.key] ?? 0),
      ];
      expect(
        fixture.counts['timeline_compose'],
        greaterThan(before['timeline_compose']!),
      );
      // 07: prior cards go only to their own group's batch; the new messages
      // form a new group, which owns none.
      final wire = jsonEncode(later);
      expect(wire, isNot(contains(removed['brief']['title'])));
      expect(wire, isNot(contains('乙专属背景')));
      expect(wire, isNot(contains(removed['key'])));
      final offered = later
          .map((input) => (input['context'] as Map?)?['prior_cards'])
          .whereType<List>()
          .expand((cards) => cards)
          .map((card) => card['id']);
      expect(offered, isNot(contains(removed['key'])));
    },
  );

  test(
    'a revision the review drops puts the published card back as it was',
    () async {
      // The second round hands the first round's cards to the writer, in
      // this round's terms (publication would fail as ungrounded otherwise).
      // A rewrite the review then drops leaves the published card as it was:
      // the review rejected the rewrite, not the matter.
      final fixture = _Fixture()..failSecondCompose = false;
      await fixture.open();
      final agent = fixture.createAgent();
      addTearDown(agent.dispose);
      await agent.run();
      List<Map> timeline() => [
        for (final entry in agent.repository.value!['entries'] as List)
          if (entry['kind'] == 'timeline') entry as Map,
      ];
      final before = jsonEncode(timeline());
      expect(timeline(), hasLength(2));
      for (final card in timeline()) {
        final ids = card['evidence_ids'] as List;
        expect(ids.every((id) => !(id as String).startsWith('e')), isTrue);
        for (final fact in card['brief']['facts'] as List) {
          expect(ids, contains(fact['ref']));
        }
      }
      await fixture.sources.ingestPage(
        fixture.sources.fence('c'),
        [
          {
            // An edit of a message the card does not cite: the batch is
            // written again and its card revises the published one.
            'message_id': 'm0',
            'sender': {'id_type': 'open_id', 'id': 'self'},
            'create_time': '${fixture.now.millisecondsSinceEpoch}',
            'msg_type': 'text',
            'body': {
              'content': jsonEncode({
                'text': '本人关注项目核验；本人完成项目核验 0 已复核 ${'甲' * 13000}',
              }),
            },
          },
        ],
        nextPage: null,
        windowEnd: fixture.now.add(const Duration(minutes: 1)),
      );
      fixture.reviewDropsAll = true;
      final reviews = fixture.counts['timeline_review'] ?? 0;
      await agent.run();
      expect(fixture.counts['timeline_review'], greaterThan(reviews));
      expect(
        fixture.bodies['timeline_compose']!.last['context']['prior_cards'],
        isNotEmpty,
      );
      // Both cards as they were (in any order): the edited record's group
      // was written again, but the review dropped its rewrite.
      expect(
        {for (final card in timeline()) jsonEncode(card)},
        {for (final card in jsonDecode(before) as List) jsonEncode(card)},
      );
    },
  );
}
