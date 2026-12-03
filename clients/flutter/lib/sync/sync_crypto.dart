import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/dart.dart';
import 'package:cryptography/cryptography.dart'
    show SecretBox, SecretKeyData, Mac;
import 'package:jose/jose.dart' show JsonWebKey;
import 'package:pointycastle/export.dart' as pc;
import 'package:pointycastle/key_derivators/concat_kdf.dart' as pc;

import 'ed25519_sync.dart';

// Synchronous crypto of the unified Space (11 §1, 12 §1): record sealing,
// detached signatures the relay verifies, content-key delivery JWEs, and the
// recovery code's keys. Everything here interoperates with relay/src/crypto.ts.

typedef Json = Map<String, dynamic>;

final _random = Random.secure();
Uint8List randomBytes(int n) =>
    Uint8List.fromList([for (var i = 0; i < n; i++) _random.nextInt(256)]);

String b64u(List<int> value) => base64UrlEncode(value).replaceAll('=', '');
Uint8List unb64u(String value) =>
    base64Url.decode(value.padRight((value.length + 3) ~/ 4 * 4, '='));

String sha256b64u(List<int> bytes) => b64u(hashes.sha256.convert(bytes).bytes);

// ---- record sealing (11 §1): base64(nonce | ciphertext | tag), AES-256-GCM ----

final _gcm = DartAesGcm.with256bits();

String sealRecord(List<int> key, String ad, String plaintext) {
  final nonce = randomBytes(12);
  final box = _gcm.encryptSync(
    utf8.encode(plaintext),
    secretKeyData: SecretKeyData(key),
    nonce: nonce,
    aad: utf8.encode(ad),
  );
  return base64Encode([...nonce, ...box.cipherText, ...box.mac.bytes]);
}

/// null when the body does not open with [key] under [ad].
String? openRecord(List<int> key, String ad, String body) {
  try {
    final raw = base64Decode(body);
    if (raw.length < 28 || base64Encode(raw) != body) return null;
    final plain = _gcm.decryptSync(
      SecretBox(
        raw.sublist(12, raw.length - 16),
        nonce: raw.sublist(0, 12),
        mac: Mac(raw.sublist(raw.length - 16)),
      ),
      secretKeyData: SecretKeyData(key),
      aad: utf8.encode(ad),
    );
    return utf8.decode(plain);
  } catch (_) {
    return null;
  }
}

// ---- signatures ----

String _header(String typ) =>
    b64u(utf8.encode(jsonEncode({'alg': 'EdDSA', 'typ': typ})));

/// Compact JWS of [payload] (chain records, control proofs).
String signCompact(String payload, List<int> seed, String typ) {
  final head = _header(typ);
  final body = b64u(utf8.encode(payload));
  final sig = SyncEd25519.sign(utf8.encode('$head.$body'), seed);
  return '$head.$body.${b64u(sig)}';
}

/// The payload of a compact JWS signed by [publicX], or null.
String? verifyCompact(String jws, String publicX, String typ) {
  final parts = jws.split('.');
  if (parts.length != 3) return null;
  try {
    final header = jsonDecode(utf8.decode(unb64u(parts[0])));
    if (header is! Map ||
        header.length != 2 ||
        header['alg'] != 'EdDSA' ||
        header['typ'] != typ) {
      return null;
    }
    final ok = SyncEd25519.verify(
      utf8.encode('${parts[0]}.${parts[1]}'),
      unb64u(parts[2]),
      unb64u(publicX),
    );
    return ok ? utf8.decode(unb64u(parts[1])) : null;
  } catch (_) {
    return null;
  }
}

/// 12 §2.2: detached JWS, `sig` = base64 of `header..signature`.
String signDetached(String payload, List<int> seed, String typ) {
  final head = _header(typ);
  final body = b64u(utf8.encode(payload));
  final sig = SyncEd25519.sign(utf8.encode('$head.$body'), seed);
  return base64Encode(utf8.encode('$head..${b64u(sig)}'));
}

bool verifyDetached(String sig, String payload, String publicX, String typ) {
  try {
    final parts = utf8.decode(base64Decode(sig)).split('.');
    if (parts.length != 3 || parts[1].isNotEmpty) return false;
    final rebuilt = '${parts[0]}.${b64u(utf8.encode(payload))}.${parts[2]}';
    return verifyCompact(rebuilt, publicX, typ) != null;
  } catch (_) {
    return false;
  }
}

