import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/join_merge.dart';
import 'package:nova_mobile/ledger/replay.dart' show emptyState;
import 'package:nova_mobile/ui/glass.dart' show debugNovaGlass;
import 'package:nova_mobile/ui/join_conflicts.dart';
import 'package:nova_mobile/ui/join_settings.dart';
import 'package:nova_mobile/ui/join_space_page.dart'
    show JoinEmptiedView, JoinTooLargeView;
import 'package:nova_mobile/ui/theme.dart';

// 11-sync-spec §10.1, board join-conflicts (phone): every difference is asked;
// nothing is preselected; Merge waits for all.

const _both = [JoinSide.space, JoinSide.mine, JoinSide.both];
const _pick = [JoinSide.space, JoinSide.mine];

final _conflicts = [
  JoinConflict(
    key: 'diary:2026-12-03',
    kind: 'diary',
    id: '2026-12-03',
    space: {
      'day': '2026-12-03',
      'text': '上午去看了展',
      'generated_at': '2026-12-03T21:14:00Z',
    },
    mine: {'day': '2026-12-03', 'text': '上午去看了展，那幅蓝色的画很好'},
    options: _both,
  ),
  JoinConflict(
    key: 'diary:2026-12-01',
    kind: 'diary',
    id: '2026-12-01',
    space: null,
    mine: {'day': '2026-12-01', 'text': '跑了 5 公里'},
    options: _pick,
  ),
  JoinConflict(
    key: 'memory:e1',
    kind: 'memory',
    id: 'e1',
    space: {
      'id': 'e1',
      'content': {'text': '对花生过敏'},
    },
    mine: null,
    options: _pick,
  ),
];

const _settings = <JoinSettingRow>[
  (
    key: 'setting:user_name',
    label: '你的称呼',
    space: '阿杰',
    phone: '杰哥',
    keys: ['user_name'],
  ),
];

Future<Future<Map<String, JoinSide>?>> _open(
  WidgetTester tester, {
  Size size = const Size(1170, 2532),
  double ratio = 3,
  bool reduceMotion = false,
  Map<String, JoinSide> initial = const {},
  bool changed = false,
}) async {
  late Future<Map<String, JoinSide>?> result;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = ratio;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => result = chooseJoinConflicts(
            context,
            language: 'zh',
            items: joinItems(_conflicts, _settings, 'zh'),
            initial: initial,
            changed: changed,
          ),
          child: const Text('join'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('join'));
  await tester.pumpAndSettle();
  return result;
}

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

FilledButton _merge(WidgetTester tester) => tester.widget<FilledButton>(
  find.byKey(const ValueKey('join.conflicts.merge')),
);

