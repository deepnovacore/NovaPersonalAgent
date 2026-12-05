import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/ledger/replay.dart' show Json;
import 'package:nova_mobile/ledger/sync.dart';
import 'package:nova_mobile/personal/local_life.dart';

import 'support/sync_fake_hub.dart';

class _Memory implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String next) async => value = next;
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
}
