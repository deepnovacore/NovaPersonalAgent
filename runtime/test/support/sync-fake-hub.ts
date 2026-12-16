import {createHash} from 'node:crypto'
import {HubFailure} from '../../src/ledger-v2/hub-client.js'
import {MissingKey, type AppendResult, type CounterStore, type Hub, type HubEntry, type HubPage, type HubSnapshot, type HubStatus, type SyncIdentity} from '../../src/ledger-v2/sync.js'

// In-process hub implementing 11-sync-spec §1 and §13, with fault injection for tests.

export class NetworkError extends Error {}

const LONE_SURROGATE = /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/

const digest = (value: unknown): string => createHash('sha256').update(JSON.stringify(value)).digest('hex')

export interface FakeHubOptions {
  quota?: number
  grace?: number
  maxEntryBytes?: number
}

interface Stored {seq: number, entry: HubEntry, bytes: number}

export class FakeHub {
  entries: Stored[] = []
  /** Every record ever accepted, untouched by compaction: an independent account for tests. */
  history: HubEntry[] = []
  lastSeq = 0
  floorSeq = 0
  snapshot: HubSnapshot | null = null
  members = new Set<string>()
  /** Per sender: max t, and t -> {digest, seq} for records not compacted yet. */
  private senders = new Map<string, {maxT: number, kept: Map<number, {digest: string, seq: number}>}>()
  private readonly quota: number
  private readonly grace: number
  readonly maxEntryBytes: number
  /** Devices currently unable to reach the hub. */
  offline = new Set<string>()
  /** Devices whose next append is stored but whose answer is lost. */
  dropAck = new Set<string>()
  /** Devices whose snapshots the hub refuses, as the relay refuses a `sources` snapshot from a device that is not a desktop. */
  refuseSnapshot = new Set<string>()
  /** Snapshot writes refused so far. */
  refusedSnapshots = 0

  constructor(readonly space: string, options: FakeHubOptions = {}) {
    this.quota = options.quota ?? 256 * 1024 * 1024
    this.grace = options.grace ?? 1024 * 1024
    this.maxEntryBytes = options.maxEntryBytes ?? 64 * 1024
  }

  /** A hub holding every record ever accepted here, uncompacted: reading it checks snapshots independently. */
  static fromHistory(source: FakeHub): FakeHub {
    const hub = new FakeHub(source.space, {maxEntryBytes: source.maxEntryBytes})
    for (const entry of source.history) hub.append(entry.from, entry)
    return hub
  }

  used(): number {
    return this.entries.reduce((sum, item) => sum + item.bytes, 0)
  }

  /** The hub as seen by one device. */
  as(device: string): Hub {
    this.members.add(device)
    const guard = (): void => {
      if (this.offline.has(device)) throw new NetworkError('offline')
    }
    return {
      append: async entry => {
        guard()
        const result = this.append(device, entry)
        if (this.dropAck.delete(device)) throw new NetworkError('ack lost')
        return result
      },
      read: async (after, limit) => {
        guard()
        return this.read(after, limit)
      },
      status: async () => {
        guard()
        return this.status()
      },
      getSnapshot: async () => {
        guard()
        return this.snapshot === null ? null : structuredClone(this.snapshot)
      },
      putSnapshot: async (snapshot, compactThrough) => {
        guard()
        if (this.refuseSnapshot.has(device)) {
          this.refusedSnapshots += 1
          throw new HubFailure('snapshot_not_allowed', 403)
        }
        return this.putSnapshot(snapshot, compactThrough)
      },
      deleteSpace: async expect => {
        guard()
        return this.deleteSpace(device, expect)
      },
    }
  }

