import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/primitives.dart' show canonical;
import 'package:nova_mobile/ledger/replay.dart' show Json, emptyCheckpoint;
import 'package:nova_mobile/ledger/sync.dart';

import 'support/sync_fake_hub.dart';

// 11-sync-spec.md: the Dart engine against an in-process hub. The shared
// scenarios are the ones runtime/test/ledger-sync.test.ts runs.

const _space = 's1';

class _Device {
  _Device(this.name, this.hub, this.identity);
  final String name;
  final Hub hub;
  final FakeIdentity identity;
  var counters = MemoryCounters();
  late SyncLedger ledger;
  Json? saved;

  /// Text this device erased: no later save of its file may contain it.
  final forbidden = <String>{};
  final leaks = <String>[];

  /// The cursor of every save, in order.
  final cursors = <int>[];

  void sink(Json file) {
    saved = file;
    cursors.add(file['cursor'] as int);
    if (forbidden.isEmpty) return;
    final text = reveal(file);
    for (final secret in forbidden) {
      if (text.contains(secret)) leaks.add(secret);
    }
  }
}

_Device _make(
  FakeHub hub,
  Keyring keys,
  String name,
  String mode, {
  bool owner = false,
  int? snapshotEvery,
  int? foldAt,
  int? snapshotBytes,
  int? capacity,
}) {
  final device = _Device(name, hub.as(name), FakeIdentity(name, keys));
  final build = mode == 'create' ? SyncLedger.create : SyncLedger.join;
  device.ledger = build(
    _space,
    SyncOptions(
      identity: device.identity,
      counters: device.counters,
      save: device.sink,
      maxEntryBytes: hub.maxEntryBytes,
      owner: owner,
      snapshotEvery: snapshotEvery ?? 512,
      foldAt: foldAt ?? 128,
      snapshotBytes: snapshotBytes ?? 1024 * 1024,
      capacity: capacity ?? 256 * 1024 * 1024,
    ),
  );
  return device;
}

void _reopen(_Device device, FakeHub hub, Json file) {
  device.ledger = SyncLedger.open(
    file,
    SyncOptions(
      identity: device.identity,
      counters: device.counters,
      save: device.sink,
      maxEntryBytes: hub.maxEntryBytes,
    ),
  );
}

Future<void> _trySync(_Device device) async {
  try {
    await device.ledger.sync(device.hub);
  } on NetworkError {
    // Unreachable this round.
  }
}

Future<void> _settle(List<_Device> devices, int rounds) async {
  for (var round = 0; round < rounds; round += 1) {
    for (final device in devices) {
      await _trySync(device);
    }
  }
}

String _strip(Json state) => canonical({...state, 'dropped': 0});

// ---- shared scenarios ----

Future<Map<String, Object?>> _runScenario(Json scenario) async {
  final hubOptions = (scenario['hub'] as Json?) ?? const {};
  final hub = FakeHub(
    _space,
    quota: (hubOptions['quota'] as int?) ?? 256 * 1024 * 1024,
    grace: (hubOptions['grace'] as int?) ?? 1024 * 1024,
    maxEntryBytes: (hubOptions['maxEntryBytes'] as int?) ?? 64 * 1024,
  );
  final keys = Keyring();
  final devices = <String, _Device>{};
  void make(String name, String mode, Json? options) {
    devices[name] = _make(
      hub,
      keys,
      name,
      mode,
      owner: options?['owner'] == true,
      snapshotEvery: options?['snapshotEvery'] as int?,
      foldAt: options?['foldAt'] as int?,
    );
  }

  final creator = scenario['creator'] as Json;
  make(creator['dev'] as String, 'create', creator['options'] as Json?);
  for (final step in (scenario['steps'] as List).cast<Json>()) {
    final dev = step['dev'] as String?;
    switch (step['do']) {
      case 'write':
        final op = step['op'] as Json;
        devices[dev]!.ledger.write(
          by: op['by'] as String,
          type: op['type'] as String,
          body: op['body'],
          at: op['at'] as String,
        );
      case 'sync':
        await _trySync(devices[dev]!);
      case 'settle':
        await _settle(devices.values.toList(), step['rounds'] as int);
      case 'offline':
        step['on'] == true ? hub.offline.add(dev!) : hub.offline.remove(dev);
      case 'dropAck':
        hub.dropAck.add(dev!);
      case 'join':
        make(dev!, 'join', step['options'] as Json?);
      case 'disable':
        devices[dev]!.ledger.disable();
      case 'epoch':
        keys.epoch += 1;
        for (final name in (step['grant'] as List).cast<String>()) {
          keys.grant(name, keys.epoch);
        }
      case 'grant':
        keys.grant(dev!, keys.epoch);
      default:
        fail('unknown step ${step['do']}');
    }
  }
  final first = devices[creator['dev']]!;
  final state = _strip(first.ledger.state());
  for (final device in devices.values) {
    expect(
      _strip(device.ledger.state()),
      state,
      reason: '${device.name} diverged',
    );
  }
  return {
    'state': state,
    'genesis': {
      for (final d in devices.values)
        d.name: (d.saved?['genesis'] as Json?)?['state'] ?? 'none',
    },
    'files': {for (final d in devices.values) d.name: reveal(d.saved)},
    'pending': {
      for (final d in devices.values)
        d.name: (d.ledger.snapshotFile()['pending'] as List).length,
    },
    'hub': hub.plaintext(),
  };
}

// ---- helpers for the property test ----

var _clock = 0;
String _at() => DateTime.utc(
  2026,
  12,
  2,
  8,
).add(Duration(seconds: _clock += 1)).toIso8601String();

Json _put(String entry, String text, {String by = 'user', String? base}) => {
  'by': by,
  'type': 'entry.put',
  'body': {
    'entry': entry,
    'kind': 'fact',
    'origin': by == 'user' ? 'stated' : 'inferred',
    'content': {'text': text},
    'evidence': [
      {'ref': 'local:chat:c1:$entry', 'quote': text},
    ],
    'base': ?base,
  },
};

Json _forget(String entry) => {
  'by': 'user',
  'type': 'entry.forget',
  'body': {'entry': entry},
};

Json _todo(String request, String title) => {
  'by': 'user',
  'type': 'life.apply',
  'body': {
    'request': request,
    'input': {'op': 'create', 'kind': 'todo', 'title': title},
  },
};

Json _write(_Device device, Json draft, [List<String>? written]) {
  final op = device.ledger.write(
    by: draft['by'] as String,
    type: draft['type'] as String,
    body: draft['body'],
    at: _at(),
  );
  written?.add(op['id'] as String);
  return op;
}

