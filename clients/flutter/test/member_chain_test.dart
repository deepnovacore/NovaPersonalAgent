import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/background_owner.dart';
import 'package:nova_mobile/sync/member_chain.dart';
import 'package:nova_mobile/sync/space_sync.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';

// 12 §1: the member chain's invariants as a device checks them, and the
// recovery flow against an in-process chain hub.

class _Party {
  _Party(this.device) : keys = KeyPairs.generate();
  final String device;
  final KeyPairs keys;
  ChainMember get member =>
      ChainMember(device, keys.signingPublic, keys.encryptionPublic);
}

Matcher _fails(String code) =>
    throwsA(isA<ChainFailure>().having((f) => f.code, 'code', code));

/// A record with [fields] over the chain head, signed by [seed].
String _signed(
  MemberChain chain,
  Map<String, dynamic> fields,
  List<int> seed,
) => signCompact(
  jsonEncode({
    'v': 1,
    'space': chain.space,
    'index': chain.length,
    'prev': chain.head,
    'at': 1,
    ...fields,
  }),
  seed,
  chainType,
);

class _MemoryBindings implements BindingStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

/// Serves `GET/POST /v1/chain` over [records]; [beforeAppend] runs before
/// each append is checked.
Future<HttpServer> _chainHub(
  List<String> records, {
  void Function()? beforeAppend,
  HttpServer? server,
}) async {
  server ??= await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final response = request.response..headers.contentType = ContentType.json;
    if (request.method == 'GET') {
      response.write(
        jsonEncode({'records': records, 'length': records.length}),
      );
    } else {
      final body = jsonDecode(await utf8.decodeStream(request)) as Map;
      beforeAppend?.call();
      try {
        MemberChain.replay(records).apply(body['record'] as String);
        records.add(body['record'] as String);
        response.write('{}');
      } on ChainFailure catch (failure) {
        response
          ..statusCode = 409
          ..write(jsonEncode({'error': failure.code}));
      }
    }
    await response.close();
  });
  return server;
}

