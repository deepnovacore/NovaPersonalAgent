import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp, readFile, realpath, rm, writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {OWNER_FILE} from '../src/ledger-v2/background-owner.js'
import {WorkModel, definitionKey, scheduleKey} from '../src/ledger-v2/work-log.js'
import {OpLog, type OpLogOptions} from '../src/ledger-v2/op-log.js'
import {ScheduleService, type ScheduleCreateAuthority, type ScheduleInput} from '../src/personal-agent/scheduled-tasks.js'
import {SpaceSchedules, type SharedDefinition} from '../src/personal-agent/space-schedules.js'
import {executeScheduleCommand, serveScheduleRunNow} from '../src/personal-agent/schedule-api.js'
import {DeviceCallError} from '../src/ledger-v2/device-calls.js'
import type {PersonalAgentHost} from '../src/personal-agent/host.js'
import {createHash} from 'node:crypto'
import {canonicalJson} from '../src/text/canonical-json.js'

// 15 §3 (P6) on the desktop: definitions mirrored through the `work` log, claim before running, result and notice.

const input: ScheduleInput = {title: '晨间简报', goal: '说今天的日程', acceptance: ['列出日程'], rule: {kind: 'daily', timezone: 'UTC', time: '08:00'},
  context: {todos: true, goals: false, tasks: false, memory: false, knowledge: false, messages: false, search: false}}
const authority: ScheduleCreateAuthority = {user_scope: 'local', source: 'ui', origin_ref: 'ui:create', source_refs: [], allowed_context: input.context}
/** What a phone sends as `def_hash` (clients/flutter sharedDefinitionHash). */
const defHash = (def: unknown): string => createHash('sha256').update(canonicalJson(def)).digest('base64url')
const SLOT = Date.parse('2026-12-04T08:00:00.000Z'), MIN = 60_000

