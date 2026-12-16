import {asPromise} from '../core/guards.js'
import {opBudget, type LogModel, type LoggedOp, type Obj} from './op-log.js'

// 16-work-log-spec.md: the `work` log's model on the 14 op-log engine. On every key the first effective claim (or
// answer) in hub order wins; the engine hands ops over in hub order, so every device names the same winner.
// Mirrors clients/flutter/lib/sync/work_log.dart.

const ID = /^[A-Za-z0-9_.:-]{1,128}$/u
const DEVICE = /^[A-Za-z0-9_-]{1,256}$/u
/** Finished items kept (16 §4), counted in log order so every device drops the same ones. */
export const WORK_KEEP_FINISHED = 1000

export type WorkKind = 'task' | 'approval' | 'schedule' | 'credential' | 'definition'
export type TaskState = 'open' | 'cancelled' | 'running' | 'finished'
export interface WorkItem {
  kind: WorkKind
  /** Who created it (task, approval) or claimed it (schedule, credential). */
  by: string
  state: string
  /** Set once the item finished; its place in the finished order (16 §4). */
  done?: number
  executor?: string
  spec?: Obj
  expires?: string
  claimer?: string
  /** When the claim was written (its `at`, verbatim): display only ("3 分钟", board A ①). */
  since?: string
  cancelRequested?: boolean
  /** The executor's latest steps, oldest first (`task.progress`, "查看进展" on board A ①). */
  progress?: {text: string, at?: string}[]
  status?: string
  result?: Obj
  task?: string | null
  critical?: boolean
  ask?: Obj
  decision?: string
  answeredBy?: string
  /** When the request was made: its `asked`, else its `at`, verbatim (display only: the 15-minute hold, 15 §P5). */
  asked?: string
  /** "Allow for the rest of this task" on a non-critical approval (board A ②). */
  forTask?: boolean
  /** A scheduled task's definition (16 §2, 15 §3.6) and the device that wrote the current one. */
  def?: Obj
  editedBy?: string
}
/** An op workKey() accepted: each type carries the fields checked there (16 §2). */
interface WorkOp {type: string, at?: unknown, executor: string, spec: Obj, expires: string, step: string, status: string, result: Obj,
  task: string | null, critical: boolean, ask: Obj, asked?: unknown, decision: string, forTask?: unknown, def: Obj}
/** `claims`: keys this device claimed, and its standing once its own claim was read back. */
/** `edits`: per definition key, this device's define/remove ops written and not read back yet. */
interface WorkState {items: Record<string, WorkItem>, finished: number, unsent: Obj[], claims: Record<string, ClaimStanding>, edits: Record<string, number>}

export const taskKey = (task: string): string => `task:${task}`
export const approvalKey = (approval: string): string => `approval:${approval}`
export const scheduleKey = (schedule: string, slot: string): string => `schedule:${schedule}|${slot}`
export const credentialKey = (credential: string, generation: number): string => `credential:${credential}|${generation}`
export const definitionKey = (schedule: string): string => `def:${schedule}`

const id = (v: unknown): v is string => typeof v === 'string' && ID.test(v)
const device = (v: unknown): v is string => typeof v === 'string' && DEVICE.test(v)
const object = (v: unknown): v is Obj => v !== null && typeof v === 'object' && !Array.isArray(v)
/**
 * The one spelling `toISOString` gives (16 §1): a slot is part of a key, so one instant must have one string, and an
 * out-of-range field (month 13) must not be normalised on one end and refused on the other.
 */
const ISO_UTC = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/u
const time = (v: unknown): v is string => {
  if (typeof v !== 'string' || !ISO_UTC.test(v)) return false
  const ms = Date.parse(v)
  return !Number.isNaN(ms) && new Date(ms).toISOString() === v
}
/** Steps kept per task (16 §2). */
export const TASK_PROGRESS_KEEP = 5
export const TASK_STEP_MAX = 200
const step = (v: unknown): v is string => typeof v === 'string' && v.length > 0 && v.length <= TASK_STEP_MAX
/** Safe integers; JSON `1.0` is the same number on both ends (the phone takes a whole double too). */
const generation = (v: unknown): v is number => Number.isSafeInteger(v) && (v as number) >= 0

