import test from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import {mkdtemp, rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {initializeMemory, memoryOperation} from '../src/memory-substrate/store.js'
import {SPACE_SOURCE_INPUT_MAX, SPACE_SOURCE_RECEIPT_CAP} from '../src/memory-substrate/space-source-input.js'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js'
import type {ModelGateway} from '../src/model/model-gateway.js'
import {SourcesLogModel, type SourceInputItem, type SourceScope, type SourcesHost} from '../src/ledger-v2/sources-log.js'
import {OpLog, type LogModel, type LoggedOp, type Obj} from '../src/ledger-v2/op-log.js'
import {DerivedModel, derivedOpSchema} from '../src/ledger-v2/derived-log.js'
import type {DerivedResults} from '../src/personal-agent/derived-results.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'

// Review of the phone → desktop `sources` sync (docs/specs/space-source-sync.md): data loss and deadlock regressions.

const prefix = 'personal:fixture:', consumer = 'desktop-model'
const iso = (ms: number): string => new Date(ms).toISOString()

/** The phone's side of the log as clients/flutter/lib/sync/sources_log.dart writes it: ops out, no state kept. */
class PhoneWriter implements LogModel {
  queue: Obj[] = []
  state: Obj = {}
  async changes(): Promise<Obj[]> { const out = this.queue; this.queue = []; return out }
  async apply(): Promise<void> {}
  snapshot(): Obj { return {} }
  async restore(): Promise<void> {}
  erases(): boolean { return false }
  valid(): boolean { return true }
}

class Host implements SourcesHost {
  items: SourceInputItem[] = []
  async receiveSourceInputs(_scope: SourceScope, items: readonly SourceInputItem[]): Promise<void> { this.items.push(...items) }
}

const fact = (id: string, resource: string, at: number): Obj => ({id, type: 'source.fact', source_id: 'chat-1', grant_revision: 1, resource_id: resource, source_version: 'v1',
  source_kind: 'im', group: 'nova', text: 'text of ' + resource, relation: 'self', occurred_at: iso(at), fetched_at: iso(at)})

test('a phone delete makes the desktop, which holds the whole state, compact: a desktop joining later still gets every remaining fact', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring(), now = Date.now()
  const phoneModel = new PhoneWriter()
  // The phone owns background work: its periodic snapshot would hold nothing, so it must never write one either.
  const phone = OpLog.open({name: 'sources', space: 'space-1', model: phoneModel, options: {identity: new FakeIdentity('dev-phone', keys), owner: false, save: () => {}}})
  const host = new Host(), desktop = new SourcesLogModel(host, 'space-1', null)
  const mac = OpLog.open({name: 'sources', space: 'space-1', model: desktop, options: {identity: new FakeIdentity('dev-mac', keys), owner: false, ownerNow: () => false, save: () => {}}})

  phoneModel.queue.push({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'a', now - 60000), fact('f2', 'b', now - 50000))
  await phone.sync(hub.as('dev-phone'))
  await mac.sync(hub.as('dev-mac'))
  assert.equal(hub.snapshot, null)

  phoneModel.queue.push({id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'a'})
  await phone.sync(hub.as('dev-phone'))
  assert.equal(hub.snapshot, null, 'the phone never compacts the log it holds nothing of')
  await mac.sync(hub.as('dev-mac'))
  assert.ok(hub.snapshot !== null, 'the desktop compacts after a phone delete')
  assert.equal(hub.entries.length, 0)
  assert.ok(!hub.plaintext().includes('text of a'), 'the deleted text left the hub')

  const laterHost = new Host()
  const later = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(laterHost, 'space-1', null), options: {identity: new FakeIdentity('dev-mac-2', keys), save: () => {}}})
  await later.sync(hub.as('dev-mac-2'))
  assert.deepEqual(laterHost.items.map(item => item.opId), ['g1', 'f2'])
})

