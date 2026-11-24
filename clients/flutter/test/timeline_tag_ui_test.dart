import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/display_contract.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/local_profile_results.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/ui/timeline_briefs.dart';
import 'package:nova_mobile/ui/timeline_page.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'local_profile_results_test.dart' show ReadyHost;

const _contract = '../../tests/fixtures/personal-agent/v1/contract/valid';

Map<String, dynamic> _card(String name) => parseTimelineCardContract(
  jsonDecode(File('$_contract/$name.json').readAsStringSync()),
);

/// A contract card in the Space projection's `timeline_entries` shape.
Map<String, dynamic> hostEntry(Map<String, dynamic> card, {String? key}) => {
  'key': key ?? card['title'],
  'kind': 'timeline',
  'text': card['title'],
  'observed_at': card['observed_at'],
  'time': card['time'],
  'evidence_ids': <String>[],
  'brief': {
    for (final field in card.keys)
      if (!const {'time', 'observed_at'}.contains(field)) field: card[field],
    // The projection drops quotes from facts.
    'facts': [
      for (final fact in card['facts'] as List)
        {
          for (final f in (fact as Map).entries)
            if (f.key != 'quote') f.key: f.value,
        },
    ],
  },
};

class _Saved extends ProfileRepository {
  _Saved(super.persistence, super.publication, super.sources, this.saved);
  final Map<String, dynamic> saved;
  @override
  Map<String, dynamic> get value => saved;
  @override
  Future<void> open() async {}
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  double width = 390,
}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final (kind, zh, en) in [
    ('attention', '影响', 'Impact'),
    ('deadline', '时间窗口', 'Time window'),
    ('progress', '进展', 'Progress'),
    ('insight', '判断', 'Assessment'),
  ]) {
    testWidgets('$kind cards carry their icon and reason heading', (
      tester,
    ) async {
      final entry = hostEntry(_card('card-kind-$kind'), key: kind);
      await _pump(tester, TimelineBriefs(entries: [entry]));
      expect(find.byKey(ValueKey('timeline-kind-$kind-$kind')), findsOneWidget);
      expect(find.text(zh), findsOneWidget);
      await _pump(tester, TimelineBriefs(entries: [entry], language: 'en'));
      expect(find.text(en), findsOneWidget);
    });
  }

  testWidgets('legacy cards without kind read as insight', (tester) async {
    final entry = hostEntry(_card('card-kind-attention'), key: 'legacy');
    (entry['brief'] as Map).remove('kind');
    await _pump(tester, TimelineBriefs(entries: [entry]));
    expect(
      find.byKey(const ValueKey('timeline-kind-legacy-insight')),
      findsOneWidget,
    );
    expect(find.text('判断'), findsOneWidget);
    expect(find.text('影响'), findsNothing);
  });

  testWidgets(
    'Host card renders category, people, fact tags and companion lines',
    (tester) async {
      final card = _card('card-pc-full');
      final entry = hostEntry(card, key: 'full');
      (entry['brief'] as Map)['people'] = [
        for (final name in ['Alex', 'Sam', 'Kim', 'Lee', 'Max']) {'name': name},
      ];
      final drafts = <String>[];
      await _pump(
        tester,
        TimelineBriefs(entries: [entry], language: 'en', onAction: drafts.add),
      );
      expect(find.text('Sample project'), findsOneWidget);
      expect(find.text('Needs a reply'), findsOneWidget);
      for (final name in ['Alex', 'Sam', 'Kim']) {
        expect(find.text(name), findsOneWidget);
      }
      expect(find.text('Lee'), findsNothing);
      expect(find.text('+2'), findsOneWidget);
      await tester.ensureVisible(find.text('+2'));
      await tester.tap(find.text('+2'));
      await tester.pumpAndSettle();
      expect(find.text('Lee'), findsOneWidget);
      expect(find.text('Max'), findsOneWidget);
      expect(find.text('+2'), findsNothing);

      expect(find.text('Open items'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('timeline-tone-full-1-warning')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('timeline-tone-full-2-positive')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('timeline-tone-full-0-neutral')),
        findsNothing,
      );

      expect(
        find.text('Who should own the final edit of the draft?'),
        findsOneWidget,
      );
      expect(find.text('The draft review has wrapped up.'), findsOneWidget);
      await tester.ensureVisible(find.text('Alex will'));
      await tester.tap(find.text('Alex will'));
      expect(drafts, hasLength(1));
      expect(
        drafts.single,
        contains('Who should own the final edit of the draft?'),
      );
      expect(drafts.single, contains('Alex will'));
      expect(
        drafts.single,
        'About "Who should own the final edit of the draft?", my answer is: Alex will',
      );
      expect(
        find.text('It is not yet clear who owns the final edit.'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('question options need the discuss handler', (tester) async {
    await _pump(
      tester,
      TimelineBriefs(
        entries: [hostEntry(_card('card-pc-full'))],
        language: 'en',
      ),
    );
    expect(find.text('Alex will'), findsNothing);
    expect(
      find.byType(OutlinedButton),
      findsNothing,
      reason: 'a read-only card offers neither answers nor quick actions',
    );
    expect(
      find.text('Who should own the final edit of the draft?'),
      findsOneWidget,
    );
  });

  testWidgets('historical cards keep the question but offer no answers', (
    tester,
  ) async {
    await _pump(
      tester,
      TimelineBriefs(
        entries: [
          hostEntry({..._card('card-pc-full'), 'sources_available': false}),
        ],
        language: 'en',
        onAction: (_) {},
      ),
    );
    expect(find.text('Alex will'), findsNothing);
    await _pump(
      tester,
      TimelineBriefs(
        entries: [
          hostEntry({..._card('card-pc-full'), 'historical': true}),
        ],
        language: 'en',
        onAction: (_) {},
      ),
    );
    expect(find.text('Alex will'), findsNothing);
    expect(
      find.text('Who should own the final edit of the draft?'),
      findsOneWidget,
    );
  });

  testWidgets('a local result keeps answers on its new cards beside history', (
    tester,
  ) async {
    final sources = SourceStore(MemoryLifePersistence());
    final host = ReadyHost(sources);
    final publication = LocalPublicationContext(MemoryLifePersistence());
    final card = _card('card-pc-full');
    final older = hostEntry(card, key: 'older');
    older['time'] = {...card['time'] as Map, 'anchor_date': '2026-03-01'};
    final drafts = <String>[];
    await _pump(
      tester,
      LocalProfileResults(
        host: host,
        publication: publication,
        repository: _Saved(MemoryLifePersistence(), publication, sources, {
          // The whole result counts as historical once any card is carried
          // over; answers follow each card instead.
          'historical': true,
          'historical_keys': ['older'],
          'entries': [hostEntry(card, key: 'newer'), older],
          'available_evidence_ids': <String>[],
        }),
        kind: 'timeline',
        language: 'en',
        onAction: drafts.add,
      ),
    );
    expect(
      find.byKey(const ValueKey('timeline-option-newer-Alex will')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('timeline-option-older-Alex will')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('timeline-card-older')),
        matching: find.text('Who should own the final edit of the draft?'),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    publication.dispose();
  });

  testWidgets('a minimal local card shows no placeholders', (tester) async {
    await _pump(
      tester,
      TimelineBriefs(
        entries: [hostEntry(_card('card-mobile-minimal'), key: 'min')],
      ),
    );
    expect(find.text('A recurring topic in recent notes'), findsOneWidget);
    expect(find.byKey(const ValueKey('timeline-people-min')), findsNothing);
    expect(find.byKey(const ValueKey('timeline-question-min')), findsNothing);
    expect(find.byKey(const ValueKey('timeline-closing-min')), findsNothing);
    expect(find.byKey(const ValueKey('timeline-category-min')), findsNothing);
    expect(
      find.byKey(const ValueKey('timeline-kind-min-insight')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('time labels stop at two', (tester) async {
    final entry = hostEntry(_card('card-kind-deadline'), key: 'due');
    entry['time'] = {
      ...entry['time'] as Map,
      'anchor_date': '2026-03-10',
      'anchor_basis': 'reported',
      'scheduled_on': '2026-03-20',
      'due_on': '2026-03-25',
      'last_reported_on': '2026-03-10',
    };
    await _pump(tester, TimelineBriefs(entries: [entry]));
    final labels = find.descendant(
      of: find.byKey(const ValueKey('timeline-time-due')),
      matching: find.byType(Text),
    );
    expect(labels, findsNWidgets(2));
  });

  testWidgets('cards without an anchor date group under Date unclear', (
    tester,
  ) async {
    final dated = hostEntry(_card('card-kind-progress'), key: 'dated');
    final unclear = hostEntry(_card('card-kind-insight'), key: 'unclear');
    unclear['time'] = {...unclear['time'] as Map, 'anchor_date': null};
    for (final (language, label, hint) in [
      ('zh', '时间待明确', '以下事项尚无可用于排序的日期。'),
      ('en', 'Date unclear', 'These items have no date to sort by.'),
    ]) {
      await _pump(
        tester,
        TimelineBriefs(entries: [unclear, dated], language: language),
      );
      expect(find.text(label), findsOneWidget);
      expect(find.text(hint), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('timeline-card-dated'))).dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const ValueKey('timeline-card-unclear')))
              .dy,
        ),
      );
      expect(
        tester.getTopLeft(find.text(label)).dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const ValueKey('timeline-card-unclear')))
              .dy,
        ),
      );
    }
  });

  testWidgets('malformed fields are skipped instead of throwing', (
    tester,
  ) async {
    await _pump(
      tester,
      TimelineBriefs(
        entries: [
          {
            'key': 'bad',
            'kind': 'timeline',
            'observed_at': 'not a date',
            'time': {'anchor_date': 'nope'},
            'evidence_ids': 'none',
            'brief': {
              'title': 42,
              'kind': 7,
              'category': ['x'],
              'facts': [
                {'text': null, 'label': 3, 'tone': 'loud'},
                'loose',
              ],
              'why_now': false,
              'next_steps': [
                {'title': 'Step without detail'},
              ],
              'people': [
                {'name': 1},
                'Alex',
              ],
              'question': {
                'text': 'Pick one?',
                'options': [
                  {'label': 2},
                ],
              },
              'closing': 9,
              'status_label': null,
            },
          },
        ],
        onAction: (_) {},
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Step without detail'), findsOneWidget);
    // Same as the desktop card: the question text stays, without options.
    expect(find.text('Pick one?'), findsOneWidget);
    expect(find.byType(OutlinedButton), findsNothing);
  });

  testWidgets('a refresh keeps the expanded count', (tester) async {
    Map<String, dynamic> row(int i) => {
      ...hostEntry(_card('card-mobile-minimal'), key: 'r$i'),
      'time': {
        ...(_card('card-mobile-minimal')['time'] as Map),
        'anchor_date': '2026-03-${(i + 1).toString().padLeft(2, '0')}',
      },
    };
    final rows = [for (var i = 0; i < 20; i++) row(i)];
    await _pump(tester, TimelineBriefs(entries: rows));
    expect(find.byKey(const ValueKey('timeline-card-r10')), findsNothing);
    await tester.ensureVisible(find.textContaining('继续查看进展'));
    await tester.tap(find.textContaining('继续查看进展'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('timeline-card-r10')), findsOneWidget);
    await _pump(tester, TimelineBriefs(entries: [...rows, row(20)]));
    expect(find.byKey(const ValueKey('timeline-card-r10')), findsOneWidget);
    expect(find.byKey(const ValueKey('timeline-card-r20')), findsOneWidget);
  });

  group('opening line', () {
    late PersonalStore store;
    setUp(() => store = PersonalStore(send: (_) => false));
    tearDown(() => store.dispose());

    testWidgets('Host opening replaces the section name', (tester) async {
      await _pump(
        tester,
        SizedBox(
          height: 2000,
          child: TimelinePage(
            store: store,
            language: 'zh',
            sourceTimeline: TimelineBriefs(
              entries: [hostEntry(_card('card-mobile-minimal'))],
              opening: '这周整体平稳，有一份草稿在等你。',
            ),
          ),
        ),
      );
      expect(find.text('这周整体平稳，有一份草稿在等你。'), findsOneWidget);
      expect(find.text('近期简报'), findsNothing);
      expect(find.text('近况'), findsNothing);
    });

    testWidgets('without an opening the original name stays, once', (
      tester,
    ) async {
      await _pump(
        tester,
        SizedBox(
          height: 2000,
          child: TimelinePage(
            store: store,
            language: 'zh',
            sourceTimeline: TimelineBriefs(
              entries: [hostEntry(_card('card-mobile-minimal'))],
            ),
          ),
        ),
      );
      expect(find.text('近期简报'), findsOneWidget);
      expect(find.text('近况'), findsNothing);
    });

    testWidgets('local opening and discuss actions reach the page', (
      tester,
    ) async {
      final sources = SourceStore(MemoryLifePersistence());
      final host = ReadyHost(sources);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      final card = _card('card-pc-full');
      final drafts = <String>[];
      final local = LocalProfileResults(
        host: host,
        publication: publication,
        repository: _Saved(MemoryLifePersistence(), publication, sources, {
          'opening': 'A quiet week overall.',
          'entries': [hostEntry(card, key: 'local')],
          'available_evidence_ids': <String>[],
        }),
        kind: 'timeline',
        language: 'en',
        onAction: drafts.add,
      );
      await _pump(
        tester,
        SizedBox(
          height: 2000,
          child: TimelinePage(
            store: store,
            language: 'en',
            sourceTimeline: local,
          ),
        ),
      );
      expect(find.text('A quiet week overall.'), findsOneWidget);
      expect(find.text('Recent briefing'), findsNothing);
      await tester.ensureVisible(find.text('Not decided'));
      await tester.tap(find.text('Not decided'));
      expect(drafts.single, contains('Not decided'));
      await tester.pumpWidget(const SizedBox());
      host.dispose();
      publication.dispose();
    });
  });

  for (final (language, labels) in [
    ('zh', ['需留意', '正面']),
    ('en', ['Needs attention', 'Positive']),
  ]) {
    testWidgets('tone dots have a $language screen-reader name', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        TimelineBriefs(
          entries: [hostEntry(_card('card-pc-full'), key: 'tone')],
          language: language,
        ),
      );
      for (final label in labels) {
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      }
      handle.dispose();
    });
  }

  testWidgets('risk tone is named too', (tester) async {
    final handle = tester.ensureSemantics();
    final entry = hostEntry(_card('card-pc-full'), key: 'risk');
    ((entry['brief'] as Map)['facts'] as List)[0] = {
      'text': 'Only text and a tone.',
      'tone': 'risk',
    };
    await _pump(tester, TimelineBriefs(entries: [entry], language: 'en'));
    expect(find.bySemanticsLabel('Risk'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('quick action drafts follow the interface language', (
    tester,
  ) async {
    final drafts = <String>[];
    await _pump(
      tester,
      TimelineBriefs(
        entries: [hostEntry(_card('card-pc-full'), key: 'act')],
        language: 'en',
        onAction: drafts.add,
      ),
    );
    await tester.ensureVisible(find.text('Draft a reply'));
    await tester.tap(find.text('Draft a reply'));
    await tester.tap(find.text('Talk it through'));
    expect(drafts, hasLength(2));
    for (final draft in drafts) {
      expect(draft, contains('The sample report draft is waiting for review'));
      expect(
        RegExp(r'[\u4e00-\u9fff]').hasMatch(draft),
        isFalse,
        reason: draft,
      );
    }
  });
}
