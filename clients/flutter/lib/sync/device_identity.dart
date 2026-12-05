import 'dart:typed_data';

import '../ledger/sync.dart';
import 'member_chain.dart';
import 'sync_crypto.dart';

/// The sync engine's identity (11 §1) for this device in one Space: its key
/// pairs, the member chain for everyone's public keys, and the content keys
/// it has received.
class DeviceSyncIdentity implements SyncIdentity {
  DeviceSyncIdentity({
    required this.device,
    required this.keys,
    required this.chain,
    required this._contentKeys,
  });

  @override
  final String device;
  final KeyPairs keys;
  MemberChain chain;
  final Map<int, Uint8List> _contentKeys;

  /// Signing keys of every device ever admitted: records of a device written
  /// before it was removed stay valid.
  final _admitted = <String, String>{};

  Map<int, Uint8List> get contentKeys => Map.unmodifiable(_contentKeys);

  /// Takes a newer chain and the keys delivered in it.
  void update(MemberChain next, Map<int, Uint8List> delivered) {
    chain = next;
    _contentKeys.addAll(delivered);
  }

  String? _signingX(String from) {
    final member = chain.members[from];
    if (member != null) {
      return _admitted[from] = member.signingPublic['x'] as String;
    }
    if (_admitted[from] case final x?) return x;
    // A removed device: find it in the records.
    for (final jws in chain.records) {
      final (record, _) = MemberChain.decode(jws);
      final d = record['device'];
      if (d is Map && d['device'] == from) {
        return _admitted[from] = (d['signingPublicKey'] as Map)['x'] as String;
      }
    }
    return null;
  }

  @override
  String creator() => chain.creator;

  @override
  int epoch() => chain.epoch;

  Uint8List _key(int epoch) =>
      _contentKeys[epoch] ?? (throw MissingKey('epoch $epoch'));

  @override
  String seal(int epoch, String ad, String plaintext) =>
      sealRecord(_key(epoch), ad, plaintext);

  @override
  String? open(int epoch, String ad, String body) =>
      openRecord(_key(epoch), ad, body);

  @override
  String sign(Json unsignedEntry) =>
      signDetached(entryPayload(unsignedEntry), keys.seed, 'nova-log+jws');

  @override
  String signSnapshot(Json unsignedSnapshot) => signDetached(
    snapshotPayload(unsignedSnapshot),
    keys.seed,
    'nova-snapshot+jws',
  );

  @override
  bool knows(String device) => _signingX(device) != null;

  @override
  bool verify(HubEntry entry) {
    final x = _signingX(entry['from'] as String);
    return x != null &&
        verifyDetached(
          entry['sig'] as String,
          entryPayload(entry),
          x,
          'nova-log+jws',
        );
  }

  @override
  bool verifySnapshot(HubSnapshot snapshot) {
    final x = _signingX(snapshot['from'] as String);
    return x != null &&
        verifyDetached(
          snapshot['sig'] as String,
          snapshotPayload(snapshot),
          x,
          'nova-snapshot+jws',
        );
  }
}
