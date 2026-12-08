import 'dart:async';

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

  test('writes run one after another, in the order deleted', () async {
    final order = <String>[];
    final first = Completer<void>();
    final pending = PendingDelete();
    addTearDown(pending.dispose);
    pending.delete('a', () async {
      order.add('a start');
      await first.future;
      order.add('a end');
    });
    pending.delete('b', () async => order.add('b'));
    final flushed = pending.flush();
    await Future<void>.delayed(Duration.zero);
    expect(order, ['a start'], reason: 'b waits for a');
    first.complete();
    await flushed;
    expect(order, ['a start', 'a end', 'b']);
  });

  test(
    'the same key deleted again stays hidden while the first is written',
    () async {
      final first = Completer<void>();
      final pending = PendingDelete();
      addTearDown(pending.dispose);
      pending.delete('chat', () => first.future, reveal: true);
      pending.delete('chat', () async {}, reveal: true);
      first.complete();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(pending.isHidden('chat'), isTrue);
      await pending.flush();
      expect(pending.isHidden('chat'), isFalse);
    },
  );

  testWidgets('a write before the window ends takes its undo notice away', (
    tester,
  ) async {
    final pending = PendingDelete();
    addTearDown(pending.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => pending.deleteWithUndo(
              context,
              key: 'call:1',
              commit: () async {},
              title: '已删除通话',
              language: 'zh',
            ),
            child: const Text('delete'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('delete'));
    await tester.pump();
    expect(find.text('已删除通话'), findsOneWidget);
    await pending.flush();
    await tester.pumpAndSettle();
    expect(find.text('已删除通话'), findsNothing);
  });

  test('a queued re-delete stays hidden until its own write ends', () async {
    final first = Completer<void>(), second = Completer<void>();
    final pending = PendingDelete();
    addTearDown(pending.dispose);
    pending.delete('chat', () => first.future, reveal: true);
    pending.delete('chat', () => second.future, reveal: true);
    final flushed = pending.flush();
    first.complete();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(pending.isHidden('chat'), isTrue);
    second.complete();
    await flushed;
    expect(pending.isHidden('chat'), isFalse);
  });

  testWidgets('a write in the frame the notice was shown still removes it', (
    tester,
  ) async {
    final pending = PendingDelete();
    addTearDown(pending.dispose);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    pending.deleteWithUndo(
      context,
      key: 'call:2',
      commit: () async {},
      title: '已删除通话',
      language: 'zh',
    );
    await pending.flush();
    await tester.pumpAndSettle();
    expect(find.text('已删除通话'), findsNothing);
  });
}
