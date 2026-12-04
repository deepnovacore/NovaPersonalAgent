import {decodeChainRecord, RECOVERY} from '../src/chain.js';
import {generateContentKey, signChainRecord, wrapContentKey, type DeviceIdentity} from '../src/crypto.js';

export const pub = (d: DeviceIdentity) => ({device: d.device, signingPublicKey: d.signingPublicKey, encryptionPublicKey: d.encryptionPublicKey});

/** A client-side writer of chain records: tracks the head and wraps a content key per recipient. */
export class Writer {
  space = '';
  length = 0;
  head = '';
  epoch = 1;
  readonly contentKeys = new Map<number, Uint8Array>();
  readonly members = new Map<string, DeviceIdentity>();
  constructor(readonly recovery: DeviceIdentity) {}

  private async keys(recipients: string[], epoch: number, extra?: DeviceIdentity): Promise<Record<string, string>> {
    const key = this.contentKeys.get(epoch)!;
    const out: Record<string, string> = {};
    for (const r of recipients) {
      const d = r === RECOVERY ? this.recovery : this.members.get(r) ?? extra!;
      out[r] = await wrapContentKey(
        {v: 1, space: this.space || 'genesis', epoch, recipient: r, key: Buffer.from(key).toString('base64url')},
        d.encryptionPublicKey,
      );
    }
    return out;
  }
  private base(kind: string, signer: string) {
    return {v: 1, space: this.space, index: this.length, prev: this.head, kind, at: 1_764_662_400_000, signer};
  }
  /** Moves the local head after the hub accepted the record. */
  accepted(jws: string): void {
    const {record, hash} = decodeChainRecord(jws);
    if (record.index === 0) this.space = hash;
    this.length = record.index + 1;
    this.head = hash;
    if (record.epoch) this.epoch = record.epoch;
  }
  async genesis(creator: DeviceIdentity): Promise<string> {
    this.contentKeys.set(1, generateContentKey());
    this.members.set(creator.device, creator);
    const record = {
      ...this.base('genesis', creator.device),
      device: pub(creator),
      recovery: {signingPublicKey: this.recovery.signingPublicKey, encryptionPublicKey: this.recovery.encryptionPublicKey},
      keys: await this.keys([creator.device, RECOVERY], 1),
    };
    return signChainRecord(record, creator.signingPrivateKey);
  }
  async add(signer: DeviceIdentity, device: DeviceIdentity): Promise<string> {
    const keys = await this.keys([device.device], this.epoch, device);
    this.members.set(device.device, device);
    return signChainRecord({...this.base('add', signer.device), device: pub(device), keys}, signer.signingPrivateKey);
  }
  async remove(signer: DeviceIdentity, device: string): Promise<string> {
    const epoch = this.epoch + 1;
    this.contentKeys.set(epoch, generateContentKey());
    const remaining = [...this.members.keys()].filter(d => d !== device);
    const keys = await this.keys([...remaining, RECOVERY], epoch);
    return signChainRecord({...this.base('remove', signer.device), device, epoch, keys}, signer.signingPrivateKey);
  }
  async recover(device: DeviceIdentity): Promise<string> {
    const epoch = this.epoch + 1;
    this.contentKeys.set(epoch, generateContentKey());
    this.members.set(device.device, device);
    const keys = await this.keys([...this.members.keys(), RECOVERY], epoch);
    return signChainRecord({...this.base('recover', RECOVERY), device: pub(device), epoch, keys}, this.recovery.signingPrivateKey);
  }
}