void main() {
  test('rows say what each side holds; a deletion is null', () {
    final items = joinItems(_conflicts, _settings, 'zh');
    expect(items.map((i) => (i.key, i.title, i.space, i.mine)), [
      ('diary:2026-12-03', '12 月 3 日', '上午去看了展', '上午去看了展，那幅蓝色的画很好'),
      ('diary:2026-12-01', '12 月 1 日', null, '跑了 5 公里'),
      ('memory:e1', '', '对花生过敏', null),
      ('setting:user_name', '你的称呼', '阿杰', '杰哥'),
    ]);
    expect(items.first.spaceMeta, '21:14');
  });

  test('only the part that differs is marked', () {
    final span = joinMarked('上午去看了展，那幅蓝色的画很好', '上午去看了展');
    expect(span.children!.map((c) => (c as TextSpan).text), [
      '上午去看了展',
      '，那幅蓝色的画很好',
      '',
    ]);
    expect(joinMarked('same', 'same').children, isNull);
    expect(joinMarked('abc', null).children, isNull);
  });

  testWidgets('nothing is preselected and Merge waits for every row', (
    tester,
  ) async {
    final result = await _open(tester);
    expect(find.text('4 处两边不一样'), findsOneWidget);
    expect(find.text('还差 4 处'), findsOneWidget);
    expect(_merge(tester).onPressed, isNull);
    // A deleted side says so; only items that can be joined offer both.
    expect(find.text('这天的日记删过了'), findsOneWidget);
    expect(find.text('你在这里删掉了这条', skipOffstage: false), findsOneWidget);
    expect(
      find.byKey(const ValueKey('join.diary:2026-12-03.both')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('join.diary:2026-12-01.both')),
      findsNothing,
    );
    // Tapping outside does not dismiss: the choice is made, or cancelled.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('4 处两边不一样'), findsOneWidget);

    await _tap(tester, 'join.diary:2026-12-03.both');
    await _tap(tester, 'join.diary:2026-12-01.mine');
    expect(find.text('已选 2 / 4'), findsOneWidget);
    // A choice can be changed.
    await _tap(tester, 'join.diary:2026-12-01.space');
    await _tap(tester, 'join.memory:e1.space');
    expect(_merge(tester).onPressed, isNull);
    await _tap(tester, 'join.setting:user_name.mine');
    expect(find.text('合并'), findsOneWidget);
    await _tap(tester, 'join.conflicts.merge');
    expect(await result, {
      'diary:2026-12-03': JoinSide.both,
      'diary:2026-12-01': JoinSide.space,
      'memory:e1': JoinSide.space,
      'setting:user_name': JoinSide.mine,
    });
  });

  testWidgets(
    'a group can be answered at once, only with sides every row has',
    (tester) async {
      final result = await _open(tester);
      await tester.tap(find.byKey(const ValueKey('join.group.all')));
      await tester.pumpAndSettle();
      // One diary row is a deletion: "keep both" is not offered for the group.
      expect(find.text('都两份都留'), findsNothing);
      await tester.tap(find.text('都用这部手机的'));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 / 4'), findsOneWidget);
      await _tap(tester, 'join.conflicts.cancel');
      await tester.tap(find.byKey(const ValueKey('join.conflicts.leave')));
      await tester.pumpAndSettle();
      expect(await result, isNull);
    },
  );

  testWidgets('back asks before dropping choices; with none it just leaves', (
    tester,
  ) async {
    final result = await _open(tester);
    await _tap(tester, 'join.diary:2026-12-03.both');
    // System back: the sheet stays and asks.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃加入？'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('join.conflicts.keep')));
    await tester.pumpAndSettle();
    expect(find.text('4 处两边不一样'), findsOneWidget);
    expect(find.text('已选 1 / 4'), findsOneWidget);
    await _tap(tester, 'join.conflicts.cancel');
    expect(find.text('放弃加入？'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('join.conflicts.leave')));
    await tester.pumpAndSettle();
    expect(await result, isNull);
  });

  testWidgets('the group menu is a 44 pt target', (tester) async {
    await _open(tester);
    final size = tester.getSize(find.byKey(const ValueKey('join.group.all')));
    expect(size.height, greaterThanOrEqualTo(44));
    expect(size.width, greaterThanOrEqualTo(44));
  });

  test('an emoji or a combined glyph is never split by the mark', () {
    final span = joinMarked('去看海👨‍👩‍👧了', '去看海👨‍👩‍👦了');
    // The family glyphs differ only in their last code point: the whole
    // glyph is marked, never half of a surrogate pair.
    expect(span.children!.map((c) => (c as TextSpan).text), [
      '去看海',
      '👨‍👩‍👧',
      '了',
    ]);
    final tail = joinMarked('好的😀', '好的😃');
    expect((tail.children![1] as TextSpan).text, '😀');
  });

  test('rows that read alike show what else differs', () {
    final rows = [
      JoinConflict(
        key: 'todos:t1',
        kind: 'todos',
        id: 't1',
        space: {
          'id': 't1',
          'title': '买牛奶',
          'note': '',
          'status': 'done',
          'due': '2026-12-05',
          'version': 2,
        },
        mine: {
          'id': 't1',
          'title': '买牛奶',
          'note': '',
          'status': 'open',
          'due': null,
          'version': 1,
        },
        options: _both,
      ),
      JoinConflict(
        key: 'goals:g1',
        kind: 'goals',
        id: 'g1',
        space: {
          'id': 'g1',
          'title': '跑步',
          'status': 'active',
          'importance': 'high',
          'updated_at': '2026-12-01T08:00:00Z',
        },
        mine: {
          'id': 'g1',
          'title': '跑步',
          'status': 'active',
          'updated_at': '2026-12-02T08:00:00Z',
        },
        options: _both,
      ),
      // Only the bookkeeping differs: when each was changed tells them apart.
      JoinConflict(
        key: 'ideas:i1',
        kind: 'ideas',
        id: 'i1',
        space: {
          'id': 'i1',
          'title': '写信',
          'updated_at': '2026-12-01T08:00:00Z',
        },
        mine: {'id': 'i1', 'title': '写信', 'updated_at': '2026-12-03T09:30:00Z'},
        options: _both,
      ),
      JoinConflict(
        key: 'memory:m1',
        kind: 'memory',
        id: 'm1',
        space: {
          'content': {'text': '住在杭州'},
          'kind': 'fact',
          'origin': 'stated',
          'valid_until': '2026-12-31T00:00:00Z',
        },
        mine: {
          'content': {'text': '住在杭州'},
          'kind': 'fact',
          'origin': 'stated',
          'valid_until': null,
        },
        options: _both,
      ),
    ];
    final items = joinItems(rows, const [], 'zh');
    expect(items[0].spaceDetail, '已完成 · 12 月 5 日截止');
    expect(items[0].mineDetail, '未开始 · 无截止日期');
    expect(items[1].spaceDetail, '重要');
    expect(items[1].mineDetail, '一般');
    expect(items[2].spaceDetail, contains('12 月 1 日'));
    expect(items[2].mineDetail, contains('12 月 3 日'));
    expect(items[2].spaceDetail, isNot(items[2].mineDetail));
    expect(items[3].spaceDetail, '有效至 12 月 31 日');
    expect(items[3].mineDetail, '一直有效');
    final en = joinItems(rows.take(1).toList(), const [], 'en');
    expect(en.single.spaceDetail, 'Done · Due 12/5');
    // Text that already differs needs no bookkeeping line.
    expect(joinItems(_conflicts, const [], 'zh').first.spaceDetail, isNull);
  });

  testWidgets('a card shows the detail that tells its sides apart', (
    tester,
  ) async {
    late Future<Map<String, JoinSide>?> result;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => result = chooseJoinConflicts(
              context,
              language: 'zh',
              items: joinItems(
                [
                  JoinConflict(
                    key: 'todos:t1',
                    kind: 'todos',
                    id: 't1',
                    space: {'id': 't1', 'title': '买牛奶', 'status': 'done'},
                    mine: {'id': 't1', 'title': '买牛奶', 'status': 'open'},
                    options: _both,
                  ),
                ],
                const [],
                'zh',
              ),
            ),
            child: const Text('join'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('join'));
    await tester.pumpAndSettle();
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('未开始'), findsOneWidget);
    expect(result, isNotNull);
  });

  for (final glass in [false, true]) {
    testWidgets('the sheet fits a small screen, with no grabber '
        '(glass: $glass)', (tester) async {
      debugNovaGlass = glass;
      addTearDown(() => debugNovaGlass = null);
      tester.view.padding = const FakeViewPadding(top: 40, bottom: 0);
      addTearDown(tester.view.resetPadding);
      // iPhone SE size.
      await _open(tester, size: const Size(750, 1334), ratio: 2);
      expect(tester.takeException(), isNull);
      expect(find.text('4 处两边不一样'), findsOneWidget);
      // The merge button stays on screen, above the home indicator.
      final merge = tester.getRect(
        find.byKey(const ValueKey('join.conflicts.merge')),
      );
      expect(merge.bottom, lessThanOrEqualTo(1334 / 2));
      // No drag handle: the sheet does not drag away.
      final handles = find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.constraints?.maxWidth == 36 &&
            w.constraints?.maxHeight == 5,
      );
      expect(handles, findsNothing);
    });
  }

  testWidgets('Reduce Motion: a choice does not scale', (tester) async {
    await _open(tester, reduceMotion: true);
    final option = find.byKey(const ValueKey('join.memory:e1.space'));
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(tester.getCenter(option));
    await tester.pump();
    final scale = tester.widget<AnimatedScale>(
      find.descendant(of: option, matching: find.byType(AnimatedScale)),
    );
    expect(scale.scale, 1);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  group('the decision (11 §10.1)', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('join-decision-'));
    tearDown(() => dir.deleteSync(recursive: true));

    final space = emptyState('s');
    final peeked = (
      file: <String, dynamic>{'f': 1},
      state: space,
      genesis: true,
    );

    test('an empty decision is saved, and reads back as decided', () async {
      final saved = await recordJoinDecision(
        dir,
        peeked: peeked,
        readMine: () => null,
        choices: const {},
        settings: const [],
      );
      expect(saved.outcome, JoinDecision.saved);
      final loaded = loadJoinPlan(dir);
      expect(loaded, isNotNull);
      expect(loaded!.plan.isEmpty, isTrue);
      expect(loaded.peeked, {'f': 1});
      expect(File('${dir.path}/settings-push').readAsStringSync(), '[]');
      // An empty ledger brings nothing: the plan is empty, but saved.
      await recordJoinDecision(
        dir,
        peeked: peeked,
        readMine: () => emptyState('local'),
        choices: const {},
        settings: const [],
      );
      expect(loadJoinPlan(dir)!.plan.isEmpty, isTrue);
    });

    test('settings kept from this phone go to the push marker', () async {
      await recordJoinDecision(
        dir,
        peeked: peeked,
        readMine: () => null,
        choices: const {
          'setting:assistant': JoinSide.mine,
          'setting:user_name': JoinSide.space,
        },
        settings: const [
          (
            key: 'setting:assistant',
            label: '',
            space: '',
            phone: '',
            keys: ['persona'],
          ),
          (
            key: 'setting:user_name',
            label: '',
            space: '',
            phone: '',
            keys: ['user_name'],
          ),
        ],
      );
      expect(
        File('${dir.path}/settings-push').readAsStringSync(),
        '["persona"]',
      );
    });

    Map<String, dynamic> withTodo(String id, String title) {
      final mine = emptyState('local');
      (mine['life'] as Map)['todos'] = <dynamic>[
        {'id': id, 'title': title, 'version': 1},
      ];
      return mine;
    }

    test('this phone is read again at submit: a write made while choosing '
        'is merged, or asked about when it differs', () async {
      final spaceTodos = emptyState('s');
      (spaceTodos['life'] as Map)['todos'] = [
        {'id': 't1', 'title': '买牛奶', 'version': 1},
      ];
      final read = (
        file: <String, dynamic>{'f': 1},
        state: spaceTodos,
        genesis: true,
      );
      // When the sheet opened: one difference, answered.
      final before = withTodo('t1', '买豆浆');
      expect(joinConflicts(spaceTodos, before).map((c) => c.key), ['todos:t1']);
      const choices = {'todos:t1': JoinSide.mine};
      // Meanwhile a new to-do (no conflict) and a changed one (a new
      // difference) were written here.
      final now = withTodo('t1', '买豆浆');
      ((now['life'] as Map)['todos'] as List).addAll([
        {'id': 't2', 'title': '交电费', 'version': 1},
      ]);
      final merged = await recordJoinDecision(
        dir,
        peeked: read,
        readMine: () async => now,
        choices: choices,
        settings: const [],
        hasContent: true,
      );
      expect(merged.outcome, JoinDecision.saved);
      final rows =
          (loadJoinPlan(dir)!.plan.merge!['life'] as Map)['todos'] as List;
      expect(rows.map((r) => (r as Map)['id']), containsAll(['t1', 't2']));
      // A new difference: nothing saved, the new list comes back with the
      // earlier answer still valid.
      await clearJoinPlan(dir);
      final memory = {
        'id': 'e1',
        'kind': 'fact',
        'origin': 'stated',
        'written_by': 'user',
        'deleted': null,
        'content': {'text': 'phone'},
        'evidence': <dynamic>[],
        'hashes': <dynamic>[],
        'valid_until': null,
        'created_at': '2026-12-01T00:00:00Z',
        'updated_at': '2026-12-01T00:00:00Z',
        'op': 'p:1',
      };
      (spaceTodos['entries'] as Map)['e1'] = {
        ...memory,
        'content': {'text': 'space'},
        'op': 's:1',
      };
      (now['entries'] as Map)['e1'] = memory;
      final changed = await recordJoinDecision(
        dir,
        peeked: read,
        readMine: () async => now,
        choices: choices,
        settings: const [],
        hasContent: true,
      );
      expect(changed.outcome, JoinDecision.changed);
      expect(
        changed.review!.conflicts.map((c) => c.key),
        containsAll(['todos:t1', 'memory:e1']),
      );
      expect(
        changed.review!.items.map((i) => i.key),
        containsAll(['todos:t1', 'memory:e1']),
      );
      expect(loadJoinPlan(dir), isNull);
    });

    test(
      'at submit, a Space read empty takes nothing once this phone has '
      'something; an unreadable phone or too large a merge saves nothing',
      () async {
        final empty = (
          file: <String, dynamic>{},
          state: emptyState('s'),
          genesis: false,
        );
        final emptied = await recordJoinDecision(
          dir,
          peeked: empty,
          readMine: () async => withTodo('t1', '写于选择时'),
          choices: const {},
          settings: const [],
          hasContent: true,
        );
        expect(emptied.outcome, JoinDecision.emptied);
        final unread = await recordJoinDecision(
          dir,
          peeked: peeked,
          readMine: () async => null,
          choices: const {},
          settings: const [],
          hasContent: true,
        );
        expect(unread.outcome, JoinDecision.unread);
        final tooLarge = await recordJoinDecision(
          dir,
          peeked: peeked,
          readMine: () async => withTodo('t1', 'x' * 4000),
          choices: const {},
          settings: const [],
          hasContent: true,
          capacity: 4000,
        );
        expect(tooLarge.outcome, JoinDecision.tooLarge);
        expect(loadJoinPlan(dir), isNull);
      },
    );

    test('nothing is decided without both sides read', () {
      final mine = emptyState('local');
      (mine['life'] as Map)['todos'] = [
        {'id': 't1', 'title': '买牛奶', 'version': 1},
      ];
      expect(hasJoinContent(mine), isTrue);
      JoinReview? review({
        required bool genesis,
        Map<String, dynamic>? local,
        bool hasContent = true,
      }) => joinReview(
        peeked: (file: const {}, state: space, genesis: genesis),
        mine: local,
        hasContent: hasContent,
        space: const {
          'quiet_hours': {'start': '22:00', 'end': '07:00'},
        },
        phone: const {
          'quiet_hours': {'start': '23:00', 'end': '07:00'},
        },
        language: 'zh',
      );
      // No genesis read while this phone has things to merge.
      expect(review(genesis: false, local: mine), isNull);
      // This phone's own state unreadable.
      expect(review(genesis: true), isNull);
      // A Space with no genesis and nothing here to merge is no failure.
      expect(review(genesis: false, local: emptyState('local')), isNotNull);
      // A fresh Space: only settings are compared.
      final fresh = review(genesis: true, hasContent: false)!;
      expect(fresh.conflicts, isEmpty);
      expect(fresh.items.single.key, 'setting:quiet_hours');
    });
  });

  test('a Space read empty while this phone has data is told apart from a '
      'failed read', () {
    final mine = emptyState('local');
    (mine['life'] as Map)['todos'] = [
      {'id': 't1', 'title': '买牛奶', 'version': 1},
    ];
    final empty = (file: const <String, dynamic>{}, state: emptyState('s'));
    expect(
      joinSpaceEmptied((
        genesis: false,
        file: empty.file,
        state: empty.state,
      ), mine),
      isTrue,
    );
    expect(
      joinSpaceEmptied((
        genesis: true,
        file: empty.file,
        state: empty.state,
      ), mine),
      isFalse,
    );
    expect(
      joinSpaceEmptied((
        genesis: false,
        file: empty.file,
        state: empty.state,
      ), null),
      isFalse,
    );
    expect(
      joinSpaceEmptied((
        genesis: false,
        file: empty.file,
        state: empty.state,
      ), emptyState('local')),
      isFalse,
    );
  });

  testWidgets('a merge too large for one op only offers to cancel', (
    tester,
  ) async {
    var left = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: JoinTooLargeView(language: 'zh', onLeave: () => left += 1),
      ),
    );
    expect(find.text('要带的内容太多，放不进一次合并'), findsOneWidget);
    expect(find.byKey(const ValueKey('join.too_large')), findsOneWidget);
    expect(find.byKey(const ValueKey('join.retry')), findsNothing);
    expect(find.byKey(const ValueKey('join.unread')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('join.leave')));
    expect(left, 1);
  });

  testWidgets('a list asked again after this phone changed keeps the answers '
      'still valid and says why', (tester) async {
    final result = await _open(
      tester,
      changed: true,
      initial: const {
        'diary:2026-12-03': JoinSide.both,
        // No longer offered for this row: not kept.
        'diary:2026-12-01': JoinSide.both,
        'gone:x': JoinSide.mine,
      },
    );
    expect(
      find.byKey(const ValueKey('join.conflicts.changed')),
      findsOneWidget,
    );
    expect(find.text('已选 1 / 4'), findsOneWidget);
    await _tap(tester, 'join.diary:2026-12-01.mine');
    await _tap(tester, 'join.memory:e1.space');
    await _tap(tester, 'join.setting:user_name.mine');
    await _tap(tester, 'join.conflicts.merge');
    expect(await result, {
      'diary:2026-12-03': JoinSide.both,
      'diary:2026-12-01': JoinSide.mine,
      'memory:e1': JoinSide.space,
      'setting:user_name': JoinSide.mine,
    });
  });

  testWidgets('an emptied Space only offers to cancel; nothing to retry', (
    tester,
  ) async {
    var left = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: JoinEmptiedView(language: 'zh', onLeave: () => left += 1),
      ),
    );
    expect(find.text('这个 Space 的内容已从服务器删除'), findsOneWidget);
    expect(find.byKey(const ValueKey('join.retry')), findsNothing);
    expect(find.byKey(const ValueKey('join.unread')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('join.leave')));
    expect(left, 1);
  });
}
