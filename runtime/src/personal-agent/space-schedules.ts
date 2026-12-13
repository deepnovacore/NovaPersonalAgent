import {createHash} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {z} from 'zod'
import {cachedPresence, cachedShared} from '../ledger-v2/background-owner.js'
import {CATCHUP_MS, planSlot} from '../ledger-v2/schedule-plan.js'
import {writeFileAtomic} from '../ledger-v2/space-ledger.js'
import {definitionKey, scheduleKey, type WorkModel} from '../ledger-v2/work-log.js'
import {canonicalJson} from '../text/canonical-json.js'
import {beforeMessagesScope, scheduleInputSchema, type Schedule, type ScheduleCreateAuthority, type ScheduleRun, type ScheduleService} from './scheduled-tasks.js'

// 15 §3 (P6) on the desktop: scheduled tasks shared through the Space's `work` log.
// - Definitions (16 §2 `schedule.define` / `schedule.remove`, 15 §3.6) mirror both ways between the log and the local
//   ScheduleService: a local edit not yet synced wins, otherwise the log's.
// - Before a scheduled run starts, the planner (15 §3.2–3.3, T7) decides whether this desktop claims the slot; it runs
//   only after its `schedule.claim` reads back `won`. A slot another device won is skipped here.
// - A finished run this desktop won writes `schedule.result`. The phones' notice goes with the conversation message
//   (the host's proactive outlet), not from here.

const WORK_ID = /^[A-Za-z0-9_.:-]{1,128}$/u
/** The unified definition (15 §3.6): the desktop's input plus who runs it and what an unattended run may do. */
export const sharedDefinitionSchema = scheduleInputSchema.extend({
  v: z.literal(1),
  executor: z.string().regex(/^(auto|[A-Za-z0-9_-]{1,256})$/u),
  permission: z.enum(['read_only', 'auto']),
  enabled: z.boolean(),
}).strict()
export type SharedDefinition = z.infer<typeof sharedDefinitionSchema>
export type Gate = 'run' | 'wait' | 'skip' | 'missed'

export interface SpaceSchedulesLogs {
  work: WorkModel | null
  device: string | null
  members: ReadonlySet<string> | null
  deviceName(device: string): string
}

export interface SpaceSchedulesOptions {
  /** The Space directory: `schedule-sync.json` here, and the owner decision the memory worker writes. */
  directory: string
  schedules: ScheduleService
  logs: () => SpaceSchedulesLogs | null
  /** The authority an adopted definition runs under (the user's own, created on another device). */
  authority: (id: string, context: SharedDefinition['context']) => ScheduleCreateAuthority
  now?: () => number
}

/**
 * `synced`: per definition, the hash both sides last agreed on. `waiting`: the log's hash when this desktop sent its
 * own version; while the log still shows that, the op is on its way (queued, or sent and not read back yet).
 */
interface SyncFile {synced: Record<string, string>, waiting: Record<string, string>, extras: Record<string, {executor: string, permission: 'read_only' | 'auto'}>}
const FILE = 'schedule-sync.json'
const hash = (value: unknown): string => createHash('sha256').update(canonicalJson(value)).digest('base64url')
/**
 * Whether a recorded hash (the last agreed or the one being waited for) is this definition's, also as it was hashed
 * before `messages` existed: an upgrade alone is not an edit to send out, nor news to adopt.
 */
const recorded = (h: string | undefined, def: SharedDefinition | null): boolean => {
  if (def === null) return h === 'gone'
  const older = beforeMessagesScope(def)
  return h === hash(def) || (older !== null && h === hash(older))
}
/** A notice tag: opaque, one per schedule, so one task's notices replace each other. */
export const noticeTag = (schedule: string): string => createHash('sha256').update(`schedule\0${schedule}`).digest('base64url').slice(0, 22)
/** An approval's notice tag: opaque too, so the gateway sees neither the kind nor the id. */
export const approvalNoticeTag = (approval: string): string => createHash('sha256').update(`approval\0${approval}`).digest('base64url').slice(0, 22)

/** The slot a run is reported under: its own, or for "立即执行" the moment it was asked. */
/** How long after it was asked a manual run's result still goes to the log without a claim seen there. */
const MANUAL_REPORT_MS = 24 * 3_600_000
const slotOf = (run: ScheduleRun): string | null => run.slot?.scheduled_at ?? (run.trigger === 'manual' ? run.claimed_at : null)

