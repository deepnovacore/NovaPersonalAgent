import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/ui/timeline_briefs.dart';
import 'package:nova_mobile/ui/timeline_page.dart';

PersonalStore timelineStore(List<Map<String, dynamic>> rows) {
  final store = PersonalStore(send: (_) => false);
  store.receive({
    'type': 'personal.state',
    'revision': 1,
    'life': {'todos': rows},
  });
  return store;
}

/// Stand-in generated brief list so the Days header can be tested without
/// building the whole profile pipeline.
class _FakeBriefSummary extends StatelessWidget
    implements TimelineBriefSummary {
  const _FakeBriefSummary(this.count);
  final int count;
  @override
  int todayBriefCount(DateTime now) => count;
  @override
  Widget build(BuildContext context) => const Text('FAKE BRIEF BODY');
}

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

void main() {
  for (final width in [320.0, 390.0]) {
    testWidgets('date axis groups shared dates and fits $width px', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = timelineStore([
        {'id': 'one', 'title': '整理项目复盘', 'due': '2020-01-01', 'status': 'open'},
        {'id': 'two', 'title': '补充会议记录', 'due': '2020-01-01', 'status': 'open'},
        {
          'id': 'three',
          'title': '确认下一步安排',
          'due': '2020-01-02',
          'status': 'open',
        },
      ]);
      addTearDown(store.dispose);
      final previewPath = width == 390
          ? Platform.environment['NOVA_TIMELINE_PREVIEW']
          : null;
      var theme = novaTheme();
      if (previewPath != null && previewPath.isNotEmpty) {
        await tester.runAsync(() async {
          final fontPath =
              Platform.environment['NOVA_TIMELINE_PREVIEW_FONT'] ??
              '/System/Library/Fonts/Supplemental/Arial Unicode.ttf';
          await (FontLoader('TimelinePreview')..addFont(
                File(fontPath).readAsBytes().then(ByteData.sublistView),
              ))
              .load();
          final config = File('.dart_tool/package_config.json');
          final packages =
              jsonDecode(await config.readAsString())['packages'] as List;
          final icons = packages.singleWhere(
            (p) => p['name'] == 'cupertino_icons',
          );
          await (FontLoader('packages/cupertino_icons/CupertinoIcons')..addFont(
                File.fromUri(
                  config.absolute.uri.resolve(
                    "${icons['rootUri']}/assets/CupertinoIcons.ttf",
                  ),
                ).readAsBytes().then(ByteData.sublistView),
              ))
              .load();
        });
        theme = theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'TimelinePreview'),
        );
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: RepaintBoundary(
            key: const ValueKey('timeline-preview'),
            child: Scaffold(
              backgroundColor: Nova.page,
              body: MediaQuery(
                data: MediaQueryData(
                  size: Size(width, 700),
                  textScaler: const TextScaler.linear(1.4),
                ),
                child: TimelinePage(
                  store: store,
                  language: 'zh',
                  now: DateTime(2026, 10, 19, 9),
                ),
              ),
            ),
          ),
        ),
      );
      final header = find.byKey(const ValueKey('timeline-today-header'));
      expect(header, findsOneWidget);
      // The page header; nothing is due today, so no day heading for it.
      expect(find.text('今天'), findsOneWidget);
      expect(find.text('10月19日 · 星期一'), findsOneWidget);
      expect(find.byKey(const ValueKey('timeline-today-date')), findsOneWidget);
      expect(find.text('今天没有安排，难得轻松'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('timeline-plans-label')),
        findsOneWidget,
      );
      expect(find.text('我的安排'), findsOneWidget);
      // No generated brief source on this page: no section label and no
      // invented brief count in the summary.
      expect(
        find.byKey(const ValueKey('timeline-morning-brief-label')),
        findsNothing,
      );
      expect(find.text('近期'), findsNothing);
      expect(
        tester.getTopLeft(header).dy,
        lessThan(tester.getTopLeft(find.text('我的安排')).dy),
      );

      // Todos share the generated cards' day groups and card face. Overdue
      // work nothing brought back stays on its own day as history, newest
      // day first (feedback 12-12 ③); none of it waits under today.
      final firstDate = find.byKey(
        const ValueKey('brief-timeline-date-2020-01-02T00:00:00.000'),
      );
      expect(firstDate, findsOneWidget);
      expect(find.text('今天'), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey('brief-timeline-date-2026-10-19T00:00:00.000'),
        ),
        findsNothing,
      );
      expect(find.text('2020年1月1日'), findsOneWidget);
      final cards = find.byType(TimelineCardFace);
      expect(cards, findsNWidgets(3));
      expect(find.text('来自事项'), findsNWidgets(3));
      expect(find.textContaining('已逾期'), findsNothing);
      expect(find.text('已过期 · 1月1日 周三'), findsNWidgets(2));
      expect(find.text('已过期 · 1月2日 周四'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('已过期 · 1月2日 周四')).dy,
        lessThan(tester.getTopLeft(find.text('已过期 · 1月1日 周三').first).dy),
      );
      // No rail: the cards run edge to edge, under their day's heading.
      expect(find.byKey(const ValueKey('brief-timeline-line')), findsNothing);
      expect(
        tester.getTopLeft(cards.first).dx,
        lessThanOrEqualTo(tester.getTopLeft(firstDate).dx),
      );
      expect(tester.getSize(cards.first).width, lessThanOrEqualTo(width));
      expect(tester.takeException(), isNull);
      if (previewPath != null && previewPath.isNotEmpty) {
        await tester.pumpAndSettle();
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('timeline-preview')),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          try {
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            final file = File(previewPath);
            await file.parent.create(recursive: true);
            await file.writeAsBytes(png!.buffer.asUint8List(), flush: true);
          } finally {
            image.dispose();
          }
        });
      }
    });
  }

  for (final language in ['zh', 'en']) {
    testWidgets(
      'today header counts plans and morning briefs without inventing data',
      (tester) async {
        final store = timelineStore([
          {'id': 'a', 'title': '晨会', 'due': '2026-10-19', 'status': 'open'},
          {'id': 'b', 'title': '写周报', 'due': '2026-10-19', 'status': 'waiting'},
          {'id': 'c', 'title': '已完成事项', 'due': '2026-10-19', 'status': 'done'},
          {
            'id': 'd',
            'title': '取消事项',
            'due': '2026-10-19',
            'status': 'cancelled',
          },
          {'id': 'e', 'title': '过期事项', 'due': '2026-10-18', 'status': 'open'},
        ]);
        addTearDown(store.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: novaTheme(),
            home: Scaffold(
              body: TimelinePage(
                store: store,
                language: language,
                now: DateTime(2026, 10, 19, 9),
                sourceTimeline: const _FakeBriefSummary(1),
              ),
            ),
          ),
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('timeline-today-header')),
            matching: find.text(language == 'zh' ? '今天' : 'Today'),
          ),
          findsOneWidget,
        );
        expect(
          find.text(language == 'zh' ? '10月19日 · 星期一' : 'Oct 19 · Monday'),
          findsOneWidget,
        );
        // Two open/waiting plans due today; the done/cancelled ones and the
        // overdue plan stay out of the summary.
        expect(
          find.text(
            language == 'zh' ? '2 个安排 · 1 条晨间简报' : '2 plans · 1 morning brief',
          ),
          findsOneWidget,
        );
        final label = find.byKey(
          const ValueKey('timeline-morning-brief-label'),
        );
        expect(label, findsOneWidget);
        expect(find.text(language == 'zh' ? '近期' : 'Recent'), findsOneWidget);
        expect(find.text('FAKE BRIEF BODY'), findsOneWidget);
        expect(
          tester.getTopLeft(label).dy,
          lessThan(tester.getTopLeft(find.text('FAKE BRIEF BODY')).dy),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('today header and morning brief fit 320px at 2x text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = timelineStore([
      {
        'id': 'long',
        'title': '整理今天的长安排',
        'note': '需要保留的详细说明。',
        'due': '2026-10-19',
        'status': 'open',
      },
    ]);
    addTearDown(store.dispose);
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
          body: TimelinePage(
            store: store,
            language: 'zh',
            now: DateTime(2026, 10, 19, 9),
            sourceTimeline: const _FakeBriefSummary(1),
          ),
        ),
      ),
    );
    final header = find.byKey(const ValueKey('timeline-today-header'));
    expect(header, findsOneWidget);
    expect(find.byKey(const ValueKey('timeline-today-date')), findsOneWidget);
    expect(find.text('1 个安排 · 1 条晨间简报'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('timeline-morning-brief-label')),
      findsOneWidget,
    );
    expect(find.text('需要保留的详细说明。'), findsOneWidget);
    expect(tester.getSize(header).width, lessThanOrEqualTo(320));
    await tester.ensureVisible(find.text('整理今天的长安排'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('English dates keep item details and discuss navigation', (
    tester,
  ) async {
    final store = timelineStore([
      {
        'id': 'one',
        'title': 'Plan',
        'note': 'Recorded context',
        'due': '2020-01-01',
        'status': 'open',
      },
    ]);
    addTearDown(store.dispose);
    String? prompt;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          body: TimelinePage(
            store: store,
            language: 'en',
            now: DateTime(2026, 10, 19, 9),
            onDiscuss: (value) => prompt = value,
          ),
        ),
      ),
    );
    // The page header; the overdue plan sits on its own day, not today.
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Oct 19 · Monday'), findsOneWidget);
    expect(find.text('Expired · Wed, Jan 1'), findsOneWidget);
    expect(find.text('2026年10月19日'), findsNothing);
    // The card carries the note summary, so the sheet makes it a second copy.
    expect(find.text('Recorded context'), findsOneWidget);
    await tester.tap(find.text('Plan'));
    await tester.pumpAndSettle();
    expect(find.text('Recorded context'), findsNWidgets(2));
    await tester.tap(find.text('Discuss in chat'));
    await tester.pumpAndSettle();
    expect(prompt, 'Let’s discuss this plan: Plan');
    expect(find.text('Recorded context'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => '${w.key}'.contains('brief-timeline-date-'),
      ),
      findsWidgets,
    );
  });

  testWidgets(
    'undated and completed history remain reachable below dated axis',
    (tester) async {
      final store = timelineStore([
        {
          'id': 'past',
          'title': 'Past plan',
          'due': '2020-01-01',
          'status': 'open',
        },
        {
          'id': 'future',
          'title': 'Future plan',
          'due': '2099-01-01',
          'status': 'open',
        },
        {'id': 'wait', 'title': 'Waiting plan', 'status': 'waiting'},
        {'id': 'unset', 'title': 'Unscheduled plan', 'status': 'open'},
        for (var i = 0; i < 12; i++)
          {
            'id': 'done-$i',
            'title': 'Old completed $i',
            'due': '2019-01-01',
            'status': 'done',
          },
      ]);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: Scaffold(
            body: TimelinePage(
              store: store,
              language: 'en',
              now: DateTime(2026, 10, 19, 9),
            ),
          ),
        ),
      );
      // Open plans always show, the overdue one on its own day among the
      // history; older completed ones are one tap further.
      for (final title in [
        'Past plan',
        'Future plan',
        'Waiting plan',
        'Unscheduled plan',
      ]) {
        expect(find.text(title), findsOneWidget);
      }
      await scrollToText(tester, 'Show more updates (5 left)');
      await tester.tap(find.text('Show more updates (5 left)'));
      await tester.pump();
      for (final title in [
        'Future plan',
        'Waiting plan',
        'Unscheduled plan',
        'Old completed 11',
      ]) {
        await scrollToText(tester, title);
        expect(find.text(title), findsOneWidget);
      }
      expect(
        find.byKey(
          const ValueKey('brief-timeline-date-2019-01-01T00:00:00.000'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Old completed'), findsNWidgets(12));
      expect(find.text('Done'), findsNWidgets(12));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('long plan details scroll to discussion at 320dp and 2x text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = timelineStore([
      {
        'id': 'long',
        'title': '长安排',
        'note': List.filled(30, '需要保留的详细说明。').join(),
        'status': 'open',
      },
    ]);
    String? discussed;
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
          body: TimelinePage(
            store: store,
            language: 'zh',
            now: DateTime(2026, 10, 19, 9),
            onDiscuss: (value) => discussed = value,
          ),
        ),
      ),
    );
    // The card summarises the note instead of expanding it.
    expect(find.textContaining('需要保留的详细说明。'), findsOneWidget);
    await tester.tap(find.text('长安排'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('在对话中讨论'));
    await tester.tap(find.text('在对话中讨论'));
    await tester.pumpAndSettle();
    expect(discussed, '一起看看这个安排：长安排');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    store.dispose();
  });
}
