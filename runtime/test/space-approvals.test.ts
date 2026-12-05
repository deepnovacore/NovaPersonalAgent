import assert from 'node:assert/strict'
import {test} from 'node:test'
import {OpLog} from '../src/ledger-v2/op-log.js'
import {WorkModel, approvalKey} from '../src/ledger-v2/work-log.js'
import {SpaceApprovals, type ApprovalOutcome} from '../src/personal-agent/space-approvals.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'

// 15 §P5 on the desktop: approvals across devices on the work log, three devices over the in-process hub.

function device(hub: FakeHub, keys: Keyring, name: string, options: {holdMs?: number, now?: () => number, members?: () => ReadonlySet<string> | null} = {}) {
  let model: WorkModel | null = new WorkModel(name)
  const log = OpLog.open({name: 'work', space: hub.space, model, options: {identity: new FakeIdentity(name, keys), save: () => {}, maxEntryBytes: hub.maxEntryBytes}})
  const watchers = new Set<() => void>()
  const approvals = new SpaceApprovals({work: () => model, watch: l => { watchers.add(l); return () => watchers.delete(l) }, ...options})
  return {
    approvals, get model() { return model! },
    round: () => log.sync(hub.as(name)),
    /** The Space's logs closed (left the Space). */
    close() { model = null; for (const l of watchers) l() },
  }
}

const ask = {summary: '运行命令', title: '升级 nova-site 依赖', detail: 'npm install -D vitest@3'}
const settled = async (p: Promise<ApprovalOutcome>): Promise<ApprovalOutcome | 'waiting'> => Promise.race([p, new Promise<'waiting'>(r => setImmediate(() => r('waiting')))])

test('every device sees the card; the first answer in hub order wins and the requester acts only on it read back', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const mac = device(hub, keys, 'mac'), phone = device(hub, keys, 'phone'), pad = device(hub, keys, 'pad')
  const {approval, outcome} = mac.approvals.request({task: null, critical: false, ask})
  await mac.round()
  await phone.round()
  await pad.round()
  for (const d of [phone, pad]) {
    const [card] = d.approvals.cards()
    assert.equal(card?.state, 'pending')
    assert.equal(card?.from, 'mac')
    assert.deepEqual(card?.ask, ask)
    assert.equal(card?.answerable, true)
    assert.ok(card?.standing === null)
  }

  // Both answer; the pad's reaches the hub first.
  assert.deepEqual(phone.approvals.answer(approval, 'deny'), {ok: true})
  assert.deepEqual(pad.approvals.answer(approval, 'approve', {forTask: true}), {ok: true})
  assert.equal(phone.approvals.cards()[0]?.standing, 'pending')
  // Queued answers are not acted on.
  assert.equal(await settled(outcome), 'waiting')
  await pad.round()
  await phone.round()
  assert.equal(await settled(outcome), 'waiting', 'the requester has not read the answer back yet')
  await mac.round()
  assert.deepEqual(await outcome, {decision: 'approve', forTask: true})

  const [lost] = phone.approvals.cards(), [won] = pad.approvals.cards()
  assert.deepEqual([lost?.state, lost?.standing, lost?.answeredBy, lost?.decision], ['answered', 'lost', 'pad', 'approve'])
  assert.deepEqual([won?.state, won?.standing], ['answered', 'won'])
  assert.equal(phone.approvals.answer(approval, 'approve').hasOwnProperty('error'), true)
  assert.deepEqual(mac.model.snapshot(), phone.model.snapshot())
})