  append(device: string, entry: HubEntry): AppendResult {
    if (entry.from !== device || entry.space !== this.space) throw new Error('unauthenticated')
    const size = Buffer.byteLength(JSON.stringify(entry))
    if (size > this.maxEntryBytes) throw new Error(`entry_too_large ${size}`)
    const match = /^r-([1-9][0-9]*)$/.exec(entry.id)
    if (match === null) throw new Error('invalid_id')
    const t = Number(match[1])
    const sender = this.senders.get(device) ?? {maxT: 0, kept: new Map()}
    this.senders.set(device, sender)
    const d = digest(entry)
    if (t <= sender.maxT) {
      const kept = sender.kept.get(t)
      if (kept === undefined) return {status: 'compacted'}
      return kept.digest === d ? {status: 'duplicate', seq: kept.seq} : {status: 'conflict'}
    }
    const used = this.used()
    if (used + size > this.quota + this.grace) return {status: 'capacity'}
    this.lastSeq += 1
    this.entries.push({seq: this.lastSeq, entry: structuredClone(entry), bytes: size})
    this.history.push(structuredClone(entry))
    sender.maxT = t
    sender.kept.set(t, {digest: d, seq: this.lastSeq})
    return {status: 'ok', seq: this.lastSeq, overQuota: used + size > this.quota}
  }

  private read(after: number, limit: number): HubPage | 'cursor_expired' {
    if (after < this.floorSeq) return 'cursor_expired'
    const page = this.entries.filter(item => item.seq > after).slice(0, limit)
    const last = page.length === 0 ? after : page[page.length - 1]!.seq
    return {entries: page.map(item => ({seq: item.seq, entry: structuredClone(item.entry)})), lastSeq: this.lastSeq, hasMore: last < this.lastSeq}
  }

  status(): HubStatus {
    const maxT: Record<string, number> = {}
    for (const [device, sender] of this.senders) maxT[device] = sender.maxT
    const snapshotSeq = this.snapshot?.snapshotSeq ?? 0
    const tailBytes = this.entries.filter(item => item.seq > snapshotSeq).reduce((sum, item) => sum + item.bytes, 0)
    return {lastSeq: this.lastSeq, floorSeq: this.floorSeq, snapshotSeq, maxT, tailBytes, overQuota: this.used() > this.quota}
  }

  private putSnapshot(snapshot: HubSnapshot, compactThrough: number): 'ok' | 'stale' {
    if (snapshot.space !== this.space || snapshot.snapshotSeq > this.lastSeq || compactThrough > snapshot.snapshotSeq) throw new Error('invalid_snapshot')
    for (const part of snapshot.parts) if (part.length > this.maxEntryBytes) throw new Error(`entry_too_large ${part.length}`)
    if (this.snapshot !== null && snapshot.snapshotSeq < this.snapshot.snapshotSeq) return 'stale'
    this.snapshot = structuredClone(snapshot)
    this.floorSeq = Math.max(this.floorSeq, compactThrough)
    const removed = new Set(this.entries.filter(item => item.seq <= this.floorSeq).map(item => item.seq))
    this.entries = this.entries.filter(item => !removed.has(item.seq))
    for (const sender of this.senders.values()) {
      for (const [t, kept] of sender.kept) if (removed.has(kept.seq)) sender.kept.delete(t)
    }
    return 'ok'
  }

  private deleteSpace(device: string, expect: number): 'ok' | 'changed' | 'not_sole' {
    if (this.members.size !== 1 || !this.members.has(device)) return 'not_sole'
    if (this.lastSeq > expect) return 'changed'
    this.entries = []
    this.lastSeq = 0
    this.floorSeq = 0
    this.snapshot = null
    this.senders.clear()
    return 'ok'
  }

  /** Every byte the hub stores, with all fake ciphertext opened, for plaintext scans. */
  plaintext(): string {
    const snapshot = this.snapshot === null ? '' : this.snapshot.parts.map(part => openFake(part) ?? '').join('')
    return reveal([this.entries.map(item => item.entry), snapshot])
  }
}

/** The plaintext inside one fake ciphertext, or null when `body` is not one. */
function openFake(body: string): string | null {
  try {
    const value = JSON.parse(Buffer.from(body, 'base64').toString('utf8')) as unknown
    return Array.isArray(value) && value.length === 4 && typeof value[2] === 'string' ? value[2] : null
  } catch {
    return null
  }
}

/**
 * Everything readable in `value` (a device file, hub records, snapshot text): strings, the plaintext of
 * every fake ciphertext nested at any depth, and the payload of part records joined per sender in order,
 * so text split across parts is still found.
 */
