import {randomBytes} from 'node:crypto'
import {chmodSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync} from 'node:fs'
import {dirname} from 'node:path'
import {canonical, type Json, type JsonObject} from './primitives.js'
import {advance, advances, emptyCheckpoint, isCheckpoint, opEnvelope, replayFrom, withoutErased, type By, type Checkpoint, type LedgerState, type Op} from './replay.js'
import {SyncLedger, type SyncFile, type SyncOptions} from './sync.js'
import {hasJoinContent, type JoinPlan} from './join-merge.js'

// The single writer of one Space's ledger file on the desktop (09 §7, 11 §2), mirroring the Dart `Ledger`:
// a local Space keeps the version 2 file (checkpoint + ops + local); a synced Space's file is the engine's version 3.
// Synchronous file I/O: the desktop holds one writer per file and the files are small.

/** How a synced Space's ledger reaches the engine (11 §2). */
export interface LedgerSyncSetup {
  readonly hubSpace: string
  readonly device: string
  options(save: (file: SyncFile) => void): SyncOptions
}

export type LedgerOutcome = 'applied' | 'unchanged' | 'dropped'

export interface LedgerAppend {
  id: string
  outcome: LedgerOutcome
  at: string
  /** For a life.apply: the receipt its request left in the state. */
  lifeReceipt?: JsonObject
}

export interface LedgerOpSpec {
  type: string
  by: By
  body: JsonObject
  at?: string
}

export class LedgerFailure extends Error {
  constructor(readonly code: 'ledger_unavailable' | 'ledger_busy' | 'batch_rejected') {
    super(code)
  }
}

interface FileV2 {
  schema_version: 2
  space: string
  device: string
  n: number
  checkpoint: Checkpoint
  ops: Op[]
  local: JsonObject
}

const FOLD_AT = 128
const REDACTING = new Set(['entry.forget', 'diary.delete', 'diary.drop'])
const DEVICE = /^[A-Za-z0-9_-]{1,200}$/

export function writeFileAtomic(path: string, text: string, mode?: number): void {
  mkdirSync(dirname(path), {recursive: true})
  const temporary = `${path}.${randomBytes(6).toString('hex')}.writing`
  writeFileSync(temporary, text, mode === undefined ? undefined : {mode})
  renameSync(temporary, path)
  if (mode !== undefined) chmodSync(path, mode)
}

const clone = <T>(value: T): T => JSON.parse(JSON.stringify(value)) as T

function isV3(raw: string): boolean {
  if (!raw.includes('"genesis"')) return false
  try {
    const data = JSON.parse(raw) as Record<string, unknown>
    return data.schema_version === 3 && typeof data.genesis === 'object' && Array.isArray(data.confirmed) && Number.isSafeInteger(data.cursor)
  } catch {
    return false
  }
}

export class SpaceLedger {
  private sync: SyncLedger | null = null
  private file: FileV2 | null = null
  private head: Checkpoint | null = null
  private listeners = new Set<() => void>()
  private running = false
  /** Set when the file exists but cannot be read: never overwritten. */
  unavailable: string | null = null

  constructor(
    readonly path: string,
    readonly space: string,
    public syncSetup: LedgerSyncSetup | null = null,
    private readonly now: () => Date = () => new Date(),
  ) {}

  /** The sync engine of a synced Space; null for a local-only ledger. */
  get syncLedger(): SyncLedger | null {
    return this.sync
  }

  /** A sync round is out: the engine's file must not take writes until it is back (Dart runs both in one queue). */
  get busy(): boolean {
    return this.running
  }

  get available(): boolean {
    return this.unavailable === null && (this.sync !== null || this.file !== null)
  }

  onChange(listener: () => void): () => void {
    this.listeners.add(listener)
    return () => this.listeners.delete(listener)
  }

  private notify(): void {
    for (const listener of this.listeners) listener()
  }

  // ---- open ----