export class SpaceSchedules {
  readonly #reported = new Set<string>()
  /** Manual runs whose claim went out from here (once each). */
  readonly #claimed = new Set<string>()
  #file: SyncFile

  constructor(private readonly options: SpaceSchedulesOptions) {
    try {
      const v = JSON.parse(readFileSync(join(options.directory, FILE), 'utf8')) as Partial<SyncFile>
      this.#file = {synced: v.synced ?? {}, waiting: v.waiting ?? {}, extras: v.extras ?? {}}
    } catch {
      this.#file = {synced: {}, waiting: {}, extras: {}}
    }
  }

  #now(): number { return this.options.now?.() ?? Date.now() }
  #save(): void { writeFileAtomic(join(this.options.directory, FILE), JSON.stringify(this.#file), 0o600) }

  /** The unified definition of a local schedule. */
  definition(item: Schedule): SharedDefinition {
    const extra = this.#file.extras[item.id] ?? {executor: 'auto', permission: 'read_only'}
    // A one-off this device has spent stays enabled in the Space: the device that runs it spends it there itself.
    return {v: 1, title: item.title, goal: item.goal, acceptance: item.acceptance, rule: item.rule, context: item.context, executor: extra.executor, permission: extra.permission, enabled: item.enabled || item.spent === true}
  }

  #syncing: Promise<void> = Promise.resolve()
  /** One mirroring pass, after any running one (a local "立即执行" asks for one too); never throws. */
  sync(): Promise<void> {
    const pass = this.#syncing.then(() => this.#sync())
    this.#syncing = pass
    return pass
  }

