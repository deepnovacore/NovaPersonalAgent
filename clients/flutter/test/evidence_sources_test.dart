import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/connectors/feishu/host.dart';
import 'package:nova_mobile/context/evidence_source.dart';
import 'package:nova_mobile/context/host_cards.dart';
import 'package:nova_mobile/context/local_evidence_sources.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/context/profile_agent.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/profile_tool.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/personal/local_diary.dart';
import 'package:nova_mobile/sync/sources_log.dart';

import 'local_life_test.dart' show MemoryLifePersistence;

class FixedSource implements EvidenceSource {
  FixedSource(this.id, this.rows, {this.ready = true});
  @override
  final String id;
  List<Map<String, dynamic>> rows;
  @override
  bool ready;
  @override
  String name(String language) => language == 'zh' ? '对话' : 'Conversations';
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

class FixedModels extends ModelSettings {
  FixedModels(this.configuration);
  final ModelConfiguration? configuration;
  @override
  Future<ModelConfiguration?> read() async => configuration;
}

final now = DateTime(2026, 11, 26, 9);

Map<String, dynamic> said(String id, String text, {DateTime? at}) =>
    localEvidenceRecord(
      source: 'chat',
      id: id,
      chat: 'main',
      relation: 'self',
      at: at ?? now.subtract(const Duration(hours: 2)),
      text: text,
    );

Future<Map<String, dynamic>> calendarQuery(Map<String, dynamic> input) async {
  // The native parser takes whole seconds only.
  for (final bound in ['start', 'end']) {
    if (input[bound] != null) {
      expect(input[bound], matches(RegExp(r'T\d\d:\d\d:\d\dZ$')));
    }
  }
  return _calendar(input);
}

Map<String, dynamic> _calendar(Map<String, dynamic> input) =>
    input['scope'] == 'calendar'
    ? {
        'available': true,
        'items': [
          {
            'id': 'ev1',
            'title': '装机评审',
            'note': '',
            'location': '三楼会议室',
            'all_day': false,
            'start': DateTime(2026, 11, 28, 14).toUtc().toIso8601String(),
            'end': DateTime(2026, 11, 28, 15).toUtc().toIso8601String(),
          },
        ],
      }
    // No Reminders access, as the native side reports it.
    : {'available': false, 'error': 'permission_denied'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('sources hand out the shared record shape', () async {
    final calendar = CalendarEvidenceSource(calendarQuery);
    final rows = await calendar.read(
      now.subtract(const Duration(days: 30)),
      now.add(const Duration(days: 30)),
    );
    expect(rows, hasLength(1));
    final row = rows.single;
    for (final field in [
      'evidence_id',
      'chat',
      'relation',
      'created_at',
      'local_date',
      'text',
    ]) {
      expect(row, contains(field));
    }
    expect(row['local_date'], '2026-11-28');
    expect(row['text'], contains('2026-11-28 14:00–15:00 装机评审'));
    expect(calendar.byIds([row['evidence_id']]), hasLength(1));

    // No access: empty, never an error, and still worth a later read.
    final denied = CalendarEvidenceSource(
      (_) async => throw StateError('permission_required_in_settings'),
    );
    expect(await denied.read(now, now), isEmpty);
    expect(denied.ready, isTrue);

    // The native side reports no access as `available: false`: empty too. A
    // read that failed there is no answer for the strict read the `sources`
    // log takes, so it never sends the calendar as emptied.
    Future<Map<String, dynamic>> answer(String error) async => {
      'available': false,
      'error': error,
    };
    final off = CalendarEvidenceSource((_) => answer('permission_denied'));
    expect(await off.readStrict(now, now), isEmpty);
    final failed = CalendarEvidenceSource(
      (_) => answer('reminders_read_failed'),
    );
    expect(await failed.read(now, now), isEmpty);
    await expectLater(failed.readStrict(now, now), throwsStateError);

    final items = ItemsEvidenceSource(
      () => {
        'todos': [
          {
            'id': 't1',
            'title': '买显卡电源',
            'status': 'open',
            'due': '2026-11-30',
            'updated_at': now.toUtc().toIso8601String(),
          },
        ],
        'goals': [],
        'ideas': [],
      },
      cards: true,
    );
    final todo = (await items.read(now, now)).single;
    expect(todo['card'], isA<Map>());
    expect(todo['relation'], 'self');

    final diary = DiaryEvidenceSource(
      () => const [
        DiaryEntry(id: 'diary:2026-11-25', day: '2026-11-25', text: '今天陪你装机。'),
      ],
    );
    final day = (await diary.read(
      now.subtract(const Duration(days: 3)),
      now,
    )).single;
    expect(day['local_date'], '2026-11-25');
    expect(day['relation'], 'app');
  });

  test('context reads never ask for calendar access', () async {
    final asked = <Map<String, dynamic>>[];
    final calendar = CalendarEvidenceSource((input) async {
      asked.add(input);
      return _calendar(input);
    });
    await calendar.read(now.subtract(const Duration(days: 1)), now);
    expect(asked, isNotEmpty);
    expect(
      asked.any((input) => input.containsKey('request_permission')),
      isFalse,
    );
  });

  test('a Space releases only the phone sources it registered', () {
    final first = <EvidenceSource>[FixedSource('chat', const [])];
    final second = <EvidenceSource>[FixedSource('chat', const [])];
    EvidenceHub.register(first);
    // The next Space starts before the one it replaces is disposed.
    EvidenceHub.register(second);
    EvidenceHub.release(first);
    expect(EvidenceHub.localSources, same(second));
    EvidenceHub.release(second);
    expect(EvidenceHub.localSources, isEmpty);
  });

  test('host cards pass the shared validation and need no model', () async {
    final calendar = CalendarEvidenceSource(calendarQuery);
    final records = await calendar.read(
      now.subtract(const Duration(days: 30)),
      now.add(const Duration(days: 30)),
    );
    final cards = hostTimelineCards(records, now: now);
    expect(cards, hasLength(1));
    expect(cards.single['brief']['title'], '装机评审');
    expect(cards.single['time']['scheduled_on'], '2026-11-28');

    // A card that fails validation is left out on its own.
    final broken = {
      ...records.single,
      'evidence_id': 'local:calendar:broken',
      'card': {...records.single['card'] as Map, 'title': ''},
    };
    expect(hostTimelineCards([broken, ...records], now: now), hasLength(1));
  });

  test(
    'without Feishu the phone sources publish cards and a profile',
    () async {
      final previousHttp = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousHttp);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      server.listen((request) async {
        requests++;
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        final input =
            jsonDecode((body['messages'] as List).last['content'] as String)
                as Map;
        final ref = (input['allowed_evidence_ids'] as List?)?.first;
        final content = jsonEncode({
          'work': [],
          'interests': [],
          'keywords': [
            if (ref != null)
              {
                'text': '装机',
                'refs': [ref],
              },
          ],
        });
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        request.response.add(
          utf8.encode(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': content},
                },
              ],
            })}\n\ndata: [DONE]\n\n',
          ),
        );
        await request.response.close();
      });
      final chat = FixedSource('chat', [said('m1', '周末打算自己装机，先挑显卡电源。')]);
      final calendar = CalendarEvidenceSource(calendarQuery);
      final sources = SourceStore(MemoryLifePersistence(), now: () => now);
      final host = FeishuHost(sources: sources);
      await host.open();
      expect(host.ready, isFalse);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      final models = FixedModels(
        ModelConfiguration(
          endpoint: 'http://127.0.0.1:${server.port}/v1',
          model: 'fixture',
          key: 'synthetic',
        ),
      );

      // No model yet: the calendar card is already there.
      final waiting = ProfileAgent(
        host,
        publication,
        FixedModels(null),
        localSources: [chat, calendar],
        useTimelinePipeline: false,
      );
      await expectLater(waiting.inspectGeneration(), throwsA(anything));
      expect(requests, 0);
      final early = waiting.repository.value!;
      expect((early['entries'] as List).single['brief']['title'], '装机评审');
      waiting.dispose();

      final agent = ProfileAgent(
        host,
        publication,
        models,
        localSources: [chat, calendar],
        useTimelinePipeline: false,
      );
      final events = <ProfileStageEvent>[];
      final listening = agent.events.listen(events.add);
      addTearDown(listening.cancel);
      final snapshot = await agent.inspectGeneration();
      expect(snapshot, isNotNull);
      expect(snapshot!.total, 2);
      expect(snapshot.complete, isFalse);
      await agent.run();
      await Future<void>.delayed(Duration.zero);
      // The run says what it is doing with names, counts and validated
      // labels only: never what the user wrote.
      expect(
        events.map((event) => event.stage),
        containsAllInOrder(['reading', 'observing', 'profile_items', 'done']),
      );
      final reading = events.where((event) => event.stage == 'reading');
      expect(reading.map((event) => event.source).toSet(), {'对话', '日历与提醒'});
      expect(reading.every((event) => event.count == 1), isTrue);
      expect(
        events.singleWhere((event) => event.stage == 'profile_items').labels,
        ['装机'],
      );
      expect(events.join(), isNot(contains('显卡电源')));
      final value = agent.repository.value!;
      final entries = value['entries'] as List;
      expect(
        entries.any(
          (entry) =>
              entry['key'] == 'keywords' &&
              (entry['items'] as List).single['text'] == '装机',
        ),
        isTrue,
      );
      // The host card stays current beside the profile.
      expect(
        entries.where((entry) => entry['kind'] == 'timeline'),
        hasLength(1),
      );
      expect(value['historical_keys'], isEmpty);
      expect(agent.repository.ownerScope, '${publication.spaceId}|null');
      expect(agent.hub.sourceName({'source': 'chat'}, 'zh'), '对话');
      expect(agent.hub.sourceName({'source': 'feishu'}, 'zh'), '飞书');

      // The model the profile was written with may read it back.
      final read = await readProfileForModel(
        repository: agent.repository,
        sources: sources,
        provider: 'http://127.0.0.1:${server.port}/v1|fixture',
        args: {'section': 'profile'},
      );
      expect(read['available'], isNot(false));
      expect(jsonEncode(read), contains('装机'));

      // A removed record takes its host card along; nothing is republished
      // for records a card already covers.
      final before = value['revision'];
      await agent.inspectGeneration();
      expect(agent.repository.value!['revision'], before);
      agent.dispose();
      host.dispose();
    },
  );

  test(
    'a result built on this phone survives a Feishu account change',
    () async {
      final sources = SourceStore(MemoryLifePersistence(), now: () => now);
      await sources.open();
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      final calendar = CalendarEvidenceSource(calendarQuery);
      final records = await calendar.read(
        now.subtract(const Duration(days: 30)),
        now.add(const Duration(days: 30)),
      );
      final repository = ProfileRepository(
        MemoryLifePersistence(),
        publication,
        sources,
        localSources: [calendar],
      );
      await repository.open();
      await repository.publishHostCards(hostTimelineCards(records, now: now));
      expect(repository.value, isNotNull);
      await sources.bind('feishu:someone', 2);
      expect((repository.value!['entries'] as List), hasLength(1));
      // Entries may not cite Feishu on a run that did not read it.
      await expectLater(
        repository.publish(
          jsonEncode([
            {
              'key': 'about',
              'kind': 'profile',
              'text': 'x',
              'evidence_ids': ['feishu-message'],
            },
          ]),
          sourceRevision: sources.revision,
          consentRevision: sources.processingRevision,
          provider: 'p|m',
          withFeishu: false,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'processing_consent_required',
          ),
        ),
      );
    },
  );

  test('records at the same time read in one order every time', () async {
    // The aliases a model sees follow this order, and every saved stage is
    // keyed by them: ties in time must not reorder from run to run.
    Map<String, dynamic> row(String id) => {
      'evidence_id': id,
      'chat': 'local:t',
      'relation': 'self',
      'created_at': 1000,
      'local_date': '2026-11-28',
      'text': id,
    };
    final hub = EvidenceHub(SourceStore(MemoryLifePersistence()));
    final ids = ['local:t:c', 'local:t:a', 'local:t:b'];
    final forward = await hub.read(
      'p|m',
      withFeishu: false,
      localRecords: [for (final id in ids) row(id)],
    );
    final backward = await hub.read(
      'p|m',
      withFeishu: false,
      localRecords: [for (final id in ids.reversed) row(id)],
    );
    expect(forward.map((r) => r['evidence_id']), [
      'local:t:a',
      'local:t:b',
      'local:t:c',
    ]);
    expect(
      backward.map((r) => r['evidence_id']),
      forward.map((r) => r['evidence_id']),
    );
  });

  test('per source, one that did not answer is null, not empty', () async {
    final hub = EvidenceHub(
      SourceStore(MemoryLifePersistence(), now: () => now),
      ownSources: [
        FixedSource('chat', [said('m1', '周五去杭州')]),
        FixedSource('calendar', const []),
        FixedSource('photos', [said('p1', '西湖')], ready: false),
        _FailingSource('memory'),
        _SlowSource('diary'),
      ],
    );
    final read = await hub.readLocalBySource(
      timeout: const Duration(milliseconds: 20),
    );
    expect(read.keys, ['chat', 'calendar', 'photos', 'memory', 'diary']);
    expect(read['chat'], hasLength(1));
    expect(read['calendar'], isEmpty);
    expect(read['calendar'], isNotNull);
    expect(read['photos'], isNull);
    expect(read['memory'], isNull);
    expect(read['diary'], isNull);
    // Only the sources asked for are read.
    expect((await hub.readLocalBySource(only: {'calendar'})).keys, [
      'calendar',
    ]);
    // readLocal, with no time limit, still reads what answers.
    expect((await hub.readLocal()).map((r) => r['text']).toSet(), {
      '周五去杭州',
      'late',
    });
  });

  test('a failed native calendar read is null for the sources log, not '
      'empty, and deletes nothing', () async {
    var fail = false;
    final calendar = CalendarEvidenceSource((input) async {
      if (fail && input['scope'] == 'calendar') {
        throw StateError('native channel failed');
      }
      return calendarQuery(input);
    });
    final hub = EvidenceHub(
      SourceStore(MemoryLifePersistence(), now: () => now),
      ownSources: [calendar],
    );
    final sent = await hub.readLocalBySource();
    expect(sent['calendar'], isNotEmpty);
    final model = SourcesSyncModel(
      read: (_) => hub.readLocalBySource(),
      now: () => now,
    );
    expect(
      (await model.changes()).where((op) => op['type'] == 'source.fact'),
      isNotEmpty,
    );

    fail = true;
    // Events did not answer: the reminders still count, the events read as
    // possibly missed, so nothing of them is deleted.
    final partial = (await hub.readLocalBySource())['calendar'];
    expect(partial, isNotNull);
    expect(partialRead[partial!], isNotNull);
    expect(await model.changes(), isEmpty);
    // The profile still reads what the calendar could read (reminders).
    expect(
      await calendar.read(now.subtract(const Duration(days: 30)), now),
      isA<List>(),
    );
    // Without access it is a real empty answer.
    final denied = CalendarEvidenceSource(
      (_) async => {
        'available': false,
        'error': 'permission_required_in_settings',
      },
    );
    expect((await EvidenceHub.readSources([denied], now))['calendar'], isEmpty);
  });
}

class _FailingSource extends FixedSource {
  _FailingSource(String id) : super(id, const []);
  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) =>
      Future.error(StateError('unreadable'));
}

class _SlowSource extends FixedSource {
  _SlowSource(String id) : super(id, [said('d1', 'late')]);
  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) =>
      Future.delayed(const Duration(milliseconds: 500), () => rows);
}
