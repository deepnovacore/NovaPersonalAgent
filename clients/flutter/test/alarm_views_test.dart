import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/apple/alarm_book.dart';
import 'package:nova_mobile/apple/apple_connector.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:nova_mobile/ui/alarm_views.dart';
import 'package:nova_mobile/ui/connectors_page.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;

class _Backend implements PermissionBackend {
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async => {
    PermissionPart.alarms: PermissionStatus.granted,
  };
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) => statuses();
}

/// The native ledger, in memory: what NovaAlarms.swift answers.
class _Alarms implements LocalAgent {
  final rows = <Map<String, String>>[];
  final calls = <(String, Map)>[];
  var _next = 0;

  /// Makes cancel fail, as when AlarmKit refuses.
  bool refuseCancel = false;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    final tool = input['tool'] as String;
    final args = Map<String, dynamic>.from(input['args'] as Map);
    calls.add((tool, args));
    switch (tool) {
      case 'list':
        return {
          'alarms': [
            for (final row in rows)
              if (args['all'] == true || row['state'] == 'scheduled') {...row},
          ],
        };
      case 'create':
        final id = 'A${_next++}';
        rows.add({
          'alarm_id': id,
          'title': args['title'],
          'fire_date': args['fire_date'],
          'state': 'scheduled',
        });
        return {'status': 'completed', 'alarm_id': id};
      case 'cancel':
        if (refuseCancel) throw PlatformException(code: 'alarm_failed');
        rows.firstWhere((r) => r['alarm_id'] == args['alarm_id'])['state'] =
            'cancelled';
        return {'status': 'completed', 'alarm_id': args['alarm_id']};
      case 'update':
        final row = rows.firstWhere((r) => r['alarm_id'] == args['alarm_id']);
        if (args['fire_date'] case final String fire) row['fire_date'] = fire;
        if (args['title'] case final String title) row['title'] = title;
        return {'status': 'completed', 'alarm_id': row['alarm_id']};
    }
    throw UnimplementedError(tool);
  }
}

final _now = DateTime(2026, 12, 10, 21, 48);

Future<(AlarmBook, _Alarms, AppleConnector)> _book() async {
  SharedPreferences.setMockInitialValues({});
  final permissions = PermissionCoordinator(
    backend: _Backend(),
    isForeground: () => true,
  );
  addTearDown(permissions.dispose);
  await permissions.refresh();
  final native = _Alarms();
  final connector = AppleConnector(
    kind: AppleConnectorKind.alarms,
    permissions: permissions,
    agent: native,
  );
  addTearDown(connector.dispose);
  await connector.connect();
  final book = AlarmBook(clock: () => _now);
  addTearDown(book.dispose);
  book.attach(connector);
  return (book, native, connector);
}

void _seed(
  _Alarms native,
  String id,
  String title,
  DateTime fire, [
  String state = 'scheduled',
]) => native.rows.add({
  'alarm_id': id,
  'title': title,
  'fire_date': isoWithOffset(fire),
  'state': state,
});

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: ListView(children: [child])),
);

