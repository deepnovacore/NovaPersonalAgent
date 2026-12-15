import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtempSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {OpLog, type OpLogFile} from '../src/ledger-v2/op-log.js'
import {WorkModel, taskKey} from '../src/ledger-v2/work-log.js'
import {SpaceApprovals} from '../src/personal-agent/space-approvals.js'
import {ApprovalReleased, SpaceTasks, TASK_EXPIRY_MS, TASK_RECONFIRM_MS, resultMessageId, type TaskExecutor, type TaskResultMessage, type TaskRunInput, type TaskRunResult} from '../src/personal-agent/space-tasks.js'
import type {TaskMode} from '../src/personal-agent/settings-sync.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'

// 15 §P4 on the desktop runtime: delegated tasks between devices on the work log, over the in-process hub.

class FakeExecutor implements TaskExecutor {
  runs: Array<{input: TaskRunInput, finish: (r: TaskRunResult) => void, fail: (e: unknown) => void}> = []
  onRun: ((input: TaskRunInput) => void) | null = null
  run(input: TaskRunInput): Promise<TaskRunResult> {
    this.onRun?.(input)
    return new Promise((resolve, reject) => {
      this.runs.push({input, finish: resolve, fail: reject})
      input.signal.addEventListener('abort', () => reject(new Error('aborted')), {once: true})
    })
  }
}

const names: Record<string, string> = {mac: 'MacBook Pro', phone: 'iPhone', pad: 'iPad'}

/** The hold's timer is unref'd; keep the loop alive while a test waits for it. */
async function keepAlive<T>(wait: Promise<T>): Promise<T> {
  const timer = setInterval(() => {}, 10)
  try { return await wait } finally { clearInterval(timer) }
}

function device(hub: FakeHub, keys: Keyring, name: string, options: {executor?: boolean, clock?: {now: number}, file?: OpLogFile, holdMs?: number, failDeliver?: number, stepsFile?: string, parkedFile?: string, mode?: {value: TaskMode}} = {}) {
  let model: WorkModel | null = new WorkModel(name, options.file?.model ?? null)
  const log = OpLog.open({name: 'work', space: hub.space, model, file: options.file ? {...options.file} : null, options: {identity: new FakeIdentity(name, keys), save: () => {}, maxEntryBytes: hub.maxEntryBytes}})
  const watchers = new Set<() => void>()
  const watch = (l: () => void) => { watchers.add(l); return () => watchers.delete(l) }
  const now = options.clock ? () => options.clock!.now : Date.now
  const approvals = new SpaceApprovals({work: () => model, watch, now, ...(options.holdMs ? {holdMs: options.holdMs} : {})})
  const executor = options.executor ? new FakeExecutor() : undefined
  const delivered = new Set<string>(), messages: TaskResultMessage[] = []
  let canRun = true, failures = options.failDeliver ?? 0
  const tasks = new SpaceTasks({work: () => model, watch, approvals: () => approvals, ...(executor ? {executor} : {}), canRun: () => canRun, now, ...(options.stepsFile !== undefined ? {stepsFile: options.stepsFile} : {}), ...(options.parkedFile ? {parkedFile: options.parkedFile} : {}),
    ...(options.mode ? {mode: () => options.mode!.value} : {}),
    deliver: m => { if (failures > 0) { failures--; throw new Error('disk_full') } messages.push(m) }, delivered: {has: t => delivered.has(t), add: t => { delivered.add(t) }}, name: d => names[d] ?? d})
  return {
    tasks, approvals, executor, messages, get model() { return model! }, get file() { return structuredClone(log.file) },
    round: () => log.sync(hub.as(name)),
    set canRun(v: boolean) { canRun = v; tasks.poke() },
    close() { model = null; for (const l of watchers) l() },
  }
}

const tick = () => new Promise(r => setImmediate(r))
const spec = {goal: '把 nova-site 的依赖升到最新，跑一遍测试', acceptance: ['测试通过'], title: '升级 nova-site 依赖', conversation: 'chat:main', origin: 'm1'}

