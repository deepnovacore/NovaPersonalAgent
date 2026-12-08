import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/settings_sync.dart';
import 'package:nova_mobile/sync/space_logs.dart';
import 'package:nova_mobile/sync/space_sync.dart';

// 14 against a real relay: NOVA_TEST_HUB=http://127.0.0.1:<port>, started with
// relay/scripts/serve-dev.mjs. Skipped otherwise.

class _MemoryBindings implements BindingStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

class _Settings implements SettingsBinding {
  final values = <String, Object?>{};
  @override
  Map<String, Object?> read() => Map.of(values);
  @override
  Future<void> write(Map<String, Object?> next) async => values.addAll(next);
}

class _Device {
  _Device(this.name)
    : dir = Directory.systemTemp.createTempSync('nova-conv-$name-');
  final String name;
  final Directory dir;
  final bindings = _MemoryBindings();
  final settings = _Settings();
  late final store = ConversationStore(
    FileLifePersistence(File('${dir.path}/local-conversations-v1.json')),
    files: DirectoryConversationFiles(Directory('${dir.path}/conversations')),
  );
  late Ledger ledger;

  Future<void> openLedger(SpaceSync sync, {bool join = false}) async {
    ledger = Ledger(
      FileLifePersistence(File('${dir.path}/ledger-v1.json')),
      space: name,
      syncSetup: sync,
    );
    await ledger.open();
    await ledger.startSync(join: join ? const JoinStart() : null);
    SpaceLogs.attach(sync, store: store, directory: dir, settings: settings);
  }

  List<String> texts() => [
    for (final m
        in store.conversation(ConversationStore.mainId)['messages'] as List)
      '${m['role']}:${m['content']}',
  ];
}

void main() {
  final hub = Platform.environment['NOVA_TEST_HUB'];

  test(
    'conversations and settings cross a real hub',
    () async {
      final a = _Device('a'), b = _Device('b');
      await a.store.open();
      await a.store.ensureMain();
      await a.store.append(ConversationStore.mainId, {
        'role': 'user',
        'content': 'I live in Hangzhou',
      });
      a.settings.values['user_name'] = '小雨';
      final (syncA, _) = await SpaceSync.create(
        localSpace: 'a',
        hubUrl: hub!,
        store: a.bindings,
        directory: a.dir,
      );
      await a.openLedger(syncA);
      await syncA.syncLedger(a.ledger);
      expect(syncA.lastError, isNull);

      await b.store.open();
      await b.store.ensureMain();
      final invitation = await syncA.invite();
      final pending = await SpaceSync.requestJoin(invitation);
      await syncA.admit((await syncA.joinRequests()).single);
      final syncB = (await pending.poll(
        localSpace: 'b',
        store: b.bindings,
        directory: b.dir,
      ))!;
      await b.openLedger(syncB, join: true);
      await syncB.syncLedger(b.ledger);
      expect(syncB.lastError, isNull);
      expect(b.texts(), ['user:I live in Hangzhou']);
      expect(b.settings.values['user_name'], '小雨');

      // Both speak before either syncs: the hub decides the order.
      await b.store.append(ConversationStore.mainId, {
        'role': 'user',
        'content': 'from b',
      });
      await a.store.append(ConversationStore.mainId, {
        'role': 'user',
        'content': 'from a',
      });
      await syncB.syncLedger(b.ledger);
      await syncA.syncLedger(a.ledger);
      await syncB.syncLedger(b.ledger);
      expect(syncA.lastError, isNull);
      expect(a.texts(), [
        'user:I live in Hangzhou',
        'user:from b',
        'user:from a',
      ]);
      expect(b.texts(), a.texts());

      // The phone's files survive a restart with the same order.
      final reopened = ConversationStore(
        FileLifePersistence(File('${b.dir.path}/local-conversations-v1.json')),
        files: DirectoryConversationFiles(
          Directory('${b.dir.path}/conversations'),
        ),
      );
      await reopened.open();
      expect(
        [
          for (final m
              in reopened.conversation(ConversationStore.mainId)['messages']
                  as List)
            m['content'],
        ],
        ['I live in Hangzhou', 'from b', 'from a'],
      );
    },
    skip: hub == null ? 'set NOVA_TEST_HUB' : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
