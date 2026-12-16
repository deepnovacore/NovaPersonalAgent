import {randomUUID} from 'node:crypto'
import {readFileSync, renameSync, writeFileSync} from 'node:fs'
import {approvalKey, TASK_STEP_MAX, taskKey, type WorkItem, type WorkModel} from '../ledger-v2/work-log.js'
import type {TaskMode} from './settings-sync.js'
import {APPROVAL_HOLD_MS, readAsk, type ApprovalAsk, type ApprovalOutcome, type SpaceApprovals} from './space-approvals.js'

// 15 §P4: tasks delegated between the Space's devices on the `work` log (16). The creator writes `task.create` naming
// an executor; the executor checks expiry, claims, and starts only once its claim reads back `won`; its result (or
// "result unknown") goes back on the log and, as an assistant message, into the conversation the task came from.
// Approvals needed inside the task go through SpaceApprovals (15 §P5, Q18). Mirrors clients/flutter/lib/sync/space_tasks.dart.

/** A queued task runs only within this window (15 §P4). */
export const TASK_EXPIRY_MS = 24 * 3_600_000
/** A task that waited longer than this asks once more before it starts (15 §P4, board A ①). */
export const TASK_RECONFIRM_MS = 3_600_000
const RESULT_TEXT_MAX = 8000

/** Q17: what the creator hands over; the executor does not re-plan it. `task`, `executor`, `expires` ride on the op. */
export interface TaskSpec {
  goal: string
  acceptance: string[]
  /** The card's one-line name. */
  title: string
  /** The conversation the result goes back to (14), and the message that asked for it. */
  conversation: string
  origin?: string
  /** When it was handed over (ISO): the hour after which it asks again counts from here. */
  created: string
  workspace?: {name: string}
}

const text = (v: unknown, max: number): string | undefined => typeof v === 'string' && v.trim() ? v.trim().slice(0, max) : undefined

/** The spec as this device trusts it; null for one that lacks the goal, the conversation or the time. */
export function readSpec(v: unknown): TaskSpec | null {
  const o = v !== null && typeof v === 'object' && !Array.isArray(v) ? v as Record<string, unknown> : {}
  const goal = text(o.goal, 4000), conversation = text(o.conversation, 128), created = text(o.created, 40)
  if (!goal || !conversation || !created || Number.isNaN(Date.parse(created))) return null
  const acceptance = Array.isArray(o.acceptance) ? o.acceptance.map(a => text(a, 500)).filter((a): a is string => !!a).slice(0, 16) : []
  const origin = text(o.origin, 128), workspace = text((o.workspace as Record<string, unknown> | undefined)?.name, 200)
  return {goal, acceptance, title: text(o.title, 120) ?? goal.slice(0, 40), conversation, ...(origin ? {origin} : {}), created, ...(workspace ? {workspace: {name: workspace}} : {})}
}

export interface TaskRunResult {status: 'done' | 'failed', text: string}

export interface TaskRunInput {
  task: string
  spec: TaskSpec
  /**
   * One step. Kept on this device only (the last few per task): the creator asks for them while its card is open
   * ("查看进展", board space-task-progress-1207); nothing of it goes to the log.
   */
  progress: (step: TaskStepInput) => void
  /** Aborts when the creator cancels, the Space's logs go away, or this process stops. */
  signal: AbortSignal
  /**
   * Asks the Space's devices to approve one operation of this task (Q16: an unattended device never approves its own
   * critical ones). Resolves true or false once answered; throws `ApprovalReleased` when nobody answered within the
   * hold, after which the run must stop and let its workspace go (Q18); a later approval runs the task again.
   */
  approve: (ask: ApprovalAsk, critical: boolean) => Promise<boolean>
  /**
   * Whether the Space's task mode is read-only right now (read per step). A runner that can confine a step at the OS
   * level may then run it without asking (a shell in a read-only sandbox); `approve` still refuses everything else.
   */
  readOnly?: () => boolean
}

/** How this device runs a delegated task: the desktop maps it to TaskService.delegate, the phone to a headless turn. */
export interface TaskExecutor {
  run(input: TaskRunInput): Promise<TaskRunResult>
}

export class ApprovalReleased extends Error {
  constructor(readonly approval: string) { super('approval_released') }
}

/**
 * The card a conversation shows (board A ①). `waiting`: not started, the executor has not come online; `confirm`: it
 * waited over an hour and asks once more (`confirm` is the approval to answer); `running`; then the outcome. A task
 * that finished `done` or `failed` is an ordinary result message, so the conversation shows no card for it.
 */
export type TaskCardState = 'waiting' | 'confirm' | 'running' | 'done' | 'failed' | 'unknown' | 'expired' | 'cancelled'

