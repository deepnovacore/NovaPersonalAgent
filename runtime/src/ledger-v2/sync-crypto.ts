import {createCipheriv, createDecipheriv, createECDH, createHash, createPrivateKey, createPublicKey, hkdfSync, randomBytes, sign, timingSafeEqual, verify, type KeyObject} from 'node:crypto'

// Synchronous crypto of the unified Space (11 §1, 12 §1): record sealing, detached signatures the relay verifies,
// content-key delivery JWEs and the recovery code's keys. Byte-compatible with clients/flutter/lib/sync/sync_crypto.dart
// and relay/src/crypto.ts. Everything is synchronous because the engine's SyncIdentity is.

export type Jwk = Record<string, string>
export type JsonValue = null | boolean | number | string | JsonValue[] | {[key: string]: JsonValue}
export type JsonRecord = Record<string, JsonValue>

export const b64u = (value: Uint8Array): string => Buffer.from(value).toString('base64url')
export const unb64u = (value: string): Buffer => Buffer.from(value, 'base64url')
export const sha256b64u = (bytes: Uint8Array): string => createHash('sha256').update(bytes).digest('base64url')
export const randomKey = (): Buffer => randomBytes(32)

// ---- record sealing (11 §1): base64(nonce | ciphertext | tag), AES-256-GCM ----

export function sealRecord(key: Uint8Array, ad: string, plaintext: string): string {
  const nonce = randomBytes(12)
  const cipher = createCipheriv('aes-256-gcm', key, nonce)
  cipher.setAAD(Buffer.from(ad, 'utf8'))
  const body = Buffer.concat([cipher.update(plaintext, 'utf8'), cipher.final()])
  return Buffer.concat([nonce, body, cipher.getAuthTag()]).toString('base64')
}

/** null when the body does not open with `key` under `ad`. */
export function openRecord(key: Uint8Array, ad: string, body: string): string | null {
  try {
    const raw = Buffer.from(body, 'base64')
    if (raw.length < 28 || raw.toString('base64') !== body) return null
    const decipher = createDecipheriv('aes-256-gcm', key, raw.subarray(0, 12))
    decipher.setAAD(Buffer.from(ad, 'utf8'))
    decipher.setAuthTag(raw.subarray(raw.length - 16))
    const plain = Buffer.concat([decipher.update(raw.subarray(12, raw.length - 16)), decipher.final()])
    return new TextDecoder('utf-8', {fatal: true}).decode(plain)
  } catch {
    return null
  }
}

// ---- Ed25519 ----

const ED25519_PKCS8 = Buffer.from('302e020100300506032b657004220420', 'hex')

function signingKey(seed: Uint8Array): KeyObject {
  return createPrivateKey({key: Buffer.concat([ED25519_PKCS8, seed]), format: 'der', type: 'pkcs8'})
}

function verifyingKey(x: string): KeyObject {
  return createPublicKey({key: {kty: 'OKP', crv: 'Ed25519', x}, format: 'jwk'})
}

export function ed25519PublicX(seed: Uint8Array): string {
  return createPublicKey(signingKey(seed)).export({format: 'jwk'}).x!
}

const header = (typ: string): string => b64u(Buffer.from(JSON.stringify({alg: 'EdDSA', typ})))

/** Compact JWS of `payload` (chain records, control proofs). */
export function signCompact(payload: string, seed: Uint8Array, typ: string): string {
  const head = header(typ)
  const body = b64u(Buffer.from(payload, 'utf8'))
  const sig = sign(null, Buffer.from(`${head}.${body}`), signingKey(seed))
  return `${head}.${body}.${b64u(sig)}`
}

/** The payload of a compact JWS signed by `publicX`, or null. */
export function verifyCompact(jws: string, publicX: string, typ: string): string | null {
  const parts = jws.split('.')
  if (parts.length !== 3) return null
  try {
    const parsed = JSON.parse(unb64u(parts[0]!).toString('utf8')) as Record<string, unknown>
    if (parsed === null || typeof parsed !== 'object' || Object.keys(parsed).length !== 2 || parsed.alg !== 'EdDSA' || parsed.typ !== typ) return null
    const ok = verify(null, Buffer.from(`${parts[0]}.${parts[1]}`), verifyingKey(publicX), unb64u(parts[2]!))
    return ok ? unb64u(parts[1]!).toString('utf8') : null
  } catch {
    return null
  }
}

/** 12 §2.2: detached JWS, `sig` = base64 of `header..signature`. */
export function signDetached(payload: string, seed: Uint8Array, typ: string): string {
  const [head, , sig] = signCompact(payload, seed, typ).split('.')
  return Buffer.from(`${head}..${sig}`).toString('base64')
}

export function verifyDetached(sig: string, payload: string, publicX: string, typ: string): boolean {
  try {
    const parts = Buffer.from(sig, 'base64').toString('utf8').split('.')
    if (parts.length !== 3 || parts[1] !== '') return false
    return verifyCompact(`${parts[0]}.${b64u(Buffer.from(payload, 'utf8'))}.${parts[2]}`, publicX, typ) !== null
  } catch {
    return false
  }
}