test('the executor starts only after its claim reads back; the creator puts the result into the conversation once', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true})
  const task = phone.tasks.create({...spec, executor: 'mac'})
  assert.equal(phone.tasks.cards()[0], undefined, 'nothing formal before the hub has it')
  await phone.round()
  assert.equal(phone.tasks.cards()[0]?.state, 'waiting')
  // The run starts only with the claim read back as won.
  const standings: unknown[] = []
  mac.executor!.onRun = input => standings.push(mac.model.claim(taskKey(input.task)).standing)
  hub.dropAck.add('mac')
  await mac.round().catch(() => {})
  hub.dropAck.delete('mac')
  assert.equal(mac.executor!.runs.length, 0, 'claimed, not yet read back')
  await mac.round()
  await mac.round()
  assert.equal(mac.executor!.runs.length, 1)
  assert.deepEqual(standings, ['won'])
  assert.equal(mac.executor!.runs[0]!.input.spec.goal, spec.goal)
  await phone.round()
  const running = phone.tasks.cards()[0]!
  assert.equal(running.state, 'running')
  assert.ok(running.since)

  mac.executor!.runs[0]!.finish({status: 'done', text: '依赖已升级，42 个测试全部通过。'})
  await tick()
  await mac.round()
  assert.deepEqual(mac.messages, [], 'only the creator writes into the conversation')
  await phone.round()
  assert.equal(phone.tasks.cards()[0]?.state, 'done')
  assert.equal(phone.messages.length, 1)
  assert.deepEqual({...phone.messages[0]!, text: undefined}, {id: resultMessageId(task), conversation: 'chat:main', task, status: 'done', text: undefined})
  assert.equal(phone.messages[0]!.text, '依赖已升级，42 个测试全部通过。', 'just the answer (feedback 12-11)')
  phone.tasks.poke()
  assert.equal(phone.messages.length, 1, 'delivered once')
})

test('an offline executor queues the task and runs it when it comes online; an expired task never runs', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring(), clock = {now: Date.parse('2026-12-04T08:00:00.000Z')}
  const phone = device(hub, keys, 'phone', {clock})
  const fresh = phone.tasks.create({...spec, executor: 'mac'})
  const stale = phone.tasks.create({...spec, title: '整理本周周报', executor: 'mac'})
  await phone.round()
  // The stale one is checked against its expiry before claiming.
  const stalePast = phone.model.item(taskKey(stale))!
  assert.equal(Date.parse(stalePast.expires!) - clock.now, TASK_EXPIRY_MS)
  const macClock = {now: Date.parse(stalePast.expires!) + 1}
  const mac = device(hub, keys, 'mac', {executor: true, clock: macClock})
  await mac.round()
  await mac.round()
  assert.equal(mac.executor!.runs.length, 0, 'both are past their expiry on the mac clock')
  await phone.round()
  const cards = Object.fromEntries(phone.tasks.cards().map(c => [c.task, c.state]))
  assert.deepEqual(cards, {[fresh]: 'expired', [stale]: 'expired'})
  assert.equal(phone.messages.length, 2)
  assert.match(phone.messages[0]!.text, /已过期/u)

  // A fresh task, picked up when the mac comes online in time.
  mac.canRun = false
  clock.now += 10 * 60_000
  const later = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await mac.round()
  macClock.now = clock.now + 10 * 60_000
  mac.canRun = true
  await mac.round()
  await mac.round()
  assert.equal(mac.executor!.runs.length, 1)
  assert.equal(mac.executor!.runs[0]!.input.task, later)
})

test('a task that waited over an hour asks once more; "开始" starts it, "不用了" ends it without a result message', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring(), clock = {now: Date.parse('2026-12-04T08:00:00.000Z')}
  const phone = device(hub, keys, 'phone', {clock})
  const yes = phone.tasks.create({...spec, executor: 'mac'})
  const no = phone.tasks.create({...spec, title: '整理本周周报', executor: 'mac'})
  await phone.round()
  clock.now += 3 * TASK_RECONFIRM_MS
  const mac = device(hub, keys, 'mac', {executor: true, clock})
  await mac.round()
  await mac.round()
  assert.equal(mac.executor!.runs.length, 0)
  await phone.round()
  const asking = phone.tasks.cards()
  assert.deepEqual(asking.map(c => c.state), ['confirm', 'confirm'])
  // The question is the task card's, not an approval card's.
  assert.equal(phone.approvals.cards().every(c => c.ask.kind === 'start'), true)
  assert.match(phone.approvals.cards()[0]!.ask.detail!, /排了 3 小时/u)
  assert.equal(phone.tasks.confirm(yes, true), true)
  assert.equal(phone.tasks.confirm(no, false), true)
  await phone.round()
  await mac.round()
  await mac.round()
  assert.equal(mac.executor!.runs.length, 1)
  assert.equal(mac.executor!.runs[0]!.input.task, yes)
  await phone.round()
  assert.equal(phone.tasks.cards().find(c => c.task === no)?.state, 'cancelled')
  assert.equal(phone.messages.length, 0)
})

