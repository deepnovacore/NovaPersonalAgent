import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';

// Key deliveries made by runtime/src/ledger-v2/sync-crypto.ts open here. The
// desktop wraps the content key with its own RFC 3394 code (Electron's
// BoringSSL has no id-aes256-wrap); runtime/test/sync-crypto.test.ts opens
// the Dart-made one the other way.

void main() {
  test('a key delivery wrapped by the desktop opens here', () {
    final keys = KeyPairs.fromSeeds(List.filled(32, 7), List.filled(48, 9));
    const jwe =
        'eyJhbGciOiJFQ0RILUVTK0EyNTZLVyIsImVuYyI6IkEyNTZHQ00iLCJlcGsiOnsia3R5'
        'IjoiRUMiLCJjcnYiOiJQLTI1NiIsIngiOiJKUFgzLV9kSzRHTTlQVkFVcWhMcWRvZmNf'
        'Z2ZJRHFPVFQwelBsN20yV05zIiwieSI6Ii1oMmZKVzZFYm9sR1Y2WHE0OUR3WXkyc3Y3'
        'd2RVanBOdzZQeU5BM05PcncifX0.vQkEeF-jujw-s4zyRsNlCPsRKWD3jaLwUUOeUgvo'
        'cNOsc1e_aQI-Bw.9sjFvNI0TW6ZOK6U.9X3LHzcGZLo31ywOpbF_MjPK9qzREKiknqk4'
        'gDAznqcLHyY0tsRXJClmcIa4OplROnBPG84cSVh_k3PvoQ6p-i8d66cWI0waJ33un9Zq'
        'HubDriAZaYgvWPaDqeUyIEluG_I.kECwzZsxZOcmmJt_zzApwQ';
    expect(unwrapForMe(jwe, keys.encryption), {
      'v': 1,
      'space': 'sp',
      'epoch': 2,
      'recipient': 'r',
      'key': b64u(List.filled(32, 3)),
    });
    expect(unwrapForMe(jwe, KeyPairs.generate().encryption), isNull);
  });
}
