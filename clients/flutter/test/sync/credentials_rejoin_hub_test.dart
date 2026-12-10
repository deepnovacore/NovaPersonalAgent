import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/credentials_log.dart';
import 'package:nova_mobile/sync/space_logs.dart';
import 'package:nova_mobile/sync/space_sync.dart';

// 17 against a real relay: NOVA_TEST_HUB=http://127.0.0.1:<port>, started with
// relay/scripts/serve-dev.mjs. Skipped otherwise.

class _MemoryBindings implements BindingStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

class _Keys implements CredentialBinding {
  final values = <String, LocalCredential>{};
  @override
  Future<Map<String, LocalCredential>> read() async => Map.of(values);
  @override
  Future<void> write(Map<String, LocalCredential?> next) async {
    for (final MapEntry(:key, :value) in next.entries) {
      value == null ? values.remove(key) : values[key] = value;
    }
  }
}

class _Device {
  _Device(this.name)
    : dir = Directory.systemTemp.createTempSync('nova-cred-$name-');
  final String name;
  final Directory dir;
  final bindings = _MemoryBindings();
  final keys = _Keys();
  late final store = ConversationStore(
    FileLifePersistence(File('${dir.path}/local-conversations-v1.json')),
    files: DirectoryConversationFiles(Directory('${dir.path}/conversations')),
  );
  late Ledger ledger;
  late SpaceLogs logs;

  Future<void> open(SpaceSync sync, {bool join = false}) async {
    await store.open();
    await store.ensureMain();
    ledger = Ledger(
      FileLifePersistence(File('${dir.path}/ledger-v1.json')),
      space: name,
      syncSetup: sync,
    );
    await ledger.open();
    await ledger.startSync(join: join ? const JoinStart() : null);
    logs = SpaceLogs.attach(sync, store: store, directory: dir);
    await logs.attachCredentials(keys);
  }

  /// As after an app restart: the logs read their files again.
  Future<void> reattach(SpaceSync sync) async {
    logs.detach();
    logs = SpaceLogs.attach(sync, store: store, directory: dir);
    await logs.attachCredentials(keys);
  }
}

void main() {
  final hub = Platform.environment['NOVA_TEST_HUB'];
  const endpoint = 'https://api.deepseek.com';
  final id = apiKeyId(endpoint);

  test(
    'each device keeps its own engine file: no removals from another\'s, no lost changes',
    () async {
      // One keychain for both, as when a phone joins a Space again under a
      // new device id and the earlier join's local Space is still there.
      FlutterSecureStorage.setMockInitialValues({});
      final a = _Device('a'), b = _Device('b');
      a.keys.values[id] = (
        kind: 'api_key',
        value: {'endpoint': endpoint, 'key': 'sk-secret-1'},
      );
      final (syncA, _) = await SpaceSync.create(
        localSpace: 'a',
        hubUrl: hub!,
        store: a.bindings,
        directory: a.dir,
      );
      await a.open(syncA);
      await syncA.syncLedger(a.ledger);
      expect(syncA.lastError, isNull);

      final invitation = await syncA.invite();
      final pending = await SpaceSync.requestJoin(invitation);
      await syncA.admit((await syncA.joinRequests()).single);
      final syncB = (await pending.poll(
        localSpace: 'b',
        store: b.bindings,
        directory: b.dir,
      ))!;
      expect(syncB.device, isNot(syncA.device));
      await b.open(syncB, join: true);
      await syncB.syncLedger(b.ledger);
      expect(syncB.lastError, isNull);
      // B takes the Space's value instead of reading A's baseline as its own.
      expect(b.keys.values[id]?.value['key'], 'sk-secret-1');
      expect(b.logs.credentials!.entries[id]?['deleted'], isNot(true));

      await syncA.syncLedger(a.ledger);
      expect(syncA.lastError, isNull);
      expect(a.keys.values[id]?.value['key'], 'sk-secret-1');

      // A→B→A: A's key changes while B syncs; A restarts and still holds its
      // own baselines, so its change goes out instead of being overwritten.
      a.keys.values[id] = (
        kind: 'api_key',
        value: {'endpoint': endpoint, 'key': 'sk-secret-2'},
      );
      await syncB.syncLedger(b.ledger);
      expect(syncB.lastError, isNull);
      await a.reattach(syncA);
      await syncA.syncLedger(a.ledger);
      expect(syncA.lastError, isNull);
      expect(a.keys.values[id]?.value['key'], 'sk-secret-2');
      await syncB.syncLedger(b.ledger);
      expect(b.keys.values[id]?.value['key'], 'sk-secret-2');
    },
    skip: hub == null ? 'set NOVA_TEST_HUB' : false,
  );
}