test('cancel: a waiting task ends at once; a running one is stopped by its executor', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true})
  mac.canRun = false
  const waiting = phone.tasks.create({...spec, executor: 'mac'}), running = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  assert.equal(phone.tasks.cancel(waiting), true)
  await phone.round()
  mac.canRun = true
  await mac.round()
  await mac.round()
  assert.deepEqual(mac.executor!.runs.map(r => r.input.task), [running])
  assert.equal(mac.tasks.cancel(running), false, 'only the creator cancels')
  await phone.round()
  phone.tasks.cancel(running)
  await phone.round()
  await mac.round()
  assert.equal(mac.executor!.runs[0]!.input.signal.aborted, true)
  await tick()
  await mac.round()
  await phone.round()
  const states = Object.fromEntries(phone.tasks.cards().map(c => [c.task, c.state]))
  assert.deepEqual(states, {[waiting]: 'cancelled', [running]: 'cancelled'})
  assert.equal(phone.messages.length, 0)
})

test('"换一台": a waiting task moves; a running one is cancelled and handed over anew', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true}), pad = device(hub, keys, 'pad', {executor: true})
  mac.canRun = false
  const task = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  assert.equal(phone.tasks.reassign(task, 'pad'), task)
  await phone.round()
  mac.canRun = true
  await mac.round()
  await pad.round()
  await pad.round()
  await mac.round()
  assert.equal(mac.executor!.runs.length, 0)
  assert.equal(pad.executor!.runs.length, 1)
  await phone.round()
  const moved = phone.tasks.reassign(task, 'mac')
  assert.ok(moved && moved !== task)
  await phone.round()
  await pad.round()
  await mac.round()
  await mac.round()
  assert.equal(pad.executor!.runs[0]!.input.signal.aborted, true)
  assert.deepEqual(mac.executor!.runs.map(r => r.input.task), [moved])
})

test('a task never asks for an ordinary step; a critical one goes to every device; a released one parks and reruns', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true, holdMs: 50})
  phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await mac.round()
  await mac.round()
  const run = mac.executor!.runs[0]!
  // Decided 12-09: ordinary steps (python -c included) just run, no card anywhere.
  assert.equal(await run.input.approve({summary: '运行命令', detail: 'python3 -c "import json"'}, false), true)
  assert.equal(await run.input.approve({summary: '运行命令', detail: 'npm test'}, false), true)
  await mac.round()
  await phone.round()
  assert.equal(phone.approvals.cards().length, 0, 'no card for an ordinary step')

  // A critical one still asks, and nobody answers within the hold: the run lets go.
  const critical = run.input.approve({summary: '删除 12 个文件'}, true)
  await mac.round()
  await keepAlive(assert.rejects(critical, /approval_released/u))
  // The executor stops and passes the release on (Q18).
  run.fail(new ApprovalReleased('a'))
  await tick()
  await phone.round()
  assert.equal(phone.tasks.cards()[0]?.state, 'running', 'still claimed while it waits for the answer')
  const released = phone.approvals.cards().find(c => c.critical)!
  assert.equal(phone.approvals.answer(released.approval, 'approve').hasOwnProperty('ok'), true)
  await phone.round()
  await mac.round()
  assert.equal(mac.executor!.runs.length, 2, 'approved later: the task runs again from the start')
})

