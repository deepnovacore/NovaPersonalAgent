import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/connectors/feishu/host.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/local_profile_results.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/ui/timeline_page.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

/// Scrolls to [text] and settles the layout afterwards.
///
/// `scrollUntilVisible` calls `ensureVisible` without pumping one more frame,
/// which can leave a taller P3 list one frame behind the scroll offset.
Future<void> scrollToText(WidgetTester tester, String text) async {
  final scrollable = find.byType(Scrollable).first;
  for (var i = 0; i < 40 && find.text(text).evaluate().isEmpty; i++) {
    await tester.drag(scrollable, const Offset(0, -200));
    await tester.pump();
  }
  expect(find.text(text), findsOneWidget);
  await tester.ensureVisible(find.text(text));
  await tester.pump();
}

class _ReadyHost extends FeishuHost {
  _ReadyHost(SourceStore sources) : super(sources: sources) {
    sources.addListener(notifyListeners);
  }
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

/// Local data is open while Feishu authorization remains unavailable.
class _RestoredOnlyHost extends _ReadyHost {
  _RestoredOnlyHost(super.sources);
  @override
  bool get ready => false;
}

class _ControlledPersistence extends MemoryLifePersistence {
  Completer<String?>? pending;
  bool failRead = false;
  @override
  Future<String?> read() async {
    if (failRead) throw StateError('locked');
    return pending == null ? value : await pending!.future;
  }
}

class _Fixture {
  final now = DateTime(2026, 10, 18, 18);
  late final sources = SourceStore(MemoryLifePersistence(), now: () => now);
  late final host = _ReadyHost(sources);
  final publication = LocalPublicationContext(MemoryLifePersistence());
  final disk = _ControlledPersistence();
  late final profile = ProfileRepository(disk, publication, sources);
  final life = PersonalStore(send: (_) => false);

  Future<void> open({bool publish = true, String? anchorDate}) async {
    await publication.open();
    await sources.bind('self', 1);
    final times = [
      DateTime(2026, 10, 16, 10),
      DateTime(2026, 10, 17, 9),
      DateTime(2026, 10, 17, 15),
    ];
    await sources.select('c', times.first);
    // Deliberately insert in reverse order so evidence sorting is observable.
    await sources.ingestPage(
      sources.fence('c'),
      [
        for (final i in [2, 1, 0])
          {
            'message_id': 'm$i',
            'sender': {'id_type': 'open_id', 'id': 'self'},
            'create_time': '${times[i].millisecondsSinceEpoch}',
            'msg_type': 'text',
            'body': {
              'content': jsonEncode({'text': '原始依据 $i'}),
            },
          },
      ],
      nextPage: null,
      windowEnd: now,
    );
    await sources.grantProcessing('p', 'profile', true);
    final refs = {
      for (final m in sources.messages('c')) m['created_at']: m['evidence_id'],
    };
    if (publish) {
      await profile.publish(
        jsonEncode([
          for (final i in [0, 1, 2])
            {
              'key': 'event_$i',
              'kind': 'timeline',
              'policy_revision': 2,
              if (i == 2 && anchorDate != null)
                'time': {
                  'kind': 'event',
                  'anchor_basis': 'occurred',
                  'anchor_date': anchorDate,
                  'occurred_on': anchorDate,
                  'started_on': null,
                  'due_on': null,
                  'scheduled_on': null,
                  'last_reported_on': '2026-10-17',
                  'evidence_from': '2026-10-16',
                  'evidence_to': '2026-10-17',
                  'as_of': '2026-10-18',
                },
              'text': [
                '较早的项目讨论',
                '当天上午的计划',
                '最新的项目进展：确认已完成的部分，并保留下一步尚待讨论的安排。',
              ][i],
              'observed_at': times[i].toIso8601String(),
              'evidence_ids': i == 2
                  ? [
                      refs[times[2].millisecondsSinceEpoch],
                      refs[times[0].millisecondsSinceEpoch],
                    ]
                  : [refs[times[i].millisecondsSinceEpoch]],
            },
        ]),

        sourceRevision: sources.revision,
        consentRevision: sources.processingRevision,
        provider: 'p',
      );
    }
    life.receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {
        'todos': [
          {'id': 'life', 'title': '独立的待办安排', 'status': 'open'},
        ],
      },
    });
  }

  Widget app({double scale = 1, String language = 'zh'}) => MaterialApp(
    theme: novaTheme(),
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: TimelinePage(
          store: life,
          language: language,
          now: now,
          sourceTimeline: LocalProfileResults(
            host: host,
            publication: publication,
            repository: profile,
            kind: 'timeline',
            language: language,
          ),
        ),
      ),
    ),
  );

  void dispose() {
    host.dispose();
    publication.dispose();
    life.dispose();
  }
}

