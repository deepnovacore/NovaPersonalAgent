import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/owner_gate.dart';
import 'package:nova_mobile/sync/derived_log.dart';
import 'package:nova_mobile/ui/owner_gate_notice.dart';

import 'local_life_test.dart' show MemoryLifePersistence;
import 'sync/derived_log_test.dart' show confirmed, publisher;

// D14 with space-source-sync §3.3: once the owner's results are here, the
// notice says who updated them and when, and still offers to update here.

void main() {
  Future<OwnerGate> gate(WidgetTester tester) async {
    final gate = OwnerGate(
      persistence: MemoryLifePersistence(),
      ownerName: () => 'Mac',
      ownerDevice: () => publisher,
      ownsHere: () => false,
    );
    await tester.runAsync(gate.load);
    return gate;
  }

  Future<void> show(
    WidgetTester tester,
    OwnerGate gate,
    DerivedResults derived, [
    String language = 'zh',
  ]) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: OwnerGateNotice(gate: gate, derived: derived, language: language),
      ),
    ),
  );

  testWidgets('names the owner and its update time once results arrive', (
    tester,
  ) async {
    final g = await gate(tester);
    final derived = DerivedResults();
    await show(tester, g, derived);
    expect(find.text('由 Mac 负责更新'), findsOneWidget);

    await tester.runAsync(
      () => DerivedResultsModel(derived).apply(confirmed()),
    );
    await tester.pump();
    final at = DateTime.parse('2026-12-10T07:10:00Z').toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final clock = '${two(at.hour)}:${two(at.minute)}';
    expect(find.text('由 Mac 更新 · $clock'), findsOneWidget);
    expect(find.text('由 Mac 负责更新'), findsNothing);
    // The way to update here stays.
    expect(find.text('在本机也更新'), findsOneWidget);
    await tester.tap(find.byKey(OwnerGateNotice.actionKey));
    await tester.pump();
    expect(g.runHere, isTrue);
    expect(find.text('本机也在更新'), findsOneWidget);

    await show(tester, g, derived, 'en');
    await g.setRunHere(false);
    await tester.pump();
    expect(find.text('Updated by Mac · $clock'), findsOneWidget);
    g.dispose();
  });

  testWidgets('another owner\'s results do not count', (tester) async {
    final g = await gate(tester);
    final derived = DerivedResults();
    await tester.runAsync(
      () => DerivedResultsModel(derived).apply(confirmed(from: 'dev-other')),
    );
    await show(tester, g, derived);
    expect(find.text('由 Mac 负责更新'), findsOneWidget);
    g.dispose();
  });
}
