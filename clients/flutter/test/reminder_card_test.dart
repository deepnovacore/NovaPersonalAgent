import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:nova_mobile/agent_core/schedule_wake.dart';
import 'package:nova_mobile/conversation/reminder_card.dart';

void main() {
  final at = DateTime.now().add(const Duration(days: 1));
  final remindAt = '${at.toUtc().toIso8601String().split('.').first}Z';

  Future<List<Map<String, dynamic>>> pump(
    WidgetTester tester, {
    required Map<String, dynamic> Function() snapshot,
    ReminderReadiness? readiness,
    void Function()? opened,
  }) async {
    final writes = <Map<String, dynamic>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReminderCard(
            todoId: 't1',
            title: '交周报',
            remindAt: remindAt,
            snapshot: snapshot,
            mutate: (input, {required operationId}) async {
              writes.add(input);
              return {'id': 't1', 'version': 2};
            },
            language: 'zh',
            readiness: () async => readiness,
            openSettings: () async => opened?.call(),
          ),
        ),
      ),
    );
    await tester.pump();
    return writes;
  }

  Map<String, dynamic> life(Map<String, dynamic>? row) => {
    'todos': [?row],
    'ideas': [],
    'goals': [],
  };

  testWidgets('a fresh reminder shows its time; Undo takes the todo back', (
    tester,
  ) async {
    final row = {
      'id': 't1',
      'title': '交周报',
      'status': 'open',
      'version': 1,
      'remind_at': remindAt,
    };
    final writes = await pump(tester, snapshot: () => life(row));
    expect(find.text('交周报'), findsOneWidget);
    expect(find.textContaining('明天'), findsOneWidget);
    expect(find.byKey(const ValueKey('reminder.card.settings')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('reminder.card.undo')));
    await tester.pump();
    expect(writes.single, {
      'op': 'undo_create',
      'kind': 'todo',
      'id': 't1',
      'expected_version': 1,
    });
  });

  testWidgets('an edited todo keeps itself; only its reminder goes', (
    tester,
  ) async {
    final row = {
      'id': 't1',
      'title': '交周报',
      'status': 'open',
      'version': 3,
      'remind_at': remindAt,
    };
    final writes = await pump(tester, snapshot: () => life(row));
    await tester.tap(find.byKey(const ValueKey('reminder.card.undo')));
    await tester.pump();
    expect(find.text('取消提醒'), findsOneWidget);
    expect(writes.single['remind_at'], isNull);
    expect(writes.single.containsKey('remind_at'), isTrue);
    expect(writes.single.containsKey('status'), isFalse);
    expect(writes.single['expected_version'], 3);
  });

  testWidgets('notifications off: one line with the way to turn them on', (
    tester,
  ) async {
    var opened = 0;
    final row = {
      'id': 't1',
      'title': '交周报',
      'status': 'open',
      'version': 1,
      'remind_at': remindAt,
    };
    await pump(
      tester,
      snapshot: () => life(row),
      readiness: (notifications: 'denied', exact: true),
      opened: () => opened++,
    );
    expect(find.text('通知关着，到点不会响'), findsOneWidget);
    // The line opens in once the phone's settings are read.
    await tester.pump(NovaMotion.base);
    await tester.tap(find.byKey(const ValueKey('reminder.card.settings')));
    expect(opened, 1);
  });

  testWidgets('a todo already taken back says so, with nothing to press', (
    tester,
  ) async {
    await pump(tester, snapshot: () => life(null));
    expect(find.text('已撤销'), findsOneWidget);
    expect(find.byKey(const ValueKey('reminder.card.undo')), findsNothing);
  });
}