/// Ids in the formal log a file covers: its checkpoint's `seen` plus
/// `confirmed`.
Set<String> _landed(Json file) {
  final ids = {
    for (final op in file['confirmed'] as List) (op as Json)['id'] as String,
  };
  final seen = (file['checkpoint'] as Json)['seen'] as Json;
  for (final entry in seen.entries) {
    for (final range in entry.value as List) {
      for (var n = range[0] as int; n <= (range[1] as int); n += 1) {
        ids.add('${entry.key}:$n');
      }
    }
  }
  return ids;
}

/// A hub wrapper overriding single calls, for fault injection.
class _Hub implements Hub {
  _Hub(
    this.inner, {
    this.onAppend,
    this.onDelete,
    this.onRead,
    this.onSnapshot,
  });
  final Hub inner;
  final Future<Json?> Function()? onSnapshot;
  final Future<AppendResult> Function(Json entry)? onAppend;
  final Future<HubPage?> Function(int after, int limit)? onRead;
  final Future<String> Function(int expect)? onDelete;

  @override
  Future<AppendResult> append(Json entry) =>
      onAppend == null ? inner.append(entry) : onAppend!(entry);
  @override
  Future<HubPage?> read(int after, int limit) =>
      onRead == null ? inner.read(after, limit) : onRead!(after, limit);
  @override
  Future<HubStatus> status() => inner.status();
  @override
  Future<Json?> getSnapshot() =>
      onSnapshot == null ? inner.getSnapshot() : onSnapshot!();
  @override
  Future<String> putSnapshot(Json snapshot, int compactThrough) =>
      inner.putSnapshot(snapshot, compactThrough);
  @override
  Future<String> deleteSpace(int expectLastSeq) => onDelete == null
      ? inner.deleteSpace(expectLastSeq)
      : onDelete!(expectLastSeq);
}

/// Appends after the first [ok] ones fail like a dropped connection.
Hub _failAfter(Hub hub, int ok) {
  var left = ok;
  return _Hub(
    hub,
    onAppend: (entry) async {
      if (left <= 0) throw const NetworkError('offline');
      left -= 1;
      return hub.append(entry);
    },
  );
}

/// The device's hub, with the first read held until `release` completes.
({Hub hub, Completer<void> release}) _holdFirstRead(Hub hub) {
  final release = Completer<void>();
  var first = true;
  return (
    hub: _Hub(
      hub,
      onRead: (after, limit) async {
        final page = await hub.read(after, limit);
        if (first) {
          first = false;
          await release.future;
        }
        return page;
      },
    ),
    release: release,
  );
}

Future<void> _tick() => Future<void>.delayed(Duration.zero);

Future<void> _quiet(Future<void> round) async {
  try {
    await round;
  } on NetworkError {
    // expected
  }
}

Json _seal(FakeIdentity identity, String id, Json plain) {
  final entry = <String, dynamic>{
    'v': 1,
    'space': _space,
    'id': id,
    'from': identity.device,
    'epoch': 1,
    'body': '',
  };
  entry['body'] = identity.seal(
    1,
    '$_space|${identity.device}|1|$id',
    jsonEncode(plain),
  );
  return {...entry, 'sig': identity.sign(entry)};
}

Future<({FakeHub hub, Keyring keys, _Device a, _Device b})> _twoDevices({
  int maxEntryBytes = 64 * 1024,
  int? quota,
  int? grace,
  bool owner = false,
  int? snapshotEvery,
}) async {
  final hub = FakeHub(
    _space,
    maxEntryBytes: maxEntryBytes,
    quota: quota ?? 256 * 1024 * 1024,
    grace: grace ?? 1024 * 1024,
  );
  final keys = Keyring();
  final a = _make(
    hub,
    keys,
    'A',
    'create',
    owner: owner,
    snapshotEvery: snapshotEvery,
  );
  await a.ledger.sync(a.hub);
  final b = _make(hub, keys, 'B', 'join', snapshotEvery: snapshotEvery);
  await _settle([a, b], 3);
  return (hub: hub, keys: keys, a: a, b: b);
}

void _converged(List<_Device> devices) {
  final state = _strip(devices.first.ledger.state());
  for (final device in devices) {
    expect(_strip(device.ledger.state()), state, reason: device.name);
    expect(device.ledger.snapshotFile()['pending'], isEmpty);
  }
}

Json _entryOf(_Device device, String id) =>
    (device.ledger.state()['entries'] as Json)[id] as Json;

List<Object?> _todos(_Device device) =>
    (device.ledger.state()['life'] as Json)['todos'] as List;

/// xorshift32, the same generator as the TS property test.
double Function() _rng(int seed) {
  var x = seed & 0xffffffff;
  return () {
    x ^= (x << 13) & 0xffffffff;
    x ^= x >> 17;
    x ^= (x << 5) & 0xffffffff;
    return x / 4294967296;
  };
}