async function fixture(run: (f: {directory: string, space: SpaceSchedules, schedules: ScheduleService, work: WorkModel,
  setNow: (ms: number) => void, presence: (owner: string | null, seen: Record<string, number>) => Promise<void>, members: Set<string>,
  readBack: () => Promise<void>, remote: (from: string, op: Record<string, unknown>) => Promise<void>}) => Promise<void>): Promise<void> {
  const dir = await mkdtemp(join(await realpath(tmpdir()), 'nova-space-schedules-'))
  let now = SLOT - 10 * MIN
  const schedules = new ScheduleService(join(dir, 'schedules.json'), () => {/* no observer */}, () => new Date(now))
  const work = new WorkModel('mac'), members = new Set(['mac', 'iphone'])
  const space = new SpaceSchedules({directory: dir, schedules, now: () => now, authority: (id, context) => ({...authority, origin_ref: 'space-schedule:' + id, allowed_context: context}),
    logs: () => ({work, device: 'mac', members, deviceName: d => d === 'iphone' ? 'iPhone' : d})})
  // What the hub would hand back: this device's queued ops, in order, then confirmed.
  const readBack = async (): Promise<void> => {
    const ops = await work.changes()
    await work.apply(ops.map(op => ({op, from: 'mac', own: true})))
  }
  try {
    await run({directory: dir, space, schedules, work, members, readBack, setNow: ms => { now = ms },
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

test('the owner claims at the slot and runs only once its claim is read back; the result goes to the log once (the phones hear of it from the host outlet)', () => fixture(async f => {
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
  f.space.finished(done)
  f.space.finished(done)
  await f.readBack()
  const key = scheduleKey(created.id, run.slot.scheduled_at)
  assert.equal(f.work.item(key)!.status, 'done')
  assert.deepEqual(f.work.item(key)!.result, {outcome: 'completed', text: '今天 3 个日程'})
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

test('立即执行 here: the claim goes out once under the moment it was asked, and the result follows under the same slot', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  const run = await f.schedules.runNow('r1', created.id, created.revision)
  assert.equal(run.slot, null)
  assert.equal(f.space.gate(run), 'run')
  await f.readBack()
  const key = scheduleKey(created.id, run.claimed_at)
  // Once: asked again, nothing more goes out.
  assert.equal(f.space.gate(run), 'run')
  assert.deepEqual(await f.work.changes(), [])
  assert.equal(f.work.item(key)!.state, 'running')
  assert.equal(f.work.item(key)!.claimer, 'mac')
  const done = await f.schedules.markFinished(run.run_id, {outcome: 'completed', text: '跑完了', evidence_refs: [], published: true})
  f.space.finished(done)
  f.space.finished(done)
  await f.readBack()
  assert.equal(f.work.item(key)!.state, 'finished')
  assert.deepEqual(f.work.item(key)!.result, {outcome: 'completed', text: '跑完了'})
}))

test('立即执行 that never claimed (a restart before the logs were read) still reports, recent ones only', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  const old = await f.schedules.runNow('r0', created.id, created.revision)
  await f.schedules.markFinished(old.run_id, {outcome: 'completed', text: '很久以前', evidence_refs: [], published: true})
  f.setNow(Date.parse(old.claimed_at) + 25 * 3_600_000)
  f.space.finished(f.schedules.getRun(old.run_id))
  assert.deepEqual(await f.work.changes(), [])
  const run = await f.schedules.runNow('r1', created.id, created.revision)
  const done = await f.schedules.markFinished(run.run_id, {outcome: 'completed', text: '跑完了', evidence_refs: [], published: true})
  f.space.finished(done)
  f.space.finished(done)
  await f.readBack()
  const key = scheduleKey(created.id, run.claimed_at)
  assert.equal(f.work.item(key)!.state, 'finished')
  assert.equal(f.work.item(key)!.claimer, 'mac')
  assert.deepEqual(f.work.item(key)!.result, {outcome: 'completed', text: '跑完了'})
  assert.deepEqual(await f.work.changes(), [])
}))

test('schedule.run_now from a phone: checks its params, knows the schedule, starts one run, a second is running', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  let ticks = 0
  const host = {schedules: f.schedules, spaceSchedules: f.space, scheduledTaskTick: () => { ticks++; return Promise.resolve() }} as unknown as PersonalAgentHost
  const code = async (params: unknown): Promise<string> => {
    try { await serveScheduleRunNow(host, params); return 'ok' } catch (error) { assert.ok(error instanceof DeviceCallError); return error.code }
  }
  const def_hash = defHash(f.work.item(definitionKey(created.id))!.def)
  assert.equal(await code({}), 'invalid_params')
  assert.equal(await code({schedule: created.id}), 'invalid_params')
  assert.equal(await code({schedule: created.id, def_hash, extra: 1}), 'invalid_params')
  assert.equal(await code({schedule: 'nope', def_hash}), 'unknown_schedule')
  const started = await serveScheduleRunNow(host, {schedule: created.id, def_hash})
  assert.equal(started.status, 'started')
  assert.equal(f.schedules.getRun((started as {run_id: string}).run_id).trigger, 'manual')
  assert.equal(ticks, 1)
  assert.deepEqual(await serveScheduleRunNow(host, {schedule: created.id, def_hash}), {status: 'running'})
  await f.schedules.delete('d1', created.id, f.schedules.get(created.id).revision)
  // Deleted here, still in the Space until the removal goes out: the phone refreshes.
  assert.equal(await code({schedule: created.id, def_hash}), 'schedule_version_changed')
  // Pinned to the iPhone in the Space since the phone last looked: not run here.
  const other = await f.schedules.create('c2', input, authority)
  await f.space.sync()
  await f.readBack()
  const def = f.work.item(definitionKey(other.id))!.def as SharedDefinition
  await f.remote('iphone', {type: 'schedule.define', schedule: other.id, def: {...def, executor: 'iphone'}})
  await f.space.sync()
  assert.equal(await code({schedule: other.id, def_hash: defHash(def)}), 'not_executor')
}))

test('立即执行 here of a task pinned to another device in the Space is refused, not run here', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  const def = f.work.item(definitionKey(created.id))!.def as SharedDefinition
  await f.remote('iphone', {type: 'schedule.define', schedule: created.id, def: {...def, executor: 'iphone'}})
  await f.space.sync()
  const host = {schedules: f.schedules, spaceSchedules: f.space, scheduledTaskTick: () => Promise.resolve(), snapshot: () => ({settings: {}})} as unknown as PersonalAgentHost
  const revision = f.schedules.get(created.id).revision
  await assert.rejects(executeScheduleCommand(host, 'schedules.run_now', {id: created.id, expected_revision: revision}, 'r2', {user_scope: 'local', source: 'ui', origin_ref: 'ui:r2', source_refs: []}), /schedule_not_executor/u)
  assert.deepEqual(f.schedules.history(created.id, null, 10).items, [])
}))