test('more than one call\'s worth of inputs from one sender all land, in order (no ZodError that would stop the cursor)', async () => {
  const root = await mkdtemp(join(tmpdir(), 'nova-space-source-page-'))
  const gateway: ModelGateway = {async *stream() { /* not used */ }, complete: () => Promise.resolve({text: '{"entries":[]}'})}
  const memory = new SubstrateMemoryResource({client: new MemoryLedgerClient(join(root, 'memory.sqlite')), userId: 'page', gateway, model: 'fixture', personalMemoryEnabled: false})
  try {
    await memory.open()
    const now = Date.now(), count = SPACE_SOURCE_INPUT_MAX + 300
    const items = [{opId: 'g1', input: {kind: 'grant', source_id: 'chat-1', revision: 1, allow_upload: true, allow_processing: true}}]
    for (let i = 0; i < count; i++) items.push({opId: 'f' + i, input: {kind: 'source_fact', source_id: 'chat-1', grant_revision: 1, resource_id: 'r' + i, source_version: 'v1', source_kind: 'im', text: 'fact ' + i, relation: 'self', occurred_at: iso(now - (count - i) * 1000)} as never})
    const results = await memory.receiveSpaceSourceInputs({space: 'space-1', sender: 'phone'}, items)
    assert.equal(results.length, items.length)
    assert.deepEqual(results.filter(result => result.error !== undefined), [])
    assert.deepEqual(results.map(result => result.op_id), items.map(item => item.opId))
  } finally { await memory.close(); await rm(root, {recursive: true, force: true}) }
})

function ledger() {
  const db = new DatabaseSync(':memory:'); initializeMemory(db)
  const send = (op: string, input: unknown) => (memoryOperation(db, 'space_source_inputs', {prefix, space: 'space', sender: 'phone', provider: '', consumer, items: [{op_id: op, input}]}) as {error?: string, result?: Record<string, unknown>}[])[0]!
  assert.equal(send('grant', {kind: 'grant', source_id: 'calendar-1', revision: 1, allow_upload: true, allow_processing: true}).error, undefined)
  return {db, send}
}

test('a phone clock ahead of the desktop does not lose its facts', () => {
  const {db, send} = ledger()
  try {
    const ahead = Date.now() + 20 * 60000
    const result = send('ahead', {kind: 'source_fact', source_id: 'calendar-1', grant_revision: 1, resource_id: 'event', source_version: 'v1', source_kind: 'calendar', text: 'Dentist', relation: 'unknown', occurred_at: iso(ahead), fetched_at: iso(ahead)})
    assert.equal(result.error, undefined)
    assert.equal(result.result?.retained, true)
  } finally { db.close() }
})

test('a deleted or replaced phone fact counts as retired for the Timeline, so its card is withdrawn', () => {
  const {db, send} = ledger()
  try {
    const at = iso(Date.now() - 60000)
    const event = (version: string, text: string) => ({kind: 'source_fact', source_id: 'calendar-1', grant_revision: 1, resource_id: 'event', source_version: version, source_kind: 'calendar', text, relation: 'unknown', occurred_at: at})
    const first = send('v1', event('v1', 'Dentist 10:00')).result!.evidence_id as string
    assert.deepEqual(memoryOperation(db, 'timeline_retired', {ids: [first]}), [])
    const second = send('v2', event('v2', 'Dentist 11:00')).result!.evidence_id as string
    assert.deepEqual(memoryOperation(db, 'timeline_retired', {ids: [first, second]}), [first], 'the replaced version is gone')
    send('drop', {kind: 'delete_fact', source_id: 'calendar-1', resource_id: 'event'})
    assert.deepEqual(memoryOperation(db, 'timeline_retired', {ids: [second]}), [second], 'the deleted fact is gone')
  } finally { db.close() }
})

test('a timeline too large for one entry lists fewer cards, and every card sent is one it lists', async () => {
  const fixture = JSON.parse(readFileSync(new URL('../../../clients/flutter/test/sync/fixtures/derived-ops.json', import.meta.url), 'utf8')) as {ops: Obj[]}
  const base = fixture.ops.find(op => op.type === 'derived.card.set')!
  const card = (id: string) => ({card_id: id, card: base.card, refs: [], feishu_refs: [], foreign_refs: 0})
  const cards = Array.from({length: 40}, (_, i) => card('card-' + String(i).padStart(3, '0') + '-' + 'x'.repeat(100)))
  const results: DerivedResults = {cards: cards as never, timeline: {local_date: '2026-12-10', card_ids: cards.map(c => c.card_id)}, profile: null}
  const one = Buffer.byteLength(JSON.stringify({type: 'derived.card.set', publisher: 'dev-mac', version: '0123456789abcdef', ...cards[0]})) + 64
  const m = new DerivedModel({device: 'dev-mac', results: async () => results, allows: () => true, budget: Math.max(one, 2000)}, null)
  const ops = await m.changes()
  const timeline = ops.find(op => op.type === 'derived.timeline.set')
  assert.ok(timeline, 'a shorter timeline still goes out')
  const listed = timeline.card_ids as string[]
  assert.ok(listed.length > 0 && listed.length < cards.length)
  assert.deepEqual(ops.filter(op => op.type === 'derived.card.set').map(op => op.card_id).sort(), [...listed].sort())
})

