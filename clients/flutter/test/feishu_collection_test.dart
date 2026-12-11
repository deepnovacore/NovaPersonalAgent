import 'dart:async';
import 'dart:convert';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/background_execution.dart';
import 'package:nova_mobile/connectors/feishu/api.dart';
import 'package:nova_mobile/connectors/feishu/auth.dart';
import 'package:nova_mobile/connectors/feishu/collection.dart';
import 'package:nova_mobile/connectors/feishu/ingest.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/sync/background_owner.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

class Lease extends BackgroundExecution {
  late void Function() expire;
  int starts = 0;
  @override
  Future<void> begin(void Function() onExpired) async {
    starts++;
    expire = onExpired;
  }

  @override
  Future<void> progress(int units, String phase) async {}
  @override
  Future<void> end({required bool success}) async {}
}

class OnePageLease extends Lease {
  @override
  Future<void> progress(int units, String phase) async => expire();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'repeated short leases resume the durable queue without rereading completed chats',
    () async {
      final now = DateTime.utc(2026, 10, 18);
      final authDisk = MemoryLifePersistence()
        ..value = jsonEncode({
          'version': 1,
          'generation': 1,
          'app': {
            'brand': 'feishu',
            'app_id': 'cli_fixture',
            'secret': 'synthetic',
          },
          'identity': {'open_id': 'person'},
          'credential': {
            'access_token': 'synthetic',
            'expires_at': now
                .add(const Duration(days: 1))
                .millisecondsSinceEpoch,
          },
        });
      final readChats = <String>[];
      final auth = FeishuAuth(
        authDisk,
        FeishuApi(
          transport: (m, u, h, b) async {
            readChats.add(u.queryParameters['container_id']!);
            return FeishuResponse(200, {
              'code': 0,
              'data': {'items': [], 'has_more': false},
            });
          },
        ),
        now: () => now,
      );
      await auth.open();
      final sourceDisk = MemoryLifePersistence(),
          intent = MemoryLifePersistence();
      var sources = SourceStore(sourceDisk, now: () => now);
      await sources.bind(auth.identityKey, auth.generation);
      await sources.setAllAccessible(false);
      for (final id in ['first', 'second', 'last']) {
        await sources.select(id, DateTime.utc(1970));
      }
      var collection = FeishuCollection(
        FeishuIngest(auth, sources, now: () => now),
        execution: OnePageLease(),
        intent: intent,
      );
      await collection.start();
      expect(collection.completed, 1);
      collection.dispose();
      sources.dispose();
      sources = SourceStore(sourceDisk, now: () => now);
      await sources.open();
      collection = FeishuCollection(
        FeishuIngest(auth, sources, now: () => now),
        execution: OnePageLease(),
        intent: intent,
      );
      await collection.restore();
      await collection.start();
      expect(collection.completed, 2);
      await collection.start();
      expect(collection.completed, 3);
      expect(collection.total, 3);
      expect(collection.pages, 3);
      expect(readChats, ['first', 'second', 'last']);
      expect(intent.value, 'null');
      collection.dispose();
      sources.dispose();
      auth.dispose();
    },
  );
  for (final pause in ['none', 'system', 'user', 'restart', 'restart_stale']) {
    test('collection survives view detachment; pause=$pause', () async {
      final first = Completer<void>(), release = Completer<void>();
      final now = DateTime.utc(2026, 10, 18);
      var pages = 0;
      final auth = FeishuAuth(
        MemoryLifePersistence()
          ..value = jsonEncode({
            'version': 1,
            'generation': 1,
            'app': {
              'brand': 'feishu',
              'app_id': 'cli_fixture',
              'secret': 'synthetic',
            },
            'identity': {'open_id': 'person'},
            'credential': {
              'access_token': 'synthetic',
              'expires_at': now
                  .add(const Duration(days: 1))
                  .millisecondsSinceEpoch,
            },
          }),
        FeishuApi(
          transport: (m, u, h, b) async {
            pages++;
            if (pages == 1) {
              first.complete();
              await release.future;
            }
            return FeishuResponse(200, {
              'code': 0,
              'data': {
                'items': [],
                'has_more': pages == 1,
                if (pages == 1) 'page_token': 'next',
              },
            });
          },
        ),
        now: () => now,
      );
      await auth.open();
      final sources = SourceStore(MemoryLifePersistence(), now: () => now);
      await sources.bind(auth.identityKey, auth.generation);
      await sources.setAllAccessible(false);
      await sources.select('chat', now.subtract(const Duration(days: 1)));
      final lease = Lease();
      final intent = MemoryLifePersistence();
      final collection = FeishuCollection(
        FeishuIngest(auth, sources, now: () => now),
        execution: lease,
        intent: intent,
      );
      void viewListener() {}
      collection.addListener(viewListener);
      final run = collection.start();
      await first.future;
      collection.removeListener(viewListener);
      expect(identical(run, collection.start()), isTrue);
      collection.didChangeAppLifecycleState(AppLifecycleState.paused);
      if (pause == 'system') lease.expire();
      if (pause == 'user') collection.pause();
      if (pause.startsWith('restart')) collection.dispose();
      release.complete();
      await run;
      expect(pages, pause == 'none' ? 2 : 1);
      if (pause == 'system') {
        expect(sources.checkpoint('chat')['page_token'], 'next');
        collection.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await collection.start();
        expect(pages, 2);
        expect(lease.starts, 2);
      } else if (pause == 'user') {
        collection.didChangeAppLifecycleState(AppLifecycleState.resumed);
        expect(lease.starts, 1);
      }
      if (pause.startsWith('restart')) {
        expect(intent.value, isNot('null'));
        if (pause == 'restart_stale') await auth.disconnect();
        final restored = FeishuCollection(
          FeishuIngest(auth, sources, now: () => now),
          execution: lease,
          intent: intent,
        );
        await restored.restore();
        if (pause == 'restart') {
          await restored.start();
          expect(pages, 2);
        } else {
          expect(pages, 1);
        }
        expect(intent.value, 'null');
        restored.dispose();
      } else {
        collection.dispose();
      }
      sources.dispose();
      auth.dispose();
    });
  }

  group('space-source-sync §2.2: the computer pulls while it owns', () {
    tearDown(BackgroundGate.reset);

    test('this phone pulls unless a Feishu-pulling computer owns', () {
      final auth = FeishuAuth(MemoryLifePersistence(), FeishuApi());
      final collection = FeishuCollection(
        FeishuIngest(auth, SourceStore(MemoryLifePersistence())),
      );
      var owns = false, elsewhere = true;
      BackgroundGate.allows = (_) => owns;
      BackgroundGate.feishuElsewhere = () => elsewhere;
      expect(collection.pullsHere(), isFalse);
      // An owner that does not pull Feishu leaves it to the phones.
      elsewhere = false;
      expect(collection.pullsHere(), isTrue);
      // The owner pulls wherever it is.
      (owns, elsewhere) = (true, true);
      expect(collection.pullsHere(), isTrue);
      collection.dispose();
    });

    test(
      'stops between pages while the computer owns, then goes on from the cursor',
      () async {
        final now = DateTime.utc(2026, 12, 11), reads = <String>[];
        final auth = FeishuAuth(
          MemoryLifePersistence()
            ..value = jsonEncode({
              'version': 1,
              'generation': 1,
              'app': {
                'brand': 'feishu',
                'app_id': 'cli_fixture',
                'secret': 'synthetic',
              },
              'identity': {'open_id': 'person'},
              'credential': {
                'access_token': 'synthetic',
                'expires_at': now
                    .add(const Duration(days: 1))
                    .millisecondsSinceEpoch,
              },
            }),
          FeishuApi(
            transport: (m, u, h, b) async {
              final chat = u.queryParameters['container_id']!;
              final token = u.queryParameters['page_token'];
              reads.add('$chat:${token ?? '-'}');
              // Two pages in `first`, one in the others.
              final more = chat == 'first' && token == null;
              return FeishuResponse(200, {
                'code': 0,
                'data': {
                  'items': [],
                  'has_more': more,
                  if (more) 'page_token': 'next',
                },
              });
            },
          ),
          now: () => now,
        );
        await auth.open();
        final sources = SourceStore(MemoryLifePersistence(), now: () => now);
        await sources.bind(auth.identityKey, auth.generation);
        await sources.setAllAccessible(false);
        for (final id in ['first', 'second']) {
          await sources.select(id, DateTime.utc(1970));
        }
        var pulls = false;
        final intent = MemoryLifePersistence();
        final collection = FeishuCollection(
          FeishuIngest(auth, sources, now: () => now),
          // The computer takes Feishu over after the first page.
          execution: _GateAfterPage(() => pulls = false),
          intent: intent,
          pullsHere: () => pulls,
        );
        // The computer owns: nothing is read, nothing reset.
        await collection.start();
        expect(reads, isEmpty);
        expect(collection.waitingForOwner, isTrue);
        expect(collection.running, isFalse);

        // Back here: the scan starts, and stops after a page.
        pulls = true;
        collection.ownerChanged();
        await pumpEventQueue();
        while (collection.running) {
          await pumpEventQueue();
        }
        expect(reads, ['first:-']);
        expect(collection.waitingForOwner, isTrue);
        expect(sources.checkpoint('first')['page_token'], 'next');
        // The queue is kept for a restart too.
        expect(intent.value, isNot('null'));
        // Still the computer's: nothing more is read.
        collection.ownerChanged();
        await pumpEventQueue();
        expect(reads, ['first:-']);

        // Ownership falls back: it reads on from `next`, not from the start.
        pulls = true;
        collection.ownerChanged();
        await pumpEventQueue();
        while (collection.running) {
          await pumpEventQueue();
        }
        expect(reads, ['first:-', 'second:-', 'first:next']);
        expect(collection.waitingForOwner, isFalse);
        expect(collection.completed, 2);
        expect(intent.value, 'null');
        collection.dispose();
        sources.dispose();
        auth.dispose();
      },
    );
  });
}

/// A lease whose first page hands Feishu to the computer.
class _GateAfterPage extends Lease {
  _GateAfterPage(this.handOver);
  final void Function() handOver;
  var _done = false;
  @override
  Future<void> progress(int units, String phase) async {
    if (_done) return;
    _done = true;
    handOver();
  }
}
