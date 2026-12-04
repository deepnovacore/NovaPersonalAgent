import {test} from 'node:test'
import assert from 'node:assert/strict'
import {createCipheriv, getCiphers, randomBytes} from 'node:crypto'
import {aesKeyUnwrap, aesKeyWrap, b64u, KeyPairs, openRecord, parseRecoveryCode, formatRecoveryCode, newRecoveryCode, recoveryKeys, sealRecord, signDetached, unwrapForMe, verifyCompact, verifyDetached, wrapForRecipient} from '../src/ledger-v2/sync-crypto.js'
import {joinCode} from '../src/ledger-v2/space-sync.js'

// Byte compatibility with clients/flutter/lib/sync/sync_crypto.dart. Every expected value below was produced by the
// Dart implementation (and the Dart side checked the TS outputs the same way).

const keys = KeyPairs.fromSeeds(Buffer.alloc(32, 7), Buffer.alloc(48, 9))
const key = Buffer.alloc(32, 3)

test('key pairs from seeds and recovery keys match the Dart derivation', () => {
  assert.equal(keys.signing.x, '6kpsY-KcUgq-9VB7Ey7F-ZVHdq6-vnuSQh7qaRRG0iw')
  assert.deepEqual(keys.encryptionPublic, {kty: 'EC', crv: 'P-256', x: 'XbvwgW5GTQ7mGVAAP3mttD_FUhVU1RYNS97jSqzUmnA', y: '9hgspXPxatBCzKxSJOCyrkDcZXzrBhom00WtI6rH_Vg'})
  assert.equal(keys.encryption.d, 'Al4_b1bS33y-TPA8suYAX81x6PvzZMF0_G1x4o1s6To')
  const recovery = recoveryKeys('ABCDEFGHJKLMNPQRSTUVWXYZ')
  assert.equal(recovery.signing.x, 'cr31pPFrNbTyaziVlaXLKbUqeKJgfCyDcXqjWR35CI8')
  assert.equal(recovery.signing.d, 'aV4w-Gxn7ME46sariM_CxF9O8z9DG4_gym80BBxo3Ew')
  assert.equal(recovery.encryption.x, 'hZBm1J4R617Porjb3koL5VOJvDzOQH40tpKMimrL_HA')
  assert.equal(recovery.encryption.y, 'yvxnl9hY4m1Ecje4R-403pAv9ozscNBCdimmzNmCqcs')
})

test('the six-digit join code matches Dart', () => {
  assert.equal(joinCode('secret-1', keys.signingPublic, keys.encryptionPublic), '322117')
})

test('records, signatures and key deliveries made by Dart open here', () => {
  assert.equal(openRecord(key, 's|d|1|d:1', '/aZ4iHbI2jac1W54y5hzL4ujrNgTU3wwYklU3bySCWDVwmskxAm8PzI='), 'héllo 世界')
  assert.equal(openRecord(key, 's|d|1|d:2', '/aZ4iHbI2jac1W54y5hzL4ujrNgTU3wwYklU3bySCWDVwmskxAm8PzI='), null)
  const detached = 'ZXlKaGJHY2lPaUpGWkVSVFFTSXNJblI1Y0NJNkltNXZkbUV0Ykc5bksycDNjeUo5Li4xLTdZUERMVmtVeVg3SU94VFFiTFFWRHg5VjR6dWtGSUlpcFZWTTJab0cwVDdWbUhFWnJpUWo2c0lSTmhMdHlzTnVtUHNVNWZTYXVzcWNfVzZ1ZzRBQQ=='
  assert.equal(verifyDetached(detached, '{"a":1}', keys.signing.x!, 'nova-log+jws'), true)
  assert.equal(verifyDetached(detached, '{"a":2}', keys.signing.x!, 'nova-log+jws'), false)
  // Ed25519 is deterministic: the same payload signs to the same bytes in both languages.
  assert.equal(signDetached('{"a":1}', keys.seed, 'nova-log+jws'), detached)
  assert.equal(verifyCompact('eyJhbGciOiJFZERTQSIsInR5cCI6Im5vdmEtY2hhaW4randzIn0.eyJiIjoyfQ.L7kbofwVjBFJbwtKY-fVLUohdmrYdI4TLvhm05_OZrZw7gnd5UAmp1RCjCfd0_4vT5XQ9rq3EGDPh383EuM_Bg', keys.signing.x!, 'nova-chain+jws'), '{"b":2}')
  const jwe = 'eyJhbGciOiJFQ0RILUVTK0EyNTZLVyIsImVuYyI6IkEyNTZHQ00iLCJlcGsiOnsia3R5IjoiRUMiLCJjcnYiOiJQLTI1NiIsIngiOiJacjN1d0ZSNGVOVE4xbVdPRVA4R2EzdXNISnBoNWx0ajhNeW9VMEdxLXU4IiwieSI6IlZSZU1ucG5KT0NQeVpwSlV4UVh3QnY5djRPVXVqVUZlLW9DempPdGY0bFEifX0.9kGAFh27lsm7SKV4OwEn0mRS8sxHcNL7Mta_BGgjDxxNdnkcLgqUDw.POLyEUtX_FCsCtwi.v1HAfwezHSCzdvDW2pznViGWJKBPygTSB7gQr5ezVOIpjs9q9y2cemx0wZYh1J0fbluzoqgDtUzKaLo95mHIwQyGfz-pfBjDCJW6eepf5dlYSaQJ8IkadXewmQsHf51hXHM.Mt5QF_YcvooGap32Bn-BeQ'
  assert.deepEqual(unwrapForMe(jwe, keys.encryption), {v: 1, space: 'sp', epoch: 2, recipient: 'r', key: b64u(key)})
  assert.equal(unwrapForMe(jwe, KeyPairs.generate().encryption), null)
})

