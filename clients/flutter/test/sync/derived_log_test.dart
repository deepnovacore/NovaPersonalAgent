import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/replay.dart' show Json;
import 'package:nova_mobile/sync/derived_log.dart';
import 'package:nova_mobile/sync/op_log.dart';

// space-source-sync §3.3. The fixture is written by the desktop's
// runtime/test/derived-log.test.ts: what the computer sends is what the
// phone reads.

final fixture =
    jsonDecode(File('test/sync/fixtures/derived-ops.json').readAsStringSync())
        as Map<String, dynamic>;
final String publisher = fixture['from'];

/// The fixture's ops as the hub confirms them: numbered and timed.
List<LoggedOp> confirmed({String? from, String at = '2026-12-10T07:10:00Z'}) {
  var n = 0;
  return [
    for (final op in fixture['ops'] as List)
      (
        op: {...Map<String, dynamic>.from(op as Map), 'n': ++n, 'at': at},
        from: from ?? publisher,
        own: false,
      ),
  ];
}

void main() {
  test('a publisher that left the Space takes its results along; the phone '
      'writes no snapshot', () async {
    final model = DerivedResultsModel(DerivedResults());
    expect(model, isA<WritesNoSnapshot>());
    await model.apply(confirmed());
    expect(model.results.forget([publisher, 'phone']), isFalse);
    expect(model.results.timelineOf(publisher), isNotNull);
    expect(model.results.forget(['phone']), isTrue);
    expect(model.results.timelineOf(publisher), isNull);
    expect(model.results.profileOf(publisher), isNull);
    expect(model.state['publishers'], isEmpty);
  });

  test(
    'reads the shared fixture into the owner\'s Timeline and profile',
    () async {
      final model = DerivedResultsModel(DerivedResults());
      for (final o in confirmed()) {
        expect(model.valid(o.op), isTrue, reason: '${o.op['type']}');
      }
      await model.apply(confirmed());
      final timeline = model.results.timelineOf(publisher)!;
      expect(timeline['opening'], '{user}明天下午有两件事挤在一起。');
      expect(timeline['local_date'], '2026-12-10');
      final cards = timeline['cards'] as List;
      expect(cards, hasLength(1));
      final card = cards.single as Map;
      expect(card['card_id'], 'c-4f1d2a9b7e3c0815');
      expect((card['card'] as Map)['title'], '{user}明天下午要和小林去看房');
      expect(card['refs'], [
        'local:chat:c1:2026-12-10T07:00:00.000Z',
        'local:calendar:event:e1:2026-12-11',
      ]);
      expect(card['feishu_refs'], ['om_x100b4c2d9e8f7a6b5c4d3e2f1a0b9c8d']);
      expect(card['foreign_refs'], 1);
      final profile = model.results.profileOf(publisher)!;
      expect((profile['profile'] as Map)['about'], contains('搬家'));
      expect(
        model.results.updatedAt(publisher),
        DateTime.parse('2026-12-10T07:10:00Z'),
      );
      // Read only.
      expect(await model.changes(), isEmpty);
    },
  );

  test('a device speaks only for itself', () async {
    final results = DerivedResults();
    await DerivedResultsModel(results).apply(confirmed(from: 'dev-other'));
    expect(results.timelineOf(publisher), isNull);
    expect(results.timelineOf('dev-other'), isNull);
    expect(results.profileOf('dev-other'), isNull);
  });

  test('a card delete takes it off the Timeline', () async {
    final model = DerivedResultsModel(DerivedResults());
    await model.apply(confirmed());
    await model.apply([
      (
        op: {
          'type': 'derived.card.delete',
          'publisher': publisher,
          'card_id': 'c-4f1d2a9b7e3c0815',
          'n': 9,
          'at': '2026-12-10T08:00:00Z',
        },
        from: publisher,
        own: false,
      ),
    ]);
    expect(model.results.timelineOf(publisher)!['cards'], isEmpty);
    expect(model.erases({'type': 'derived.card.delete'}), isTrue);
    expect(model.erases({'type': 'derived.card.set'}), isFalse);
  });

  test('a profile clear empties the owner\'s profile', () async {
    final model = DerivedResultsModel(DerivedResults());
    await model.apply(confirmed());
    expect(model.results.profileOf(publisher), isNotNull);
    final clear = Map<String, dynamic>.from(
      (fixture['later'] as List).single as Map,
    );
    expect(model.valid(clear), isTrue);
    await model.apply([
      (
        op: {...clear, 'n': 9, 'at': '2026-12-10T08:00:00Z'},
        from: publisher,
        own: false,
      ),
    ]);
    expect(model.results.profileOf(publisher), isNull);
    expect(model.results.timelineOf(publisher), isNotNull);
    expect(model.erases(clear), isTrue);
    expect(
      model.valid({'type': 'derived.profile.clear', 'publisher': 'd'}),
      false,
    );
  });

  test(
    'state and snapshots survive a reload, in the runtime\'s shape',
    () async {
      final model = DerivedResultsModel(DerivedResults());
      await model.apply(confirmed());
      final state = jsonDecode(jsonEncode(model.state)) as Json;
      final reloaded = DerivedResultsModel(DerivedResults(), state: state);
      expect(
        reloaded.results.timelineOf(publisher),
        model.results.timelineOf(publisher),
      );
      // The desktop's snapshot keeps the stating ops without `n` or `at`.
      Json plain(String type) => {
        ...((fixture['ops'] as List).firstWhere((op) => op['type'] == type)
            as Map<String, dynamic>),
      };
      final card = plain('derived.card.set');
      await reloaded.restore({
        'publishers': {
          publisher: {
            'cards': {card['card_id']: card},
            'timeline': plain('derived.timeline.set'),
            'profile': plain('derived.profile.set'),
          },
          // Another device's op filed under this one is not taken.
          'dev-other': {'cards': {}, 'timeline': plain('derived.timeline.set')},
        },
      });
      expect(reloaded.results.timelineOf(publisher)!['cards'], hasLength(1));
      expect(reloaded.results.profileOf(publisher), isNotNull);
      expect(reloaded.results.timelineOf('dev-other'), isNull);
      // A snapshot carries no times: the notice falls back to the owner's name.
      expect(reloaded.results.updatedAt(publisher), isNull);
    },
  );

  test('ops of the wrong shape are refused', () {
    final model = DerivedResultsModel(DerivedResults());
    expect(model.valid({'type': 'derived.card.set', 'publisher': 'd'}), false);
    expect(
      model.valid({
        'type': 'derived.timeline.set',
        'publisher': 'd',
        'generation': 1,
        'local_date': '2026-12-10',
        'card_ids': [1],
      }),
      false,
    );
    expect(model.valid({'type': 'source.fact', 'publisher': 'd'}), false);
  });
}