/** relay/src/crypto.ts logEntryPayload: field order matters. */
export function entryPayload(e: {v: number, space: string, id: string, from: string, epoch: number, body: string}): string {
  return JSON.stringify({v: e.v, space: e.space, id: e.id, from: e.from, epoch: e.epoch, body: e.body})
}

/** relay/src/crypto.ts logSnapshotPayload. */
export function snapshotPayload(s: {v: number, space: string, snapshotSeq: number, from: string, epoch: number, parts: readonly string[]}): string {
  return JSON.stringify({v: s.v, space: s.space, snapshotSeq: s.snapshotSeq, from: s.from, epoch: s.epoch, parts: [...s.parts]})
}

// ---- key pairs ----

const P256_N = BigInt('0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551')

const big = (bytes: Uint8Array): bigint => bytes.reduce((a, b) => (a << 8n) | BigInt(b), 0n)
function bytes32(value: bigint): Buffer {
  const out = Buffer.alloc(32)
  let v = value
  for (let i = 31; i >= 0; i -= 1) {
    out[i] = Number(v & 255n)
    v >>= 8n
  }
  return out
}

/** A signing and an encryption key pair as JWKs (`d` private). */
export class KeyPairs {
  constructor(readonly signing: Jwk, readonly encryption: Jwk) {}

  get signingPublic(): Jwk {
    return {kty: 'OKP', crv: 'Ed25519', x: this.signing.x!}
  }

  get encryptionPublic(): Jwk {
    return {kty: 'EC', crv: 'P-256', x: this.encryption.x!, y: this.encryption.y!}
  }

  get seed(): Buffer {
    return unb64u(this.signing.d!)
  }

  static fromSeeds(signingSeed: Uint8Array, encryptionSeed: Uint8Array): KeyPairs {
    const d = bytes32(big(encryptionSeed) % (P256_N - 1n) + 1n)
    const ecdh = createECDH('prime256v1')
    ecdh.setPrivateKey(d)
    const point = ecdh.getPublicKey()
    return new KeyPairs(
      {kty: 'OKP', crv: 'Ed25519', x: ed25519PublicX(signingSeed), d: b64u(signingSeed)},
      {kty: 'EC', crv: 'P-256', x: b64u(point.subarray(1, 33)), y: b64u(point.subarray(33, 65)), d: b64u(d)},
    )
  }

  static generate(): KeyPairs {
    return KeyPairs.fromSeeds(randomBytes(32), randomBytes(48))
  }
}

// ---- recovery code (12 §1.1, D08) ----

const ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'

/** 24 characters from a 31-letter alphabet (~119 bits), shown in groups of 4. Rejection sampling keeps it uniform. */
export function newRecoveryCode(): string {
  let code = ''
  while (code.length < 24) {
    for (const b of randomBytes(32)) {
      if (b < 248 && code.length < 24) code += ALPHABET[b % 31]
    }
  }
  return code
}

export function formatRecoveryCode(code: string): string {
  return code.match(/.{1,4}/gu)?.join('-') ?? ''
}

/** The code as typed: case, spaces and dashes ignored; null when invalid. */
export function parseRecoveryCode(typed: string): string | null {
  const code = typed.toUpperCase().replace(/[\s-]/gu, '')
  // Codes made before L was dropped still parse.
  return code.length === 24 && [...code].every(c => c === 'L' || ALPHABET.includes(c)) ? code : null
}

function hkdf(secret: Uint8Array, info: string, length: number): Buffer {
  return Buffer.from(hkdfSync('sha256', secret, Buffer.from('nova-recovery-v1'), Buffer.from(info), length))
}

export function recoveryKeys(code: string): KeyPairs {
  const secret = Buffer.from(code, 'utf8')
  return KeyPairs.fromSeeds(hkdf(secret, 'signing', 32), hkdf(secret, 'encryption', 48))
}

// ---- content-key delivery: JWE ECDH-ES+A256KW / A256GCM (relay wrapContentKey) ----

const u32 = (v: number): Buffer => {
  const out = Buffer.alloc(4)
  out.writeUInt32BE(v)
  return out
}
const prefixed = (v: Buffer): Buffer => Buffer.concat([u32(v.length), v])

/** RFC 7518 §4.6.2 Concat KDF, one SHA-256 round (256-bit KEK). */
function concatKdf(z: Buffer): Buffer {
  const other = Buffer.concat([prefixed(Buffer.from('ECDH-ES+A256KW')), prefixed(Buffer.alloc(0)), prefixed(Buffer.alloc(0)), u32(256)])
  return createHash('sha256').update(Buffer.concat([u32(1), z, other])).digest()
}

const KW_IV = Buffer.from('a6a6a6a6a6a6a6a6', 'hex')