void main() {
  testWidgets('Timeline groups by event anchor instead of report date', (
    tester,
  ) async {
    final f = _Fixture();
    await f.open(anchorDate: '2026-10-15');
    await tester.pumpWidget(f.app());
    await tester.pumpAndSettle();
    final cards = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    String title(ListTile card) =>
        ((card.title as Column).children.last as Text).data!;
    expect(cards.take(3).map(title).toList(), [
      '当天上午的计划',
      '较早的项目讨论',
      '最新的项目进展：确认已完成的部分，并保留下一步尚待讨论的安排。',
    ]);
    expect(
      find.byKey(
        ValueKey(
          'brief-timeline-marker-${DateTime(2026, 10, 15).toIso8601String()}',
        ),
      ),
      findsOneWidget,
    );
    expect(find.text('更新依据 · 2026年10月17日 15:00'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    f.dispose();
  });

  testWidgets(
    'compact profile uses validated saved profile, not timeline text',
    (tester) async {
      final f = _Fixture();
      await f.open();
      await f.profile.publish(
        jsonEncode([
          {
            'key': 'about',
            'kind': 'profile',
            'text': '关注自然交互与个人工具',
            'evidence_ids': [f.sources.messages('c').first['evidence_id']],
          },
        ]),
        sourceRevision: f.sources.revision,
        consentRevision: f.sources.processingRevision,
        provider: 'p',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalProfileResults(
              host: f.host,
              publication: f.publication,
              repository: f.profile,
              kind: 'profile',
              compact: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('关注自然交互与个人工具'), findsOneWidget);
      expect(find.textContaining('Nova 整理'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      f.host.dispose();
    },
  );

  for (final width in [320.0, 360.0]) {
    testWidgets(
      'generated source timeline orders cards newest first and fits $width at large text',
      (tester) async {
        tester.view.physicalSize = Size(width, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final f = _Fixture();
        await f.open();
        await tester.pumpWidget(f.app(scale: 2));
        await tester.pumpAndSettle();
        expect(find.text('10月18日 · 星期日'), findsOneWidget);
        expect(find.text('今天没有安排，难得轻松'), findsOneWidget);
        final briefLabel = find.byKey(
          const ValueKey('timeline-morning-brief-label'),
        );
        expect(briefLabel, findsOneWidget);
        expect(find.text('近期简报'), findsOneWidget);
        expect(
          tester.getTopLeft(briefLabel).dy,
          lessThan(tester.getTopLeft(find.byType(LocalProfileResults)).dy),
        );
        expect(find.text('更新依据 · 2026年10月17日 15:00'), findsOneWidget);
        expect(find.text('更新依据 · 2026年10月16日 10:00'), findsOneWidget);
        final cards = tester
            .widgetList<ListTile>(find.byType(ListTile))
            .toList();
        String title(ListTile card) =>
            ((card.title as Column).children.last as Text).data!;
        expect(cards.take(3).map(title).toList(), [
          '最新的项目进展：确认已完成的部分，并保留下一步尚待讨论的安排。',
          '当天上午的计划',
          '较早的项目讨论',
        ]);
        expect(find.textContaining('消息日期 ·'), findsNothing);
        expect(find.text('查看 2 条原文 ›'), findsOneWidget);
        expect(find.textContaining('更新依据 ·'), findsNWidgets(3));
        await tester.ensureVisible(find.text('查看 2 条原文 ›'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('查看 2 条原文 ›'));
        await tester.pumpAndSettle();
        final evidence = tester
            .widgetList<SelectableText>(find.byType(SelectableText))
            .map((w) => w.data)
            .toList();
        expect(evidence, ['原始依据 0', '原始依据 2']);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        await scrollToText(tester, '独立的待办安排');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        f.dispose();
      },
    );
  }

  testWidgets(
    'local loading, failed read, retry, and no generated results are distinct',
    (tester) async {
      final f = _Fixture();
      await f.open(publish: false);
      f.disk.pending = Completer<String?>();
      await tester.pumpWidget(f.app());
      expect(find.text('10月18日 · 星期日'), findsOneWidget);
      expect(find.text('近期简报'), findsOneWidget);
      expect(find.text('今天没有安排，难得轻松'), findsOneWidget);
      expect(find.text('正在加载近况…'), findsOneWidget);
      expect(find.text('还没有近况'), findsNothing);
      f.disk.pending!.completeError(StateError('locked'));
      await tester.pumpAndSettle();
      expect(find.text('无法读取此前生成的资料'), findsOneWidget);
      f.disk.pending = null;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('还没有近况'), findsOneWidget);
      expect(find.text('无法读取此前生成的资料'), findsNothing);
      expect(find.text('独立的待办安排'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      f.dispose();
    },
  );
  for (final width in [320.0, 360.0]) {
    testWidgets(
      'English source states and retry stay usable at $width with 2x text',
      (tester) async {
        tester.view.physicalSize = Size(width, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final f = _Fixture();
        await f.open(publish: false);
        f.disk.pending = Completer<String?>();
        await tester.pumpWidget(f.app(scale: 2, language: 'en'));
        expect(find.text('Today'), findsOneWidget);
        expect(find.text('Oct 18 · Sunday'), findsOneWidget);
        expect(find.text('Recent briefing'), findsOneWidget);
        expect(find.text('A free day today'), findsOneWidget);
        expect(find.text('Loading updates…'), findsOneWidget);
        f.disk.pending!.completeError(StateError('unavailable'));
        await tester.pumpAndSettle();
        expect(find.text('Could not read your saved results'), findsOneWidget);
        expect(find.textContaining('解锁'), findsNothing);
        await tester.ensureVisible(find.text('Retry'));
        f.disk.pending = null;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('No updates yet'), findsOneWidget);
        expect(
          find.text(
            'Updates appear automatically after messages sync and access is allowed.',
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        f.dispose();
      },
    );
  }
  testWidgets(
    'English source timeline retains message-date semantics and source access',
    (tester) async {
      final f = _Fixture();
      await f.open();
      await tester.pumpWidget(f.app(language: 'en'));
      await tester.pumpAndSettle();
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Oct 18 · Sunday'), findsOneWidget);
      expect(find.text('Recent briefing'), findsOneWidget);
      expect(find.text('Based on messages · 2026-10-17 15:00'), findsOneWidget);
      expect(find.text('View 2 source messages ›'), findsOneWidget);
      await tester.tap(find.text('View 2 source messages ›'));
      await tester.pumpAndSettle();
      expect(find.text('Source messages'), findsOneWidget);
      expect(find.text('原始依据 0'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      f.dispose();
    },
  );
  testWidgets(
    'saved timeline renders while local data is restored but Feishu is not ready',
    (tester) async {
      final f = _Fixture();
      await f.open();
      final host = _RestoredOnlyHost(f.sources);
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Scaffold(
            body: TimelinePage(
              store: f.life,
              language: 'zh',
              now: f.now,
              sourceTimeline: LocalProfileResults(
                host: host,
                publication: f.publication,
                repository: f.profile,
                kind: 'timeline',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(host.ready, false);
      expect(find.text('最新的项目进展：确认已完成的部分，并保留下一步尚待讨论的安排。'), findsOneWidget);
      expect(find.text('还没有近况'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      host.dispose();
    },
  );

  testWidgets(
    'timeline empty state renders the real reason and connect action',
    (tester) async {
      final f = _Fixture();
      await f.open(publish: false);
      final host = _RestoredOnlyHost(f.sources);
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Scaffold(
            body: TimelinePage(
              store: f.life,
              language: 'zh',
              now: f.now,
              sourceTimeline: LocalProfileResults(
                host: host,
                publication: f.publication,
                repository: f.profile,
                kind: 'timeline',
                emptyHint: '打开连接器并连接数据源，之后会自动整理到这里。',
                onOpenConnectors: () => opened++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('还没有近况'), findsOneWidget);
      expect(find.text('打开连接器并连接数据源，之后会自动整理到这里。'), findsOneWidget);
      await tester.tap(find.text('前往连接器'));
      expect(opened, 1);
      await tester.pumpWidget(const SizedBox());
      host.dispose();
    },
  );
}
