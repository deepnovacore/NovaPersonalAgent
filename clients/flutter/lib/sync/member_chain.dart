import 'dart:convert';
import 'dart:typed_data';

import 'sync_crypto.dart';

// 12 §1: the member chain as a device sees it. Records are verified here too:
// the hub can withhold records but not forge them, and a chain shorter than
// one already seen, or forked from it, is damage (11 `broken`).

const recoveryRecipient = 'recovery';
const chainType = 'nova-chain+jws';

class ChainMember {
  const ChainMember(this.device, this.signingPublic, this.encryptionPublic);
  final String device;
  final Json signingPublic, encryptionPublic;

  Json toJson() => {
    'device': device,
    'signingPublicKey': signingPublic,
    'encryptionPublicKey': encryptionPublic,
  };

  static ChainMember fromJson(Json v) => ChainMember(
    v['device'] as String,
    {'kty': 'OKP', 'crv': 'Ed25519', 'x': (v['signingPublicKey'] as Map)['x']},
    {
      'kty': 'EC',
      'crv': 'P-256',
      'x': (v['encryptionPublicKey'] as Map)['x'],
      'y': (v['encryptionPublicKey'] as Map)['y'],
    },
  );
}

class ChainFailure implements Exception {
  const ChainFailure(this.code);
  final String code;
  @override
  String toString() => 'ChainFailure($code)';
}

/// The replayed chain.
class MemberChain {
  MemberChain._(this.records);

  /// The JWS records, index order.
  final List<String> records;
  String space = '';
  String head = '';
  int epoch = 1;
  String creator = '';
  final members = <String, ChainMember>{};
  final removed = <String>{};
  late Json recoverySigning, recoveryEncryption;

  int get length => records.length;

  static MemberChain replay(List<String> records) {
    final chain = MemberChain._([]);
    for (final jws in records) {
      chain.apply(jws);
    }
    return chain;
  }

  static (Json, String) decode(String jws) {
    final parts = jws.split('.');
    if (parts.length != 3) throw const ChainFailure('invalid_chain_record');
    final bytes = unb64u(parts[1]);
    return (
      Map<String, dynamic>.from(jsonDecode(utf8.decode(bytes)) as Map),
      sha256b64u(bytes),
    );
  }

  void apply(String jws) {
    final (record, hash) = decode(jws);
    final kind = record['kind'];
    if (records.isEmpty) {
      if (kind != 'genesis' || record['index'] != 0) {
        throw const ChainFailure('invalid_chain_record');
      }
      final creatorMember = ChainMember.fromJson(record['device'] as Json);
      if (verifyCompact(
            jws,
            creatorMember.signingPublic['x'] as String,
            chainType,
          ) ==
          null) {
        throw const ChainFailure('invalid_signature');
      }
      final recovery = record['recovery'] as Map;
      recoverySigning = Map<String, dynamic>.from(
        recovery['signingPublicKey'] as Map,
      );
      recoveryEncryption = Map<String, dynamic>.from(
        recovery['encryptionPublicKey'] as Map,
      );
      space = hash;
      creator = creatorMember.device;
      members[creator] = creatorMember;
    } else {
      if (record['space'] != space ||
          record['index'] != records.length ||
          record['prev'] != head) {
        throw const ChainFailure('chain_conflict');
      }
      final signer = record['signer'] as String;
      final key = signer == recoveryRecipient
          ? recoverySigning['x']
          : members[signer]?.signingPublic['x'];
      if (key == null || verifyCompact(jws, key as String, chainType) == null) {
        throw const ChainFailure('invalid_signature');
      }
      switch (kind) {
        case 'add' || 'recover':
          final m = ChainMember.fromJson(record['device'] as Json);
          members[m.device] = m;
        case 'remove':
          members.remove(record['device']);
          removed.add(record['device'] as String);
      }
      if (record['epoch'] is int) epoch = record['epoch'] as int;
    }
    records.add(jws);
    head = hash;
  }