  async #sync(): Promise<void> {
    const logs = this.options.logs(), work = logs?.work
    if (!logs || !work) return
    try {
      const local = new Map(this.options.schedules.list().filter(item => WORK_ID.test(item.id)).map(item => [item.id, item]))
      const remote = new Map<string, SharedDefinition | null>(), removed = new Set<string>(), unreadable = new Set<string>()
      for (const [key, item] of Object.entries(work.items)) {
        if (item.kind !== 'definition') continue
        const id = key.slice(4)
        if (item.state !== 'active') {removed.add(id);remote.set(id, null);continue}
        const def = sharedDefinitionSchema.safeParse(item.def)
        if (def.success) remote.set(id, def.data)
        else unreadable.add(id)
      }
      // An edit of ours still on its way: the log has not caught up yet, so it is no news from the others.
      const unsent = new Set(((work.state as {unsent?: {type?: unknown, schedule?: unknown}[]}).unsent ?? [])
        .filter(op => op.type === 'schedule.define' || op.type === 'schedule.remove').map(op => op.schedule))
      let changed = false
      for (const id of new Set([...local.keys(), ...remote.keys(), ...Object.keys(this.#file.synced)])) {
        // Another device's newer shape: left alone until this desktop understands it.
        if (unsent.has(id) || unreadable.has(id)) continue
        const mine = local.get(id), theirs = remote.get(id) ?? null
        // Removal is final in the log (16 §2): whatever this desktop still has or sent, it goes.
        if (removed.has(id)) {
          if (mine) await this.options.schedules.archiveShared(id)
          if (this.#file.synced[id] !== 'gone' || id in this.#file.waiting) {this.#file.synced[id] = 'gone';delete this.#file.waiting[id];changed = true}
          continue
        }
        const def = mine ? this.definition(mine) : null
        const hl = def ? hash(def) : 'gone', hr = theirs ? hash(theirs) : 'gone', last = this.#file.synced[id]
        if (hl === hr) {
          // An edit of ours the hub has not handed back yet stays awaited, as in the branch below. `synced` stays too: a
          // revert made meanwhile (A→B sent, back to A) must go out again once B reads back, not be undone by it.
          if (id in this.#file.waiting && work.editPending(definitionKey(id))) continue
          if (last !== hl || id in this.#file.waiting) {this.#file.synced[id] = hl;delete this.#file.waiting[id];changed = true}
          continue
        }
        if (id in this.#file.waiting) {
          // Ours is on its way only while the hub has not handed it back: the same hash after it did is another
          // device's later edit (a narrowing back to where it started, say), which is news.
          if (recorded(this.#file.waiting[id], theirs) && work.editPending(definitionKey(id))) continue
          // The log moved on: ours landed and another device's came after it, or theirs came first; hub order decides.
          delete this.#file.waiting[id]
          changed = true
        }
        // Ours changed since the last sync (or the Space has never seen it): ours goes out.
        if (def && (last === undefined ? theirs === null : !recorded(last, def))) {
          if (work.write({type: 'schedule.define', schedule: id, def})) {this.#file.synced[id] = hl;this.#file.waiting[id] = hr;changed = true}
          continue
        }
        if (!def && last !== undefined && hl !== last && theirs !== null) {
          if (work.write({type: 'schedule.remove', schedule: id})) {this.#file.synced[id] = 'gone';this.#file.waiting[id] = hr;changed = true}
          continue
        }
        // Otherwise the Space's version is the news.
        if (theirs) {
          this.#file.extras[id] = {executor: theirs.executor, permission: theirs.permission}
          const {executor: _e, permission: _p, enabled, v: _v, ...input} = theirs
          await this.options.schedules.adoptShared(id, input, enabled, this.options.authority(id, theirs.context))
        } else if (mine) {
          await this.options.schedules.archiveShared(id)
        }
        this.#file.synced[id] = hr
        changed = true
      }
      if (changed) this.#save()
    } catch {
      // A definition the local store refuses (another device's newer shape) waits for an update.
    }
  }

  /**
   * Whether a scheduled run may start now (15 §3.2). `run` once this desktop's claim read back `won`, or when no Space
   * is synced; `skip` when another device has it or it is not this desktop's; `wait` meanwhile.
   */
  gate(run: ScheduleRun): Gate {
    const logs = this.options.logs(), work = logs?.work
    // "立即执行" (board schedule-run-now-1212): runs here at once; its claim under the moment it was asked tells the
    // other devices, and finished() reports its result under the same slot.
    if (run.trigger === 'manual' && !run.slot) {
      // Paused or removed in the Space since it was asked: not run.
      if (this.stopped(run.schedule_id)) return 'skip'
      const slot = run.claimed_at
      if (work && logs.device && WORK_ID.test(run.schedule_id) && !this.#claimed.has(run.run_id) && !work.item(scheduleKey(run.schedule_id, slot))) {
        if (work.write({type: 'schedule.claim', schedule: run.schedule_id, slot})) this.#claimed.add(run.run_id)
      }
      return 'run'
    }
    if (!run.slot || !WORK_ID.test(run.schedule_id)) return 'run'
    const slot = run.slot.scheduled_at, late = this.#now() > Date.parse(slot) + CATCHUP_MS
    // Logs not read yet (startup, before the first round): a synced Space waits for them, a plain local one runs.
    if (!logs || !work || !logs.device || !logs.members) return cachedShared(this.options.directory) ? late ? 'missed' : 'wait' : 'run'
    const members = [...logs.members]
    // A sole member keeps working offline, as before the Space.
    if (members.length <= 1) return 'run'
    // Paused or removed in the Space but not yet adopted here (the round read it, the local store has not caught up).
    const shared = work.item(definitionKey(run.schedule_id))
    if (shared?.state === 'removed' || (shared?.def as {enabled?: unknown} | undefined)?.enabled === false) return 'skip'
    const key = scheduleKey(run.schedule_id, slot), {winner, standing} = work.claim(key)
    if (standing === 'lost' || (winner !== null && winner !== logs.device)) return 'skip'
    // Past the catch-up window a slot is missed, won or not: a claim confirmed late, or a run that could not start in
    // time, does not run hours after its slot (the phone decides alike).
    if (late) return 'missed'
    if (standing === 'won') return 'run'
    if (standing === 'pending') return 'wait'
    // Without a fresh word from the hub this desktop takes nothing over (D13).
    const presence = cachedPresence(this.options.directory, this.#now())
    if (!presence) return 'wait'
    const extra = this.#file.extras[run.schedule_id]
    const decision = planSlot({executor: extra?.executor ?? 'auto', enabled: true, slot: Date.parse(slot), now: this.#now(), self: logs.device, phone: false, foreground: true,
      members, owner: presence.owner, ownerSeen: presence.owner === null ? null : presence.seen[presence.owner] ?? null, claimed: winner !== null})
    if (decision !== 'claim') return decision
    // A claim that cannot be queued is no claim: wait (missed past the window).
    work.write({type: 'schedule.claim', schedule: run.schedule_id, slot})
    return 'wait'
  }

  /**
   * Whether another device may ask this desktop to run [id] now (`schedule.run_now`): not when the Space pins it to
   * another member (a phone that has not heard of the change yet).
   */
  /**
   * The hash of the definition the Space holds for `id` now, once this desktop has taken it up; null while it is
   * removed, paused, unreadable or not mapped here yet. A phone's "立即执行" names the hash it saw.
   */
  currentHash(id: string): string | null {
    const shared = WORK_ID.test(id) ? this.options.logs()?.work?.item(definitionKey(id)) : undefined
    if (shared?.state !== 'active') return null
    const def = sharedDefinitionSchema.safeParse(shared.def)
    if (!def.success || !def.data.enabled) return null
    const current = hash(def.data)
    // What would run here: the local definition, which an edit not sent out yet may have moved past the log's.
    let local: Schedule
    try { local = this.options.schedules.get(id) } catch { return null }
    if (local.archived || hash(this.definition(local)) !== current) return null
    return recorded(this.#file.synced[id], def.data) ? current : null
  }

  /** Whether the Space has a definition for `id`, removed or not: a phone may know one this desktop has not taken up. */
  known(id: string): boolean {
    return WORK_ID.test(id) && this.options.logs()?.work?.item(definitionKey(id)) !== undefined
  }

  /** Whether the Space paused or removed `id` (the local store may not have caught up): no run starts for it. */
  stopped(id: string): boolean {
    const shared = WORK_ID.test(id) ? this.options.logs()?.work?.item(definitionKey(id)) : undefined
    return shared?.state === 'removed' || (shared?.def as {enabled?: unknown} | undefined)?.enabled === false
  }

  runsHere(id: string): boolean {
    const logs = this.options.logs(), executor = this.#file.extras[id]?.executor ?? 'auto'
    return executor === 'auto' || !logs?.device || executor === logs.device || !logs.members?.has(executor)
  }

  /** Who ran a slot this desktop skipped, for the run's note. */
  winner(run: ScheduleRun): string | null {
    const logs = this.options.logs(), work = logs?.work
    if (!run.slot || !work) return null
    const winner = work.claim(scheduleKey(run.schedule_id, run.slot.scheduled_at)).winner
    return winner === null ? null : logs!.deviceName(winner)
  }

  /** A terminal run this desktop won: its result to the log. Once per run. */
  finished(run: ScheduleRun): void {
    const logs = this.options.logs(), work = logs?.work, summary = run.terminal_summary
    const slot = slotOf(run)
    if (slot === null || !logs || !work || !summary || !logs.device || !WORK_ID.test(run.schedule_id)) return
    const key = scheduleKey(run.schedule_id, slot), item = work.item(key)
    if (this.#reported.has(key)) return
    // A manual run whose claim never went out (a restart before the Space's logs were read) claims now, recent ones
    // only: a claim already queued from gate() is not repeated, and the result follows it in order.
    // A manual run skipped before its claim went out (paused or removed in the Space) was never the Space's to hear of.
    const manual = run.trigger === 'manual' && !run.slot && !item && summary.outcome !== 'skipped' && this.#now() - Date.parse(slot) <= MANUAL_REPORT_MS
    if (manual) {
      if (!this.#claimed.has(run.run_id) && !work.write({type: 'schedule.claim', schedule: run.schedule_id, slot})) return
      this.#claimed.add(run.run_id)
    } else if (item?.state !== 'running' || item.claimer !== logs.device) return
    this.#reported.add(key)
    const done = summary.outcome === 'completed'
    work.write({type: 'schedule.result', schedule: run.schedule_id, slot, status: done ? 'done' : 'failed', result: {outcome: summary.outcome, text: summary.text.slice(0, 2000)}})
  }

  /** The definitions the Space holds (devices that never ran them here included), for clients. */
  shared(): {id: string, def: SharedDefinition}[] {
    const work = this.options.logs()?.work
    if (!work) return []
    return Object.entries(work.items).flatMap(([key, item]) => {
      if (item.kind !== 'definition' || item.state !== 'active') return []
      const def = sharedDefinitionSchema.safeParse(item.def)
      return def.success ? [{id: key.slice(4), def: def.data}] : []
    })
  }
}
