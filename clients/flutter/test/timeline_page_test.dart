// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/connectors/feishu/host.dart';
import 'package:nova_mobile/context/evidence_source.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/context/profile_generation_coordinator.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/profile_stage_events.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/appear_once.dart';
import 'package:nova_mobile/ui/local_profile_results.dart';
import 'package:nova_mobile/ui/nova_progress_line.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/ui/timeline_briefs.dart';
import 'package:nova_mobile/ui/timeline_page.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

PersonalStore _store(List<Map<String, dynamic>> todos) =>
    PersonalStore(send: (_) => false)..receive({
      'type': 'personal.state',
      'revision': 1,
      'life': {'todos': todos},
    });

Map<String, dynamic> _card(
  String key,
  String title, {
  List<String> evidence = const [],
  String day = '2026-10-17',
  String time = '10:00:00',
}) => {
  'key': key,
  'kind': 'timeline',
  'text': title,
  'observed_at': '${day}T$time',
  'evidence_ids': evidence,
  'brief': {'kind': 'progress', 'title': title},
};

class _Source implements EvidenceSource {
  _Source(this.id, this.zh, this.en);
  @override
  final String id;
  final String zh, en;
  @override
  String name(String language) => language == 'zh' ? zh : en;
  @override
  bool get ready => true;
  @override
  Duration? get retention => null;
  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      const [];
  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) => const [];
}

class _ReadyHost extends FeishuHost {
  _ReadyHost(SourceStore sources) : super(sources: sources);
  @override
  bool get ready => true;
  @override
  bool get restored => true;
}