test('task mode: auto asks for nothing ordinary; confirm asks and "这个任务里都允许" covers the rest; read_only refuses without a card', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring(), mode = {value: 'auto' as TaskMode}
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true, mode})
  phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await mac.round()
  await mac.round()
  const run = mac.executor!.runs[0]!
  assert.equal(await run.input.approve({summary: '运行命令', detail: 'npm test'}, false), true)
  await mac.round()
  await phone.round()
  assert.equal(phone.approvals.cards().length, 0, 'auto: no card')

  // Changed mid-run: the next step reads it.
  mode.value = 'confirm'
  const first = run.input.approve({summary: '运行命令', detail: 'npm install -D vitest@3'}, false)
  await mac.round()
  await phone.round()
  const [card] = phone.approvals.cards()
  assert.equal(card?.critical, false)
  assert.deepEqual(phone.approvals.answer(card!.approval, 'approve', {forTask: true}), {ok: true})
  await phone.round()
  await mac.round()
  assert.equal(await first, true)
  assert.equal(await run.input.approve({summary: '运行命令', detail: 'npm test'}, false), true, 'covered by forTask')
  await mac.round()
  await phone.round()
  assert.equal(phone.approvals.cards().length, 1, 'no second card')

  assert.equal(run.input.readOnly?.(), false)
  mode.value = 'read_only'
  // The runner learns it per step, so a shell can run in a read-only sandbox instead of being refused.
  assert.equal(run.input.readOnly?.(), true)
  assert.equal(await run.input.approve({summary: '运行命令', detail: 'npm test'}, false), false)
  assert.equal(await run.input.approve({summary: '删除 12 个文件'}, true), false)
  await mac.round()
  await phone.round()
  assert.equal(phone.approvals.cards().length, 1, 'read_only: no card')
})

test('an executor that restarted mid-run reports "result unknown" and never replays', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true})
  phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await mac.round()
  await mac.round()
  assert.equal(mac.executor!.runs.length, 1)
  // The process dies: a new one opens the same log state.
  const file = mac.file
  mac.close()
  const again = device(hub, keys, 'mac', {executor: true, file})
  await again.round()
  await again.round()
  assert.equal(again.executor!.runs.length, 0)
  await phone.round()
  assert.equal(phone.tasks.cards()[0]?.state, 'unknown')
  assert.match(phone.messages[0]!.text, /结果未知：MacBook Pro中途断开/u)
  // "重新做": the same spec as a new task.
  const redo = phone.tasks.redo(phone.tasks.cards()[0]!.task)
  await phone.round()
  await again.round()
  await again.round()
  assert.deepEqual(again.executor!.runs.map(r => r.input.task), [redo])
})

class FakeBuildHost {
  builds = new Map<string, {active: boolean, status: string, reply: string, approve: (ask: {summary: string, detail?: string}, critical: boolean) => Promise<boolean>, progress?: ((step: string) => void) | undefined}>()
  listeners = new Set<() => void>()
  stopped: string[] = []
  ended: string[] = []
  begun: Array<{id: string, title: string, text: string}> = []
  async beginSpaceBuild(input: {id: string, title: string, text: string, approve: (ask: {summary: string, detail?: string}, critical: boolean) => Promise<boolean>, progress?: ((step: string) => void) | undefined}) {
    this.begun.push(input)
    this.builds.set(input.id, {active: true, status: 'running', reply: '', approve: input.approve, progress: input.progress})
  }
  spaceBuildView(id: string) { const b = this.builds.get(id); return b ? {active: b.active, status: b.status, reason: null, reply: b.reply} : null }
  endSpaceBuild(id: string) { this.ended.push(id) }
  async stopLocalBuild(id: string) { this.stopped.push(id); this.set(id, {active: false, status: 'paused'}) }
  activeLocalBuild() { return [...this.builds.values()].find(b => b.active) }
  subscribe(l: () => void) { this.listeners.add(l); return () => this.listeners.delete(l) }
  set(id: string, patch: Partial<{active: boolean, status: string, reply: string}>) { Object.assign(this.builds.get(id)!, patch); for (const l of [...this.listeners]) l() }
}

