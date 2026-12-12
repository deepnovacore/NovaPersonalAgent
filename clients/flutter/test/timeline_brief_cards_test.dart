import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/ui/local_profile_results.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/ui/timeline_briefs.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'local_profile_results_test.dart' show ReadyHost;

class _PublishedProfile extends ProfileRepository {
  _PublishedProfile(
    super.persistence,
    super.publication,
    super.sources,
    this.saved,
  );
  final Map<String, dynamic> saved;
  int reads = 0;
  @override
  Map<String, dynamic> get value {
    reads++;
    return saved;
  }

  @override
  Future<void> open() async {}
}

// A cached source view can still contain records whose access just expired.
class _ExpiredSourceView extends SourceStore {
  _ExpiredSourceView()
    : super(MemoryLifePersistence(), now: () => DateTime.utc(2026, 12, 1));
  @override
  List<String> get sources => ['chat'];
  @override
  List<Map<String, dynamic>> messages(String id) => [
    {
      'evidence_id': 'ref',
      'created_at': DateTime.utc(2026, 10, 19).millisecondsSinceEpoch,
      'status': 'available',
      'text': 'Already expired original',
    },
  ];
}

Map<String, dynamic> _entry({bool steps = true}) => {
  'key': 'brief',
  'kind': 'timeline',
  'text': '兼容旧客户端的完整正文',
  'evidence_ids': ['ref'],
  'observed_at': '2026-10-19T09:00:00',
  'brief': {
    'title': '项目验收还差环境复核',
    'status_label': '待确认',
    'facts': [
      {'text': '同事报告接口检查已完成。', 'ref': 'ref', 'quote': '接口检查已完成'},
      {'text': '测试环境仍待复核。', 'ref': 'ref', 'quote': '环境待复核'},
    ],
    'why_now': '环境结果决定能否安排验收。',
    'next_steps': steps
        ? [
            {'title': '确认测试环境', 'detail': '先核对环境复核结果，再讨论验收时间。'},
          ]
        : [],
    'uncertainty': '尚未看到环境复核结论。',
  },
};

List<Map<String, dynamic>> _futureActivities() => [
  for (final item in [
    ('schedule', 'scheduled', '2026-12-11', '2026-10-28'),
    ('deadline', 'deadline', '2026-11-24', '2026-10-27'),
  ])
    {
      ..._entry(steps: false),
      'key': item.$1,
      'time': {
        'anchor_date': item.$3,
        'anchor_basis': item.$2,
        item.$2 == 'deadline' ? 'due_on' : 'scheduled_on': item.$3,
        'last_reported_on': item.$4,
        'as_of': '2026-11-02',
      },
    },
];

