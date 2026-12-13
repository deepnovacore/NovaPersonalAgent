import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/ledger/replay.dart' show Json;
import 'package:nova_mobile/ledger/sync.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/background_owner.dart';
import 'package:nova_mobile/sync/device_calls.dart';
import 'package:nova_mobile/sync/hub_client.dart';
import 'package:nova_mobile/sync/member_chain.dart';
import 'package:nova_mobile/sync/op_log.dart';
import 'package:nova_mobile/sync/sources_log.dart';
import 'package:nova_mobile/sync/space_sync.dart';
import 'package:nova_mobile/sync/sync_crypto.dart' hide Json;

import '../support/offline_space_sync.dart';
import '../support/sync_fake_hub.dart';

// Against a real relay: NOVA_TEST_HUB=http://127.0.0.1:<port>, started with
// relay/scripts/serve-dev.mjs (open chain-Space creation). Skipped otherwise.

class _MemoryBindings implements BindingStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

Map<String, dynamic> _put(String entry, String text) => {
  'entry': entry,
  'kind': 'fact',
  'origin': 'stated',
  'content': {'text': text},
  'evidence': <dynamic>[],
};

Map<String, dynamic> _todo(String title) => {
  'request': 'req-$title',
  'input': {'op': 'create', 'kind': 'todo', 'title': title},
};

class _Device {
  _Device(this.name)
    : dir = Directory.systemTemp.createTempSync('nova-sync-$name-');
  final String name;
  final Directory dir;
  final bindings = _MemoryBindings();
  Ledger? ledger;
  SpaceSync? sync;

  Future<Ledger> open() async {
    final l = Ledger(
      FileLifePersistence(File('${dir.path}/ledger-v1.json')),
      space: name,
      syncSetup: sync,
    );
    await l.open();
    expect(l.available, isTrue, reason: '$name ledger');
    return ledger = l;
  }

  Future<void> reopen() async {
    await ledger?.close();
    await open();
  }

  List<String> texts() => [
    for (final e in ledger!.entries.values)
      ((e as Map)['content'] as Map)['text'] as String,
  ]..sort();

  List<String> todos() => [
    for (final t in (ledger!.life['todos'] as List))
      (t as Map)['title'] as String,
  ]..sort();
}