/** Steps an executor keeps per task for the creator's timeline, and how many tasks' worth it remembers. */
export const TASK_STEPS_KEEP = 40
const TASK_STEPS_TASKS = 64
/** The raw command or path behind a step, shown when the creator opens it. */
const TASK_STEP_DETAIL_MAX = 500
/** What the model said before a round of calls, carried on that round's first step. */
export const TASK_STEP_NARRATION_MAX = 2000

export type TaskStepStatus = 'running' | 'done' | 'failed'
/**
 * One step as the creator's timeline shows it. `text` is the one line every version reads ("运行命令：npm test");
 * since 12-10 an executor adds the tool, its status and its index in the run (a later report of the same index
 * replaces the earlier one), and the raw command or path as `detail`. Older steps carry `text` and `at` only.
 */
export interface TaskStep {text: string, at: string, tool?: string, status?: TaskStepStatus, index?: number, detail?: string, reason?: TaskStepReason, narration?: string}
/**
 * Why a step ended as it did (since 12-11): with `done`, a warning (it ran to its end and answered, but some of it
 * failed: `partial`, or `no_permission` when that was folders it may not read); with `failed`, the cause.
 */
export type TaskStepReason = 'partial' | 'no_permission' | 'timeout' | 'denied' | 'cancelled' | 'unknown' | 'error'
/** What an executor reports: a plain line (as before 12-10), or a structured step. */
export type TaskStepInput = string | {text: string, tool?: string, status?: TaskStepStatus, index?: number, detail?: string, reason?: TaskStepReason, narration?: string}
const STEP_STATUS = new Set<string>(['running', 'done', 'failed'])
const STEP_REASON = new Set<string>(['partial', 'no_permission', 'timeout', 'denied', 'cancelled', 'unknown', 'error'])
/** The structured fields of a step, kept only when well-formed. */
function stepFields(o: Record<string, unknown>): Omit<TaskStep, 'text' | 'at'> {
  const {tool, status, index, detail, reason, narration} = o
  return {
    ...(typeof tool === 'string' && tool ? {tool: tool.slice(0, 80)} : {}),
    ...(typeof status === 'string' && STEP_STATUS.has(status) ? {status: status as TaskStepStatus} : {}),
    ...(typeof index === 'number' && Number.isSafeInteger(index) && index >= 0 ? {index} : {}),
    ...(typeof detail === 'string' && detail ? {detail: detail.slice(0, TASK_STEP_DETAIL_MAX)} : {}),
    ...(typeof reason === 'string' && STEP_REASON.has(reason) ? {reason: reason as TaskStepReason} : {}),
    ...(typeof narration === 'string' && narration.trim() ? {narration: narration.trim().slice(0, TASK_STEP_NARRATION_MAX)} : {}),
  }
}
/** What the executor answers to `task.progress` (12 §7.1): its latest steps, oldest first. */
export interface TaskProgress {steps: TaskStep[]}
/**
 * A card's "查看进展" (board space-task-progress-1207 B ④⑤). `unsupported`: the executor runs a version from before
 * 2026-12-07 that has no `task.progress` call; its `steps` are the ones it still wrote to the log under the old rule
 * (16 `task.progress`), possibly none, and without a time when it sent none.
 */
export type ProgressAnswer = {ok: true, steps: TaskStep[]} | {error: 'not_found' | 'unreachable'} | {error: 'unsupported', steps: {text: string, at?: string}[]}
/** Asks a device of the Space (`space` call); resolves to its answer's `value`, or the `error` it or the hub gave. */
export type AskProgress = (executor: string, task: string) => Promise<{value?: unknown, error?: unknown}>

/** One step of a `task.progress` answer, as another device sent it; none when malformed. */
function readStep(e: unknown): TaskStep[] {
  if (e === null || typeof e !== 'object') return []
  const o = e as Record<string, unknown>, {text, at} = o
  return typeof text === 'string' && typeof at === 'string' ? [{text: text.slice(0, 200), at: at.slice(0, 40), ...stepFields(o)}] : []
}

export interface TaskCard {
  task: string
  /** The creating device. */
  by: string
  executor: string
  title: string
  conversation: string
  origin?: string
  state: TaskCardState
  created: string
  expires: string
  /** When the executor started (running). */
  since?: string
  cancelRequested: boolean
  confirm?: string
  text?: string
  mine: boolean
}

/** Result messages: one per task, with an id of its own, so a second delivery is ignored (14 §2: an id once). */
export const resultMessageId = (task: string): string => `task-result:${task}`.slice(0, 128)

export interface TaskResultMessage {id: string, conversation: string, text: string, task: string, status: string}

