import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/memory/memory_page.dart';
import 'package:nova_mobile/ui/assistant_home_page.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/diary_page.dart';
import 'package:nova_mobile/ui/glass.dart' show debugNovaGlass;
import 'package:nova_mobile/ui/home_header.dart' show HeaderKey;
import 'package:nova_mobile/ui/profile/profile_view.dart';
import 'package:nova_mobile/ui/profile/recency_group.dart';
import 'agent_core_test.dart' show MemoryPersistence;

void main() {
  // Opened and closed inside each test: a widget test's async work runs on
  // its fake clock, which a tearDown would wait on forever.
  late LocalMemoryStore store;
  Future<void> open() async {
    store = LocalMemoryStore(MemoryPersistence());
    await store.open();
    await store.addManual('住在杭州');
    await store.addManual('喜欢晨跑', kind: 'preference');
  }

  String day(int daysAgo) {
    final d = DateTime.now().subtract(Duration(days: daysAgo));
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  Future<void> pump(
    WidgetTester tester, {
    VoidCallback? onEdit,
    String language = 'zh',
    ProfileView? profile,
    VoidCallback? onEditName,
    AssistantHomeSegment initial = AssistantHomeSegment.memory,
  }) async {
    final changes = ValueNotifier(0);
    addTearDown(changes.dispose);
    final entries = [
      DiaryEntry(id: 'd1', day: day(1), text: '硬盘报警那晚他有点慌。'),
      DiaryEntry(id: 'd2', day: day(30), text: '很久以前的一天。'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: AssistantHomePage(
          avatar: const ColoredBox(key: ValueKey('pet'), color: Colors.blue),
          assistantName: 'NearSide',
          language: language,
          memory: store,
          onEditPersona: onEdit,
          initial: initial,
          diaryCount: () => entries.length,
          onEditUserName: onEditName,
          profile: profile == null ? null : (context, child) => child(profile),
          diary: DiaryList(
            changes: changes,
            entries: () => entries,
            emptyText: () => '',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('name, count, portrait hero and memory groups', (tester) async {
    await open();
    await pump(tester);
    expect(find.text('NearSide'), findsOneWidget);
    expect(find.bySemanticsLabel('记得 2 件关于你的事'), findsOneWidget);
    final hero = tester.widget<Hero>(find.byType(Hero));
    expect(hero.tag, assistantAvatarHeroTag);
    expect(
      tester.getSize(find.byKey(const ValueKey('pet'))),
      const Size.square(assistantHomeAvatarSize),
    );
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('喜欢晨跑'), findsOneWidget);
    // The diary waits offstage.
    expect(find.text('硬盘报警那晚他有点慌。'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('segments switch by tap and by swipe', (tester) async {
    await open();
    await pump(tester);
    await tester.tap(find.text('日记'));
    await tester.pumpAndSettle();
    expect(find.text('喜欢晨跑'), findsNothing);
    expect(find.text('硬盘报警那晚他有点慌。'), findsOneWidget);
    expect(find.text('近 7 天'), findsOneWidget);
    expect(find.text('更早'), findsOneWidget);
    // Selected is announced.
    expect(
      tester.getSemantics(find.text('日记')),
      matchesSemantics(
        label: '日记，2 篇',
        isButton: true,
        hasSelectedState: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );

    // A sideways swipe on the content is left to rows and the system's
    // back edge; the segments switch halves.
    await tester.fling(
      find.byKey(const ValueKey('assistant-home.content')),
      const Offset(300, 0),
      1000,
    );
    await tester.pumpAndSettle();
    expect(find.text('硬盘报警那晚他有点慌。'), findsOneWidget);
    await tester.tap(find.text('记忆'));
    await tester.pumpAndSettle();
    expect(find.text('喜欢晨跑'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('the pencil edits the persona', (tester) async {
    await open();
    var edits = 0;
    await pump(tester, onEdit: () => edits++);
    expect(find.bySemanticsLabel('编辑人设'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('assistant-home.edit')));
    expect(edits, 1);
    await tester.pumpWidget(const SizedBox());
    await store.close();

    // No callback, no pencil.
    await open();
    await pump(tester);
    expect(find.byKey(const ValueKey('assistant-home.edit')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('forgetting on the page lowers the count, with undo', (
    tester,
  ) async {
    await open();
    await pump(tester);
    await tester.drag(find.text('喜欢晨跑'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.text('喜欢晨跑'), findsNothing);
    expect(find.bySemanticsLabel('记得 1 件关于你的事'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.text('喜欢晨跑'), findsOneWidget);
    expect(find.bySemanticsLabel('记得 2 件关于你的事'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('a screen reader can pick each segment by itself', (
    tester,
  ) async {
    await open();
    await pump(tester);
    final semantics = tester.ensureSemantics();
    final diary = tester.getSemantics(find.text('日记'));
    expect(diary.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    tester.semantics.tap(find.semantics.byLabel('日记，2 篇'));
    await tester.pumpAndSettle();
    expect(find.text('硬盘报警那晚他有点慌。'), findsOneWidget);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('the pencil badge and the segment cards take a 44 pt tap; the '
      'badge looks 32', (tester) async {
    await open();
    var edits = 0;
    await pump(tester, onEdit: () => edits++);
    final pencil = find.byKey(const ValueKey('assistant-home.edit'));
    expect(tester.getSize(pencil), const Size.square(44));
    // The edge of the tap area, outside the drawn circle, still counts.
    await tester.tapAt(tester.getTopLeft(pencil) + const Offset(2, 2));
    expect(edits, 1);
    final circle = find.descendant(
      of: pencil,
      matching: find.byWidgetPredicate(
        (w) => w is Container && w.decoration is BoxDecoration,
      ),
    );
    expect(tester.getSize(circle), const Size.square(32));
    // It sits on the portrait's lower trailing edge, not in a header.
    final portrait = tester.getRect(find.byKey(const ValueKey('pet')));
    final badge = tester.getRect(circle);
    expect(badge.center.dx, greaterThan(portrait.center.dx));
    expect(badge.center.dy, greaterThan(portrait.center.dy));
    final segments = find.byKey(const ValueKey('assistant-home.segments'));
    expect(tester.getSize(segments).height, greaterThanOrEqualTo(44));
    // The tray's edge, outside the card, picks the card over it.
    await tester.tapAt(
      Offset(
        tester.getCenter(find.text('日记')).dx,
        tester.getTopLeft(segments).dy + 2,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('硬盘报警那晚他有点慌。'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('Manage all opens the full memory page and counts again on the '
      'way back', (tester) async {
    await open();
    await pump(tester);
    await tester.tap(find.text('管理全部'));
    await tester.pumpAndSettle();
    expect(find.byType(MemoryPage), findsOneWidget);
    await store.addManual('养了一只猫');
    Navigator.of(tester.element(find.byType(MemoryPage))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(MemoryPage), findsNothing);
    expect(find.bySemanticsLabel('记得 3 件关于你的事'), findsOneWidget);
    expect(find.text('养了一只猫'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('on iOS 26 the pencil stays on the portrait, not in the bar', (
    tester,
  ) async {
    debugNovaGlass = true;
    addTearDown(() => debugNovaGlass = null);
    await open();
    var edits = 0;
    await pump(tester, onEdit: () => edits++);
    expect(find.byKey(const ValueKey('assistant-home.edit')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(HeaderKey),
        matching: find.byIcon(LucideIcons.pencil),
      ),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('assistant-home.edit')));
    expect(edits, 1);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('three tabs: about the user, memory and diary, with counts', (
    tester,
  ) async {
    await open();
    var renames = 0;
    await pump(
      tester,
      onEditName: () => renames++,
      initial: AssistantHomeSegment.about,
      profile: ProfileView(
        about: const ProfileItem(
          section: 'about',
          title: '介绍',
          text: '做后端，说话直接。',
        ),
        interests: const [
          ProfileItem(section: 'interests', title: '骑行', text: ''),
        ],
        coreTags: const [
          ProfileItem(section: 'keywords', title: '端侧推理', text: ''),
        ],
      ).withRemark('一个把事情拆得很干净的人。'),
    );
    expect(find.text('关于你'), findsOneWidget);
    expect(find.text('3 项'), findsOneWidget);
    expect(find.text('2 条'), findsOneWidget);
    expect(find.text('2 篇'), findsOneWidget);
    expect(find.text('一个把事情拆得很干净的人。'), findsOneWidget);
    expect(find.text('做后端，说话直接。'), findsOneWidget);
    expect(find.text('骑行'), findsOneWidget);
    expect(find.text('端侧推理'), findsOneWidget);
    // The memories wait offstage.
    expect(find.text('喜欢晨跑'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('about-user.name')));
    expect(renames, 1);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('without a profile the about tab says so', (tester) async {
    await open();
    await pump(tester, initial: AssistantHomeSegment.about);
    expect(find.text('还没有关于你的画像。'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('memory chips filter facts and preferences', (tester) async {
    await open();
    await pump(tester);
    expect(find.text('住在杭州'), findsOneWidget);
    expect(find.text('喜欢晨跑'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('memory.filter.preference')));
    await tester.pumpAndSettle();
    expect(find.text('住在杭州'), findsNothing);
    expect(find.text('喜欢晨跑'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('memory.filter.fact')));
    await tester.pumpAndSettle();
    expect(find.text('住在杭州'), findsOneWidget);
    expect(find.text('喜欢晨跑'), findsNothing);
    // Each card says its kind in words, not by colour alone.
    expect(find.textContaining('事实 · '), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('memory.filter.all')));
    await tester.pumpAndSettle();
    expect(find.text('喜欢晨跑'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('a screen reader can pick a memory filter', (tester) async {
    await open();
    await pump(tester);
    final semantics = tester.ensureSemantics();
    tester.semantics.tap(find.semantics.byLabel('偏好 1'));
    await tester.pumpAndSettle();
    expect(find.text('住在杭州'), findsNothing);
    expect(find.text('喜欢晨跑'), findsOneWidget);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('with no memories, Manage all is still there', (tester) async {
    store = LocalMemoryStore(MemoryPersistence());
    await store.open();
    await pump(tester);
    expect(find.text('管理全部'), findsOneWidget);
    await tester.tap(find.text('管理全部'));
    await tester.pumpAndSettle();
    expect(find.byType(MemoryPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('the diary count follows the diary', (tester) async {
    await open();
    final changes = ValueNotifier(0);
    addTearDown(changes.dispose);
    var count = 2;
    await tester.pumpWidget(
      MaterialApp(
        home: AssistantHomePage(
          avatar: const SizedBox(),
          assistantName: 'NearSide',
          language: 'zh',
          memory: store,
          diaryCount: () => count,
          diaryChanges: changes,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('2 篇'), findsOneWidget);
    count = 3;
    changes.value++;
    await tester.pump();
    expect(find.text('3 篇'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('the count wraps at 320 pt with text twice as large', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open();
    await pump(tester, language: 'en');
    expect(tester.takeException(), isNull);
    final count = find.byKey(const ValueKey('assistant-home.count'));
    expect(count, findsOneWidget);
    expect(tester.getSize(count).width, lessThanOrEqualTo(320));
    expect(
      find.bySemanticsLabel('Remembers 2 things about you'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  test('a day across a daylight-saving switch is still one day', () {
    // Local dates either side of a spring-forward night (Europe and the US
    // both switch in March): 23 hours apart where the clock jumps, yet one
    // calendar day, whatever zone runs this.
    expect(
      calendarDaysBetween(DateTime(2026, 3, 8, 0, 0), DateTime(2026, 3, 9)),
      1,
    );
    expect(
      calendarDaysBetween(DateTime(2026, 3, 28, 12), DateTime(2026, 3, 29, 1)),
      1,
    );
    expect(
      calendarDaysBetween(DateTime(2026, 10, 25), DateTime(2026, 11, 1, 23)),
      7,
    );
    // Midnight to the next midnight across the switch: yesterday, not today.
    expect(
      recencyGroupOf(DateTime(2026, 3, 8), now: DateTime(2026, 3, 9)),
      RecencyGroup.week,
    );
  });

  test('recency groups by local calendar day', () {
    final now = DateTime(2026, 12, 5, 9);
    expect(
      recencyGroupOf(DateTime(2026, 12, 5, 0, 1), now: now),
      RecencyGroup.today,
    );
    expect(
      recencyGroupOf(DateTime(2026, 12, 4, 23), now: now),
      RecencyGroup.week,
    );
    expect(recencyGroupOf(DateTime(2026, 11, 29), now: now), RecencyGroup.week);
    expect(
      recencyGroupOf(DateTime(2026, 11, 28), now: now),
      RecencyGroup.earlier,
    );
  });

  testWidgets('segments read taps from the leading edge in RTL', (
    tester,
  ) async {
    var picked = -1;
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Center(
            child: SizedBox(
              width: 220,
              child: NovaPillSegments(
                index: 1,
                labels: const ['A', 'B'],
                onChanged: (i) => picked = i,
              ),
            ),
          ),
        ),
      ),
    );
    // In RTL the first segment sits on the right.
    await tester.tap(find.text('A'));
    expect(picked, 0);
    await tester.tapAt(
      tester.getCenter(find.byType(NovaPillSegments)) + const Offset(80, 0),
    );
    expect(picked, 0);
    await tester.tapAt(
      tester.getCenter(find.byType(NovaPillSegments)) - const Offset(80, 0),
    );
    expect(picked, 1);
  });
}
