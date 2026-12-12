import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/evidence_source.dart';
import 'package:nova_mobile/ledger/replay.dart' show Json;
import 'package:nova_mobile/ledger/sync.dart';
import 'package:nova_mobile/sync/op_log.dart';
import 'package:nova_mobile/context/local_evidence_sources.dart';
import 'package:nova_mobile/sync/sources_log.dart';
import 'package:nova_mobile/sync/space_logs.dart' show sourcesLogWanted;
import 'package:nova_mobile/sync/space_sync.dart';

import '../support/sync_fake_hub.dart';

// space-source-sync §1.3. The fixture is shared with the desktop's reader
// (runtime/test/sources-log.test.ts): what this model writes is what it reads.

final now = DateTime.utc(2026, 12, 10, 8);

Map<String, dynamic> record(
  String source,
  String id,
  String chat,
  DateTime at,
  String text,
) => localEvidenceRecord(
  source: source,
  id: id,
  chat: chat,
  relation: 'self',
  at: at,
  text: text,
);

final chatRow = record(
  'chat',
  'c1:2026-12-10T07:00:00.000Z',
  'c1',
  DateTime.utc(2026, 12, 10, 7),
  '明天下午和小林去看房',
);
final calendarRow = record(
  'calendar',
  'event:e1:2026-12-11',
  'calendar',
  DateTime.utc(2026, 12, 11, 9),
  '2026-12-11 17:00–18:00 装机评审',
);
final photoRow = record(
  'photos',
  'day:2026-12-09',
  'photos',
  DateTime.utc(2026, 12, 9, 4),
  '2026-12-09 · 西湖 · 23 张 · 湖、日落',
);

class Fixed implements EvidenceSource {
  Fixed(this.id, this.rows, {this.ready = true});
  @override
  final String id;
  List<Map<String, dynamic>> rows;
  @override
  bool ready;
  @override
  String name(String language) => id;
  @override
  Duration? get retention => null;
  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      rows;
  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) => const [];
}

/// A model over [read], at [clock], with numbered op ids.
SourcesSyncModel model(
  Map<String, List<Map<String, dynamic>>?> Function() read, {
  DateTime Function()? clock,
  Json? state,
  bool Function()? canSend,
}) {
  var n = 0;
  return SourcesSyncModel(
    read: (_) async => read(),
    canSend: canSend,
    now: clock ?? () => now,
    state: state,
    newId: () => '00000000-0000-4000-8000-${(++n).toString().padLeft(12, '0')}',
  );
}

