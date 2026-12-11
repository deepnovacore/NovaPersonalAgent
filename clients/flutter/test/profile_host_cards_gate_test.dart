import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/owner_gate.dart';
import 'package:nova_mobile/ui/owner_gate_notice.dart';
import 'package:nova_mobile/context/profile_generation_coordinator.dart';
import 'package:nova_mobile/sync/background_owner.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

void main() {
  tearDown(BackgroundGate.reset);

  ProfileGenerationCoordinator create({
    required void Function() onHostCards,
    required void Function() onInspect,
  }) => ProfileGenerationCoordinator(
    persistence: MemoryLifePersistence(),
    autoSchedule: false,
    now: () => DateTime.utc(2026, 12, 4),
    inspect: () async {
      onInspect();
      return null;
    },
    generate: ({required savedObservationsOnly, required maxNewBatches}) async {
      fail('a gated device never starts a model round');
    },
    cancel: () {},
    failureCode: (e) => '$e',
    refreshHostCards: () async => onHostCards(),
  );

  test(
    'a device that does not own background work still refreshes host cards',
    () async {
      BackgroundGate.allows = (_) => false;
      var hostCards = 0, inspections = 0;
      final coordinator = create(
        onHostCards: () => hostCards++,
        onInspect: () => inspections++,
      );
      await coordinator.start();
      await coordinator.poll();
      expect(hostCards, 1, reason: 'zero-model host cards are never gated');
      expect(inspections, 0, reason: 'model work waits for the owner');
      coordinator.dispose();
    },
  );

  test('a failing host-card refresh does not break the gated poll', () async {
    BackgroundGate.allows = (_) => false;
    final coordinator = ProfileGenerationCoordinator(
      persistence: MemoryLifePersistence(),
      autoSchedule: false,
      inspect: () async => null,
      generate:
          ({required savedObservationsOnly, required maxNewBatches}) async {},
      cancel: () {},
      failureCode: (e) => '$e',
      refreshHostCards: () async => throw StateError('boom'),
    );
    await coordinator.start();
    await coordinator.poll();
    await coordinator.poll();
    expect(coordinator.phase, ProfileGenerationPhase.waiting);
    coordinator.dispose();
  });

  test(
    'the owner device inspects normally and leaves host cards to the run',
    () async {
      var hostCards = 0, inspections = 0;
      final coordinator = create(
        onHostCards: () => hostCards++,
        onInspect: () => inspections++,
      );
      await coordinator.start();
      await coordinator.poll();
      expect(inspections, 1);
      expect(hostCards, 0, reason: 'inspection publishes host cards itself');
      coordinator.dispose();
    },
  );

  test(
    'updating here too lets a non-owner run model rounds, on this device only',
    () async {
      BackgroundGate.allows = (_) => false;
      final disk = MemoryLifePersistence();
      final gate = OwnerGate(persistence: disk, ownerName: () => 'MacBook');
      await gate.load();
      var rounds = 0;
      final coordinator = ProfileGenerationCoordinator(
        persistence: MemoryLifePersistence(),
        autoSchedule: false,
        pauseAfterRound: true,
        inspect: () async => const ProfileGenerationSnapshot(
          scope: 's',
          complete: false,
          hasResult: false,
          covered: 0,
          total: 1,
          pendingOutput: false,
          outputBatches: 0,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              rounds++;
            },
        cancel: () {},
        failureCode: (e) => '$e',
        allowsRun: () => gate.allowsRun,
      );
      await coordinator.start();
      await coordinator.poll();
      expect(rounds, 0, reason: 'paused while another device owns the work');
      await gate.setRunHere(true);
      await coordinator.poll();
      expect(rounds, 1);
      expect(disk.value, 'on', reason: 'kept in device-local storage');
      expect(
        BackgroundGate.allows(BackgroundWork.all),
        false,
        reason: 'the Space decision itself is untouched',
      );
      final reopened = OwnerGate(persistence: disk, ownerName: () => null);
      await reopened.load();
      expect(reopened.runHere, true);
      coordinator.dispose();
    },
  );

  testWidgets(
    'the info key shows only off the owner and toggles from its bubble',
    (tester) async {
      var owns = false;
      final gate = OwnerGate(
        persistence: MemoryLifePersistence(),
        ownerName: () => 'MacBook',
        ownsHere: () => owns,
      );
      await gate.load();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(actions: [OwnerGateInfo(gate: gate)]),
          ),
        ),
      );
      Future<void> open() async {
        await tester.tap(find.byKey(OwnerGateInfo.infoKey));
        await tester.pumpAndSettle();
      }

      await open();
      expect(find.text('由 MacBook 负责更新'), findsOneWidget);
      expect(find.text('本机已暂停，省得两台设备各调一次模型'), findsOneWidget);
      await tester.tap(find.byKey(OwnerGateInfo.actionKey));
      await tester.pumpAndSettle();
      await open();
      expect(find.text('本机也在更新'), findsOneWidget);
      expect(find.text('两台设备会各自调用模型'), findsOneWidget);
      await tester.tap(find.byKey(OwnerGateInfo.actionKey));
      await tester.pumpAndSettle();
      expect(gate.runHere, isFalse);
      expect(find.byKey(OwnerGateInfo.dotKey), findsOneWidget);
      owns = true;
      gate.refresh();
      await tester.pump();
      expect(
        find.byKey(OwnerGateInfo.infoKey),
        findsNothing,
        reason: 'the owner sees nothing',
      );
    },
  );
}
