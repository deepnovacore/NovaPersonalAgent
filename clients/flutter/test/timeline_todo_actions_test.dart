import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/ui/timeline_page.dart';

/// A store whose commands are recorded and answered at once.
(PersonalStore, List<Map<String, dynamic>>) _recording() {
  final calls = <Map<String, dynamic>>[];
  late PersonalStore store;
  store = PersonalStore(
    send: (frame) {
      final params = Map<String, dynamic>.from(frame['params'] as Map);
      calls.add({'method': frame['method'], ...params});
      scheduleMicrotask(
        () => store.receive({
          'type': 'personal.result',
          'request_id': frame['request_id'],
          'ok': true,
          'data': {'version': ((params['expected_version'] as int?) ?? 1) + 1},
        }),
      );
      return true;
    },
  );
  return (store, calls);
}

void main() {
  Future<List<Map<String, dynamic>>> pump(
    WidgetTester tester,
    Map<String, dynamic> todo,
  ) async {
    final (store, calls) = _recording();
    store
      ..setConnected(true)
      ..receive({
        'type': 'personal.state',
        'revision': 1,
        'life': {
          'todos': [todo],
        },
      });
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          body: TimelinePage(
            store: store,
            language: 'zh',
            now: DateTime(2026, 10, 17, 9),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(ValueKey('todo-card-${todo['id']}')));
    await tester.pumpAndSettle();
    return calls;
  }

  final todo = {
    'id': 't1',
    'kind': 'todo',
    'version': 3,
    'title': '交报销单',
    'due': '2026-10-16',
    'status': 'open',
  };

  testWidgets('a todo is marked done from its sheet', (tester) async {
    final calls = await pump(tester, todo);
    await tester.tap(find.byKey(const ValueKey('todo-done-t1')));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c['method'] == 'life.mutate').single, {
      'method': 'life.mutate',
      'op': 'update',
      'kind': 'todo',
      'id': 't1',
      'expected_version': 3,
      'status': 'done',
    });
    expect(find.text('已完成 · 交报销单'), findsOneWidget);
  });

  testWidgets('rescheduling moves the day and keeps the reminder time', (
    tester,
  ) async {
    final remind = DateTime(2026, 10, 16, 18, 30);
    final calls = await pump(tester, {
      ...todo,
      'remind_at': remind.toUtc().toIso8601String(),
    });
    await tester.tap(find.byKey(const ValueKey('todo-reschedule-t1')));
    await tester.pumpAndSettle();
    expect(find.text('改到哪天？'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('todo-day-tomorrow')));
    await tester.pumpAndSettle();
    final call = calls.where((c) => c['method'] == 'life.mutate').single;
    expect(call['due'], '2026-10-18');
    final moved = DateTime.parse(call['remind_at'] as String).toLocal();
    expect(
      [moved.year, moved.month, moved.day, moved.hour, moved.minute],
      [2026, 10, 18, 18, 30],
    );
  });

  testWidgets('a done todo offers neither action', (tester) async {
    await pump(tester, {...todo, 'status': 'done'});
    expect(find.byKey(const ValueKey('todo-done-t1')), findsNothing);
    expect(find.byKey(const ValueKey('todo-reschedule-t1')), findsNothing);
  });
}
