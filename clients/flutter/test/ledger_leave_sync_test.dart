import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';

import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/ledger/replay.dart' show Json, emptyState;
import 'package:nova_mobile/ledger/sync.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/space_sync.dart' show applyPendingMerge;

import 'support/sync_fake_hub.dart';

class _Memory implements LifePersistence {
  String? value;
  final writes = <String>[];
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String next) async {
    writes.add(next);
    value = next;
  }
}

class _Shared implements LedgerSyncSetup {
  _Shared(this.device, Keyring keys, {this.capacity = 256 * 1024 * 1024})
    : identity = FakeIdentity(device, keys);
  @override
  final String device;
  final FakeIdentity identity;
  final int capacity;
  final counters = MemoryCounters();
  @override
  String get hubSpace => 'hub-1';
  @override
  SyncOptions options(void Function(Json file) save) => SyncOptions(
    identity: identity,
    counters: counters,
    save: save,
    capacity: capacity,
  );
}

class _Setup implements LedgerSyncSetup {
  _Setup(this.device) : identity = FakeIdentity(device, Keyring());
  @override
  final String device;
  final FakeIdentity identity;
  @override
  String get hubSpace => 'hub-1';
  @override
  SyncOptions options(void Function(Json file) save) =>
      SyncOptions(identity: identity, counters: MemoryCounters(), save: save);
}

Map<String, dynamic> _put(String entry, String text) => {
  'entry': entry,
  'kind': 'fact',
  'origin': 'stated',
  'content': {'text': text},
  'evidence': <dynamic>[],
};

List<String> _texts(Ledger ledger) => [
  for (final e in ledger.entries.values)
    ((e as Map)['content'] as Map)['text'] as String,
]..sort();

void main() {
  test(
    'a removed device keeps everything and writes on as a local ledger',
    () async {
      final file = _Memory();
      final synced = Ledger(
        file,
        space: 'local-1',
        syncSetup: _Setup('phoneA'),
      );
      await synced.open();
      await synced.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e1', 'tea'),
      );
      await synced.startSync();
      // Written while synced and never sent: still this device's own.
      await synced.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e2', 'coffee'),
      );
      expect(synced.syncLedger, isNotNull);

      await synced.leaveSync();
      expect(synced.syncLedger, isNull);
      expect(synced.syncSetup, isNull);
      await synced.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e3', 'juice'),
      );
      expect(_texts(synced), ['coffee', 'juice', 'tea']);
      await synced.close();

      // Opens again with no binding at all.
      final local = Ledger(file, space: 'local-1');
      await local.open();
      expect(local.available, isTrue);
      expect(_texts(local), ['coffee', 'juice', 'tea']);
      await local.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e4', 'milk'),
      );
      expect(_texts(local), ['coffee', 'juice', 'milk', 'tea']);
    },
  );
  test(
    'a sync round still running when the device leaves changes nothing',
    () async {
      final file = _Memory();
      final ledger = Ledger(
        file,
        space: 'local-1',
        syncSetup: _Setup('phoneA'),
      );
      await ledger.open();
      await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e1', 'tea'),
      );
      await ledger.startSync();
      final gate = Completer<void>();
      final round = ledger.runSync((_) => gate.future);
      await ledger.leaveSync();
      await ledger.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e2', 'juice'),
      );
      gate.complete();
      await round;
      expect(ledger.syncLedger, isNull);
      expect(_texts(ledger), ['juice', 'tea']);
      await ledger.close();

      final local = Ledger(file, space: 'local-1');
      await local.open();
      expect(local.available, isTrue);
      expect(_texts(local), ['juice', 'tea']);
    },
  );

  test('11 §10.1: a join saves this phone\'s values and its merge plan in '
      'one write', () async {
    final file = _Memory();
    final ledger = Ledger(file, space: 'local-1', syncSetup: _Setup('phoneB'));
    await ledger.open();
    await ledger.append(type: 'entry.put', by: 'user', body: _put('e1', 'tea'));
    await ledger.setLocal('mark', true);
    final plan = joinPlan(emptyState('hub-1'), ledger.state, const {});
    final before = file.writes.length;
    await ledger.startSync(join: JoinStart(plan: plan));
    expect(file.writes.length - before, 1);
    final local = (jsonDecode(file.writes.last) as Map)['local'] as Map;
    expect(local['mark'], true);
    expect(local['pending_merge'], plan.toJson());
  });

  test('11 §10.1: a joined ledger missing its merge mark takes the saved '
      'plan', () async {
    final ledger = Ledger(
      _Memory(),
      space: 'local-1',
      syncSetup: _Setup('phoneB'),
    );
    await ledger.open();
    await ledger.append(type: 'entry.put', by: 'user', body: _put('e1', 'tea'));
    final plan = joinPlan(emptyState('hub-1'), ledger.state, const {});
    await ledger.startSync(
      join: const JoinStart(
        plan: JoinPlan(merge: null, forget: [], days: []),
      ),
    );
    expect(ledger.syncLedger!.local['pending_merge'], isNull);
    await ledger.restoreJoinPlan(plan);
    expect(ledger.syncLedger!.local['pending_merge'], plan.toJson());
  });

  test('a join merge too large to write is dropped once and said, not '
      'retried every round', () async {
    final hub = FakeHub('hub-1');
    final keys = Keyring();
    final a = Ledger(
      _Memory(),
      space: 'local-a',
      syncSetup: _Shared('A', keys),
    );
    await a.open();
    await a.startSync();
    await a.runSync((engine) => engine.sync(hub.as('A')));
    final b = Ledger(
      _Memory(),
      space: 'local-b',
      syncSetup: _Shared('B', keys, capacity: 4000),
    );
    await b.open();
    await b.append(type: 'entry.put', by: 'user', body: _put('e1', 'x' * 2000));
    final plan = joinPlan(emptyState('hub-1'), b.state, const {});
    expect(mergeTooLarge('B', plan.merge!, capacity: 4000), isTrue);
    await b.startSync(join: JoinStart(plan: plan));
    await b.runSync((engine) => engine.sync(hub.as('B')));
    expect(b.syncLedger!.reachedGenesis, isTrue);
    final first = await applyPendingMerge(b);
    expect(first.wrote, isFalse);
    expect(first.dropped, 'payload_too_large');
    expect(b.syncLedger!.local['pending_merge'], isNull);
    final second = await applyPendingMerge(b);
    expect(second.dropped, isNull);
    expect(b.entries, isEmpty);
  });
}
