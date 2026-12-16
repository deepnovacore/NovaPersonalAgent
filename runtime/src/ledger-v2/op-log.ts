import {asPromise} from '../core/guards.js'
import type {Hub, HubEntry, HubSnapshot, SyncIdentity} from './sync.js'
import {MissingKey} from './sync.js'

// 14-conversation-sync-spec.md: one engine for the `conversations` and `settings` hub logs.
// Devices turn local changes into ops, seal them into records like the ledger's (11 §1), and
// apply every op in hub order. What the ops mean is the LogModel's. Mirrors
// clients/flutter/lib/sync/op_log.dart.

// eslint-disable-next-line @typescript-eslint/no-explicit-any
export type Obj = Record<string, any>

/** One confirmed op in hub order; `own` when this device wrote it. */
export interface LoggedOp {op: Obj, from: string, own: boolean}

export interface LogModel {
  /** The model part of the engine file. */
  readonly state: Obj
  /** Ops for local changes since the last call, without `n` and `at`; the model records them as sent. */
  changes(): Promise<Obj[]>
  /**
   * Confirmed ops in hub order. Unknown or stale ops are ignored. `checkpoint` saves the engine file (cursor unchanged)
   * with the model's state as it is now, for a model whose apply hands content on in several steps.
   */
  apply(ops: LoggedOp[], checkpoint?: () => void): Promise<void>
  /** The formal state at the engine's cursor (14 §6). */
  snapshot(): Obj
  /**
   * Replaces the formal state with a snapshot's; local unconfirmed changes stay. `checkpoint` saves the engine file
   * (cursor unchanged) with the model's state as it is now, for a model whose restore takes several steps.
   */
  restore(snapshot: Obj, checkpoint?: () => void): Promise<void>
  /** Whether a confirmed own op removed content that must leave the hub (14 §6). */
  erases(op: Obj): boolean
  /**
   * Whether another member's confirmed op removed content that must leave the hub. Only a model that holds the log's
   * whole state may say so: its snapshot replaces the history it compacts.
   */
  erasesForeign?(op: Obj): boolean
  valid(op: Obj): boolean
  /** Own ops a restored snapshot already holds: confirmed, but never read back one by one. */
  settled?(ops: Obj[]): void
  /** Own ops written and not read back yet (pending and outbox), told once when the engine opens. */
  inFlight?(ops: Obj[]): void
  /** True once after `changes()` changed the model's own state without any op (a one-time migration): the engine saves it anyway. */
  unsaved?(): boolean
  /** The engine file was written with the model's state as it is now. */
  saved?(): void
}

export interface OpLogOptions {
  identity: SyncIdentity
  save: (file: OpLogFile) => void
  maxEntryBytes?: number
  /** Background-work owner: writes the periodic snapshot. */
  owner?: boolean
  /** The owner as of now (S7), read each round; wins over `owner`. */
  ownerNow?: (() => boolean) | undefined
  snapshotEvery?: number
  snapshotBytes?: number
  pageSize?: number
  /** Highest plaintext `v` understood. */
  version?: number
  /** Where one-line diagnostics go; console.error by default. */
  diagnostic?: ((line: string) => void) | undefined
}

export interface OutboxRecord {t: number, entry: HubEntry, ops: Obj[], sent: boolean}
export interface OpLogFile {
  v: 1, log: string, space: string, cursor: number, t: number, n: number,
  applied: Record<string, number>, outbox: OutboxRecord[], pending: Obj[], compact: boolean, model?: Obj
}

/** The largest op, as UTF-8 JSON, that always fits one record: models split longer content (14 §2.2). */
export const opBudget = (maxEntryBytes = 64 * 1024): number => Math.floor((maxEntryBytes - 2048) * 3 / 4)

/** Why a round stopped short: `newer`, `missing_key`, `unverified`, `hub_reset`, `capacity`, `bad_snapshot`. */
export class OpLogStop extends Error {
  constructor(readonly reason: string) { super(`op_log_stop:${reason}`) }
}

const entryAd = (e: {space: string, from: string, epoch: number, id: string}): string => `${e.space}|${e.from}|${e.epoch}|${e.id}`
const snapshotAd = (s: {space: string, from: string, epoch: number, snapshotSeq: number}, k: number): string =>
  `${s.space}|${s.from}|${s.epoch}|snapshot-${s.snapshotSeq}|${k}`
const recordId = /^r-([1-9][0-9]*)$/u
const utf8Length = (text: string): number => Buffer.byteLength(text, 'utf8')
const isObject = (value: unknown): value is Obj => typeof value === 'object' && value !== null && !Array.isArray(value)