void main() {
  final hub = Platform.environment['NOVA_TEST_HUB'];

  test('unbinding with the Space directory removes the log files and the '
      'settings marker too', () async {
    final dir = Directory.systemTemp.createTempSync('nova-unbind-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const files = [
      'sync-owner.json',
      'conversation-sync.json',
      'settings-sync.json',
      'settings-push',
      'work-sync.json',
      'sources-sync.json',
      'schedule-sync.json',
      'space-tasks-delivered.json',
      'join-plan.json',
    ];
    for (final f in [...files, 'keep.json']) {
      File('${dir.path}/$f').writeAsStringSync('{}');
    }
    // The credentials engine file is in the keychain under the Space id and
    // this device's id; another device's, or another Space's, stays.
    final store = _MemoryBindings()
      ..values['nova.sync.binding.s'] = '{"space":"hub-1","device":"d1"}'
      ..values[SpaceSync.credentialsStorageKey('hub-1', 'd1')] = '{}'
      ..values[SpaceSync.legacyCredentialsStorageKey('hub-1')] = '{}'
      ..values[SpaceSync.credentialsStorageKey('hub-1', 'd2')] = '{}'
      ..values[SpaceSync.credentialsStorageKey('hub-2', 'd1')] = '{}';
    await SpaceSync.unbind('s', store, directory: dir);
    expect(dir.listSync().map((e) => e.uri.pathSegments.last), ['keep.json']);
    expect(store.values.keys, [
      SpaceSync.credentialsStorageKey('hub-1', 'd2'),
      SpaceSync.credentialsStorageKey('hub-2', 'd1'),
    ]);
  });

  test('the members\' kinds outlive the process: a computer is known before '
      'the first round reads them again', () async {
    final keys = KeyPairs.generate(), mac = KeyPairs.generate();
    final contentKey = randomBytes(32);
    final genesis = MemberChain.genesis(
      creator: ChainMember('me', keys.signingPublic, keys.encryptionPublic),
      creatorKeys: keys,
      recovery: recoveryKeys(newRecoveryCode()),
      contentKey: contentKey,
    );
    final added = MemberChain.replay([genesis]).add(
      signer: 'me',
      signerKeys: keys,
      device: ChainMember('mac', mac.signingPublic, mac.encryptionPublic),
      keys: {1: contentKey},
    );
    final store = _MemoryBindings()
      ..values['nova.sync.binding.s'] = jsonEncode({
        'v': 1,
        'hub': 'https://hub.invalid',
        'space': MemberChain.replay([genesis]).space,
        'device': 'me',
        'keys': {'signing': keys.signing, 'encryption': keys.encryption},
        'content_keys': {'1': b64u(contentKey)},
        'chain': [genesis, added],
      });
    final dir = Directory.systemTemp.createTempSync('nova-kinds-');
    addTearDown(() => dir.deleteSync(recursive: true));
    Future<SpaceSync> load() async {
      final sync = (await SpaceSync.load('s', store: store, directory: dir))!;
      addTearDown(sync.dispose);
      return sync;
    }

    expect((await load()).hasComputer, isFalse);
    File('${dir.path}/sync-owner.json').writeAsStringSync(
      jsonEncode({
        'all': false,
        'extraction': false,
        'sole': false,
        'at': DateTime.now().millisecondsSinceEpoch,
        'kinds': {'me': 'phone', 'mac': 'desktop'},
      }),
    );
    expect((await load()).hasComputer, isTrue);
  });

  test('the hub keeps the source and derived logs', () {
    expect(SpaceSync.hubLogs, containsAll(['sources', 'derived']));
    expect(SpaceSync.optionalHubLogs, {'sources', 'derived'});
  });

  test('a hub that does not know an optional log yet leaves the round '
      'synced; any other refusal still stops it', () async {
    final keys = Keyring();
    final fake = FakeHub('s');
    OpLog log(String name, LogModel model) => OpLog.open(
      name: name,
      space: 's',
      model: model,
      options: OpLogOptions(identity: FakeIdentity('d1', keys), save: (_) {}),
    );
    final sources = log(
      'sources',
      SourcesSyncModel(read: (_) async => const {}),
    );
    final derived = log(
      'derived',
      SourcesSyncModel(read: (_) async => const {}),
    );
    final work = log('work', SourcesSyncModel(read: (_) async => const {}));
    Hub hub(String name) =>
        name == 'work' ? fake.as('d1') : const _Refusing('invalid_log');
    expect(await SpaceSync.syncLogs([sources, derived, work], hub), isNull);
    expect(work.caughtUp, isTrue);

    Hub refusingAll(String name) => const _Refusing('invalid_log');
    final stopped = await SpaceSync.syncLogs([work], refusingAll);
    expect((stopped as HubFailure).code, 'invalid_log');
    final other = await SpaceSync.syncLogs([
      sources,
    ], (_) => const _Refusing('forbidden'));
    expect((other as HubFailure).code, 'forbidden');
  });

  test('a hub too old for sources and derived is remembered for the page, '
      'once, and forgotten once they sync', () async {
    final keys = Keyring();
    final fake = FakeHub('s');
    OpLog log(String name) => OpLog.open(
      name: name,
      space: 's',
      model: SourcesSyncModel(read: (_) async => const {}),
      options: OpLogOptions(identity: FakeIdentity('d1', keys), save: (_) {}),
    );
    final sources = log('sources'),
        derived = log('derived'),
        work = log('work');
    var old = true;
    Hub hub(String name) =>
        old && name != 'work' ? const _Refusing('invalid_log') : fake.as('d1');
    final missing = <String>{};
    expect(
      await SpaceSync.syncLogs([sources, derived, work], hub, missing: missing),
      isNull,
      reason: 'the round still succeeds',
    );
    expect(missing, {'sources', 'derived'});

    final sync = await offlineSpaceSync();
    addTearDown(sync.dispose);
    final printed = <String?>[];
    final saved = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add(message);
    addTearDown(() => debugPrint = saved);
    var notified = 0;
    sync.addListener(() => notified++);
    expect(sync.hubMissingLogs, isEmpty);
    sync.noteHubMissing(missing);
    sync.noteHubMissing({...missing});
    expect(sync.hubMissingLogs, ['derived', 'sources']);
    expect(printed, ['space-sync: hub_outdated logs=derived,sources']);
    expect(notified, 1);

    old = false;
    await SpaceSync.syncLogs([sources, derived, work], hub, missing: missing);
    expect(missing, isEmpty);
    sync.noteHubMissing(missing);
    expect(sync.hubMissingLogs, isEmpty);
    expect(printed.last, 'space-sync: hub_outdated cleared');
    expect(notified, 2);
  });

  test(
    'create, invite, admit, join with merge, remove and recover over a real hub',
    () async {
      final a = _Device('a'), b = _Device('b');
      // A has local data before turning sync on: it becomes the genesis.
      await a.open();
      await a.ledger!.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e1', 'tea'),
      );
      await a.ledger!.append(
        type: 'life.apply',
        by: 'user',
        body: _todo('milk'),
      );
      final (syncA, code) = await SpaceSync.create(
        localSpace: 'a',
        hubUrl: hub!,
        store: a.bindings,
        directory: a.dir,
      );
      a.sync = syncA;
      await a.reopen();
      await a.ledger!.startSync();
      await syncA.syncLedger(a.ledger!);
      expect(syncA.lastError, isNull);
      expect(a.ledger!.syncLedger!.reachedGenesis, isTrue);
      expect(a.texts(), ['tea']);

      // B has its own memory: it is merged into the Space it joins.
      await b.open();
      await b.ledger!.append(
        type: 'entry.put',
        by: 'user',
        body: _put('b1', 'coffee'),
      );
      final invitation = JoinInvitation.decode(
        (await syncA.invite()).encode(),
      )!;
      final pending = await SpaceSync.requestJoin(invitation);
      final requests = await syncA.joinRequests();
      expect(requests, hasLength(1));
      final request = requests.single;
      final codeOnA = joinCode(
        invitation.secret,
        Map<String, dynamic>.from(request['signingPublicKey'] as Map),
        Map<String, dynamic>.from(request['encryptionPublicKey'] as Map),
      );
      expect(codeOnA, pending.code);
      // What makes room for the binding runs only once admitted.
      var madeRoom = 0;
      Future<void> beforeBind() async {
        expect(
          await b.bindings.read('nova.sync.binding.b'),
          isNot(contains(invitation.space)),
          reason: 'not yet saved',
        );
        madeRoom++;
      }

      expect(
        await pending.poll(
          localSpace: 'b',
          store: b.bindings,
          directory: b.dir,
          beforeBind: beforeBind,
        ),
        isNull,
      );
      expect(madeRoom, 0);
      await syncA.admit(request);
      final syncB = (await pending.poll(
        localSpace: 'b',
        store: b.bindings,
        directory: b.dir,
        beforeBind: beforeBind,
      ))!;
      expect(madeRoom, 1);
      b.sync = syncB;
      await b.reopen();
      // 11 §10.1: B reads the Space once and decides (no conflicts here).
      final peek = await syncB.peekLedger();
      expect(peek.genesis, isTrue);
      // Read only: not even the counter file next to the binding is written.
      expect(File('${b.dir.path}/sync-counters.json').existsSync(), isFalse);
      expect(joinConflicts(peek.state, b.ledger!.state), isEmpty);
      await b.ledger!.startSync(
        join: JoinStart(
          plan: joinPlan(peek.state, b.ledger!.state, const {}),
          peeked: peek.file,
        ),
      );
      await syncB.syncLedger(b.ledger!);
      expect(syncB.lastError, isNull);
      expect(b.texts(), ['coffee', 'tea']);
      expect(b.todos(), ['milk']);
      await b.ledger!.append(
        type: 'life.apply',
        by: 'user',
        body: _todo('bread'),
      );
      await syncB.syncLedger(b.ledger!);

      await syncA.syncLedger(a.ledger!);
      expect(a.texts(), ['coffee', 'tea']);
      expect(a.todos(), ['bread', 'milk']);

      // S7: both phones were just seen; they agree on one owner, by id.
      final first = ([syncA.device, syncB.device]..sort()).first;
      for (final s in [syncA, syncB]) {
        for (final work in BackgroundWork.values) {
          expect(s.ownerOf(work), first);
          expect(s.owns(work), s.device == first);
        }
      }
      expect(
        SpaceSync.cachedOwns(a.dir, BackgroundWork.all),
        syncA.device == first,
      );

      // A binding survives a restart.
      final reloaded = (await SpaceSync.load(
        'a',
        store: a.bindings,
        directory: a.dir,
      ))!;
      a.sync = reloaded;
      await a.reopen();
      expect(a.texts(), ['coffee', 'tea']);
      await reloaded.syncLedger(a.ledger!);
      expect(reloaded.lastError, isNull);

      // A removes B: B's next round fails and its session is gone, and B
      // lets go of what only a member can use.
      final credentialsKey = SpaceSync.credentialsStorageKey(
        syncB.hubSpace,
        syncB.device,
      );
      await b.bindings.write(credentialsKey, '{"space":"x"}');
      var letGo = 0;
      syncB.onRemoved = () => letGo++;
      await reloaded.remove(syncB.device);
      expect(reloaded.chain.epoch, 2);
      await syncB.syncLedger(b.ledger!);
      expect(syncB.lastError, 'device_removed');
      expect(letGo, 1);
      expect(await b.bindings.read(credentialsKey), isNull);
      await expectLater(
        syncB.session.log('ledger').status(),
        throwsA(isA<HubFailure>()),
      );

      // After the rekey A still writes and reads.
      await a.ledger!.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e2', 'after rekey'),
      );
      await reloaded.syncLedger(a.ledger!);
      expect(reloaded.lastError, isNull);

      // A new phone recovers the Space with the recovery code.
      final c = _Device('c');
      c.sync = await SpaceSync.recover(
        localSpace: 'c',
        hubUrl: hub,
        hubSpace: syncA.hubSpace,
        code: code,
        store: c.bindings,
        directory: c.dir,
      );
      await c.open();
      await c.ledger!.startSync(join: const JoinStart());
      await c.sync!.syncLedger(c.ledger!);
      expect(c.sync!.lastError, isNull);
      expect(c.texts(), ['after rekey', 'coffee', 'tea']);

      // 12 §7: with C attached in the foreground, A's next entry reaches C
      // through the live channel's hint, well before C's minute timer.
      c.sync!.attach(c.ledger!);
      await c.sync!.syncLedger(c.ledger!);
      for (var i = 0; !c.sync!.liveConnected; i++) {
        expect(i, lessThan(50), reason: 'live channel never connected');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await a.ledger!.append(
        type: 'entry.put',
        by: 'user',
        body: _put('e-live', 'live'),
      );
      await reloaded.syncLedger(a.ledger!);
      for (var i = 0; !c.texts().contains('live'); i++) {
        expect(i, lessThan(30), reason: 'C never heard of the new entry');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }

      // 12 §7.1: a sealed call round trip, once A's channel is up too.
      reloaded.attach(a.ledger!);
      for (var i = 0; !reloaded.liveConnected; i++) {
        expect(i, lessThan(50), reason: 'live channel never connected');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(await c.sync!.callDevice(reloaded.device, 'ping', null), {});
      await expectLater(
        c.sync!.callDevice(reloaded.device, 'no.such', null),
        throwsA(
          isA<DeviceCallError>().having(
            (e) => e.code,
            'code',
            'unknown_method',
          ),
        ),
      );
      await expectLater(
        c.sync!.callDevice('nobody', 'ping', null),
        throwsA(
          isA<DeviceCallError>().having((e) => e.code, 'code', 'offline'),
        ),
      );
      reloaded.detach();
      c.sync!.detach();

      // Board official-hub-1205: deleting the server's copy needs the last
      // member. A removes C, then erases; the ledger log is gone.
      await expectLater(
        reloaded.eraseHub(),
        throwsA(isA<HubFailure>().having((e) => e.code, 'code', 'not_sole')),
      );
      await reloaded.remove(c.sync!.device);
      await reloaded.eraseHub();
      final status = await reloaded.session.log('ledger').status();
      expect(status.lastSeq, 0);
    },
    skip: hub == null ? 'set NOVA_TEST_HUB' : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'a phone deleting the Space leaves the chain: the other member drops it',
    () async {
      final mac = _Device('mac'), phone = _Device('phone');
      await mac.open();
      final (syncMac, _) = await SpaceSync.create(
        localSpace: 'mac',
        hubUrl: hub!,
        store: mac.bindings,
        directory: mac.dir,
      );
      final invitation = await syncMac.invite();
      final pending = await SpaceSync.requestJoin(invitation);
      await syncMac.admit((await syncMac.joinRequests()).single);
      final syncPhone = (await pending.poll(
        localSpace: 'phone',
        store: phone.bindings,
        directory: phone.dir,
      ))!;
      expect(syncMac.chain.members, hasLength(2));
      final phoneDevice = syncPhone.device;
      syncPhone.dispose();

      expect(
        await SpaceSync.leave(
          'phone',
          store: phone.bindings,
          directory: phone.dir,
        ),
        isTrue,
      );
      expect(phone.bindings.values, isEmpty);
      await syncMac.refreshChain();
      expect(syncMac.chain.members.keys, [syncMac.device]);
      expect(syncMac.chain.removedBy[phoneDevice], phoneDevice);
      // Printed for the runtime's replay of the same records.
      // ignore: avoid_print
      print('LEAVE_SPACE ${syncMac.hubSpace}');
    },
    skip: hub == null ? 'set NOVA_TEST_HUB' : false,
  );
}

/// A hub that refuses every call with [code].
class _Refusing implements Hub {
  const _Refusing(this.code);
  final String code;
  Never _fail() => throw HubFailure(code, 400);
  @override
  Future<AppendResult> append(Json entry) async => _fail();
  @override
  Future<HubPage?> read(int after, int limit) async => _fail();
  @override
  Future<HubStatus> status() async => _fail();
  @override
  Future<Json?> getSnapshot() async => _fail();
  @override
  Future<String> putSnapshot(Json snapshot, int compactThrough) async =>
      _fail();
  @override
  Future<String> deleteSpace(int expectLastSeq) async => _fail();
}