test('schedule.run_now runs only the version the phone saw: changed, paused or removed is refused', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  const host = {schedules: f.schedules, spaceSchedules: f.space, scheduledTaskTick: () => Promise.resolve()} as unknown as PersonalAgentHost
  const code = async (params: unknown): Promise<string> => {
    try { await serveScheduleRunNow(host, params); return 'ok' } catch (error) { assert.ok(error instanceof DeviceCallError); return error.code }
  }
  const def = f.work.item(definitionKey(created.id))!.def as SharedDefinition
  // The phone saw an older version than the Space holds.
  assert.equal(await code({schedule: created.id, def_hash: defHash({...def, goal: '旧目标'})}), 'schedule_version_changed')
  // The Space changed since the phone looked: the call takes the change up first, and the phone's version is not it.
  const edited = {...def, goal: '只读飞书消息', context: {...def.context, messages: true}}
  await f.remote('iphone', {type: 'schedule.define', schedule: created.id, def: edited})
  assert.equal(await code({schedule: created.id, def_hash: defHash(def)}), 'schedule_version_changed')
  assert.equal(f.schedules.get(created.id).context.messages, true)
  // Paused in the Space: refused, and a manual run already asked is skipped.
  const paused = {...edited, enabled: false}
  await f.remote('iphone', {type: 'schedule.define', schedule: created.id, def: paused})
  assert.equal(await code({schedule: created.id, def_hash: defHash(paused)}), 'schedule_version_changed')
  const run = await f.schedules.runNow('r1', created.id, f.schedules.get(created.id).revision)
  assert.equal(f.space.gate(run), 'skip')
  // Removed in the Space.
  await f.remote('iphone', {type: 'schedule.remove', schedule: created.id})
  assert.equal(await code({schedule: created.id, def_hash: defHash(edited)}), 'schedule_version_changed')
  // Taken up: the current version runs.
  const again = await f.schedules.create('c2', input, authority)
  await f.space.sync()
  await f.readBack()
  const current = f.work.item(definitionKey(again.id))!.def
  assert.equal((await serveScheduleRunNow(host, {schedule: again.id, def_hash: defHash(current)})).status, 'started')
}))

test('schedule.run_now: a local edit not sent out yet is not the version the phone saw; a definition not taken up yet is taken up first', () => fixture(async f => {
  const host = {schedules: f.schedules, spaceSchedules: f.space, scheduledTaskTick: () => Promise.resolve()} as unknown as PersonalAgentHost
  const code = async (params: unknown): Promise<string> => {
    try { await serveScheduleRunNow(host, params); return 'ok' } catch (error) { assert.ok(error instanceof DeviceCallError); return error.code }
  }
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  const seen = defHash(f.work.item(definitionKey(created.id))!.def)
  // Edited here (now reading messages), not synced out: the phone's A would run B.
  const reading = {...input.context, messages: true}
  await f.schedules.update('u1', created.id, 1, {...input, goal: '只读飞书消息', context: reading}, {...authority, allowed_context: reading})
  assert.equal(await code({schedule: created.id, def_hash: seen}), 'schedule_version_changed')
  // A schedule made on the phone that this desktop has not adopted yet is taken up by the call and runs.
  const def: SharedDefinition = {v: 1, ...input, title: '每日英语', executor: 'mac', permission: 'read_only', enabled: true}
  await f.remote('iphone', {type: 'schedule.define', schedule: 'phone-1', def})
  assert.equal(await code({schedule: 'phone-1', def_hash: defHash(def)}), 'ok')
  assert.equal(await code({schedule: 'never-1', def_hash: defHash(def)}), 'unknown_schedule')
}))

