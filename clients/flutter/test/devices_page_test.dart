import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';
import 'package:nova_mobile/ui/devices_page.dart';
import 'package:nova_mobile/ui/my_overview.dart';
import 'package:nova_mobile/ui/sync_pages.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

void main() {
  for (final language in ['zh', 'en']) {
    testWidgets('a local-only Space lists this device and offers to add one '
        '($language)', (tester) async {
      final host = LifeHost(repository: LocalLife(MemoryLifePersistence()));
      addTearDown(host.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: DevicesPage(host: host, language: language),
        ),
      );
      await tester.pump();
      expect(
        find.text(language == 'zh' ? '这台设备' : 'This device'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('devices.add')), findsOneWidget);
      expect(find.byKey(const ValueKey('devices.join')), findsOneWidget);
      // Nothing about sync while all is well (board B ③).
      expect(find.textContaining('同步服务器'), findsNothing);
    });
  }

  testWidgets('skipping the recovery code asks once more', (tester) async {
    final code = newRecoveryCode();
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showRecoveryCode(context, code: code, language: 'zh'),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('保存恢复码'), findsOneWidget);
    expect(
      find.text('${code.substring(0, 4)}  ${code.substring(4, 8)}'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('recovery.skip')));
    await tester.pumpAndSettle();
    expect(find.text('跳过后不能再查看'), findsOneWidget);
    await tester.tap(find.text('回去保存'));
    await tester.pumpAndSettle();
    expect(find.text('保存恢复码'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('recovery.skip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('recovery.skip.confirm')));
    await tester.pumpAndSettle();
    expect(find.text('保存恢复码'), findsNothing);
  });

  test('recovery codes avoid look-alike letters', () {
    for (var i = 0; i < 200; i++) {
      final code = newRecoveryCode();
      expect(code, hasLength(24));
      expect(code, isNot(matches(RegExp('[01OIL]'))));
      expect(parseRecoveryCode(formatRecoveryCode(code).toLowerCase()), code);
    }
    // Codes issued before L was dropped still work.
    expect(parseRecoveryCode('LLLL-AAAA-BBBB-CCCC-DDDD-EEEE'), isNotNull);
  });

  group('the Me device card', () {
    final now = DateTime(2026, 12, 5, 12);
    MyDeviceStatus? status(
      List<String> others,
      Map<String, ({DateTime at, String? kind})> seen,
    ) => myDeviceStatusOf(
      others: others,
      seen: seen,
      label: (d) => 'name of $d',
      now: now,
    );

    test('no other member: no computer yet', () {
      final s = status(const [], const {});
      expect(s, isNotNull);
      expect(s!.name, isNull);
    });

    test('kinds not read yet: no card, not an offline computer', () {
      expect(status(const ['phone2'], const {}), isNull);
    });

    test('only phones: no computer yet', () {
      final s = status(const ['phone2'], {'phone2': (at: now, kind: 'phone')});
      expect(s!.name, isNull);
    });

    test('a member of unknown kind is not a computer', () {
      final s = status(const ['old'], {'old': (at: now, kind: null)});
      expect(s!.name, isNull);
    });

    test('the most recently seen desktop, online within five minutes', () {
      final s = status(
        const ['mac', 'imac', 'phone2'],
        {
          'mac': (
            at: now.subtract(const Duration(minutes: 2)),
            kind: 'desktop',
          ),
          'imac': (at: now.subtract(const Duration(hours: 1)), kind: 'desktop'),
          'phone2': (at: now, kind: 'phone'),
        },
      );
      expect(s!.name, 'name of mac');
      expect(s.online, isTrue);
      final later = status(
        const ['imac'],
        {'imac': (at: now.subtract(const Duration(hours: 1)), kind: 'desktop')},
      );
      expect(later!.online, isFalse);
      expect(later.lastSeen, now.subtract(const Duration(hours: 1)));
    });
  });
}