  open(): void {
    this.sync = null
    this.file = null
    this.head = null
    this.unavailable = null
    if (!existsSync(this.path)) {
      this.file = {schema_version: 2, space: this.space, device: randomBytes(12).toString('base64url'), n: 0, checkpoint: emptyCheckpoint(this.space), ops: [], local: {}}
      this.head = this.file.checkpoint
      return
    }
    const raw = readFileSync(this.path, 'utf8')
    if (isV3(raw)) {
      // A synced file without its setup (keys not loaded): not damage, just not open.
      if (this.syncSetup === null) {
        this.unavailable = 'sync_setup_missing'
        return
      }
      this.adoptEngine(SyncLedger.open(JSON.parse(raw) as SyncFile, this.syncSetup.options(file => this.saveSynced(file))))
      return
    }
    try {
      const data = JSON.parse(raw) as FileV2
      if (data.schema_version !== 2 || data.space !== this.space || !DEVICE.test(data.device) || !Number.isSafeInteger(data.n) ||
        !isCheckpoint(this.space, data.checkpoint) || !Array.isArray(data.ops) || typeof data.local !== 'object' || data.local === null) {
        throw new Error('invalid')
      }
      this.file = data
      this.head = replayFrom(data.checkpoint, data.ops)
    } catch {
      this.unavailable = 'ledger_damaged'
    }
  }

  private adoptEngine(sync: SyncLedger): void {
    this.sync = sync
    this.file = null
    this.head = sync.head()
  }

  private saveSynced(file: SyncFile): void {
    writeFileAtomic(this.path, JSON.stringify(file))
  }

  private requireOpen(): void {
    if (!this.available) throw new LedgerFailure('ledger_unavailable')
  }

  // ---- reads ----

  state(): LedgerState {
    this.requireOpen()
    return this.checkpoint().state
  }

  checkpoint(): Checkpoint {
    this.requireOpen()
    this.head ??= this.sync !== null ? this.sync.head() : replayFrom(this.file!.checkpoint, this.file!.ops)
    return this.head
  }

  get local(): JsonObject {
    this.requireOpen()
    return this.sync !== null ? this.sync.local : clone(this.file!.local)
  }

  /** Called after a sync round: the engine's state may have moved. */
  refresh(): void {
    if (this.sync === null) return
    this.head = this.sync.head()
    this.notify()
  }

  // ---- writes ----

  append(spec: LedgerOpSpec): LedgerAppend {
    return this.appendAll([spec])[0]!
  }