test('立即执行 here of a task paused in the Space is refused, and a manual run skipped before its claim tells the Space nothing', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  const run = await f.schedules.runNow('r1', created.id, created.revision)
  const def = f.work.item(definitionKey(created.id))!.def as SharedDefinition
  await f.remote('iphone', {type: 'schedule.define', schedule: created.id, def: {...def, enabled: false}})
  const host = {schedules: f.schedules, spaceSchedules: f.space, scheduledTaskTick: () => Promise.resolve(), snapshot: () => ({settings: {}})} as unknown as PersonalAgentHost
  await assert.rejects(executeScheduleCommand(host, 'schedules.run_now', {id: created.id, expected_revision: created.revision}, 'r2', {user_scope: 'local', source: 'ui', origin_ref: 'ui:r2', source_refs: []}), /schedule_not_active/u)
  assert.equal(f.space.gate(run), 'skip')
  const skipped = await f.schedules.markFinished(run.run_id, {outcome: 'skipped', text: '已暂停', evidence_refs: [], published: false})
  f.space.finished(skipped)
  assert.deepEqual(await f.work.changes(), [])
}))

test('an upgrade alone is not an edit: a definition synced before the messages scope does not undo a pause from another device', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  // What an older desktop recorded and wrote: the same definition without messages.
  const {messages: _m, ...older} = input.context
  const legacy = {v: 1, ...input, context: older, executor: 'auto', permission: 'read_only', enabled: true}
  await f.remote('mac', {type: 'schedule.define', schedule: created.id, def: legacy})
  const file = join(f.directory, 'schedule-sync.json'), saved = JSON.parse(await readFile(file, 'utf8')) as {synced: Record<string, string>}
  saved.synced[created.id] = defHash(legacy)
  await writeFile(file, JSON.stringify(saved))
  const upgraded = new SpaceSchedules({directory: f.directory, schedules: f.schedules, authority: (_id, context) => ({...authority, allowed_context: context}),
    logs: () => ({work: f.work, device: 'mac', members: f.members, deviceName: d => d})})
  // The phone pauses it; the upgraded desktop adopts the pause rather than sending its unedited copy back.
  await f.remote('iphone', {type: 'schedule.define', schedule: created.id, def: {...legacy, enabled: false}})
  await upgraded.sync()
  assert.deepEqual(await f.work.changes(), [])
  assert.equal(f.schedules.get(created.id).enabled, false)
}))

test('an edit of ours the hub took, then narrowed back by another device to where it started, is news rather than ours on its way', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  const wider = {...input.context, messages: true}
  await f.schedules.update('u1', created.id, 1, {...input, context: wider}, {...authority, allowed_context: wider})
  await f.space.sync()
  // The hub takes ours, then the phone's narrowing back; this desktop reads both in one round.
  const ours = await f.work.changes()
  const before = f.work.item(definitionKey(created.id))!.def as SharedDefinition
  await f.work.apply([...ours.map(op => ({op, from: 'mac', own: true})), {op: {type: 'schedule.define', schedule: created.id, def: before}, from: 'iphone', own: false}])
  await f.space.sync()
  assert.equal(f.schedules.get(created.id).context.messages, false)
  assert.deepEqual(await f.work.changes(), [])
}))