test('a critical approval: never answered by its requester; approving needs local authentication; no blanket allow', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const mac = device(hub, keys, 'mac'), phone = device(hub, keys, 'phone')
  const {approval, outcome} = mac.approvals.request({task: null, critical: true, ask: {summary: '删除 12 个文件'}})
  await mac.round()
  await phone.round()
  assert.equal(mac.approvals.cards()[0]?.answerable, false)
  assert.deepEqual(mac.approvals.answer(approval, 'approve', {verified: true}), {error: 'own_critical'})
  const refused = phone.approvals.answer(approval, 'approve')
  assert.deepEqual(refused, {error: 'local_auth_required', summary: '删除 12 个文件', binding: 1})
  // A verified retry must carry the binding it was prompted for.
  assert.equal((phone.approvals.answer(approval, 'approve', {verified: true}) as {error?: string}).error, 'local_auth_required')
  assert.equal((phone.approvals.answer(approval, 'approve', {verified: true, binding: 2}) as {error?: string}).error, 'local_auth_required')
  assert.deepEqual(phone.approvals.answer(approval, 'approve', {verified: true, forTask: true, binding: 1}), {ok: true})
  await phone.round()
  await mac.round()
  assert.deepEqual(await outcome, {decision: 'approve', forTask: false})

  // Even a requester that writes its own answer past the service gets nowhere: the log ignores it.
  const second = mac.approvals.request({critical: true, ask: {summary: '强制推送'}})
  mac.model.write({type: 'approval.answer', approval: second.approval, decision: 'approve'})
  await mac.round()
  assert.equal(mac.model.item(approvalKey(second.approval))?.state, 'pending')
  // Denying a critical one needs no authentication.
  await phone.round()
  assert.deepEqual(phone.approvals.answer(second.approval, 'deny'), {ok: true})
  await phone.round()
  await mac.round()
  assert.deepEqual(await second.outcome, {decision: 'deny', forTask: false})
})

test('after the hold the requester releases; a later answer comes back as late, and other devices show the card as released', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  let clock = Date.parse('2026-12-03T08:00:00.000Z')
  const mac = device(hub, keys, 'mac', {holdMs: 20}), phone = device(hub, keys, 'phone', {holdMs: 15 * 60_000, now: () => clock})
  const late: [string, ApprovalOutcome][] = []
  mac.approvals.onLateAnswer((id, o) => late.push([id, o]))
  const {approval, outcome} = mac.approvals.request({task: null, critical: false, ask})
  await mac.round()
  // The hold timer is unreferenced; keep the loop alive while waiting for it.
  const alive = setTimeout(() => {}, 1000)
  assert.deepEqual(await outcome, {decision: 'released'})
  clearTimeout(alive)
  assert.equal(mac.approvals.cards()[0]?.state, 'released')

  await phone.round()
  const asked = Date.parse(phone.model.item(approvalKey(approval))!.asked!)
  clock = asked + 60_000
  assert.equal(phone.approvals.cards()[0]?.state, 'pending')
  clock = asked + 15 * 60_000
  assert.equal(phone.approvals.cards()[0]?.state, 'released')
  // "允许并重做": an ordinary answer; the requester starts the work over.
  assert.deepEqual(phone.approvals.answer(approval, 'approve'), {ok: true})
  await phone.round()
  await mac.round()
  assert.deepEqual(late, [[approval, {decision: 'approve', forTask: false}]])
  await mac.round()
  assert.equal(late.length, 1, 'reported once')
})

test('a requester that restarts reports an answer that came while it was away as late', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const mac = device(hub, keys, 'mac'), phone = device(hub, keys, 'phone')
  const {approval} = mac.approvals.request({critical: false, ask})
  await mac.round()
  // Restart: a new service over the same saved model.
  const saved = structuredClone(mac.model.state)
  mac.approvals.dispose()
  const model = new WorkModel('mac', saved)
  const log = OpLog.open({name: 'work', space: hub.space, model, options: {identity: new FakeIdentity('mac', keys), save: () => {}, maxEntryBytes: hub.maxEntryBytes}})
  const again = new SpaceApprovals({work: () => model, watch: () => () => {}})
  const late: string[] = []
  again.onLateAnswer(id => late.push(id))
  assert.equal(again.cards()[0]?.state, 'released')
  await phone.round()
  phone.approvals.answer(approval, 'deny')
  await phone.round()
  await log.sync(hub.as('mac'))
  assert.deepEqual(late, [approval])
  // Work that kept its approval id across the restart reads the answer itself.
  assert.deepEqual(again.outcomeOf(approval), {decision: 'deny', forTask: false})
  assert.equal(again.outcomeOf('unknown'), null)
  // Another device's approval is never this device's outcome.
  assert.equal(phone.approvals.outcomeOf(approval), null)
})