void main() {
  final a = _Party('A'), b = _Party('B'), c = _Party('C');
  final recovery = KeyPairs.generate();
  late String genesis;
  late MemberChain chain;

  setUp(() {
    genesis = MemberChain.genesis(
      creator: a.member,
      creatorKeys: a.keys,
      recovery: recovery,
      contentKey: randomBytes(32),
    );
    chain = MemberChain.replay([genesis]);
    chain.apply(
      chain.add(
        signer: 'A',
        signerKeys: a.keys,
        device: b.member,
        keys: {1: randomBytes(32)},
      ),
    );
  });

  group('chain invariants', () {
    test('a removed device cannot rejoin, nor its key under a new id', () {
      chain.apply(
        chain.remove(
          signer: 'A',
          signerKeys: a.keys,
          device: 'B',
          newKey: randomBytes(32),
        ),
      );
      final again = chain.add(
        signer: 'A',
        signerKeys: a.keys,
        device: b.member,
        keys: {2: randomBytes(32)},
      );
      expect(() => chain.apply(again), _fails('device_exists'));
      final renamed = chain.add(
        signer: 'A',
        signerKeys: a.keys,
        device: ChainMember(
          'B2',
          b.keys.signingPublic,
          b.keys.encryptionPublic,
        ),
        keys: {2: randomBytes(32)},
      );
      expect(() => chain.apply(renamed), _fails('device_exists'));
    });

    test('adding an existing member cannot replace its key', () {
      final record = chain.add(
        signer: 'A',
        signerKeys: a.keys,
        device: ChainMember('B', c.keys.signingPublic, c.keys.encryptionPublic),
        keys: {1: randomBytes(32)},
      );
      expect(() => chain.apply(record), _fails('device_exists'));
    });

    test('only the recovery key signs recover, and never anything else', () {
      final byMember = _signed(chain, {
        'kind': 'recover',
        'signer': 'A',
        'device': c.member.toJson(),
        'epoch': 2,
        'keys': <String, dynamic>{},
      }, a.keys.seed);
      expect(() => chain.apply(byMember), _fails('invalid_signature'));
      final byRecovery = _signed(chain, {
        'kind': 'add',
        'signer': recoveryRecipient,
        'device': c.member.toJson(),
        'keys': <String, dynamic>{},
      }, recovery.seed);
      expect(() => chain.apply(byRecovery), _fails('invalid_signature'));
    });

    test('a rekey moves the epoch by exactly one; an add keeps it', () {
      final skip = _signed(chain, {
        'kind': 'rekey',
        'signer': 'A',
        'epoch': 3,
        'keys': <String, dynamic>{},
      }, a.keys.seed);
      expect(() => chain.apply(skip), _fails('invalid_chain_epoch'));
      final back = _signed(chain, {
        'kind': 'add',
        'signer': 'A',
        'device': c.member.toJson(),
        'epoch': 1,
        'keys': <String, dynamic>{},
      }, a.keys.seed);
      expect(() => chain.apply(back), _fails('invalid_chain_epoch'));
    });

    test(
      'a second genesis, an unknown kind and the last member are refused',
      () {
        final second = _signed(chain, {
          'kind': 'genesis',
          'signer': 'A',
          'device': c.member.toJson(),
        }, a.keys.seed);
        expect(() => chain.apply(second), _fails('invalid_chain_record'));
        chain.apply(
          chain.remove(
            signer: 'A',
            signerKeys: a.keys,
            device: 'B',
            newKey: randomBytes(32),
          ),
        );
        final last = chain.remove(
          signer: 'A',
          signerKeys: a.keys,
          device: 'A',
          newKey: randomBytes(32),
        );
        expect(() => chain.apply(last), _fails('last_member'));
      },
    );

    test('keysFor takes a delivery only for this Space and its epoch', () {
      final key = randomBytes(32);
      final record = _signed(chain, {
        'kind': 'rekey',
        'signer': 'A',
        'epoch': 2,
        'keys': {
          'B': wrapForRecipient({
            'v': 1,
            'space': chain.space,
            'epoch': 5,
            'recipient': 'B',
            'key': b64u(key),
          }, b.keys.encryptionPublic),
          'A': wrapForRecipient({
            'v': 1,
            'space': 'another',
            'epoch': 2,
            'recipient': 'A',
            'key': b64u(key),
          }, a.keys.encryptionPublic),
        },
      }, a.keys.seed);
      chain.apply(record);
      expect(chain.epoch, 2);
      expect(chain.keysFor('B', b.keys.encryption).keys, [1]);
      expect(chain.keysFor('A', a.keys.encryption).keys, [1]);
    });
  });

  group('recover', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('nova-recover-'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<SpaceSync> recoverOn(HttpServer server, String space, String code) =>
        SpaceSync.recover(
          localSpace: 'local',
          hubUrl: 'http://127.0.0.1:${server.port}',
          hubSpace: space,
          code: code,
          store: _MemoryBindings(),
          directory: dir,
        );

    test('takes the code as typed and retries a chain conflict once', () async {
      final code = newRecoveryCode();
      final keys = recoveryKeys(code);
      final records = [
        MemberChain.genesis(
          creator: a.member,
          creatorKeys: a.keys,
          recovery: keys,
          contentKey: randomBytes(32),
        ),
      ];
      var appends = 0;
      final server = await _chainHub(
        records,
        beforeAppend: () {
          // Another member's write lands first.
          if (appends++ > 0) return;
          final now = MemberChain.replay(records);
          records.add(
            now.add(
              signer: 'A',
              signerKeys: a.keys,
              device: b.member,
              keys: {1: randomBytes(32)},
            ),
          );
        },
      );
      addTearDown(() => server.close(force: true));
      final space = MemberChain.replay(records).space;
      final sync = await recoverOn(
        server,
        space,
        ' ${formatRecoveryCode(code).toLowerCase()} ',
      );
      expect(appends, 2);
      expect(sync.chain.members.keys, containsAll(['A', 'B', sync.device]));
      expect(sync.identity.contentKeys.keys, containsAll([1, 2]));
    });

    test('a hub serving another Space is refused', () async {
      final code = newRecoveryCode();
      final keys = recoveryKeys(code);
      // A hub-made genesis carrying the (public) recovery key.
      final forged = [
        MemberChain.genesis(
          creator: c.member,
          creatorKeys: c.keys,
          recovery: keys,
          contentKey: randomBytes(32),
        ),
      ];
      final server = await _chainHub(forged);
      addTearDown(() => server.close(force: true));
      await expectLater(
        recoverOn(server, 'the-real-space', code),
        _fails('chain_forked'),
      );
    });

    test('an invalid code is refused before the hub', () async {
      final server = await _chainHub([genesis]);
      addTearDown(() => server.close(force: true));
      await expectLater(
        recoverOn(server, chain.space, 'not a code'),
        _fails('wrong_recovery_code'),
      );
    });
  });

  group('leave a deleted Space', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('nova-leave-'));
    tearDown(() => dir.deleteSync(recursive: true));

    /// B's binding of the Space in [records], on the hub at [port].
    _MemoryBindings bindingOfB(List<String> records, int port) =>
        _MemoryBindings()
          ..values['nova.sync.binding.local'] = jsonEncode({
            'v': 1,
            'hub': 'http://127.0.0.1:$port',
            'space': MemberChain.replay(records).space,
            'device': 'B',
            'keys': {
              'signing': b.keys.signing,
              'encryption': b.keys.encryption,
            },
            'content_keys': {'1': b64u(randomBytes(32))},
            'chain': records,
          });

    test('a device signs its own remove, and the others accept it', () {
      chain.apply(
        chain.remove(
          signer: 'B',
          signerKeys: b.keys,
          device: 'B',
          newKey: randomBytes(32),
        ),
      );
      // Another member replaying the chain sees B gone, and the new key
      // reaches only who stays.
      final seen = MemberChain.replay(chain.records);
      expect(seen.members.keys, ['A']);
      expect(seen.removedBy['B'], 'B');
      expect(seen.keysFor('A', a.keys.encryption).keys, contains(2));
      expect(seen.keysFor('B', b.keys.encryption).keys, isNot(contains(2)));
    });

    test('takes this device off the chain, then forgets the binding', () async {
      final records = [...chain.records];
      final server = await _chainHub(records);
      addTearDown(() => server.close(force: true));
      final store = bindingOfB(records, server.port);
      final left = await SpaceSync.leave('local', store: store, directory: dir);
      expect(left, isTrue);
      expect(MemberChain.replay(records).members.keys, ['A']);
      expect(store.values.containsKey('nova.sync.binding.local'), isFalse);
    });

    test('offline: keeps the binding, and the next try sends it', () async {
      final records = [...chain.records];
      final server = await _chainHub(records);
      final port = server.port;
      await server.close(force: true);
      final store = bindingOfB(records, port);
      expect(
        await SpaceSync.leave('local', store: store, directory: dir),
        isFalse,
      );
      expect(store.values.containsKey('nova.sync.binding.local'), isTrue);
      expect(records, hasLength(2));

      // Back online on the same address.
      final again = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      final hub = await _chainHub(records, server: again);
      addTearDown(() => hub.close(force: true));
      expect(
        await SpaceSync.leave('local', store: store, directory: dir),
        isTrue,
      );
      expect(MemberChain.replay(records).members.keys, ['A']);
      expect(store.values.containsKey('nova.sync.binding.local'), isFalse);
    });

    test('the sole member just forgets the binding', () async {
      final records = [genesis];
      final server = await _chainHub(records);
      addTearDown(() => server.close(force: true));
      final store = _MemoryBindings()
        ..values['nova.sync.binding.local'] = jsonEncode({
          'v': 1,
          'hub': 'http://127.0.0.1:${server.port}',
          'space': chain.space,
          'device': 'A',
          'keys': {'signing': a.keys.signing, 'encryption': a.keys.encryption},
          'content_keys': {'1': b64u(randomBytes(32))},
          'chain': records,
        });
      expect(
        await SpaceSync.leave('local', store: store, directory: dir),
        isTrue,
      );
      expect(records, hasLength(1));
      expect(store.values, isEmpty);
    });
  });

  test('an owner decision dated in the future has expired', () {
    final dir = Directory.systemTemp.createTempSync('nova-owner-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/sync-owner.json');
    void write(DateTime at) => file.writeAsStringSync(
      jsonEncode({
        'all': true,
        'extraction': true,
        'sole': false,
        'at': at.millisecondsSinceEpoch,
      }),
    );
    write(DateTime.now());
    expect(SpaceSync.cachedOwns(dir, BackgroundWork.all), isTrue);
    // Written before the clock was set back a day.
    write(DateTime.now().add(const Duration(days: 1)));
    expect(SpaceSync.cachedOwns(dir, BackgroundWork.all), isFalse);
  });
}
