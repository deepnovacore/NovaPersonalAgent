import type {MemberChain} from './member-chain.js'
import {entryPayload, openRecord, sealRecord, signDetached, snapshotPayload, verifyDetached, type KeyPairs} from './sync-crypto.js'
import {MissingKey, type HubEntry, type HubSnapshot, type SyncIdentity} from './sync.js'

/**
 * The sync engine's identity (11 §1) for this device in one Space: its key pairs, the member chain for everyone's
 * public keys, and the content keys it has received. Mirrors clients/flutter/lib/sync/device_identity.dart.
 */
export class DeviceSyncIdentity implements SyncIdentity {
  /** Signing keys of every device ever admitted: records of a device written before it was removed stay valid. */
  private readonly admitted = new Map<string, string>()

  constructor(
    readonly device: string,
    readonly keys: KeyPairs,
    public chain: MemberChain,
    private readonly keyring: Map<number, Buffer>,
  ) {}

  get contentKeys(): ReadonlyMap<number, Buffer> {
    return this.keyring
  }

  /** Takes a newer chain and the keys delivered in it. */
  update(next: MemberChain, delivered: ReadonlyMap<number, Buffer>): void {
    this.chain = next
    for (const [epoch, key] of delivered) this.keyring.set(epoch, key)
  }

  private signingX(from: string): string | null {
    const cached = this.admitted.get(from)
    const member = this.chain.members.get(from)
    if (member !== undefined) {
      this.admitted.set(from, member.signingPublic.x!)
      return member.signingPublic.x!
    }
    if (cached !== undefined) return cached
    const found = this.chain.signingX(from)
    if (found !== null) this.admitted.set(from, found)
    return found
  }

  creator(): string {
    return this.chain.creator
  }

  epoch(): number {
    return this.chain.epoch
  }

  private key(epoch: number): Buffer {
    const key = this.keyring.get(epoch)
    if (key === undefined) throw new MissingKey(`epoch ${epoch}`)
    return key
  }

  seal(epoch: number, ad: string, plaintext: string): string {
    return sealRecord(this.key(epoch), ad, plaintext)
  }

  open(epoch: number, ad: string, body: string): string | null {
    return openRecord(this.key(epoch), ad, body)
  }

  sign(entry: Omit<HubEntry, 'sig'>): string {
    return signDetached(entryPayload(entry), this.keys.seed, 'nova-log+jws')
  }

  signSnapshot(snapshot: Omit<HubSnapshot, 'sig'>): string {
    return signDetached(snapshotPayload(snapshot), this.keys.seed, 'nova-snapshot+jws')
  }

  knows(device: string): boolean {
    return this.signingX(device) !== null
  }

  verify(entry: HubEntry): boolean {
    const x = this.signingX(entry.from)
    return x !== null && verifyDetached(entry.sig, entryPayload(entry), x, 'nova-log+jws')
  }

  verifySnapshot(snapshot: HubSnapshot): boolean {
    const x = this.signingX(snapshot.from)
    return x !== null && verifyDetached(snapshot.sig, snapshotPayload(snapshot), x, 'nova-snapshot+jws')
  }
}
