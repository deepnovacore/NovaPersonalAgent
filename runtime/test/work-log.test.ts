import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import {resolve} from 'node:path'
import {OpLog, type Obj} from '../src/ledger-v2/op-log.js'
import {WORK_KEEP_FINISHED, WorkModel, credentialKey, scheduleKey, taskKey} from '../src/ledger-v2/work-log.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'

// 16-work-log-spec.md on the desktop: the shared vectors, and two devices on the in-process hub.

interface Vectors {scenarios: {name: string, ops: {from: string, op: Obj}[], items: Obj}[]}
const vectorsPath = resolve(import.meta.dirname, '../../../tests/fixtures/work-log/v1/vectors.json')

const task = (id: string, executor: string): Obj =>
  ({type: 'task.create', task: id, executor, spec: {tool: 'files.read'}, expires: '2026-12-03T09:00:00.000Z'})

test('shared vectors: every key ends with the expected winner and state', async () => {
  const {scenarios} = JSON.parse(await readFile(vectorsPath, 'utf8')) as Vectors
  assert.ok(scenarios.length >= 10)
  for (const scenario of scenarios) {
    const model = new WorkModel('z')
    await model.apply(scenario.ops.map(({from, op}) => ({op, from, own: false})))
    assert.deepEqual(model.snapshot().items, scenario.items, scenario.name)
  }
})

test('standing: pending until read back, then won; lost when the claim took no effect', async () => {
  const model = new WorkModel('e')
  await model.apply([{op: task('t1', 'e'), from: 'p', own: false}])
  assert.ok(model.write({type: 'task.claim', task: 't1'}))
  assert.deepEqual(model.claim(taskKey('t1')), {winner: null, standing: 'pending'})
  const [claim] = await model.changes()
  await model.apply([{op: claim!, from: 'e', own: true}])
  assert.deepEqual(model.claim(taskKey('t1')), {winner: 'e', standing: 'won'})

  // A claim on a task this device is not the executor of reads back without effect.
  const other = new WorkModel('x')
  await other.apply([{op: task('t2', 'e'), from: 'p', own: false}])
  other.write({type: 'task.claim', task: 't2'})
  const [mine] = await other.changes()
  await other.apply([{op: mine!, from: 'x', own: true}])
  assert.deepEqual(other.claim(taskKey('t2')), {winner: null, standing: 'lost'})
  assert.equal(other.write({type: 'task.claim'}), false)
})

function device(hub: FakeHub, keys: Keyring, name: string): {model: WorkModel, log: OpLog, round(): Promise<void>} {
  const model = new WorkModel(name)
  const log = OpLog.open({name: 'work', space: hub.space, model, options: {identity: new FakeIdentity(name, keys), save: () => {}, maxEntryBytes: hub.maxEntryBytes}})
  return {model, log, round: () => log.sync(hub.as(name))}
}

test('two devices claim the same scheduled run: both name the first one in hub order', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const a = device(hub, keys, 'a'), b = device(hub, keys, 'b')
  const slot = '2026-12-03T08:00:00.000Z', key = scheduleKey('briefing', slot)
  a.model.write({type: 'schedule.claim', schedule: 'briefing', slot})
  b.model.write({type: 'schedule.claim', schedule: 'briefing', slot})
  await b.round()
  await a.round()
  await b.round()
  assert.deepEqual(a.model.claim(key), {winner: 'b', standing: 'lost'})
  assert.deepEqual(b.model.claim(key), {winner: 'b', standing: 'won'})
  assert.deepEqual(a.model.snapshot(), b.model.snapshot())
})

test('a claim written offline arrives after another device won: lost', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const a = device(hub, keys, 'a'), b = device(hub, keys, 'b')
  const key = credentialKey('gmail', 4)
  a.model.write({type: 'credential.refresh.claim', credential: 'gmail', generation: 4})
  // b is offline: its claim waits in the model while a's is confirmed.
  b.model.write({type: 'credential.refresh.claim', credential: 'gmail', generation: 4})
  await a.round()
  assert.deepEqual(a.model.claim(key), {winner: 'a', standing: 'won'})
  await b.round()
  assert.deepEqual(b.model.claim(key), {winner: 'a', standing: 'lost'})
  await b.round()
  assert.deepEqual(b.model.claim(key), {winner: 'a', standing: 'lost'})
})

test('retention: the 1001st finished item drops the earliest; snapshot and restore agree', async () => {
  const model = new WorkModel('z')
  const ops = []
  for (let i = 0; i <= WORK_KEEP_FINISHED; i++) ops.push({op: {type: 'credential.refresh.claim', credential: 'c', generation: i}, from: 'a', own: false})
  ops.push({op: task('open-one', 'e'), from: 'p', own: false})
  await model.apply(ops)
  const items = model.snapshot().items as Obj
  assert.equal(items[credentialKey('c', 0)], undefined)
  assert.ok(items[credentialKey('c', 1)])
  assert.ok(items[credentialKey('c', WORK_KEEP_FINISHED)])
  assert.ok(items[taskKey('open-one')], 'open items are not counted')
  assert.equal(Object.keys(items).length, WORK_KEEP_FINISHED + 1)

  const copy = new WorkModel('y')
  await copy.restore(model.snapshot())
  assert.deepEqual(copy.snapshot(), model.snapshot())
  // Both go on dropping the same item.
  const next = {op: {type: 'credential.refresh.claim', credential: 'c', generation: 5000}, from: 'a', own: false}
  await model.apply([next])
  await copy.apply([next])
  assert.deepEqual(copy.snapshot(), model.snapshot())
  assert.equal((model.snapshot().items as Obj)[credentialKey('c', 1)], undefined)
})

