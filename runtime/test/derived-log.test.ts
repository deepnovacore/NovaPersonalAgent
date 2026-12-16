import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {DerivedModel, derivedOpSchema, type PublisherState} from '../src/ledger-v2/derived-log.js'
import {opBudget, OpLog, type LoggedOp, type Obj} from '../src/ledger-v2/op-log.js'
import type {DerivedResults} from '../src/personal-agent/derived-results.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'
import {repoFile} from './support/repo-file.js'

// docs/specs/space-source-sync.md Phase 3: the desktop publishes its Timeline and profile to the `derived` log.

const fixture = JSON.parse(readFileSync(repoFile('clients/flutter/test/sync/fixtures/derived-ops.json'), 'utf8')) as {from: string, ops: Obj[]}
const fixtureOp = (type: string): Obj => structuredClone(fixture.ops.find(op => op.type === type)!)
const fixtureCard = fixtureOp('derived.card.set'), fixtureProfile = fixtureOp('derived.profile.set')

const card = (id: string, title = '{user}明天要去看房') => ({card_id: id, card: {...fixtureCard.card, title}, refs: fixtureCard.refs as string[], feishu_refs: fixtureCard.feishu_refs as string[], foreign_refs: 1})
const results = (cards = [card('c1'), card('c2')], profile: Obj | 'cleared' | null = fixtureProfile.profile): DerivedResults =>
  ({cards, timeline: {local_date: '2026-12-10', opening: '{user}明天有两件事。', card_ids: cards.map(c => c.card_id)}, profile: profile as DerivedResults['profile']})

function model(over: {results?: () => Promise<DerivedResults | null>, allows?: () => boolean, budget?: number, device?: string} = {}) {
  let current: DerivedResults | null = results(), calls = 0
  const m = new DerivedModel({device: over.device ?? 'dev-mac', results: over.results ?? (async () => { calls++; return current }), allows: over.allows ?? (() => true), budget: over.budget ?? opBudget()})
  return {m, set: (value: DerivedResults | null) => { current = value }, calls: () => calls}
}
let n = 0
const logged = (op: Obj, from: string, own = false): LoggedOp => ({op: {...op, n: ++n, at: new Date().toISOString()}, from, own})
/** The keys of each op type, as the fixture the Dart side reads has them. */
const shape = (op: Obj) => [op.type, Object.keys(op).filter(key => key !== 'opening').sort().join(',')]

test('publishes one op per card, then the timeline, then the profile; every op meets the shared shapes', async () => {
  const {m} = model()
  const ops = await m.changes()
  assert.deepEqual(ops.map(op => op.type), ['derived.card.set', 'derived.card.set', 'derived.timeline.set', 'derived.profile.set'])
  for (const op of ops) {
    assert.ok(derivedOpSchema.safeParse(op).success, `${String(op.type)} meets the op shape`)
    assert.equal(op.publisher, 'dev-mac')
    assert.ok(Buffer.byteLength(JSON.stringify(op)) <= opBudget(), 'one op fits an entry')
  }
  const fixtureShapes = new Map(fixture.ops.map(shape) as [string, string][])
  for (const op of ops) assert.equal(shape(op)[1], fixtureShapes.get(op.type as string), `${String(op.type)} has the fixture's keys`)
  assert.deepEqual(ops[2], {type: 'derived.timeline.set', publisher: 'dev-mac', generation: 1, local_date: '2026-12-10', opening: '{user}明天有两件事。', card_ids: ['c1', 'c2']})
  assert.equal(ops[3]!.generation, 1)
  assert.deepEqual(await m.changes(), [], 'nothing changed: nothing sent')
})

test('only changes go out: a changed card, a withdrawn one after the timeline, a new profile generation', async () => {
  const {m, set} = model()
  await m.changes()
  set(results([card('c1', '{user}改到后天看房')]))
  const ops = await m.changes()
  assert.deepEqual(ops.map(op => [op.type, op.card_id ?? op.generation]), [['derived.card.set', 'c1'], ['derived.timeline.set', 2], ['derived.card.delete', 'c2']])
  set(results([card('c1', '{user}改到后天看房')], {...fixtureProfile.profile as Obj, about: '{user}搬完家了。'}))
  assert.deepEqual((await m.changes()).map(op => [op.type, op.generation]), [['derived.profile.set', 2]])
  set(results([card('c1', '{user}改到后天看房')], null))
  assert.deepEqual(await m.changes(), [], 'no profile now: the published one stays')
})

test('a cleared profile is withdrawn once; an unknown one never is', async () => {
  const {m, set} = model()
  const first = await m.changes()
  await m.apply(first.map(op => logged(op, 'dev-mac', true)))
  set(results(undefined, null))
  assert.deepEqual(await m.changes(), [], 'unknown: nothing sent, the published one stays')
  set(results(undefined, 'cleared'))
  const ops = await m.changes()
  assert.deepEqual(ops, [{type: 'derived.profile.clear', publisher: 'dev-mac', generation: 2}])
  assert.ok(derivedOpSchema.safeParse(ops[0]).success)
  assert.deepEqual(await m.changes(), [], 'already cleared: nothing more')
  const clear = logged(ops[0]!, 'dev-mac', true)
  await m.apply([clear])
  assert.equal(m.publisher('dev-mac')!.profile, null)
  assert.equal((m.snapshot() as {publishers: Record<string, PublisherState>}).publishers['dev-mac']!.profile, null)
  assert.equal(m.erases(clear.op), true, 'the old profile leaves the hub')
  set(results())
  assert.deepEqual((await m.changes()).map(op => [op.type, op.generation]), [['derived.profile.set', 3]], 'a new profile after a clear is sent again')
  const never = model()
  never.set(results(undefined, 'cleared'))
  assert.ok(!(await never.m.changes()).some(op => String(op.type).startsWith('derived.profile')), 'nothing published: nothing to clear')
})