test('a removed member\'s published results are forgotten', async () => {
  const m = new DerivedModel({device: 'dev-mac', results: async () => null, allows: () => false, budget: 60000}, null)
  const logged = (op: Obj, from: string): LoggedOp => ({op: {...op, n: 1, at: new Date().toISOString()}, from, own: false})
  await m.apply([logged({type: 'derived.profile.clear', publisher: 'dev-old', generation: 1}, 'dev-old'), logged({type: 'derived.profile.clear', publisher: 'dev-mac-2', generation: 1}, 'dev-mac-2')])
  assert.ok(m.publisher('dev-old'))
  assert.equal(m.forget(new Set(['dev-mac', 'dev-mac-2'])), true)
  assert.equal(m.publisher('dev-old'), null)
  assert.ok(m.publisher('dev-mac-2'))
  assert.equal(m.forget(new Set(['dev-mac', 'dev-mac-2'])), false)
})

test('a desktop that was offline while a delete was compacted deletes the fact itself on restore', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring(), now = Date.now()
  const phoneModel = new PhoneWriter()
  const phone = OpLog.open({name: 'sources', space: 'space-1', model: phoneModel, options: {identity: new FakeIdentity('dev-phone', keys), save: () => {}}})
  const hostA = new Host(), hostB = new Host()
  const a = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(hostA, 'space-1', null), options: {identity: new FakeIdentity('dev-a', keys), save: () => {}}})
  const b = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(hostB, 'space-1', null), options: {identity: new FakeIdentity('dev-b', keys), save: () => {}}})
  phoneModel.queue.push({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'a', now - 60000), fact('f2', 'b', now - 50000),
    {id: 'g2', type: 'source.grant', source_id: 'calendar-1', revision: 1}, {...fact('f3', 'e', now - 40000), source_id: 'calendar-1', source_kind: 'calendar'})
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  await b.sync(hub.as('dev-b'))
  hostB.items = []
  // B is offline: the phone deletes one fact and a whole source, A compacts both deletes away.
  phoneModel.queue.push({id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'a'}, {id: 'd2', type: 'source.delete_source', source_id: 'calendar-1'})
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  assert.ok(hub.snapshot !== null && hub.floorSeq > 0)
  await b.sync(hub.as('dev-b'))
  const inputs = hostB.items.map(item => item.input)
  assert.ok(inputs.some(input => input.kind === 'delete_fact' && input.resource_id === 'a'), 'the fact deleted meanwhile is deleted here')
  assert.ok(inputs.some(input => input.kind === 'delete_source' && input.source_id === 'calendar-1'), 'the source deleted meanwhile is deleted here')
  assert.ok(!inputs.some(input => input.kind === 'delete_fact' && input.resource_id === 'b'))
})

test('the receipt cap never stops a delete', () => {
  const {db, send} = ledger()
  try {
    const at = iso(Date.now() - 60000)
    const first = send('v1', {kind: 'source_fact', source_id: 'calendar-1', grant_revision: 1, resource_id: 'event', source_version: 'v1', source_kind: 'calendar', text: 'Dentist', relation: 'unknown', occurred_at: at})
    const actor = String(db.prepare('SELECT scope FROM space_source_receipts').get()!.scope), insert = db.prepare('INSERT INTO space_source_receipts VALUES(?,?,?,?,?)')
    db.exec('BEGIN'); for (let i = 0; i < SPACE_SOURCE_RECEIPT_CAP; i++) insert.run(actor, 'live-' + i, 'h', '{}', Date.now()); db.exec('COMMIT')
    assert.equal(send('drop', {kind: 'delete_fact', source_id: 'calendar-1', resource_id: 'event'}).error, undefined)
    // Deletes do not count toward the cap: once the live receipts age out a new fact is taken again, whatever deletes came.
    for (let i = 0; i < 3; i++) send('again-' + i, {kind: 'delete_fact', source_id: 'calendar-1', resource_id: 'event'})
    db.prepare("DELETE FROM space_source_receipts WHERE op_id LIKE 'live-%' AND rowid % 2 = 0").run()
    assert.equal(send('next', {kind: 'source_fact', source_id: 'calendar-1', grant_revision: 1, resource_id: 'next', source_version: 'v1', source_kind: 'calendar', text: 'Gym', relation: 'unknown', occurred_at: at}).error, undefined)
    assert.deepEqual(memoryOperation(db, 'timeline_retired', {ids: [first.result!.evidence_id as string]}), [first.result!.evidence_id])
  } finally { db.close() }
})

