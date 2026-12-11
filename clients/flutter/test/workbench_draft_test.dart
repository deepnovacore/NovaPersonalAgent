import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/life_tool_bridge.dart';
import 'package:nova_mobile/conversation/composer_drafts.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/draft_examples.dart';
import 'package:nova_mobile/ui/workbench_page.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'package:nova_mobile/ui/nova_notice.dart';

Future<({LocalLife life, PersonalStore store})> _local() async {
  final life = LocalLife(MemoryLifePersistence());
  await life.open();
  final store = PersonalStore(send: (_) => false, local: life);
  addTearDown(() {
    store.dispose();
    life.dispose();
  });
  return (life: life, store: store);
}

Future<void> _pump(
  WidgetTester tester,
  PersonalStore store,
  int page,
  List<String> delegated, {
  String language = 'en',
}) => tester.pumpWidget(
  MaterialApp(
    home: WorkbenchPage(
      key: ValueKey('$page$language'),
      store: store,
      page: page,
      language: language,
      onSettings: () {},
      onDelegate: delegated.add,
    ),
  ),
);

void main() {
  group('DraftExamples', () {
    test('both languages carry about a dozen complete lines per kind', () {
      for (final kind in ['todo', 'goal', 'idea']) {
        for (final language in ['zh', 'en']) {
          final list = DraftExamples.examples[kind]![language]!;
          expect(list.length, greaterThanOrEqualTo(10));
          expect(list.toSet(), hasLength(list.length));
        }
      }
      // A goal says how to help along and when to check in, not only what.
      for (final line in DraftExamples.examples['goal']!['zh']!) {
        expect(line, contains('，'), reason: line);
        expect(line, matches(RegExp('问|看|对一下')), reason: line);
      }
      for (final line in DraftExamples.examples['goal']!['en']!) {
        expect(line, contains('; '), reason: line);
        expect(line, matches(RegExp(r'\b(ask|check|go over)\b')), reason: line);
      }
      expect(DraftExamples.pick('goal', 'zh'), startsWith('帮我定个目标：'));
      expect(DraftExamples.pick('idea', 'zh'), startsWith('记个想法：'));
      expect(DraftExamples.pick('todo', 'zh'), startsWith('记个待办：'));
      expect(
        DraftExamples.pick('idea', 'en'),
        startsWith('Note down an idea: '),
      );
    });

    test('a pick never repeats the one before it', () {
      final random = Random(7);
      var previous = DraftExamples.pick('goal', 'en', random: random);
      for (var i = 0; i < 200; i++) {
        final next = DraftExamples.pick('goal', 'en', random: random);
        expect(next, isNot(previous));
        previous = next;
      }
    });

    test('an edit line names the item and leaves the change open', () {
      expect(DraftExamples.edit('goal', '跑半马', 'zh'), '把目标「跑半马」改成：');
      expect(DraftExamples.edit('idea', '手冲', 'zh'), '把想法「手冲」改成：');
      expect(
        DraftExamples.edit('goal', 'Run', 'en'),
        'Change the goal “Run” to: ',
      );
    });
  });

  group('ComposerDrafts.append', () {
    test('replaces an untouched suggestion and keeps what the user wrote', () {
      final input = TextEditingController();
      final drafts = ComposerDrafts(input, 'main');
      drafts.append('main', 'example one', offered: true);
      drafts.append('main', 'example two', offered: true);
      expect(input.text, 'example two');
      input.text = 'example two, but mine';
      drafts.append('main', 'example three', offered: true);
      expect(input.text, 'example two, but mine\n\nexample three');
      drafts.append('main', 'example four', offered: true);
      expect(input.text, 'example two, but mine\n\nexample four');
      drafts.append('main', '   ', offered: true);
      expect(input.text, 'example two, but mine\n\nexample four');
    });

    test('a sent suggestion leaves nothing replaceable behind', () {
      final input = TextEditingController();
      final drafts = ComposerDrafts(input, 'main');
      drafts.append('main', 'same line', offered: true);
      drafts.sent('main', 'same line');
      input.text = 'same line';
      drafts.append('main', 'next', offered: true);
      expect(input.text, 'same line\n\nnext');
    });

    test('never takes away words the user wrote or restored', () {
      final input = TextEditingController();
      final drafts = ComposerDrafts(input, 'main');
      input.text = 'Please discuss tea  ';
      // Already said: nothing added, and nothing becomes replaceable.
      drafts.append('main', 'tea', offered: true);
      drafts.append('main', 'coffee', offered: true);
      expect(input.text, 'Please discuss tea  \n\ncoffee');
      // A restored message is the user's own; a suggestion goes after it.
      drafts.append('main', 'my earlier message');
      drafts.append('main', 'walk', offered: true);
      expect(
        input.text,
        'Please discuss tea  \n\ncoffee\n\nmy earlier message\n\nwalk',
      );
    });
  });

  testWidgets('new to-dos, goals and ideas go to the chat instead of a form', (
    tester,
  ) async {
    final (:life, :store) = await _local();
    final delegated = <String>[];
    await _pump(tester, store, 4, delegated);
    // The Goals page has no + key; writing one's own goal is the last card.
    expect(find.byTooltip('New goal'), findsNothing);
    await tester.ensureVisible(find.text('Write one myself'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Write one myself'));
    await tester.tap(find.text('Write one myself'));
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(delegated, hasLength(2));
    expect(delegated, everyElement(startsWith('Help me set a goal: ')));
    expect(delegated[0], isNot(delegated[1]));
    await tester.ensureVisible(find.text('Health'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Health'));
    expect(
      delegated.last,
      'I want to set a health goal: run three times a week for the next two months. Put the runs in my calendar on Monday and ask me on Sunday how many I did',
    );

    // Each direction puts a whole example goal in the chat, in Chinese too.
    await _pump(tester, store, 4, delegated, language: 'zh');
    for (final area in ['健康', '人际关系', '财务', '事业与学习', '兴趣']) {
      await tester.ensureVisible(find.text(area));
      await tester.pumpAndSettle();
      await tester.tap(find.text(area));
      await tester.pump();
      expect(delegated.last, startsWith('我想定个'));
      expect(delegated.last, isNot(endsWith('：')));
      expect(delegated.last.length, greaterThan(20));
    }

    await _pump(tester, store, 3, delegated, language: 'zh');
    await tester.tap(find.text('记个想法'));
    await tester.pump();
    expect(delegated.last, startsWith('记个想法：'));

    // To-dos start the same way, from the empty page and from the + key.
    await _pump(tester, store, 2, delegated, language: 'zh');
    final before = delegated.length;
    await tester.tap(find.text('记一件事'));
    await tester.tap(find.byTooltip('新建待办'));
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(delegated.skip(before), hasLength(2));
    expect(delegated.skip(before), everyElement(startsWith('记个待办：')));
    expect(life.life['todos'], isEmpty);
    expect(life.life['goals'], isEmpty);
    expect(life.life['ideas'], isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('editing a goal or idea asks in the chat', (tester) async {
    final (:life, :store) = await _local();
    await life.mutate({'op': 'create', 'kind': 'goal', 'title': 'Run'});
    await life.mutate({'op': 'create', 'kind': 'idea', 'title': '手冲'});
    final delegated = <String>[];
    await _pump(tester, store, 4, delegated);
    // A goal opens its details; its actions are under More.
    await tester.tap(find.text('Run'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('goal.detail.more')));
    await tester.pumpAndSettle();
    expect(find.text('Edit title'), findsNothing);
    expect(find.text('Edit notes'), findsNothing);
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(delegated.single, 'Change the goal “Run” to: ');
    // The details close so they do not cover the chat.
    expect(find.byKey(const ValueKey('goal.detail.more')), findsNothing);

    await _pump(tester, store, 3, delegated, language: 'zh');
    await tester.tap(find.text('手冲'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(delegated.last, '把想法「手冲」改成：');
    expect(life.life['ideas'][0]['version'], 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('converting an idea can be undone; a repeat leaves no undo', (
    tester,
  ) async {
    final (:life, :store) = await _local();
    await life.mutate({'op': 'create', 'kind': 'idea', 'title': 'Brew'});
    final delegated = <String>[];
    for (final (target, label, rows) in [
      ('todo', 'Convert to todo', 'todos'),
      ('goal', 'Convert to goal', 'goals'),
    ]) {
      await _pump(tester, store, 3, delegated);
      await tester.tap(find.text('Brew'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(life.life[rows], hasLength(1), reason: target);
      expect(
        find.text('Brew · ${target == 'todo' ? 'Now a todo' : 'Now a goal'}'),
        findsOneWidget,
      );
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(life.life[rows], isEmpty, reason: target);
      NovaFloatingNotice.dismiss();
      await tester.pumpAndSettle();
    }

    // Already a to-do: converting again finds it and offers nothing to undo.
    await life.mutate({
      'op': 'convert',
      'id': life.life['ideas'][0]['id'],
      'expected_version': 1,
      'target': 'todo',
    });
    await _pump(tester, store, 3, delegated);
    await tester.tap(find.text('Brew'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Convert to todo'));
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
    expect(life.life['todos'], hasLength(1));
    expect(delegated, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  test('a goal with linked work cannot be undone away', () async {
    final life = LocalLife(MemoryLifePersistence());
    await life.open();
    addTearDown(life.dispose);
    final goal = await life.mutate({
      'op': 'create',
      'kind': 'goal',
      'title': 'Ship',
    });
    await life.mutate({
      'op': 'create',
      'kind': 'todo',
      'title': 'Step',
      'goal_id': goal['id'],
    });
    await expectLater(
      life.mutate({
        'op': 'undo_create',
        'kind': 'goal',
        'id': goal['id'],
        'expected_version': 1,
      }),
      throwsStateError,
    );
    await expectLater(
      life.mutate({
        'op': 'undo_create',
        'kind': 'idea',
        'id': goal['id'],
        'expected_version': 1,
      }),
      throwsStateError,
    );
    expect(life.life['goals'], hasLength(1));
  });

  test('the on-device agent can note and read ideas', () async {
    final life = LocalLife(MemoryLifePersistence());
    await life.open();
    addTearDown(life.dispose);
    final bridge = LifeToolBridge(life);
    final created = await bridge.handle('mutate', {
      'input': {'op': 'create', 'kind': 'idea', 'title': 'Try pour-over'},
      'operation_id': 'idea-1',
    });
    await bridge.handle('mutate', {
      'input': {
        'op': 'create',
        'kind': 'idea',
        'title': 'Long one',
        'note': 'x' * 4000,
      },
      'operation_id': 'idea-long',
    });
    final ideas = (await bridge.handle('snapshot', {}))['ideas'] as List;
    // Newest first, and a long note cannot crowd out the request.
    expect(ideas.map((r) => r['title']), ['Long one', 'Try pour-over']);
    expect((ideas.first['note'] as String).length, lessThanOrEqualTo(121));
    await bridge.handle('mutate', {
      'input': {
        'op': 'update',
        'kind': 'idea',
        'id': created['id'],
        'expected_version': 1,
        'status': 'archived',
      },
      'operation_id': 'idea-2',
    });
    expect(
      ((await bridge.handle('snapshot', {}))['ideas'] as List).map(
        (r) => r['title'],
      ),
      ['Long one'],
    );
  });
}