/** The key an op is about, or null for one that is malformed. */
export function workKey(op: Obj): string | null {
  switch (op.type) {
    case 'task.create':
      return id(op.task) && device(op.executor) && object(op.spec) && time(op.expires) ? taskKey(op.task) : null
    case 'task.reassign':
      return id(op.task) && device(op.executor) ? taskKey(op.task) : null
    case 'task.cancel': case 'task.claim':
      return id(op.task) ? taskKey(op.task) : null
    case 'task.progress':
      return id(op.task) && step(op.step) ? taskKey(op.task) : null
    case 'task.result':
      return id(op.task) && typeof op.status === 'string' && ['done', 'failed', 'unknown', 'expired'].includes(op.status) && object(op.result) ? taskKey(op.task) : null
    case 'approval.request':
      return id(op.approval) && (op.task === null || id(op.task)) && typeof op.critical === 'boolean' && object(op.ask) ? approvalKey(op.approval) : null
    case 'approval.answer':
      return id(op.approval) && (op.decision === 'approve' || op.decision === 'deny') ? approvalKey(op.approval) : null
    case 'schedule.claim':
      return id(op.schedule) && time(op.slot) ? scheduleKey(op.schedule, op.slot) : null
    case 'schedule.result':
      return id(op.schedule) && time(op.slot) && typeof op.status === 'string' && ['done', 'failed', 'unknown'].includes(op.status) && object(op.result) ? scheduleKey(op.schedule, op.slot) : null
    case 'credential.refresh.claim':
      return id(op.credential) && generation(op.generation) ? credentialKey(op.credential, op.generation) : null
    case 'schedule.define':
      return id(op.schedule) && object(op.def) ? definitionKey(op.schedule) : null
    case 'schedule.remove':
      return id(op.schedule) ? definitionKey(op.schedule) : null
    default:
      return null
  }
}

const CLAIMS = new Set(['task.claim', 'approval.answer', 'schedule.claim', 'credential.refresh.claim'])
const EDITS = new Set(['schedule.define', 'schedule.remove'])

/** This device's standing on a key it claimed (16 §3). */
export type ClaimStanding = 'pending' | 'won' | 'lost'

export class WorkModel implements LogModel {
  readonly #state: WorkState
  readonly #listeners = new Set<() => void>()
  /** Set by the owner of the log: saves the engine file (so a queued op survives a restart) and asks for a round. */
  onWrite: (() => void) | null = null

  /** Saved before `edits` was counted: the count is seeded once from what is still on its way (inFlight). */
  #uncounted: boolean

