import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/connectors/feishu/host.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/profile_generation_coordinator.dart';
import 'package:nova_mobile/ui/profile_generation_status.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/personal/models.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/local_profile_results.dart';
import 'package:nova_mobile/ui/workbench_page.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

class ReadyHost extends FeishuHost {
  ReadyHost(SourceStore sources) : super(sources: sources) {
    sources.addListener(notifyListeners);
  }
  void emitProgress() => notifyListeners();
  @override
  bool get ready => true;
  @override
  bool get restored => true;
  @override
  void dispose() {
    sources.removeListener(notifyListeners);
    super.dispose();
  }
}

/// Local data is open, but Feishu itself is not connected or authorized.
class RestoredHost extends ReadyHost {
  RestoredHost(super.sources);
  @override
  bool get ready => false;
}

/// Feishu claims to be ready while local state has not been opened yet.
class UnrestoredHost extends ReadyHost {
  UnrestoredHost(super.sources);
  @override
  bool get restored => false;
}

class _CountingProfile extends ProfileRepository {
  _CountingProfile(super.persistence, super.publication, super.sources);
  int reads = 0;
  @override
  Map<String, dynamic>? get value {
    reads++;
    return super.value;
  }
}

class _ProgressGeneration extends ProfileGenerationCoordinator {
  _ProgressGeneration()
    : super(
        persistence: MemoryLifePersistence(),
        inspect: () async => null,
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {},
        cancel: () {},
        failureCode: (_) => 'failed',
        autoSchedule: false,
      );
  void emitProgress() => notifyListeners();
}

class _RevokingEvidenceSource extends SourceStore {
  _RevokingEvidenceSource(super.persistence, {super.now});
  bool revokeAfterRead = false;
  @override
  Future<List<Map<String, dynamic>>> readAuthorizedEvidenceAsync(
    String provider,
    String purpose,
  ) async {
    final records = await super.readAuthorizedEvidenceAsync(provider, purpose);
    if (revokeAfterRead) await grantProcessing(provider, purpose, false);
    return records;
  }
}

class _FlakyProfile extends ProfileRepository {
  _FlakyProfile(super.persistence, super.publication, super.sources);
  bool fail = true;
  @override
  Future<void> open() async {
    if (fail) throw StateError('locked');
  }
}

/// A projection is stored on this device but cannot be shown for the current
/// Space, device or identity.
class _StoredElsewhereProfile extends ProfileRepository {
  _StoredElsewhereProfile(super.persistence, super.publication, super.sources);
  @override
  Future<void> open() async {}
  @override
  bool get hasStoredResult => true;
}

class _BriefProfile extends ProfileRepository {
  _BriefProfile(super.persistence, super.publication, super.sources, this.now);
  final DateTime now;
  @override
  Map<String, dynamic> get value => {
    'entries': [
      {
        'key': 'event',
        'kind': 'timeline',
        'policy_revision': 2,
        'text': 'brief',
        'brief': {'title': 'brief'},
        'observed_at': now.toIso8601String(),
        'evidence_ids': <String>[],
      },
    ],
  };
}

class _RetainedProfile extends ProfileRepository {
  _RetainedProfile(super.persistence, super.publication, super.sources);
  @override
  Future<void> open() async {}
  @override
  Map<String, dynamic> get value => {
    'generated_at': '2026-10-19T05:17:00Z',
    'historical': true,
    'partial': true,
    'incomplete_batches': 1,
    'available_evidence_ids': <String>[],
    'coverage': {
      'eligible_records': 10,
      'validated_observation_records': 2,
      'final_original_records': 1,
      'unobserved_records': 8,
    },
    'entries': [
      {
        'key': 'event',
        'kind': 'timeline',
        'policy_revision': 2,
        'text': 'Retained timeline content.',
        'observed_at': '2026-10-18T05:17:00Z',
        'evidence_ids': <String>[],
      },
      {
        'key': 'about',
        'kind': 'profile',
        'text': 'Retained profile content.',
        'evidence_ids': <String>[],
      },
    ],
  };
}