void main() {
  hubTests();
  final fixture = [
    for (final op
        in jsonDecode(
              File('test/sync/fixtures/sources-ops.json').readAsStringSync(),
            )
            as List)
      Map<String, dynamic>.from(op as Map),
  ];

  test('writes the shared fixture: grants, facts, then a delete', () async {
    var read = <String, List<Map<String, dynamic>>?>{
      'chat': [chatRow],
      'calendar': [calendarRow],
      'photos': [photoRow],
    };
    final m = model(() => read);
    // Newest first, each source's grant before its first fact; the planned
    // event is clamped to now and keeps its time in `event_at`.
    expect(await m.changes(), fixture.sublist(0, 6));
    expect(await m.changes(), isEmpty);

    read = {
      'chat': [],
      'calendar': [calendarRow],
      'photos': [photoRow],
    };
    final deleted = await m.changes();
    expect(deleted, hasLength(1));
    expect(deleted.single, {...fixture[6], 'id': deleted.single['id']});

    for (final op in fixture) {
      expect(m.valid(op), isTrue, reason: op['type'] as String);
    }
    // Deletes are compacted by the computer, which holds the state.
    expect(fixture.where(m.erases), isEmpty);
    expect(m.valid({...fixture[1], 'source_kind': 'mail'}), isFalse);
    expect(m.valid({...fixture[1], 'source_id': 'memory-1'}), isFalse);
  });

  test('a backfill stops at the cap, newest first, and goes on', () async {
    final rows = [
      for (var i = 0; i < 400; i++)
        record(
          'chat',
          'c1:$i',
          'c1',
          now.subtract(Duration(minutes: 400 - i)),
          'message $i',
        ),
    ];
    final m = model(() => {'chat': rows});
    final first = await m.changes();
    expect(first, hasLength(sourcesRoundOps));
    expect(first.first['type'], 'source.grant');
    final texts = [for (final op in first.skip(1)) op['text']];
    expect(texts.first, 'message 399');
    expect(texts.last, 'message ${400 - (sourcesRoundOps - 1)}');
    expect(m.more, isTrue);

    final second = await m.changes();
    expect(second, hasLength(400 - (sourcesRoundOps - 1)));
    expect(second.every((op) => op['type'] == 'source.fact'), isTrue);
    expect(second.first['text'], 'message ${400 - sourcesRoundOps}');
    expect(second.last['text'], 'message 0');
    expect(m.more, isFalse);
    expect(await m.changes(), isEmpty);
  });

  test('memory, the diary and items stay in the ledger', () async {
    final previous = EvidenceHub.localSources;
    addTearDown(() => EvidenceHub.localSources = previous);
    EvidenceHub.register([
      Fixed('chat', [chatRow]),
      for (final id in ['memory', 'diary', 'items'])
        Fixed(id, [record(id, 'x', id, now, 'from $id')]),
    ]);
    final m = SourcesSyncModel(read: readPhoneSources, now: () => now);
    final ops = await m.changes();
    expect(
      ops
          .map((op) => op['source_id'] as String)
          .every((id) => id.startsWith('chat-')),
      isTrue,
    );
    expect(ops.where((op) => op['type'] == 'source.fact'), hasLength(1));
  });

  test('a source that did not answer deletes nothing', () async {
    List<Map<String, dynamic>>? chat = [chatRow];
    final m = model(() => {'chat': chat});
    expect(await m.changes(), hasLength(2));

    // Not ready, failed or too slow (EvidenceHub.readSources): null.
    chat = null;
    expect(await m.changes(), isEmpty);
    expect(m.state['sent'], contains(chatRow['evidence_id']));
    // Not registered at all: the same.
    final absent = model(() => const {}, state: m.state);
    expect(await absent.changes(), isEmpty);

    // Read and empty: the record is gone.
    chat = [];
    expect((await m.changes()).single['type'], 'source.delete_fact');
  });

  test(
    'a read that stopped short sends new records but deletes nothing',
    () async {
      var rows = [chatRow, calendarRow];
      var partial = false;
      final m = model(() {
        final read = [...rows];
        if (partial) partialRead[read] = (_) => true;
        return {'calendar': read};
      });
      expect(await m.changes(), hasLength(3));
      // More events than one read takes: the second one fell off the end.
      final later = record(
        'calendar',
        'event:e2:2026-12-12',
        'calendar',
        DateTime.utc(2026, 12, 12, 9),
        '2026-12-12 10:00 复盘',
      );
      rows = [chatRow, later];
      partial = true;
      final ops = await m.changes();
      expect(ops.map((op) => op['type']), ['source.fact']);
      expect(ops.single['resource_id'], later['evidence_id']);
      // Read whole again: now its absence is a delete.
      partial = false;
      expect((await m.changes()).single['type'], 'source.delete_fact');
    },
  );

  test('the truncation mark survives EvidenceHub.readSources', () async {
    final rows = [calendarRow];
    partialRead[rows] = (_) => true;
    final read = await EvidenceHub.readSources([Fixed('calendar', rows)], now);
    expect(partialRead[read['calendar']!], isNotNull);
    final whole = await EvidenceHub.readSources([
      Fixed('calendar', [calendarRow]),
    ], now);
    expect(partialRead[whole['calendar']!], isNull);
  });

  test(
    'without a computer nothing raw goes out, but deletes still do',
    () async {
      var computer = false;
      List<Map<String, dynamic>> chat = [chatRow];
      final m = model(() => {'chat': chat}, canSend: () => computer);
      expect(await m.changes(), isEmpty);
      expect(m.state['sent'], isEmpty);
      expect(m.state['grants'], isEmpty);
      computer = true;
      expect(await m.changes(), hasLength(2));
      // The computer left: a delete of what it was sent still goes.
      computer = false;
      chat = [];
      expect((await m.changes()).single['type'], 'source.delete_fact');
    },
  );

  test('a phone that sent records keeps its sources log, as the last member '
      'too; a Space that never had a computer opens none', () {
    expect(
      sourcesLogWanted(member: true, computer: false, sentBefore: true),
      isTrue,
    );
    expect(
      sourcesLogWanted(member: true, computer: false, sentBefore: false),
      isFalse,
    );
    expect(
      sourcesLogWanted(member: true, computer: true, sentBefore: false),
      isTrue,
    );
    expect(
      sourcesLogWanted(member: false, computer: true, sentBefore: true),
      isFalse,
    );
  });

  // Review 1212 #4: events and reminders are read and cut apart.
  for (final kind in ['calendar', 'reminders']) {
    for (final n in [200, 201]) {
      test('a delete in the whole $kind read goes when the other kind has '
          '$n', () async {
        final byKind = <String, List<Map<String, dynamic>>>{
          for (final k in ['calendar', 'reminders'])
            k: List.generate(
              k == kind ? 1 : n,
              (i) => {
                'id': '$k-$i',
                'title': '$k meeting $i',
                k == 'calendar' ? 'start' : 'due': now
                    .add(Duration(hours: 1 + i))
                    .toIso8601String(),
              },
            ),
        };
        final calendar = CalendarEvidenceSource((input) async {
          final list = byKind[input['scope']]!;
          final limit = input['limit'] as int;
          return {
            'available': true,
            'items': list.take(limit).toList(),
            'limit': limit,
            'truncated': list.length > limit,
          };
        });
        final m = SourcesSyncModel(
          read: (at) => EvidenceHub.readSources([calendar], at),
          now: () => now,
        );
        final first = await m.changes();
        expect(first.where((o) => o['type'] == 'source.fact'), hasLength(201));
        final target = first.singleWhere(
          (o) => '${o['text']}'.contains('$kind meeting 0'),
        )['resource_id'];
        byKind[kind]!.clear();
        final ops = await m.changes();
        expect(
          ops
              .where((o) => o['type'] == 'source.delete_fact')
              .map((o) => o['resource_id']),
          [target],
        );
      });
    }
  }

  test('edits B, C, B queued and only the first B taken: withdrawing the '
      'rest leaves B tracked', () async {
    var text = '明天下午和小林去看房';
    final m = model(
      () => {
        'chat': [
          {...chatRow, 'text': text},
        ],
      },
    );
    final id = chatRow['evidence_id'];
    m.sent(await m.changes());
    text = 'B';
    final b1 = await m.changes();
    text = 'C';
    final c = await m.changes();
    text = 'B';
    final b2 = await m.changes();
    m.sent(b1);
    m.withdrawn([...c, ...b2]);
    expect((m.state['sent'] as Map)[id]['version'], sourceVersion('B'));
    expect((m.state['sent'] as Map)[id]['op'], b1.single['id']);
  });

  test(
    'a queued edit from before entries named their op stays tracked when '
    'withdrawn: a delete still goes, and the record is sent again later',
    () async {
      final id = chatRow['evidence_id'] as String;
      final v2 = {...chatRow, 'text': '改到后天下午看房'};
      final legacy = {
        'grants': {
          'chat': {'id': 'chat-1', 'revision': 1},
        },
        'sent': {
          id: {
            'source': 'chat',
            'version': sourceVersion(v2['text'] as String),
            'at': chatRow['created_at'],
          },
        },
      };
      var rows = [v2];
      var computer = false;
      final m = model(
        () => {'chat': rows},
        state: legacy,
        canSend: () => computer,
      );
      m.withdrawn([
        {
          'id': 'old-op',
          'type': 'source.fact',
          'resource_id': id,
          'source_version': sourceVersion(v2['text'] as String),
        },
      ]);
      expect((m.state['sent'] as Map)[id], isNotNull);
      computer = true;
      expect((await m.changes()).single['text'], v2['text']);
      rows = [];
      expect((await m.changes()).single['type'], 'source.delete_fact');
    },
  );

  test('events that did not answer hold back only their own deletes', () async {
    final now = DateTime.utc(2026, 12, 12);
    var failing = '';
    final byKind = <String, List<Map<String, dynamic>>>{
      'calendar': [
        {
          'id': 'e1',
          'title': 'meeting',
          'start': now.add(const Duration(hours: 1)).toIso8601String(),
        },
      ],
      'reminders': [
        {
          'id': 'r1',
          'title': 'pay rent',
          'due': now.add(const Duration(hours: 2)).toIso8601String(),
        },
      ],
    };
    final calendar = CalendarEvidenceSource((input) async {
      if (input['scope'] == failing) throw StateError('native read failed');
      return {'available': true, 'items': byKind[input['scope']]!};
    });
    final m = SourcesSyncModel(
      read: (at) => EvidenceHub.readSources([calendar], at),
      now: () => now,
    );
    expect(
      (await m.changes()).where((o) => o['type'] == 'source.fact'),
      hasLength(2),
    );
    for (final (fail, gone, kept) in [
      ('calendar', 'reminders', 'event:'),
      ('reminders', 'calendar', 'reminder:'),
    ]) {
      failing = fail;
      final removed = byKind[gone]!.removeAt(0);
      final deletes = [
        for (final o in await m.changes())
          if (o['type'] == 'source.delete_fact') o['resource_id'] as String,
      ];
      expect(deletes, hasLength(1), reason: '$fail failed');
      expect(deletes.single, isNot(contains(kept)));
      byKind[gone]!.add(removed);
      failing = '';
      await m.changes();
    }
    // Both kinds failing: the read says nothing.
    failing = 'calendar';
    final both = CalendarEvidenceSource((_) async => throw StateError('x'));
    expect((await EvidenceHub.readSources([both], now))['calendar'], isNull);
  });

  test('a Space of phones has no computer; an unknown kind is none', () {
    expect(
      SpaceSync.computerAmong(
        ['me', 'p2'],
        'me',
        {'me': 'phone', 'p2': 'phone'},
      ),
      isFalse,
    );
    expect(
      SpaceSync.computerAmong(['me', 'p2'], 'me', {'me': 'desktop'}),
      isFalse,
    );
    expect(SpaceSync.computerAmong(['me', 'p2'], 'me', const {}), isFalse);
    expect(
      SpaceSync.computerAmong(['me', 'mac'], 'me', {'mac': 'desktop'}),
      isTrue,
    );
  });

  test('a changed record is sent again under the same resource', () async {
    var row = chatRow;
    final m = model(
      () => {
        'chat': [row],
      },
    );
    final first = await m.changes();
    row = {...chatRow, 'text': '改到后天看房'};
    final second = await m.changes();
    expect(second, hasLength(1));
    expect(second.single['type'], 'source.fact');
    expect(second.single['resource_id'], chatRow['evidence_id']);
    expect(second.single['source_id'], first.first['source_id']);
    expect(second.single['source_version'], sourceVersion('改到后天看房'));
    expect(
      second.single['source_version'],
      isNot(first.last['source_version']),
    );
  });

  test(
    'records past the window leave quietly, and state carries over',
    () async {
      var at = now;
      var rows = [chatRow];
      final m = model(() => {'chat': rows}, clock: () => at);
      await m.changes();

      // Saved and reopened: nothing is sent twice.
      final reopened = model(
        () => {'chat': rows},
        clock: () => at,
        state: jsonDecode(jsonEncode(m.state)) as Json,
      );
      expect(await reopened.changes(), isEmpty);

      at = now.add(const Duration(days: 31));
      rows = [];
      expect(await reopened.changes(), isEmpty);
      expect(reopened.state['sent'], isEmpty);
      expect(reopened.state['grants'], contains('chat'));
    },
  );

  test('long text is cut to the limit, never inside a pair', () async {
    final long = '${'a' * (sourceTextMax - 1)}😀tail';
    final m = model(
      () => {
        'chat': [record('chat', 'long', 'c1', now, long)],
      },
    );
    final fact = (await m.changes()).last;
    expect((fact['text'] as String).length, sourceTextMax - 1);
    expect(m.valid(fact), isTrue);
  });
}

