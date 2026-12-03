import 'dart:convert';

import 'package:cryptography/cryptography.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/ed25519_sync.dart';

void main() {
  test(
    'the synchronous port signs and verifies exactly like the library',
    () async {
      final pair = await crypto.Ed25519().newKeyPair();
      final seed = await pair.extractPrivateKeyBytes();
      final public = (await pair.extractPublicKey()).bytes;
      expect(SyncEd25519.publicKey(seed), public);
      final message = utf8.encode('header.payload');
      final expected = await crypto.Ed25519().sign(message, keyPair: pair);
      final signature = SyncEd25519.sign(message, seed);
      expect(signature, expected.bytes);
      expect(SyncEd25519.verify(message, signature, public), isTrue);
      expect(
        SyncEd25519.verify(utf8.encode('other'), signature, public),
        isFalse,
      );
      final flipped = [...signature]..[0] ^= 1;
      expect(SyncEd25519.verify(message, flipped, public), isFalse);
    },
  );
}