test('the desktop runs a delegated task as a Build: its reply is the result; approvals go out; a stop stops the Build', async () => {
  const {BuildTaskExecutor, buildPrompt} = await import('../src/personal-agent/space-task-executor.js')
  const host = new FakeBuildHost(), executor = new BuildTaskExecutor(host)
  const full = {...spec, created: new Date().toISOString()}
  assert.match(buildPrompt(full), /验收标准：\n- 测试通过[\s\S]*不要重新规划/u)
  assert.match(buildPrompt(full), /直接交付用户要的成果本身[\s\S]*不写过程、核对步骤或执行日志/u)
  const asked: unknown[] = [], steps: unknown[] = []
  const done = executor.run({task: 't1', spec: full, signal: new AbortController().signal, progress: step => steps.push(step), approve: async (ask, critical) => { asked.push([ask, critical]); return true }})
  await tick()
  assert.equal(executor.canRun(), false, 'one Build at a time')
  const [id] = [...host.builds.keys()]
  assert.equal(await host.builds.get(id!)!.approve({summary: '运行命令', detail: 'npm test'}, false), true)
  assert.deepEqual(asked, [[{summary: '运行命令', detail: 'npm test'}, false]])
  host.builds.get(id!)!.progress?.('运行命令：npm test')
  assert.deepEqual(steps, ['运行命令：npm test'], 'the Build\'s steps reach the task')
  host.set(id!, {active: false, status: 'finished', reply: '42 个测试通过'})
  assert.deepEqual(await done, {status: 'done', text: '42 个测试通过'})
  assert.deepEqual(host.ended, [id])

  // Nobody answered within the hold: the Build stops and the run reports the release.
  const parked = executor.run({task: 't2', spec: full, signal: new AbortController().signal, progress: () => {}, approve: async () => { throw new ApprovalReleased('a1') }})
  await tick()
  const second = [...host.builds.keys()][1]!
  assert.equal(await host.builds.get(second)!.approve({summary: '删除 12 个文件'}, true), false)
  await assert.rejects(parked, /approval_released/u)
  assert.deepEqual(host.stopped, [second])

  // The creator cancels: the Build is stopped.
  const controller = new AbortController()
  const cancelled = executor.run({task: 't3', spec: full, signal: controller.signal, progress: () => {}, approve: async () => true})
  await tick()
  controller.abort()
  await assert.rejects(cancelled, /aborted/u)
  assert.equal(host.stopped.length, 2)
})

test('an approval released while the Build is still being admitted stops the Build at once', async () => {
  const {BuildTaskExecutor} = await import('../src/personal-agent/space-task-executor.js')
  const host = new FakeBuildHost(), executor = new BuildTaskExecutor(host)
  // The Build asks before beginSpaceBuild has returned.
  let denied: boolean | undefined
  host.beginSpaceBuild = async input => {
    host.builds.set(input.id, {active: true, status: 'running', reply: '', approve: input.approve})
    denied = await input.approve({summary: '运行命令'}, false)
    assert.deepEqual(host.stopped, [input.id], 'stopped before the denial reaches the Build')
  }
  const run = executor.run({task: 't1', spec: {...spec, created: new Date().toISOString()}, signal: new AbortController().signal, progress: () => {}, approve: async () => { throw new ApprovalReleased('a1') }})
  await assert.rejects(run, /approval_released/u)
  assert.equal(denied, false)
})

test('a run that ends with a result after its approval was released is not started again by a late approval', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true, holdMs: 50})
  const task = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await mac.round()
  await mac.round()
  const run = mac.executor!.runs[0]!
  const asked = run.input.approve({summary: '删除 12 个文件'}, true)
  await mac.round()
  await keepAlive(assert.rejects(asked, /approval_released/u))
  // This executor did not pass the release on: it failed outright.
  run.finish({status: 'failed', text: '没有完成'})
  await tick()
  await phone.round()
  const card = phone.approvals.cards().find(c => c.critical)!
  phone.approvals.answer(card.approval, 'approve')
  await phone.round()
  await mac.round()
  await mac.round()
  assert.equal(mac.executor!.runs.length, 1)
  assert.equal(mac.model.item(taskKey(task))?.status, 'failed')
})

