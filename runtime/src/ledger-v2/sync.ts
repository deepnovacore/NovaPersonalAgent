import type {Json, JsonObject} from './primitives.js'
import {LEDGER_VERSION, emptyCheckpoint, erasedDayHash, erasedMemoryHash, isCheckpoint, isValidOp, opEnvelope, redact, replayFrom, withoutErased, type Checkpoint, type ErasedItem, type LedgerState, type Op} from './replay.js'

// 11-sync-spec.md: one Space ledger kept in step with the others through a blind hub log.
// The engine is transport-agnostic: the hub, the keys and the storage are injected.

// ---- hub contract (11 §1, §13) ----

export interface HubEntry {v: 1, space: string, id: string, from: string, epoch: number, body: string, sig: string}
export interface HubSnapshot {v: 1, space: string, snapshotSeq: number, from: string, epoch: number, parts: string[], sig: string}
export type AppendResult =
  | {status: 'ok' | 'duplicate', seq: number, overQuota?: boolean}
  | {status: 'compacted' | 'conflict' | 'capacity' | 'rate'}
export interface HubPage {entries: {seq: number, entry: HubEntry}[], lastSeq: number, hasMore: boolean}
export interface HubStatus {
  lastSeq: number
  floorSeq: number
  snapshotSeq: number
  maxT: Record<string, number>
  /** Bytes of the records after the snapshot (11 §7). */
  tailBytes: number
  /** Over capacity, inside the grace allowance or past it (11 §13). */
  overQuota: boolean
}

export interface Hub {
  append(entry: HubEntry): Promise<AppendResult>
  read(after: number, limit: number): Promise<HubPage | 'cursor_expired'>
  status(): Promise<HubStatus>
  getSnapshot(): Promise<HubSnapshot | null>
  putSnapshot(snapshot: HubSnapshot, compactThrough: number): Promise<'ok' | 'stale'>
  deleteSpace(expectLastSeq: number): Promise<'ok' | 'changed' | 'not_sole'>
}

/** Thrown by `open` when the key for an epoch has not arrived yet: reading stops before that record. */
export class MissingKey extends Error {}

export interface SyncIdentity {
  /** The member-chain device id; equals HubEntry.from for this device. */
  readonly device: string
  /** The member-chain creator: the only device whose genesis parts count (11 §1). */
  creator(): string
  epoch(): number
  seal(epoch: number, ad: string, plaintext: string): string
  /** null when the body can never be opened (wrong key, tampered). Throws MissingKey when the key is not here yet. */
  open(epoch: number, ad: string, body: string): string | null
  sign(entry: Omit<HubEntry, 'sig'>): string
  signSnapshot(snapshot: Omit<HubSnapshot, 'sig'>): string
  verify(entry: HubEntry): boolean
  /** Whether the chain holds the device's signing key (a current or removed member): a bad signature from it is permanently bad, not early. */
  knows(device: string): boolean
  verifySnapshot(snapshot: HubSnapshot): boolean
}

/** 11 §8: counters reserved outside the ledger file, in non-migratable storage next to the device key. */
export interface CounterStore {
  read(): {n: number, t: number} | null
  write(value: {n: number, t: number}): void
}

// ---- local file (11 §2) ----

export type GenesisState = 'none' | 'sealed' | 'closing' | 'pre' | 'done' | 'disabling'

export interface OutboxRecord {t: number, entry: HubEntry, ops: string[], kind: 'ops' | 'part' | 'genesis' | 'close' | 'cut'}
export interface OpenGroup {from: string, t: number, of: 'op' | 'genesis', total: number, gen: number, records: HubEntry[]}
export interface Owed {seq: number, id?: string}

export interface SyncFile {
  schema_version: 3
  space: string
  device: string
  n: number
  t: number
  checkpoint: Checkpoint
  cursor: number
  genesis: {state: GenesisState, gen: number}
  /** Highest own record number the hub has acknowledged during genesis (11 §2). */
  acked: number
  confirmed: Op[]
  pending: Op[]
  outbox: OutboxRecord[]
  /** Pending ops the hub has accepted (or answered "compacted" for) but whose echo has not been read yet. */
  inflight: string[]
  /**
   * Multipart ops whose last part the hub accepted, not read back yet. A cut may still void them, so no later
   * own op is sealed until they are read: own ops keep their n order (11 §4).
   */
  parted: string[]
  /** Pending ops whose sealed bytes were discarded and that may already be on the hub (11 §4, §9). */
  uncertain: string[]
  /** Record numbers of own part records discarded before they were known to be on the hub (11 §9). */
  voided: number[]
  /**
   * Set when an own unfinished group was dropped from this file (11 §9). Its last part may still have landed,
   * so this file may differ from the formal log: no snapshot from it, and a resync once own erases are confirmed.
   */
  rebuild?: boolean
  owed: Owed[]
  open: OpenGroup[]
  /** The hub answered "over quota": only records up to the earliest pending erase are sent (11 §4). */
  quota: boolean
  /** Set when the ledger must stop and resync (11 §5 step 1, §8). */
  broken: string | null
  local: JsonObject
}

export interface SyncOptions {
  identity: SyncIdentity
  counters: CounterStore
  save: (file: SyncFile) => void
  /** Hub single-record limit in bytes, measured on the signed record JSON (11 §1). */
  maxEntryBytes?: number
  /** Background-work owner: writes the periodic snapshot (11 §7). */
  owner?: boolean
  /** Asked at each snapshot duty instead of `owner` when set: ownership can change while the ledger is open (S7). */
  ownerNow?: () => boolean
  /** Fold `confirmed` into the checkpoint at this length (09 §7.1). */
  foldAt?: number
  /** Periodic snapshot threshold, in records after the last snapshot. */
  snapshotEvery?: number
  /** Periodic snapshot threshold, in bytes after the last snapshot. */
  snapshotBytes?: number
  /** Space capacity on the hub; a single payload may use at most a quarter of it (11 §1). */
  capacity?: number
  pageSize?: number
}

const ERASES = new Set(['entry.forget', 'diary.delete'])
/** Own confirmed ops that leave compaction debt (11 §7). */
const OWED = new Set(['entry.forget', 'diary.delete', 'diary.drop'])
/** An erase replay would accept: only those may blank anything early (11 §9). */
const isErase = (op: Op): boolean => ERASES.has(op.type) && isValidOp(op)
const RESERVE = 64

function clone<T>(value: T): T {
  return JSON.parse(JSON.stringify(value)) as T
}

const utf8 = new TextDecoder('utf-8', {fatal: true})
const BASE64 = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/

/** Strict base64: canonical padding only, so every engine decodes the same bytes. */
function decodeBase64(data: string): Buffer | null {
  if (!BASE64.test(data)) return null
  const raw = Buffer.from(data, 'base64')
  return raw.toString('base64') === data ? raw : null
}

/** Base64 size of `n` raw bytes. */
const b64Size = (n: number): number => 4 * Math.ceil(n / 3)
const bytes = (value: unknown): number => Buffer.byteLength(JSON.stringify(value), 'utf8')

/** 11 §13: the Space capacity on the hub unless the options say otherwise. */
export const DEFAULT_CAPACITY = 256 * 1024 * 1024

/** 11 §1: whether a payload is over a quarter of the Space capacity, base64 encoded (refused at write time). */
export function payloadTooLarge(payload: unknown, capacity: number = DEFAULT_CAPACITY): boolean {
  return b64Size(bytes(payload)) > capacity / 4
}