  constructor(readonly device: string, state?: Obj | null, readonly budget = opBudget()) {
    const saved = state as Partial<WorkState> | null | undefined
    this.#state = {items: saved?.items ?? {}, finished: saved?.finished ?? 0, unsent: saved?.unsent ?? [], claims: saved?.claims ?? {}, edits: saved?.edits ?? {}}
    this.#uncounted = !!saved && saved.edits === undefined
    if (this.#uncounted) this.#count(this.#state.unsent)
  }

  /** An edit queued or sent before the upgrade is still on its way: counted, so the old definition is not adopted meanwhile. */
  inFlight(ops: Obj[]): void {
    if (!this.#uncounted) return
    this.#uncounted = false
    this.#count(ops)
  }

  #count(ops: Obj[]): void {
    for (const op of ops) {
      const key = workKey(op)
      if (key !== null && EDITS.has(op.type as string)) this.#state.edits[key] = (this.#state.edits[key] ?? 0) + 1
    }
  }

  get state(): Obj { return this.#state }
  item(key: string): WorkItem | undefined { return this.#state.items[key] }
  get items(): Readonly<Record<string, WorkItem>> { return this.#state.items }

  /** Called after confirmed ops or a snapshot changed the formal state. */
  subscribe(listener: () => void): () => void {
    this.#listeners.add(listener)
    return () => this.#listeners.delete(listener)
  }

  /** Queues an op for the next round; returns false for one that is malformed or too large for one record. */
  write(op: Obj): boolean {
    const key = workKey(op)
    if (key === null || Buffer.byteLength(JSON.stringify(op)) > this.budget) return false
    this.#state.unsent.push(structuredClone(op))
    // A new attempt on a key nobody holds waits for its own read-back, whatever an earlier one ended as; on a held
    // key it cannot change the holder, so the standing stays.
    const held = this.#state.items[key]?.claimer ?? this.#state.items[key]?.answeredBy
    if (CLAIMS.has(op.type as string) && (held === undefined || !(key in this.#state.claims))) this.#state.claims[key] = 'pending'
    if (EDITS.has(op.type as string)) this.#state.edits[key] = (this.#state.edits[key] ?? 0) + 1
    this.onWrite?.()
    this.#notify()
    return true
  }

  /**
   * Who holds a claimable key: the claimer (task, schedule, credential) or the answering device (approval), or null.
   * `standing` is this device's, when it claimed the key: `pending` until its claim is read back.
   */
  claim(key: string): {winner: string | null, standing: ClaimStanding | null} {
    const item = this.#state.items[key]
    const winner = item?.claimer ?? item?.answeredBy ?? null
    const mine = this.#state.claims[key]
    if (mine === undefined) return {winner, standing: null}
    // Another device's claim is already first: this one, read back later, cannot win.
    if (winner !== null) return {winner, standing: winner === this.device ? 'won' : 'lost'}
    return {winner, standing: mine}
  }

  /** Whether an edit of this definition from this device is still on its way (written, not read back). */
  editPending(key: string): boolean { return (this.#state.edits[key] ?? 0) > 0 }

  #edited(key: string): void {
    const left = (this.#state.edits[key] ?? 0) - 1
    if (left > 0) this.#state.edits[key] = left
    else delete this.#state.edits[key]
  }

  changes(): Promise<Obj[]> {
    return asPromise(() => {
      const out = this.#state.unsent
      this.#state.unsent = []
      return out
    })
  }

  valid(op: Obj): boolean { return workKey(op) !== null }
  erases(): boolean { return false }

  apply(ops: LoggedOp[]): Promise<void> {
    return asPromise(() => {
      let changed = false
      for (const {op, from, own} of ops) {
        changed = this.#apply(op, from) || changed
        // This device's claim read back: it won only if it is now the holder (a claim that took no effect lost).
        const key = workKey(op)
        if (own && key !== null && EDITS.has(op.type as string)) {this.#edited(key);changed = true}
        if (own && key !== null && CLAIMS.has(op.type as string) && key in this.#state.claims) {
          const item = this.#state.items[key]
          this.#state.claims[key] = (item?.claimer ?? item?.answeredBy) === this.device ? 'won' : 'lost'
          changed = true
        }
      }
      // Standings of claims whose item has gone (pruned, or a claim on nothing) are dropped once there are many.
      const claims = Object.keys(this.#state.claims)
      if (claims.length > 2 * WORK_KEEP_FINISHED) {
        for (const key of claims) if (!(key in this.#state.items) && this.#state.claims[key] !== 'pending') delete this.#state.claims[key]
      }
      if (changed) this.#notify()
    })
  }

  /** A claim the snapshot already holds: it won only if this device holds the key there (no read-back will come). */
  settled(ops: Obj[]): void {
    const again = new Set(this.#state.unsent.map(op => workKey(op)))
    let changed = false
    for (const op of ops) {
      const key = workKey(op)
      // An edit the snapshot holds: no read-back will come for it.
      if (key !== null && EDITS.has(op.type as string)) {this.#edited(key);changed = true}
      if (key === null || !CLAIMS.has(op.type as string) || this.#state.claims[key] !== 'pending' || again.has(key)) continue
      const item = this.#state.items[key]
      this.#state.claims[key] = (item?.claimer ?? item?.answeredBy) === this.device ? 'won' : 'lost'
      changed = true
    }
    if (changed) this.#notify()
  }

  snapshot(): Obj { return {items: structuredClone(this.#state.items), finished: this.#state.finished} }

  restore(snapshot: Obj): Promise<void> {
    return asPromise(() => {
      this.#state.items = structuredClone((snapshot.items as Record<string, WorkItem> | undefined) ?? {})
      this.#state.finished = typeof snapshot.finished === 'number' ? snapshot.finished : 0
      // A settled standing on a key the snapshot no longer holds says nothing any more; a pending one still waits.
      for (const [key, standing] of Object.entries(this.#state.claims)) if (standing !== 'pending' && !(key in this.#state.items)) delete this.#state.claims[key]
      this.#notify()
    })
  }

  #notify(): void {
    for (const listener of this.#listeners) listener()
  }

  #finish(key: string, item: WorkItem): void {
    item.done = ++this.#state.finished
    const finished = Object.entries(this.#state.items).filter(([, i]) => i.done !== undefined)
    if (finished.length <= WORK_KEEP_FINISHED) return
    finished.sort(([, a], [, b]) => a.done! - b.done!)
    for (const [old] of finished.slice(0, finished.length - WORK_KEEP_FINISHED)) {
      if (old === key) continue
      delete this.#state.items[old]
      // A pending claim of this device may still win the key anew (16 §4): keep it.
      if (this.#state.claims[old] !== 'pending') delete this.#state.claims[old]
    }
  }

  /** One confirmed op; true when it changed the state (16 §2). */
  #apply(raw: Obj, from: string): boolean {
    const key = workKey(raw)
    if (key === null) return false
    const op = raw as WorkOp
    const items = this.#state.items, item = items[key]
    switch (op.type) {
      case 'task.create':
        if (item) return false
        items[key] = {kind: 'task', by: from, state: 'open', executor: op.executor, spec: op.spec, expires: op.expires}
        return true
      case 'task.reassign':
        if (item?.by !== from || item.state !== 'open') return false
        item.executor = op.executor
        return true
      case 'task.cancel':
        if (item?.by !== from) return false
        if (item.state === 'open') {
          item.state = 'cancelled'
          this.#finish(key, item)
          return true
        }
        if (item.state !== 'running' || item.cancelRequested) return false
        item.cancelRequested = true
        return true
      case 'task.claim':
        if (item?.state !== 'open' || item.executor !== from) return false
        item.state = 'running'
        item.claimer = from
        if (typeof op.at === 'string' && op.at.length <= 40) item.since = op.at
        return true
      case 'task.progress': {
        if (item?.state !== 'running' || item.claimer !== from) return false
        const entry = {text: op.step, ...(typeof op.at === 'string' && op.at.length <= 40 ? {at: op.at} : {})}
        item.progress = [...(item.progress ?? []), entry].slice(-TASK_PROGRESS_KEEP)
        return true
      }
      case 'task.result': {
        if (!item) return false
        const allowed = op.status === 'expired' ? item.state === 'open' && item.executor === from : item.state === 'running' && item.claimer === from
        if (!allowed) return false
        item.state = 'finished'
        item.status = op.status
        item.result = op.result
        this.#finish(key, item)
        return true
      }
      case 'approval.request': {
        if (item) return false
        const asked = op.asked ?? op.at
        items[key] = {kind: 'approval', by: from, state: 'pending', task: op.task, critical: op.critical, ask: op.ask, ...(typeof asked === 'string' && asked.length <= 40 ? {asked} : {})}
        return true
      }
      case 'approval.answer':
        if (item?.state !== 'pending' || (item.critical && from === item.by)) return false
        item.state = 'answered'
        item.decision = op.decision
        item.answeredBy = from
        // Never on a critical one: each critical operation is answered on its own (board A ②).
        if (op.forTask === true && !item.critical) item.forTask = true
        this.#finish(key, item)
        return true
      case 'schedule.claim':
        if (item) return false
        items[key] = {kind: 'schedule', by: from, state: 'running', claimer: from}
        return true
      case 'schedule.result':
        if (item?.state !== 'running' || item.claimer !== from) return false
        item.state = 'finished'
        item.status = op.status
        item.result = op.result
        this.#finish(key, item)
        return true
      case 'credential.refresh.claim':
        if (item) return false
        items[key] = {kind: 'credential', by: from, state: 'claimed', claimer: from}
        this.#finish(key, items[key])
        return true
      case 'schedule.define':
        // Any member edits; the later one in hub order wins. A removed definition stays removed.
        if (item?.state === 'removed') return false
        if (!item) items[key] = {kind: 'definition', by: from, state: 'active', def: op.def, editedBy: from}
        else Object.assign(item, {def: op.def, editedBy: from})
        return true
      case 'schedule.remove':
        if (item?.state !== 'active') return false
        item.state = 'removed'
        item.editedBy = from
        delete item.def
        this.#finish(key, item)
        return true
    }
    return false
  }
}
