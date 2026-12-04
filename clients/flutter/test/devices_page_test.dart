import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';
import 'package:nova_mobile/ui/devices_page.dart';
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
}