test('ids are always fresh; the request time is when it was asked, not when the queue went out', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  let clock = Date.parse('2026-12-03T08:00:00.000Z')
  const mac = device(hub, keys, 'mac', {holdMs: 5, now: () => clock}), phone = device(hub, keys, 'phone', {now: () => clock})
  const first = mac.approvals.request({critical: false, ask})
  const alive = setTimeout(() => {}, 1000)
  assert.deepEqual(await first.outcome, {decision: 'released'})
  clearTimeout(alive)
  assert.notEqual(mac.approvals.request({critical: false, ask}).approval, first.approval)
  clock += 20 * 60_000
  await mac.round()
  await phone.round()
  assert.equal(phone.model.item(approvalKey(first.approval))?.asked, '2026-12-03T08:00:00.000Z')
  assert.ok(phone.approvals.cards().every(card => card.state === 'released'))
  phone.approvals.dispose()
})

test('requests and answers refuse what cannot be written; leaving the Space releases waiting requests', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const mac = device(hub, keys, 'mac'), phone = device(hub, keys, 'phone')
  assert.throws(() => mac.approvals.request({critical: false, ask: {summary: ' '}}), /invalid_ask/)
  assert.deepEqual(phone.approvals.answer('nope', 'approve'), {error: 'not_found'})
  assert.deepEqual(phone.approvals.answer('nope', 'maybe' as never), {error: 'invalid'})
  const {approval, outcome} = mac.approvals.request({critical: false, ask})
  let told = 0
  mac.approvals.subscribe(() => { told += 1 })
  mac.close()
  assert.deepEqual(await outcome, {decision: 'released'})
  assert.ok(told > 0)
  assert.deepEqual(mac.approvals.cards(), [])
  assert.throws(() => mac.approvals.request({critical: false, ask}), /space_unavailable/)
  assert.deepEqual(mac.approvals.answer(approval, 'approve'), {error: 'unavailable'})
})

test('a request nobody can act on closes: its task ended, or its requester left the Space', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  let members: Set<string> | null = new Set(['mac', 'phone'])
  const mac = device(hub, keys, 'mac'), phone = device(hub, keys, 'phone', {members: () => members})
  // The phone hands the Mac a task; the Mac, running it, asks.
  assert.ok(phone.model.write({type: 'task.create', task: 'k1', executor: 'mac', spec: {goal: 'g'}, expires: '2027-01-01T00:00:00.000Z'}))
  await phone.round()
  await mac.round()
  assert.ok(mac.model.write({type: 'task.claim', task: 'k1'}))
  const {approval} = mac.approvals.request({task: 'k1', critical: false, ask})
  mac.approvals.request({task: null, critical: false, ask: {summary: '读取日历'}})
  await mac.round()
  await phone.round()
  assert.equal(phone.approvals.cards().length, 2)
  // The task ends before anyone answers: its card goes and takes no answer.
  assert.ok(mac.model.write({type: 'task.result', task: 'k1', status: 'failed', result: {text: ''}}))
  await mac.round()
  await phone.round()
  assert.deepEqual(phone.approvals.cards().map(c => c.ask.summary), ['读取日历'])
  assert.deepEqual(phone.approvals.answer(approval, 'approve'), {error: 'not_found'})
  // The Mac is removed: its remaining request closes too.
  members = new Set(['phone'])
  assert.deepEqual(phone.approvals.cards(), [])
  members = null
  assert.equal(phone.approvals.cards().length, 1)
})
