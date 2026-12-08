import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/join_merge.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_news.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/sync/member_chain.dart';
import 'package:nova_mobile/sync/space_sync.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_life_test.dart' show MemoryLifePersistence;

// 11 §10.1: a binding the join page saved is adopted only as the user
// decided. One never decided is dropped like a cancel, even when this
// device's ledger is empty: its settings were never compared.

const _space = SpaceRecord(
  id: 'saved-binding',
  name: 'Saved binding',
  mode: SpaceMode.standalone,
);

/// A binding for a device another one admitted (not the creator), as
/// `PendingJoin.poll` saves it, built offline.
String _joinedBinding() {
  final creatorKeys = KeyPairs.generate();
  final contentKey = randomBytes(32);
  final genesis = MemberChain.genesis(
    creator: ChainMember(
      'creator',
      creatorKeys.signingPublic,
      creatorKeys.encryptionPublic,
    ),
    creatorKeys: creatorKeys,
    recovery: recoveryKeys(newRecoveryCode()),
    contentKey: contentKey,
  );
  final keys = KeyPairs.generate();
  final first = MemberChain.replay([genesis]);
  final admitted = first.add(
    signer: 'creator',
    signerKeys: creatorKeys,
    device: ChainMember('joiner', keys.signingPublic, keys.encryptionPublic),
    keys: {1: contentKey},
  );
  return jsonEncode({
    'v': 1,
    'hub': 'https://hub.invalid',
    'space': first.space,
    'device': 'joiner',
    'keys': {'signing': keys.signing, 'encryption': keys.encryption},
    'content_keys': {'1': b64u(contentKey)},
    'chain': [genesis, admitted],
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  Directory spaceDir() => Directory('${root.path}/spaces/${_space.id}');
  const bindingKey = 'nova.sync.binding.${'saved-binding'}';

  setUp(() async {
    root = await Directory.systemTemp.createTemp('saved-binding-');
    SharedPreferences.setMockInitialValues({'language': 'en'});
    FlutterSecureStorage.setMockInitialValues({bindingKey: _joinedBinding()});
    SpaceStorage.active = _space;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
    await spaceDir().create(recursive: true);
  });
  tearDown(() async {
    SpaceStorage.active = null;
    await root.delete(recursive: true);
  });

  LifeHost host() => LifeHost(
    newsRepository: LocalNews(MemoryLifePersistence(), sources: const []),
  );

  test(
    'an undecided join is dropped even with nothing here to merge',
    () async {
      final life = host();
      addTearDown(life.dispose);
      final ledger = await life.openLedger();
      expect(ledger, isNotNull);
      expect(hasJoinContent(ledger!.state), isFalse);
      // Opening dropped the binding: no sync, and Add device starts clean.
      expect(life.sync, isNull);
      expect(ledger.syncLedger, isNull);
      expect(await const KeychainBindingStore().read(bindingKey), isNull);
      expect(await life.adoptSavedBinding(), isFalse);
    },
  );

  test('a decided join, even an empty decision, is kept', () async {
    await saveJoinPlan(
      spaceDir(),
      const JoinPlan(merge: null, forget: [], days: []),
      null,
    );
    final life = host();
    addTearDown(life.dispose);
    final ledger = await life.openLedger();
    expect(ledger!.syncLedger, isNotNull);
    expect(await const KeychainBindingStore().read(bindingKey), isNotNull);
    // The decision is used once.
    expect(loadJoinPlan(spaceDir()), isNull);
  });
}