test('upgraded with a narrowing of ours still in the engine (no edit count saved yet): it is on its way until read back, not the wider definition to adopt', () => fixture(async f => {
  const wider = {...input.context, messages: true}
  const created = await f.schedules.create('c1', {...input, context: wider}, {...authority, allowed_context: wider})
  await f.space.sync()
  await f.readBack()
  await f.schedules.update('u1', created.id, 1, input, authority)
  await f.space.sync()
  // Taken by the engine (its pending), not read back; the saved work state predates the count.
  const ours = await f.work.changes()
  const {edits: _edits, ...legacy} = f.work.state as Record<string, unknown>
  const pending = ours.map((op, i) => ({...op, n: i + 1, at: '2026-12-04T07:50:00.000Z'}))
  const work = new WorkModel('mac', JSON.parse(JSON.stringify(legacy)))
  OpLog.open({name: 'work', space: 'space', model: work, options: {identity: {}, save: () => {/* none */}} as unknown as OpLogOptions,
    file: {v: 1, log: 'work', space: 'space', cursor: 0, t: 0, n: pending.length, applied: {}, outbox: [], pending, compact: false}})
  const upgraded = new SpaceSchedules({directory: f.directory, schedules: f.schedules, authority: (_id, context) => ({...authority, allowed_context: context}),
    logs: () => ({work, device: 'mac', members: f.members, deviceName: d => d})})
  await upgraded.sync()
  assert.equal(f.schedules.get(created.id).context.messages, false)
  assert.deepEqual(await work.changes(), [])
  // Read back: ours is the Space's now, and later news is adopted again.
  await work.apply(ours.map(op => ({op, from: 'mac', own: true})))
  await upgraded.sync()
  assert.equal(work.editPending(definitionKey(created.id)), false)
  const def = work.item(definitionKey(created.id))!.def as SharedDefinition
  await work.apply([{op: {type: 'schedule.define', schedule: created.id, def: {...def, title: '新标题'}}, from: 'iphone', own: false}])
  await upgraded.sync()
  assert.equal(f.schedules.get(created.id).title, '新标题')
}))

test('an edit reverted before the hub hands it back goes out again instead of being undone by the read-back', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  // A→B goes out and the engine takes it; before it reads back, the user reverts to A.
  await f.schedules.update('u1', created.id, 1, {...input, title: '新标题'}, authority)
  await f.space.sync()
  const ours = await f.work.changes()
  assert.equal(f.work.editPending(definitionKey(created.id)), true)
  await f.schedules.update('u2', created.id, 2, input, authority)
  await f.space.sync()
  // B reads back: the revert stays and goes out again.
  await f.work.apply(ours.map(op => ({op, from: 'mac', own: true})))
  await f.space.sync()
  assert.equal(f.schedules.get(created.id).title, input.title)
  const resent = await f.work.changes()
  assert.equal(resent.length, 1)
  assert.equal((resent[0] as {def: {title: string}}).def.title, input.title)
}))

test('schedule.run_now from a phone takes up a phone edit first instead of refusing it as changed', () => fixture(async f => {
  const created = await f.schedules.create('c1', input, authority)
  await f.space.sync()
  await f.readBack()
  const host = {schedules: f.schedules, spaceSchedules: f.space, scheduledTaskTick: () => Promise.resolve()} as unknown as PersonalAgentHost
  const def = f.work.item(definitionKey(created.id))!.def as SharedDefinition
  // Edited on the phone a moment ago, before this desktop's next mirroring pass.
  const edited = {...def, goal: '说明天的日程'}
  await f.remote('iphone', {type: 'schedule.define', schedule: created.id, def: edited})
  assert.equal((await serveScheduleRunNow(host, {schedule: created.id, def_hash: defHash(edited)})).status, 'started')
  assert.equal(f.schedules.get(created.id).goal, '说明天的日程')
}))