  /**
   * Appends `ops` in order through the single writer in one write (09 §7). A dropped or unchanged op is not
   * persisted and does not stop the rest. With `allOrNothing`, any op not applied means nothing is written.
   */
  appendAll(specs: readonly LedgerOpSpec[], options: {allOrNothing?: boolean, local?: Record<string, Json | null>} = {}): LedgerAppend[] {
    this.requireOpen()
    if (this.running) throw new LedgerFailure('ledger_busy')
    const device = this.sync !== null ? this.syncSetup!.device : this.file!.device
    let n = this.sync !== null ? this.sync.nextN - 1 : this.file!.n
    let head = this.checkpoint()
    // The head moves one op at a time. Ops that always change the state step a copy of it owned here in place
    // (`advance`); the rest replay one step and compare canonical forms, the head's carried along. A backlog of
    // hundreds of puts (a first open after memory moved in) so costs one copy of the state, not one per op.
    let owned: Checkpoint | null = null
    let shown: string | null = null
    const results: LedgerAppend[] = []
    const stored: Op[] = []
    for (const spec of specs) {
      const at = spec.at ?? this.now().toISOString()
      const op: Op = {id: `${device}:${n + 1}`, device, n: n + 1, at, by: spec.by, type: spec.type, body: clone(spec.body)}
      if (opEnvelope(op) === null) {
        results.push({id: op.id, outcome: 'dropped', at})
        continue
      }
      if (advances(op.type)) {
        owned ??= clone(head)
        const step = advance(owned, op)
        if (step === 'dropped') {
          results.push({id: op.id, outcome: 'dropped', at})
          continue
        }
        if (step === 'applied') {
          head = owned
          shown = null
          n += 1
          stored.push(op)
          results.push({id: op.id, outcome: 'applied', at})
          continue
        }
      }
      let next = replayFrom(head, [op])
      if (next.state.dropped > head.state.dropped) {
        results.push({id: op.id, outcome: 'dropped', at})
        continue
      }
      shown ??= canonical(head.state as unknown as Json)
      let nextShown: string | null = canonical(next.state as unknown as Json)
      if (nextShown === shown) {
        results.push({id: op.id, outcome: 'unchanged', at, ...this.receipt(head, op)})
        continue
      }
      if (op.type === 'extract.commit') {
        // 09 §5.4 writer's duty: a put rejected as final never reaches the disk with its text.
        const body = op.body as JsonObject
        const puts = (body.puts as JsonObject[]).filter(put => next.state.entries[put.entry as string]?.op === op.id)
        if (puts.length !== (body.puts as JsonObject[]).length) {
          op.body = {...body, puts}
          next = replayFrom(head, [op])
          nextShown = null
        }
      }
      head = next
      owned = next
      shown = nextShown
      n += 1
      stored.push(op)
      results.push({id: op.id, outcome: 'applied', at, ...this.receipt(head, op)})
    }
    if (options.allOrNothing === true && results.some(r => r.outcome !== 'applied')) throw new LedgerFailure('batch_rejected')
    // `local`: file-local values (null removes) saved in the same write as the ops.
    const local = options.local ?? {}
    if (stored.length === 0) {
      for (const [key, value] of Object.entries(local)) this.setLocal(key, value)
      return results
    }
    if (this.sync !== null) {
      const written = this.sync.writeAll(stored.map(op => ({by: op.by, type: op.type, body: op.body, at: op.at})), local)
      if (written.some((op, index) => op.id !== stored[index]!.id)) throw new Error('ledger_sync_id')
      this.head = this.sync.head()
    } else {
      const file = this.file!
      const ops = [...file.ops, ...stored]
      const fold = ops.length >= FOLD_AT || stored.some(op => REDACTING.has(op.type))
      const nextLocal = {...file.local}
      for (const [key, value] of Object.entries(local)) {
        if (value === null) delete nextLocal[key]
        else nextLocal[key] = clone(value)
      }
      // 09 §6/§7.1: a forget, delete or drop folds the log, so no erased text stays on disk.
      const nextFile: FileV2 = fold ? {...file, n, local: nextLocal, checkpoint: head, ops: []} : {...file, n, local: nextLocal, ops}
      writeFileAtomic(this.path, JSON.stringify(nextFile))
      this.file = nextFile
      this.head = head
    }
    this.notify()
    return results
  }

  private receipt(head: Checkpoint, op: Op): {lifeReceipt?: JsonObject} {
    if (op.type !== 'life.apply') return {}
    const receipt = head.state.life_receipts[(op.body as JsonObject).request as string]
    return receipt === undefined ? {} : {lifeReceipt: clone(receipt)}
  }

  /** One file-local value (not synced); null removes it. */
  setLocal(key: string, value: Json | null): void {
    this.requireOpen()
    if (this.sync !== null) {
      this.sync.setLocal(key, value)
      return
    }
    const local = {...this.file!.local}
    if (value === null) delete local[key]
    else local[key] = clone(value)
    const nextFile = {...this.file!, local}
    if (existsSync(this.path) || Object.keys(local).length > 0) writeFileAtomic(this.path, JSON.stringify(nextFile))
    this.file = nextFile
  }

  /** Writes the local file now (an empty, never-written ledger has no file). */
  flush(): void {
    if (this.file !== null && !existsSync(this.path)) writeFileAtomic(this.path, JSON.stringify(this.file))
  }