test('a profile an older desktop published without feishu_refs still reads', () => {
  const fixture = JSON.parse(readFileSync(new URL('../../../clients/flutter/test/sync/fixtures/derived-ops.json', import.meta.url), 'utf8')) as {ops: Obj[]}
  const op = structuredClone(fixture.ops.find(o => o.type === 'derived.profile.set')!)
  for (const section of ['work', 'interests', 'keywords']) for (const entry of (op.profile as Obj)[section] as Obj[]) delete entry.feishu_refs
  assert.equal(derivedOpSchema.safeParse(op).success, true)
})

test('a restore deletes nothing that merely aged out of retention', async () => {
  const now = Date.now(), host = new Host()
  const model = new SourcesLogModel(host, 'space-1', null, () => now)
  const logged = (op: Obj): LoggedOp => ({op: {...op, n: 1, at: iso(now)}, from: 'phone', own: false})
  await model.apply([logged({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}), logged(fact('f-old', 'old', now - 29.9 * 86_400_000)), logged(fact('f-new', 'new', now - 60000))])
  // Later: the old fact passed 30 days, so a snapshot written now lacks it; the phone never deleted it.
  const later = new SourcesLogModel(new Host(), 'space-1', null, () => now + 86_400_000)
  await later.apply([logged({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}), logged(fact('f-new', 'new', now - 60000))])
  const snapshot = later.snapshot()
  const aged = new SourcesLogModel(host, 'space-1', structuredClone(model.state), () => now + 86_400_000)
  host.items = []
  await aged.restore(snapshot)
  assert.deepEqual(host.items.filter(item => item.input.kind === 'delete_fact'), [])
})

test('a fact deleted just before it expired is still deleted by a desktop restoring after it expired', async () => {
  const day = 86_400_000, t0 = Date.now()
  let clock = t0
  const logged = (op: Obj): LoggedOp => ({op: {...op, n: 1, at: iso(clock)}, from: 'phone', own: false})
  const grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}
  const old = fact('f-old', 'old', t0 - 30 * day + 60000)
  const offline = new SourcesLogModel(new Host(), 'space-1', null, () => clock)
  await offline.apply([logged(grant), logged(old)])
  const online = new SourcesLogModel(new Host(), 'space-1', null, () => clock)
  await online.apply([logged(grant), logged(old), logged({id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'old'})])
  clock = t0 + 2 * 60000
  const snapshot = online.snapshot()
  const host = new Host(), back = new SourcesLogModel(host, 'space-1', structuredClone(offline.state), () => clock)
  await back.restore(snapshot)
  assert.deepEqual(host.items.filter(item => item.input.kind === 'delete_fact').map(item => item.input.resource_id), ['old'])
})

test('a malformed tombstone deletes nothing', async () => {
  const now = Date.now(), host = new Host()
  const logged = (op: Obj): LoggedOp => ({op: {...op, n: 1, at: iso(now)}, from: 'phone', own: false})
  const held = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await held.apply([logged({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}), logged(fact('f1', 'a', now - 60000))])
  const snapshot = structuredClone(held.snapshot()) as {senders: Record<string, Record<string, {facts: Obj, deleted?: unknown}>>}
  delete snapshot.senders.phone!['chat-1']!.facts.a
  snapshot.senders.phone!['chat-1']!.deleted = {a: [now]}
  await new SourcesLogModel(host, 'space-1', structuredClone(held.state), () => now).restore(snapshot as unknown as Obj)
  assert.deepEqual(host.items.filter(item => item.input.kind === 'delete_fact'), [])
})