void main() {
  group('words', () {
    test('countdown reads like Clock', () {
      expect(
        alarmCountdown(
          _now.add(const Duration(hours: 9, minutes: 12)),
          _now,
          'zh',
        ),
        '9 小时 12 分后',
      );
      expect(
        alarmCountdown(_now.add(const Duration(minutes: 5)), _now, 'zh'),
        '5 分钟后',
      );
      expect(
        alarmCountdown(_now.add(const Duration(days: 2, hours: 3)), _now, 'en'),
        'in 2 d 3 h',
      );
      expect(alarmClock(DateTime(2026, 12, 11, 7)), '7:00');
      expect(alarmDay(DateTime(2026, 12, 11, 7), _now, 'zh'), '明天');
      expect(alarmDay(DateTime(2026, 12, 14, 8), _now, 'zh'), '12月14日 周一');
    });

    test('times go out with their offset', () {
      final text = isoWithOffset(DateTime(2026, 12, 11, 7));
      expect(text, startsWith('2026-12-11T07:00:00'));
      expect(
        DateTime.parse(text).isAtSameMomentAs(DateTime(2026, 12, 11, 7)),
        isTrue,
      );
    });
  });

  group('AlarmBook', () {
    test(
      'reads every alarm with its state; upcoming is soonest first',
      () async {
        final (book, native, _) = await _book();
        _seed(native, 'B', '吃药', DateTime(2026, 12, 14, 8, 30));
        _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
        _seed(native, 'C', '旧的', DateTime(2026, 12, 10, 7), 'done');
        await book.refresh();
        expect(native.calls.last.$2, {'all': true});
        expect([for (final a in book.upcoming) a.id], ['A', 'B']);
        expect(book.byId('C')!.state, AlarmState.done);
      },
    );

    test('moves in place, deletes, and undo sets it again', () async {
      final (book, native, _) = await _book();
      _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
      await book.refresh();
      expect(
        await book.update('A', fire: DateTime(2026, 12, 11, 7, 30)),
        isNull,
      );
      expect(book.byId('A')!.fire, DateTime(2026, 12, 11, 7, 30));
      final update = native.calls.firstWhere((c) => c.$1 == 'update').$2;
      expect(update['operation_id'], matches(RegExp(r'^[\w-]{8,80}$')));
      expect(update.containsKey('title'), isFalse);

      final alarm = book.byId('A')!;
      expect(await book.cancel('A'), isNull);
      expect(book.upcoming, isEmpty);
      expect(await book.restore(alarm), isNull);
      expect(book.upcoming.single.title, '起床');
      expect(book.upcoming.single.fire, DateTime(2026, 12, 11, 7, 30));
    });

    test('a delete hides the alarm before the phone answers', () async {
      final (book, native, _) = await _book();
      _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
      await book.refresh();
      final pending = book.cancel('A');
      expect(book.upcoming, isEmpty);
      expect(book.deletes('A'), 1);
      expect(await pending, isNull);
    });

    test('a disconnected connector shows no alarms', () async {
      final (book, native, connector) = await _book();
      _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
      await book.refresh();
      expect(book.upcoming, hasLength(1));
      await connector.disconnect();
      await book.refresh();
      expect(book.all, isEmpty);
    });
  });

  group('chat card', () {
    testWidgets('time first, countdown in orange, Adjust; deleted greys out', (
      tester,
    ) async {
      final (book, native, _) =
          await tester.runAsync(_book) ?? (throw StateError('no book'));
      _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
      await tester.runAsync(book.refresh);
      await tester.pumpWidget(
        _host(
          AlarmChatCard(
            alarmId: 'A',
            title: '起床',
            fire: DateTime(2026, 12, 11, 7),
            language: 'zh',
            book: book,
          ),
        ),
      );
      expect(find.text('7:00'), findsOneWidget);
      expect(
        find.textContaining('起床 · 明天 · 9 小时 12 分后', findRichText: true),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('alarm.card.glyph')), findsOneWidget);
      expect(find.byKey(const ValueKey('alarm.card.adjust')), findsOneWidget);

      await tester.runAsync(() => book.cancel('A'));
      await tester.pump();
      // It greys and strikes through in place.
      await tester.pump(NovaMotion.base);
      expect(find.textContaining('已删除', findRichText: true), findsOneWidget);
      expect(find.byKey(const ValueKey('alarm.card.adjust')), findsNothing);
      final time = DefaultTextStyle.of(tester.element(find.text('7:00')));
      expect(time.style.decoration, TextDecoration.lineThrough);
    });

    testWidgets('an alarm whose time passed says it rang', (tester) async {
      final (book, _, _) =
          await tester.runAsync(_book) ?? (throw StateError('no book'));
      await tester.pumpWidget(
        _host(
          AlarmChatCard(
            alarmId: 'gone',
            title: '午睡',
            fire: DateTime(2026, 12, 10, 14),
            language: 'zh',
            book: book,
          ),
        ),
      );
      expect(
        find.textContaining('午睡 · 已响过', findRichText: true),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('alarm.card.adjust')), findsNothing);
    });
  });

  group('朝暮', () {
    testWidgets('nothing at all without alarms', (tester) async {
      final (book, _, _) =
          await tester.runAsync(_book) ?? (throw StateError('no book'));
      await tester.pumpWidget(
        _host(TimelineAlarms(language: 'zh', book: book)),
      );
      expect(find.byKey(const ValueKey('timeline-alarms')), findsNothing);
    });

    testWidgets('alarms by day; swipe deletes with Undo', (tester) async {
      final (book, native, _) =
          await tester.runAsync(_book) ?? (throw StateError('no book'));
      _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
      _seed(native, 'B', '吃药', DateTime(2026, 12, 14, 8, 30));
      await tester.runAsync(book.refresh);
      await tester.pumpWidget(
        _host(TimelineAlarms(language: 'zh', book: book)),
      );
      expect(find.text('明天 · 12月11日 周五'), findsOneWidget);
      expect(find.text('12月14日 周一'), findsOneWidget);
      expect(find.text('起床'), findsOneWidget);

      await tester.drag(
        find.byKey(const ValueKey('alarm.row.A')),
        const Offset(-500, 0),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(native.rows.first['state'], 'cancelled');
      expect(find.text('已删除 7:00「起床」'), findsOneWidget);
      expect(find.text('起床'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('alarm.undo')));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(native.rows.last['title'], '起床');
      expect(find.text('起床'), findsOneWidget);
      NovaFloatingNotice.dismissIf(null);
    });

    testWidgets('tap opens the sheet; Cancel drops a change', (tester) async {
      final (book, native, _) =
          await tester.runAsync(_book) ?? (throw StateError('no book'));
      _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
      await tester.runAsync(book.refresh);
      await tester.pumpWidget(
        _host(TimelineAlarms(language: 'zh', book: book)),
      );
      await tester.tap(find.byKey(const ValueKey('alarm.row.A')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('alarm.sheet')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('alarm.sheet.name')),
        '早起',
      );
      await tester.tap(find.byKey(const ValueKey('alarm.sheet.cancel')));
      await tester.pumpAndSettle();
      expect(native.calls.where((c) => c.$1 == 'update'), isEmpty);

      await tester.tap(find.byKey(const ValueKey('alarm.row.A')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('alarm.sheet.name')),
        '早起',
      );
      await tester.tap(find.byKey(const ValueKey('alarm.sheet.done')));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      final update = native.calls.singleWhere((c) => c.$1 == 'update').$2;
      expect(update['title'], '早起');
      expect(update.containsKey('fire_date'), isFalse);
      expect(find.text('早起'), findsOneWidget);
    });
  });

  group('Alarms page', () {
    testWidgets('empty state says how to set one', (tester) async {
      final (book, _, _) =
          await tester.runAsync(_book) ?? (throw StateError('no book'));
      await tester.pumpWidget(
        MaterialApp(
          home: AlarmsPage(language: 'zh', book: book),
        ),
      );
      expect(find.text('没有待响的闹钟'), findsOneWidget);
      expect(find.textContaining('明早 7 点叫我'), findsOneWidget);
    });

    testWidgets('only the soonest shows its countdown; disconnect is here', (
      tester,
    ) async {
      final (book, native, _) =
          await tester.runAsync(_book) ?? (throw StateError('no book'));
      _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
      _seed(native, 'B', '吃药', DateTime(2026, 12, 14, 8, 30));
      await tester.runAsync(book.refresh);
      var disconnected = false;
      await tester.pumpWidget(
        MaterialApp(
          home: AlarmsPage(
            language: 'zh',
            book: book,
            onDisconnect: () => disconnected = true,
          ),
        ),
      );
      expect(find.textContaining('后', findRichText: true), findsOneWidget);
      expect(find.textContaining('时钟', findRichText: true), findsOneWidget);
      // Each row deletes with one small key; no chevrons.
      expect(find.byKey(const ValueKey('alarm.row.delete.A')), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.chevron_right), findsNothing);
      // Disconnect is a key in the bar that asks once.
      await tester.tap(find.byKey(const ValueKey('alarms.disconnect')));
      await tester.pumpAndSettle();
      expect(disconnected, isFalse);
      expect(find.textContaining('已设的闹钟照常会响'), findsOneWidget);
      await tester.tap(find.text('断开闹钟'));
      await tester.pumpAndSettle();
      expect(disconnected, isTrue);
    });
  });

  testWidgets('connected Alarms row: 「N 个待响」 and opens the alarms', (
    tester,
  ) async {
    final (book, native, connector) =
        await tester.runAsync(_book) ?? (throw StateError('no book'));
    _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
    await tester.runAsync(book.refresh);
    var opened = 0;
    final permissions = PermissionCoordinator(
      backend: _Backend(),
      isForeground: () => true,
    );
    addTearDown(permissions.dispose);
    await tester.runAsync(permissions.refresh);
    final items = systemConnectorItems(
      permissions,
      language: 'zh',
      apple: {AppleConnectorKind.alarms: connector},
      alarms: book,
      onOpenAlarms: () => opened++,
    );
    final row = items.singleWhere((i) => i.id == 'alarms');
    expect(row.detail, '1 个待响');
    expect(row.end, isNull);
    row.onTap!();
    expect(opened, 1);
  });

  testWidgets('a refused swipe-delete puts the row back', (tester) async {
    final (book, native, _) =
        await tester.runAsync(_book) ?? (throw StateError('no book'));
    _seed(native, 'A', '起床', DateTime(2026, 12, 11, 7));
    await tester.runAsync(book.refresh);
    native.refuseCancel = true;
    await tester.pumpWidget(_host(TimelineAlarms(language: 'zh', book: book)));
    await tester.drag(
      find.byKey(const ValueKey('alarm.row.A')),
      const Offset(-500, 0),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text('没能删除闹钟'), findsOneWidget);
    expect(find.text('起床'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the alarm card shows under its reply with steps hidden', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    final fire = isoWithOffset(DateTime.now().add(const Duration(hours: 9)));
    for (final message in <Map<String, dynamic>>[
      {'role': 'user', 'content': '明早叫我起床'},
      {
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {
            'id': 'call1',
            'function': {
              'name': 'alarms_create',
              'arguments': jsonEncode({
                'title': '起床',
                'fire_date': fire,
                'operation_id': 'op-12345678',
              }),
            },
          },
        ],
      },
      {
        'role': 'tool',
        'tool_call_id': 'call1',
        'tool_name': 'alarms_create',
        'content': jsonEncode({
          'status': 'completed',
          'data': {
            'available': true,
            'status': 'completed',
            'alarm_id': 'A1',
            'fire_date': fire,
          },
        }),
      },
      {'role': 'assistant', 'content': '设好了。', 'tool_calls': []},
    ]) {
      await store.append(id, message);
    }
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: id,
            showProcess: false,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('alarm.card.A1')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('alarm.card.A1'))).width,
      lessThan(tester.getSize(find.byType(ListView).first).width * .85),
    );
    expect(find.textContaining('设好了', findRichText: true), findsOneWidget);
  });
}