test('after a restart, a question inside its hold means the run broke off; past it the run is parked, and a cancel ends it', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring(), clock = {now: Date.parse('2026-12-04T10:00:00.000Z')}
  const phone = device(hub, keys, 'phone', {clock}), mac = device(hub, keys, 'mac', {executor: true, clock})
  phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await mac.round()
  await mac.round()
  void mac.executor!.runs[0]!.input.approve({summary: '删除 12 个文件'}, true).catch(() => {})
  await mac.round()
  // Restarted a minute into the wait: whatever ran before the question may have happened; never rerun it.
  clock.now += 60_000
  let file = mac.file
  mac.close()
  let again = device(hub, keys, 'mac', {executor: true, file, clock})
  await again.round()
  await again.round()
  await phone.round()
  assert.equal(again.executor!.runs.length, 0)
  assert.equal(phone.tasks.cards()[0]?.state, 'unknown')

  // Released after its hold and restarted later: parked; a cancel with nobody answering still ends it.
  const second = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await again.round()
  await again.round()
  void again.executor!.runs[0]!.input.approve({summary: '删除 12 个文件'}, true).catch(() => {})
  await again.round()
  clock.now += 16 * 60_000
  file = again.file
  again.close()
  again = device(hub, keys, 'mac', {executor: true, file, clock})
  await again.round()
  await phone.round()
  assert.equal(phone.tasks.cards().find(c => c.task === second)?.state, 'running', 'parked, waits for the answer')
  assert.equal(phone.tasks.cancel(second), true)
  await phone.round()
  await again.round()
  await again.round()
  await phone.round()
  assert.equal(phone.tasks.cards().find(c => c.task === second)?.state, 'cancelled')
  assert.equal(again.executor!.runs.length, 0)
})

test('queued tasks run one at a time; a result that failed to land is delivered on a later pass; a second "换一台" makes no copy', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone', {failDeliver: 1}), mac = device(hub, keys, 'mac', {executor: true}), pad = device(hub, keys, 'pad', {executor: true})
  mac.canRun = false
  const first = phone.tasks.create({...spec, executor: 'mac'}), second = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  mac.canRun = true
  await mac.round()
  await mac.round()
  await mac.round()
  assert.deepEqual(mac.executor!.runs.map(r => r.input.task), [first])
  mac.executor!.runs[0]!.finish({status: 'done', text: '好了'})
  await tick()
  await mac.round()
  await mac.round()
  await mac.round()
  assert.deepEqual(mac.executor!.runs.map(r => r.input.task), [first, second])
  await phone.round()
  assert.equal(phone.messages.length, 0, 'the first write failed')
  phone.tasks.poke()
  await tick()
  assert.deepEqual(phone.messages.map(m => m.task), [first])

  const moved = phone.tasks.reassign(second, 'pad')
  assert.ok(moved)
  assert.equal(phone.tasks.reassign(second, 'pad'), null)
  await phone.round()
  await pad.round()
  await pad.round()
  assert.deepEqual(pad.executor!.runs.map(r => r.input.task), [moved])
})

test('a claim that reads back after the task expired ends it as not done, without running', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring(), clock = {now: Date.parse('2026-12-04T10:00:00.000Z')}
  const phone = device(hub, keys, 'phone', {clock}), mac = device(hub, keys, 'mac', {executor: true, clock})
  const task = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  clock.now += 23.5 * 3_600_000
  // Asked once more and approved, then the claim goes out but its ack is lost.
  await mac.round()
  await mac.round()
  await phone.round()
  assert.equal(phone.tasks.confirm(task, true), true)
  await phone.round()
  hub.dropAck.add('mac')
  await mac.round().catch(() => {})
  hub.dropAck.delete('mac')
  clock.now += 3_600_000
  await mac.round()
  await mac.round()
  await phone.round()
  assert.equal(mac.executor!.runs.length, 0)
  assert.equal(mac.model.item(taskKey(task))?.status, 'failed')
  assert.equal(mac.model.item(taskKey(task))?.result?.reason, 'expired')
  assert.equal(phone.tasks.cards()[0]?.state, 'expired', 'the card still offers 重新交代')
})

