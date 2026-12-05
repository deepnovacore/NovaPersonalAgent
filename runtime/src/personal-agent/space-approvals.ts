import {randomUUID} from 'node:crypto'
import {approvalKey, taskKey, type ClaimStanding, type WorkItem, type WorkModel} from '../ledger-v2/work-log.js'

// 15 §P5: approvals across the Space's devices on the `work` log (16). The device that runs the work writes
// `approval.request`; every member device shows a card and may answer; the first answer in hub order wins and the
// other devices fold their card. The requester acts only on an answer the hub has handed back, never on one still
// queued here. Mirrors clients/flutter/lib/sync/space_approvals.dart.

/** Q18/T4: how long the requester keeps its workspace waiting; after that it releases it and the card stays. */
export const APPROVAL_HOLD_MS = 15 * 60_000

/**
 * What the card says (board A ②). `summary` is the operation in the requester's words ("运行命令", "删除 12 个文件"),
 * `title` the task it belongs to, `detail` the command or paths.
 */
export interface ApprovalAsk {
  summary: string
  title?: string
  detail?: string
  /** `start`: a delegated task that waited over an hour asks whether to start (15 §P4); its task card answers it. */
  kind?: 'start'
}

export type ApprovalOutcome = {decision: 'approve' | 'deny', forTask: boolean} | {decision: 'released'}

export interface ApprovalCard {
  approval: string
  /** The requesting device. */
  from: string
  task: string | null
  critical: boolean
  ask: ApprovalAsk
  /** `released`: still unanswered after the hold, the requester let its workspace go; an approval now starts over. */
  state: 'pending' | 'released' | 'answered'
  decision?: 'approve' | 'deny'
  answeredBy?: string
  forTask?: boolean
  /** This device's answer: queued (`pending`) until the hub hands it back, then `won` or `lost`. */
  standing: ClaimStanding | null
  /** Whether this device may answer it: a critical approval is never answered by its requester (Q16). */
  answerable: boolean
}

export type AnswerRefusal = 'unavailable' | 'not_found' | 'answered' | 'own_critical' | 'local_auth_required' | 'invalid'
/**
 * With `local_auth_required`: `summary`, the operation as the log holds it, for the authentication prompt, and
 * `binding`, which the verified retry passes back so consent given for one Space's request never lands on another's.
 */
export type AnswerResult = {ok: true} | {error: AnswerRefusal, summary?: string, binding?: number}

interface Waiter {resolve: (outcome: ApprovalOutcome) => void, timer: ReturnType<typeof setTimeout>}

export interface SpaceApprovalsOptions {
  /** The `work` log's model of the bound Space, or null while there is none. */
  work: () => WorkModel | null
  /** Called when the model may have been replaced (a round opened or closed the logs). */
  watch: (listener: () => void) => () => void
  now?: () => number
  holdMs?: number
  /** The Space's current members, or null while unknown: a removed device's requests close. */
  members?: () => ReadonlySet<string> | null
  /** Told of each request this device makes, to send the phones a "needs your confirmation" notice (15 §3.4). */
  requested?: (ask: ApprovalAsk, approval: string) => void
}

const text = (v: unknown, max: number): string | undefined => typeof v === 'string' && v.trim() ? v.trim().slice(0, max) : undefined

/** The ask as the card shows it; anything a peer wrote beyond the three fields is dropped. */
export function readAsk(v: unknown): ApprovalAsk {
  const o = v !== null && typeof v === 'object' && !Array.isArray(v) ? v as Record<string, unknown> : {}
  const title = text(o.title, 200), detail = text(o.detail, 2000)
  return {summary: text(o.summary, 200) ?? '', ...(title ? {title} : {}), ...(detail ? {detail} : {}), ...(o.kind === 'start' ? {kind: 'start' as const} : {})}
}

export class SpaceApprovals {
  readonly #options: SpaceApprovalsOptions
  readonly #listeners = new Set<() => void>()
  readonly #waiters = new Map<string, Waiter>()
  readonly #late = new Set<(approval: string, outcome: ApprovalOutcome) => void>()
  /** This device's requests seen unanswered, so a later answer with no waiter is reported once as late. */
  readonly #open = new Set<string>()
  #model: WorkModel | null = null
  /** Bumped whenever the bound model changes. */
  #binding = 0
  /** Fires when another device's card passes its hold, so it shows as released without a log change. */
  #releaseTimer: ReturnType<typeof setTimeout> | null = null
  #unsubscribe: (() => void) | null = null
  readonly #unwatch: () => void

  constructor(options: SpaceApprovalsOptions) {
    this.#options = options
    this.#unwatch = options.watch(() => this.#attach())
    this.#attach()
  }

