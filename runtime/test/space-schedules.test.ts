import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp, realpath, rm, writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {OWNER_FILE} from '../src/ledger-v2/background-owner.js'
import type {Notice} from '../src/ledger-v2/push-notice.js'
import {WorkModel, definitionKey, scheduleKey} from '../src/ledger-v2/work-log.js'
import {ScheduleService, type ScheduleCreateAuthority, type ScheduleInput} from '../src/personal-agent/scheduled-tasks.js'
import {SpaceSchedules, noticeTag, type SharedDefinition} from '../src/personal-agent/space-schedules.js'

// 15 §3 (P6) on the desktop: definitions mirrored through the `work` log, claim before running, result and notice.

const input: ScheduleInput = {title: '晨间简报', goal: '说今天的日程', acceptance: ['列出日程'], rule: {kind: 'daily', timezone: 'UTC', time: '08:00'},
  context: {todos: true, goals: false, tasks: false, memory: false, knowledge: false, search: false}}
const authority: ScheduleCreateAuthority = {user_scope: 'local', source: 'ui', origin_ref: 'ui:create', source_refs: [], allowed_context: input.context}
const SLOT = Date.parse('2026-12-04T08:00:00.000Z'), MIN = 60_000

async function fixture(run: (f: {space: SpaceSchedules, schedules: ScheduleService, work: WorkModel, notices: {notice: Notice, tag?: string}[],
  setNow: (ms: number) => void, presence: (owner: string | null, seen: Record<string, number>) => Promise<void>, members: Set<string>,
  readBack: () => Promise<void>, remote: (from: string, op: Record<string, unknown>) => Promise<void>}) => Promise<void>): Promise<void> {
  const dir = await mkdtemp(join(await realpath(tmpdir()), 'nova-space-schedules-'))
  let now = SLOT - 10 * MIN
  const schedules = new ScheduleService(join(dir, 'schedules.json'), () => {/* no observer */}, () => new Date(now))
  const work = new WorkModel('mac'), notices: {notice: Notice, tag?: string}[] = [], members = new Set(['mac', 'iphone'])
  const space = new SpaceSchedules({directory: dir, schedules, now: () => now, authority: (id, context) => ({...authority, origin_ref: 'space-schedule:' + id, allowed_context: context}),
    logs: () => ({work, device: 'mac', members, deviceName: d => d === 'iphone' ? 'iPhone' : d, notifyPhones: async (notice, tag) => {notices.push({notice, ...(tag ? {tag} : {})});return 1}})})
  // What the hub would hand back: this device's queued ops, in order, then confirmed.
  const readBack = async (): Promise<void> => {
    const ops = await work.changes()
    await work.apply(ops.map(op => ({op, from: 'mac', own: true})))
  }
  try {
    await run({space, schedules, work, notices, members, readBack, setNow: ms => { now = ms },
      presence: (owner, seen) => writeFile(join(dir, OWNER_FILE), JSON.stringify({all: owner === 'mac', at: now, owner, seen})),
      remote: (from, op) => work.apply([{op, from, own: false}])})
  } finally {
    await schedules.close()
    await rm(dir, {recursive: true, force: true})
  }
}

test('a local schedule goes to the log; an edit from another device comes back; removal both ways', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  const item = f.work.item(definitionKey(created.id))!
  assert.equal(item.state, 'active')
  assert.deepEqual(item.def, {v: 1, ...input, executor: 'auto', permission: 'read_only', enabled: true})
  // Read back, nothing more goes out.
  await f.space.sync()
  assert.deepEqual(await f.work.changes(), [])
  // The phone renames it and pins it to itself: the desktop adopts it.
  await f.remote('iphone', {type: 'schedule.define', schedule: created.id, def: {...item.def, title: '早报', executor: 'iphone'}})
  await f.space.sync()
  assert.equal(f.schedules.get(created.id).title, '早报')
  assert.equal(f.space.definition(f.schedules.get(created.id)).executor, 'iphone')
  assert.deepEqual(await f.work.changes(), [])
  // A schedule made on the phone appears here.
  const def: SharedDefinition = {v: 1, ...input, title: '每日英语', executor: 'auto', permission: 'auto', enabled: true}
  await f.remote('iphone', {type: 'schedule.define', schedule: 'phone-1', def})
  await f.space.sync()
  assert.equal(f.schedules.get('phone-1').title, '每日英语')
  // Deleted here: removed from the Space. Removed there: deleted here.
  await f.schedules.delete('d1', created.id, f.schedules.get(created.id).revision)
  await f.space.sync()
  assert.deepEqual(await f.work.changes(), [{type: 'schedule.remove', schedule: created.id}])
  await f.remote('iphone', {type: 'schedule.remove', schedule: 'phone-1'})
  await f.space.sync()
  assert.equal(f.schedules.list().length, 0)
}))

test('a local edit still queued is not undone by the older log', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  await f.schedules.update('u1', created.id, 1, {...input, title: '新标题'}, authority)
  await f.space.sync()
  // Queued, not read back yet: the log still has the old title.
  await f.space.sync()
  assert.equal(f.schedules.get(created.id).title, '新标题')
  await f.readBack()
  assert.equal((f.work.item(definitionKey(created.id))!.def as {title: string}).title, '新标题')
}))