test('the executor keeps its steps to itself, answers progressOf with the latest few, and still does after it broke off', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const dir = mkdtempSync(join(tmpdir(), 'nova-steps-')), stepsFile = join(dir, 'steps.json')
  try {
    const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true, stepsFile})
    const task = phone.tasks.create({...spec, executor: 'mac'})
    await phone.round()
    await mac.round()
    await mac.round()
    const run = mac.executor!.runs[0]!
    for (const step of ['读取文件：package.json', '运行命令：npm   outdated', '运行命令：npm   outdated', '运行命令：npm install', 'a', 'b', 'c']) run.input.progress(step)
    await mac.round()
    await phone.round()
    assert.equal(mac.model.item(taskKey(task))?.progress, undefined, 'nothing of it is on the log')
    assert.deepEqual(mac.tasks.progressOf(task)!.steps.map(p => p.text), ['读取文件：package.json', '运行命令：npm outdated', '运行命令：npm install', 'a', 'b', 'c'], 'repeats folded, spaces collapsed')
    assert.ok(mac.tasks.progressOf(task)!.steps[0]!.at, 'each step has its time')
    assert.equal(phone.tasks.progressOf(task), null, 'only the executor answers')
    // The process dies mid-run: after the restart the "result unknown" task still answers from the saved file.
    mac.tasks.dispose()
    const file = mac.file
    mac.close()
    const again = device(hub, keys, 'mac', {executor: true, file, stepsFile})
    await again.round()
    await again.round()
    await phone.round()
    assert.equal(phone.tasks.cards()[0]!.state, 'unknown')
    assert.equal(again.tasks.progressOf(task)!.steps.length, 6)
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
})

test('progress: the creator asks the executor; an executor too old for the call is told apart from an unreachable one', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true})
  const task = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await mac.round()
  await mac.round()
  mac.executor!.runs[0]!.input.progress('读取文件：package.json')
  await phone.round()
  const asked: string[] = []
  const live = await phone.tasks.progress(task, (executor, id) => { asked.push(executor); return Promise.resolve({value: mac.tasks.progressOf(id)}) })
  assert.deepEqual(asked, ['mac'])
  assert.ok('ok' in live && live.steps.length === 1 && live.steps[0]!.text === '读取文件：package.json')
  assert.deepEqual(await mac.tasks.progress(task, () => Promise.reject(new Error('not asked'))), {ok: true, steps: mac.tasks.progressOf(task)!.steps}, 'the executor answers itself')
  assert.deepEqual(await phone.tasks.progress(task, () => Promise.resolve({error: 'offline'})), {error: 'unreachable'})
  assert.deepEqual(await phone.tasks.progress(task, () => Promise.reject(new Error('closed'))), {error: 'unreachable'})
  assert.deepEqual(await phone.tasks.progress(task, () => Promise.resolve({error: 'unknown_task'})), {error: 'not_found'})
  assert.deepEqual(await phone.tasks.progress('nope', () => Promise.resolve({value: {steps: []}})), {error: 'not_found'})
  // An executor from before 2026-12-07 has no `task.progress` call: reachable, but too old to answer.
  assert.deepEqual(await phone.tasks.progress(task, () => Promise.resolve({error: 'unknown_method'})), {error: 'unsupported', steps: []})
  // Under the old rule it wrote its steps to the log, and the model still applies them: those are shown.
  assert.ok(mac.model.write({type: 'task.progress', task, step: '运行命令：npm install'}))
  await mac.round()
  await phone.round()
  const old = await phone.tasks.progress(task, () => Promise.resolve({error: 'unknown_method'}))
  assert.ok('error' in old && old.error === 'unsupported')
  assert.deepEqual(old.steps.map(p => p.text), ['运行命令：npm install'])
  assert.ok(old.steps[0]!.at, 'with the time it was written')
})

