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
import 'package:nova_mobile/ui/workbench_page.dart';
import 'package:nova_mobile/ui/profile_tags.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'local_profile_results_test.dart' show ReadyHost;

class _Saved extends ProfileRepository {
  _Saved(super.persistence, super.publication, super.sources, this.saved);
  final Map<String, dynamic> saved;
  @override
  Map<String, dynamic> get value => saved;
  @override
  Future<void> open() async {}
}

const _contract = '../../tests/fixtures/personal-agent/v1/contract/valid';

Map<String, dynamic> _profile(String name) => parseProfileContract(
  jsonDecode(File('$_contract/$name.json').readAsStringSync()),
);

Future<void> _pump(
  WidgetTester tester,
  Map<String, dynamic> profile, {
  String language = 'en',
  DateTime? now,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: ProfileTags(
            // A new key each time: every pump is a fresh visit.
            key: UniqueKey(),
            scope: 'test',
            keywords: profileKeywordItems(profile['keywords']),
            interests: profileInterestItems(profile['interests']),
            language: language,
            now: now ?? DateTime.utc(2026, 3, 12),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('keywords and interests render as chips; interests expand', (
    tester,
  ) async {
    await _pump(tester, _profile('profile-full'));
    expect(find.text('Reports'), findsOneWidget);
    expect(find.text('B2B'), findsOneWidget);
    expect(find.text('Note taking'), findsOneWidget);
    expect(find.text('Planning'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('profile-keyword-k_sample01')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('profile-interest-i_sample01')),
      findsOneWidget,
    );
    expect(find.text('Keeps structured notes for each meeting.'), findsNothing);
    await tester.tap(find.text('Note taking'));
    await tester.pumpAndSettle();
    expect(
      find.text('Keeps structured notes for each meeting.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Note taking'));
    await tester.pumpAndSettle();
    expect(find.text('Keeps structured notes for each meeting.'), findsNothing);
  });

  testWidgets('first visit marks nothing new; later additions are new', (
    tester,
  ) async {
    final profile = _profile('profile-full');
    await _pump(tester, profile, now: DateTime.utc(2026, 3, 10));
    expect(find.text('New'), findsNothing);
    expect(find.textContaining('This week I noticed'), findsNothing);

    // Two items arrive after that visit.
    final later = {
      ...profile,
      'keywords': [
        ...profile['keywords'] as List,
        {'id': 'k_new', 'text': 'Roadmaps', 'added_at': '2026-03-11T09:00:00Z'},
      ],
      'interests': [
        ...profile['interests'] as List,
        {
          'id': 'i_new',
          'label': 'Field research',
          'detail': '',
          'added_at': '2026-03-11T10:00:00Z',
        },
      ],
    };
    await _pump(tester, later, now: DateTime.utc(2026, 3, 12));
    expect(find.text('New'), findsNWidgets(2));
    expect(
      find.text(
        'This week I noticed you have started to care about Field research and Roadmaps',
      ),
      findsOneWidget,
    );
    // Seen now: the next visit marks nothing.
    await _pump(tester, later, now: DateTime.utc(2026, 3, 13));
    expect(find.text('New'), findsNothing);
  });

  testWidgets('Chinese copy and the sentence names at most two', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'profile_seen_at.test': DateTime.utc(2026, 3, 1).millisecondsSinceEpoch,
    });
    final profile = {
      'keywords': [
        for (final (i, word) in ['周报', '复盘', '排期'].indexed)
          {
            'id': 'k$i',
            'text': word,
            'added_at': '2026-03-0${i + 5}T00:00:00Z',
          },
      ],
      'interests': <Map>[],
    };
    await _pump(tester, profile, language: 'zh', now: DateTime.utc(2026, 3, 9));
    expect(find.text('新'), findsNWidgets(3));
    expect(find.text('这周我注意到你开始关心 排期、复盘'), findsOneWidget);
  });

  testWidgets('older new items get the mark but no weekly sentence', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'profile_seen_at.test': DateTime.utc(2026, 1, 1).millisecondsSinceEpoch,
    });
    await _pump(
      tester,
      _profile('profile-full'),
      now: DateTime.utc(2026, 4, 30),
    );
    expect(find.text('New'), findsNWidgets(4));
    expect(find.textContaining('This week'), findsNothing);
  });

  testWidgets('items without added_at are never new', (tester) async {
    SharedPreferences.setMockInitialValues({
      'profile_seen_at.test': DateTime.utc(2026, 1, 1).millisecondsSinceEpoch,
    });
    await _pump(tester, _profile('profile-without-added-at'));
    expect(find.text('New'), findsNothing);
    expect(find.text('Reports'), findsOneWidget);
  });

  testWidgets('a keyword naming an interest shows once, as the interest', (
    tester,
  ) async {
    await _pump(tester, {
      'keywords': [
        {'id': 'k1', 'text': 'planning'},
        {'id': 'k2', 'text': 'Reports'},
      ],
      'interests': [
        {'id': 'i1', 'label': 'Planning', 'detail': ''},
      ],
    });
    expect(find.byKey(const ValueKey('profile-keyword-k1')), findsNothing);
    expect(find.byKey(const ValueKey('profile-keyword-k2')), findsOneWidget);
    expect(find.byKey(const ValueKey('profile-interest-i1')), findsOneWidget);
  });

  testWidgets('an empty profile does not count as the first visit', (
    tester,
  ) async {
    await _pump(tester, {'keywords': <Map>[], 'interests': <Map>[]});
    final storage = await SharedPreferences.getInstance();
    expect(storage.getInt('profile_seen_at.test'), isNull);
  });

  test('legacy interest strings and maps convert to label and detail', () {
    expect(profileInterestItems(['写作：每周整理笔记', 'Running', 7, '']), [
      {'label': '写作', 'detail': '每周整理笔记'},
      {'label': 'Running', 'detail': ''},
    ]);
    expect(
      profileInterestItems([
        {
          'label': 'Design',
          'detail': 'Type',
          'added_at': '2026-03-01T00:00:00Z',
        },
        {'text': 'Music: jazz'},
        {'label': 3},
      ]),
      [
        {
          'label': 'Design',
          'detail': 'Type',
          'added_at': '2026-03-01T00:00:00Z',
        },
        {'label': 'Music', 'detail': 'jazz'},
      ],
    );
    expect(
      profileKeywordItems([
        'B2B',
        {'text': 'Web3'},
        {'text': 4},
        null,
      ]),
      [
        {'text': 'B2B'},
        {'text': 'Web3'},
      ],
    );
  });

  testWidgets('paired Profile shows Host keywords and interests as chips', (
    tester,
  ) async {
    final file = File('$_contract/profile-full.json');
    final presentation = jsonDecode(file.readAsStringSync()) as Map;
    final store = PersonalStore(send: (_) => false);
    addTearDown(store.dispose);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'profile': {'about': '', 'version': 0},
      },
      // personal_adapter maps the Space profile_presentation here.
      'profile_preparation': {
        'draft': {
          ...presentation,
          'interests': ['Note taking：Keeps structured notes for each meeting.'],
          'interest_items': presentation['interests'],
        },
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkbenchPage(
            store: store,
            page: 5,
            language: 'zh',
            onSettings: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('关键词'), findsOneWidget);
    expect(find.text('关注'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('profile-keyword-k_sample02')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('profile-interest-i_sample02')),
      findsOneWidget,
    );
    expect(find.text('编辑'), findsNothing);
    expect(find.text('纠正'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('local Profile shows its keyword and interest items as chips', (
    tester,
  ) async {
    final sources = SourceStore(MemoryLifePersistence());
    final host = ReadyHost(sources);
    final publication = LocalPublicationContext(MemoryLifePersistence());
    final profile = _profile('profile-full');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LocalProfileResults(
              host: host,
              publication: publication,
              kind: 'profile',
              language: 'en',
              repository: _Saved(
                MemoryLifePersistence(),
                publication,
                sources,
                {
                  'entries': [
                    {
                      'key': 'about',
                      'kind': 'profile',
                      'text': profile['about'],
                      'evidence_ids': ['e1'],
                    },
                    for (final key in ['interests', 'keywords'])
                      {
                        'key': key,
                        'kind': 'profile',
                        'text': 'legacy text for $key',
                        'evidence_ids': ['e1'],
                        'items': [
                          for (final item in profile[key] as List)
                            {
                              ...item as Map,
                              'refs': ['e1'],
                            },
                        ],
                      },
                  ],
                  'available_evidence_ids': ['e1'],
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(profile['about'] as String), findsOneWidget);
    expect(find.text('legacy text for keywords'), findsNothing);
    expect(find.text('legacy text for interests'), findsNothing);
    expect(
      find.byKey(const ValueKey('profile-keyword-k_sample01')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('profile-interest-i_sample01')),
      findsOneWidget,
    );
    // Each tag group keeps a way to its source messages.
    expect(
      find.byKey(const ValueKey('profile-keywords-sources')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('profile-interests-sources')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('profile-keywords-sources')));
    await tester.pumpAndSettle();
    expect(find.text('Source messages'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    // An expanded interest offers its own sources, even without a detail.
    await tester.tap(find.text('Planning'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('profile-interest-sources-i_sample02')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Source messages'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    publication.dispose();
  });

  test('display items keep their references', () {
    expect(
      profileKeywordItems([
        {
          'text': 'B2B',
          'refs': ['e1'],
        },
      ]),
      [
        {
          'text': 'B2B',
          'refs': ['e1'],
        },
      ],
    );
    expect(
      profileInterestItems([
        {
          'label': 'Design',
          'detail': '',
          'refs': ['e2', 3],
        },
      ]),
      [
        {
          'label': 'Design',
          'detail': '',
          'refs': ['e2'],
        },
      ],
    );
  });

  testWidgets('visit times are kept per profile scope', (tester) async {
    final profile = _profile('profile-full');
    Future<void> visit(String scope, DateTime now) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProfileTags(
              key: UniqueKey(),
              scope: scope,
              keywords: profileKeywordItems(profile['keywords']),
              interests: profileInterestItems(profile['interests']),
              language: 'en',
              now: now,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    SharedPreferences.setMockInitialValues({
      'profile_seen_at.host.space-a': DateTime.utc(2026).millisecondsSinceEpoch,
    });
    await visit('host.space-a', DateTime.utc(2026, 3, 12));
    expect(find.text('New'), findsWidgets);
    // Another Space's profile does not borrow that visit: a first visit.
    await visit('host.space-b', DateTime.utc(2026, 3, 12));
    expect(find.text('New'), findsNothing);
  });

  testWidgets('the paired Profile keys its visit time by Space', (
    tester,
  ) async {
    final store = PersonalStore(send: (_) => false);
    addTearDown(store.dispose);
    store.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'profile': {'about': '', 'version': 0},
      },
      'profile_preparation': {
        'draft': {
          'keywords': [
            {'id': 'k1', 'text': 'Reports'},
          ],
        },
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkbenchPage(
            store: store,
            page: 5,
            language: 'en',
            profileScope: 'host.space-1',
            onSettings: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final storage = await SharedPreferences.getInstance();
    expect(storage.getInt('profile_seen_at.host.space-1'), isNotNull);
    await tester.pumpWidget(const SizedBox());
  });
}