test('the owner claims at the slot and runs only once its claim is read back; the result goes to the log and the phones', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  f.setNow(SLOT + MIN)
  const [run] = await f.schedules.claimDue()
  assert.ok(run?.slot)
  await f.presence('mac', {mac: SLOT, iphone: SLOT})
  assert.equal(f.space.gate(run), 'wait')
  assert.equal(f.space.gate(run), 'wait')
  await f.readBack()
  assert.equal(f.space.gate(run), 'run')
  const done = await f.schedules.markFinished(run.run_id, {outcome: 'completed', text: '今天 3 个日程', evidence_refs: [], published: true})
  await f.space.finished(done)
  await f.space.finished(done)
  await f.readBack()
  const key = scheduleKey(created.id, run.slot.scheduled_at)
  assert.equal(f.work.item(key)!.status, 'done')
  assert.deepEqual(f.notices, [{notice: {kind: 'result', title: '晨间简报', body: '今天 3 个日程'}, tag: noticeTag(created.id)}])
}))

test('not the owner: waits while the owner is around, skips a slot the owner won, takes over after 30 minutes (T7)', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  f.setNow(SLOT + MIN)
  const [run] = await f.schedules.claimDue()
  await f.presence('iphone', {iphone: SLOT})
  assert.equal(f.space.gate(run!), 'wait')
  // Another slot the iPhone won is skipped, with its name.
  await f.remote('iphone', {type: 'schedule.claim', schedule: created.id, slot: run!.slot!.scheduled_at})
  assert.equal(f.space.gate(run!), 'skip')
  assert.equal(f.space.winner(run!), 'iPhone')
  // Next day the owner is away: after 30 minutes this desktop takes the slot.
  const next = {...run!, slot: {...run!.slot!, scheduled_at: '2026-12-05T08:00:00.000Z'}}
  f.setNow(SLOT + 86_400_000 + 29 * MIN)
  await f.presence('iphone', {iphone: SLOT})
  assert.equal(f.space.gate(next), 'wait')
  f.setNow(SLOT + 86_400_000 + 30 * MIN)
  await f.presence('iphone', {iphone: SLOT})
  assert.equal(f.space.gate(next), 'wait')
  assert.deepEqual(await f.work.changes(), [{type: 'schedule.claim', schedule: created.id, slot: '2026-12-05T08:00:00.000Z'}])
}))

test('without a fresh owner decision nothing is claimed; past the window it is missed; a sole member just runs', () => fixture(async f => {
  await f.schedules.create('c1', input, authority)
  f.setNow(SLOT + MIN)
  const [run] = await f.schedules.claimDue()
  assert.equal(f.space.gate(run!), 'wait')
  f.setNow(SLOT + 2 * 60 * MIN + 1)
  assert.equal(f.space.gate(run!), 'missed')
  f.members.delete('iphone')
  assert.equal(f.space.gate(run!), 'run')
}))

test('review fixes: a pending claim past the window is missed; a removal is final; an unreadable definition is left alone', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  f.setNow(SLOT + MIN)
  const [run] = await f.schedules.claimDue()
  await f.presence('mac', {mac: SLOT, iphone: SLOT})
  assert.equal(f.space.gate(run!), 'wait')
  f.setNow(SLOT + 2 * 60 * MIN + 1)
  assert.equal(f.space.gate(run!), 'missed')
  // A local edit queued while another device removes it: the removal wins here too.
  await f.space.sync()
  await f.readBack()
  await f.schedules.update('u1', created.id, f.schedules.get(created.id).revision, {...input, title: '改了'}, authority)
  await f.remote('iphone', {type: 'schedule.remove', schedule: created.id})
  await f.space.sync()
  await f.readBack()
  await f.space.sync()
  assert.equal(f.schedules.list().length, 0)
  // A definition in a shape this desktop does not know is not taken for a removal.
  const other = await f.schedules.create('c2', input, authority)
  await f.space.sync()
  await f.readBack()
  await f.remote('iphone', {type: 'schedule.define', schedule: other.id, def: {...f.space.definition(f.schedules.get(other.id)), future: 1}})
  await f.space.sync()
  assert.equal(f.schedules.get(other.id).title, input.title)
}))

test('before the logs are read, a synced Space waits and a plain local one runs', async () => {
  const dir = await mkdtemp(join(await realpath(tmpdir()), 'nova-space-schedules-'))
  let now = SLOT - MIN
  const schedules = new ScheduleService(join(dir, 'schedules.json'), () => {/* no observer */}, () => new Date(now))
  try {
    await schedules.create('c1', input, authority)
    now = SLOT + MIN
    const [run] = await schedules.claimDue()
    const space = new SpaceSchedules({directory: dir, schedules, now: () => SLOT + MIN, logs: () => null, authority: () => authority})
    assert.equal(space.gate(run!), 'run')
    await writeFile(join(dir, OWNER_FILE), JSON.stringify({all: false, sole: false, at: SLOT, owner: 'iphone', seen: {}}))
    assert.equal(space.gate(run!), 'wait')
  } finally {
    await schedules.close()
    await rm(dir, {recursive: true, force: true})
  }
})

test('a won slot that could not start within the window is missed; a Space pause not yet adopted here skips', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  f.setNow(SLOT + MIN)
  const [run] = await f.schedules.claimDue()
  await f.presence('mac', {mac: SLOT, iphone: SLOT})
  assert.equal(f.space.gate(run!), 'wait')
  await f.readBack()
  f.setNow(SLOT + 2 * 60 * MIN + 1)
  assert.equal(f.space.gate(run!), 'missed')
  f.setNow(SLOT + MIN)
  assert.equal(f.space.gate(run!), 'run')
  const def = f.work.item(definitionKey(created.id))!.def as Record<string, unknown>
  await f.remote('iphone', {type: 'schedule.define', schedule: created.id, def: {...def, enabled: false}})
  assert.equal(f.space.gate(run!), 'skip')
}))