test('structured steps: a later status replaces its step in place; older plain lines still read; a peer\'s answer keeps the fields', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const dir = mkdtempSync(join(tmpdir(), 'nova-steps-')), stepsFile = join(dir, 'steps.json')
  try {
    const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true, stepsFile})
    const task = phone.tasks.create({...spec, executor: 'mac'})
    await phone.round()
    await mac.round()
    await mac.round()
    const run = mac.executor!.runs[0]!
    run.input.progress('旧格式的一步')
    run.input.progress({text: '运行命令：npm test', tool: 'shell_execute', status: 'running', index: 3, detail: 'npm   test', narration: '先跑一遍测试。'})
    // A later status that says nothing of the narration keeps the one the step started with.
    run.input.progress({text: '运行命令：npm test', tool: 'shell_execute', status: 'failed', index: 3, detail: 'npm test'})
    run.input.progress({text: '写入文件：/tmp/a.txt', tool: 'file_write', status: 'running', index: 4, detail: '/tmp/a.txt'})
    // Junk in the structured fields is dropped, the line itself kept.
    run.input.progress({text: '查看目录', tool: 'file_list', status: 'bogus' as never, index: -1})
    const steps = mac.tasks.progressOf(task)!.steps
    assert.deepEqual(steps.map(({at: _at, ...rest}) => rest), [
      {text: '旧格式的一步'},
      {text: '运行命令：npm test', tool: 'shell_execute', status: 'failed', index: 3, detail: 'npm test', narration: '先跑一遍测试。'},
      {text: '写入文件：/tmp/a.txt', tool: 'file_write', status: 'running', index: 4, detail: '/tmp/a.txt'},
      {text: '查看目录', tool: 'file_list'},
    ])
    const live = await phone.tasks.progress(task, (_executor, id) => Promise.resolve({value: JSON.parse(JSON.stringify(mac.tasks.progressOf(id)))}))
    assert.ok('ok' in live)
    assert.deepEqual(live.steps, steps, 'the creator reads the same steps')
    // Saved with its fields and read back after a restart.
    mac.tasks.dispose()
    const file = mac.file
    mac.close()
    const again = device(hub, keys, 'mac', {executor: true, file, stepsFile})
    await again.round()
    await again.round()
    assert.deepEqual(again.tasks.progressOf(task)!.steps, steps)
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
})

test('a long run keeps its latest forty steps', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true})
  const task = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await mac.round()
  await mac.round()
  for (let i = 0; i < 50; i++) mac.executor!.runs[0]!.input.progress({text: `第 ${i} 步`, tool: 'file_read', status: 'done', index: i})
  const steps = mac.tasks.progressOf(task)!.steps
  assert.equal(steps.length, 40)
  assert.equal(steps[0]!.index, 10)
})

test('a finished task still answers its last steps once, for the creator to fold them; an unknown one forgets nothing', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const phone = device(hub, keys, 'phone'), mac = device(hub, keys, 'mac', {executor: true})
  const task = phone.tasks.create({...spec, executor: 'mac'})
  await phone.round()
  await mac.round()
  await mac.round()
  const run = mac.executor!.runs[0]!
  run.input.progress({text: '读取文件', tool: 'file_read', status: 'running', index: 0})
  run.input.progress({text: '读取文件', tool: 'file_read', status: 'done', index: 0})
  run.finish({status: 'done', text: '好了'})
  await keepAlive(new Promise(r => setTimeout(r, 10)))
  await mac.round()
  assert.deepEqual(mac.tasks.progressOf(task)?.steps.map(s => s.status), ['done'])
  // A finished task this device never kept steps for is not found.
  assert.equal(mac.tasks.progressOf('nope'), null)
})

test('an answer given while the executor was away still reruns a parked task after its restart', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring(), clock = {now: Date.parse('2026-12-04T10:00:00.000Z')}
  const dir = mkdtempSync(join(tmpdir(), 'nova-parked-')), parkedFile = join(dir, 'parked.json')
  try {
    const phone = device(hub, keys, 'phone', {clock})
    let mac = device(hub, keys, 'mac', {executor: true, clock, parkedFile})
    phone.tasks.create({...spec, executor: 'mac'})
    await phone.round()
    await mac.round()
    await mac.round()
    void mac.executor!.runs[0]!.input.approve({summary: '删除 12 个文件'}, true).catch(() => {})
    await mac.round()
    // Past the hold, restarted: parked.
    clock.now += 16 * 60_000
    let file = mac.file
    mac.close()
    mac = device(hub, keys, 'mac', {executor: true, file, clock, parkedFile})
    await mac.round()
    file = mac.file
    mac.close()
    // Answered while the executor is away.
    await phone.round()
    const card = phone.approvals.cards().find(c => c.ask.kind !== 'start')!
    assert.deepEqual(phone.approvals.answer(card.approval, 'approve'), {ok: true})
    await phone.round()
    mac = device(hub, keys, 'mac', {executor: true, file, clock, parkedFile})
    await mac.round()
    await mac.round()
    assert.equal(mac.executor!.runs.length, 1, 'reruns from the start')
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
})
