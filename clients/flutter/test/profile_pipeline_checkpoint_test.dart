import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_pipeline_checkpoint.dart';
import 'package:nova_mobile/personal/local_life.dart';

class CheckpointDisk implements LifePersistence {
  String? value;
  Future<void> Function()? onRead;
  Future<void> Function(String)? onWrite;
  @override
  Future<String?> read() async {
    final snapshot = value;
    await onRead?.call();
    return snapshot;
  }

  @override
  Future<void> write(String next) async {
    value = next;
    await onWrite?.call(next);
  }
}

void main() {
  final start = DateTime.utc(2026, 10, 19);
  final expiry = start.add(const Duration(hours: 1));
  ProfilePipelineCheckpoint cache(
    CheckpointDisk disk, {
    String scope = 'scope-a',
    DateTime? expiresAt,
    DateTime Function()? now,
    Future<void> Function()? authorize,
    int maxBytes = 4 * 1024 * 1024,
  }) => ProfilePipelineCheckpoint(
    disk,
    scope: scope,
    expiresAt: expiresAt ?? expiry,
    now: now ?? () => start,
    authorize: authorize ?? () async {},
    maxBytes: maxBytes,
  );
  final response = <String, dynamic>{
    'facts': [
      {
        'text': 'complete step',
        'relevance': 'ongoing_work',
        'refs': ['e1'],
      },
    ],
  };

  test(
    'persists independent stages and empty responses across reopening',
    () async {
      final disk = CheckpointDisk();
      expect(await cache(disk).load('missing'), isNull);
      await cache(disk).save('selection', response);
      await cache(disk).save('review', {});
      expect(await cache(disk).load('selection'), response);
      expect(await cache(disk).load('review'), isEmpty);
      await cache(disk).clear();
      expect(disk.value, 'null');
    },
  );

  test('scope change discards stale data', () async {
    final disk = CheckpointDisk();
    await cache(disk).save('stage', response);
    expect(await cache(disk, scope: 'scope-b').load('stage'), isNull);
    expect(disk.value, 'null');
  });
  test('a stage past its own deadline goes, the others stay', () async {
    // The oldest record of the window leaving takes its own stages, not every
    // stage paid for since.
    final disk = CheckpointDisk();
    final soon = start.add(const Duration(hours: 2));
    final later = start.add(const Duration(days: 20));
    final run = start.add(const Duration(days: 30));
    await cache(disk, expiresAt: run).save('old', response, expiresAt: soon);
    await cache(disk, expiresAt: run).save('kept', {}, expiresAt: later);
    final next = cache(
      disk,
      expiresAt: run,
      now: () => start.add(const Duration(days: 1)),
    );
    expect(await next.load('old'), isNull);
    expect(await next.load('kept'), isEmpty);
    expect((jsonDecode(disk.value!)['entries'] as Map).keys, ['kept']);
  });
  test(
    'renewed source access reuses stages only until their original expiry',
    () async {
      final disk = CheckpointDisk();
      final oldExpiry = start.add(const Duration(days: 3));
      final renewedExpiry = start.add(const Duration(days: 4));
      await cache(disk, expiresAt: oldExpiry).save('stage', response);
      final renewed = cache(
        disk,
        expiresAt: renewedExpiry,
        now: () => start.add(const Duration(days: 2)),
      );
      expect(await renewed.load('stage'), response);
      await renewed.save('new-stage', {});
      final saved = jsonDecode(disk.value!)['expiry'] as Map;
      expect(saved['stage'], oldExpiry.toIso8601String());
      expect(saved['new-stage'], renewedExpiry.toIso8601String());
      final after = cache(
        disk,
        expiresAt: renewedExpiry,
        now: () => start.add(const Duration(days: 3, hours: 12)),
      );
      expect(await after.load('stage'), isNull);
      expect(await after.load('new-stage'), isEmpty);
    },
  );
  test(
    'retained expiry is rechecked after asynchronous authorization',
    () async {
      final disk = CheckpointDisk();
      final oldExpiry = start.add(const Duration(days: 3));
      await cache(disk, expiresAt: oldExpiry).save('stage', response);
      var clock = start.add(const Duration(days: 2)), checks = 0;
      final value = await cache(
        disk,
        expiresAt: start.add(const Duration(days: 4)),
        now: () => clock,
        authorize: () async {
          if (++checks == 2) {
            clock = start.add(const Duration(days: 3, hours: 12));
          }
        },
      ).load('stage');
      expect(value, isNull);
      expect(jsonDecode(disk.value!)['entries'], isEmpty);
    },
  );

  test('expiry or revoked access fails closed before reading', () async {
    for (final expired in [true, false]) {
      final disk = CheckpointDisk();
      await cache(disk).save('stage', response);
      await expectLater(
        cache(
          disk,
          now: () => expired ? expiry : start,
          authorize: () async {
            if (!expired) throw StateError('revoked');
          },
        ).load('stage'),
        throwsStateError,
      );
      expect(disk.value, 'null');
    }
  });

  test('revocation while read or write is in progress erases data', () async {
    for (final duringRead in [true, false]) {
      final disk = CheckpointDisk();
      await cache(disk).save('stage', response);
      var allowed = true;
      final checkpoint = cache(
        disk,
        authorize: () async {
          if (!allowed) throw StateError('revoked');
        },
      );
      if (duringRead) {
        disk.onRead = () async {
          allowed = false;
        };
        await expectLater(checkpoint.load('stage'), throwsStateError);
      } else {
        disk.onWrite = (value) async {
          if (value != 'null') allowed = false;
        };
        await expectLater(checkpoint.save('new', response), throwsStateError);
      }
      expect(disk.value, 'null');
    }
  });

  test(
    'concurrent instances preserve stages and ordered invalidation wins',
    () async {
      final disk = CheckpointDisk();
      await Future.wait([
        cache(disk).save('a', response),
        cache(disk).save('b', {'value': 2}),
      ]);
      expect(await cache(disk).load('a'), response);
      expect(await cache(disk).load('b'), {'value': 2});
      final entered = Completer<void>(), release = Completer<void>();
      disk.onWrite = (value) async {
        if (value != 'null') {
          entered.complete();
          await release.future;
        }
      };
      final saving = cache(disk).save('c', response);
      await entered.future;
      final invalidating = ProfilePipelineCheckpoint.invalidate(disk);
      release.complete();
      await Future.wait([saving, invalidating]);
      expect(disk.value, 'null');
      disk.onWrite = null;
      await cache(disk).save('fresh', {});
      expect(await cache(disk).load('fresh'), isEmpty);
    },
  );

  test(
    'a stage that cannot fit is not kept and costs no other stage',
    () async {
      final disk = CheckpointDisk();
      await cache(disk, maxBytes: 512).save('small', response);
      final before = disk.value;
      // Never an error: a full store must not stop a run.
      await cache(disk, maxBytes: 512).save('huge', {'text': 'x' * 1000});
      expect(disk.value, before);
      await cache(disk, maxBytes: 10).save('tiny', {});
      expect(disk.value, before);
      expect(await cache(disk).load('small'), response);
    },
  );

  test('over the quota the oldest stages make room for the newest', () async {
    final disk = CheckpointDisk();
    Map<String, dynamic> stage(String text) => {'text': text * 100};
    final store = cache(disk, maxBytes: 450);
    await store.save('first', stage('a'));
    await store.save('second', stage('b'));
    await store.save('third', stage('c'));
    await store.save('fourth', stage('d'));
    await store.save('fifth', stage('e'));
    expect(await store.load('first'), isNull);
    expect(await store.load('fifth'), stage('e'));
    expect(utf8.encode(disk.value!).length, lessThanOrEqualTo(450));
    // Saving a stage again makes it the newest.
    final kept = [
      for (final key in ['second', 'third', 'fourth', 'fifth'])
        if (await store.load(key) != null) key,
    ];
    await store.save(kept.first, stage('z'));
    await store.save('sixth', stage('f'));
    expect(await store.load(kept.first), stage('z'));
  });

  test('damaged or non-map cached stage fails closed', () async {
    final disk = CheckpointDisk();
    for (final raw in ['{broken', '[]', '{"version":1}']) {
      disk.value = raw;
      expect(await cache(disk).load('stage'), isNull);
      expect(disk.value, 'null');
    }
    await cache(disk).save('stage', response);
    final data = jsonDecode(disk.value!) as Map;
    (data['entries'] as Map)['stage'] = ['not a map'];
    disk.value = jsonEncode(data);
    expect(await cache(disk).load('stage'), isNull);
    expect(disk.value, 'null');
  });

  test(
    'save snapshots arguments before queued work and load returns a copy',
    () async {
      final disk = CheckpointDisk();
      final entered = Completer<void>(), release = Completer<void>();
      var checks = 0;
      final blocked = cache(
        disk,
        authorize: () async {
          if (++checks == 1) {
            entered.complete();
            await release.future;
          }
        },
      );
      final first = blocked.save('block', {});
      await entered.future;
      final input = <String, dynamic>{
        'nested': <dynamic>[
          <String, dynamic>{'value': 1},
        ],
      };
      final saving = cache(disk).save('stage', input);
      ((input['nested'] as List).first as Map)['value'] = 99;
      release.complete();
      await Future.wait([first, saving]);
      final loaded = (await cache(disk).load('stage'))!;
      expect(((loaded['nested'] as List).first as Map)['value'], 1);
      ((loaded['nested'] as List).first as Map)['value'] = 50;
      expect(
        (((await cache(disk).load('stage'))!['nested'] as List).first
            as Map)['value'],
        1,
      );
    },
  );

  test(
    'non-finite, cyclic and non-JSON values cannot damage prior stages',
    () async {
      final disk = CheckpointDisk();
      await cache(disk).save('good', response);
      final before = disk.value;
      final cycle = <String, dynamic>{};
      cycle['self'] = cycle;
      for (final bad in [
        <String, dynamic>{'number': double.nan},
        <String, dynamic>{'number': double.infinity},
        <String, dynamic>{'object': Object()},
        <String, dynamic>{
          'map': {1: 'non-string key'},
        },
        cycle,
      ]) {
        await expectLater(cache(disk).save('bad', bad), throwsStateError);
        expect(disk.value, before);
      }
    },
  );
}