void main() {
  test(
    'shared and local profile today counts use effective report placement',
    () {
      final entries = _futureActivities();
      final sources = SourceStore(MemoryLifePersistence());
      final host = ReadyHost(sources);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      final profile = _PublishedProfile(
        MemoryLifePersistence(),
        publication,
        sources,
        {'entries': entries},
      );
      final local = LocalProfileResults(
        host: host,
        publication: publication,
        repository: profile,
        kind: 'timeline',
      );
      final shared = TimelineBriefs(entries: entries);
      for (final count in [local.todayBriefCount, shared.todayBriefCount]) {
        expect(count(DateTime(2026, 10, 28)), 1);
        expect(count(DateTime(2026, 10, 27)), 1);
        expect(count(DateTime(2026, 12, 11)), 0);
        expect(count(DateTime(2026, 11, 24)), 0);
      }
      host.dispose();
      publication.dispose();
    },
  );

  for (final language in ['zh', 'en']) {
    testWidgets(
      'future activities group by reports and show compact dates in $language',
      (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: SingleChildScrollView(
                  child: TimelineBriefs(
                    entries: _futureActivities(),
                    language: language,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final day in ['2026-10-28', '2026-10-27']) {
          expect(
            find.byKey(ValueKey('brief-timeline-date-${day}T00:00:00.000')),
            findsOneWidget,
          );
        }
        for (final day in ['2026-12-11', '2026-11-24']) {
          expect(
            find.byKey(ValueKey('brief-timeline-date-${day}T00:00:00.000')),
            findsNothing,
          );
        }
        expect(
          find.text(
            language == 'zh' ? '安排于 12月11日' : 'Scheduled for 2026-12-11',
          ),
          findsOneWidget,
        );
        expect(
          find.text(language == 'zh' ? '截止 11月24日' : 'Due 2026-11-24'),
          findsOneWidget,
        );
        expect(
          find.text(
            language == 'zh' ? '最近记录 10月28日' : 'Last recorded 2026-10-28',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            language == 'zh' ? '最近记录 10月27日' : 'Last recorded 2026-10-27',
          ),
          findsNothing,
          reason: 'at most two time labels: the deadline and its countdown',
        );
        final now = DateTime.now();
        final days = DateTime.utc(
          2026,
          11,
          24,
        ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
        expect(
          find.text(
            days > 0
                ? (language == 'zh' ? '距截止 $days 天' : 'Due in $days days')
                : days == 0
                ? (language == 'zh' ? '今天截止' : 'Due today')
                : (language == 'zh'
                      ? '原截止日期已过 ${-days} 天，以最新记录为准'
                      : '${-days} days past the original deadline; check the latest record'),
          ),
          findsOneWidget,
        );
        expect(
          tester
              .getTopLeft(find.byKey(const ValueKey('timeline-card-schedule')))
              .dy,
          lessThan(
            tester
                .getTopLeft(
                  find.byKey(const ValueKey('timeline-card-deadline')),
                )
                .dy,
          ),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('expired history settles without repeatedly scheduling expiry', (
    tester,
  ) async {
    final sources = _ExpiredSourceView();
    final host = ReadyHost(sources);
    final publication = LocalPublicationContext(MemoryLifePersistence());
    final profile = _PublishedProfile(
      MemoryLifePersistence(),
      publication,
      sources,
      {
        'entries': [_entry(steps: false)],
        'available_evidence_ids': <String>[],
        'historical': true,
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LocalProfileResults(
              host: host,
              publication: publication,
              repository: profile,
              kind: 'timeline',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 1),
    );
    expect(find.text('项目验收还差环境复核'), findsOneWidget);
    expect(find.text('原始来源已不可用 · 保留此前整理内容'), findsNothing);
    final settledReads = profile.reads;
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 1),
    );
    expect(
      profile.reads,
      settledReads,
      reason: 'Expired sources must not schedule repeated rebuilds.',
    );
    expect(tester.binding.hasScheduledFrame, false);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    publication.dispose();
  });
  for (final width in [320.0, 360.0]) {
    testWidgets(
      'brief cards and legacy history fit $width at 2x without duplicated prose',
      (tester) async {
        tester.view.physicalSize = Size(width, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final sources = SourceStore(MemoryLifePersistence());
        final host = ReadyHost(sources);
        final publication = LocalPublicationContext(MemoryLifePersistence());
        final saved = <String, dynamic>{
          'entries': [
            _entry(),
            {
              'key': 'same-day',
              'kind': 'timeline',
              'text': '同一天的补充记录',
              'evidence_ids': ['old'],
              'observed_at': '2026-10-19T08:00:00',
            },
            {
              'key': 'legacy',
              'kind': 'timeline',
              'text': '此前保留的项目讨论',
              'evidence_ids': ['old'],
              'observed_at': '2026-10-18T10:00:00',
            },
          ],
          'available_evidence_ids': <String>[],
          'partial': true,
          'coverage': {
            'eligible_records': 20,
            'validated_observation_records': 8,
            'final_original_records': 3,
            'unobserved_records': 12,
          },
        };
        final profile = _PublishedProfile(
          MemoryLifePersistence(),
          publication,
          sources,
          saved,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: novaTheme(),
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: SingleChildScrollView(
                  child: LocalProfileResults(
                    host: host,
                    publication: publication,
                    repository: profile,
                    kind: 'timeline',
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('项目验收还差环境复核'), findsOneWidget);
        expect(find.text('待确认'), findsOneWidget);
        expect(find.text('同事报告接口检查已完成。'), findsOneWidget);
        expect(find.text('环境结果决定能否安排验收。'), findsOneWidget);
        expect(find.text('确认测试环境'), findsOneWidget);
        expect(find.text('兼容旧客户端的完整正文'), findsNothing);
        expect(find.text('此前保留的项目讨论'), findsOneWidget);
        expect(find.textContaining('更新依据 ·'), findsNWidgets(2));
        final date = find.byKey(
          const ValueKey('brief-timeline-date-2026-10-19T00:00:00.000'),
        );
        expect(date, findsOneWidget);
        expect(tester.widget<Text>(date).data, '10月19日');
        expect(
          tester
              .widget<Text>(
                find.byKey(
                  const ValueKey('brief-timeline-date-2026-10-18T00:00:00.000'),
                ),
              )
              .data,
          '10月18日',
        );
        // No rail: the cards run edge to edge, each day under its heading.
        expect(find.byKey(const ValueKey('brief-timeline-line')), findsNothing);
        final first = find.byKey(const ValueKey('timeline-card-brief'));
        final sameDay = find.byKey(const ValueKey('timeline-card-same-day'));
        final older = find.byKey(const ValueKey('timeline-card-legacy'));
        expect(
          tester.getTopLeft(first).dx,
          lessThan(tester.getTopLeft(date).dx),
        );
        expect(
          tester.getTopLeft(date).dy,
          lessThan(tester.getTopLeft(first).dy),
        );
        expect(
          tester.getTopLeft(first).dy,
          lessThan(tester.getTopLeft(sameDay).dy),
        );
        expect(
          tester.getTopLeft(sameDay).dy,
          lessThan(tester.getTopLeft(older).dy),
        );
        expect(find.textContaining('消息日期 ·'), findsNothing);
        expect(
          find.byKey(const ValueKey('timeline-updated-info')),
          findsOneWidget,
        );
        expect(find.text('还有部分内容待整理，后续进展可能尚未包含。'), findsNothing);
        expect(find.textContaining('已整理 8 / 20'), findsNothing);
        await tester.ensureVisible(find.text('整理范围'));
        await tester.tap(find.text('整理范围'));
        await tester.pumpAndSettle();
        expect(find.text('还有部分内容待整理，后续进展可能尚未包含。'), findsOneWidget);
        expect(find.textContaining('已整理 8 / 20 条消息'), findsOneWidget);
        expect(find.textContaining('还有 12 条待整理'), findsOneWidget);
        expect(find.text('加入待办'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        host.dispose();
        publication.dispose();
      },
    );
  }

  testWidgets(
    'no next step produces no empty section and missing originals stay unavailable',
    (tester) async {
      final sources = SourceStore(MemoryLifePersistence());
      final host = ReadyHost(sources);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      final profile = _PublishedProfile(
        MemoryLifePersistence(),
        publication,
        sources,
        {
          'entries': [_entry(steps: false)],
          'available_evidence_ids': <String>[],
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: LocalProfileResults(
                host: host,
                publication: publication,
                repository: profile,
                kind: 'timeline',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('下一步'), findsNothing);
      expect(find.text('原始来源已不可用 · 保留此前整理内容'), findsNothing);
      await tester.ensureVisible(find.text('查看原文 ›'));
      await tester.tap(find.text('查看原文 ›'));
      await tester.pumpAndSettle();
      expect(find.text('原始来源已不可用，仍保留此前整理的内容。'), findsNothing);
      expect(find.byType(SelectableText), findsNothing);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('项目验收还差环境复核'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      host.dispose();
      publication.dispose();
    },
  );

  Map<String, dynamic> calendarEntry({
    required String key,
    required String fact,
    required String observed,
    String day = '2026-12-07',
  }) => {
    'key': key,
    'kind': 'timeline',
    'text': 'x',
    'evidence_ids': ['local:calendar:event:$key:$day'],
    'observed_at': observed,
    'time': {
      'anchor_date': day,
      'anchor_basis': 'scheduled',
      'scheduled_on': day,
    },
    'brief': {
      'kind': 'deadline',
      'category': '日程',
      'title': '年度评审',
      'facts': [
        {'text': fact},
      ],
      'why_now': '来自你的日历。',
    },
  };

  testWidgets('calendar cards are compact: one date line, no source-only box', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: TimelineBriefs(
              entries: [
                calendarEntry(
                  key: 'allday',
                  fact: '2026-12-07 全天',
                  observed: '2026-12-07T00:00:00',
                ),
                calendarEntry(
                  key: 'timed',
                  fact: '2026-12-08 09:30–10:30 · 三楼会议室',
                  observed: '2026-12-08T09:30:00',
                  day: '2026-12-08',
                ),
              ],
              sourceCaption: (_) => '来自日历与提醒',
              onOpenSources: (_) => opened++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('00:00'), findsNothing);
    expect(find.text('09:30'), findsNothing);
    expect(find.text('12月7日 · 全天'), findsOneWidget);
    expect(find.text('12月8日 · 09:30–10:30'), findsOneWidget);
    expect(find.textContaining('安排于'), findsNothing);
    expect(find.text('2026-12-07 全天'), findsNothing);
    expect(find.text('三楼会议室'), findsOneWidget);
    expect(find.text('来自你的日历。'), findsNothing);
    expect(find.text('时间窗口'), findsNothing);
    expect(find.textContaining('更新依据'), findsNothing);
    expect(find.text('来自日历与提醒'), findsNWidgets(2));
    expect(find.text('查看原文 ›'), findsNWidgets(2));
    expect(find.byType(TextButton), findsNothing);
    await tester.ensureVisible(find.text('查看原文 ›').first);
    await tester.tap(find.text('查看原文 ›').first);
    expect(opened, 1);
  });

  testWidgets(
    'message cards keep a real why_now, a short date and a text link',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: TimelineBriefs(
                entries: [_entry(steps: false)],
                sourceCaption: (_) => '来自对话',
                onOpenSources: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('环境结果决定能否安排验收。'), findsOneWidget);
      expect(find.text('来自对话'), findsOneWidget);
      // The card's short date, and its day's heading above.
      expect(find.text('10月19日'), findsNWidgets(2));
      expect(find.text('09:00'), findsOneWidget);
      expect(find.text('查看原文 ›'), findsOneWidget);
      expect(find.textContaining('更新依据'), findsNothing);
    },
  );
}
