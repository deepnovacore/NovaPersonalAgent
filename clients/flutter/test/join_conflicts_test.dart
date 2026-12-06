import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/join_merge.dart';
import 'package:nova_mobile/ui/join_conflicts.dart';
import 'package:nova_mobile/ui/join_settings.dart';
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

Future<Future<Map<String, JoinSide>?>> _open(WidgetTester tester) async {
  late Future<Map<String, JoinSide>?> result;
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => result = chooseJoinConflicts(
            context,
            language: 'zh',
            items: joinItems(_conflicts, _settings, 'zh'),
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
}