/// relay/src/crypto.ts logEntryPayload: field order matters.
String entryPayload(Json e) => jsonEncode({
  'v': e['v'],
  'space': e['space'],
  'id': e['id'],
  'from': e['from'],
  'epoch': e['epoch'],
  'body': e['body'],
});

/// relay/src/crypto.ts logSnapshotPayload.
String snapshotPayload(Json s) => jsonEncode({
  'v': s['v'],
  'space': s['space'],
  'snapshotSeq': s['snapshotSeq'],
  'from': s['from'],
  'epoch': s['epoch'],
  'parts': s['parts'],
});

// ---- keys ----

final _domain = pc.ECDomainParameters('prime256v1');

BigInt _big(List<int> bytes) =>
    bytes.fold(BigInt.zero, (a, b) => (a << 8) | BigInt.from(b));
Uint8List _bytes32(BigInt value) {
  final out = Uint8List(32);
  var v = value;
  for (var i = 31; i >= 0; i--) {
    out[i] = (v & BigInt.from(255)).toInt();
    v >>= 8;
  }
  return out;
}

/// A signing and an encryption key pair as JWKs (`d` private).
class KeyPairs {
  KeyPairs({required this.signing, required this.encryption});
  final Json signing, encryption;

  Json get signingPublic => {'kty': 'OKP', 'crv': 'Ed25519', 'x': signing['x']};
  Json get encryptionPublic => {
    'kty': 'EC',
    'crv': 'P-256',
    'x': encryption['x'],
    'y': encryption['y'],
  };
  Uint8List get seed => unb64u(signing['d'] as String);

  static KeyPairs fromSeeds(List<int> signingSeed, List<int> encryptionSeed) {
    final d = _big(encryptionSeed) % (_domain.n - BigInt.one) + BigInt.one;
    final q = (_domain.G * d)!;
    return KeyPairs(
      signing: {
        'kty': 'OKP',
        'crv': 'Ed25519',
        'x': b64u(SyncEd25519.publicKey(signingSeed)),
        'd': b64u(signingSeed),
      },
      encryption: {
        'kty': 'EC',
        'crv': 'P-256',
        'x': b64u(_bytes32(q.x!.toBigInteger()!)),
        'y': b64u(_bytes32(q.y!.toBigInteger()!)),
        'd': b64u(_bytes32(d)),
      },
    );
  }

  static KeyPairs generate() => fromSeeds(randomBytes(32), randomBytes(48));
}

// ---- recovery code (12 §1.1, D08) ----

/// No 0/O, 1/I/L (S2 board A ②).
const _alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

/// 24 characters from a 31-letter alphabet (~118 bits), shown in groups of
/// 4. Bytes of 248 and above are dropped so every letter is equally likely.
String newRecoveryCode() {
  final out = StringBuffer();
  while (out.length < 24) {
    for (final b in randomBytes(32)) {
      if (b < 248 && out.length < 24) out.write(_alphabet[b % 31]);
    }
  }
  return out.toString();
}

String formatRecoveryCode(String code) => [
  for (var i = 0; i < code.length; i += 4)
    code.substring(i, min(i + 4, code.length)),
].join('-');

/// The code as typed: case, spaces and dashes ignored; null when invalid.
String? parseRecoveryCode(String typed) {
  final code = typed.toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
  // Codes made before L was dropped still parse.
  if (code.length != 24 ||
      code.split('').any((c) => c != 'L' && !_alphabet.contains(c))) {
    return null;
  }
  return code;
}

Uint8List _hkdf(List<int> secret, String info, int length) {
  final kdf = pc.HKDFKeyDerivator(pc.SHA256Digest())
    ..init(
      pc.HkdfParameters(
        Uint8List.fromList(secret),
        length,
        Uint8List.fromList(utf8.encode('nova-recovery-v1')),
        Uint8List.fromList(utf8.encode(info)),
      ),
    );
  final out = Uint8List(length);
  kdf.deriveKey(null, 0, out, 0);
  return out;
}

KeyPairs recoveryKeys(String code) {
  final secret = utf8.encode(code);
  return KeyPairs.fromSeeds(
    _hkdf(secret, 'signing', 32),
    _hkdf(secret, 'encryption', 48),
  );
}

