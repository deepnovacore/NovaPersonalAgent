import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/replay.dart' show Json;
import 'package:nova_mobile/sync/op_log.dart';

import '../support/sync_fake_hub.dart';

// The relay takes a `sources` snapshot from a desktop only
// (docs/specs/space-source-sync.md) and answers anything else with
// snapshot_not_allowed. Mirrors runtime/test/space-source-sync-regressions.test.ts.

/// A log whose own deletes must leave the hub, so the engine compacts it.
class _Erasing implements LogModel {
  final queue = <Json>[];
  final applied = <String>[];
  @override
  Json get state => {};
  @override
  Future<List<Json>> changes() async {
    final out = [...queue];
    queue.clear();
    return out;
  }

  @override
  Future<void> apply(List<LoggedOp> ops) async {
    applied.addAll(ops.map((o) => o.op['id'] as String));
  }

  @override
  Json snapshot() => {};
  @override
  Future<void> restore(Json snapshot) async {}
  @override
  bool erases(Json op) => op['type'] == 'delete';
  @override
  bool valid(Json op) => op['id'] is String;
}

void main() {
  test('a refused snapshot is skipped once, and the log keeps syncing', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    final model = _Erasing();
    final log = OpLog.open(
      name: 'sources',
      space: hub.space,
      model: model,
      options: OpLogOptions(
        identity: FakeIdentity('dev-old-phone', keys),
        save: (_) {},
        owner: true,
      ),
    );
    hub.refuseSnapshot.add('dev-old-phone');
    model.queue.addAll([
      {'id': 'a', 'type': 'add'},
      {'id': 'b', 'type': 'delete'},
    ]);
    await log.sync(hub.as('dev-old-phone'));
    expect(hub.refusedSnapshots, 1);
    expect(hub.snapshot, isNull);
    model.queue.addAll([
      {'id': 'c', 'type': 'add'},
      {'id': 'd', 'type': 'delete'},
    ]);
    await log.sync(hub.as('dev-old-phone'));
    await log.sync(hub.as('dev-old-phone'));
    expect(hub.refusedSnapshots, 1, reason: 'no retry storm');
    expect(model.applied, ['a', 'b', 'c', 'd']);
    expect(log.cursor, hub.lastSeq);
    expect(log.hasUnsent, isFalse);
  });
}