test('round trips and recovery code parsing', () => {
  assert.equal(openRecord(key, 'ad', sealRecord(key, 'ad', 'x')), 'x')
  const payload = {v: 1, space: 'genesis', epoch: 1, recipient: 'r', key: b64u(key)}
  assert.deepEqual(unwrapForMe(wrapForRecipient(payload, keys.encryptionPublic), keys.encryption), payload)
  const code = newRecoveryCode()
  assert.equal(parseRecoveryCode(formatRecoveryCode(code).toLowerCase()), code)
  assert.equal(parseRecoveryCode('ABCD-1234'), null)
})

// RFC 3394 §4.3, §4.5, §4.6 (256-bit KEK). The wrap runs on AES-256-ECB because Electron's BoringSSL has no
// 'id-aes256-wrap'; the desktop-electron-crypto test runs these paths in the Electron binary itself.
test('AES key wrap matches the RFC 3394 vectors and refuses tampered input', () => {
  const kek = Buffer.from('000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f', 'hex')
  const vectors: [string, string][] = [
    ['00112233445566778899aabbccddeeff', '64e8c3f9ce0f5ba263e9777905818a2a93c8191e7d6e8ae7'],
    ['00112233445566778899aabbccddeeff0001020304050607', 'a8f9bc1612c68b3ff6e6f4fbe30e71e4769c8b80a32cb8958cd5d17d6b254da1'],
    ['00112233445566778899aabbccddeeff000102030405060708090a0b0c0d0e0f', '28c9f404c4b810f4cbccb35cfb87f8263f5786e2d80ed326cbc7f0e71a99f43bfb988b9b7a02dd21'],
  ]
  for (const [key, wrapped] of vectors) {
    assert.equal(aesKeyWrap(kek, Buffer.from(key, 'hex')).toString('hex'), wrapped)
    assert.equal(aesKeyUnwrap(kek, Buffer.from(wrapped, 'hex')).toString('hex'), key)
    const bad = Buffer.from(wrapped, 'hex')
    bad[bad.length - 1]! ^= 1
    assert.throws(() => aesKeyUnwrap(kek, bad), /aes_kw_integrity/u)
  }
  assert.throws(() => aesKeyWrap(kek, Buffer.alloc(12)), /aes_kw_length/u)
})

test('AES key wrap is byte-identical to OpenSSL id-aes256-wrap where the platform has it', {skip: !getCiphers().includes('id-aes256-wrap')}, () => {
  for (let i = 0; i < 200; i++) {
    const kek = randomBytes(32), key = randomBytes(16 + 8 * (i % 5))
    const w = createCipheriv('id-aes256-wrap', kek, Buffer.from('a6a6a6a6a6a6a6a6', 'hex'))
    const native = Buffer.concat([w.update(key), w.final()])
    assert.deepEqual(aesKeyWrap(kek, key), native)
    assert.deepEqual(aesKeyUnwrap(kek, native), key)
  }
})