test('standings stay true across restore, pruning and a second attempt', async () => {
  // A win on a key the restored snapshot no longer holds is dropped, not left as a won key with no winner.
  const model = new WorkModel('a')
  model.write({type: 'credential.refresh.claim', credential: 'gmail', generation: 1})
  const [claim] = await model.changes()
  await model.apply([{op: claim!, from: 'a', own: true}])
  assert.equal(model.claim(credentialKey('gmail', 1)).standing, 'won')
  await model.restore({items: {}, finished: 1001})
  assert.deepEqual(model.claim(credentialKey('gmail', 1)), {winner: null, standing: null})

  // Pruning keeps a pending claim, so the read-back that wins the key anew still reports `won`.
  const late = new WorkModel('a')
  late.write({type: 'credential.refresh.claim', credential: 'c', generation: 0})
  const [mine] = await late.changes()
  const ops = [{op: {type: 'credential.refresh.claim', credential: 'c', generation: 0}, from: 'b', own: false}]
  for (let i = 1; i <= WORK_KEEP_FINISHED; i++) ops.push({op: {type: 'credential.refresh.claim', credential: 'c', generation: i}, from: 'b', own: false})
  await late.apply(ops)
  assert.deepEqual(late.claim(credentialKey('c', 0)), {winner: null, standing: 'pending'})
  await late.apply([{op: mine!, from: 'a', own: true}])
  assert.deepEqual(late.claim(credentialKey('c', 0)), {winner: 'a', standing: 'won'})

  // Lost on a task meant for b; reassigned to a, the new claim waits again, and writing tells subscribers.
  const retry = new WorkModel('a')
  await retry.apply([{op: task('t', 'b'), from: 'p', own: false}])
  retry.write({type: 'task.claim', task: 't'})
  const [first] = await retry.changes()
  await retry.apply([{op: first!, from: 'a', own: true}])
  assert.equal(retry.claim(taskKey('t')).standing, 'lost')
  await retry.apply([{op: {type: 'task.reassign', task: 't', executor: 'a'}, from: 'p', own: false}])
  let told = 0
  retry.subscribe(() => { told += 1 })
  retry.write({type: 'task.claim', task: 't'})
  assert.equal(retry.claim(taskKey('t')).standing, 'pending')
  assert.equal(told, 1)

  // A repeat on a key this device already holds stays `won`: it cannot change the holder.
  const again = new WorkModel('a')
  again.write({type: 'credential.refresh.claim', credential: 'g', generation: 2})
  const [won] = await again.changes()
  await again.apply([{op: won!, from: 'a', own: true}])
  again.write({type: 'credential.refresh.claim', credential: 'g', generation: 2})
  assert.equal((again.state.claims as Obj)[credentialKey('g', 2)], 'won')
})

test('an op too large for one record is refused; a queued op survives a restart', async () => {
  const model = new WorkModel('a')
  assert.equal(model.write({...task('big', 'e'), spec: {text: 'x'.repeat(100 * 1024)}}), false)
  assert.deepEqual(model.state.unsent, [])

  // Offline: the write is saved at once through the engine, and a new model from that file still sends it.
  const hub = new FakeHub('space-1'), keys = new Keyring()
  let saved: Obj | null = null
  const options = {identity: new FakeIdentity('a', keys), save: (file: Obj) => { saved = file }, maxEntryBytes: hub.maxEntryBytes}
  const before = new WorkModel('a')
  const log = OpLog.open({name: 'work', space: hub.space, model: before, options})
  let saving: Promise<void> = Promise.resolve()
  before.onWrite = () => { saving = log.persist() }
  // Written while a round is running: saved once the round is done, with the op in the model or the engine.
  const round = log.sync(hub.as('a'))
  before.write({type: 'schedule.claim', schedule: 'briefing', slot: '2026-12-03T08:00:00.000Z'})
  await round
  await saving
  assert.ok(saved)
  const file = saved as unknown as {model: Obj}
  const after = new WorkModel('a', structuredClone(file.model))
  const again = OpLog.open({name: 'work', space: hub.space, model: after, options, file: structuredClone(saved) as never})
  await again.sync(hub.as('a'))
  assert.deepEqual(after.claim(scheduleKey('briefing', '2026-12-03T08:00:00.000Z')), {winner: 'a', standing: 'won'})
})

test('own claims a restored snapshot already holds settle: won if held here, else lost; a claim sent again still waits', () => {
  const model = new WorkModel('mac')
  const lost = {type: 'task.claim', task: 'gone'}, again = {type: 'schedule.claim', schedule: 's', slot: '2026-12-04T08:00:00.000Z'}
  assert.ok(model.write(lost))
  assert.ok(model.write(again))
  assert.equal(model.claim(taskKey('gone')).standing, 'pending')
  // Both were covered by a snapshot, and the schedule claim is queued once more.
  void model.changes()
  assert.ok(model.write(again))
  model.settled([{...lost, n: 1}, {...again, n: 2}])
  assert.equal(model.claim(taskKey('gone')).standing, 'lost')
  assert.equal(model.claim(scheduleKey('s', '2026-12-04T08:00:00.000Z')).standing, 'pending')
})