test('nothing is computed or sent while another device updates the Timeline, or when the results cannot be read', async () => {
  let allowed = false
  const gated = model({allows: () => allowed})
  assert.deepEqual(await gated.m.changes(), [])
  assert.equal(gated.calls(), 0)
  allowed = true
  assert.equal((await gated.m.changes()).length, 4)
  const none = model()
  none.set(null)
  assert.deepEqual(await none.m.changes(), [])
  const failing = model({results: async () => { throw Error('boom') }})
  assert.deepEqual(await failing.m.changes(), [])
})

test('a card too large for one entry is left out of the timeline', async () => {
  const big = card('big')
  big.card = {...big.card, facts: [{text: 'x'.repeat(160)}, {text: 'y'.repeat(160)}, {text: 'z'.repeat(160)}]}
  const budget = Buffer.byteLength(JSON.stringify({type: 'derived.card.set', publisher: 'dev-mac', version: '0123456789abcdef', ...card('c1')})) + 64
  const m = new DerivedModel({device: 'dev-mac', results: async () => results([card('c1'), big], null), allows: () => true, budget})
  const ops = await m.changes()
  assert.deepEqual(ops.filter(op => op.type === 'derived.card.set').map(op => op.card_id), ['c1'])
  assert.deepEqual(ops.find(op => op.type === 'derived.timeline.set')!.card_ids, ['c1'])
})

test('apply keeps each publisher\'s results and drops an op whose publisher is not its author', async () => {
  const {m} = model()
  await m.apply(fixture.ops.map(op => logged(op, fixture.from)))
  await m.apply([logged({...fixtureCard, card_id: 'forged'}, 'dev-phone'), logged({...fixtureOp('derived.timeline.set'), publisher: 'dev-phone'}, 'dev-mac')])
  const mac = m.publisher('dev-mac')!
  assert.deepEqual(Object.keys(mac.cards), [fixtureCard.card_id])
  assert.equal(mac.timeline!.generation, 3)
  assert.equal(mac.profile!.generation, 2)
  assert.equal(m.publisher('dev-phone'), null, 'a forged op is dropped')
  assert.equal('n' in mac.cards[fixtureCard.card_id as string]!, false, 'kept without the engine counter')
  assert.equal(typeof mac.timeline!.at, 'string', 'the hub time stays: phones show when it was updated')
  await m.apply([logged({type: 'derived.card.delete', publisher: 'dev-mac', card_id: fixtureCard.card_id}, 'dev-mac')])
  assert.deepEqual(m.publisher('dev-mac')!.cards, {})
})

test('erases: a withdrawn card, and an own set that replaced an earlier one', async () => {
  const {m} = model()
  const first = logged(fixtureCard, 'dev-mac', true), again = logged({...fixtureCard, version: 'other'}, 'dev-mac', true), timeline = logged(fixtureOp('derived.timeline.set'), 'dev-mac', true)
  await m.apply([first, timeline])
  await m.apply([again])
  assert.equal(m.erases(first.op), false)
  assert.equal(m.erases(timeline.op), false)
  assert.equal(m.erases(again.op), true)
  assert.equal(m.erases(fixtureOp('derived.card.delete')), true)
  const other = logged({...fixtureCard, version: 'third'}, 'dev-mac', false)
  await m.apply([other])
  assert.equal(m.erases(other.op), false, 'only own ops leave the hub through this device')
})

test('snapshot holds each publisher\'s current results; restore keeps only what each stated for itself', async () => {
  const {m} = model()
  await m.apply(fixture.ops.map(op => logged(op, fixture.from)))
  const snapshot = m.snapshot()
  const forged = structuredClone(snapshot) as {publishers: Record<string, Obj>}
  forged.publishers['dev-phone'] = structuredClone(forged.publishers['dev-mac']!)
  const other = model()
  await other.m.restore(forged)
  assert.deepEqual(other.m.publisher('dev-mac'), m.publisher('dev-mac'))
  assert.deepEqual(other.m.publisher('dev-phone'), {cards: {}, timeline: null, profile: null})
  const restored = other.m.publisher('dev-mac')!
  for (const op of [...Object.values(restored.cards), restored.timeline!, restored.profile!]) assert.equal(typeof op.at, 'string', `${String(op.type)} keeps its hub time through a snapshot`)
  // A snapshot written without times (an older writer) still restores.
  const bare = structuredClone(snapshot) as {publishers: Record<string, {timeline: Obj}>}
  delete bare.publishers['dev-mac']!.timeline.at
  await other.m.restore(bare)
  assert.equal(other.m.publisher('dev-mac')!.timeline!.generation, 3)
})

test('through the hub: what the desktop publishes is what a reader holds for it', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring(), mac = new FakeIdentity('dev-mac', keys), phone = new FakeIdentity('dev-phone', keys)
  const writer = model()
  await OpLog.open({name: 'derived', space: 'space-1', model: writer.m, options: {identity: mac, save: () => {}}}).sync(hub.as('dev-mac'))
  const reader = new DerivedModel({device: 'dev-phone', results: async () => null, allows: () => false, budget: opBudget()})
  await OpLog.open({name: 'derived', space: 'space-1', model: reader, options: {identity: phone, save: () => {}}}).pull(hub.as('dev-phone'))
  const held = reader.publisher('dev-mac')!
  assert.deepEqual(Object.keys(held.cards).sort(), ['c1', 'c2'])
  assert.deepEqual(held.timeline!.card_ids, ['c1', 'c2'])
  assert.equal((held.profile!.profile as Obj).about, (fixtureProfile.profile as Obj).about)
})
