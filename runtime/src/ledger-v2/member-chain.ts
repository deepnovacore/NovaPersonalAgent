import {b64u, sha256b64u, signCompact, unb64u, unwrapForMe, verifyCompact, wrapForRecipient, type Jwk, type JsonRecord, type KeyPairs} from './sync-crypto.js'

// 12 §1: the member chain as a device sees it, mirroring clients/flutter/lib/sync/member_chain.dart. Records are
// verified here too: the hub can withhold records but not forge them, and a chain shorter than one already seen, or
// forked from it, is damage (11 `broken`).

export const RECOVERY_RECIPIENT = 'recovery'
const CHAIN_TYPE = 'nova-chain+jws'

export class ChainMember {
  constructor(readonly device: string, readonly signingPublic: Jwk, readonly encryptionPublic: Jwk) {}

  toJson(): JsonRecord {
    return {device: this.device, signingPublicKey: this.signingPublic, encryptionPublicKey: this.encryptionPublic}
  }

  static fromJson(v: Record<string, unknown>): ChainMember {
    const signing = v.signingPublicKey as Record<string, string>
    const encryption = v.encryptionPublicKey as Record<string, string>
    return new ChainMember(
      v.device as string,
      {kty: 'OKP', crv: 'Ed25519', x: signing.x!},
      {kty: 'EC', crv: 'P-256', x: encryption.x!, y: encryption.y!},
    )
  }
}

export class ChainFailure extends Error {
  constructor(readonly code: string) {
    super(code)
  }
}

export class MemberChain {
  /** The JWS records, index order. */
  readonly records: string[] = []
  space = ''
  head = ''
  epoch = 1
  creator = ''
  readonly members = new Map<string, ChainMember>()
  readonly removed = new Set<string>()
  recoverySigning: Jwk = {}
  recoveryEncryption: Jwk = {}

  get length(): number {
    return this.records.length
  }

  static replay(records: readonly string[]): MemberChain {
    const chain = new MemberChain()
    for (const jws of records) chain.apply(jws)
    return chain
  }

  static decode(jws: string): [Record<string, unknown>, string] {
    const parts = jws.split('.')
    if (parts.length !== 3) throw new ChainFailure('invalid_chain_record')
    const bytes = unb64u(parts[1]!)
    try {
      return [JSON.parse(bytes.toString('utf8')) as Record<string, unknown>, sha256b64u(bytes)]
    } catch {
      throw new ChainFailure('invalid_chain_record')
    }
  }

  /** Device ids and signing keys ever admitted: neither may join again (relay chain.ts `used`). */
  private readonly used = new Set<string>()
  /** The epoch each record set, by index; key deliveries must match it. */
  private readonly epochs: number[] = []

  /** Admits a device record; a device id or signing key seen before (removed or not) is refused. */
  private admit(value: unknown): ChainMember {
    if (value === null || typeof value !== 'object') throw new ChainFailure('invalid_chain_record')
    const member = ChainMember.fromJson(value as Record<string, unknown>)
    if (typeof member.device !== 'string' || member.device === RECOVERY_RECIPIENT) throw new ChainFailure('invalid_chain_record')
    const key = `key:${member.signingPublic.x}`
    if (this.used.has(member.device) || this.used.has(key)) throw new ChainFailure('device_exists')
    this.used.add(member.device).add(key)
    this.members.set(member.device, member)
    return member
  }

  // The same invariants as relay/src/chain.ts applyChainRecord: a hub that skips them cannot make a device accept them.
  apply(jws: string): void {
    const [record, hash] = MemberChain.decode(jws)
    const kind = record.kind
    if (this.records.length === 0) {
      if (kind !== 'genesis' || record.index !== 0 || record.space !== '' || record.prev !== '') throw new ChainFailure('invalid_chain_record')
      const creator = ChainMember.fromJson(record.device as Record<string, unknown>)
      if (record.signer !== creator.device) throw new ChainFailure('invalid_chain_record')
      if (verifyCompact(jws, creator.signingPublic.x!, CHAIN_TYPE) === null) throw new ChainFailure('invalid_signature')
      const recovery = record.recovery as Record<string, Jwk>
      this.recoverySigning = {...recovery.signingPublicKey}
      this.recoveryEncryption = {...recovery.encryptionPublicKey}
      this.space = hash
      this.creator = creator.device
      this.admit(record.device)
      this.used.add(`key:${this.recoverySigning.x}`)
    } else {
      if (record.space !== this.space || record.index !== this.records.length || record.prev !== this.head) {
        throw new ChainFailure('chain_conflict')
      }
      // Only `recover` is signed by the recovery key, and only a current member signs anything else.
      const signer = record.signer
      const key = kind === 'recover'
        ? (signer === RECOVERY_RECIPIENT ? this.recoverySigning.x : undefined)
        : (typeof signer === 'string' ? this.members.get(signer)?.signingPublic.x : undefined)
      if (key === undefined || verifyCompact(jws, key, CHAIN_TYPE) === null) throw new ChainFailure('invalid_signature')
      const rekey = kind === 'remove' || kind === 'recover' || kind === 'rekey'
      if (rekey ? record.epoch !== this.epoch + 1 : record.epoch !== undefined) throw new ChainFailure('invalid_chain_epoch')
      if (kind === 'add' || kind === 'recover') {
        this.admit(record.device)
      } else if (kind === 'remove') {
        const device = record.device
        if (typeof device !== 'string' || !this.members.has(device)) throw new ChainFailure('device_inactive')
        if (this.members.size === 1) throw new ChainFailure('last_member')
        this.members.delete(device)
        this.removed.add(device)
      } else if (kind !== 'rekey') {
        throw new ChainFailure('invalid_chain_record')
      }
      if (rekey) this.epoch = record.epoch as number
    }
    this.records.push(jws)
    this.epochs.push(this.epoch)
    this.head = hash
  }