export function reveal(value: unknown): string {
  const out: string[] = []
  const parts = new Map<string, Buffer[]>()
  const walk = (node: unknown, from: string): void => {
    if (typeof node === 'string') {
      out.push(node)
      const inner = openFake(node)
      if (inner !== null) {
        out.push(inner)
        try {
          walk(JSON.parse(inner), from)
        } catch {
          // plain text
        }
      } else if (node.startsWith('{') || node.startsWith('[')) {
        try {
          walk(JSON.parse(node), from)
        } catch {
          // not JSON
        }
      }
      return
    }
    if (Array.isArray(node)) {
      for (const item of node) walk(item, from)
      return
    }
    if (node === null || typeof node !== 'object') return
    const object = node as Record<string, unknown>
    const sender = typeof object.from === 'string' && typeof object.body === 'string' ? object.from : from
    if (object.kind === 'part' && typeof object.data === 'string') {
      const key = `${from}|${String(object.of)}`
      parts.set(key, [...(parts.get(key) ?? []), Buffer.from(object.data, 'base64')])
    }
    for (const item of Object.values(object)) walk(item, sender)
  }
  walk(value, '')
  for (const chunks of parts.values()) out.push(Buffer.concat(chunks).toString('utf8'))
  return out.join('\n')
}

/** Shared per Space: which content-key epochs exist, and which each device holds. */
export class Keyring {
  epoch = 1
  /** The member-chain creator: the first device given a key. */
  creator: string | null = null
  held = new Map<string, Set<number>>()
  grant(device: string, epoch = this.epoch): void {
    const set = this.held.get(device) ?? new Set<number>()
    set.add(epoch)
    this.held.set(device, set)
  }
}

/** Deterministic stand-in for AEAD + signatures. The "ciphertext" is base64 of [epoch, ad, plaintext, nonce]; like real AEAD, its length depends only on the plaintext. */
export class FakeIdentity implements SyncIdentity {
  private nonce = 0
  constructor(readonly device: string, private readonly keys: Keyring) {
    keys.grant(device)
    keys.creator ??= device
  }

  creator(): string {
    return this.keys.creator!
  }

  epoch(): number {
    return this.keys.epoch
  }

  seal(epoch: number, ad: string, plaintext: string): string {
    // Real AEAD seals UTF-8 bytes: a lone surrogate would be corrupted.
    if (LONE_SURROGATE.test(plaintext)) throw new Error('malformed plaintext')
    this.nonce += 1
    return Buffer.from(JSON.stringify([epoch, ad, plaintext, `${this.device}#${String(this.nonce).padStart(9, '0')}`]), 'utf8').toString('base64')
  }

  open(epoch: number, ad: string, body: string): string | null {
    if (!(this.keys.held.get(this.device)?.has(epoch) ?? false)) throw new MissingKey(`epoch ${epoch}`)
    try {
      const [e, a, text] = JSON.parse(Buffer.from(body, 'base64').toString('utf8')) as [number, string, string]
      return e === epoch && a === ad ? text : null
    } catch {
      return null
    }
  }

  sign(entry: Omit<HubEntry, 'sig'>): string {
    return `${entry.from}:${digest(entry)}`
  }

  signSnapshot(snapshot: Omit<HubSnapshot, 'sig'>): string {
    return `${snapshot.from}:${digest(snapshot)}`
  }

  knows(device: string): boolean {
    void device // this fake knows every device; subclasses decide by it
    return true
  }

  verify(entry: HubEntry): boolean {
    const {sig, ...rest} = entry
    return sig === `${entry.from}:${digest(rest)}`
  }

  verifySnapshot(snapshot: HubSnapshot): boolean {
    const {sig, ...rest} = snapshot
    return sig === `${snapshot.from}:${digest(rest)}`
  }
}

export class MemoryCounters implements CounterStore {
  value: {n: number, t: number} | null = null
  read(): {n: number, t: number} | null {
    return this.value === null ? null : {...this.value}
  }
  write(value: {n: number, t: number}): void {
    this.value = {...value}
  }
}