void main() {
  group('todos among the cards', () {
    testWidgets('a cited todo folds into its card and keeps its action', (
      tester,
    ) async {
      final store = _store([
        {
          'id': 't1',
          'title': '确认电源到货时间',
          'due': '2026-10-20',
          'status': 'open',
        },
        {'id': 't2', 'title': '预约体检', 'due': '2026-10-18', 'status': 'open'},
        {'id': 't3', 'title': '已取消', 'status': 'cancelled'},
      ]);
      addTearDown(store.dispose);
      final started = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Scaffold(
            body: TimelinePage(
              store: store,
              language: 'zh',
              now: DateTime(2026, 10, 17, 9),
              onStartTask: (row) => started.add(row['id'] as String),
              sourceTimeline: TimelineBriefs(
                entries: [
                  _card(
                    'power',
                    '在配扩展箱的电源',
                    evidence: ['local:items:todo:t1', 'local:conversation:a'],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      // The brief list hosts the todos: no separate plans section.
      expect(find.text('我的安排'), findsNothing);
      expect(find.byKey(const ValueKey('todo-card-t1')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('timeline-card-power')),
          matching: find.byKey(const ValueKey('todo-folded-t1')),
        ),
        findsOneWidget,
      );
      // The uncited todo is a card of its own, in the same day groups.
      final own = find.byKey(const ValueKey('todo-card-t2'));
      expect(own, findsOneWidget);
      expect(
        find.descendant(of: own, matching: find.text('来自事项')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: own, matching: find.text('明天')),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey('brief-timeline-date-2026-10-18T00:00:00.000'),
        ),
        findsOneWidget,
      );
      expect(find.text('已取消'), findsNothing);
      await tester.tap(
        find.descendant(of: own, matching: find.byTooltip('处理')),
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('todo-folded-t1')),
          matching: find.byTooltip('处理'),
        ),
      );
      expect(started, ['t2', 't1']);
      // Life state changes show at once, without the pipeline.
      store.receive({
        'type': 'personal.state',
        'revision': 2,
        'life': {
          'todos': [
            {
              'id': 't2',
              'title': '预约体检',
              'due': '2026-10-18',
              'status': 'done',
            },
          ],
        },
      });
      await tester.pump();
      expect(find.byKey(const ValueKey('todo-folded-t1')), findsNothing);
      expect(
        find.descendant(of: own, matching: find.text('已完成')),
        findsOneWidget,
      );
      expect(find.byTooltip('处理'), findsNothing);
    });

    testWidgets('without a brief list the plans keep their own section', (
      tester,
    ) async {
      final store = _store([
        {
          'id': 'a',
          'title': 'Overdue plan',
          'due': '2026-10-01',
          'status': 'open',
        },
        {'id': 'b', 'title': 'Someday', 'status': 'waiting'},
      ]);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Scaffold(
            body: TimelinePage(
              store: store,
              language: 'en',
              now: DateTime(2026, 10, 17, 9),
              onStartTask: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('My plans'), findsOneWidget);
      expect(find.text('Expired · Thu, Oct 1'), findsOneWidget);
      expect(find.text('Waiting'), findsOneWidget);
      expect(find.text('From your items'), findsNWidgets(2));
      expect(find.byTooltip('Work on this'), findsNWidgets(2));
    });
  });

  testWidgets('a source that names an owner puts its ⓘ beside the date', (
    tester,
  ) async {
    var taps = 0;
    final store = _store(const []);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          body: TimelinePage(
            store: store,
            language: 'zh',
            now: DateTime(2026, 12, 11, 21),
            sourceTimeline: _OwnedSource(onTap: () => taps++),
          ),
        ),
      ),
    );
    final info = find.byKey(const ValueKey('owner-info'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('timeline-today-header')),
        matching: info,
      ),
      findsOneWidget,
    );
    expect(
      tester.getCenter(info).dy,
      closeTo(
        tester.getCenter(find.byKey(const ValueKey('timeline-today-date'))).dy,
        8,
      ),
    );
    expect(tester.getSize(info), const Size(44, 44));
    // The whole 44×44 target takes taps, its top and bottom edges too.
    final rect = tester.getRect(info);
    await tester.tapAt(rect.topCenter + const Offset(0, 1));
    await tester.tapAt(rect.bottomCenter - const Offset(0, 1));
    expect(taps, 2);
  });

  testWidgets('the date line with its ⓘ fits a narrow phone at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = _store(const []);
    addTearDown(store.dispose);
    for (final language in ['zh', 'en']) {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(2),
          ),
          child: MaterialApp(
            theme: novaTheme(),
            home: Scaffold(
              body: TimelinePage(
                store: store,
                language: language,
                now: DateTime(2026, 12, 11, 21),
                sourceTimeline: const _OwnedSource(),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final info = tester.getRect(find.byKey(const ValueKey('owner-info')));
      expect(info.right, lessThanOrEqualTo(320));
      expect(info.size, const Size(44, 44));
    }
  });

  group('todos and pages', () {
    Map<String, dynamic> todo(
      String id, {
      String? due,
      String status = 'open',
    }) => {'id': id, 'title': 'todo $id', 'due': ?due, 'status': status};

    /// The page with [entries] changeable by the returned setter.
    Future<void Function(List<Map<String, dynamic>>)> pumpPage(
      WidgetTester tester,
      List<Map<String, dynamic>> todos,
      List<Map<String, dynamic>> entries, {
      DateTime? now,
    }) async {
      final store = _store(todos);
      addTearDown(store.dispose);
      var current = entries;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return TimelinePage(
                  store: store,
                  language: 'zh',
                  now: now ?? DateTime(2026, 10, 17, 9),
                  onStartTask: (_) {},
                  sourceTimeline: TimelineBriefs(entries: current),
                );
              },
            ),
          ),
        ),
      );
      return (next) {
        update(() => current = next);
      };
    }

    Finder folded(String card, String id) => find.descendant(
      of: find.byKey(ValueKey('timeline-card-$card')),
      matching: find.byKey(ValueKey('todo-folded-$id')),
    );

    testWidgets('a todo cited only behind the page shows as its own card', (
      tester,
    ) async {
      await pumpPage(
        tester,
        [todo('t1', due: '2026-10-25')],
        [
          for (var i = 0; i < 9; i++)
            _card(
              'c$i',
              '第 $i 件',
              day: '2026-10-0${i + 1}',
              evidence: [if (i == 0) 'local:items:todo:t1'],
            ),
        ],
      );
      // c0 is the oldest, the ninth card: behind 「继续查看进展」.
      expect(find.byKey(const ValueKey('timeline-card-c0')), findsNothing);
      expect(find.byKey(const ValueKey('todo-card-t1')), findsOneWidget);
      final more = find.text('继续查看进展（还有 1 条）');
      tester
          .widget<TextButton>(
            find.ancestor(of: more, matching: find.byType(TextButton)),
          )
          .onPressed!();
      await tester.pump();
      // Its host on screen takes it in; it never shows twice.
      expect(folded('c0', 't1'), findsOneWidget);
      expect(find.byKey(const ValueKey('todo-card-t1')), findsNothing);
    });

    testWidgets(
      'of two cards citing one todo the visible one hosts it; a review removing it frees the todo',
      (tester) async {
        final hidden = _card(
          'hidden',
          '早先的一件',
          day: '2026-10-01',
          evidence: ['local:items:todo:t1'],
        );
        final shown = _card(
          'shown',
          '最近的一件',
          day: '2026-10-09',
          evidence: ['local:items:todo:t1'],
        );
        final fillers = [
          for (var i = 2; i <= 8; i++)
            _card('f$i', '填充 $i', day: '2026-10-0$i'),
        ];
        final review = await pumpPage(
          tester,
          [todo('t1', due: '2026-10-25')],
          // Input order puts the hidden card first.
          [hidden, shown, ...fillers],
        );
        expect(
          find.byKey(const ValueKey('timeline-card-hidden')),
          findsNothing,
        );
        expect(folded('shown', 't1'), findsOneWidget);
        expect(find.byKey(const ValueKey('todo-card-t1')), findsNothing);
        // The review drops the visible host; the other stays behind the page.
        review([
          hidden,
          ...fillers,
          _card('f9', '另一件', day: '2026-10-08', time: '11:00:00'),
        ]);
        await tester.pump();
        expect(find.byKey(const ValueKey('timeline-card-shown')), findsNothing);
        expect(find.byKey(const ValueKey('todo-folded-t1')), findsNothing);
        expect(find.byKey(const ValueKey('todo-card-t1')), findsOneWidget);
      },
    );

    testWidgets(
      'open todos show, today first; overdue ones nothing brought back stay '
      'on their own day, completed last',
      (tester) async {
        await pumpPage(
          tester,
          [
            todo('soon', due: '2026-10-19'),
            for (var i = 1; i <= 8; i++)
              todo('old$i', due: '2026-10-0$i', status: 'done'),
            todo('doneToday', due: '2026-10-17', status: 'done'),
            todo('now', due: '2026-10-17'),
            todo('late', due: '2026-10-10'),
            todo('some'),
          ],
          [
            for (var i = 0; i < 8; i++)
              _card('future$i', '将来 $i', day: '2026-10-2$i'),
          ],
        );
        double top(String key) =>
            tester.getTopLeft(find.byKey(ValueKey(key))).dy;
        for (final id in ['now', 'soon', 'some']) {
          expect(find.byKey(ValueKey('todo-card-$id')), findsOneWidget);
        }
        // The overdue one is history now (feedback 12-12 ③): not under
        // today, and behind the page like the other past days.
        expect(find.textContaining('已逾期'), findsNothing);
        expect(find.byKey(const ValueKey('todo-card-late')), findsNothing);
        expect(top('todo-card-now'), lessThan(top('todo-card-doneToday')));
        expect(top('todo-card-doneToday'), lessThan(top('todo-card-soon')));
        expect(top('todo-card-soon'), lessThan(top('timeline-card-future0')));
        expect(top('timeline-card-future6'), lessThan(top('todo-card-some')));
        // Eight future cards do not push open work off the first view; the
        // past waits behind the page.
        expect(
          find.byKey(const ValueKey('timeline-card-future7')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('todo-card-old8')), findsNothing);
        Future<void> reach(Finder target) async {
          final list = find.byType(Scrollable).first;
          for (var i = 0; i < 40 && target.evaluate().isEmpty; i++) {
            await tester.drag(list, const Offset(0, -200));
            await tester.pump();
          }
          expect(target, findsOneWidget);
          await tester.ensureVisible(target);
          await tester.pump();
        }

        await reach(find.text('继续查看进展（还有 10 条）'));
        await tester.tap(find.text('继续查看进展（还有 10 条）'));
        await tester.pump();
        // On its own day, plain: expired, not urgent.
        await reach(find.byKey(const ValueKey('todo-card-late')));
        expect(find.text('已过期 · 10月10日 周六'), findsOneWidget);
        expect(
          find.byKey(
            const ValueKey('brief-timeline-date-2026-10-10T00:00:00.000'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('an overdue todo a newer card cites is today\'s work again', (
      tester,
    ) async {
      final next = await pumpPage(
        tester,
        [todo('late', due: '2026-10-10'), todo('now', due: '2026-10-17')],
        [
          // Dated before the due day: says nothing new about it.
          _card(
            'before',
            '旧消息',
            day: '2026-10-09',
            evidence: ['${timelineTodoEvidencePrefix}late'],
          ),
        ],
      );
      // An older card does not take it: it stays history on its own day.
      expect(find.byKey(const ValueKey('todo-folded-late')), findsNothing);
      expect(find.textContaining('已逾期'), findsNothing);
      expect(find.byKey(const ValueKey('todo-card-now')), findsOneWidget);
      // Someone brings it up again today: it goes with that card, today.
      next([
        _card(
          'nudge',
          '有人又催了',
          evidence: ['${timelineTodoEvidencePrefix}late'],
        ),
      ]);
      await tester.pump();
      expect(folded('nudge', 'late'), findsOneWidget);
      expect(find.byKey(const ValueKey('todo-card-late')), findsNothing);
      expect(
        timelineRevivedTodos(
          [
            _card(
              'nudge',
              '有人又催了',
              evidence: ['${timelineTodoEvidencePrefix}late'],
            ),
          ],
          [todo('late', due: '2026-10-10')],
        ),
        {'late'},
      );
      expect(
        timelineRevivedTodos(
          [
            _card(
              'before',
              '旧消息',
              day: '2026-10-09',
              evidence: ['${timelineTodoEvidencePrefix}late'],
            ),
          ],
          [todo('late', due: '2026-10-10')],
        ),
        isEmpty,
      );
    });

    testWidgets('an overdue todo a card behind the page cites stays put '
        'until that card shows', (tester) async {
      await pumpPage(
        tester,
        [todo('late', due: '2026-09-30')],
        [
          for (var i = 0; i < 9; i++)
            _card(
              'c$i',
              '第 $i 件',
              day: '2026-10-0${i + 1}',
              evidence: [if (i == 0) '${timelineTodoEvidencePrefix}late'],
            ),
        ],
      );
      // c0, the ninth card, is behind the page: the todo is not pulled
      // under today.
      expect(find.byKey(const ValueKey('timeline-card-c0')), findsNothing);
      expect(find.byKey(const ValueKey('todo-card-late')), findsNothing);
      expect(find.textContaining('已逾期'), findsNothing);
      final more = find.textContaining('继续查看进展');
      tester
          .widget<TextButton>(
            find.ancestor(of: more, matching: find.byType(TextButton)),
          )
          .onPressed!();
      await tester.pump();
      // Its card on screen brings it back, inside that card.
      expect(folded('c0', 'late'), findsOneWidget);
      expect(find.byKey(const ValueKey('todo-card-late')), findsNothing);
    });

    test('days are calendar days, not durations', () {
      // Forty minutes apart, across midnight: tomorrow.
      expect(
        timelineDaysBetween(
          DateTime(2026, 3, 8, 23, 30),
          DateTime(2026, 3, 9, 0, 10),
        ),
        1,
      );
      // Twenty-three hours apart, the same day.
      expect(
        timelineDaysBetween(DateTime(2026, 3, 8), DateTime(2026, 3, 8, 23)),
        0,
      );
      // Across a daylight-saving change in zones that have one.
      expect(
        timelineDaysBetween(DateTime(2026, 3, 8), DateTime(2026, 3, 9)),
        1,
      );
      expect(
        timelineDaysBetween(DateTime(2026, 11, 1), DateTime(2026, 11, 2)),
        1,
      );
    });

    testWidgets('tomorrow on a daylight-saving day is still tomorrow', (
      tester,
    ) async {
      await pumpPage(
        tester,
        [todo('t', due: '2026-03-09')],
        const [],
        now: DateTime(2026, 3, 8, 9),
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('todo-card-t')),
          matching: find.text('明天'),
        ),
        findsOneWidget,
      );
    });
  });

  group('source captions', () {
    test('cards name their sources by the sources\' own names', () {
      final hub = EvidenceHub(
        SourceStore(MemoryLifePersistence()),
        ownSources: [
          _Source('calendar', '日历', 'Calendar'),
          _Source('conversation', '对话', 'Conversations'),
        ],
      );
      String? caption(List<String> ids, [String language = 'zh']) =>
          timelineSourceCaption(hub, {'evidence_ids': ids}, language);
      expect(caption(['local:calendar:e1']), '来自日历');
      expect(
        caption([
          'local:conversation:a:1',
          'local:conversation:b:2',
          'local:conversation:c:3',
        ]),
        '来自对话 · 3 条',
      );
      expect(
        caption(['local:conversation:a:1', 'local:calendar:e1']),
        '来自对话、日历',
      );
      expect(caption(['om_123']), '来自飞书');
      expect(caption(['local:album:2026-11-20']), '来自本机');
      expect(
        caption(['local:calendar:e1', 'local:calendar:e2'], 'en'),
        'From Calendar · 2',
      );
      expect(caption([]), isNull);
    });

    testWidgets('a card shows its caption as a quiet line', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TimelineBriefs(
                entries: [
                  _card('c', '评审界面', evidence: ['local:calendar:e']),
                ],
                sourceCaption: (entry) => '来自日历',
              ),
            ),
          ),
        ),
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('timeline-card-c')),
          matching: find.text('来自日历'),
        ),
        findsOneWidget,
      );
    });
  });

  group('cards while a run is under way', () {
    testWidgets('a new card fades in once; an updated one does not', (
      tester,
    ) async {
      var entries = [_card('a', '第一件事')];
      var live = true;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return SingleChildScrollView(
                  child: NovaAppearScopeHarness(entries: entries, live: live),
                );
              },
            ),
          ),
        ),
      );
      double opacity(String key) => tester
          .widget<FadeTransition>(find.byKey(ValueKey('appear:card:$key')))
          .opacity
          .value;
      // What was there when the page opened just shows.
      expect(opacity('a'), 1);
      update(() => entries = [...entries, _card('b', '第二件事')]);
      await tester.pump();
      expect(opacity('b'), lessThan(1));
      expect(opacity('a'), 1);
      await tester.pump(const Duration(milliseconds: 400));
      expect(opacity('b'), 1);
      // The review rewrites b in place: no second fade.
      update(() => entries = [entries.first, _card('b', '第二件事（核对后）')]);
      await tester.pump();
      expect(find.text('第二件事（核对后）'), findsOneWidget);
      expect(opacity('b'), 1);
      // Outside a run new cards simply appear.
      update(() {
        live = false;
        entries = [...entries, _card('c', '第三件事')];
      });
      await tester.pump();
      expect(opacity('c'), 1);
    });

    testWidgets(
      'fade state follows the card when cards are added ahead or reordered',
      (tester) async {
        var entries = [_card('a', '最早', day: '2026-10-10')];
        late StateSetter update;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  return SingleChildScrollView(
                    child: NovaAppearScopeHarness(entries: entries, live: true),
                  );
                },
              ),
            ),
          ),
        );
        double opacity(String key) => tester
            .widget<FadeTransition>(find.byKey(ValueKey('appear:card:$key')))
            .opacity
            .value;
        // A newer card lands ahead of the old one: it fades, the old one
        // keeps its state.
        update(
          () => entries = [...entries, _card('b', '较新', day: '2026-10-12')],
        );
        await tester.pump();
        expect(opacity('b'), lessThan(1));
        expect(opacity('a'), 1);
        await tester.pump(const Duration(milliseconds: 100));
        final midway = opacity('b');
        expect(midway, greaterThan(0));
        expect(midway, lessThan(1));
        // Mid-fade, another card lands ahead of both, on b's own day.
        update(
          () => entries = [
            ...entries,
            _card('c', '同一天更晚', day: '2026-10-12', time: '18:00:00'),
          ],
        );
        await tester.pump();
        expect(opacity('c'), lessThan(1));
        expect(opacity('b'), greaterThanOrEqualTo(midway));
        expect(opacity('b'), lessThan(1));
        expect(opacity('a'), 1);
        // Mid-fade the review swaps b and c: each keeps its own fade.
        final cBefore = opacity('c');
        update(
          () => entries = [
            entries[0],
            _card('b', '较新', day: '2026-10-12', time: '20:00:00'),
            _card('c', '同一天更晚', day: '2026-10-12', time: '08:00:00'),
          ],
        );
        await tester.pump();
        expect(opacity('c'), greaterThanOrEqualTo(cBefore));
        expect(opacity('c'), lessThan(1));
        expect(opacity('a'), 1);
        await tester.pump(const Duration(milliseconds: 400));
        expect(opacity('b'), 1);
        expect(opacity('c'), 1);
        // Nothing fades a second time on a later rebuild.
        update(() => entries = [...entries]);
        await tester.pump();
        expect((opacity('a'), opacity('b'), opacity('c')), (1, 1, 1));
        // A card that left and comes back during a run is new again.
        update(() => entries = [entries[0], entries[1]]);
        await tester.pump();
        update(
          () => entries = [
            ...entries,
            _card('c', '同一天更晚', day: '2026-10-12', time: '08:00:00'),
          ],
        );
        await tester.pump();
        expect(opacity('c'), lessThan(1));
      },
    );

    testWidgets('a todo and a card with the same id do not share a fade', (
      tester,
    ) async {
      final store = _store([
        {'id': 'x', 'title': '我的待办', 'status': 'open'},
      ]);
      addTearDown(store.dispose);
      var entries = <Map<String, dynamic>>[];
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return TimelinePage(
                  store: store,
                  language: 'zh',
                  now: DateTime(2026, 10, 17, 9),
                  sourceTimeline: _HostedHarness(entries: entries),
                );
              },
            ),
          ),
        ),
      );
      update(() => entries = [_card('todo:x', '名字相同的卡片')]);
      await tester.pump();
      double opacity(String id) => tester
          .widget<FadeTransition>(find.byKey(ValueKey('appear:$id')))
          .opacity
          .value;
      expect(opacity('card:todo:x'), lessThan(1));
      expect(opacity('todo:x'), 1);
    });

    testWidgets('the first card in an empty Space fades in', (tester) async {
      final now = DateTime(2026, 10, 18, 18);
      final sources = SourceStore(MemoryLifePersistence(), now: () => now);
      final host = _ReadyHost(sources);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      final profile = ProfileRepository(
        MemoryLifePersistence(),
        publication,
        sources,
      );
      await publication.open();
      await sources.bind('self', 1);
      final at = DateTime(2026, 10, 17, 15);
      await sources.select('c', at);
      await sources.ingestPage(
        sources.fence('c'),
        [
          {
            'message_id': 'm1',
            'sender': {'id_type': 'open_id', 'id': 'self'},
            'create_time': '${at.millisecondsSinceEpoch}',
            'msg_type': 'text',
            'body': {
              'content': jsonEncode({'text': '原始依据'}),
            },
          },
        ],
        nextPage: null,
        windowEnd: now,
      );
      await sources.grantProcessing('p', 'profile', true);
      final generation = ProfileGenerationCoordinator(
        persistence: MemoryLifePersistence(),
        autoSchedule: false,
        inspect: () async => null,
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {},
        cancel: () {},
        failureCode: (e) => '$e',
      );
      final life = _store(const []);
      addTearDown(() {
        generation.dispose();
        host.dispose();
        publication.dispose();
        life.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Scaffold(
            body: TimelinePage(
              store: life,
              language: 'zh',
              now: now,
              sourceTimeline: LocalProfileResults(
                host: host,
                publication: publication,
                repository: profile,
                kind: 'timeline',
                generation: generation,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Loaded, and nothing saved yet.
      expect(profile.value, isNull);
      generation.phase = ProfileGenerationPhase.working;
      generation.notifyListeners();
      await tester.pump();
      await tester.runAsync(
        () => profile.publish(
          jsonEncode([
            {
              'key': 'event',
              'kind': 'timeline',
              'policy_revision': 2,
              'text': '第一件整理好的事',
              'observed_at': at.toIso8601String(),
              'evidence_ids': [sources.messages('c').single['evidence_id']],
            },
          ]),
          sourceRevision: sources.revision,
          consentRevision: sources.processingRevision,
          provider: 'p',
        ),
      );
      generation.notifyListeners();
      await tester.pump();
      expect(find.text('第一件整理好的事'), findsOneWidget);
      expect(
        tester
            .widget<FadeTransition>(
              find.byKey(const ValueKey('appear:card:event')),
            )
            .opacity
            .value,
        lessThan(1),
      );
    });

    testWidgets('reduced motion shows new cards at once', (tester) async {
      var entries = [_card('a', '第一件事')];
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  return SingleChildScrollView(
                    child: NovaAppearScopeHarness(entries: entries, live: true),
                  );
                },
              ),
            ),
          ),
        ),
      );
      update(() => entries = [...entries, _card('b', '第二件事')]);
      await tester.pump();
      expect(
        tester
            .widget<FadeTransition>(find.byKey(const ValueKey('appear:card:b')))
            .opacity
            .value,
        1,
      );
    });

    testWidgets(
      'the line sits under the header and one skeleton card waits only during a run',
      (tester) async {
        final now = DateTime(2026, 10, 18, 18);
        final sources = SourceStore(MemoryLifePersistence(), now: () => now);
        final host = _ReadyHost(sources);
        final publication = LocalPublicationContext(MemoryLifePersistence());
        final profile = ProfileRepository(
          MemoryLifePersistence(),
          publication,
          sources,
        );
        await publication.open();
        await sources.bind('self', 1);
        final at = DateTime(2026, 10, 17, 15);
        await sources.select('c', at);
        await sources.ingestPage(
          sources.fence('c'),
          [
            {
              'message_id': 'm1',
              'sender': {'id_type': 'open_id', 'id': 'self'},
              'create_time': '${at.millisecondsSinceEpoch}',
              'msg_type': 'text',
              'body': {
                'content': jsonEncode({'text': '原始依据'}),
              },
            },
          ],
          nextPage: null,
          windowEnd: now,
        );
        await sources.grantProcessing('p', 'profile', true);
        await profile.publish(
          jsonEncode([
            {
              'key': 'event',
              'kind': 'timeline',
              'policy_revision': 2,
              'text': '已经整理好的一件事',
              'observed_at': at.toIso8601String(),
              'evidence_ids': [sources.messages('c').single['evidence_id']],
            },
          ]),
          sourceRevision: sources.revision,
          consentRevision: sources.processingRevision,
          provider: 'p',
        );
        final generation = ProfileGenerationCoordinator(
          persistence: MemoryLifePersistence(),
          autoSchedule: false,
          inspect: () async => null,
          generate:
              ({
                required savedObservationsOnly,
                required maxNewBatches,
              }) async {},
          cancel: () {},
          failureCode: (e) => '$e',
        );
        final events = StreamController<ProfileStageEvent>.broadcast();
        final progress = ProfileProgress(events.stream, generation);
        final life = _store(const []);
        addTearDown(() async {
          progress.dispose();
          generation.dispose();
          await events.close();
          host.dispose();
          publication.dispose();
          life.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: novaTheme(),
            home: Scaffold(
              body: TimelinePage(
                store: life,
                language: 'zh',
                now: now,
                sourceTimeline: LocalProfileResults(
                  host: host,
                  publication: publication,
                  repository: profile,
                  kind: 'timeline',
                  generation: generation,
                  progress: progress,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final skeleton = find.byKey(const ValueKey('timeline-skeleton'));
        final line = find.byKey(const ValueKey('nova-progress-line'));
        expect(find.text('已经整理好的一件事'), findsOneWidget);
        expect(skeleton, findsNothing);
        expect(line, findsNothing);

        generation.phase = ProfileGenerationPhase.working;
        generation.notifyListeners();
        await tester.pump();
        expect(skeleton, findsOneWidget);
        expect(line, findsOneWidget);
        // Existing content stays readable during the run.
        expect(find.text('已经整理好的一件事'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(
          tester.getTopLeft(line).dy,
          greaterThan(
            tester
                    .getBottomLeft(
                      find.byKey(const ValueKey('timeline-today-header')),
                    )
                    .dy -
                1,
          ),
        );
        expect(
          tester.getTopLeft(line).dy,
          lessThan(tester.getTopLeft(find.text('近期')).dy),
        );
        expect(
          tester.getTopLeft(skeleton).dy,
          greaterThan(tester.getTopLeft(find.text('已经整理好的一件事')).dy),
        );
        events.add(const ProfileStageEvent('timeline_selecting'));
        await tester.pump();
        await tester.pump();
        expect(find.text('在挑值得放进时间线的事…'), findsOneWidget);

        // Between rounds nothing is being written: no card is promised and
        // the line only says the work resumes later.
        generation.phase = ProfileGenerationPhase.continuing;
        generation.notifyListeners();
        await tester.pump();
        expect(skeleton, findsNothing);
        expect(find.text('稍后接着整理'), findsOneWidget);
        expect(find.text('已经整理好的一件事'), findsOneWidget);

        generation.phase = ProfileGenerationPhase.ready;
        generation.notifyListeners();
        await tester.pump();
        expect(skeleton, findsNothing);
        expect(line, findsNothing);
        expect(find.text('已经整理好的一件事'), findsOneWidget);
      },
    );
  });
}

/// The brief list inside an appear scope, as the local results build it.
class NovaAppearScopeHarness extends StatelessWidget {
  const NovaAppearScopeHarness({
    super.key,
    required this.entries,
    required this.live,
  });
  final List<Map<String, dynamic>> entries;
  final bool live;
  @override
  Widget build(BuildContext context) => NovaAppearScope(
    ids: [for (final entry in entries) timelineCardAppearId(entry)],
    live: live,
    child: TimelineBriefs(entries: entries),
  );
}

/// A brief list that hosts todos inside an appear scope, as the local
/// results do.
class _HostedHarness extends StatelessWidget implements TimelineTodoHost {
  const _HostedHarness({required this.entries});
  final List<Map<String, dynamic>> entries;
  @override
  bool get hostsTodos => true;
  @override
  Widget build(BuildContext context) => NovaAppearScope(
    ids: [for (final entry in entries) timelineCardAppearId(entry)],
    live: true,
    child: TimelineBriefs(entries: entries),
  );
}

class _OwnedSource extends StatelessWidget implements TimelineOwnerInfoSource {
  const _OwnedSource({this.onTap});
  final VoidCallback? onTap;

  @override
  Widget? timelineOwnerInfo() => GestureDetector(
    key: const ValueKey('owner-info'),
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: const SizedBox(width: 44, height: 44),
  );

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
