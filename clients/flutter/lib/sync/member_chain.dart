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

  /// Who removed each removed device (the `remove` record's signer).
  final removedBy = <String, String>{};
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

  /// Device ids and signing keys ever admitted: neither may join again
  /// (12 §1.1).
  final _used = <String>{};

  /// The epoch each record set, by index; key deliveries must match it.
  final _epochs = <int>[];

  /// Admits a device record; a device id or signing key seen before, removed
  /// or not, is refused.
  ChainMember _admit(Object? value) {
    if (value is! Map) throw const ChainFailure('invalid_chain_record');
    final member = ChainMember.fromJson(Map<String, dynamic>.from(value));
    if (member.device == recoveryRecipient) {
      throw const ChainFailure('invalid_chain_record');
    }
    final key = 'key:${member.signingPublic['x']}';
    if (_used.contains(member.device) || _used.contains(key)) {
      throw const ChainFailure('device_exists');
    }
    _used
      ..add(member.device)
      ..add(key);
    members[member.device] = member;
    return member;
  }

  // The invariants the hub checks (12 §1.2): a hub that skips them cannot
  // make a device accept them.
  void apply(String jws) {
    final (record, hash) = decode(jws);
    final kind = record['kind'];
    if (records.isEmpty) {
      if (kind != 'genesis' ||
          record['index'] != 0 ||
          record['space'] != '' ||
          record['prev'] != '') {
        throw const ChainFailure('invalid_chain_record');
      }
      final creatorMember = ChainMember.fromJson(record['device'] as Json);
      if (record['signer'] != creatorMember.device) {
        throw const ChainFailure('invalid_chain_record');
      }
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
      _admit(record['device']);
      _used.add('key:${recoverySigning['x']}');
    } else {
      if (record['space'] != space ||
          record['index'] != records.length ||
          record['prev'] != head) {
        throw const ChainFailure('chain_conflict');
      }
      // Only `recover` is signed by the recovery key, and only a current
      // member signs anything else.
      final signer = record['signer'];
      final key = kind == 'recover'
          ? (signer == recoveryRecipient ? recoverySigning['x'] : null)
          : (signer is String ? members[signer]?.signingPublic['x'] : null);
      if (key == null || verifyCompact(jws, key as String, chainType) == null) {
        throw const ChainFailure('invalid_signature');
      }
      final rekey = kind == 'remove' || kind == 'recover' || kind == 'rekey';
      if (rekey ? record['epoch'] != epoch + 1 : record.containsKey('epoch')) {
        throw const ChainFailure('invalid_chain_epoch');
      }
      switch (kind) {
        case 'add' || 'recover':
          _admit(record['device']);
        case 'remove':
          final device = record['device'];
          if (device is! String || !members.containsKey(device)) {
            throw const ChainFailure('device_inactive');
          }
          if (members.length == 1) throw const ChainFailure('last_member');
          members.remove(device);
          removed.add(device);
          removedBy[device] = signer as String;
        case 'rekey':
          break;
        default:
          throw const ChainFailure('invalid_chain_record');
      }
      if (rekey) epoch = record['epoch'] as int;
    }
    records.add(jws);
    _epochs.add(epoch);
    head = hash;
  }

  /// Every content key delivered to [recipient] in the chain, by epoch. A
  /// delivery counts only for this Space and for the epoch its record set
  /// (an `add` may carry that epoch and earlier ones).
  Map<int, Uint8List> keysFor(String recipient, Json encryptionPrivate) {
    final out = <int, Uint8List>{};
    for (var index = 0; index < records.length; index++) {
      final (record, _) = decode(records[index]);
      final jwe = (record['keys'] as Map?)?[recipient];
      if (jwe is! String) continue;
      final payload = unwrapForMe(jwe, encryptionPrivate);
      if (payload == null ||
          payload['recipient'] != recipient ||
          payload['space'] != (index == 0 ? 'genesis' : space)) {
        continue;
      }
      final epoch = _epochs[index];
      if (payload['keys'] case final Map many) {
        if (record['kind'] != 'add') continue;
        many.forEach((e, k) {
          final n = int.tryParse('$e');
          if (n != null && n >= 1 && n <= epoch && k is String) {
            out[n] = unb64u(k);
          }
        });
      } else if (payload['epoch'] == epoch && payload['key'] is String) {
        out[epoch] = unb64u(payload['key'] as String);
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
