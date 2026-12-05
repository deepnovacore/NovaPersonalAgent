import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/memory/memory_page.dart';
import 'package:nova_mobile/ui/profile/pending_forget.dart';
import 'agent_core_test.dart' show MemoryPersistence;

void main() {
  // Opened and closed inside each test: a widget test's async work runs on
  // its fake clock, which a tearDown would wait on forever.
  late LocalMemoryStore store;
  Future<void> open() async {
    store = LocalMemoryStore(MemoryPersistence());
    await store.open();
  }

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MemoryPage(store: store, language: 'zh'),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('lists newest first, edits, adds and forgets with undo', (
    tester,
  ) async {
    await open();
    await store.addManual('住在杭州');
    await store.addManual('喜欢晨跑', kind: 'preference');
    await pump(tester);
    expect(find.text('Nova 记得的 2 件事，聊天时会参考。'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('喜欢晨跑')).dy,
      lessThan(tester.getTopLeft(find.text('住在杭州')).dy),
    );

    // Tap to reword.
    await tester.tap(find.text('住在杭州'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '住在杭州西湖区');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(find.text('住在杭州西湖区'), findsOneWidget);
    expect(store.active.map((e) => e.text), contains('住在杭州西湖区'));

    // Swipe away: gone at once, back with undo, nothing written.
    await tester.drag(find.text('喜欢晨跑'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.text('喜欢晨跑'), findsNothing);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.text('喜欢晨跑'), findsOneWidget);
    expect(store.active, hasLength(2));
    await tester.pump(const Duration(seconds: 6));
    expect(store.active, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('empty memory says how to add one', (tester) async {
    await open();
    await pump(tester);
    expect(find.textContaining('还没记住什么'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('adds the first memory from the empty page', (tester) async {
    await open();
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('memory.add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '回复尽量简短');
    await tester.pump();
    // A stray tap outside asks first; keep editing, then save.
    await tester.tapAt(const Offset(200, 60));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('回复尽量简短'), findsOneWidget);
    expect(store.active.single.text, '回复尽量简短');
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('at the limit, adding right after forgetting is not refused', (
    tester,
  ) async {
    await open();
    for (var i = 0; i < LocalMemoryStore.explicitLimit; i++) {
      await store.addManual('第 $i 件事');
    }
    await pump(tester);
    await tester.drag(find.text('第 199 件事'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('memory.add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '新的一件事');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('记忆已经满了'), findsNothing);
    expect(store.active.map((e) => e.text), contains('新的一件事'));
    expect(store.active, hasLength(LocalMemoryStore.explicitLimit));
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('leaving inside the undo window counts the forget at once', (
    tester,
  ) async {
    await open();
    await store.addManual('住在杭州');
    await store.addManual('喜欢晨跑');
    int? countAfter;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              await openMemoryPage(context, store: store, language: 'zh');
              countAfter = store.active.length;
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.drag(find.text('喜欢晨跑'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(countAfter, 1);
    await tester.pumpWidget(const SizedBox());
    await store.close();
  });

  testWidgets('a handed-in pending forget ends with the page', (
    tester,
  ) async {
    await open();
    final pending = PendingForget();
    await tester.pumpWidget(
      MaterialApp(
        home: MemoryPage(store: store, language: 'zh', pending: pending),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    // A disposed notifier refuses new listeners.
    expect(() => pending.addListener(() {}), throwsFlutterError);
    await store.close();
  });

  test('markdown export groups preferences before facts', () async {
    await open();
    final fact = await store.addManual('住在杭州');
    final pref = await store.addManual('喜欢晨跑', kind: 'preference');
    expect(
      memoryMarkdown([fact, pref], language: 'zh'),
      '# Nova 的记忆\n\n## 偏好\n\n- 喜欢晨跑\n\n## 事实\n\n- 住在杭州\n',
    );
  });
}