  /**
   * Every content key delivered to `recipient` in the chain, by epoch. A delivery counts only for this Space and
   * for the epoch its record set (an `add` may carry that epoch and earlier ones).
   */
  keysFor(recipient: string, encryptionPrivate: Jwk): Map<number, Buffer> {
    const out = new Map<number, Buffer>()
    for (const [index, jws] of this.records.entries()) {
      const [record] = MemberChain.decode(jws)
      const jwe = (record.keys as Record<string, unknown> | undefined)?.[recipient]
      if (typeof jwe !== 'string') continue
      const payload = unwrapForMe(jwe, encryptionPrivate)
      if (payload?.recipient !== recipient || payload.space !== (index === 0 ? 'genesis' : this.space)) continue
      const epoch = this.epochs[index]!
      const many = payload.keys
      if (many !== null && typeof many === 'object' && !Array.isArray(many)) {
        if (record.kind !== 'add') continue
        for (const [e, key] of Object.entries(many)) {
          const n = Number(e)
          if (Number.isSafeInteger(n) && n >= 1 && n <= epoch && typeof key === 'string') out.set(n, unb64u(key))
        }
      } else if (payload.epoch === epoch && typeof payload.key === 'string') {
        out.set(epoch, unb64u(payload.key))
      }
    }
    return out
  }

  /** The signing key of a device admitted at any time, removed or not: its old records stay valid. */
  signingX(device: string): string | null {
    const member = this.members.get(device)
    if (member !== undefined) return member.signingPublic.x!
    for (const jws of this.records) {
      const [record] = MemberChain.decode(jws)
      const d = record.device
      if (d !== null && typeof d === 'object' && (d as Record<string, unknown>).device === device) {
        return ((d as Record<string, unknown>).signingPublicKey as Jwk).x!
      }
    }
    return null
  }

  // ---- writing ----

  private base(kind: string, signer: string): JsonRecord {
    return {v: 1, space: this.space, index: this.records.length, prev: this.head, kind, at: Date.now(), signer}
  }

  private deliver(recipient: string, publicKey: Jwk, epoch: number, key: Uint8Array): string {
    return wrapForRecipient({v: 1, space: this.space === '' ? 'genesis' : this.space, epoch, recipient, key: b64u(key)}, publicKey)
  }

  static genesis(input: {creator: ChainMember, creatorKeys: KeyPairs, recovery: KeyPairs, contentKey: Uint8Array}): string {
    const chain = new MemberChain()
    const record = {
      ...chain.base('genesis', input.creator.device),
      device: input.creator.toJson(),
      recovery: {signingPublicKey: input.recovery.signingPublic, encryptionPublicKey: input.recovery.encryptionPublic},
      keys: {
        [input.creator.device]: chain.deliver(input.creator.device, input.creator.encryptionPublic, 1, input.contentKey),
        [RECOVERY_RECIPIENT]: chain.deliver(RECOVERY_RECIPIENT, input.recovery.encryptionPublic, 1, input.contentKey),
      },
    }
    return signCompact(JSON.stringify(record), input.creatorKeys.seed, CHAIN_TYPE)
  }

  /** `keys`: the current and up to 3 earlier epochs (12 §1.1). */
  add(input: {signer: string, signerKeys: KeyPairs, device: ChainMember, keys: ReadonlyMap<number, Uint8Array>}): string {
    const recent = [...input.keys.keys()].sort((a, b) => b - a).slice(0, 4)
    const record = {
      ...this.base('add', input.signer),
      device: input.device.toJson(),
      keys: {
        [input.device.device]: wrapForRecipient({
          v: 1, space: this.space, recipient: input.device.device,
          keys: Object.fromEntries(recent.map(e => [String(e), b64u(input.keys.get(e)!)])),
        }, input.device.encryptionPublic),
      },
    }
    return signCompact(JSON.stringify(record), input.signerKeys.seed, CHAIN_TYPE)
  }

  private rekeyed(to: Iterable<ChainMember>, epoch: number, key: Uint8Array): JsonRecord {
    const out: JsonRecord = {}
    for (const m of to) out[m.device] = this.deliver(m.device, m.encryptionPublic, epoch, key)
    out[RECOVERY_RECIPIENT] = this.deliver(RECOVERY_RECIPIENT, this.recoveryEncryption, epoch, key)
    return out
  }

  remove(input: {signer: string, signerKeys: KeyPairs, device: string, newKey: Uint8Array}): string {
    const remaining = [...this.members.values()].filter(m => m.device !== input.device)
    const record = {
      ...this.base('remove', input.signer),
      device: input.device,
      epoch: this.epoch + 1,
      keys: this.rekeyed(remaining, this.epoch + 1, input.newKey),
    }
    return signCompact(JSON.stringify(record), input.signerKeys.seed, CHAIN_TYPE)
  }

  recover(input: {recovery: KeyPairs, device: ChainMember, newKey: Uint8Array}): string {
    const record = {
      ...this.base('recover', RECOVERY_RECIPIENT),
      device: input.device.toJson(),
      epoch: this.epoch + 1,
      keys: this.rekeyed([...this.members.values(), input.device], this.epoch + 1, input.newKey),
    }
    return signCompact(JSON.stringify(record), input.recovery.seed, CHAIN_TYPE)
  }
}