// ---- content-key delivery: JWE ECDH-ES+A256KW / A256GCM (relay wrapContentKey) ----

Uint8List _concatKdf(List<int> z) {
  List<int> prefixed(List<int> v) => [..._u32(v.length), ...v];
  final other = [
    ...prefixed(utf8.encode('ECDH-ES+A256KW')),
    ...prefixed(const []),
    ...prefixed(const []),
    ..._u32(256),
  ];
  final kdf = pc.ConcatKDFDerivator(pc.SHA256Digest())
    ..init(
      pc.HkdfParameters(Uint8List.fromList(z), 256, Uint8List.fromList(other)),
    );
  final kek = Uint8List(32);
  kdf.deriveKey(Uint8List(0), 0, kek, 0);
  return kek;
}

List<int> _u32(int v) => [
  (v >> 24) & 255,
  (v >> 16) & 255,
  (v >> 8) & 255,
  v & 255,
];

JsonWebKey _kek(List<int> kek) => JsonWebKey.fromJson({
  'kty': 'oct',
  'k': b64u(kek),
  'alg': 'A256KW',
  'use': 'key',
});

String wrapForRecipient(Json payload, Json recipientEncryptionPublic) {
  final ephemeral = KeyPairs.fromSeeds(randomBytes(32), randomBytes(48));
  final point = _domain.curve.decodePoint([
    4,
    ...unb64u(recipientEncryptionPublic['x'] as String),
    ...unb64u(recipientEncryptionPublic['y'] as String),
  ])!;
  final z = _bytes32(
    (pc.ECDHBasicAgreement()..init(
          pc.ECPrivateKey(
            _big(unb64u(ephemeral.encryption['d'] as String)),
            _domain,
          ),
        ))
        .calculateAgreement(pc.ECPublicKey(point, _domain)),
  );
  final cek = randomBytes(32);
  final encryptedKey = _kek(_concatKdf(z)).wrapKey(
    JsonWebKey.fromJson({'kty': 'oct', 'k': b64u(cek)}),
    algorithm: 'A256KW',
  );
  final protected = b64u(
    utf8.encode(
      jsonEncode({
        'alg': 'ECDH-ES+A256KW',
        'enc': 'A256GCM',
        'epk': ephemeral.encryptionPublic,
      }),
    ),
  );
  final iv = randomBytes(12);
  final box = _gcm.encryptSync(
    utf8.encode(jsonEncode(payload)),
    secretKeyData: SecretKeyData(cek),
    nonce: iv,
    aad: ascii.encode(protected),
  );
  return [
    protected,
    b64u(encryptedKey),
    b64u(iv),
    b64u(box.cipherText),
    b64u(box.mac.bytes),
  ].join('.');
}

/// The payload of a delivery JWE for [encryptionPrivate], or null.
Json? unwrapForMe(String jwe, Json encryptionPrivate) {
  try {
    final parts = jwe.split('.');
    if (parts.length != 5) return null;
    final header = jsonDecode(utf8.decode(unb64u(parts[0]))) as Map;
    if (header['alg'] != 'ECDH-ES+A256KW' || header['enc'] != 'A256GCM') {
      return null;
    }
    final epk = header['epk'] as Map;
    final point = _domain.curve.decodePoint([
      4,
      ...unb64u(epk['x'] as String),
      ...unb64u(epk['y'] as String),
    ]);
    if (point == null || point.isInfinity) return null;
    final z = _bytes32(
      (pc.ECDHBasicAgreement()..init(
            pc.ECPrivateKey(
              _big(unb64u(encryptionPrivate['d'] as String)),
              _domain,
            ),
          ))
          .calculateAgreement(pc.ECPublicKey(point, _domain)),
    );
    final cek = _kek(
      _concatKdf(z),
    ).unwrapKey(unb64u(parts[1]), algorithm: 'A256KW');
    final plain = _gcm.decryptSync(
      SecretBox(
        unb64u(parts[3]),
        nonce: unb64u(parts[2]),
        mac: Mac(unb64u(parts[4])),
      ),
      secretKeyData: SecretKeyData(unb64u(cek['k'] as String)),
      aad: ascii.encode(parts[0]),
    );
    return Map<String, dynamic>.from(jsonDecode(utf8.decode(plain)) as Map);
  } catch (_) {
    return null;
  }
}