// RFC 3394 AES key wrap over single-block AES-256-ECB. Node's 'id-aes256-wrap' cipher is OpenSSL-only: Electron's
// BoringSSL does not have it ("Unknown cipher"), and Web Crypto's AES-KW is async while the member chain is not.
const aesBlock = (kek: Buffer, block: Buffer, decrypt: boolean): Buffer => {
  const c = decrypt ? createDecipheriv('aes-256-ecb', kek, null) : createCipheriv('aes-256-ecb', kek, null)
  c.setAutoPadding(false)
  return Buffer.concat([c.update(block), c.final()])
}

/** RFC 3394 §2.2.1 wrap; `key` is a multiple of 8 bytes, at least 16. */
export function aesKeyWrap(kek: Buffer, key: Buffer): Buffer {
  if (key.length < 16 || key.length % 8 !== 0) throw new Error('aes_kw_length')
  const n = key.length / 8
  let a: Buffer = Buffer.from(KW_IV)
  const r = Array.from({length: n}, (_, i) => key.subarray(i * 8, i * 8 + 8))
  for (let j = 0; j <= 5; j++) {
    for (let i = 0; i < n; i++) {
      const b = aesBlock(kek, Buffer.concat([a, r[i]!]), false)
      a = b.subarray(0, 8)
      a.writeBigUInt64BE(a.readBigUInt64BE() ^ BigInt(n * j + i + 1))
      r[i] = b.subarray(8)
    }
  }
  return Buffer.concat([a, ...r])
}

/** RFC 3394 §2.2.2 unwrap; throws when the integrity check fails. */
export function aesKeyUnwrap(kek: Buffer, wrapped: Buffer): Buffer {
  if (wrapped.length < 24 || wrapped.length % 8 !== 0) throw new Error('aes_kw_length')
  const n = wrapped.length / 8 - 1
  let a: Buffer = Buffer.from(wrapped.subarray(0, 8))
  const r = Array.from({length: n}, (_, i) => wrapped.subarray(8 + i * 8, 16 + i * 8))
  for (let j = 5; j >= 0; j--) {
    for (let i = n - 1; i >= 0; i--) {
      a.writeBigUInt64BE(a.readBigUInt64BE() ^ BigInt(n * j + i + 1))
      const b = aesBlock(kek, Buffer.concat([a, r[i]!]), true)
      a = b.subarray(0, 8)
      r[i] = b.subarray(8)
    }
  }
  if (!timingSafeEqual(a, KW_IV)) throw new Error('aes_kw_integrity')
  return Buffer.concat(r)
}

function agree(privateD: string, x: string, y: string): Buffer {
  const ecdh = createECDH('prime256v1')
  ecdh.setPrivateKey(unb64u(privateD))
  return ecdh.computeSecret(Buffer.concat([Buffer.from([4]), unb64u(x), unb64u(y)]))
}

export function wrapForRecipient(payload: JsonRecord, recipientEncryptionPublic: Jwk): string {
  const ephemeral = KeyPairs.generate()
  const z = agree(ephemeral.encryption.d!, recipientEncryptionPublic.x!, recipientEncryptionPublic.y!)
  const cek = randomBytes(32)
  const encryptedKey = aesKeyWrap(concatKdf(z), cek)
  const protectedHeader = b64u(Buffer.from(JSON.stringify({alg: 'ECDH-ES+A256KW', enc: 'A256GCM', epk: ephemeral.encryptionPublic})))
  const iv = randomBytes(12)
  const cipher = createCipheriv('aes-256-gcm', cek, iv)
  cipher.setAAD(Buffer.from(protectedHeader, 'ascii'))
  const text = Buffer.concat([cipher.update(JSON.stringify(payload), 'utf8'), cipher.final()])
  return [protectedHeader, b64u(encryptedKey), b64u(iv), b64u(text), b64u(cipher.getAuthTag())].join('.')
}

/** The payload of a delivery JWE for `encryptionPrivate`, or null. */
export function unwrapForMe(jwe: string, encryptionPrivate: Jwk): JsonRecord | null {
  try {
    const parts = jwe.split('.')
    if (parts.length !== 5) return null
    const head = JSON.parse(unb64u(parts[0]!).toString('utf8')) as {alg?: unknown, enc?: unknown, epk?: {x?: unknown, y?: unknown}}
    if (head.alg !== 'ECDH-ES+A256KW' || head.enc !== 'A256GCM') return null
    if (typeof head.epk?.x !== 'string' || typeof head.epk.y !== 'string') return null
    const z = agree(encryptionPrivate.d!, head.epk.x, head.epk.y)
    const cek = aesKeyUnwrap(concatKdf(z), unb64u(parts[1]!))
    const decipher = createDecipheriv('aes-256-gcm', cek, unb64u(parts[2]!))
    decipher.setAAD(Buffer.from(parts[0]!, 'ascii'))
    decipher.setAuthTag(unb64u(parts[4]!))
    const plain = Buffer.concat([decipher.update(unb64u(parts[3]!)), decipher.final()])
    const value: unknown = JSON.parse(plain.toString('utf8'))
    return value !== null && typeof value === 'object' && !Array.isArray(value) ? value as JsonRecord : null
  } catch {
    return null
  }
}