/** Cuts `text` on code point boundaries into pieces each accepted by `fits`. */
export function cutText(text: string, fits: (piece: string) => boolean): string[] {
  const points = [...text], out: string[] = []
  let start = 0, size = points.length
  while (start < points.length) {
    let end = Math.min(points.length, start + size)
    while (end > start + 1 && !fits(points.slice(start, end).join(''))) {
      end = start + Math.min(Math.max(1, Math.floor((end - start) * 0.8)), end - start - 1)
    }
    out.push(points.slice(start, end).join(''))
    size = end - start
    start = end
  }
  return out
}

export class OpLog {
  #tail: Promise<unknown> = Promise.resolve()
  private constructor(readonly name: string, readonly space: string, readonly model: LogModel, readonly options: OpLogOptions, private readonly f: OpLogFile) {}

  static open(args: {name: string, space: string, model: LogModel, options: OpLogOptions, file?: OpLogFile | null}): OpLog {
    const f: OpLogFile = args.file ?? {v: 1, log: args.name, space: args.space, cursor: 0, t: 0, n: 0, applied: {}, outbox: [], pending: [], compact: false}
    if (f.log !== args.name || f.space !== args.space) throw Error('foreign_log_file')
    args.model.inFlight?.([...f.pending, ...f.outbox.flatMap(r => r.ops)])
    return new OpLog(args.name, args.space, args.model, args.options, f)
  }