/** The result message's text (15 §P4: results and "result unknown" land in the conversation); null for none. A done task with an answer is just the answer. */
export function resultMessageText(spec: TaskSpec, status: string, reason: string | undefined, text: string | undefined, executor: string): string | null {
  const body = text?.trim() ?? ''
  if (reason === 'declined' || reason === 'cancelled') return null
  switch (status) {
    // The answer itself, when there is one (feedback 12-11); the task card already names the task and its device.
    case 'done': return body || `「${spec.title}」在${executor}上做完了。`
    case 'failed': return `「${spec.title}」在${executor}上没有做成。${body ? `\n\n${body}` : ''}`
    case 'unknown': return `「${spec.title}」结果未知：${executor}中途断开，不知道做到哪一步。做过的操作不会重放。`
    case 'expired': return `「${spec.title}」已过期：${executor} 24 小时内没有开始。`
    default: return null
  }
}

export interface SpaceTasksOptions {
  work: () => WorkModel | null
  watch: (listener: () => void) => () => void
  approvals: () => SpaceApprovals | undefined
  /** Runs tasks handed to this device; without one this device only creates and follows tasks. */
  executor?: TaskExecutor
  /** Whether this device may start a task now (the phone: only in the foreground). */
  canRun?: () => boolean
  /**
   * On the creating device: puts a finished task's result into the conversation it came from, as an assistant message
   * with `id` (skipping it when the conversation already holds that id). Called once per task: `delivered` remembers
   * which across restarts, so a result the person deleted does not come back.
   */
  deliver?: (message: TaskResultMessage) => void | Promise<void>
  delivered?: {has(task: string): boolean, add(task: string): void}
  /** Where this executor keeps its parked runs across restarts; in memory without one (tests). */
  parkedFile?: string
  /** Where this executor keeps its tasks' latest steps across restarts ("结果未知" still shows them); in memory without one. */
  stepsFile?: string
  /** A device's display name, for result messages. */
  name?: (device: string) => string
  now?: () => number
  /** The Space's task mode (`task.mode`), read at every step; `auto` without one. */
  mode?: () => TaskMode
}

interface Running {
  controller: AbortController
  allowAll: boolean
  /** Set once the run let go: later steps of it are dropped. */
  quiet?: boolean
}

function silence(running: Running): void { running.quiet = true }

const stamp = (ms: number): string => new Date(ms).toISOString()

export class SpaceTasks {
  readonly #options: SpaceTasksOptions
  readonly #listeners = new Set<() => void>()
  /** Tasks this process claimed and waits to read back, and the ones it runs. */
  readonly #claiming = new Set<string>()
  readonly #running = new Map<string, Running>()
  /**
   * Tasks parked on an approval nobody answered within the hold (Q18): the approval id. Parking is this executor's own
   * fact, so it is kept in `parkedFile`: after a restart an answer given meanwhile still reruns the task.
   */
  readonly #parked: ParkedTasks
  readonly #steps: TaskSteps
  /** Ops this process already wrote for a task (`expired`, `unknown`, a start question), so a re-drive does not repeat them. */
  readonly #written = new Set<string>()
  /** Tasks already handed over again from here ("换一台" on a running one, "重新做"): a second press makes no second copy. */
  readonly #handedOver = new Set<string>()
  readonly #delivering = new Set<string>()
  #model: WorkModel | null = null
  #unsubscribe: (() => void) | null = null
  #timer: ReturnType<typeof setTimeout> | null = null
  readonly #unwatch: () => void
  #disposed = false
  #driving = false
  #again = false

  constructor(options: SpaceTasksOptions) {
    this.#options = options
    this.#parked = new ParkedTasks(options.parkedFile)
    this.#steps = new TaskSteps(options.stepsFile)
    this.#unwatch = options.watch(() => this.#attach())
    this.#attach()
  }

  #now(): number { return (this.#options.now ?? Date.now)() }