/// [inner] that answers `rate` to appends while [limited].
class _RateHub implements Hub {
  _RateHub(this.inner);
  final Hub inner;
  bool limited = true;
  @override
  Future<AppendResult> append(HubEntry entry) async =>
      limited ? const AppendResult('rate') : inner.append(entry);
  @override
  Future<HubPage?> read(int after, int limit) => inner.read(after, limit);
  @override
  Future<HubStatus> status() => inner.status();
  @override
  Future<HubSnapshot?> getSnapshot() => inner.getSnapshot();
  @override
  Future<String> putSnapshot(HubSnapshot snapshot, int compactThrough) =>
      inner.putSnapshot(snapshot, compactThrough);
  @override
  Future<String> deleteSpace(int expectLastSeq) =>
      inner.deleteSpace(expectLastSeq);
}

void hubTests() {
  test('withdrawing an unsent edit keeps the sent version, so deleting the '
      'record later still reaches the computer', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    var computer = true;
    var row = chatRow;
    List<Map<String, dynamic>> chat() => [row];
    var read = chat;
    final m = model(() => {'chat': read()}, canSend: () => computer);
    final log = OpLog.open(
      name: 'sources',
      space: 'space-1',
      model: m,
      options: OpLogOptions(
        identity: FakeIdentity('phone', keys),
        save: (_) {},
      ),
    );
    await log.sync(hub.as('phone'));
    expect(hub.entries, hasLength(1));
    // v2 is held back by the rate limit, then the computer leaves.
    row = {...chatRow, 'text': '改到后天下午看房'};
    final limited = _RateHub(hub.as('phone'));
    await log.sync(limited);
    computer = false;
    limited.limited = false;
    await log.sync(limited);
    expect(hub.entries, hasLength(1));
    expect(hub.plaintext(), isNot(contains('改到后天')));
    // The user deletes it: the version the hub holds is deleted.
    read = () => [];
    await log.sync(hub.as('phone'));
    expect(hub.entries, hasLength(2));
    expect(hub.plaintext(), contains('source.delete_fact'));
    expect(m.state['sent'], isEmpty);
  });

  test('a withdrawn edit falls back to the version the hub took; a taken '
      'one keeps nothing to fall back to', () async {
    var row = chatRow;
    final m = model(
      () => {
        'chat': [row],
      },
    );
    final id = chatRow['evidence_id'];
    final v1 = await m.changes();
    m.sent(v1);
    row = {...chatRow, 'text': '改到后天下午看房'};
    final edit = await m.changes();
    m.withdrawn(edit);
    expect((m.state['sent'] as Map)[id], {
      'source': 'chat',
      'version': sourceVersion(chatRow['text'] as String),
      'at': chatRow['created_at'],
      'op': v1.last['id'],
    });
    final again = await m.changes();
    m.sent(again);
    expect(
      (m.state['sent'] as Map)[id]['version'],
      again.single['source_version'],
    );
    expect((m.state['sent'] as Map)[id], isNot(contains('prev')));
  });

  test('records queued when the computer left never go out; deletes do, '
      'and a computer back later is sent them anew', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    var computer = true;
    var read = <String, List<Map<String, dynamic>>?>{
      'chat': [chatRow],
    };
    final m = model(() => read, canSend: () => computer);
    final log = OpLog.open(
      name: 'sources',
      space: 'space-1',
      model: m,
      options: OpLogOptions(
        identity: FakeIdentity('phone', keys),
        save: (_) {},
      ),
    );
    await log.sync(hub.as('phone'));
    expect(hub.entries, hasLength(1));
    // A second record is held back by the hub's rate limit...
    read = {
      'chat': [chatRow, calendarRow],
    };
    final limited = _RateHub(hub.as('phone'));
    await log.sync(limited);
    expect(hub.entries, hasLength(1));
    expect(log.hasUnsent, isTrue);
    // ...and the computer leaves before it goes: it stays on the phone.
    computer = false;
    limited.limited = false;
    await log.sync(limited);
    expect(hub.entries, hasLength(1));
    expect(log.hasUnsent, isFalse);
    expect(hub.plaintext(), isNot(contains('装机评审')));
    // A delete of what the computer was sent still goes.
    read = {'chat': <Map<String, dynamic>>[]};
    await log.sync(hub.as('phone'));
    expect(hub.entries, hasLength(2));
    expect(hub.plaintext(), contains('source.delete_fact'));
    expect(hub.plaintext(), isNot(contains('装机评审')));
    // A computer back: what was withdrawn goes out then.
    computer = true;
    read = {
      'chat': [calendarRow],
    };
    await log.sync(hub.as('phone'));
    expect(hub.plaintext(), contains('装机评审'));
  });

  test('the phone never compacts the sources log, owner or not: its snapshot '
      'would be empty and drop the history the computer still needs', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    var read = <String, List<Map<String, dynamic>>?>{
      'chat': [chatRow],
      'calendar': [calendarRow],
    };
    final m = model(() => read);
    final log = OpLog.open(
      name: 'sources',
      space: 'space-1',
      model: m,
      options: OpLogOptions(
        identity: FakeIdentity('phone', keys),
        save: (_) {},
        owner: true,
        snapshotEvery: 0,
      ),
    );
    await log.sync(hub.as('phone'));
    read = {
      'chat': [],
      'calendar': [calendarRow],
    };
    await log.sync(hub.as('phone'));
    expect(hub.history, hasLength(2));
    expect(hub.snapshot, isNull);
    expect(hub.entries, hasLength(2), reason: 'nothing compacted away');
  });
}