  get cursor(): number { return this.f.cursor }
  get hasUnsent(): boolean { return this.f.outbox.length > 0 || this.f.pending.length > 0 }
  get file(): OpLogFile { return {...this.f, model: this.model.state} }
  get #identity(): SyncIdentity { return this.options.identity }
  get #max(): number { return this.options.maxEntryBytes ?? 64 * 1024 }
  #save(): void {
    this.options.save(structuredClone(this.file))
    this.model.saved?.()
  }
  /**
   * Saves the file with the model's state, for a model that queues ops of its own between rounds. It waits for a
   * running round: mid-round the model may hold ops already handed over but not yet in the file, or applied ops
   * whose cursor is not yet committed.
   */
  persist(): Promise<void> { return this.#exclusive(() => asPromise(() => { if (!this.closed) this.#save() })) }
  /** Set when another log took over this file: saves already queued by persist() are dropped. */
  closed = false
  /** The hub refused this device's snapshots of this log (snapshot_not_allowed): no more tries in this process. */
  #snapshotRefused = false

  #exclusive<T>(run: () => Promise<T>): Promise<T> {
    const result = this.#tail.then(run)
    this.#tail = result.catch(() => { /* the next round starts clean */ })
    return result
  }

  /** One round (14 §5). */
  /** A round of this log completed in this process: the model holds what the hub had then, not just the engine file. */
  caughtUp = false

  sync(hub: Hub): Promise<void> {
    return this.#exclusive(async () => {
      const status = await hub.status()
      if (status.lastSeq < this.f.cursor) throw new OpLogStop('hub_reset')
      const hubT = status.maxT[this.#identity.device] ?? 0
      if (hubT > this.f.t) this.f.t = hubT
      await this.#pull(hub)
      await this.#collect()
      await this.#send(hub)
      await this.#pull(hub)
      this.caughtUp = true
      await this.#maybeSnapshot(hub)
    })
  }

  pull(hub: Hub): Promise<void> { return this.#exclusive(() => this.#pull(hub)) }

  // ---- receive ----

  async #pull(hub: Hub): Promise<void> {
    let after = this.f.cursor
    if (after === 0 && await hub.getSnapshot() !== null) {
      await this.#restore(hub)
      after = this.f.cursor
    }
    for (;;) {
      const page = await hub.read(after, this.options.pageSize ?? 100)
      if (page === 'cursor_expired') {
        // The hub compacted past the cursor, so its snapshot must be newer than it (as in SyncLedger).
        await this.#restore(hub, after)
        after = this.f.cursor
        continue
      }
      if (page.lastSeq < after) throw new OpLogStop('hub_reset')
      const batch: LoggedOp[] = []
      // Counters and read-back records change only once the model took the ops; a failed apply
      // reads them again next round.
      const applied = {...this.f.applied}, readBack = new Set<number>()
      let reached = after
      try {
        for (const item of page.entries) {
          if (item.seq <= reached) throw new OpLogStop('hub_reset')
          batch.push(...this.#expand(item.entry, applied, readBack))
          reached = item.seq
        }
      } catch (error) {
        if (error instanceof OpLogStop) await this.#commit(batch, reached, applied, readBack)
        throw error
      }
      await this.#commit(batch, reached, applied, readBack)
      after = reached
      if (!page.hasMore || page.entries.length === 0) return
    }
  }

  async #commit(ops: LoggedOp[], reached: number, applied: Record<string, number>, readBack: Set<number>): Promise<void> {
    if (ops.length > 0) await this.model.apply(ops, () => { this.#save() })
    this.f.applied = applied
    this.f.outbox = this.f.outbox.filter(r => !readBack.has(r.t))
    for (const o of ops) if (o.own ? this.model.erases(o.op) : this.model.erasesForeign?.(o.op) === true) this.f.compact = true
    if (reached !== this.f.cursor || ops.length > 0) {
      this.f.cursor = reached
      this.#save()
    }
  }

  #expand(entry: HubEntry, applied: Record<string, number>, readBack: Set<number>): LoggedOp[] {
    if (entry.space !== this.space || typeof entry.from !== 'string' || typeof entry.id !== 'string' ||
      !Number.isInteger(entry.epoch) || typeof entry.body !== 'string' || typeof entry.sig !== 'string') return []
    // A sender this device's chain does not know yet (it just joined): stop here and read it again once the chain is
    // refreshed. A known sender's bad signature never gets better, so it is passed over.
    if (!this.#identity.knows(entry.from)) throw new OpLogStop('unverified')
    if (!this.#identity.verify(entry)) return []
    const own = entry.from === this.#identity.device
    if (own) {
      const t = Number(recordId.exec(entry.id)?.[1] ?? NaN)
      if (Number.isInteger(t)) readBack.add(t)
    }
    let plain: string | null
    try {
      plain = this.#identity.open(entry.epoch, entryAd(entry), entry.body)
    } catch (error) {
      if (error instanceof MissingKey) throw new OpLogStop('missing_key')
      throw error
    }
    if (plain === null) return []
    let value: unknown
    try { value = JSON.parse(plain) } catch { return [] }
    if (typeof value !== 'object' || value === null || !Number.isInteger((value as Obj).v)) return []
    const v = value as Obj
    if (v.v > (this.options.version ?? 1)) throw new OpLogStop('newer')
    if (v.v !== 1 || v.log !== this.name || !Array.isArray(v.ops)) return []
    const out: LoggedOp[] = []
    let last = applied[entry.from] ?? 0
    for (const raw of v.ops as unknown[]) {
      if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) continue
      const op = raw as Obj
      if (!Number.isInteger(op.n) || op.n <= last || typeof op.at !== 'string' || !this.model.valid(op)) continue
      last = op.n as number
      out.push({op, from: entry.from, own})
    }
    applied[entry.from] = last
    return out
  }

  // ---- send ----

  async #collect(): Promise<void> {
    const ops = await this.model.changes()
    if (ops.length === 0) {
      if (this.model.unsaved?.() === true) this.#save()
      return
    }
    const at = new Date().toISOString()
    let n = Math.max(this.f.n, this.f.applied[this.#identity.device] ?? 0)
    for (const op of ops) this.f.pending.push({...op, n: ++n, at})
    this.f.n = n
    this.#save()
  }

  #entry(t: number, ops: Obj[]): HubEntry {
    const epoch = this.#identity.epoch()
    const base = {v: 1 as const, space: this.space, id: `r-${t}`, from: this.#identity.device, epoch, body: ''}
    base.body = this.#identity.seal(epoch, entryAd(base), JSON.stringify({v: 1, log: this.name, ops}))
    return {...base, sig: this.#identity.sign(base)}
  }

  #fits(entry: HubEntry): boolean { return utf8Length(JSON.stringify(entry)) <= this.#max }

  #seal(): void {
    const t = this.f.t + 1
    const empty = utf8Length(JSON.stringify(this.#entry(t, [])))
    let plain = 0, take = 0
    while (take < this.f.pending.length) {
      const size = utf8Length(JSON.stringify(this.f.pending[take])) + 1
      if (take > 0 && empty + Math.floor(((plain + size) * 4 + 2) / 3) + 64 > this.#max) break
      plain += size
      take += 1
    }
    let entry = this.#entry(t, this.f.pending.slice(0, take))
    while (!this.#fits(entry) && take > 1) entry = this.#entry(t, this.f.pending.slice(0, --take))
    if (!this.#fits(entry)) throw Error('op_too_large')
    this.f.outbox.push({t, entry, ops: this.f.pending.slice(0, take), sent: false})
    this.f.pending.splice(0, take)
    this.f.t = t
    this.#save()
  }

  #reseal(): void {
    const unsent = this.f.outbox.filter(r => !r.sent)
    this.f.outbox = this.f.outbox.filter(r => r.sent)
    this.f.pending.unshift(...unsent.flatMap(r => r.ops))
  }

  async #send(hub: Hub): Promise<void> {
    for (;;) {
      const record = this.f.outbox.find(r => !r.sent)
      if (!record) {
        if (this.f.pending.length === 0) return
        this.#seal()
        continue
      }
      if (record.entry.epoch !== this.#identity.epoch()) {
        this.#reseal()
        continue
      }
      const result = await hub.append(record.entry)
      if (result.status === 'ok' || result.status === 'duplicate' || result.status === 'compacted') {
        record.sent = true
        this.#save()
      } else if (result.status === 'conflict') {
        const hubT = (await hub.status()).maxT[this.#identity.device] ?? 0
        if (hubT > this.f.t) this.f.t = hubT
        this.#reseal()
      } else if (result.status === 'capacity') {
        throw new OpLogStop('capacity')
      } else {
        return // rate: the next round sends the same bytes
      }
    }
  }

  // ---- snapshots (14 §6) ----

  async #maybeSnapshot(hub: Hub): Promise<void> {
    if (this.hasUnsent || this.#snapshotRefused) return
    const compact = this.f.compact, owner = this.options.ownerNow?.() ?? this.options.owner === true
    if (!compact && !owner) return
    const status = await hub.status()
    const periodic = owner &&
      (status.lastSeq - status.snapshotSeq > (this.options.snapshotEvery ?? 512) || status.tailBytes > (this.options.snapshotBytes ?? 1024 * 1024))
    if (!compact && !periodic) return
    if (status.lastSeq !== this.f.cursor) return
    if (this.f.cursor === 0 || status.snapshotSeq >= this.f.cursor) {
      this.f.compact = false
      this.#save()
      return
    }
    const epoch = this.#identity.epoch()
    const head = {v: 1 as const, space: this.space, snapshotSeq: this.f.cursor, from: this.#identity.device, epoch}
    const text = JSON.stringify({v: 1, log: this.name, seq: this.f.cursor, applied: this.f.applied, state: this.model.snapshot()})
    const parts: string[] = []
    for (const piece of cutText(text, p => this.#identity.seal(epoch, snapshotAd(head, 1), p).length <= this.#max)) {
      parts.push(this.#identity.seal(epoch, snapshotAd(head, parts.length + 1), piece))
    }
    const unsigned = {...head, parts}
    try {
      await hub.putSnapshot({...unsigned, sig: this.#identity.signSnapshot(unsigned)}, this.f.cursor)
    } catch (error) {
      if ((error as {code?: unknown} | null)?.code !== 'snapshot_not_allowed') throw error
      // Not this device's to compact (the hub takes a `sources` snapshot from a desktop only): the round goes on, and
      // the device that may compacts.
      this.#snapshotRefused = true
      ;(this.options.diagnostic ?? (line => { console.error(line) }))(`[op-log] snapshot_not_allowed log=${this.name}`)
    }
    this.f.compact = false
    this.#save()
  }

  /** With `past`, the cursor the hub said had expired: a snapshot not past it would roll this device back. */
  async #restore(hub: Hub, past?: number): Promise<void> {
    const snapshot: HubSnapshot | null = await hub.getSnapshot()
    if (snapshot?.space !== this.space || !this.#identity.verifySnapshot(snapshot)) throw new OpLogStop('bad_snapshot')
    if (past !== undefined && snapshot.snapshotSeq <= past) throw new OpLogStop('hub_reset')
    if (!Array.isArray(snapshot.parts) || !snapshot.parts.every(p => typeof p === 'string') || !Number.isInteger(snapshot.epoch)) {
      throw new OpLogStop('bad_snapshot')
    }
    let text = ''
    for (let k = 0; k < snapshot.parts.length; k++) {
      let plain: string | null
      try {
        plain = this.#identity.open(snapshot.epoch, snapshotAd(snapshot, k + 1), snapshot.parts[k]!)
      } catch (error) {
        if (error instanceof MissingKey) throw new OpLogStop('missing_key')
        throw error
      }
      if (plain === null) throw new OpLogStop('bad_snapshot')
      text += plain
    }
    let value: Obj
    try { value = JSON.parse(text) as Obj } catch { throw new OpLogStop('bad_snapshot') }
    if (!isObject(value) || !Number.isInteger(value.v) || !Number.isInteger(value.seq) || value.seq !== snapshot.snapshotSeq ||
      !isObject(value.state)) throw new OpLogStop('bad_snapshot')
    if (value.v > (this.options.version ?? 1)) throw new OpLogStop('newer')
    if (value.log !== this.name || !isObject(value.applied) || !Object.values(value.applied).every(n => Number.isInteger(n))) {
      throw new OpLogStop('bad_snapshot')
    }
    const applied = {...(value.applied as Record<string, number>)}
    await this.model.restore(value.state, () => { this.#save() })
    const mine = applied[this.#identity.device] ?? 0
    this.model.settled?.([...this.f.pending, ...this.f.outbox.flatMap(r => r.ops)].filter(op => (op.n as number) <= mine))
    this.f.pending = this.f.pending.filter(op => op.n > mine)
    this.f.outbox = this.f.outbox.filter(r => !r.ops.every(op => op.n <= mine))
    this.f.applied = applied
    this.f.cursor = value.seq as number
    this.#save()
  }
}
