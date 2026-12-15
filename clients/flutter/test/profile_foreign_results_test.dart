import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/evidence_source.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/context/owner_gate.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/sync/derived_log.dart';
import 'package:nova_mobile/ui/local_profile_results.dart';
import 'package:nova_mobile/ui/timeline_briefs.dart';

import 'local_life_test.dart' show MemoryLifePersistence;
import 'local_profile_results_test.dart' show ReadyHost;
import 'sync/derived_log_test.dart' show confirmed, publisher;

// space-source-sync §3.3: a phone that does not do the work shows the owner
// computer's results, read-only, in the shape of its own.

const chatRef = 'local:chat:c1:2026-12-10T07:00:00.000Z';
const calendarRef = 'local:calendar:event:e1:2026-12-11';

/// This phone holds the chat line but not the calendar event.
class _Chat implements EvidenceSource {
  @override
  String get id => 'chat';
  @override
  bool get ready => true;
  @override
  String name(String language) => language == 'zh' ? '对话' : 'Chat';
  @override
  Duration? get retention => null;
  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      const [];
  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) => [
    if (ids.contains(chatRef))
      localEvidenceRecord(
        source: 'chat',
        id: 'c1:2026-12-10T07:00:00.000Z',
        chat: 'c1',
        relation: 'self',
        at: DateTime.utc(2026, 12, 10, 7),
        text: '明天下午和小林去看房',
      ),
  ];
}

Future<
  ({
    ProfileRepository profile,
    SourceStore sources,
    LocalPublicationContext pub,
  })
>
_repository() async {
  final now = DateTime.utc(2026, 12, 10, 8);
  final sources = SourceStore(MemoryLifePersistence(), now: () => now);
  await sources.bind('self', 1);
  await sources.select('c', now);
  await sources.ingestPage(
    sources.fence('c'),
    [
      {
        'message_id': 'om_x100b4c2d9e8f7a6b5c4d3e2f1a0b9c8d',
        'create_time': '${now.millisecondsSinceEpoch}',
        'msg_type': 'text',
        'body': {'content': '{"text":"明天三点看房可以吗"}'},
      },
    ],
    nextPage: null,
    windowEnd: now,
  );
  final pub = LocalPublicationContext(MemoryLifePersistence());
  await pub.open();
  final profile = ProfileRepository(
    MemoryLifePersistence(),
    pub,
    sources,
    localSources: [_Chat()],
  );
  return (profile: profile, sources: sources, pub: pub);
}

Future<DerivedResults> _derived() async {
  final results = DerivedResults();
  await DerivedResultsModel(results).apply(confirmed());
  return results;
}

void main() {
  test('the owner\'s results read like this phone\'s own, read-only', () async {
    final (:profile, :sources, :pub) = await _repository();
    final derived = await _derived();
    expect(profile.value, isNull);
    final value = profile.displayValue(
      derived: derived,
      ownerDevice: publisher,
      ownerName: 'Mac',
      ownsHere: false,
    )!;
    expect(value['read_only'], isTrue);
    expect(value['publisher_name'], 'Mac');
    expect(value['historical_keys'], isEmpty);
    expect(value['opening'], '{user}明天下午有两件事挤在一起。');
    final entries = (value['entries'] as List).cast<Map>();
    final card = entries.firstWhere((e) => e['kind'] == 'timeline');
    expect(card['key'], 'c-4f1d2a9b7e3c0815');
    expect(card['policy_revision'], 2);
    // `{user}` stays for the page to address; no quote crosses.
    expect((card['brief'] as Map)['title'], '{user}明天下午要和小林去看房');
    expect(
      ((card['brief'] as Map)['facts'] as List).every(
        (f) => !(f as Map).containsKey('quote'),
      ),
      isTrue,
    );
    // The phone refs as given, the Feishu message under this phone's id.
    final feishuId = sources.messages('c').single['evidence_id'];
    expect(card['evidence_ids'], [chatRef, calendarRef, feishuId]);
    // Only what this phone can open is available: not the calendar event.
    expect(
      value['available_evidence_ids'],
      unorderedEquals([chatRef, feishuId]),
    );
    final keys = {for (final e in entries) e['key']};
    expect(keys, containsAll(['about', 'work', 'interests', 'keywords']));
    // A profile item's Feishu citation arrives as this phone's own id, as a
    // card's does.
    final interests = entries.firstWhere((e) => e['key'] == 'interests');
    expect(((interests['items'] as List).single as Map)['refs'], [
      chatRef,
      feishuId,
    ]);
    expect(interests['evidence_ids'], containsAll([chatRef, feishuId]));
    final keywords = entries.firstWhere((e) => e['key'] == 'keywords');
    // An item citing nothing keeps no empty refs.
    expect(
      ((keywords['items'] as List).single as Map).containsKey('refs'),
      false,
    );
    pub.dispose();
  });

  test('this phone\'s own result wins while it does the work', () async {
    final (:profile, sources: _, :pub) = await _repository();
    final derived = await _derived();
    // Owning, with nothing of its own yet: the owner's results meanwhile.
    expect(
      profile.displayValue(
        derived: derived,
        ownerDevice: publisher,
      )?['read_only'],
      isTrue,
    );
    // Nothing from the owner: whatever this phone has (here nothing).
    expect(
      profile.displayValue(
        derived: DerivedResults(),
        ownerDevice: publisher,
        ownsHere: false,
      ),
      isNull,
    );
    expect(profile.displayValue(ownsHere: false), isNull);
    pub.dispose();
  });

  test(
    'the owner\'s results are kept until they or the owner change',
    () async {
      final (:profile, sources: _, :pub) = await _repository();
      final derived = await _derived();
      Map<String, dynamic>? shown({String name = 'Mac'}) =>
          profile.displayValue(
            derived: derived,
            ownerDevice: publisher,
            ownerName: name,
            ownsHere: false,
          );
      final first = shown()!;
      expect(identical(shown(), first), isTrue);
      expect(shown(name: 'iMac')!['publisher_name'], 'iMac');
      // The computer's results went away: the page follows at once.
      derived.clear();
      expect(shown(), isNull);
      pub.dispose();
    },
  );

  testWidgets('the Timeline shows the owner\'s cards without actions', (
    tester,
  ) async {
    late ({
      ProfileRepository profile,
      SourceStore sources,
      LocalPublicationContext pub,
    })
    repo;
    late DerivedResults derived;
    late OwnerGate gate;
    await tester.runAsync(() async {
      repo = await _repository();
      derived = await _derived();
      gate = OwnerGate(
        persistence: MemoryLifePersistence(),
        ownerName: () => 'Mac',
        ownerDevice: () => publisher,
        ownsHere: () => false,
      );
      await gate.load();
    });
    final host = ReadyHost(repo.sources);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LocalProfileResults(
              host: host,
              publication: repo.pub,
              repository: repo.profile,
              kind: 'timeline',
              ownerGate: gate,
              derived: derived,
              onAction: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('明天下午要和小林去看房'), findsWidgets);
    expect(find.textContaining('{user}'), findsNothing);
    // Read-only: the card's quick action is not offered.
    expect(find.text('聊聊安排'), findsNothing);
    expect(
      tester.widget<TimelineBriefs>(find.byType(TimelineBriefs)).onAction,
      isNull,
    );
    // Nothing waits for this device's paused round.
    expect(find.byKey(const ValueKey('timeline.empty')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    gate.dispose();
    repo.pub.dispose();
  });
}
