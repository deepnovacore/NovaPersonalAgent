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
  ]) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            actions: [
              OwnerGateInfo(gate: gate, derived: derived, language: language),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(OwnerGateInfo.infoKey));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.tapAt(const Offset(10, 500));
    await tester.pumpAndSettle();
  }

  testWidgets('names the owner and its update time once results arrive', (
    tester,
  ) async {
    final g = await gate(tester);
    final derived = DerivedResults();
    await show(tester, g, derived);
    expect(find.text('由 Mac 更新'), findsOneWidget);
    // Paused here: the key wears a dot and the bubble says so.
    expect(find.byKey(OwnerGateInfo.dotKey), findsOneWidget);
    expect(find.text('本机已暂停，避免重复调用模型'), findsOneWidget);
    await close(tester);

    await tester.runAsync(
      () => DerivedResultsModel(derived).apply(confirmed()),
    );
    await tester.pump();
    await tester.tap(find.byKey(OwnerGateInfo.infoKey));
    await tester.pumpAndSettle();
    final at = DateTime.parse('2026-12-10T07:10:00Z').toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final clock = '${two(at.hour)}:${two(at.minute)}';
    expect(find.text('由 Mac 更新 · $clock'), findsOneWidget);
    expect(find.text('由 Mac 更新'), findsNothing);
    // The way to update here stays.
    expect(find.text('同时在本机更新'), findsOneWidget);
    await tester.tap(find.byKey(OwnerGateInfo.actionKey));
    await tester.pumpAndSettle();
    expect(g.runHere, isTrue);
    // Updating here too: no dot, and the bubble offers to pause again.
    expect(find.byKey(OwnerGateInfo.dotKey), findsNothing);
    await tester.tap(find.byKey(OwnerGateInfo.infoKey));
    await tester.pumpAndSettle();
    expect(find.text('本机同时更新中'), findsOneWidget);
    expect(find.text('两台设备将分别调用模型'), findsOneWidget);
    expect(find.text('暂停本机更新'), findsOneWidget);
    await close(tester);

    await g.setRunHere(false);
    await show(tester, g, derived, 'en');
    expect(find.text('Updated by Mac · $clock'), findsOneWidget);
    expect(find.text('Also update on this device'), findsOneWidget);
    g.dispose();
  });

  testWidgets('another owner\'s results do not count', (tester) async {
    final g = await gate(tester);
    final derived = DerivedResults();
    await tester.runAsync(
      () => DerivedResultsModel(derived).apply(confirmed(from: 'dev-other')),
    );
    await show(tester, g, derived);
    expect(find.text('由 Mac 更新'), findsOneWidget);
    g.dispose();
  });
}