function isObject(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

function opMaxN(seen: Checkpoint['seen'], device: string): number {
  const ranges = Object.hasOwn(seen, device) ? seen[device]! : []
  return ranges.length === 0 ? 0 : ranges[ranges.length - 1]![1]
}

/**
 * 11 §9: blank a forgotten entry's (or deleted day's) text inside a checkpoint without applying the erase itself. The
 * local `erased` table keeps the hash of what it said (once per op that wrote it), so a `merge` still compares with it.
 */
export function preErase(checkpoint: Checkpoint, op: Op): Checkpoint {
  const body = op.body as JsonObject
  const next = clone(checkpoint)
  const record = (key: 'memory' | 'diary', id: string, item: JsonObject, hash: () => string): void => {
    const table = next.erased ??= {}
    const map: Record<string, ErasedItem> = table[key] ??= {}
    if (Object.hasOwn(map, id) && map[id]!.op === item.op) return
    Object.defineProperty(map, id, {value: {op: item.op as string, hash: hash()}, writable: true, enumerable: true, configurable: true})
  }
  if (op.type === 'entry.forget' && typeof body.entry === 'string' && Object.hasOwn(next.state.entries, body.entry)) {
    const entry = next.state.entries[body.entry]!
    record('memory', body.entry, entry, () => erasedMemoryHash(entry.content!))
    entry.content = {}
    entry.evidence = (entry.evidence as JsonObject[]).map(item => {
      const {quote: _quote, ...rest} = item
      return rest
    })
  } else if (op.type === 'diary.delete' && typeof body.day === 'string' && Object.hasOwn(next.state.diary.entries, body.day)) {
    const day = next.state.diary.entries[body.day]!
    record('diary', body.day, day, () => erasedDayHash(day.text as string))
    day.text = ''
  }
  return next
}

/**
 * 11 §9: `erased` without the items the checkpoint no longer has as blanked (their erase was folded in, or another op
 * wrote them since): a checkpoint with nothing left in it has no table.
 */
function pruneErased(checkpoint: Checkpoint): Checkpoint {
  const erased = checkpoint.erased
  if (erased === undefined) return checkpoint
  const {entries, diary} = checkpoint.state
  const keep = (map: Record<string, ErasedItem> | undefined, items: Record<string, JsonObject>): Record<string, ErasedItem> | undefined => {
    if (map === undefined) return undefined
    const kept = Object.fromEntries(Object.entries(map).filter(([id, item]) => Object.hasOwn(items, id) && items[id]!.op === item.op))
    return Object.keys(kept).length === 0 ? undefined : kept
  }
  const memory = keep(erased.memory, entries), days = keep(erased.diary, diary.entries)
  const next = withoutErased(checkpoint)
  if (memory === undefined && days === undefined) return next
  return {...next, erased: {...(memory === undefined ? {} : {memory}), ...(days === undefined ? {} : {diary: days})}}
}

// ---- record plaintext (11 §1) ----

type Plain =
  | {kind: 'ops', ops: unknown[]}
  | {kind: 'part', of: 'op' | 'genesis', k: number, total: number, gen: number, data: string}
  | {kind: 'cut'}

function parsePlain(text: string): Plain | 'newer' | null {
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch {
    return null
  }
  if (!isObject(value) || value.v !== 1 || !Number.isSafeInteger(value.ledger)) return null
  if ((value.ledger as number) > LEDGER_VERSION) return 'newer'
  if (value.kind === 'ops' && Array.isArray(value.ops)) return {kind: 'ops', ops: value.ops}
  if (value.kind === 'cut') return {kind: 'cut'}
  if (value.kind === 'part' && (value.of === 'op' || value.of === 'genesis') && typeof value.data === 'string' &&
    Number.isSafeInteger(value.k) && Number.isSafeInteger(value.total) && (value.k as number) >= 1 &&
    (value.k as number) <= (value.total as number)) {
    const gen = value.of === 'genesis' ? value.gen : 0
    if (!Number.isSafeInteger(gen)) return null
    return {kind: 'part', of: value.of, k: value.k as number, total: value.total as number, gen: gen as number, data: value.data}
  }
  return null
}

const entryAd = (e: {space: string, from: string, epoch: number, id: string}): string => `${e.space}|${e.from}|${e.epoch}|${e.id}`
const snapshotAd = (s: {space: string, from: string, epoch: number, snapshotSeq: number}, k: number): string =>
  `${s.space}|${s.from}|${s.epoch}|snapshot-${s.snapshotSeq}|${k}`

// ---- reading the hub log (11 §1, §5) ----

/** Everything needed to turn hub records into the formal log, shared by the ledger and the in-memory rebuild of §7. */
interface Reader {
  space: string
  checkpoint: Checkpoint
  confirmed: Op[]
  open: OpenGroup[]
  cursor: number
  /** True once the genesis phase is over (11 §1). */
  started: boolean
  creator: string
}

/** `stray`: a later part whose group is gone (interrupted or cut); it is never read. */
type Expanded = {kind: 'ops', ops: Op[], dupes: number} | {kind: 'none', stray?: true}

class Stop extends Error {
  constructor(readonly why: 'key' | 'newer' | 'reset') {
    super(why)
  }
}

function decrypt(identity: SyncIdentity, entry: HubEntry): string | null {
  return identity.open(entry.epoch, entryAd(entry), entry.body)
}

/**
 * Feed one hub record into `reader`. Returns the ops it appended to `confirmed`.
 * Throws Stop when the record cannot be read yet (missing key, newer ledger format).
 */
function feed(reader: Reader, identity: SyncIdentity, seq: number, entry: HubEntry): Expanded {
  // 11 §8: hub sequences only grow; a record at or behind the cursor means the hub was reset.
  if (seq <= reader.cursor) throw new Stop('reset')
  const result = feedInner(reader, identity, entry)
  reader.cursor = seq
  return result
}

function feedInner(reader: Reader, identity: SyncIdentity, entry: HubEntry): Expanded {
  if (entry.space !== reader.space || !identity.verify(entry)) return {kind: 'none'}
  const tOf = /^r-([1-9][0-9]*)$/.exec(entry.id)
  const t = tOf === null ? 0 : Number(tOf[1])
  const plainText = decrypt(identity, entry) // may throw MissingKey
  const plain = plainText === null || t === 0 ? null : parsePlain(plainText)
  if (plain === 'newer') throw new Stop('newer')
  // Any other record from this sender interrupts its open group (11 §1).
  const group = reader.open.find(g => g.from === entry.from)
  const continues = plain !== null && plain.kind === 'part' && group !== undefined && plain.k > 1 &&
    group.t + group.records.length === t && group.records.length + 1 === plain.k &&
    group.total === plain.total && group.of === plain.of && group.gen === plain.gen
  if (group !== undefined && !continues) reader.open = reader.open.filter(g => g !== group)
  if (plain === null) return {kind: 'none'}
  if (plain.kind === 'part' && plain.of === 'genesis' && (reader.started || entry.from !== reader.creator)) return {kind: 'none'}
  if (!(plain.kind === 'part' && plain.of === 'genesis')) reader.started = true
  if (plain.kind === 'cut') {
    // 11 §1, §7: a cut ends every unfinished group, so a snapshot taken right here carries none.
    reader.open = []
    return {kind: 'none'}
  }
  if (plain.kind === 'part') {
    let current: OpenGroup
    if (continues) {
      current = group!
      current.records.push(entry)
    } else if (plain.k === 1) {
      current = {from: entry.from, t, of: plain.of, total: plain.total, gen: plain.gen, records: [entry]}
      reader.open.push(current)
    } else {
      return {kind: 'none', stray: true}
    }
    if (current.records.length < current.total) return {kind: 'none'}
    reader.open = reader.open.filter(g => g !== current)
    // Each part is decoded on its own, then the bytes are joined (11 §1).
    const chunks: Buffer[] = []
    for (const record of current.records) {
      const text = decrypt(identity, record)
      const part = text === null ? null : parsePlain(text)
      if (part === null || part === 'newer' || part.kind !== 'part') return {kind: 'none'}
      const raw = decodeBase64(part.data)
      if (raw === null) return {kind: 'none'}
      chunks.push(raw)
    }
    let payload: unknown
    try {
      payload = JSON.parse(utf8.decode(Buffer.concat(chunks)))
    } catch {
      return {kind: 'none'}
    }
    if (current.of === 'genesis') {
      if (!isCheckpoint(reader.space, payload)) return {kind: 'none'}
      // 11 §9: `erased` is local only; one read from the hub says nothing.
      reader.checkpoint = withoutErased(payload)
      reader.confirmed = []
      return {kind: 'none'}
    }
    return accept(reader, entry.from, [payload])
  }
  return accept(reader, entry.from, plain.ops)
}

function accept(reader: Reader, from: string, ops: unknown[]): Expanded {
  const out: Op[] = []
  let dupes = 0
  const taken = new Set(validIds(reader.confirmed))
  for (const raw of ops) {
    if (!isObject(raw) || raw.device !== from) continue
    const op = opEnvelope(raw)
    // Only an envelope-valid op takes its id, as in replay (09 §3 step 2).
    if (op !== null) {
      // An envelope-valid duplicate is skipped by replay anyway: keep no copy of its body (11 §5 step 2).
      if (taken.has(op.id) || inSeen(reader.checkpoint, from, op.n)) {
        dupes += 1
        continue
      }
      taken.add(op.id)
    }
    out.push((op ?? raw) as unknown as Op)
  }
  reader.confirmed.push(...out)
  return {kind: 'ops', ops: out, dupes}
}

/** Ids of the envelope-valid ops in `ops`. */
function validIds(ops: unknown[]): string[] {
  const ids: string[] = []
  for (const raw of ops) {
    const op = opEnvelope(raw)
    if (op !== null) ids.push(op.id)
  }
  return ids
}

function inSeen(checkpoint: Checkpoint, device: string, n: number): boolean {
  if (!Object.hasOwn(checkpoint.seen, device)) return false
  return checkpoint.seen[device]!.some(([a, b]) => n >= a && n <= b)
}

// ---- the ledger ----

export class SyncLedger {
  private file: SyncFile
  private readonly identity: SyncIdentity
  private readonly counters: CounterStore
  private readonly persist: (file: SyncFile) => void
  private readonly maxEntryBytes: number
  private readonly owner: boolean
  private readonly ownerNow: (() => boolean) | null
  private readonly foldAt: number
  private readonly snapshotEvery: number
  private readonly snapshotBytes: number
  private readonly capacity: number
  private readonly pageSize: number
  private reserved: {n: number, t: number} | null
  /** 11 §8: the hub's max t, held until the log has been read to the head. */
  private recoverT: number | null = null
  private cached: LedgerState | null = null
  private running: Promise<void> | null = null
  /** The last pull read every record to the hub head (none stopped at a key not here yet or a newer version). */
  private complete = false

  private constructor(file: SyncFile, options: SyncOptions) {
    this.file = file
    this.identity = options.identity
    this.counters = options.counters
    this.persist = options.save
    this.maxEntryBytes = options.maxEntryBytes ?? 64 * 1024
    this.owner = options.owner ?? false
    this.ownerNow = options.ownerNow ?? null
    this.foldAt = options.foldAt ?? 128
    this.snapshotEvery = options.snapshotEvery ?? 512
    this.snapshotBytes = options.snapshotBytes ?? 1024 * 1024
    this.capacity = options.capacity ?? DEFAULT_CAPACITY
    this.pageSize = options.pageSize ?? 256
    this.reserved = this.counters.read()
    if (this.reserved !== null) {
      this.file.n = Math.max(this.file.n, this.reserved.n)
      this.file.t = Math.max(this.file.t, this.reserved.t)
    }
  }

  /** A Space created on this device (11 §2): writes are local until the first connection. */
  static create(space: string, options: SyncOptions): SyncLedger {
    if (options.counters.read() === null) options.counters.write({n: 0, t: 0})
    return new SyncLedger(SyncLedger.blank(space, options.identity.device, 'none'), options)
  }

  /** A device joining an existing Space: it starts from the hub (11 §6). */
  static join(space: string, options: SyncOptions): SyncLedger {
    // No counter entry is made up here: this key may have written to the Space before (11 §8).
    return new SyncLedger(SyncLedger.blank(space, options.identity.device, 'pre'), options)
  }

  /**
   * 11 §2 "upgrade from v2": an existing single-device ledger, its whole state folded into the checkpoint (seen keeps
   * every old id), local only until the first connection sends it as the genesis.
   */
  static adopt(space: string, checkpoint: Checkpoint, local: JsonObject, options: SyncOptions): SyncLedger {
    if (options.counters.read() === null) options.counters.write({n: 0, t: 0})
    const file = SyncLedger.blank(space, options.identity.device, 'none')
    const next = clone(checkpoint)
    next.state.space = space
    file.checkpoint = next
    file.n = opMaxN(next.seen, options.identity.device)
    file.local = clone(local)
    const ledger = new SyncLedger(file, options)
    ledger.save()
    return ledger
  }

  static open(file: SyncFile, options: SyncOptions): SyncLedger {
    const ledger = new SyncLedger(clone(file), options)
    // 11 §8: a hub-connected file whose device id is not this key's was copied here.
    if (file.genesis.state !== 'none' && file.device !== options.identity.device) {
      ledger.file.broken = 'foreign_file'
    }
    return ledger
  }

  private static blank(space: string, device: string, state: GenesisState): SyncFile {
    return {
      schema_version: 3, space, device, n: 0, t: 0,
      checkpoint: emptyCheckpoint(space), cursor: 0, genesis: {state, gen: 0}, acked: 0,
      confirmed: [], pending: [], outbox: [], inflight: [], parted: [], uncertain: [], voided: [], owed: [], open: [],
      quota: false, broken: null, local: {},
    }
  }

  snapshotFile(): SyncFile {
    return clone(this.file)
  }

  get broken(): string | null {
    return this.file.broken
  }

  /** 11 §10.1: whether the last pull read the hub to its head, every record opened. */
  get readToHead(): boolean {
    return this.complete
  }

  get connected(): boolean {
    return this.file.genesis.state !== 'none'
  }

  /** Own ops or records not on the hub yet. */
  get hasUnsent(): boolean {
    const state = this.file.genesis.state
    return this.file.pending.length > 0 || this.file.outbox.length > 0 || (state !== 'done' && state !== 'pre')
  }

  /** The Space's genesis has been sent (or read) and closed. */
  get reachedGenesis(): boolean {
    return this.file.genesis.state === 'done'
  }

  /** Space capacity on the hub: a single payload may use at most a quarter of it (11 §1). */
  get payloadCapacity(): number {
    return this.capacity
  }

  /** The n the next own op will get. */
  get nextN(): number {
    return this.file.n + 1
  }

  get local(): JsonObject {
    return clone(this.file.local)
  }

  /** One file-local value (not synced); null removes it. */
  setLocal(key: string, value: Json | null): void {
    this.setLocalAll({[key]: value})
  }

  /** File-local values (null removes) in one save. */
  setLocalAll(local: Record<string, Json | null>): void {
    const next = {...this.file.local}
    for (const [key, value] of Object.entries(local)) {
      if (value === null) delete next[key]
      else next[key] = clone(value)
    }
    this.file.local = next
    this.save()
  }

  /** The shown state with its seen ids, as a checkpoint. */
  head(): Checkpoint {
    return replayFrom(replayFrom(this.file.checkpoint, this.file.confirmed), this.file.pending)
  }

  /** 11 §2: the state shown = checkpoint, then confirmed, then pending. */
  state(): LedgerState {
    if (this.cached === null) {
      this.cached = replayFrom(replayFrom(this.file.checkpoint, this.file.confirmed), this.file.pending).state
    }
    return this.cached
  }

  private save(): void {
    this.cached = null
    this.persist(clone(this.file))
  }

  // ---- counters (11 §8) ----

  private allocate(kind: 'n' | 't'): number {
    if (this.reserved === null) {
      // 11 §8: a connected ledger whose counter entry is gone waits for the hub's maxima.
      if (this.connected) throw new Error('counter_unknown')
      this.reserved = {n: this.file.n, t: this.file.t}
      this.counters.write(this.reserved)
    }
    const next = this.file[kind] + 1
    if (next > this.reserved[kind]) {
      this.reserved = {...this.reserved, [kind]: next + RESERVE - 1}
      this.counters.write(this.reserved)
    }
    this.file[kind] = next
    return next
  }

  private raiseCounters(n: number, t: number): void {
    this.file.n = Math.max(this.file.n, n)
    this.file.t = Math.max(this.file.t, t)
    const floor = {n: Math.max(this.reserved?.n ?? 0, this.file.n), t: Math.max(this.reserved?.t ?? 0, this.file.t)}
    this.reserved = floor
    this.counters.write(floor)
  }

  // ---- writing (11 §3) ----

  /** Append one op of this device. Erases also blank earlier text right away (11 §9). */
  write(draft: {by: Op['by'], type: string, body: Json, at: string}): Op {
    return this.writeAll([draft])[0]!
  }

  /**
   * Appends `drafts` in order and sets the file-local values in `local` (null removes) in one save: all of it or, when
   * an op is refused, none of it (its numbers stay used). 11 §10.1: a join's merge and its pending mark go together.
   */
  writeAll(drafts: readonly {by: Op['by'], type: string, body: Json, at: string}[], local: Record<string, Json | null> = {}): Op[] {
    if (this.file.broken !== null) throw new Error(`broken:${this.file.broken}`)
    if (this.file.genesis.state === 'disabling') throw new Error('disabling')
    const before = clone(this.file)
    const ops: Op[] = []
    try {
      for (const draft of drafts) ops.push(this.writeOne(draft))
    } catch (error) {
      this.file = {...before, n: this.file.n}
      this.save()
      throw error
    }
    if (Object.keys(local).length > 0) {
      const next = {...this.file.local}
      for (const [key, value] of Object.entries(local)) {
        if (value === null) delete next[key]
        else next[key] = clone(value)
      }
      this.file.local = next
    }
    try {
      this.save()
    } catch (error) {
      // Not on disk, so not written: ops kept in memory would be shown (and taken as sent) until a restart lost them.
      // An erase stays, though: it already blanked text in pending ops and records, which must not go out again
      // before the erase is retried (11 §9). The next save writes it.
      if (!ops.some(isErase)) {
        this.file = {...before, n: this.file.n}
        this.cached = null
      }
      throw error
    }
    return ops
  }

  private writeOne(draft: {by: Op['by'], type: string, body: Json, at: string}): Op {
    const n = this.allocate('n')
    const device = this.file.device
    const op: Op = {id: `${device}:${n}`, device, n, at: draft.at, by: draft.by, type: draft.type, body: clone(draft.body)}
    // A malformed envelope could never be reconciled with its echo; the number stays used.
    if (opEnvelope(op) === null) throw new Error('invalid_op')
    // 11 §1: refused at write time; the number stays used.
    if (this.tooLarge(op)) throw new Error('payload_too_large')
    if (!this.connected) {
      this.file.confirmed.push(op)
      const erase = isErase(op)
      this.file.confirmed = redact(this.file.confirmed, this.file.checkpoint) as Op[]
      if (this.file.confirmed.length >= this.foldAt || (erase && this.hasCheckpointContent())) this.fold()
    } else {
      this.file.pending.push(op)
      if (isErase(op)) this.eraseNow()
    }
    return op
  }

  /** 11 §1: a payload may use at most a quarter of the Space capacity, base64 encoded. */
  private tooLarge(payload: unknown): boolean {
    return payloadTooLarge(payload, this.capacity)
  }

  private hasCheckpointContent(): boolean {
    return JSON.stringify(withoutErased(this.file.checkpoint)) !== JSON.stringify(emptyCheckpoint(this.file.space))
  }

  private fold(): void {
    this.file.checkpoint = replayFrom(this.file.checkpoint, this.file.confirmed)
    this.file.confirmed = []
    this.reErase()
  }

  /** Unconfirmed erases of this device, in n order. */
  private pendingErases(): Op[] {
    return this.file.pending.filter(isErase)
  }

  /** 11 §9: keep checkpoint, confirmed and pending free of text that an unconfirmed erase removes. */
  private reErase(): void {
    this.file.checkpoint = pruneErased(this.file.checkpoint)
    for (const op of this.pendingErases()) this.file.checkpoint = preErase(this.file.checkpoint, op)
    const all = redact([...this.file.confirmed, ...this.file.pending], this.file.checkpoint) as Op[]
    this.file.confirmed = all.slice(0, this.file.confirmed.length)
    this.file.pending = all.slice(this.file.confirmed.length)
  }

  private eraseNow(): void {
    const before = new Map(this.file.pending.map(op => [op.id, JSON.stringify(op)]))
    this.reErase()
    const changed = new Set(this.file.pending.filter(op => before.get(op.id) !== JSON.stringify(op)).map(op => op.id))
    if (this.file.genesis.state === 'sealed' || this.file.genesis.state === 'closing') {
      // 11 §9: abandon this generation; the next one carries the erased checkpoint.
      if (this.file.genesis.state === 'sealed') {
        this.file.outbox = []
        this.sealGenesis(this.file.genesis.gen + 1)
      }
      return
    }
    const hit = this.file.outbox.findIndex(record => record.ops.some(id => changed.has(id)))
    // Drop the bytes from the first affected record on: order within this device must hold (11 §4).
    if (hit >= 0) this.markUncertain(hit)
    // 11 §9: any own unfinished group may hold the erased text; drop them all and rebuild later.
    const kept = this.file.open.filter(group => group.from !== this.identity.device)
    if (kept.length !== this.file.open.length) this.file.rebuild = true
    this.file.open = kept
  }

  /**
   * 11 §1, §9: an own unfinished group whose next part was discarded is void (the next own record
   * interrupts it), and it may hold erased text: drop it from this file now. Only discarded parts
   * count: a next part missing from the outbox because the hub took it is still coming.
   */
  private pruneOwnOpen(): void {
    const kept = this.file.open.filter(group => group.from !== this.identity.device ||
      !this.file.voided.includes(group.t + group.records.length))
    // A discarded part may still have landed (its answer was lost): rebuild later (11 §9).
    if (kept.length !== this.file.open.length) this.file.rebuild = true
    this.file.open = kept
  }

  /** Drop the outbox from `from` on; its ops may be on the hub already (11 §4, §9). */
  private markUncertain(from: number): void {
    for (const record of this.file.outbox.slice(from)) {
      for (const id of record.ops) if (!this.file.uncertain.includes(id)) this.file.uncertain.push(id)
      if (record.kind === 'part' && !this.file.voided.includes(record.t)) this.file.voided.push(record.t)
    }
    this.file.outbox = this.file.outbox.slice(0, from)
    this.pruneOwnOpen()
  }

  // ---- genesis (11 §1, §2) ----

  private sealGenesis(gen: number): void {
    // 11 §9: the genesis is the Space's checkpoint as sent, blanked items and all: nothing compares by hash after it.
    this.file.checkpoint = withoutErased(this.file.checkpoint)
    const text = JSON.stringify(this.file.checkpoint)
    this.file.genesis = {state: 'sealed', gen}
    this.file.outbox = this.sealParts('genesis', text, gen).map(record => ({...record, kind: 'genesis' as const}))
  }

  private startGenesis(): void {
    this.file.checkpoint = replayFrom(this.file.checkpoint, this.file.confirmed)
    this.file.confirmed = []
    const device = this.identity.device
    if (this.file.device !== device) {
      this.file.device = device
      this.file.n = 0
    }
    this.raiseCounters(opMaxN(this.file.checkpoint.seen, device), 0)
    this.sealGenesis(this.file.genesis.gen + 1)
  }

  private startGenesisChecked(): boolean {
    if (this.tooLarge(replayFrom(this.file.checkpoint, this.file.confirmed))) {
      this.breakFor('payload_too_large')
      return false
    }
    this.startGenesis()
    return true
  }

  // ---- sealing (11 §1, §4) ----

  private entry(t: number, plain: JsonObject): HubEntry {
    const epoch = this.identity.epoch()
    const base = {v: 1 as const, space: this.file.space, id: `r-${t}`, from: this.identity.device, epoch, body: ''}
    base.body = this.identity.seal(epoch, entryAd(base), JSON.stringify(plain))
    return {...base, sig: this.identity.sign(base)}
  }

  /** 11 §1: split the UTF-8 bytes of `text`; each part carries its own base64 chunk. */
  private sealParts(of: 'op' | 'genesis', text: string, gen: number): OutboxRecord[] {
    const raw = Buffer.from(text, 'utf8')
    const piece = (k: number, size: number): string => raw.subarray((k - 1) * size, k * size).toString('base64')
    // Find a chunk size whose signed records fit; base64 needs no JSON escaping, so this converges fast.
    let chunk = Math.max(192, Math.floor(this.maxEntryBytes / 3))
    for (;;) {
      const total = Math.max(1, Math.ceil(raw.length / chunk))
      const probeT = this.file.t + total
      const probe = this.entry(probeT, {v: 1, ledger: LEDGER_VERSION, kind: 'part', of, k: total, total, gen, data: piece(1, chunk)})
      if (bytes(probe) <= this.maxEntryBytes) break
      chunk = Math.floor(chunk * 0.8)
      if (chunk < 48) throw new Error('entry_limit_too_small')
    }
    const total = Math.max(1, Math.ceil(raw.length / chunk))
    const records: OutboxRecord[] = []
    for (let k = 1; k <= total; k += 1) {
      const t = this.allocate('t')
      const plain: JsonObject = {v: 1, ledger: LEDGER_VERSION, kind: 'part', of, k, total, data: piece(k, chunk)}
      if (of === 'genesis') plain.gen = gen
      records.push({t, entry: this.entry(t, plain), ops: [], kind: 'part'})
    }
    return records
  }

  private sealNext(): boolean {
    // A multipart op not read back yet may still be cut and resent: nothing of this device may overtake it.
    if (this.file.parted.length > 0) return false
    const blocked = new Set([...this.file.inflight, ...this.file.uncertain])
    let candidates = this.file.pending.filter(op => !blocked.has(op.id))
    if (candidates.length === 0) return false
    if (this.file.quota) {
      const erase = this.pendingErases()[0]
      if (erase === undefined) return false
      candidates = candidates.filter(op => op.n <= erase.n)
      if (candidates.length === 0) return false
    }
    const fits = (count: number): boolean =>
      bytes(this.entry(this.file.t + 1, {v: 1, ledger: LEDGER_VERSION, kind: 'ops', ops: candidates.slice(0, count) as unknown as Json[]})) <= this.maxEntryBytes
    // Largest prefix that fits: exponential probe, then binary search.
    let lo = 0
    let hi = 1
    while (hi <= candidates.length && fits(hi)) {
      lo = hi
      hi *= 2
    }
    hi = Math.min(hi, candidates.length + 1)
    while (hi - lo > 1) {
      const mid = (lo + hi) >> 1
      if (fits(mid)) lo = mid
      else hi = mid
    }
    const batch = candidates.slice(0, lo)
    if (batch.length === 0) {
      const op = candidates[0]!
      const records = this.sealParts('op', JSON.stringify(op), 0).map(record => ({...record, ops: [op.id]}))
      this.file.outbox.push(...records)
      return true
    }
    const t = this.allocate('t')
    this.file.outbox.push({t, entry: this.entry(t, {v: 1, ledger: LEDGER_VERSION, kind: 'ops', ops: batch as unknown as Json[]}), ops: batch.map(op => op.id), kind: 'ops'})
    return true
  }

  // ---- one sync step ----

  /**
   * Run one round against the hub: finish a pending disable, start genesis, pull, send what is due,
   * and write a snapshot when owed. Network errors propagate; the file is only saved at consistent points.
   */
  async sync(hub: Hub): Promise<void> {
    return this.exclusive(() => this.round(hub))
  }

  /** 11 §5 on its own: read to the hub head. Waits for a running round first. */
  async pull(hub: Hub): Promise<void> {
    return this.exclusive(() => this.pullInner(hub))
  }

  /** One network task at a time, so no stale read overwrites newer state; writes may still land meanwhile. */
  private async exclusive(task: () => Promise<void>): Promise<void> {
    while (this.running !== null) await this.running.catch(() => undefined)
    const run = task().finally(() => {
      if (this.running === run) this.running = null
    })
    this.running = run
    return run
  }

  private async round(hub: Hub): Promise<void> {
    if (this.file.broken !== null) return
    const state = this.file.genesis.state
    if (state === 'disabling') return this.finishDisable(hub)
    if (state === 'none') {
      const status = await hub.status()
      const snapshot = await hub.getSnapshot()
      if (status.lastSeq !== 0 || snapshot !== null) {
        this.file.broken = 'hub_not_empty'
        this.save()
        return
      }
      if (!this.startGenesisChecked()) return
      this.save()
    }
    if (this.file.genesis.state === 'sealed' || this.file.genesis.state === 'closing') {
      // 11 §8: a hub that lost acknowledged genesis records was reset.
      const status = await hub.status()
      const hubT = status.maxT[this.identity.device] ?? 0
      if (hubT < this.file.acked) {
        this.breakFor('hub_reset')
        return
      }
      if (this.reserved === null) {
        // 11 §8: during genesis the hub holds only the creator's genesis, so both maxima are known now.
        const ownN = Math.max(opMaxN(this.file.checkpoint.seen, this.file.device), ...this.file.pending.map(op => op.n), 0)
        this.raiseCounters(ownN, hubT)
        this.save()
      }
      await this.sendGenesis(hub)
      return
    }
    await this.checkCounters(hub)
    if (this.file.broken !== null) return
    await this.pullInner(hub)
    if (this.file.broken !== null) return
    // 11 §9: a dropped own group is settled once own erases are confirmed: read the formal log again.
    if (this.file.rebuild === true && this.pendingErases().length === 0) await this.resync(hub)
    if (this.file.broken !== null) return
    await this.send(hub)
    await this.snapshotDuty(hub)
  }

  private async sendGenesis(hub: Hub): Promise<void> {
    while (this.file.outbox.length > 0) {
      let record = this.file.outbox[0]!
      if (record.entry.epoch !== this.identity.epoch()) {
        // 11 §4: reseal under the new key; an abandoned generation is compacted later (§7).
        if (this.file.genesis.state === 'sealed') this.sealGenesis(this.file.genesis.gen + 1)
        else this.file.outbox = [this.closeRecord()]
        this.save()
        record = this.file.outbox[0]!
      }
      const result = await hub.append(record.entry)
      if (result.status !== 'ok' && result.status !== 'duplicate') {
        if (result.status === 'conflict') this.breakFor('t_conflict')
        return
      }
      this.file.acked = Math.max(this.file.acked, record.t)
      // A write during the wait may have replaced the queue: the answer then belongs to an abandoned record.
      if (this.file.outbox[0] !== record) {
        this.save()
        continue
      }
      this.file.outbox.shift()
      if (record.kind === 'close') {
        this.file.genesis = {state: 'done', gen: this.file.genesis.gen}
        this.file.cursor = result.seq
        if (this.file.genesis.gen > 1) this.file.owed.push({seq: result.seq})
      } else if (this.file.outbox.length === 0) {
        this.file.genesis = {state: 'closing', gen: this.file.genesis.gen}
        this.file.outbox.push(this.closeRecord())
      }
      this.save()
    }
  }

  private closeRecord(): OutboxRecord {
    const t = this.allocate('t')
    return {t, entry: this.entry(t, {v: 1, ledger: LEDGER_VERSION, kind: 'ops', ops: []}), ops: [], kind: 'close'}
  }

  private breakFor(why: string): void {
    this.file.broken = why
    this.save()
  }

  /** 11 §8: counters known, not behind the hub. */
  private async checkCounters(hub: Hub): Promise<void> {
    const status = await hub.status()
    if (status.lastSeq < this.file.cursor) {
      this.breakFor('hub_reset')
      return
    }
    if (this.file.quota !== status.overQuota) {
      // 11 §4: compaction (by anyone) can lift the limit.
      this.file.quota = status.overQuota
      this.save()
    }
    const hubT = status.maxT[this.identity.device] ?? 0
    if (this.reserved === null) {
      // Allocation stays locked until the log has been read to the head (11 §8).
      this.recoverT = hubT
      return
    }
    if (hubT > this.file.t) {
      // Both stores lost track: discard local state and start again from the hub.
      this.file.pending = []
      this.file.outbox = []
      this.file.inflight = []
      this.file.parted = []
      this.file.uncertain = []
      this.raiseCounters(0, hubT)
      await this.resync(hub)
    }
  }

  private reader(): Reader {
    return {
      space: this.file.space,
      checkpoint: this.file.checkpoint,
      confirmed: this.file.confirmed,
      open: this.file.open,
      cursor: this.file.cursor,
      started: this.file.genesis.state !== 'pre',
      creator: this.identity.creator(),
    }
  }

  private async resync(hub: Hub): Promise<void> {
    this.file.checkpoint = emptyCheckpoint(this.file.space)
    this.file.confirmed = []
    this.file.open = []
    this.file.cursor = 0
    this.file.voided = []
    this.file.rebuild = false
    this.file.genesis = {state: 'pre', gen: this.file.genesis.gen}
    this.save()
    await this.pullInner(hub, false)
  }

  /** 11 §5: read to the hub head, reconcile, re-erase, fold, save once. */
  private async pullInner(hub: Hub, checkErases = true, until = Infinity): Promise<void> {
    this.complete = false
    const reader = clone(this.reader())
    const mine = new Set(this.file.pending.map(op => op.id))
    const owedNew: Owed[] = []
    let failedErase = false
    let erased = false
    let reachedHead = false
    let installed: Reader | null = null
    try {
      for (;;) {
        const page = await hub.read(reader.cursor, Math.min(this.pageSize, until - reader.cursor))
        if (page === 'cursor_expired') {
          const snap = await this.loadSnapshot(hub)
          if (snap === null) return
          // cursor_expired means the floor, and so the snapshot, is past the cursor: an older one rolls back.
          if (snap.cursor <= reader.cursor) {
            this.breakFor('hub_reset')
            return
          }
          Object.assign(reader, snap)
          installed = clone(snap)
          // A newer snapshot already passed the bound: the caller sees the cursor moved past it.
          if (reader.cursor >= until) break
          continue
        }
        if (page.lastSeq < reader.cursor) {
          this.breakFor('hub_reset')
          return
        }
        for (const {seq, entry} of page.entries) {
          const before = reader.confirmed.length
          const result = feed(reader, this.identity, seq, entry)
          // 11 §7: an own part that will never be read may carry erased text: compact it away.
          if (result.kind === 'none' && result.stray === true && entry.from === this.identity.device) owedNew.push({seq})
          if (result.kind !== 'ops') continue
          // 11 §7: a duplicate of an own op may carry text erased since: compact it away.
          if (entry.from === this.identity.device && result.dupes > 0) owedNew.push({seq})
          if (result.ops.some(op => ERASES.has(op.type) || op.type === 'diary.drop')) erased = true
          for (const [index, op] of result.ops.entries()) {
            if (op.device !== this.identity.device || !mine.has(op.id) || !OWED.has(op.type)) continue
            if (checkErases && isErase(op) && !this.effective(reader, before + index)) failedErase = true
            owedNew.push({seq, id: op.id})
          }
        }
        if (reader.cursor >= until) break
        if (!page.hasMore) {
          reachedHead = true
          break
        }
      }
    } catch (error) {
      if (error instanceof Stop && error.why === 'reset') {
        this.breakFor('hub_reset')
        return
      }
      if (error instanceof MissingKey || error instanceof Stop) {
        // Keep what was read before the record that cannot be opened yet.
      } else {
        throw error
      }
    }
    if (failedErase) {
      // 11 §9: the local checkpoint no longer matches the formal log; start over from the hub.
      await this.resync(hub)
      return
    }
    this.file.checkpoint = reader.checkpoint
    this.file.confirmed = reader.confirmed
    this.file.open = reader.open
    this.file.cursor = reader.cursor
    if (reader.started && this.file.genesis.state === 'pre') this.file.genesis = {state: 'done', gen: this.file.genesis.gen}
    if (installed !== null) this.reconcileSeen(installed.checkpoint)
    // Reconcile own ops that came back (11 §5 step 3).
    const confirmedIds = new Set(validIds(this.file.confirmed))
    const gone = (id: string): boolean => confirmedIds.has(id) || inSeen(this.file.checkpoint, ...splitId(id))
    this.dropPending(gone)
    this.file.owed.push(...owedNew)
    this.complete = reachedHead
    if (reachedHead) {
      this.file.uncertain = []
      // Every accepted own record has been read now: an op still unread was in a group that was cut.
      this.file.inflight = []
      this.file.parted = []
      this.dropCutParts()
    }
    // Own n may lag the formal log after a resync (11 §2, §8).
    let ownMax = opMaxN(this.file.checkpoint.seen, this.file.device)
    for (const raw of this.file.confirmed) {
      const op = opEnvelope(raw)
      if (op !== null && op.device === this.file.device) ownMax = Math.max(ownMax, op.n)
    }
    if (this.reserved === null) {
      // 11 §8: both maxima are known only once the log has been read to the head.
      if (reachedHead && this.recoverT !== null) {
        this.raiseCounters(ownMax, this.recoverT)
        this.recoverT = null
      }
    } else if (ownMax > this.file.n) {
      this.raiseCounters(ownMax, 0)
    }
    // 09 §7.1 / 11 §9: an erase that arrived must not leave its text inside a non-empty checkpoint.
    if (this.file.confirmed.length >= this.foldAt || (erased && this.hasCheckpointContent())) this.fold()
    else this.reErase()
    this.pruneOwnOpen()
    // At the head every discarded part that reached the hub has been read and its group pruned.
    if (reachedHead) this.file.voided = []
    this.save()
  }

  /**
   * 11 §7: at the head every own record sent so far has been read. If the next queued record continues a
   * group that is no longer open, the group was cut: discard the rest and reseal the whole op later.
   */
  private dropCutParts(): void {
    const index = this.file.outbox.findIndex(record => record.kind === 'part')
    if (index < 0) return
    const record = this.file.outbox[index]!
    let k = 1
    try {
      const text = decrypt(this.identity, record.entry)
      const plain = text === null ? null : parsePlain(text)
      if (plain !== null && plain !== 'newer' && plain.kind === 'part') k = plain.k
    } catch {
      return
    }
    if (k === 1) return
    const open = this.file.open.some(group => group.from === this.identity.device && group.t + group.records.length === record.t)
    if (!open) this.markUncertain(index)
  }

  private reconcileSeen(checkpoint: Checkpoint): void {
    // 11 §6 step 2: pending ops the snapshot already contains are confirmed.
    this.dropPending(id => inSeen(checkpoint, ...splitId(id)))
  }

  private dropPending(gone: (id: string) => boolean): void {
    const removed = new Set(this.file.pending.filter(op => gone(op.id)).map(op => op.id))
    if (removed.size === 0) return
    this.file.pending = this.file.pending.filter(op => !removed.has(op.id))
    this.file.inflight = this.file.inflight.filter(id => !removed.has(id))
    this.file.parted = this.file.parted.filter(id => !removed.has(id))
    this.file.uncertain = this.file.uncertain.filter(id => !removed.has(id))
    // A sealed record holding a confirmed op was delivered: drop it; its other ops may be on the hub too.
    const hit = this.file.outbox.findIndex(record => record.ops.some(id => removed.has(id)))
    if (hit >= 0) {
      for (const record of this.file.outbox.slice(hit)) {
        for (const id of record.ops) if (!removed.has(id) && !this.file.uncertain.includes(id)) this.file.uncertain.push(id)
        if (record.kind === 'part' && !this.file.voided.includes(record.t)) this.file.voided.push(record.t)
      }
      this.file.outbox = this.file.outbox.slice(0, hit)
    }
  }

  /** Did the op at `index` of reader.confirmed take effect (first occurrence, not refused)? */
  private effective(reader: Reader, index: number): boolean {
    const head = replayFrom(reader.checkpoint, reader.confirmed.slice(0, index))
    const op = reader.confirmed[index]!
    if (inSeen(head, op.device, op.n)) return false
    const next = replayFrom(head, [op])
    return next.state.dropped === head.state.dropped
  }

  private async loadSnapshot(hub: Hub): Promise<Reader | null> {
    const snapshot = await hub.getSnapshot()
    if (snapshot === null || snapshot.space !== this.file.space || !this.identity.verifySnapshot(snapshot)) return null
    let text = ''
    for (const [k, part] of snapshot.parts.entries()) {
      const plain = this.identity.open(snapshot.epoch, snapshotAd(snapshot, k + 1), part)
      if (plain === null) return null
      text += plain
    }
    let value: unknown
    try {
      value = JSON.parse(text)
    } catch {
      return null
    }
    if (!isObject(value) || value.v !== 1 || !Number.isSafeInteger(value.ledger)) return null
    if ((value.ledger as number) > LEDGER_VERSION) throw new Stop('newer')
    if (value.seq !== snapshot.snapshotSeq || !isCheckpoint(this.file.space, value.checkpoint) || !Array.isArray(value.open) ||
      !value.open.every(group => isOpenGroup(this.file.space, group))) return null
    return {
      space: this.file.space,
      checkpoint: withoutErased(value.checkpoint),
      confirmed: [],
      open: value.open as OpenGroup[],
      cursor: snapshot.snapshotSeq,
      started: true,
      creator: this.identity.creator(),
    }
  }

  // ---- sending (11 §4) ----

  private async send(hub: Hub): Promise<void> {
    if (this.file.genesis.state !== 'done') return
    for (;;) {
      if (this.file.outbox.length === 0) {
        if (this.file.uncertain.length > 0 || !this.sealNext()) return
        this.save()
      }
      const record = this.file.outbox[0]!
      if (record.entry.epoch !== this.identity.epoch()) {
        // 11 §4: reseal under the new key once possibly delivered ops are reconciled.
        this.markUncertain(0)
        this.save()
        return
      }
      const result = await hub.append(record.entry)
      if (result.status === 'ok' || result.status === 'duplicate' || result.status === 'compacted') {
        this.file.quota = (result.status === 'ok' || result.status === 'duplicate') && result.overQuota === true
        // A write during the wait may have dropped this record; its ops are then uncertain already.
        if (this.file.outbox[0] === record) {
          this.file.outbox.shift()
          // A multipart op is in flight only once its last part is accepted.
          for (const id of record.ops) {
            if (this.file.inflight.includes(id) || this.file.outbox.some(other => other.ops.includes(id))) continue
            this.file.inflight.push(id)
            if (record.kind === 'part') this.file.parted.push(id)
          }
        }
        this.save()
        continue
      }
      if (result.status === 'conflict') {
        this.breakFor('t_conflict')
        return
      }
      if (result.status === 'capacity') {
        this.file.quota = true
        this.save()
        if (this.pendingErases().length > 0) await this.emergencyCompact(hub)
        return
      }
      return // rate limited: try again later
    }
  }

  // ---- snapshots (11 §7) ----

  private async snapshotDuty(hub: Hub): Promise<void> {
    if (this.file.genesis.state !== 'done' || this.pendingErases().length > 0 || this.file.rebuild === true) return
    const status = await hub.status()
    this.settleOwed(status)
    const due = this.file.owed.length > 0 ||
      ((this.ownerNow?.() ?? this.owner) && (status.lastSeq - status.snapshotSeq > this.snapshotEvery || status.tailBytes > this.snapshotBytes))
    if (!due) return
    await this.pullInner(hub)
    if (this.file.broken !== null || this.pendingErases().length > 0) return
    if (this.file.open.length > 0) {
      // 11 §7: a snapshot never carries an unfinished group; cut them all, read up to the cut, snapshot there.
      const cut = await this.sendCut(hub)
      if (cut === null) return
      await this.pullInner(hub, true, cut)
      if (this.file.broken !== null || this.pendingErases().length > 0 || this.file.cursor !== cut || this.file.open.length > 0) return
    }
    this.fold()
    this.save()
    await this.putSnapshot(hub, {checkpoint: this.file.checkpoint, open: [], cursor: this.file.cursor})
    this.settleOwed(await hub.status())
    this.save()
  }

  /** Append a cut record (11 §1); returns its hub sequence, or null when it cannot go out now. */
  private async sendCut(hub: Hub): Promise<number | null> {
    // Own records keep their order: only cut behind an empty outbox.
    if (this.file.outbox.length > 0) return null
    const t = this.allocate('t')
    const record: OutboxRecord = {t, entry: this.entry(t, {v: 1, ledger: LEDGER_VERSION, kind: 'cut'}), ops: [], kind: 'cut'}
    this.file.outbox.push(record)
    this.save()
    const result = await hub.append(record.entry)
    if (result.status === 'conflict') {
      this.breakFor('t_conflict')
      return null
    }
    if (result.status === 'capacity') {
      // No room even for a cut: take it back (it never landed) and compact what can be compacted (11 §7).
      if (this.file.outbox[0] === record) this.file.outbox.shift()
      this.file.quota = true
      this.save()
      await this.emergencyCompact(hub)
      return null
    }
    if (result.status !== 'ok' && result.status !== 'duplicate') return null
    if (this.file.outbox[0] === record) this.file.outbox.shift()
    this.save()
    return result.seq
  }

  private settleOwed(status: HubStatus): void {
    this.file.owed = this.file.owed.filter(item => !(status.snapshotSeq >= item.seq && status.floorSeq >= item.seq))
  }

  private async putSnapshot(hub: Hub, at: {checkpoint: Checkpoint, open: OpenGroup[], cursor: number}): Promise<'ok' | 'stale'> {
    const text = JSON.stringify({v: 1, ledger: LEDGER_VERSION, seq: at.cursor, checkpoint: withoutErased(at.checkpoint), open: at.open})
    const epoch = this.identity.epoch()
    const head = {v: 1 as const, space: this.file.space, snapshotSeq: at.cursor, from: this.identity.device, epoch}
    // Cut the UTF-8 bytes on code point boundaries; every sealed part must fit the hub's record limit.
    const raw = Buffer.from(text, 'utf8')
    let size = Math.max(1024, Math.floor(this.maxEntryBytes / 2))
    const parts: string[] = []
    let start = 0
    do {
      for (;;) {
        let end = Math.min(start + size, raw.length)
        while (end < raw.length && end > start + 1 && (raw[end]! & 0xc0) === 0x80) end -= 1
        const sealed = this.identity.seal(epoch, snapshotAd(head, parts.length + 1), raw.subarray(start, end).toString('utf8'))
        if (sealed.length <= this.maxEntryBytes) {
          parts.push(sealed)
          start = end
          break
        }
        size = Math.floor(size * 0.8)
        if (size < 64) throw new Error('entry_limit_too_small')
      }
    } while (start < raw.length)
    const unsigned = {...head, parts}
    return hub.putSnapshot({...unsigned, sig: this.identity.signSnapshot(unsigned)}, at.cursor)
  }

  /** 11 §7: over quota with an erase stuck behind: rebuild the formal checkpoint in memory, snapshot it, compact. */
  private async emergencyCompact(hub: Hub): Promise<void> {
    // No record can be appended now, so no cut: snapshot at the last point where no group was unfinished.
    const rebuild = async (until: number): Promise<{reader: Reader, clean: number} | null> => {
      let reader: Reader = {space: this.file.space, checkpoint: emptyCheckpoint(this.file.space), confirmed: [], open: [], cursor: 0, started: false, creator: this.identity.creator()}
      let clean = 0
      while (reader.cursor < until) {
        const page = await hub.read(reader.cursor, Math.min(this.pageSize, until - reader.cursor))
        if (page === 'cursor_expired') {
          const snap = await this.loadSnapshot(hub)
          if (snap === null || snap.open.length > 0 || snap.cursor <= reader.cursor) return null
          reader = snap
          clean = snap.cursor
          continue
        }
        for (const {seq, entry} of page.entries) {
          if (seq > until) break
          if (seq <= reader.cursor) return null
          feed(reader, this.identity, seq, entry)
          if (reader.open.length === 0) clean = seq
        }
        if (!page.hasMore) break
      }
      return {reader, clean}
    }
    const scan = await rebuild(Infinity)
    if (scan === null || scan.clean === 0) return
    const at = scan.clean === scan.reader.cursor ? scan : await rebuild(scan.clean)
    if (at === null || at.reader.cursor !== scan.clean || at.reader.open.length > 0) return
    const checkpoint = replayFrom(at.reader.checkpoint, at.reader.confirmed)
    await this.putSnapshot(hub, {checkpoint, open: [], cursor: at.reader.cursor})
    // Nothing of the rebuilt plaintext is kept.
  }

  // ---- disabling sync (11 §2) ----

  disable(): void {
    if (this.file.genesis.state !== 'done') throw new Error('not_connected')
    this.file.genesis = {state: 'disabling', gen: this.file.genesis.gen}
    this.save()
  }

  private async finishDisable(hub: Hub): Promise<void> {
    // The delete is conditional on the cursor and idempotent, so it is tried first: a lost answer
    // must not leave the device reading an emptied hub. The file stays 'disabling' throughout.
    let result = await hub.deleteSpace(this.file.cursor)
    if (result === 'changed') {
      // Newer records (own echoes or another device's writes): read them so none is lost, then retry once.
      await this.pullInner(hub)
      if (this.file.broken !== null) return
      result = await hub.deleteSpace(this.file.cursor)
      if (result === 'changed') return
    }
    if (result === 'not_sole') {
      this.file.genesis = {state: 'done', gen: this.file.genesis.gen}
      this.save()
      return
    }
    this.file.confirmed.push(...this.file.pending)
    this.file.pending = []
    this.file.outbox = []
    this.file.inflight = []
    this.file.parted = []
    this.file.uncertain = []
    this.file.voided = []
    this.file.owed = []
    this.file.open = []
    this.file.cursor = 0
    this.file.acked = 0
    this.file.quota = false
    this.file.genesis = {state: 'none', gen: this.file.genesis.gen}
    this.save()
  }
}

const isInt = (value: unknown): value is number => typeof value === 'number' && Number.isSafeInteger(value)

/** A snapshot's unfinished group: well-formed records of one sender, fewer than its total (11 §1). */
function isOpenGroup(space: string, value: unknown): value is OpenGroup {
  if (!isObject(value) || typeof value.from !== 'string' || !isInt(value.t) || value.t < 1 ||
    (value.of !== 'op' && value.of !== 'genesis') || !isInt(value.total) || !isInt(value.gen) ||
    !Array.isArray(value.records) || value.records.length < 1 || value.records.length >= value.total) return false
  return value.records.every((record: unknown, index: number) => isObject(record) && record.v === 1 &&
    record.space === space && record.id === `r-${(value.t as number) + index}` && record.from === value.from &&
    isInt(record.epoch) && typeof record.body === 'string' && typeof record.sig === 'string')
}

function splitId(id: string): [string, number] {
  const at = id.lastIndexOf(':')
  return [id.slice(0, at), Number(id.slice(at + 1))]
}
