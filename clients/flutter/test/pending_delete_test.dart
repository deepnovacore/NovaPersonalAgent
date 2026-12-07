import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:nova_mobile/ui/pending_delete.dart';

void main() {
  testWidgets('a delete is written when the app goes to the background', (
    tester,
  ) async {
    var written = 0;
    final pending = PendingDelete();
    addTearDown(pending.dispose);
    pending.delete('a', () async => written++);
    expect(pending.isHidden('a'), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(written, 0, reason: 'inactive is a passing state, not leaving');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(written, 1);
    expect(pending.pending, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('the undo notice lasts the window and takes the delete back', (
    tester,
  ) async {
    var written = 0;
    final pending = PendingDelete();
    addTearDown(pending.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => pending.deleteWithUndo(
              context,
              key: 'diary:1',
              commit: () async => written++,
              title: '已删除日记',
              language: 'zh',
            ),
            child: const Text('delete'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('delete'));
    await tester.pump();
    expect(find.text('已删除日记'), findsOneWidget);
    expect(pending.isHidden('diary:1'), isTrue);
    await tester.tap(find.byKey(NovaFloatingNotice.actionKey));
    await tester.pumpAndSettle();
    expect(pending.isHidden('diary:1'), isFalse);
    await tester.pump(PendingDelete.defaultWindow);
    expect(written, 0);
  });

  testWidgets('without undo the delete is written after six seconds', (
    tester,
  ) async {
    var written = 0;
    final pending = PendingDelete();
    addTearDown(pending.dispose);
    pending.delete('a', () async => written++);
    await tester.pump(const Duration(seconds: 5));
    expect(written, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(written, 1);
    expect(pending.isHidden('a'), isTrue);
  });
}