void main() {
  test('shared sync scenarios end in their expected state', () async {
    final file = File(
      '../../tests/fixtures/personal-agent/v1/contract/sync/scenarios.json',
    );
    final scenarios =
        ((jsonDecode(file.readAsStringSync()) as Json)['scenarios'] as List)
            .cast<Json>();
    expect(scenarios.length, greaterThanOrEqualTo(10));
    for (final scenario in scenarios) {
      final name = scenario['name'] as String;
      final out = await _runScenario(scenario);
      final expected = scenario['expect'] as Json;
      expect(
        out['state'],
        canonical({...(expected['state'] as Json), 'dropped': 0}),
        reason: name,
      );
      expect(out['genesis'], expected['genesis'], reason: name);
      for (final pending in (out['pending'] as Map).values) {
        expect(pending, 0, reason: name);
      }
      for (final text in (out['files'] as Map).values) {
        expect(text, isNot(contains('SECRET')), reason: name);
      }
      expect(out['hub'], isNot(contains('SECRET')), reason: name);
    }
  });

  test(
    'random offline writes, lost acks and reorderings converge',
    () async {
      final seeds =
          int.tryParse(Platform.environment['SYNC_SEEDS'] ?? '') ?? 25;
      var snapshots = 0, parts = 0;
      for (var seed = 1; seed <= seeds; seed += 1) {
        final random = _rng(seed);
        final hub = FakeHub(_space, maxEntryBytes: 3000);
        final keys = Keyring();
        final a = _make(
          hub,
          keys,
          'A',
          'create',
          owner: true,
          snapshotEvery: 6,
          foldAt: 5,
        );
        await a.ledger.sync(a.hub);
        final b = _make(hub, keys, 'B', 'join', foldAt: 5);
        final c = _make(hub, keys, 'C', 'join', foldAt: 7);
        final devices = [a, b, c];
        await _settle(devices, 2);
        const entries = ['e1', 'e2', 'e3'];
        // Independent of the engines: every op a write returned must land in
        // the formal log.
        final written = <String>[];
        // Ops too large for one record: they travel in parts.
        final large = <String>[];
        for (var step = 0; step < 40; step += 1) {
          final device = devices[(random() * devices.length).floor()];
          final roll = random();
          final entry = entries[(random() * entries.length).floor()];
          try {
            if (roll < 0.3) {
              final tea = '🍵' * (random() * 40).floor();
              final big = random() < 0.1 ? 'y' * 4000 : '';
              _write(
                device,
                _put(entry, '${device.name}-$step🍵$tea$big'),
                written,
              );
              if (big.isNotEmpty) large.add(written.last);
            } else if (roll < 0.33) {
              final secret = 'SECRET-$seed-$step🍵';
              _write(device, _put('s$step', secret), written);
              if (random() < 0.5) await _trySync(device);
              _write(device, _forget('s$step'), written);
              device.forbidden.add(secret);
              // 11 §9: the text leaves the device file at once, online or not.
              expect(
                reveal(device.saved),
                isNot(contains('SECRET-$seed-$step')),
                reason: 'seed $seed step $step right after forget',
              );
            } else if (roll < 0.4) {
              final current =
                  (device.ledger.state()['entries'] as Json)[entry] as Json?;
              _write(
                device,
                _put(
                  entry,
                  'model-$step',
                  by: 'model',
                  base: current?['op'] as String?,
                ),
                written,
              );
            } else if (roll < 0.5 &&
                (device.ledger.state()['entries'] as Json).containsKey(entry)) {
              _write(device, _forget(entry), written);
            } else if (roll < 0.62) {
              _write(device, _todo('r$step', 't$step'), written);
            } else if (roll < 0.72) {
              if (!hub.offline.remove(device.name)) {
                hub.offline.add(device.name);
              }
            } else if (roll < 0.8) {
              hub.dropAck.add(device.name);
            } else {
              await _trySync(device);
            }
          } on StateError catch (error) {
            if (error.message != 'counter_unknown') rethrow;
          }
        }
        hub.offline.clear();
        hub.dropAck.clear();
        await _settle(devices, 15);
        final state = _strip(a.ledger.state());
        for (final device in devices) {
          expect(
            device.ledger.broken,
            isNull,
            reason: 'seed $seed ${device.name}',
          );
          expect(
            _strip(device.ledger.state()),
            state,
            reason: 'seed $seed ${device.name}',
          );
          expect(
            device.ledger.snapshotFile()['pending'],
            isEmpty,
            reason: 'seed $seed ${device.name} pending',
          );
        }
        final fresh = _make(hub, keys, 'Z', 'join');
        await _settle([fresh], 3);
        expect(_strip(fresh.ledger.state()), state, reason: 'seed $seed fresh');
        final landed = _landed(fresh.ledger.snapshotFile());
        for (final id in written) {
          expect(landed, contains(id), reason: 'seed $seed: $id never landed');
        }
        for (final device in [...devices, fresh]) {
          expect(
            reveal(device.saved),
            isNot(contains('SECRET')),
            reason: 'seed $seed ${device.name}',
          );
          expect(device.leaks, isEmpty, reason: 'seed $seed ${device.name}');
        }
        // A witness that never saw a compaction reads every accepted record.
        final witnessHub = FakeHub.fromHistory(hub);
        final witness = _make(witnessHub, keys, 'Y', 'join');
        await _settle([witness], 3);
        expect(
          _strip(witness.ledger.state()),
          state,
          reason: 'seed $seed full history',
        );
        if (hub.plaintext().contains('SECRET')) await _settle(devices, 4);
        expect(
          hub.plaintext(),
          isNot(contains('SECRET')),
          reason: 'seed $seed hub',
        );
        if (hub.snapshot != null) snapshots += 1;
        if (large.any(landed.contains)) parts += 1;
      }
      expect(snapshots, greaterThanOrEqualTo(seeds * 0.4));
      expect(parts, greaterThanOrEqualTo(seeds * 0.1));
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test('forgetting an item an unfolded merge skipped as identical forks no '
      'ghost and equals folding first', () async {
    for (final foldFirst in [false, true]) {
      final hub = FakeHub(_space);
      final keys = Keyring();
      final a = _make(hub, keys, 'A', 'create');
      _write(a, _put('e1', 'SECRET-COFFEE'));
      await a.ledger.sync(a.hub); // e1 is in the genesis checkpoint
      final b = _make(hub, keys, 'B', 'join', foldAt: foldFirst ? 1 : null);
      await _settle([a, b], 3);
      final hash = 'a' * 64;
      _write(b, {
        'by': 'system',
        'type': 'merge',
        'body': {
          'memory': [
            {
              'id': 'e1',
              'kind': 'fact',
              'origin': 'stated',
              'written_by': 'user',
              'deleted': null,
              'content': {'text': 'SECRET-COFFEE'},
              'evidence': [
                {
                  'ref': 'local:chat:c9:e1',
                  'quote': 'SECRET-COFFEE',
                  'hash': hash,
                },
              ],
              'hashes': [hash],
              'valid_until': null,
              'created_at': '2026-11-01T00:00:00Z',
              'updated_at': '2026-11-01T00:00:00Z',
            },
          ],
        },
      });
      await _settle([a, b], 3);
      expect(b.saved!['confirmed'] as List, hasLength(foldFirst ? 0 : 1));
      hub.offline.add('B');
      b.forbidden.add('SECRET-COFFEE');
      _write(b, _forget('e1'));
      expect(
        (b.ledger.state()['entries'] as Json).keys,
        ['e1'],
        reason: 'no ghost (foldFirst=$foldFirst)',
      );
      // 11 §10.4: a merge copy that decided by comparing keeps its text
      // until the erase is folded in.
      if (foldFirst) {
        expect(b.leaks, isEmpty);
      } else {
        expect(
          reveal({...b.saved!, 'confirmed': const []}),
          isNot(contains('SECRET-COFFEE')),
        );
      }
      hub.offline.clear();
      await _settle([a, b], 12);
      _converged([a, b]);
      expect((a.ledger.state()['entries'] as Json).keys, ['e1']);
      expect(_entryOf(a, 'e1')['deleted'], 'user');
      expect(reveal(b.saved), isNot(contains('SECRET-COFFEE')));
    }
  });

  Json mergeCopy(String id, Json content, {String? quote}) => {
    'id': id,
    'kind': 'fact',
    'origin': 'stated',
    'written_by': 'user',
    'deleted': null,
    'content': content,
    'evidence': [
      {'ref': 'local:chat:c9:$id', 'quote': ?quote, 'hash': 'a' * 64},
    ],
    'hashes': ['a' * 64],
    'valid_until': null,
    'created_at': '2026-11-01T00:00:00Z',
    'updated_at': '2026-11-01T00:00:00Z',
  };

  test('11 §9: forgetting offline before an identical merge arrives forks no '
      'copy of the forgotten text', () async {
    final hub = FakeHub(_space);
    final keys = Keyring();
    final a = _make(hub, keys, 'A', 'create');
    _write(a, _put('e1', 'SECRET-TEA'));
    await a.ledger.sync(a.hub);
    final b = _make(hub, keys, 'B', 'join');
    await _settle([a, b], 3);
    // B forgets e1 offline: its checkpoint item is blanked before the merge
    // is read.
    hub.offline.add('B');
    _write(b, _forget('e1'));
    // A publishes a merge whose copy of e1 is identical: skipped on the
    // formal log.
    _write(a, {
      'by': 'system',
      'type': 'merge',
      'body': {
        'memory': [
          mergeCopy('e1', {'text': 'SECRET-TEA'}, quote: 'SECRET-TEA'),
        ],
      },
    });
    await a.ledger.sync(a.hub);
    hub.offline.clear();
    await _settle([a, b], 12);
    _converged([a, b]);
    expect((b.ledger.state()['entries'] as Json).keys, ['e1']);
    expect(_entryOf(b, 'e1')['deleted'], 'user');
    expect(reveal(b.saved), isNot(contains('SECRET-TEA')));
    expect(
      (b.saved!['checkpoint'] as Map).containsKey('erased'),
      isFalse,
      reason: 'the comparison hashes go once the erase is folded',
    );
  });

  test('11 §9: forgetting offline keeps the fork a merge makes of a different '
      'copy', () async {
    final hub = FakeHub(_space);
    final keys = Keyring();
    final a = _make(hub, keys, 'A', 'create');
    _write(a, _put('e1', 'SECRET-MILK'));
    await a.ledger.sync(a.hub);
    final b = _make(hub, keys, 'B', 'join');
    await _settle([a, b], 3);
    hub.offline.add('B');
    _write(b, _forget('e1'));
    // Blanked in B's checkpoint, e1 now reads like this copy; on the formal
    // log they differ and the merge forks.
    _write(a, {
      'by': 'system',
      'type': 'merge',
      'body': {
        'memory': [mergeCopy('e1', <String, dynamic>{})],
      },
    });
    await a.ledger.sync(a.hub);
    final forked = (a.ledger.state()['entries'] as Json).keys.firstWhere(
      (id) => id.startsWith('e1~'),
    );
    hub.offline.clear();
    await _settle([a, b], 12);
    _converged([a, b]);
    expect((b.ledger.state()['entries'] as Json).keys.toList()..sort(), [
      'e1',
      forked,
    ]);
  });

  group('regressions from the S4 code review', () {
    test(
      'an answer for an abandoned genesis keeps the next generation',
      () async {
        final hub = FakeHub(_space);
        final keys = Keyring();
        final a = _make(hub, keys, 'A', 'create');
        _write(a, _put('e1', 'keep me'));
        final gate = Completer<void>();
        final held = _Hub(
          a.hub,
          onAppend: (entry) async {
            final result = await a.hub.append(entry);
            await gate.future;
            return result;
          },
        );
        final round = a.ledger.sync(held);
        await Future<void>.delayed(Duration.zero);
        _write(a, _put('s1', 'SECRET-GEN'));
        _write(a, _forget('s1'));
        gate.complete();
        await round;
        await _settle([a], 4);
        expect(
          hub.history.any(
            (entry) =>
                entry['from'] == 'A' && reveal(entry).contains('"gen":2'),
          ),
          isTrue,
        );
        final b = _make(hub, keys, 'B', 'join');
        await _settle([a, b], 4);
        _converged([a, b]);
        expect(_entryOf(b, 'e1')['content'], {'text': 'keep me'});
        await _settle([a, b], 4);
        expect(hub.plaintext(), isNot(contains('SECRET')));
      },
    );

    test('a multipart op cut off after one part is resent whole', () async {
      final (:hub, :keys, :a, :b) = await _twoDevices(maxEntryBytes: 4096);
      _write(a, _put('big', 'SECRET-BIG ${'x' * 10000}'));
      await _quiet(a.ledger.sync(_failAfter(a.hub, 1)));
      _write(a, _forget('big'));
      await _settle([a, b], 12);
      _converged([a, b]);
      expect(_entryOf(b, 'big')['deleted'], 'user');
      for (final device in [a, b]) {
        expect(reveal(device.saved), isNot(contains('SECRET')));
      }
      expect(hub.plaintext(), isNot(contains('SECRET')));
      expect(keys, isNotNull);
    });

    test(
      'a cut-off multipart op leaves no readable fragment once erased',
      () async {
        for (final pullFirst in [false, true]) {
          final (:hub, keys: _, :a, :b) = await _twoDevices(
            maxEntryBytes: 4096,
          );
          _write(a, _put('big', 'SECRET-BIG ${'x' * 10000}'));
          await _quiet(a.ledger.sync(_failAfter(a.hub, 1)));
          if (pullFirst) await a.ledger.pull(a.hub);
          _write(a, _forget('big'));
          expect(
            reveal(a.saved),
            isNot(contains('SECRET')),
            reason: 'right after forget, pullFirst=$pullFirst',
          );
          await a.ledger.pull(a.hub);
          expect(
            reveal(a.saved),
            isNot(contains('SECRET')),
            reason: 'after the next pull, pullFirst=$pullFirst',
          );
          await _settle([a, b], 12);
          _converged([a, b]);
          for (final device in [a, b]) {
            expect(reveal(device.saved), isNot(contains('SECRET')));
          }
          expect(hub.plaintext(), isNot(contains('SECRET')));
        }
      },
    );

    test('a lost answer to the hub delete still finishes disabling', () async {
      final hub = FakeHub(_space);
      final keys = Keyring();
      final a = _make(hub, keys, 'A', 'create');
      _write(a, _todo('r1', 'one'));
      await a.ledger.sync(a.hub);
      await a.ledger.sync(a.hub);
      a.ledger.disable();
      final lossy = _Hub(
        a.hub,
        onDelete: (expect) async {
          await a.hub.deleteSpace(expect);
          throw const NetworkError('answer lost');
        },
      );
      await _quiet(a.ledger.sync(lossy));
      _reopen(a, hub, a.saved!);
      await a.ledger.sync(a.hub);
      expect(a.ledger.broken, isNull);
      expect((a.saved!['genesis'] as Json)['state'], 'none');
      _write(a, _todo('r2', 'two'));
      expect(_todos(a), hasLength(2));
    });

    test('a confirmed diary.drop is compacted off the hub', () async {
      final (:hub, :keys, :a, :b) = await _twoDevices();
      b.ledger.write(
        by: 'model',
        type: 'diary.write',
        body: {
          'day': '2026-12-01',
          'text': 'SECRET-DIARY',
          'sources': ['local:chat:c9:e1'],
          'generated_at': _at(),
        },
        at: _at(),
      );
      await _settle([a, b], 2);
      final days = (b.ledger.state()['diary'] as Json)['entries'] as Json;
      final write = (days['2026-12-01'] as Json)['op'] as String;
      b.ledger.write(
        by: 'system',
        type: 'diary.drop',
        body: {'day': '2026-12-01', 'write': write},
        at: _at(),
      );
      await _settle([a, b], 12);
      _converged([a, b]);
      expect(hub.floorSeq, greaterThan(0));
      expect(hub.plaintext(), isNot(contains('SECRET')));
      for (final device in [a, b]) {
        expect(reveal(device.saved), isNot(contains('SECRET')));
      }
      expect(keys, isNotNull);
    });

    test('a refused erase blanks nothing while genesis is unsent', () async {
      final hub = FakeHub(_space);
      final keys = Keyring();
      final a = _make(hub, keys, 'A', 'create');
      _write(a, _put('e1', 'keep me'));
      await _quiet(a.ledger.sync(_failAfter(a.hub, 0)));
      expect((a.saved!['genesis'] as Json)['state'], 'sealed');
      _write(a, {
        'by': 'model',
        'type': 'entry.forget',
        'body': {'entry': 'e1'},
      });
      await _settle([a], 3);
      final b = _make(hub, keys, 'B', 'join');
      await _settle([a, b], 3);
      _converged([a, b]);
      expect(_entryOf(b, 'e1')['content'], {'text': 'keep me'});
    });

    test('parts are decoded one by one; inner padding is fine', () async {
      final (:hub, :keys, :a, :b) = await _twoDevices();
      final c = FakeIdentity('C', keys);
      final op = {
        'id': 'C:1',
        'device': 'C',
        'n': 1,
        'at': _at(),
        'by': 'user',
        'type': 'life.apply',
        'body': {
          'request': 'rc',
          'input': {'op': 'create', 'kind': 'todo', 'title': 'from parts'},
        },
      };
      final raw = utf8.encode(jsonEncode(op));
      final chunks = [raw.sublist(0, 1), raw.sublist(1)];
      for (var index = 0; index < chunks.length; index += 1) {
        final data = base64Encode(chunks[index]);
        expect(data.endsWith('='), index == 0);
        await hub
            .as('C')
            .append(
              _seal(c, 'r-${index + 1}', {
                'v': 1,
                'ledger': 2,
                'kind': 'part',
                'of': 'op',
                'k': index + 1,
                'total': 2,
                'data': data,
              }),
            );
      }
      await _settle([a, b], 2);
      _converged([a, b]);
      expect((_todos(b).first as Json)['title'], 'from parts');
    });

    test(
      'an own record with an old duplicate and a fresh op is compacted',
      () async {
        final (:hub, :keys, :a, :b) = await _twoDevices();
        final old = _write(a, _put('e1', 'SECRET-MIX'));
        await _settle([a, b], 2);
        _write(a, _forget('e1'));
        await _settle([a, b], 12);
        expect(hub.plaintext(), isNot(contains('SECRET')));
        final rogue = FakeIdentity('A', keys);
        final t = hub.status().maxT['A']! + 1;
        final n = (old['n'] as int) + 50;
        final fresh = {
          'id': 'A:$n',
          'device': 'A',
          'n': n,
          'at': _at(),
          'by': 'user',
          'type': 'life.apply',
          'body': {
            'request': 'rm',
            'input': {'op': 'create', 'kind': 'todo', 'title': 'fresh'},
          },
        };
        await hub
            .as('A')
            .append(
              _seal(rogue, 'r-$t', {
                'v': 1,
                'ledger': 2,
                'kind': 'ops',
                'ops': [old, fresh],
              }),
            );
        await _settle([a, b], 12);
        _converged([a, b]);
        expect(hub.plaintext(), isNot(contains('SECRET')));
        expect((_todos(b).first as Json)['title'], 'fresh');
      },
    );

    test('genesis parts from anyone but the creator are ignored', () async {
      final hub = FakeHub(_space);
      final keys = Keyring();
      final a = _make(hub, keys, 'A', 'create');
      _write(a, _put('e1', 'real'));
      await _quiet(a.ledger.sync(_failAfter(a.hub, 1)));
      expect((a.saved!['genesis'] as Json)['state'], 'closing');
      final m = FakeIdentity('M', keys);
      final fake = emptyCheckpoint(_space);
      (((fake['state'] as Json)['life'] as Json)['todos'] as List).add({
        'id': 'evil',
        'version': 1,
        'title': 'evil',
      });
      await hub
          .as('M')
          .append(
            _seal(m, 'r-1', {
              'v': 1,
              'ledger': 2,
              'kind': 'part',
              'of': 'genesis',
              'k': 1,
              'total': 1,
              'gen': 9,
              'data': base64Encode(utf8.encode(jsonEncode(fake))),
            }),
          );
      await _settle([a], 3);
      final b = _make(hub, keys, 'B', 'join');
      await _settle([a, b], 3);
      _converged([a, b]);
      expect(_todos(b), isEmpty);
      expect(_entryOf(b, 'e1')['content'], {'text': 'real'});
    });

    test(
      '11 §10.1: a read that stops at a key not here yet is not a read to the head',
      () async {
        final (:hub, :keys, :a, :b) = await _twoDevices();
        keys.epoch = 2;
        keys.grant('A', 2);
        _write(a, _todo('r1', 'new epoch'));
        await _settle([a, b], 3);
        expect(_todos(b), isEmpty);
        expect(b.ledger.readToHead, isFalse);
        keys.grant('B', 2);
        await _settle([a, b], 3);
        expect(b.ledger.readToHead, isTrue);
        expect(_todos(b), hasLength(1));
        expect(hub.entries, isNotEmpty);
      },
    );

    test('writeAll saves all of its ops and local values, or none', () async {
      final (hub: _, keys: _, :a, b: _) = await _twoDevices();
      final before = a.ledger.state();
      expect(
        () => a.ledger.writeAll(
          [
            (
              by: 'user',
              type: 'life.apply',
              body: _todo('r1', 'one')['body'],
              at: _at(),
            ),
            (
              by: 'user',
              type: 'life.apply',
              body: _todo('r2', 'bad')['body'],
              at: 'not a time',
            ),
          ],
          local: {'mark': true},
        ),
        throwsStateError,
      );
      expect(a.ledger.state(), before);
      expect(a.ledger.local['mark'], isNull);
      final ops = a.ledger.writeAll(
        [
          (
            by: 'user',
            type: 'life.apply',
            body: _todo('r3', 'two')['body'],
            at: _at(),
          ),
        ],
        local: {'mark': true},
      );
      expect(ops, hasLength(1));
      expect(a.ledger.local['mark'], true);
      expect((a.saved!['local'] as Json)['mark'], true);
    });

    test('a record sealed under an old key is resealed', () async {
      final (:hub, :keys, :a, :b) = await _twoDevices();
      _write(a, _todo('r1', 'before rotation'));
      await _quiet(a.ledger.sync(_failAfter(a.hub, 0)));
      final outbox = (a.saved!['outbox'] as List).cast<Json>();
      expect((outbox.first['entry'] as Json)['epoch'], 1);
      keys.epoch = 2;
      keys.grant('A', 2);
      keys.grant('B', 2);
      await _settle([a, b], 12);
      _converged([a, b]);
      expect(_todos(b), hasLength(1));
      final own = hub.entries.where((item) => item.entry['from'] == 'A');
      expect(own.last.entry['epoch'], 2);
    });

    test('a joining file copied to another device is refused', () async {
      final (:hub, :keys, a: _, b: _) = await _twoDevices();
      final c = _make(hub, keys, 'C', 'join');
      final d = _make(hub, keys, 'D', 'join');
      _reopen(d, hub, c.ledger.snapshotFile());
      expect(d.ledger.broken, 'foreign_file');
    });

    test('a creator resuming genesis on a reset hub stops', () async {
      final hub = FakeHub(_space, maxEntryBytes: 2048);
      final keys = Keyring();
      final a = _make(hub, keys, 'A', 'create');
      _write(a, _put('e1', 'y' * 5000));
      await _quiet(a.ledger.sync(_failAfter(a.hub, 1)));
      expect((a.saved!['genesis'] as Json)['state'], 'sealed');
      expect(await hub.as('A').deleteSpace(hub.lastSeq), 'ok');
      _reopen(a, hub, a.saved!);
      await a.ledger.sync(a.hub);
      expect(a.ledger.broken, 'hub_reset');
    });

    test('a payload over a quarter of the capacity is refused', () async {
      final hub = FakeHub(_space);
      final keys = Keyring();
      final a = _make(hub, keys, 'A', 'create', capacity: 8000);
      expect(
        () => _write(a, _put('e1', 'z' * 3000)),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'payload_too_large',
          ),
        ),
      );
      _write(a, _put('e1', 'small'));
      await a.ledger.sync(a.hub);
      expect(a.ledger.broken, isNull);
    });

    test('the owner also snapshots past the byte threshold', () async {
      final hub = FakeHub(_space);
      final keys = Keyring();
      final a = _make(
        hub,
        keys,
        'A',
        'create',
        owner: true,
        snapshotBytes: 4000,
      );
      await a.ledger.sync(a.hub);
      for (var index = 0; index < 4; index += 1) {
        _write(a, _todo('r$index', 'w' * 1500));
        await a.ledger.sync(a.hub);
      }
      await a.ledger.sync(a.hub);
      expect(hub.snapshot, isNotNull);
    });

    test('a snapshot with a malformed unfinished group is refused', () async {
      final (:hub, :keys, :a, b: _) = await _twoDevices(
        owner: true,
        snapshotEvery: 2,
      );
      for (var index = 0; index < 4; index += 1) {
        _write(a, _todo('r$index', 't$index'));
        await a.ledger.sync(a.hub);
      }
      await a.ledger.sync(a.hub);
      expect(hub.floorSeq, greaterThan(0));
      final rogue = FakeIdentity('A', keys);
      final seq = hub.lastSeq;
      final text = jsonEncode({
        'v': 1,
        'ledger': 2,
        'seq': seq,
        'checkpoint': emptyCheckpoint(_space),
        'open': [null],
      });
      final unsigned = <String, dynamic>{
        'v': 1,
        'space': _space,
        'snapshotSeq': seq,
        'from': 'A',
        'epoch': 1,
        'parts': [rogue.seal(1, '$_space|A|1|snapshot-$seq|1', text)],
      };
      expect(
        await hub.as('A').putSnapshot({
          ...unsigned,
          'sig': rogue.signSnapshot(unsigned),
        }, seq),
        'ok',
      );
      final c = _make(hub, keys, 'C', 'join');
      await _settle([c], 2);
      expect(c.ledger.broken, isNull);
      expect((c.saved?['genesis'] as Json?)?['state'] ?? 'pre', 'pre');
    });

    test(
      'over quota, compaction lifts the limit for ordinary writes',
      () async {
        final (:hub, :keys, :a, :b) = await _twoDevices(
          quota: 6000,
          grace: 2500,
          maxEntryBytes: 2048,
        );
        hub.offline.add('A');
        _write(a, _put('e1', 'SECRET-Q'));
        for (var index = 0; index < 12; index += 1) {
          _write(a, _todo('r$index', '${'pad' * 80}$index'));
        }
        _write(a, _forget('e1'));
        hub.offline.clear();
        await _trySync(a);
        expect(a.saved!['quota'], isTrue);
        await _settle([a, b], 30);
        expect(hub.plaintext(), isNot(contains('SECRET')));
        expect(a.saved!['quota'], isFalse);
        _write(a, _todo('after', 'after compaction'));
        await _settle([a, b], 4);
        _converged([a, b]);
        expect(keys, isNotNull);
      },
    );
    test(
      'after a key change abandons a group, a forget leaves no fragment',
      () async {
        final (hub: _, :keys, :a, :b) = await _twoDevices(maxEntryBytes: 4096);
        _write(a, _put('big', 'SECRET-ROT ${'x' * 10000}'));
        await _quiet(a.ledger.sync(_failAfter(a.hub, 1)));
        keys.epoch = 2;
        keys.grant('A', 2);
        keys.grant('B', 2);
        await _trySync(a);
        a.forbidden.add('SECRET-ROT');
        _write(a, _forget('big'));
        await _settle([a, b], 12);
        _converged([a, b]);
        expect(a.leaks, isEmpty);
      },
    );

    test(
      'a pull waiting on the network cannot overwrite a newer forget',
      () async {
        final (hub: _, keys: _, :a, :b) = await _twoDevices();
        _write(a, _put('e1', 'SECRET-RACE'));
        await _settle([a, b], 2);
        final slow = _holdFirstRead(a.hub);
        final first = a.ledger.pull(slow.hub);
        await _tick();
        _write(b, _forget('e1'));
        await _trySync(b);
        final second = a.ledger.sync(a.hub);
        // Let the round finish if nothing holds it back, then release the old
        // read.
        await Future.any([
          second,
          Future<void>.delayed(const Duration(milliseconds: 30)),
        ]);
        slow.release.complete();
        await Future.wait([first, second]);
        // A stale read installed late would move the saved cursor back.
        for (var index = 1; index < a.cursors.length; index += 1) {
          expect(
            a.cursors[index],
            greaterThanOrEqualTo(a.cursors[index - 1]),
            reason: 'cursor went back: ${a.cursors}',
          );
        }
        await _settle([a, b], 12);
        _converged([a, b]);
        expect(reveal(a.saved), isNot(contains('SECRET')));
      },
    );

    test(
      'a delivered group is kept while reading pauses at a missing key',
      () async {
        final (:hub, :keys, :a, :b) = await _twoDevices(maxEntryBytes: 4096);
        _write(a, _put('big', 'kept ${'x' * 10000}'));
        await _quiet(a.ledger.sync(_failAfter(a.hub, 1)));
        await a.ledger.pull(a.hub);
        final c = FakeIdentity('C', keys);
        final entry = <String, dynamic>{
          'v': 1,
          'space': _space,
          'id': 'r-1',
          'from': 'C',
          'epoch': 3,
          'body': '',
        };
        entry['body'] = c.seal(
          3,
          '$_space|C|3|r-1',
          jsonEncode({'v': 1, 'ledger': 2, 'kind': 'ops', 'ops': []}),
        );
        await hub.as('C').append({...entry, 'sig': c.sign(entry)});
        await _settle([a, b], 3);
        keys.grant('A', 3);
        keys.grant('B', 3);
        await _settle([a, b], 12);
        _converged([a, b]);
        expect(
          (_entryOf(a, 'big')['content'] as Json)['text'] as String,
          startsWith('kept'),
        );
      },
    );

    test(
      'a creator that lost its counter during genesis finishes it',
      () async {
        final hub = FakeHub(_space, maxEntryBytes: 2048);
        final keys = Keyring();
        final a = _make(hub, keys, 'A', 'create');
        _write(a, _put('e1', 'y' * 5000));
        await _quiet(a.ledger.sync(_failAfter(a.hub, 2)));
        expect((a.saved!['genesis'] as Json)['state'], 'sealed');
        a.counters = MemoryCounters();
        _reopen(a, hub, a.saved!);
        await _settle([a], 4);
        expect(a.ledger.broken, isNull);
        expect((a.saved!['genesis'] as Json)['state'], 'done');
        final b = _make(hub, keys, 'B', 'join');
        await _settle([a, b], 3);
        _converged([a, b]);
      },
    );

    test('snapshot parts fit the record limit with wide characters', () async {
      final (:hub, keys: _, :a, :b) = await _twoDevices();
      _write(a, _put('cjk', '汉' * 30000));
      _write(a, _put('e2', 'short'));
      await _settle([a, b], 3);
      _write(a, _forget('e2'));
      await _settle([a, b], 12);
      _converged([a, b]);
      expect(hub.snapshot, isNotNull);
    });

    test(
      'integral numbers written as 2.0 read the same in every engine',
      () async {
        final (:hub, :keys, :a, :b) = await _twoDevices();
        final c = FakeIdentity('C', keys);
        final op = {
          'id': 'C:1',
          'device': 'C',
          'n': 1,
          'at': _at(),
          'by': 'user',
          'type': 'life.apply',
          'body': {
            'request': 'rf',
            'input': {'op': 'create', 'kind': 'todo', 'title': 'float'},
          },
        };
        final text =
            '{"v":1.0,"ledger":2.0,"kind":"ops","ops":[${jsonEncode(op)}]}';
        final entry = <String, dynamic>{
          'v': 1,
          'space': _space,
          'id': 'r-1',
          'from': 'C',
          'epoch': 1,
          'body': '',
        };
        entry['body'] = c.seal(1, '$_space|C|1|r-1', text);
        await hub.as('C').append({...entry, 'sig': c.sign(entry)});
        await _settle([a, b], 2);
        _converged([a, b]);
        expect((_todos(b).first as Json)['title'], 'float');
      },
    );

    test(
      'a draft with a malformed envelope is refused at write time',
      () async {
        final (hub: _, keys: _, :a, b: _) = await _twoDevices();
        expect(
          () => a.ledger.write(
            by: 'user',
            type: 'life.apply',
            body: _todo('r1', 'x')['body'],
            at: 'not-a-date',
          ),
          throwsA(
            isA<StateError>().having((e) => e.message, 'message', 'invalid_op'),
          ),
        );
        _write(a, _todo('r2', 'fine'));
        await _settle([a], 3);
        expect(a.ledger.snapshotFile()['pending'], isEmpty);
      },
    );
    test(
      'a snapshot never carries an unfinished group; the op is resent whole',
      () async {
        for (final forgetIt in [false, true]) {
          final hub = FakeHub(_space, maxEntryBytes: 4096);
          final keys = Keyring();
          final a = _make(hub, keys, 'A', 'create');
          await a.ledger.sync(a.hub);
          final b = _make(
            hub,
            keys,
            'B',
            'join',
            owner: true,
            snapshotEvery: 3,
          );
          await _settle([a, b], 3);
          _write(a, _put('big', 'SECRET-AWAY ${'x' * 10000}'));
          await _quiet(a.ledger.sync(_failAfter(a.hub, 1)));
          hub.offline.add('A');
          if (forgetIt) {
            _write(a, _forget('big'));
            a.forbidden.add('SECRET-AWAY');
          }
          for (var index = 0; index < 6; index += 1) {
            _write(b, _todo('r$index', 't$index'));
          }
          await _settle([b], 4);
          expect(hub.snapshot, isNotNull);
          // The first part is compacted away, not carried in the snapshot,
          // while its sender is still away.
          expect(
            hub.plaintext(),
            isNot(contains('SECRET-AWAY')),
            reason: 'forget=$forgetIt',
          );
          hub.offline.remove('A');
          await _settle([a, b], 12);
          _converged([a, b]);
          final big = _entryOf(a, 'big');
          if (forgetIt) {
            expect(big['deleted'], 'user');
          } else {
            expect(
              (big['content'] as Json)['text'] as String,
              startsWith('SECRET-AWAY'),
            );
          }
          // A device starting from the latest snapshot reads the same.
          final c = _make(hub, keys, 'C', 'join');
          await _settle([a, b, c], 3);
          _converged([a, b, c]);
          expect(a.leaks, isEmpty);
          if (forgetIt) expect(hub.plaintext(), isNot(contains('SECRET')));
        }
      },
    );
    test('a cut in the middle of a send keeps the device order', () async {
      final hub = FakeHub(_space, maxEntryBytes: 4096);
      final keys = Keyring();
      final a = _make(hub, keys, 'A', 'create');
      await a.ledger.sync(a.hub);
      final b = _make(hub, keys, 'B', 'join', owner: true, snapshotEvery: 0);
      await _settle([a, b], 3);
      for (var index = 0; index < 4; index += 1) {
        _write(b, _todo('r$index', 't$index'));
      }
      await _trySync(b);
      _write(a, _put('e1', 'first ${'x' * 10000}'));
      _write(a, _put('e1', 'second'));
      // B pulls A's first part and cuts the group while A sends the rest.
      var calls = 0;
      final cutting = _Hub(
        a.hub,
        onAppend: (entry) async {
          calls += 1;
          if (calls == 2) await b.ledger.sync(b.hub);
          return a.hub.append(entry);
        },
      );
      await a.ledger.sync(cutting);
      expect(
        hub.history.any(
          (entry) =>
              entry['from'] == 'B' && reveal(entry).contains('"kind":"cut"'),
        ),
        isTrue,
        reason: 'B cut the group',
      );
      await _settle([a, b], 12);
      _converged([a, b]);
      expect(_entryOf(a, 'e1')['content'], {'text': 'second'});
    });

    test('a bounded pull overtaken by a newer snapshot stops at it', () async {
      final hub = FakeHub(_space, maxEntryBytes: 4096);
      final keys = Keyring();
      final a = _make(hub, keys, 'A', 'create');
      await a.ledger.sync(a.hub);
      final b = _make(hub, keys, 'B', 'join', owner: true, snapshotEvery: 0);
      final c = _make(hub, keys, 'C', 'join', owner: true, snapshotEvery: 1);
      await _settle([a, b, c], 3);
      _write(a, _put('big', 'kept ${'x' * 10000}'));
      await _quiet(a.ledger.sync(_failAfter(a.hub, 1)));
      // Right after B's cut lands, C snapshots past it.
      var cut = false;
      final racing = _Hub(
        b.hub,
        onAppend: (entry) async {
          final result = await b.hub.append(entry);
          if (!cut) {
            cut = true;
            _write(c, _todo('rc', 'past the cut'));
            await c.ledger.sync(c.hub);
          }
          return result;
        },
      );
      await b.ledger.sync(racing);
      expect(cut, isTrue);
      expect(hub.floorSeq, greaterThan(0));
      await _settle([a, b, c], 12);
      _converged([a, b, c]);
    });

    test(
      'an expired cursor answered with an older snapshot is a reset',
      () async {
        final (:hub, keys: _, :a, :b) = await _twoDevices(
          owner: true,
          snapshotEvery: 2,
        );
        for (var index = 0; index < 4; index += 1) {
          _write(a, _todo('r$index', 't$index'));
          await a.ledger.sync(a.hub);
        }
        final old = jsonDecode(jsonEncode(hub.snapshot)) as Json;
        for (var index = 4; index < 8; index += 1) {
          _write(a, _todo('r$index', 't$index'));
          await a.ledger.sync(a.hub);
        }
        await _settle([b], 2);
        final cursor = b.saved!['cursor'] as int;
        expect(old['snapshotSeq'] as int, lessThan(cursor));
        // The hub claims B's cursor expired and replays the old snapshot.
        await b.ledger.sync(
          _Hub(
            b.hub,
            onRead: (after, limit) async => null,
            onSnapshot: () async => old,
          ),
        );
        expect(b.ledger.broken, 'hub_reset');
        expect(b.saved!['cursor'], cursor);
      },
    );

    test(
      'a page replaying records at or before the cursor is a reset',
      () async {
        final (:hub, keys: _, :a, :b) = await _twoDevices();
        for (var index = 0; index < 3; index += 1) {
          _write(a, _todo('r$index', 't$index'));
          await a.ledger.sync(a.hub);
        }
        await _settle([b], 2);
        final cursor = b.saved!['cursor'] as int;
        expect(cursor, greaterThan(1));
        // The hub ignores the cursor and serves the log from the start again.
        await b.ledger.sync(
          _Hub(b.hub, onRead: (after, limit) => b.hub.read(0, limit)),
        );
        expect(b.ledger.broken, 'hub_reset');
        expect(b.saved!['cursor'], cursor);
      },
    );

    test('an unsafe integer ledger version is malformed, not newer', () async {
      final (:hub, :keys, :a, :b) = await _twoDevices();
      final c = FakeIdentity('C', keys);
      final entry = <String, dynamic>{
        'v': 1,
        'space': _space,
        'id': 'r-1',
        'from': 'C',
        'epoch': 1,
        'body': '',
      };
      entry['body'] = c.seal(
        1,
        '$_space|C|1|r-1',
        '{"v":1,"ledger":9007199254740992,"kind":"ops","ops":[]}',
      );
      await hub.as('C').append({...entry, 'sig': c.sign(entry)});
      _write(a, _todo('after', 'after'));
      await _settle([a, b], 3);
      _converged([a, b]);
      expect(_todos(b), hasLength(1));
    });
    test(
      'forgetting an own op whose parts are out leaves no fragment',
      () async {
        for (final lostLastAnswer in [false, true]) {
          final (:hub, keys: _, :a, :b) = await _twoDevices(
            maxEntryBytes: 4096,
          );
          _write(a, _put('e1', 'SECRET-PART ${'x' * 10000}'));
          // Two parts out and read back: the prefix sits in this file's open
          // groups.
          await _quiet(a.ledger.sync(_failAfter(a.hub, 2)));
          await a.ledger.pull(a.hub);
          expect(
            (a.saved!['open'] as List).any((g) => (g as Json)['from'] == 'A'),
            isTrue,
          );
          // The rest goes out without reading; the last answer may be lost.
          final parts = (a.saved!['outbox'] as List).length;
          var sent = 0;
          final tail = _Hub(
            a.hub,
            onRead: (after, limit) async => HubPage(const [], after, false),
            onAppend: (entry) async {
              final result = await a.hub.append(entry);
              sent += 1;
              if (lostLastAnswer && sent == parts) {
                throw const NetworkError('ack lost');
              }
              return result;
            },
          );
          await _quiet(a.ledger.sync(tail));
          expect(sent, parts);
          hub.offline.add('A');
          a.forbidden.add('SECRET-PART');
          _write(a, _forget('e1'));
          expect(a.leaks, isEmpty, reason: 'right after forget');
          _write(b, _put('e2', 'meanwhile'));
          await _settle([b], 2);
          hub.offline.remove('A');
          await _settle([a, b], 12);
          _converged([a, b]);
          expect(_entryOf(a, 'e1')['deleted'], 'user');
          expect(a.saved!['rebuild'], isFalse);
          expect(a.leaks, isEmpty);
          expect(hub.plaintext(), isNot(contains('SECRET')));
        }
      },
    );
  });
}