  /// Every content key delivered to [recipient] in the chain, by epoch.
  Map<int, Uint8List> keysFor(String recipient, Json encryptionPrivate) {
    final out = <int, Uint8List>{};
    for (final jws in records) {
      final (record, _) = decode(jws);
      final jwe = (record['keys'] as Map?)?[recipient];
      if (jwe is! String) continue;
      final payload = unwrapForMe(jwe, encryptionPrivate);
      if (payload == null || payload['recipient'] != recipient) continue;
      if (payload['keys'] case final Map many) {
        many.forEach(
          (e, k) => out[int.parse(e as String)] = unb64u(k as String),
        );
      } else if (payload['epoch'] case final int e) {
        out[e] = unb64u(payload['key'] as String);
      }
    }
    return out;
  }

  // ---- writing ----

  Json _base(String kind, String signer) => {
    'v': 1,
    'space': space,
    'index': records.length,
    'prev': head,
    'kind': kind,
    'at': DateTime.now().millisecondsSinceEpoch,
    'signer': signer,
  };

  String _deliver(String recipient, Json public, int epoch, List<int> key) =>
      wrapForRecipient({
        'v': 1,
        'space': space.isEmpty ? 'genesis' : space,
        'epoch': epoch,
        'recipient': recipient,
        'key': b64u(key),
      }, public);

  static String genesis({
    required ChainMember creator,
    required KeyPairs creatorKeys,
    required KeyPairs recovery,
    required List<int> contentKey,
  }) {
    final chain = MemberChain._([]);
    final record = {
      ...chain._base('genesis', creator.device),
      'device': creator.toJson(),
      'recovery': {
        'signingPublicKey': recovery.signingPublic,
        'encryptionPublicKey': recovery.encryptionPublic,
      },
      'keys': {
        creator.device: chain._deliver(
          creator.device,
          creator.encryptionPublic,
          1,
          contentKey,
        ),
        recoveryRecipient: chain._deliver(
          recoveryRecipient,
          recovery.encryptionPublic,
          1,
          contentKey,
        ),
      },
    };
    return signCompact(jsonEncode(record), creatorKeys.seed, chainType);
  }

  /// [keys]: the current and up to 3 earlier epochs (12 §1.1).
  String add({
    required String signer,
    required KeyPairs signerKeys,
    required ChainMember device,
    required Map<int, List<int>> keys,
  }) {
    final recent = (keys.keys.toList()..sort()).reversed.take(4);
    final record = {
      ..._base('add', signer),
      'device': device.toJson(),
      'keys': {
        device.device: wrapForRecipient({
          'v': 1,
          'space': space,
          'recipient': device.device,
          'keys': {for (final e in recent) '$e': b64u(keys[e]!)},
        }, device.encryptionPublic),
      },
    };
    return signCompact(jsonEncode(record), signerKeys.seed, chainType);
  }

  Json _rekeyed(Iterable<ChainMember> to, int epoch, List<int> key) => {
    for (final m in to)
      m.device: _deliver(m.device, m.encryptionPublic, epoch, key),
    recoveryRecipient: _deliver(
      recoveryRecipient,
      recoveryEncryption,
      epoch,
      key,
    ),
  };

  String remove({
    required String signer,
    required KeyPairs signerKeys,
    required String device,
    required List<int> newKey,
  }) {
    final remaining = members.values.where((m) => m.device != device);
    final record = {
      ..._base('remove', signer),
      'device': device,
      'epoch': epoch + 1,
      'keys': _rekeyed(remaining, epoch + 1, newKey),
    };
    return signCompact(jsonEncode(record), signerKeys.seed, chainType);
  }

  String recover({
    required KeyPairs recovery,
    required ChainMember device,
    required List<int> newKey,
  }) {
    final record = {
      ..._base('recover', recoveryRecipient),
      'device': device.toJson(),
      'epoch': epoch + 1,
      'keys': _rekeyed([...members.values, device], epoch + 1, newKey),
    };
    return signCompact(jsonEncode(record), recovery.seed, chainType);
  }
}