class _LabelSources extends SourceStore {
  _LabelSources() : super(MemoryLifePersistence());
  @override
  List<Map<String, dynamic>> messagesByEvidenceIds(Iterable<Object?> ids) => [
    for (final relation in [
      'self',
      'addressed',
      'participant',
      'app',
      'unknown',
    ])
      {
        'created_at': DateTime.utc(2026, 10, 29).millisecondsSinceEpoch,
        'relation': relation,
        'text': 'Synthetic $relation message',
      },
  ];
}

class _LabelProfile extends ProfileRepository {
  _LabelProfile(super.persistence, super.publication, super.sources);
  @override
  Future<void> open() async {}
  @override
  Map<String, dynamic> get value => {
    'generated_at': '2026-10-29T00:00:00Z',
    'available_evidence_ids': ['e1'],
    'entries': [
      {
        'key': 'about',
        'kind': 'profile',
        'text': 'Synthetic profile',
        'evidence_ids': ['e1'],
      },
    ],
  };
}

void main() {
  for (final language in ['zh', 'en']) {
    testWidgets(
      'source author labels distinguish five relations in $language',
      (tester) async {
        final sources = _LabelSources();
        final host = ReadyHost(sources);
        final publication = LocalPublicationContext(MemoryLifePersistence());
        await publication.open();
        final profile = _LabelProfile(
          MemoryLifePersistence(),
          publication,
          sources,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LocalProfileResults(
                host: host,
                publication: publication,
                repository: profile,
                kind: 'profile',
                language: language,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Synthetic profile'));
        await tester.pumpAndSettle();
        for (final label
            in language == 'zh'
                ? ['我', '直接@你', '其他参与者', '应用或机器人', '未知']
                : [
                    'You',
                    'Directly mentions you',
                    'Another participant',
                    'App or bot',
                    'Unknown',
                  ]) {
          expect(find.textContaining(' · $label'), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox());
        host.dispose();
        publication.dispose();
      },
    );
  }

  test(
    'publication rechecks consent after the asynchronous evidence read',
    () async {
      final now = DateTime.utc(2026, 10, 18);
      final sources = _RevokingEvidenceSource(
        MemoryLifePersistence(),
        now: () => now,
      );
      await sources.bind('self', 1);
      await sources.select('c', now);
      await sources.ingestPage(
        sources.fence('c'),
        [
          {
            'message_id': 'm',
            'create_time': '${now.millisecondsSinceEpoch}',
            'msg_type': 'text',
            'body': {'content': '{"text":"synthetic original"}'},
          },
        ],
        nextPage: null,
        windowEnd: now,
      );
      await sources.grantProcessing('p', 'profile', true);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      final disk = MemoryLifePersistence();
      final profile = ProfileRepository(disk, publication, sources);
      final ref = sources.messages('c').single['evidence_id'];
      sources.revokeAfterRead = true;
      await expectLater(
        profile.publish(
          jsonEncode([
            {
              'key': 'about',
              'kind': 'profile',
              'text': 'Must not publish',
              'evidence_ids': [ref],
            },
          ]),
          sourceRevision: sources.revision,
          consentRevision: sources.processingRevision,
          provider: 'p',
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'code',
            'processing_consent_required',
          ),
        ),
      );
      expect(disk.value, isNull);
      expect(profile.hasStoredResult, false);
      sources.dispose();
      publication.dispose();
    },
  );
  testWidgets(
    'progress skips profile reads while partial publication refreshes immediately',
    (tester) async {
      final now = DateTime.utc(2026, 10, 18);
      final sources = SourceStore(MemoryLifePersistence(), now: () => now);
      await sources.bind('self', 1);
      await sources.select('c', now);
      final message = {
        'message_id': 'm',
        'sender': {'id_type': 'open_id', 'id': 'self'},
        'create_time': '${now.millisecondsSinceEpoch}',
        'msg_type': 'text',
        'body': {'content': '{"text":"synthetic original"}'},
      };
      await sources.ingestPage(
        sources.fence('c'),
        [message],
        nextPage: null,
        windowEnd: now,
      );
      await sources.grantProcessing('p', 'profile', true);
      final host = ReadyHost(sources);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      final profile = _CountingProfile(
        MemoryLifePersistence(),
        publication,
        sources,
      );
      final progress = _ProgressGeneration();
      final ref = sources.messages('c').single['evidence_id'];
      Future<void> publish(String text, int covered) => profile
          .publish(
            jsonEncode([
              {
                'key': 'about',
                'kind': 'profile',
                'text': text,
                'evidence_ids': [ref],
              },
            ]),
            sourceRevision: sources.revision,
            consentRevision: sources.processingRevision,
            provider: 'p',
            partial: true,
            coverage: {
              'eligible_records': 2,
              'validated_observation_records': covered,
              'final_original_records': 1,
              'unobserved_records': 2 - covered,
            },
          )
          .then((_) {});
      await publish('First partial profile', 1);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: LocalProfileResults(
                host: host,
                publication: publication,
                repository: profile,
                generation: progress,
                kind: 'profile',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('First partial profile'), findsOneWidget);
      final reads = profile.reads;
      for (var i = 0; i < 5; i++) {
        host.emitProgress();
        progress.emitProgress();
        await tester.pump();
      }
      expect(profile.reads, reads);
      final sourceRevision = sources.revision;
      await sources.ingestPage(
        sources.fence('c'),
        [message],
        nextPage: null,
        windowEnd: now.add(const Duration(seconds: 1)),
      );
      await tester.pump();
      expect(sources.revision, sourceRevision);
      expect(profile.reads, reads);
      await publish('New partial profile', 2);
      progress.emitProgress();
      await tester.pump();
      expect(find.text('New partial profile'), findsOneWidget);
      expect(find.text('First partial profile'), findsNothing);
      expect(profile.reads, greaterThan(reads));
      final updatedReads = profile.reads;
      await sources.grantProcessing('p', 'profile', false);
      await tester.pump();
      expect(profile.reads, greaterThan(updatedReads));
      await tester.pumpWidget(const SizedBox());
      progress.dispose();
      host.dispose();
      publication.dispose();
    },
  );
  for (final expire in [false, true]) {
    testWidgets(
      'local history survives ${expire ? 'expiry' : 'processing withdrawal'} and unavailable evidence stays hidden',
      (tester) async {
        var now = DateTime.utc(2026, 10, 18);
        final sourceTime = now
            .subtract(const Duration(days: 30))
            .add(const Duration(seconds: 2));
        final sources = SourceStore(MemoryLifePersistence(), now: () => now);
        await sources.bind('self', 1);
        await sources.select('c', sourceTime);
        await sources.ingestPage(
          sources.fence('c'),
          [
            {
              'message_id': 'm',
              'sender': {'id_type': 'open_id', 'id': 'self'},
              'create_time': '${sourceTime.millisecondsSinceEpoch}',
              'msg_type': 'text',
              'body': {'content': '{"text":"synthetic original plan"}'},
            },
          ],
          nextPage: null,
          windowEnd: now,
        );
        await sources.grantProcessing('p', 'profile', true);
        final host = ReadyHost(sources);
        final publication = LocalPublicationContext(MemoryLifePersistence());
        await publication.open();
        final disk = MemoryLifePersistence();
        final profile = ProfileRepository(disk, publication, sources);
        final ref = sources.messages('c').single['evidence_id'];
        await profile.publish(
          jsonEncode([
            {
              'key': 'about',
              'kind': 'profile',
              'text': 'Grounded profile',
              'evidence_ids': [ref],
            },
            {
              'key': 'event',
              'kind': 'timeline',
              'policy_revision': 2,
              'text': 'Grounded plan',
              'observed_at': sourceTime.toIso8601String(),
              'evidence_ids': [ref],
            },
          ]),

          sourceRevision: sources.revision,
          consentRevision: sources.processingRevision,
          provider: 'p',
          incompleteBatches: 1,
          partial: true,
          coverage: {
            'eligible_records': 10,
            'validated_observation_records': 2,
            'final_original_records': 1,
            'unobserved_records': 8,
          },
        );
        final saved = disk.value;
        final priorRevision = profile.value!['revision'];
        await expectLater(
          profile.publish(
            jsonEncode(profile.value!['entries']),

            sourceRevision: sources.revision,
            consentRevision: sources.processingRevision,
            provider: 'p',
            partial: true,
            coverage: {
              'eligible_records': 10,
              'validated_observation_records': 1,
              'final_original_records': 1,
              'unobserved_records': 9,
            },
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'code',
              'profile_result_more_complete',
            ),
          ),
        );
        expect(disk.value, saved);
        expect(profile.value!['revision'], priorRevision);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: LocalProfileResults(
                  host: host,
                  publication: publication,
                  repository: profile,
                  kind: 'all',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Grounded profile'), findsOneWidget);
        expect(find.text('部分内容'), findsOneWidget);
        expect(find.textContaining('近况可能不完整'), findsNothing);
        expect(find.textContaining('已整理 2 / 10 条消息'), findsNothing);
        await tester.ensureVisible(find.text('整理范围'));
        await tester.tap(find.text('整理范围'));
        await tester.pumpAndSettle();
        expect(find.textContaining('已整理 2 / 10 条消息'), findsOneWidget);
        expect(find.textContaining('还有 8 条待整理'), findsOneWidget);
        expect(find.textContaining('近况可能不完整'), findsOneWidget);
        final reopened = ProfileRepository(disk, publication, sources);
        await reopened.open();
        expect(reopened.value?['partial'], true);
        expect(reopened.value?['coverage']['final_original_records'], 1);
        expect(disk.value, saved);
        await tester.ensureVisible(find.text('Grounded plan'));
        await tester.tap(find.text('Grounded plan'));
        await tester.pumpAndSettle();
        expect(find.text('synthetic original plan'), findsOneWidget);
        if (expire) {
          now = now.add(const Duration(days: 30, seconds: 3));
          await tester.pump(const Duration(days: 30, seconds: 3));
        } else {
          await sources.grantProcessing('p', 'profile', false);
        }
        await tester.pumpAndSettle();
        expect(find.text('synthetic original plan'), findsNothing);
        expect(find.text('原始来源已不可用，仍保留此前整理的内容。'), findsNothing);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect(find.text('Grounded profile'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        host.dispose();
        publication.dispose();
      },
    );
  }
  for (final language in ['zh', 'en']) {
    for (final kind in ['timeline', 'profile']) {
      for (final phase in [
        ProfileGenerationPhase.working,
        ProfileGenerationPhase.paused,
        ProfileGenerationPhase.ready,
        ProfileGenerationPhase.waiting,
      ]) {
        testWidgets(
          'retained $kind is prominent with one $phase status in $language',
          (tester) async {
            final width = language == 'zh' ? 320.0 : 360.0;
            tester.view.physicalSize = Size(width, 820);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            final sources = SourceStore(MemoryLifePersistence());
            final host = ReadyHost(sources);
            final publication = LocalPublicationContext(
              MemoryLifePersistence(),
            );
            await publication.open();
            final repository = _RetainedProfile(
              MemoryLifePersistence(),
              publication,
              sources,
            );
            final generation = ProfileGenerationCoordinator(
              persistence: MemoryLifePersistence(),
              autoSchedule: false,
              inspect: () async => null,
              generate:
                  ({
                    required savedObservationsOnly,
                    required maxNewBatches,
                  }) async => fail('UI test must not generate'),
              cancel: () {},
              failureCode: (e) => '$e',
            )..phase = phase;
            if (phase == ProfileGenerationPhase.paused) {
              generation.code = 'profile_budget_exhausted';
            }
            await tester.pumpWidget(
              MaterialApp(
                theme: novaTheme(),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: const TextScaler.linear(2)),
                  child: child!,
                ),
                home: Scaffold(
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: LocalProfileResults(
                      host: host,
                      publication: publication,
                      repository: repository,
                      generation: generation,
                      kind: kind,
                      language: language,
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            final text = kind == 'timeline'
                ? 'Retained timeline content.'
                : 'Retained profile content.';
            expect(find.text(text), findsOneWidget);
            expect(
              find.textContaining(language == 'zh' ? '最近成功整理' : 'Updated ·'),
              findsOneWidget,
            );
            expect(
              find.text(language == 'zh' ? '历史结果' : 'Saved'),
              findsOneWidget,
            );
            expect(
              find.text(language == 'zh' ? '部分内容' : 'Partial'),
              findsOneWidget,
            );
            expect(find.byType(ProfileGenerationStatus), findsOneWidget);
            expect(
              find.textContaining(
                language == 'zh' ? '这是上次整理的结果' : 'These saved results',
              ),
              findsNothing,
            );
            expect(
              find.textContaining(
                language == 'zh' ? '还有部分内容待整理' : 'Some content remains',
              ),
              findsNothing,
            );
            expect(
              find.textContaining(
                language == 'zh' ? '无法与原文核对' : 'could not be checked',
              ),
              findsNothing,
            );
            expect(tester.getTopLeft(find.text(text)).dy, lessThan(820 * .8));
            if (phase == ProfileGenerationPhase.paused) {
              expect(
                find.text(
                  language == 'zh' ? '已整理的内容会保留。' : 'Existing results kept.',
                ),
                findsOneWidget,
              );
              final resume = find.widgetWithText(
                TextButton,
                language == 'zh' ? '继续' : 'Continue',
              );
              expect(resume, findsOneWidget);
              expect(tester.widget<TextButton>(resume).onPressed, isNotNull);
            }
            final details = find.text(
              language == 'zh' ? '整理范围' : 'Review coverage',
            );
            expect(
              tester.getTopLeft(details).dy,
              greaterThan(tester.getTopLeft(find.text(text)).dy),
            );
            await tester.ensureVisible(details);
            await tester.tap(details);
            await tester.pump(const Duration(milliseconds: 300));
            expect(
              find.textContaining(
                language == 'zh' ? '这是上次整理的结果' : 'These saved results',
              ),
              findsOneWidget,
            );
            expect(
              find.textContaining(
                language == 'zh' ? '还有部分内容待整理' : 'Some content remains',
              ),
              findsOneWidget,
            );
            expect(
              find.textContaining(
                language == 'zh' ? '无法与原文核对' : 'could not be checked',
              ),
              findsOneWidget,
            );
            expect(
              find.textContaining(
                language == 'zh'
                    ? '已整理 2 / 10 条消息'
                    : '2 / 10 messages reviewed',
              ),
              findsOneWidget,
            );
            expect(find.text(text), findsOneWidget);
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
            generation.dispose();
            host.dispose();
            publication.dispose();
          },
        );
      }
    }
  }

  testWidgets('restored local data renders while Feishu is not ready', (
    tester,
  ) async {
    final sources = SourceStore(MemoryLifePersistence());
    final host = RestoredHost(sources);
    final publication = LocalPublicationContext(MemoryLifePersistence());
    await publication.open();
    final repository = _RetainedProfile(
      MemoryLifePersistence(),
      publication,
      sources,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LocalProfileResults(
              host: host,
              publication: publication,
              repository: repository,
              kind: 'timeline',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(host.ready, false);
    expect(find.text('Retained timeline content.'), findsOneWidget);
    expect(find.text('还没有近况'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    publication.dispose();
  });

  testWidgets('an unrestored host hides saved content behind a loading state', (
    tester,
  ) async {
    final sources = SourceStore(MemoryLifePersistence());
    final host = UnrestoredHost(sources);
    final publication = LocalPublicationContext(MemoryLifePersistence());
    await publication.open();
    final repository = _RetainedProfile(
      MemoryLifePersistence(),
      publication,
      sources,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LocalProfileResults(
              host: host,
              publication: publication,
              repository: repository,
              kind: 'timeline',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Retained timeline content.'), findsNothing);
    expect(find.text('正在读取本机资料…'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    publication.dispose();
  });

  testWidgets('a failed local read shows its own error and retry', (
    tester,
  ) async {
    final sources = SourceStore(MemoryLifePersistence());
    final host = RestoredHost(sources);
    final publication = LocalPublicationContext(MemoryLifePersistence());
    await publication.open();
    final repository = _FlakyProfile(
      MemoryLifePersistence(),
      publication,
      sources,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LocalProfileResults(
              host: host,
              publication: publication,
              repository: repository,
              kind: 'timeline',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('无法读取此前生成的资料'), findsOneWidget);
    expect(find.text('还没有近况'), findsNothing);
    repository.fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('无法读取此前生成的资料'), findsNothing);
    expect(find.text('还没有近况'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    publication.dispose();
  });

  testWidgets(
    'stored results for another Space or account explain why they are hidden',
    (tester) async {
      final sources = SourceStore(MemoryLifePersistence());
      final host = RestoredHost(sources);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      final repository = _StoredElsewhereProfile(
        MemoryLifePersistence(),
        publication,
        sources,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: LocalProfileResults(
                host: host,
                publication: publication,
                repository: repository,
                kind: 'timeline',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('此设备此前生成的资料无法显示'), findsOneWidget);
      expect(find.text('还没有近况'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      host.dispose();
      publication.dispose();
    },
  );

  testWidgets('timeline empty state shows the supplied hint and action', (
    tester,
  ) async {
    final sources = SourceStore(MemoryLifePersistence());
    final host = RestoredHost(sources);
    final publication = LocalPublicationContext(MemoryLifePersistence());
    await publication.open();
    final repository = ProfileRepository(
      MemoryLifePersistence(),
      publication,
      sources,
    );
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LocalProfileResults(
              host: host,
              publication: publication,
              repository: repository,
              kind: 'timeline',
              language: 'en',
              emptyHint:
                  'Connect a source in Connectors and your updates will appear here.',
              onOpenConnectors: () => opened++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Connect a source in Connectors and your updates will appear here.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Open connectors'));
    expect(opened, 1);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    publication.dispose();
  });

  testWidgets('compact empty state shows the supplied hint and action', (
    tester,
  ) async {
    final sources = SourceStore(MemoryLifePersistence());
    final host = RestoredHost(sources);
    final publication = LocalPublicationContext(MemoryLifePersistence());
    await publication.open();
    final repository = ProfileRepository(
      MemoryLifePersistence(),
      publication,
      sources,
    );
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalProfileResults(
            host: host,
            publication: publication,
            repository: repository,
            kind: 'profile',
            compact: true,
            emptyHint: '打开连接器并连接数据源，之后会自动整理到这里。',
            onOpenConnectors: () => opened++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有个人介绍'), findsOneWidget);
    expect(find.text('打开连接器并连接数据源，之后会自动整理到这里。'), findsOneWidget);
    await tester.tap(find.text('打开连接器'));
    expect(opened, 1);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    publication.dispose();
  });

  test('today brief count waits for restored local data', () async {
    final sources = SourceStore(MemoryLifePersistence());
    final restored = RestoredHost(SourceStore(MemoryLifePersistence()));
    final unrestored = UnrestoredHost(SourceStore(MemoryLifePersistence()));
    final publication = LocalPublicationContext(MemoryLifePersistence());
    await publication.open();
    final now = DateTime(2026, 10, 19, 9);
    final repository = _BriefProfile(
      MemoryLifePersistence(),
      publication,
      sources,
      now,
    );
    expect(
      LocalProfileResults(
        host: restored,
        publication: publication,
        repository: repository,
        kind: 'timeline',
      ).todayBriefCount(now),
      1,
    );
    expect(
      LocalProfileResults(
        host: unrestored,
        publication: publication,
        repository: repository,
        kind: 'timeline',
      ).todayBriefCount(now),
      0,
    );
    restored.dispose();
    unrestored.dispose();
    publication.dispose();
  });

  // Manual editing is gone, so nothing can lift a once-edited state: only a
  // typed introduction that is still the one shown excludes the local about.
  for (final (about, draft, shown, label) in [
    ('', const <String, dynamic>{}, 'inferred about', 'cleared, no profile'),
    ('Typed long ago', const <String, dynamic>{}, 'typed wins', 'typed'),
    (
      'Typed long ago',
      const <String, dynamic>{
        'about': 'Generated intro',
        'work': [
          {'title': 'Report', 'text': 'Drafting the report'},
        ],
      },
      'inferred about',
      'generated profile',
    ),
  ]) {
    testWidgets('a once-edited profile ($label) shows what exists now', (
      tester,
    ) async {
      final store = PersonalStore(send: (_) => false)
        ..restore(
          PersonalSnapshot({
            'revision': 1,
            'life': {
              'profile': {'version': 2, 'about': about},
            },
            'profile_preparation': {'draft': draft},
          }),
        );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WorkbenchPage(
              store: store,
              page: 5,
              onSettings: () {},
              localProfile: (excludeAbout) =>
                  Text(excludeAbout ? 'typed wins' : 'inferred about'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(shown), findsOneWidget);
      final generated = draft.isNotEmpty;
      expect(
        find.text('Generated intro'),
        generated ? findsOneWidget : findsNothing,
      );
      expect(find.text('Report'), generated ? findsOneWidget : findsNothing);
      expect(
        find.text('Typed long ago'),
        about.isNotEmpty && !generated ? findsOneWidget : findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
      store.dispose();
    });
  }
}