  dispose(): void {
    this.#disposed = true
    this.#unwatch()
    if (this.#timer !== null) clearTimeout(this.#timer)
    this.#timer = null
    this.#stopAll()
    this.#steps.flush()
    this.#unsubscribe?.()
    this.#unsubscribe = null
    this.#model = null
  }

  /**
   * "查看进展" asked of this device (12 §7.1 `task.progress`): the latest steps of a task it runs or ran and that has
   * not finished with a result; null for any other task. A run that broke off ("结果未知") still answers after a restart.
   */
  progressOf(task: string): TaskProgress | null {
    const model = this.#model, item = model?.item(taskKey(task))
    if (!model || item?.kind !== 'task' || item.executor !== model.device) return null
    // A task that ended with a result still answers with its last steps while this device remembers them (the
    // creator's timeline reads them once more to fold them, feedback 12-10).
    if (item.state === 'finished' ? item.status !== 'unknown' && !this.#steps.has(task) : item.state !== 'running') return null
    return {steps: this.#steps.get(task)}
  }

  /** A card's "查看进展": this device's own steps, or the executor's, asked of it now with `ask`. */
  async progress(task: string, ask: AskProgress): Promise<ProgressAnswer> {
    const model = this.#model, item = model?.item(taskKey(task))
    if (!model || item?.kind !== 'task') return {error: 'not_found'}
    if (item.executor === model.device) {
      const local = this.progressOf(task)
      return local ? {ok: true, steps: local.steps} : {error: 'not_found'}
    }
    const answer = await ask(item.executor!, task).catch((): {value?: unknown, error?: unknown} => ({error: 'unreachable'}))
    if (answer.value === undefined) {
      if (answer.error === 'unknown_task') return {error: 'not_found'}
      // An executor from before the call existed answers it as unknown: reachable, but it will never say more, so the
      // card stops calling it "unreachable" and shows what the old rule still put on the log.
      if (answer.error === 'unknown_method') return {error: 'unsupported', steps: (this.#model?.item(taskKey(task))?.progress ?? []).map(p => ({...p}))}
      return {error: 'unreachable'}
    }
    const value = answer.value, steps: unknown = value !== null && typeof value === 'object' && 'steps' in value ? value.steps : undefined
    return {ok: true, steps: Array.isArray(steps) ? steps.flatMap(readStep).slice(-TASK_STEPS_KEEP) : []}
  }

  subscribe(listener: () => void): () => void {
    this.#listeners.add(listener)
    return () => this.#listeners.delete(listener)
  }

  /** Re-checks this device's duties, e.g. when the phone comes to the foreground. */
  poke(): void { this.#drive() }

  /** Hands a task to `executor`. Returns the task id; throws when there is no Space or the spec is unusable. */
  create(input: {goal: string, acceptance?: string[], title?: string, conversation: string, origin?: string, executor: string, workspace?: string | undefined}): string {
    const model = this.#model
    if (model === null) throw new Error('space_unavailable')
    const now = this.#now()
    const spec = readSpec({...input, created: stamp(now), ...(input.workspace ? {workspace: {name: input.workspace}} : {})})
    if (spec === null) throw new Error('invalid_task')
    const task = randomUUID()
    if (!model.write({type: 'task.create', task, executor: input.executor, spec, expires: stamp(now + TASK_EXPIRY_MS)})) throw new Error('invalid_task')
    return task
  }

  /** "换一台": a task not started moves; a running one is cancelled and handed over anew. Returns the task now holding it. */
  reassign(task: string, executor: string): string | null {
    const model = this.#model, item = model?.item(taskKey(task))
    if (!model || item?.kind !== 'task' || item.by !== model.device || item.executor === executor) return null
    if (item.state === 'open') return model.write({type: 'task.reassign', task, executor}) ? task : null
    if (item.state !== 'running' || item.cancelRequested || this.#handedOver.has(task)) return null
    const spec = readSpec(item.spec)
    if (spec === null) return null
    if (!model.write({type: 'task.cancel', task})) return null
    this.#handedOver.add(task)
    return this.create({...spec, workspace: spec.workspace?.name, executor})
  }

  /** The creator's cancel (16 §2): a waiting task ends; a running one is asked to stop. */
  cancel(task: string): boolean {
    const model = this.#model, item = model?.item(taskKey(task))
    if (!model || item?.kind !== 'task' || item.by !== model.device) return false
    return model.write({type: 'task.cancel', task})
  }

  /** "重新做" / "重新交代": the same spec as a new task, on `executor` or the same device. */
  redo(task: string, executor?: string): string | null {
    const item = this.#model?.item(taskKey(task)), spec = readSpec(item?.spec)
    if (item?.kind !== 'task' || spec === null || this.#handedOver.has(task)) return null
    this.#handedOver.add(task)
    try {
      return this.create({...spec, workspace: spec.workspace?.name, executor: executor ?? item.executor!})
    } catch (error) {
      this.#handedOver.delete(task)
      throw error
    }
  }

  /** "开始" / "不用了" on a task that waited over an hour: answers its start question. */
  confirm(task: string, start: boolean): boolean {
    const card = this.cards().find(c => c.task === task)
    const approvals = this.#options.approvals()
    if (card?.confirm === undefined || approvals === undefined) return false
    return 'ok' in approvals.answer(card.confirm, start ? 'approve' : 'deny')
  }

  /** Every task the log still holds, oldest hand-over first. */
  cards(): TaskCard[] {
    const model = this.#model
    if (model === null) return []
    const out: TaskCard[] = []
    for (const [key, item] of Object.entries(model.items)) {
      if (item.kind !== 'task' || !key.startsWith('task:')) continue
      const spec = readSpec(item.spec)
      if (spec === null) continue
      const task = key.slice('task:'.length)
      const confirm = item.state === 'open' ? this.#startQuestion(model, task, item.executor!) : undefined
      const reason = typeof item.result?.reason === 'string' ? item.result.reason : undefined
      const state: TaskCardState = item.state === 'cancelled' ? 'cancelled'
        : item.state === 'open' ? (confirm?.state === 'pending' ? 'confirm' : 'waiting')
        : item.state === 'running' ? 'running'
        : reason === 'declined' || reason === 'cancelled' ? 'cancelled'
        // Claimed only after it expired: shown as expired (重新交代).
        : reason === 'expired' ? 'expired' : (item.status as TaskCardState)
      const resultText = typeof item.result?.text === 'string' ? item.result.text : undefined
      out.push({
        task, by: item.by, executor: item.executor!, title: spec.title, conversation: spec.conversation, ...(spec.origin ? {origin: spec.origin} : {}),
        state, created: spec.created, expires: item.expires!, ...(item.since ? {since: item.since} : {}), cancelRequested: item.cancelRequested === true,
        ...(state === 'confirm' ? {confirm: confirm!.approval} : {}), ...(resultText ? {text: resultText} : {}), mine: item.by === model.device,
      })
    }
    return out.sort((a, b) => a.created.localeCompare(b.created))
  }

  /** The "still want it?" approval the executor asked for this task, if any: its own request tagged `start`. */
  #startQuestion(model: WorkModel, task: string, executor: string): {approval: string, state: string, decision?: string} | undefined {
    let found: {approval: string, state: string, decision?: string, asked: string} | undefined
    for (const [key, item] of Object.entries(model.items)) {
      if (item.kind !== 'approval' || item.task !== task || item.by !== executor || readAsk(item.ask).kind !== 'start') continue
      const asked = item.asked ?? ''
      if (found === undefined || asked > found.asked) found = {approval: key.slice('approval:'.length), state: item.state, ...(item.decision ? {decision: item.decision} : {}), asked}
    }
    return found
  }

  #attach(): void {
    const model = this.#options.work()
    if (model === this.#model) return
    this.#unsubscribe?.()
    this.#unsubscribe = null
    // The Space the runs belong to went away: they stop; nothing more can be written for them.
    this.#stopAll()
    this.#claiming.clear()
    // Switching Spaces drops the old one's parked runs; the first attach after a start keeps what was saved.
    if (this.#model !== null) this.#parked.clear()
    this.#written.clear()
    this.#model = model
    if (model !== null) this.#unsubscribe = model.subscribe(() => this.#drive())
    this.#drive()
  }

  #stopAll(): void {
    for (const running of this.#running.values()) {
      silence(running)
      running.controller.abort()
    }
    this.#running.clear()
  }

  #notify(): void {
    for (const listener of this.#listeners) listener()
  }

  /** Re-entrant calls (a write here notifies at once) run one more pass after the current one. */
  #drive(): void {
    if (this.#driving) {
      this.#again = true
      return
    }
    this.#driving = true
    try {
      let passes = 0
      do {
        this.#again = false
        this.#pass()
      } while (this.#again && ++passes < 8)
    } finally {
      this.#driving = false
    }
  }

  /** This device's executor duties, from the log alone, so a restart picks up where the log says. */
  #pass(): void {
    const model = this.#model
    if (this.#disposed) return
    if (this.#timer !== null) clearTimeout(this.#timer)
    this.#timer = null
    if (model !== null) this.#deliver(model)
    if (model === null || this.#options.executor === undefined) {
      this.#notify()
      return
    }
    const now = this.#now(), canRun = this.#options.canRun?.() ?? true
    let next = Infinity
    for (const [key, item] of Object.entries(model.items)) {
      if (item.kind !== 'task' || !key.startsWith('task:')) continue
      const task = key.slice('task:'.length)
      if (item.state === 'open' && item.executor === model.device) {
        if (this.#claiming.has(task)) continue
        const spec = readSpec(item.spec)
        const expires = Date.parse(item.expires ?? '')
        // Expiry is checked before claiming (16 §2); a device that may not run now can still say so.
        if (spec === null || !(now < expires)) {
          this.#once(model, task, 'expired', {type: 'task.result', task, status: 'expired', result: {reason: spec === null ? 'invalid' : 'expired'}})
          continue
        }
        if (!canRun) continue
        next = Math.min(next, expires)
        const waited = now - Date.parse(spec.created)
        if (waited >= TASK_RECONFIRM_MS) {
          const question = this.#startQuestion(model, task, model.device)
          if (question?.state === 'answered') {
            if (question.decision === 'approve') this.#claim(model, task)
            else this.#once(model, task, 'declined', {type: 'task.result', task, status: 'expired', result: {reason: 'declined'}})
          } else if (question === undefined) this.#askToStart(task, spec, waited)
          continue
        }
        next = Math.min(next, Date.parse(spec.created) + TASK_RECONFIRM_MS)
        this.#claim(model, task)
      } else if (item.state === 'open') {
        this.#claiming.delete(task)
      } else if (item.state === 'running' && item.claimer === model.device) {
        const running = this.#running.get(task)
        if (running !== undefined) {
          if (item.cancelRequested) running.controller.abort()
          continue
        }
        if (this.#claiming.delete(task) && model.claim(key).standing === 'won') {
          // The claim may come back late (offline meanwhile): expiry again.
          // `expired` is only for a task not started (16 §2).
          if (!(now < Date.parse(item.expires ?? ''))) this.#finish(model, task, {status: 'failed', text: '24 小时内没有开始。'}, 'expired')
          else this.#start(model, task, item)
          continue
        }
        this.#resume(model, task, item)
      } else {
        this.#claiming.delete(task)
        const running = this.#running.get(task)
        if (running !== undefined) running.controller.abort()
      }
    }
    if (next !== Infinity) {
      this.#timer = setTimeout(() => this.#drive(), Math.max(0, Math.min(next - now + 50, 2 ** 31 - 1)))
      this.#timer.unref?.()
    }
    this.#notify()
  }

  #claim(model: WorkModel, task: string): void {
    // One task at a time: the executor runs one (a Build, the chat's agent).
    if (this.#claiming.size > 0 || this.#running.size > 0) return
    this.#claiming.add(task)
    if (!model.write({type: 'task.claim', task})) this.#claiming.delete(task)
  }

  #once(model: WorkModel, task: string, what: string, op: Record<string, unknown>): boolean {
    const mark = `${task}|${what}`
    if (this.#written.has(mark)) return false
    this.#written.add(mark)
    return model.write(op)
  }

  #askToStart(task: string, spec: TaskSpec, waited: number): void {
    const approvals = this.#options.approvals()
    const mark = `${task}|start`
    if (approvals === undefined || this.#written.has(mark)) return
    this.#written.add(mark)
    const hours = Math.max(1, Math.round(waited / 3_600_000))
    try {
      // The answer arrives as a log change; the waiter's promise is not needed.
      void approvals.request({task, critical: false, ask: {summary: '开始做', title: spec.title, detail: `这个任务排了 ${hours} 小时，还要做吗？`, kind: 'start'}}).outcome.catch(() => { /* the answer arrives as a log change */ })
    } catch {
      this.#written.delete(mark)
    }
  }

  /**
   * A running task this process is not running: it restarted, or the run was parked on an approval. Parked on one
   * still unanswered, it waits; approved later, it runs again from the start (Q18); otherwise the run broke off and
   * its outcome is unknown, never replayed (D12).
   */
  #resume(model: WorkModel, task: string, item: WorkItem): void {
    // Its result is written and waits to be read back: nothing to resume.
    if (this.#written.has(`${task}|result`)) return
    const latest = this.#latestApproval(model, task)
    // After a restart, a question still inside its hold belonged to a run that broke off mid-way: unknown, never
    // rerun (D12). Only a question past its hold parked the run (Q18).
    const hold = this.#options.approvals()?.holdMs ?? APPROVAL_HOLD_MS
    const heldOn = latest?.state === 'pending' && this.#now() >= Date.parse(latest.asked) + hold
    const parked = this.#parked.get(task) ?? (heldOn ? latest.approval : undefined)
    if (parked !== undefined && item.cancelRequested) {
      // Cancelled while parked: no run to stop, so say it ended.
      this.#finish(model, task, {status: 'failed', text: ''}, 'cancelled')
      return
    }
    if (parked !== undefined) {
      const answer = model.item(approvalKey(parked))
      if (answer?.state === 'pending') {
        this.#parked.set(task, parked)
        return
      }
      this.#parked.delete(task)
      if (answer?.state === 'answered' && answer.decision === 'approve') {
        if ((this.#options.canRun?.() ?? true) && this.#running.size === 0 && this.#claiming.size === 0) this.#start(model, task, item, answer.forTask === true)
        else this.#parked.set(task, parked)
        return
      }
      this.#finish(model, task, {status: 'failed', text: '没有得到允许，任务没有继续。'}, 'denied')
      return
    }
    this.#finish(model, task, {status: 'unknown', text: ''}, 'interrupted')
  }

  #latestApproval(model: WorkModel, task: string): {approval: string, state: string, asked: string} | undefined {
    let found: {approval: string, state: string, asked: string} | undefined
    for (const [key, item] of Object.entries(model.items)) {
      if (item.kind !== 'approval' || item.task !== task || item.by !== model.device || readAsk(item.ask).kind === 'start') continue
      const asked = item.asked ?? ''
      if (found === undefined || asked > found.asked) found = {approval: key.slice('approval:'.length), state: item.state, asked}
    }
    return found
  }

  #start(model: WorkModel, task: string, item: WorkItem, allowAll = false): void {
    const spec = readSpec(item.spec), executor = this.#options.executor
    if (spec === null || executor === undefined) return
    const controller = new AbortController(), running: Running = {controller, allowAll}
    this.#running.set(task, running)
    if (item.cancelRequested) controller.abort()
    const approve = async (ask: ApprovalAsk, critical: boolean): Promise<boolean> => {
      // Board task-permission-1209, read per step so a change reaches a running task. `auto`: only a critical step
      // asks (deleting, sudo, rewriting git history, a write that always confirms). `confirm`: every step asks, and
      // "这个任务里都允许" covers the later ordinary ones. `read_only`: nothing changes, so nothing is asked.
      const mode = this.#options.mode?.() ?? 'auto'
      if (mode === 'read_only') return false
      if (!critical && (mode === 'auto' || running.allowAll)) return true
      const approvals = this.#options.approvals()
      if (approvals === undefined) throw new ApprovalReleased('')
      const {approval, outcome} = approvals.request({task, critical, ask})
      const answer: ApprovalOutcome = await outcome
      if (answer.decision === 'released') {
        silence(running)
        this.#parked.set(task, approval)
        throw new ApprovalReleased(approval)
      }
      if (answer.decision === 'approve' && answer.forTask) running.allowAll = true
      // Switched to read-only while the card waited: the old card no longer lets anything change.
      if ((this.#options.mode?.() ?? 'auto') === 'read_only') return false
      return answer.decision === 'approve'
    }
    const progress = (input: TaskStepInput) => {
      const raw = typeof input === 'string' ? {text: input} : input
      const step = String(raw.text).replace(/\s+/gu, ' ').trim().slice(0, TASK_STEP_MAX)
      if (!step || running.quiet || this.#running.get(task) !== running) return
      this.#steps.add(task, {text: step, at: stamp(Date.now()), ...(typeof input === 'string' ? {} : stepFields(input))})
    }
    void (async () => {
      let result: TaskRunResult
      try {
        result = await executor.run({task, spec, signal: controller.signal, approve, progress, readOnly: () => (this.#options.mode?.() ?? 'auto') === 'read_only'})
      } catch (error) {
        result = {status: 'failed', text: error instanceof Error ? error.message : String(error)}
        if (error instanceof ApprovalReleased) {
          // Q18: the workspace is let go; the card stays, and a later approval runs the task again.
          silence(running)
          if (this.#running.get(task) === running) this.#running.delete(task)
          this.#drive()
          return
        }
      }
      silence(running)
      if (this.#running.get(task) !== running) return
      this.#running.delete(task)
      const now = this.#model?.item(taskKey(task))
      if (this.#model !== model || now?.state !== 'running') return
      if (controller.signal.aborted && now.cancelRequested) this.#finish(model, task, {status: 'failed', text: ''}, 'cancelled')
      else if (controller.signal.aborted) return
      else this.#finish(model, task, result)
      this.#drive()
    })()
  }

  #finish(model: WorkModel, task: string, result: TaskRunResult | {status: 'unknown', text: string}, reason?: string): void {
    this.#parked.delete(task)
    // The steps stay (the latest TASK_STEPS_TASKS tasks' worth): the creator reads them once more when it ends.
    const body = result.text.slice(0, RESULT_TEXT_MAX)
    this.#once(model, task, 'result', {type: 'task.result', task, status: result.status, result: {...(body ? {text: body} : {}), ...(reason ? {reason} : {})}})
  }

  /** The creator's side: each of its tasks that finished, once, into the conversation it came from. */
  #deliver(model: WorkModel): void {
    const deliver = this.#options.deliver, delivered = this.#options.delivered
    if (deliver === undefined || delivered === undefined) return
    for (const [key, item] of Object.entries(model.items)) {
      if (item.kind !== 'task' || item.by !== model.device || item.state !== 'finished' || !key.startsWith('task:')) continue
      const task = key.slice('task:'.length)
      if (delivered.has(task) || this.#delivering.has(task)) continue
      const spec = readSpec(item.spec)
      const reason = typeof item.result?.reason === 'string' ? item.result.reason : undefined
      const body = typeof item.result?.text === 'string' ? item.result.text : undefined
      const text = spec === null ? null : resultMessageText(spec, item.status ?? '', reason, body, this.#options.name?.(item.executor!) ?? item.executor!)
      if (spec === null || text === null) {
        delivered.add(task)
        continue
      }
      // Recorded once the message is in; a failed write is tried again on a later pass (its id keeps the
      // conversation from holding two).
      this.#delivering.add(task)
      void (async () => deliver({id: resultMessageId(task), conversation: spec.conversation, text, task, status: item.status!}))()
        // Still the same Space: `delivered` belongs to the bound one.
        .then(() => { this.#delivering.delete(task); if (this.#model === model) delivered.add(task) }, () => { this.#delivering.delete(task) })
    }
  }

  /** On shutdown the running tasks broke off: say so now rather than on the next start. */
  interrupt(): void {
    const model = this.#model
    if (model === null) return
    for (const task of [...this.#running.keys()]) {
      const item = model.item(taskKey(task))
      const running = this.#running.get(task)!
      silence(running)
      running.controller.abort()
      this.#running.delete(task)
      if (item?.state === 'running' && item.claimer === model.device) this.#finish(model, task, {status: 'unknown', text: ''}, 'interrupted')
    }
  }
}

/** Task → parked approval, written through to `path` when there is one. */
/** This executor's latest steps per task, saved a moment after they change (a crash loses at most that moment). */
class TaskSteps {
  readonly #map = new Map<string, TaskStep[]>()
  #timer: ReturnType<typeof setTimeout> | null = null
  constructor(private readonly path?: string) {
    if (path === undefined) return
    try {
      const saved = JSON.parse(readFileSync(path, 'utf8')) as unknown
      if (saved !== null && typeof saved === 'object' && !Array.isArray(saved)) {
        for (const [task, steps] of Object.entries(saved).slice(-TASK_STEPS_TASKS)) {
          if (!Array.isArray(steps)) continue
          const read = (steps as unknown[]).flatMap(readStep)
          if (read.length) this.#map.set(task, read.slice(-TASK_STEPS_KEEP))
        }
      }
    } catch { /* none yet */ }
  }
  get(task: string): TaskStep[] { return [...(this.#map.get(task) ?? [])] }
  has(task: string): boolean { return this.#map.has(task) }
  add(task: string, step: TaskStep): void {
    const steps = this.#map.get(task) ?? []
    // A later report of the same step (its status) replaces it in place and keeps when it started.
    const same = step.index === undefined ? -1 : steps.findIndex(s => s.index === step.index)
    if (same < 0 && step.index === undefined && steps.at(-1)?.index === undefined && steps.at(-1)?.text === step.text) return
    const next = same < 0 ? [...steps, step] : steps.map((s, i) => i === same ? {...(s.narration ? {narration: s.narration} : {}), ...step, at: s.at} : s)
    // Most recent task last, so the oldest is dropped first.
    this.#map.delete(task)
    this.#map.set(task, next.slice(-TASK_STEPS_KEEP))
    while (this.#map.size > TASK_STEPS_TASKS) this.#map.delete(this.#map.keys().next().value!)
    this.#later()
  }
  delete(task: string): void { if (this.#map.delete(task)) this.#later() }
  #later(): void {
    if (this.path === undefined || this.#timer !== null) return
    this.#timer = setTimeout(() => this.flush(), 2_000)
    this.#timer.unref?.()
  }
  flush(): void {
    if (this.#timer !== null) clearTimeout(this.#timer)
    this.#timer = null
    if (this.path === undefined) return
    try {
      writeFileSync(this.path + '.tmp', JSON.stringify(Object.fromEntries(this.#map)))
      renameSync(this.path + '.tmp', this.path)
    } catch { /* kept in memory */ }
  }
}

class ParkedTasks {
  readonly #map = new Map<string, string>()
  constructor(private readonly path?: string) {
    if (path === undefined) return
    try {
      const saved = JSON.parse(readFileSync(path, 'utf8')) as unknown
      if (saved !== null && typeof saved === 'object' && !Array.isArray(saved)) {
        for (const [task, approval] of Object.entries(saved).slice(0, 256)) if (typeof approval === 'string') this.#map.set(task, approval)
      }
    } catch { /* none yet */ }
  }
  get(task: string): string | undefined { return this.#map.get(task) }
  set(task: string, approval: string): void { if (this.#map.get(task) !== approval) { this.#map.set(task, approval); this.#save() } }
  delete(task: string): void { if (this.#map.delete(task)) this.#save() }
  clear(): void { if (this.#map.size) { this.#map.clear(); this.#save() } }
  #save(): void {
    if (this.path === undefined) return
    try {
      writeFileSync(this.path + '.tmp', JSON.stringify(Object.fromEntries(this.#map)))
      renameSync(this.path + '.tmp', this.path)
    } catch { /* kept in memory; a restart then treats a parked run as broken off */ }
  }
}

/** `delivered` kept in a small file: the last 2000 task ids (more than the log keeps finished, 16 §4). */
export function fileDeliveredSet(path: string): {has(task: string): boolean, add(task: string): void} {
  let ids: string[] = []
  try {
    const saved = JSON.parse(readFileSync(path, 'utf8')) as unknown
    if (Array.isArray(saved)) ids = saved.filter((v): v is string => typeof v === 'string')
  } catch { /* none yet */ }
  const set = new Set(ids)
  return {
    has: task => set.has(task),
    add: task => {
      if (set.has(task)) return
      set.add(task)
      ids.push(task)
      if (ids.length > 2000) for (const old of ids.splice(0, ids.length - 2000)) set.delete(old)
      try {
        writeFileSync(path + '.tmp', JSON.stringify(ids))
        renameSync(path + '.tmp', path)
      } catch { /* a result may be delivered again after a restart; its id keeps the conversation from holding two */ }
    },
  }
}