  // ---- sync (11 §2) ----

  /**
   * Turns this local ledger into a synced one: the whole state goes into the engine's checkpoint and becomes the
   * genesis on the first connection. `join`: start from the Space read by the join flow (`peeked`, its engine file)
   * and write this device's data as the user decided (`plan`, 11 §10) once read. A join with something of this
   * device's to merge and no plan is refused: nothing is merged without the user's choices.
   */
  startSync(setup: LedgerSyncSetup, join: {plan: JoinPlan | null, peeked: SyncFile | null, planId?: string} | null = null): void {
    this.requireOpen()
    if (this.sync !== null) return
    const file = this.file!
    const checkpoint = replayFrom(file.checkpoint, file.ops)
    if (join !== null && join.plan === null && hasJoinContent(checkpoint.state)) throw new Error('join_unresolved')
    this.syncSetup = setup
    const options = setup.options(next => this.saveSynced(next))
    let sync: SyncLedger
    if (join !== null) {
      // 11 §8: a Space read to its head just now knows this key's counters; without them stored, the first write or
      // round would stop at `counter_unknown`.
      if (join.peeked !== null && options.counters.read() === null) options.counters.write({n: join.peeked.n, t: join.peeked.t})
      sync = join.peeked === null ? SyncLedger.join(setup.hubSpace, options) : SyncLedger.open(join.peeked, options)
      const plan = join.plan
      const pending = plan !== null && (plan.merge !== null || plan.forget.length > 0 || plan.days.length > 0)
      // One save: a stop between this device's values and the merge plan would join without the merge, and the plan's
      // id marks it taken, so a plan file a stop left behind is not applied again (11 §10.1).
      sync.setLocalAll({...file.local, ...(pending ? {pending_merge: plan as unknown as JsonObject} : {}),
        ...(join.planId !== undefined && join.planId !== '' ? {join_plan_done: join.planId} : {})})
    } else {
      sync = SyncLedger.adopt(setup.hubSpace, checkpoint, file.local, options)
    }
    this.adoptEngine(sync)
    this.notify()
  }

  /**
   * 11 §10.1: a synced ledger next to a saved plan it has neither pending nor marked taken (`join_plan_done`): an older
   * build saved the file-local values one by one and stopped in between. The merge is written as the user decided.
   */
  restoreJoinPlan(plan: JoinPlan, id: string): void {
    this.requireOpen()
    const local = this.sync?.local
    if (this.sync === null || local === undefined || local.pending_merge !== undefined || (id !== '' && local.join_plan_done === id)) return
    const pending = plan.merge !== null || plan.forget.length > 0 || plan.days.length > 0
    this.sync.setLocalAll({...(pending ? {pending_merge: plan as unknown as JsonObject} : {}), ...(id !== '' ? {join_plan_done: id} : {})})
  }

  /** Leaves sync: the shown state becomes a local version 2 file again (this device removed, or sync turned off). */
  stopSync(): void {
    if (this.sync === null) return
    // 11 §9: the local `erased` table belongs to the synced engine; a version 2 file has no merges to compare.
    const head = withoutErased(this.sync.head())
    head.state.space = this.space
    const local = this.sync.local
    delete local.pending_merge
    delete local.join_plan_done
    const file: FileV2 = {schema_version: 2, space: this.space, device: randomBytes(12).toString('base64url'), n: 0, checkpoint: head, ops: [], local}
    writeFileAtomic(this.path, JSON.stringify(file))
    this.sync = null
    this.syncSetup = null
    this.file = file
    this.head = head
    this.notify()
  }

  /** Runs one engine task (a sync round or a pull), then refreshes the shown state. */
  async runSync(task: (sync: SyncLedger) => Promise<void>): Promise<void> {
    const sync = this.sync
    if (sync === null || !this.available || this.running) return
    this.running = true
    try {
      await task(sync)
    } finally {
      this.running = false
      this.refresh()
    }
  }
}
