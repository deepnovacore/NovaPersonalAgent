import 'dart:convert';
import 'dart:io';

import 'package:nova_mobile/sync/member_chain.dart';
import 'package:nova_mobile/sync/space_sync.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';

class _Bindings implements BindingStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

/// A one-member Space's [SpaceSync], built offline: its hub never answers.
Future<SpaceSync> offlineSpaceSync() async {
  final keys = KeyPairs.generate();
  final contentKey = randomBytes(32);
  final genesis = MemberChain.genesis(
    creator: ChainMember('me', keys.signingPublic, keys.encryptionPublic),
    creatorKeys: keys,
    recovery: recoveryKeys(newRecoveryCode()),
    contentKey: contentKey,
  );
  final store = _Bindings()
    ..values['nova.sync.binding.offline'] = jsonEncode({
      'v': 1,
      'hub': 'https://hub.invalid',
      'space': MemberChain.replay([genesis]).space,
      'device': 'me',
      'keys': {'signing': keys.signing, 'encryption': keys.encryption},
      'content_keys': {'1': b64u(contentKey)},
      'chain': [genesis],
    });
  return (await SpaceSync.load(
    'offline',
    store: store,
    directory: Directory.systemTemp,
  ))!;
}
