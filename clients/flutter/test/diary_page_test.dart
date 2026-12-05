import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/diary_page.dart';

void main() {
  testWidgets('paragraphs of the entry being written appear one by one', (
    tester,
  ) async {
    final changes = ValueNotifier(0);
    addTearDown(changes.dispose);
    const old = DiaryEntry(
      id: 'diary:2026-11-24',
      day: '2026-11-24',
      text: '旧的一篇。',
    );
    var shown = <DiaryEntry>[old];
    var saved = <String>{old.id};
    await tester.pumpWidget(
      MaterialApp(
        home: DiaryPage(
          changes: changes,
          entries: () => shown,
          emptyText: () => '',
          writing: (entry) => !saved.contains(entry.id),
          onDelete: (_) async {},
        ),
      ),
    );
    double opacity(String id) => tester
        .widget<FadeTransition>(find.byKey(ValueKey('appear:$id')))
        .opacity
        .value;
    const id = 'diary:2026-11-25';
    final writing = find.byKey(const ValueKey('diary-writing:$id'));
    expect(opacity('${old.id}:0'), 1);
    expect(writing, findsNothing);

    void show(String text) {
      shown = [DiaryEntry(id: id, day: '2026-11-25', text: text), old];
      changes.value++;
    }

    show('上午整理了 board。');
    await tester.pump();
    expect(find.text('上午整理了 board。'), findsOneWidget);
    expect(opacity('$id:0'), lessThan(1));
    expect(writing, findsOneWidget);
    expect(find.text('还在写这一天…'), findsOneWidget);
    // The unfinished entry cannot be deleted; the saved one can, from its
    // menu.
    expect(find.byTooltip('更多'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));

    show('上午整理了 board。\n\n下午去看了电源。');
    await tester.pump();
    expect(find.text('下午去看了电源。'), findsOneWidget);
    expect(opacity('$id:1'), lessThan(1));
    expect(opacity('$id:0'), 1);
    await tester.pump(const Duration(milliseconds: 400));

    // Accepted and saved: the same paragraphs stay, without fading again.
    saved = {...saved, id};
    changes.value++;
    await tester.pump();
    expect(writing, findsNothing);
    expect(opacity('$id:0'), 1);
    expect(opacity('$id:1'), 1);
    // The newest finished day stays open; the older one folds to a line
    // and opens again on a tap.
    expect(find.byTooltip('更多'), findsOneWidget);
    expect(find.byKey(ValueKey('appear:${old.id}:0')), findsNothing);
    await tester.tap(find.text('旧的一篇。'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('更多'), findsNWidgets(2));
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    expect(find.text('删除日记'), findsOneWidget);
  });
}
