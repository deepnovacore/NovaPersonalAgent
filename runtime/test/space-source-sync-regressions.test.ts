import test from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import {mkdtemp, rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {initializeMemory, memoryOperation} from '../src/memory-substrate/store.js'
import {SPACE_SOURCE_INPUT_MAX} from '../src/memory-substrate/space-source-input.js'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js'
import type {ModelGateway} from '../src/model/model-gateway.js'
import {SourcesLogModel, type SourceInputItem, type SourceScope, type SourcesHost} from '../src/ledger-v2/sources-log.js'
import {OpLog, type LogModel, type LoggedOp, type Obj} from '../src/ledger-v2/op-log.js'
import {DerivedModel} from '../src/ledger-v2/derived-log.js'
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