  dispose(): void {
    this.#unwatch()
    if (this.#releaseTimer !== null) clearTimeout(this.#releaseTimer)
    this.#releaseTimer = null
    this.#unsubscribe?.()
    this.#unsubscribe = null
    this.#model = null
    for (const approval of [...this.#waiters.keys()]) this.#settle(approval, {decision: 'released'})
  }

  /** Card list changes (and answers read back). */
  subscribe(listener: () => void): () => void {
    this.#listeners.add(listener)
    return () => this.#listeners.delete(listener)
  }

  /**
   * An answer to one of this device's requests that came after its hold (or after a restart): the work let its
   * workspace go, so an approval means running it again from the start (15 §P5).
   */
  onLateAnswer(listener: (approval: string, outcome: ApprovalOutcome) => void): () => void {
    this.#late.add(listener)
    return () => this.#late.delete(listener)
  }

  /**
   * Asks every device. Resolves with the answer once the hub has handed it back; `released` after the hold, or when
   * the Space's logs went away. A request that cannot be written (no Space, too large) throws.
   */
  request(input: {task?: string | null, critical: boolean, ask: ApprovalAsk}): {approval: string, outcome: Promise<ApprovalOutcome>} {
    const model = this.#model
    if (model === null) throw new Error('space_unavailable')
    // Always a fresh random id, never the caller's: a reused id (an earlier request still queued in the engine, the
    // same id in another Space) would let one operation's answer authorize another.
    const approval = randomUUID()
    const ask = readAsk(input.ask)
    if (!ask.summary) throw new Error('invalid_ask')
    const outcome = new Promise<ApprovalOutcome>(resolve => {
      const timer = setTimeout(() => this.#settle(approval, {decision: 'released'}), this.#options.holdMs ?? APPROVAL_HOLD_MS)
      timer.unref?.()
      this.#waiters.set(approval, {resolve, timer})
    })
    this.#open.add(approval)
    // The request time is when it was asked, not when the queue went out: an offline wait counts toward the hold.
    const asked = new Date((this.#options.now ?? Date.now)()).toISOString()
    if (!model.write({type: 'approval.request', approval, task: input.task ?? null, critical: input.critical, ask, asked})) {
      this.#settle(approval, {decision: 'released'})
      this.#open.delete(approval)
      throw new Error('invalid_request')
    }
    try {this.#options.requested?.(ask, approval)} catch {/* A notice is best effort. */}
    return {approval, outcome}
  }

  /**
   * Answers a card from this device. `verified`: the person passed local authentication here (Q15); a critical
   * approval needs it. The answer counts only once read back: watch the card's `standing`.
   */
  answer(approval: string, decision: 'approve' | 'deny', options: {forTask?: boolean, verified?: boolean, binding?: number} = {}): AnswerResult {
    const model = this.#model
    if (model === null) return {error: 'unavailable'}
    if (decision !== 'approve' && decision !== 'deny') return {error: 'invalid'}
    const item = model.item(approvalKey(approval))
    if (item?.kind !== 'approval') return {error: 'not_found'}
    if (item.state !== 'pending') return {error: 'answered'}
    if (this.#closed(model, item)) return {error: 'not_found'}
    if (item.critical && item.by === model.device) return {error: 'own_critical'}
    // Denying needs no proof of presence; approving a critical operation does.
    if (item.critical && decision === 'approve' && (options.verified !== true || options.binding !== this.#binding)) {
      return {error: 'local_auth_required', summary: readAsk(item.ask).summary, binding: this.#binding}
    }
    // A released request starts the work over: one step at a time again.
    const forTask = options.forTask === true && !item.critical && decision === 'approve' &&
      !this.#released(model, approval, item, (this.#options.now ?? Date.now)(), this.#options.holdMs ?? APPROVAL_HOLD_MS)
    if (!model.write({type: 'approval.answer', approval, decision, ...(forTask ? {forTask: true} : {})})) return {error: 'invalid'}
    return {ok: true}
  }

  /**
   * The answer to one of this device's requests, once the hub has handed it back; null while unanswered or unknown.
   * Late answers are reported in-process only: work that pauses across restarts keeps its approval id with its own
   * state and reads the outcome here when it resumes.
   */
  outcomeOf(approval: string): ApprovalOutcome | null {
    const model = this.#model, item = model?.item(approvalKey(approval))
    // Only this device's own request: another device's answered approval says nothing about work here.
    if (item?.kind !== 'approval' || item.state !== 'answered' || item.by !== model!.device) return null
    return {decision: item.decision as 'approve' | 'deny', forTask: item.forTask === true}
  }

  /** How long a request waits for an answer before the work lets go (Q18). */
  get holdMs(): number { return this.#options.holdMs ?? APPROVAL_HOLD_MS }

  /** Every approval the log still holds, newest request last. */
  cards(): ApprovalCard[] {
    const model = this.#model
    if (model === null) return []
    const now = (this.#options.now ?? Date.now)(), hold = this.#options.holdMs ?? APPROVAL_HOLD_MS
    const out: ApprovalCard[] = []
    for (const [key, item] of Object.entries(model.items)) {
      if (item.kind !== 'approval' || !key.startsWith('approval:')) continue
      if (item.state !== 'answered' && this.#closed(model, item)) continue
      out.push(this.#card(model, key.slice('approval:'.length), item, now, hold))
    }
    return out
  }

  /**
   * An unanswered request nobody can act on any more: its task ended (or was trimmed from the log), or its requester
   * left the Space. Its card goes and it takes no answer; an answer would reach no waiting work.
   */
  #closed(model: WorkModel, item: WorkItem): boolean {
    const members = this.#options.members?.()
    if (members && typeof item.by === 'string' && !members.has(item.by)) return true
    if (typeof item.task !== 'string') return false
    const task = model.item(taskKey(item.task))
    // Ended, cancelled before it ran, or asked to stop while running.
    return task === undefined || task.state === 'finished' || task.state === 'cancelled' || task.cancelRequested === true
  }

  /** Unanswered past the hold: the requester let its workspace go, and an approval starts the work over. */
  #released(model: WorkModel, approval: string, item: WorkItem, now: number, hold: number): boolean {
    if (item.state === 'answered') return false
    if (item.by === model.device) return !this.#waiters.has(approval)
    const asked = item.asked === undefined ? NaN : Date.parse(item.asked)
    return Number.isFinite(asked) && now - asked >= hold
  }

  #card(model: WorkModel, approval: string, item: WorkItem, now: number, hold: number): ApprovalCard {
    const answered = item.state === 'answered'
    // The requester knows whether it still waits (the hold ran out, or it restarted); the others go by the request time.
    const released = this.#released(model, approval, item, now, hold)
    return {
      approval, from: item.by, task: item.task ?? null, critical: item.critical === true, ask: readAsk(item.ask),
      state: answered ? 'answered' : released ? 'released' : 'pending',
      ...(answered ? {decision: item.decision as 'approve' | 'deny', answeredBy: item.answeredBy!} : {}),
      ...(item.forTask ? {forTask: true} : {}),
      standing: model.claim(approvalKey(approval)).standing,
      answerable: !answered && !(item.critical && item.by === model.device),
    }
  }

  #attach(): void {
    const model = this.#options.work()
    if (model === this.#model) return
    this.#unsubscribe?.()
    this.#unsubscribe = null
    // The logs of the Space the requests were written to are gone: nobody can answer them here any more.
    for (const approval of [...this.#waiters.keys()]) this.#settle(approval, {decision: 'released'})
    this.#open.clear()
    this.#model = model
    this.#binding += 1
    if (model !== null) {
      this.#unsubscribe = model.subscribe(() => this.#changed())
      this.#changed()
    }
    this.#notify()
  }

  #changed(): void {
    const model = this.#model
    if (model === null) return
    for (const [key, item] of Object.entries(model.items)) {
      if (item.kind !== 'approval' || item.by !== model.device) continue
      const approval = key.slice('approval:'.length)
      if (item.state === 'pending') {
        this.#open.add(approval)
        continue
      }
      if (item.state !== 'answered' || !this.#open.has(approval)) continue
      this.#open.delete(approval)
      // Only an answer the hub handed back reaches here: the model applies confirmed ops alone.
      const outcome: ApprovalOutcome = {decision: item.decision as 'approve' | 'deny', forTask: item.forTask === true}
      if (this.#waiters.has(approval)) this.#settle(approval, outcome)
      else for (const listener of this.#late) listener(approval, outcome)
    }
    this.#notify()
  }

  #settle(approval: string, outcome: ApprovalOutcome): void {
    const waiter = this.#waiters.get(approval)
    if (waiter === undefined) return
    clearTimeout(waiter.timer)
    this.#waiters.delete(approval)
    waiter.resolve(outcome)
    this.#notify()
  }

  #notify(): void {
    this.#scheduleRelease()
    for (const listener of this.#listeners) listener()
  }

  #scheduleRelease(): void {
    if (this.#releaseTimer !== null) clearTimeout(this.#releaseTimer)
    this.#releaseTimer = null
    const model = this.#model
    if (model === null) return
    const now = (this.#options.now ?? Date.now)(), hold = this.#options.holdMs ?? APPROVAL_HOLD_MS
    let next = Infinity
    for (const item of Object.values(model.items)) {
      if (item.kind !== 'approval' || item.state !== 'pending' || item.by === model.device || item.asked === undefined) continue
      const at = Date.parse(item.asked) + hold
      if (at > now && at < next) next = at
    }
    if (next === Infinity) return
    this.#releaseTimer = setTimeout(() => {
      this.#releaseTimer = null
      this.#notify()
    }, Math.min(next - now, 2 ** 31 - 1))
    this.#releaseTimer.unref?.()
  }
}
