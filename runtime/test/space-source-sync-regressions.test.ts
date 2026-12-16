import test from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import {mkdtemp, realpath, rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {initializeMemory, memoryOperation} from '../src/memory-substrate/store.js'
import {SPACE_SOURCE_INPUT_MAX, SPACE_SOURCE_INPUT_PAGE, SPACE_SOURCE_RECEIPT_CAP} from '../src/memory-substrate/space-source-input.js'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js'
import type {ModelGateway} from '../src/model/model-gateway.js'
import {SourcesLogModel, type SourceInputItem, type SourceScope, type SourcesHost} from '../src/ledger-v2/sources-log.js'
import {OpLog, type LogModel, type LoggedOp, type Obj} from '../src/ledger-v2/op-log.js'
import {DerivedModel, derivedOpSchema} from '../src/ledger-v2/derived-log.js'
import type {DerivedResults} from '../src/personal-agent/derived-results.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'
import {repoFile} from './support/repo-file.js'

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
  // The memory repository refuses symlinked ancestors, and a temporary directory may be one.
  const root = await mkdtemp(join(await realpath(tmpdir()), 'nova-space-source-page-'))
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
  const fixture = JSON.parse(readFileSync(repoFile('clients/flutter/test/sync/fixtures/derived-ops.json'), 'utf8')) as {ops: Obj[]}
  const base = fixture.ops.find(op => op.type === 'derived.card.set')!
  const card = (id: string) => ({card_id: id, card: base.card, refs: [], feishu_refs: [], foreign_refs: 0})
  const cards = Array.from({length: 40}, (_, i) => card('card-' + String(i).padStart(3, '0') + '-' + 'x'.repeat(100)))
  const results: DerivedResults = {cards: cards, timeline: {local_date: '2026-12-10', card_ids: cards.map(c => c.card_id)}, profile: null}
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
  const fixture = JSON.parse(readFileSync(repoFile('clients/flutter/test/sync/fixtures/derived-ops.json'), 'utf8')) as {ops: Obj[]}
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

// ---- snapshot reconcile: a desktop offline while deletes were compacted away (board: sources-reconcile-1212) ----

/** A desktop's memory ledger as the host feeds it: one sender's inputs in slices, as resource.ts sends them. */
class LedgerHost implements SourcesHost {
  db = new DatabaseSync(':memory:')
  slices = 0
  /** Throws on this slice number once (1-based), as a store that failed mid-restore. */
  failAt = 0
  constructor() { initializeMemory(this.db) }
  async receiveSourceInputs(scope: SourceScope, items: readonly SourceInputItem[]): Promise<void> {
    for (let start = 0; start < items.length; start += SPACE_SOURCE_INPUT_PAGE) {
      if (++this.slices === this.failAt) { this.failAt = 0; throw Error('personal_memory_unavailable') }
      const slice = items.slice(start, start + SPACE_SOURCE_INPUT_PAGE)
      memoryOperation(this.db, 'space_source_inputs', {prefix, space: scope.space, sender: scope.sender, provider: '', consumer, items: slice.map(item => ({op_id: item.opId, input: item.input}))})
    }
  }
  /** The evidence a phone resource became here (the newest one). */
  evidence(resource: string): string {
    return String(this.db.prepare("SELECT id FROM memory_evidence WHERE json_extract(payload_json,'$.source_metadata.message_id')=? ORDER BY rowid DESC LIMIT 1").get(resource)!.id)
  }
  /** Whether the Timeline withdraws that evidence. */
  retired(id: string): boolean { return (memoryOperation(this.db, 'timeline_retired', {ids: [id]}) as string[]).includes(id) }
}

function space() {
  const hub = new FakeHub('space-1'), keys = new Keyring(), now = Date.now()
  const phoneModel = new PhoneWriter()
  const phone = OpLog.open({name: 'sources', space: 'space-1', model: phoneModel, options: {identity: new FakeIdentity('dev-phone', keys), save: () => {}}})
  const desktop = (device: string, host: SourcesHost, state: Obj | null = null, diagnostic?: (line: string) => void) =>
    OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(host, 'space-1', state, Date.now, diagnostic), options: {identity: new FakeIdentity(device, keys), save: () => {}}})
  return {hub, keys, now, phoneModel, phone, desktop}
}

test('a desktop offline while a phone delete was compacted away withdraws the fact from its Timeline on restore', async () => {
  const {hub, now, phoneModel, phone, desktop} = space()
  const hostA = new LedgerHost(), hostB = new LedgerHost()
  const a = desktop('dev-a', hostA), b = desktop('dev-b', hostB)
  // More facts than one slice, so the restore feeds B in several.
  const many = Array.from({length: SPACE_SOURCE_INPUT_PAGE + 20}, (_, i) => fact('m' + i, 'm' + i, now - 3_600_000 + i))
  phoneModel.queue.push({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'a', now - 60000), fact('f2', 'b', now - 50000),
    {id: 'g2', type: 'source.grant', source_id: 'calendar-1', revision: 1}, {...fact('f3', 'e', now - 40000), source_id: 'calendar-1', source_kind: 'calendar'}, ...many)
  for (let i = 0; i < 4; i++) await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  await b.sync(hub.as('dev-b'))
  const [factA, factB, factE] = [hostB.evidence('a'), hostB.evidence('b'), hostB.evidence('e')]
  assert.equal(hostB.retired(factA), false)
  // B is offline: the phone deletes one fact and a whole source, A compacts both deletes away.
  phoneModel.queue.push({id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'a'}, {id: 'd2', type: 'source.delete_source', source_id: 'calendar-1'})
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  assert.ok(hub.snapshot !== null && hub.floorSeq > 0 && hub.entries.length === 0, 'the deletes left the hub')
  // B comes back; its store fails on the second slice of the restore: nothing is deleted before every slice landed.
  hostB.failAt = hostB.slices + 2
  await assert.rejects(b.sync(hub.as('dev-b')))
  assert.equal(hostB.retired(factA), false, 'no delete before the whole snapshot landed')
  await b.sync(hub.as('dev-b'))
  assert.equal(hostB.retired(factA), true, 'the fact deleted meanwhile is withdrawn from the Timeline')
  assert.equal(hostB.retired(factE), true, 'the source deleted meanwhile is withdrawn')
  assert.equal(hostB.retired(factB), false)
  assert.equal(hostB.retired(hostB.evidence('m0')), false)
})

test('a fact deleted and then sent again is still there after the restore', async () => {
  const {hub, now, phoneModel, phone, desktop} = space()
  const hostB = new LedgerHost()
  const a = desktop('dev-a', new LedgerHost()), b = desktop('dev-b', hostB)
  phoneModel.queue.push({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'a', now - 60000))
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  await b.sync(hub.as('dev-b'))
  phoneModel.queue.push({id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'a'}, fact('f1-again', 'a', now - 60000))
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  assert.ok(hub.floorSeq > 0)
  await b.sync(hub.as('dev-b'))
  assert.equal(hostB.retired(hostB.evidence('a')), false)
})

test('a snapshot that cannot say what was deleted deletes nothing', async () => {
  const now = Date.now()
  const logged = (op: Obj): LoggedOp => ({op: {...op, n: 1, at: iso(now)}, from: 'phone', own: false})
  const held = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await held.apply([logged({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}), logged(fact('f1', 'a', now - 60000)), logged(fact('f2', 'b', now - 60000)),
    logged({id: 'g2', type: 'source.grant', source_id: 'calendar-1', revision: 1})])
  const good = held.snapshot()
  assert.equal(good.complete, true)
  /** The snapshot without fact `a` and source calendar-1, then spoiled by `spoil`. */
  const without = (spoil: (s: Obj) => void): Obj => {
    const s = structuredClone(good)
    delete s.senders.phone['chat-1'].facts.a
    delete s.senders.phone['calendar-1']
    s.entries -= 2
    spoil(s)
    return s
  }
  const cases: [string, Obj][] = [
    ['unknown_format', without(s => { delete s.format })],
    ['unknown_format', without(s => { s.format = 3 })],
    ['partial', without(s => { s.complete = false })],
    ['truncated', without(s => { s.entries += 1 })],
    ['truncated', without(s => { delete s.entries })],
    ['malformed', without(s => { delete s.cutoff })],
    ['malformed', without(s => { s.senders.phone['chat-1'].facts.b.resource_id = 'other' })],
    ['malformed', without(s => { s.senders.phone['chat-1'].facts.b = 'cut' })],
    ['malformed', without(s => { s.senders.phone['chat-1'].grant = {type: 'source.grant'} })],
  ]
  for (const [reason, snapshot] of cases) {
    const host = new Host(), lines: string[] = []
    const model = new SourcesLogModel(host, 'space-1', structuredClone(held.state), () => now, line => lines.push(line))
    await model.restore(snapshot)
    assert.deepEqual(host.items.filter(item => item.input.kind === 'delete_fact' || item.input.kind === 'delete_source'), [], reason)
    assert.deepEqual(lines, [`[sources] reconcile_skipped reason=${reason}`])
    // What it held stays known, and its own snapshots say they may lack facts.
    assert.ok('a' in (model.state).held.phone['chat-1'].facts)
    // Not published: it may be what was deleted.
    assert.ok(!('a' in ((model.snapshot()).senders.phone?.['chat-1']?.facts ?? {})))
    assert.equal(model.snapshot().complete, false)
    // A later complete snapshot still deletes it.
    const again = new Host()
    await new SourcesLogModel(again, 'space-1', structuredClone(model.state), () => now).restore(without(() => {}))
    assert.deepEqual(again.items.filter(item => item.input.kind === 'delete_fact').map(item => item.input.resource_id), ['a'], reason)
  }
  // The control: the same snapshot, complete, deletes both.
  const host = new Host()
  await new SourcesLogModel(host, 'space-1', structuredClone(held.state), () => now).restore(without(() => {}))
  assert.deepEqual(host.items.filter(item => item.input.kind === 'delete_fact' || item.input.kind === 'delete_source').map(item => item.input.resource_id ?? item.input.source_id), ['a', 'calendar-1'])
})

test('a desktop whose state may lack facts writes snapshots that say so, and a desktop restoring one deletes nothing', async () => {
  const {hub, keys, now, phoneModel, phone, desktop} = space()
  const hostB = new LedgerHost()
  // A kept its state from before the format (it may have restored an older phone's empty snapshot).
  const a = desktop('dev-a', new LedgerHost(), {senders: {}}), b = desktop('dev-b', hostB)
  phoneModel.queue.push({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'a', now - 60000))
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  await b.sync(hub.as('dev-b'))
  phoneModel.queue.push({id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'a'})
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  assert.ok(hub.floorSeq > 0)
  const lines: string[] = []
  const b2 = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(hostB, 'space-1', b.file.model, Date.now, line => lines.push(line)), file: b.file,
    options: {identity: new FakeIdentity('dev-b', keys), save: () => {}}})
  await b2.sync(hub.as('dev-b'))
  assert.deepEqual(lines, ['[sources] reconcile_skipped reason=partial'])
  assert.equal(hostB.retired(hostB.evidence('a')), false)
})

// ---- review round 1 ----

const day = 86_400_000
const log = (now: number) => (op: Obj): LoggedOp => ({op: {...op, n: 1, at: iso(now)}, from: 'phone', own: false})
const removals = (host: Host) => host.items.filter(item => item.input.kind === 'delete_fact' || item.input.kind === 'delete_source').map(item => String(item.input.resource_id ?? item.input.source_id))

test('a restoring desktop whose clock runs ahead deletes nothing the snapshot lists', async () => {
  const t0 = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}
  const writer = new SourcesLogModel(new Host(), 'space-1', null, () => t0)
  await writer.apply([grant, fact('f1', 'edge', t0 - 30 * day + 3_600_000)].map(log(t0)))
  const host = new Host(), ahead = new SourcesLogModel(host, 'space-1', structuredClone(writer.state), () => t0 + 2 * 3_600_000)
  await ahead.restore(writer.snapshot())
  assert.deepEqual(removals(host), [])
})

test('a fact a desktop dropped as expired on its own clock is not taken for deleted by a third desktop', async () => {
  const t0 = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, edge = fact('f1', 'edge', t0 - 30 * day + 3_600_000)
  const fast = new SourcesLogModel(new Host(), 'space-1', null, () => t0 + 2 * 3_600_000)
  await fast.apply([grant, fact('f2', 'new', t0 - 60000)].map(log(t0)))
  // A desktop whose clock runs behind restores the fast one's snapshot (which dropped `edge`), then writes its own.
  const slow = new SourcesLogModel(new Host(), 'space-1', null, () => t0 - 2 * 3_600_000)
  await slow.restore(fast.snapshot())
  const host = new Host(), third = new SourcesLogModel(host, 'space-1', null, () => t0)
  await third.apply([grant, edge, fact('f2', 'new', t0 - 60000)].map(log(t0)))
  await third.restore(slow.snapshot())
  assert.deepEqual(removals(host), [])
})

test('a restore that failed midway and is retried from a newer snapshot still deletes what the first attempt fed', async () => {
  const now = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}
  const a = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await a.apply([grant, fact('f1', 'x', now - 60000)].map(log(now)))
  const first = a.snapshot()
  await a.apply([{id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'x'}].map(log(now)))
  const newer = a.snapshot()
  let fail = true
  const host = new Host(), b = new SourcesLogModel({
    receiveSourceInputs: async (scope, items) => { await host.receiveSourceInputs(scope, items); if (fail) { fail = false; throw Error('personal_memory_unavailable') } },
  }, 'space-1', null, () => now)
  await assert.rejects(b.restore(first))
  assert.ok(host.items.some(item => item.opId === 'f1'), 'the first attempt fed x')
  await b.restore(newer)
  assert.deepEqual(removals(host), ['x'])
})

test('a source a desktop may lack is never taken for deleted, however long ago that began', async () => {
  const now = Date.now(), grant = (id: string) => ({id: 'g-' + id, type: 'source.grant', source_id: id, revision: 1})
  // A kept its state from before the format and never saw calendar-1; 31 days later its facts count as complete again.
  let clock = now
  const a = new SourcesLogModel(new Host(), 'space-1', {senders: {}}, () => clock)
  clock = now + 32 * day
  await a.apply([grant('chat-1'), fact('f1', 'x', now + 32 * day - 60000)].map(log(now)))
  const snapshot = a.snapshot()
  assert.equal(snapshot.complete, true)
  assert.equal(snapshot.sources_complete, false)
  const host = new Host(), b = new SourcesLogModel(host, 'space-1', null, () => now + 32 * day)
  await b.apply([grant('chat-1'), grant('calendar-1')].map(log(now)))
  await b.restore(snapshot)
  assert.deepEqual(removals(host), [])
  assert.ok('calendar-1' in (b.state).held.phone, 'it stays known')
  assert.deepEqual((b.snapshot()).senders.phone['calendar-1'].facts, {}, 'only its grant is published')
})

test('a snapshot that cannot be reconciled keeps the grant held for a listed source', async () => {
  const now = Date.now()
  const held = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await held.apply([{id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'a', now - 60000)].map(log(now)))
  const snapshot = structuredClone(held.snapshot())
  snapshot.senders.phone['chat-1'].grant = null
  snapshot.complete = false
  await held.restore(snapshot)
  assert.equal((held.state).senders.phone['chat-1'].grant?.id, 'g1')
})

test('an earlier version sent again after its delete was compacted away is live evidence, not the retired one', () => {
  const {db, send} = ledger()
  try {
    const at = iso(Date.now() - 60000)
    const event = (version: string, text: string) => ({kind: 'source_fact', source_id: 'calendar-1', grant_revision: 1, resource_id: 'event', source_version: version, source_kind: 'calendar', text, relation: 'unknown', occurred_at: at})
    send('v1', event('v1', 'Dentist 10:00'))
    const second = send('v2', event('v2', 'Dentist 11:00')).result!.evidence_id as string
    // The phone deleted v2 and sent v1 again; this desktop restores and sees only v1 again.
    const again = send('v1-again', event('v1', 'Dentist 10:00')).result!.evidence_id as string
    assert.deepEqual(memoryOperation(db, 'timeline_retired', {ids: [second, again]}), [second])
    const row = db.prepare('SELECT payload_json FROM memory_evidence WHERE id=?').get(again)!
    assert.equal((JSON.parse(String(row.payload_json)) as {raw_text: string | null}).raw_text, 'Dentist 10:00')
  } finally { db.close() }
})

// ---- review round 2 ----

test('a restore that failed midway and a restart still delete what the first attempt fed', async () => {
  const now = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}
  const a = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await a.apply([grant, fact('f1', 'x', now - 60000)].map(log(now)))
  const first = a.snapshot()
  await a.apply([{id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'x'}].map(log(now)))
  const newer = a.snapshot()
  const host = new Host()
  let saved: Obj | null = null
  const b = new SourcesLogModel({receiveSourceInputs: async (scope, items) => { await host.receiveSourceInputs(scope, items); throw Error('personal_memory_unavailable') }}, 'space-1', null, () => now)
  await assert.rejects(b.restore(first, () => { saved = structuredClone(b.state) }))
  // The process restarts from the file saved before the inputs went in.
  const restarted = new SourcesLogModel(host, 'space-1', saved, () => now)
  await restarted.restore(newer)
  assert.deepEqual(removals(host), ['x'])
})

test('a newer version fed by a failed restore is the one a later delete reaches', async () => {
  const now = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}
  const v1 = fact('f1', 'x', now - 30 * day + 3_600_000), v2 = {...fact('f2', 'x', now - 60000), source_version: 'v2'}
  const b0 = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await b0.apply([grant, v1].map(log(now)))
  const writer = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await writer.apply([grant, v2].map(log(now)))
  const failing = new SourcesLogModel({receiveSourceInputs: async () => { throw Error('personal_memory_unavailable') }}, 'space-1', structuredClone(b0.state), () => now)
  await assert.rejects(failing.restore(writer.snapshot()))
  // x was deleted; the next snapshot's cutoff lies between v1 and v2.
  await writer.apply([{id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'x'}].map(log(now)))
  const later = new SourcesLogModel(new Host(), 'space-1', structuredClone(writer.state), () => now + 2 * 3_600_000)
  const host = new Host()
  await new SourcesLogModel(host, 'space-1', structuredClone(failing.state), () => now).restore(later.snapshot())
  assert.deepEqual(removals(host), ['x'])
})

test('a fact a fast clock dropped stays counted as expired once the clock is corrected', async () => {
  const t0 = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, edge = fact('f1', 'edge', t0 - 30 * day + 3_600_000)
  const writer = new SourcesLogModel(new Host(), 'space-1', null, () => t0)
  await writer.apply([grant, edge].map(log(t0)))
  let clock = t0 + 2 * 3_600_000
  const fast = new SourcesLogModel(new Host(), 'space-1', null, () => clock)
  await fast.restore(writer.snapshot())
  clock = t0
  const host = new Host(), third = new SourcesLogModel(host, 'space-1', null, () => t0)
  await third.apply([grant, edge].map(log(t0)))
  await third.restore(fast.snapshot())
  assert.deepEqual(removals(host), [])
})

test('a snapshot complete in facts but not in sources keeps the grant held for a source it lists without one', async () => {
  const now = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}
  const held = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await held.apply([grant, fact('f1', 'a', now - 60000)].map(log(now)))
  const snapshot = structuredClone(held.snapshot())
  snapshot.senders.phone['chat-1'].grant = null
  snapshot.sources_complete = false
  snapshot.entries = 2
  await held.restore(snapshot)
  assert.equal((held.state).senders.phone['chat-1'].grant?.id, 'g1')
})

// ---- review round 3 ----

test('what a restore keeps without knowing it was deleted never goes into its own snapshots', async () => {
  const {hub, keys, now, phoneModel, phone, desktop} = space()
  const hostC = new LedgerHost()
  // A's state may lack facts, so its snapshot is not complete: B restores it and keeps `a`, which was deleted.
  const a = desktop('dev-a', new LedgerHost(), {senders: {}}), b = desktop('dev-b', new LedgerHost())
  phoneModel.queue.push({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'a', now - 60000), fact('f2', 'b', now - 60000), fact('f3', 'c', now - 60000))
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  await b.sync(hub.as('dev-b'))
  phoneModel.queue.push({id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'a'})
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  await b.sync(hub.as('dev-b'))
  // An unrelated delete makes B compact; a new desktop C reads B's snapshot.
  phoneModel.queue.push({id: 'd2', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'b'})
  await phone.sync(hub.as('dev-phone'))
  const before = hub.snapshot
  await b.sync(hub.as('dev-b'))
  assert.notEqual(hub.snapshot, before, 'B compacted')
  assert.ok(!hub.plaintext().includes('text of a'), 'the deleted text did not come back to the hub')
  const c = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(hostC, 'space-1', null), options: {identity: new FakeIdentity('dev-c', keys), save: () => {}}})
  await c.sync(hub.as('dev-c'))
  assert.equal(hostC.db.prepare("SELECT 1 FROM memory_evidence WHERE json_extract(payload_json,'$.source_metadata.message_id')='a'").get(), undefined)
  assert.ok(hostC.evidence('c'))
})

test('a complete restore replaces a cutoff a clock far ahead left behind', async () => {
  const t0 = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}
  let clock = t0 + 32 * day
  const b = new SourcesLogModel(new Host(), 'space-1', null, () => clock)
  await b.apply([grant].map(log(clock)))
  clock = t0
  const writer = new SourcesLogModel(new Host(), 'space-1', null, () => t0)
  await writer.apply([grant, fact('f1', 'x', t0 - 60000)].map(log(t0)))
  await b.restore(writer.snapshot())
  await b.apply([{id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'x'}].map(log(t0)))
  const host = new Host(), other = new SourcesLogModel(host, 'space-1', structuredClone(writer.state), () => t0)
  await other.restore(b.snapshot())
  assert.deepEqual(removals(host), ['x'])
})

// ---- review round 4 ----

test('a clock that jumps ahead and back does not end the time a desktop may lack facts', async () => {
  const t0 = Date.now()
  let clock = t0
  const a = new SourcesLogModel(new Host(), 'space-1', {senders: {}}, () => clock)
  clock = t0 + 32 * day
  assert.equal(a.snapshot().complete, true)
  clock = t0
  assert.equal(a.snapshot().complete, false)
})

test('a restore of an older snapshot leaves a usable cutoff', async () => {
  const now = Date.now(), b = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await b.restore({})
  await b.apply([{id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}].map(log(now)))
  assert.ok(Number.isFinite(b.snapshot().cutoff))
})

test('a held source the phone sends a fact for again is published with its grant', async () => {
  const now = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}
  const b = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await b.apply([grant, fact('f1', 'a', now - 60000)].map(log(now)))
  // A partial snapshot that lists nothing moves chat-1 into what B only holds.
  await b.restore({format: 2, complete: false, sources_complete: false, cutoff: now - 30 * day, entries: 0, senders: {}})
  await b.apply([fact('f2', 'b', now - 30000)].map(log(now)))
  assert.equal((b.snapshot()).senders.phone['chat-1'].grant?.id, 'g1')
})

// ---- review round 5 ----

test('a held source\'s grant goes out even when the log only deletes from it', async () => {
  const now = Date.now(), grant = {id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}
  const b = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  await b.apply([grant, fact('f1', 'a', now - 60000)].map(log(now)))
  await b.restore({format: 2, complete: false, sources_complete: false, cutoff: now - 30 * day, entries: 0, senders: {}})
  await b.apply([{id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'a'}].map(log(now)))
  const snapshot = b.snapshot()
  assert.equal(snapshot.senders.phone['chat-1'].grant?.id, 'g1')
  assert.deepEqual(snapshot.senders.phone['chat-1'].facts, {})
})

// ---- the hub takes a `sources` snapshot from a desktop only ----

test('a device whose snapshot the hub refuses logs it once, skips compaction and keeps syncing', async () => {
  const {hub, keys, now, phoneModel, phone} = space()
  const host = new Host(), lines: string[] = []
  hub.refuseSnapshot.add('dev-old')
  const old = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(host, 'space-1', null), options: {identity: new FakeIdentity('dev-old', keys), save: () => {}, diagnostic: line => lines.push(line)}})
  phoneModel.queue.push({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'a', now - 60000))
  await phone.sync(hub.as('dev-phone'))
  await old.sync(hub.as('dev-old'))
  phoneModel.queue.push({id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'a'})
  await phone.sync(hub.as('dev-phone'))
  await old.sync(hub.as('dev-old'))
  assert.equal(hub.refusedSnapshots, 1)
  assert.equal(hub.snapshot, null)
  assert.deepEqual(lines, ['[op-log] snapshot_not_allowed log=sources'])
  // Later rounds take new inputs and try no snapshot again.
  phoneModel.queue.push(fact('f2', 'b', now - 30000), {id: 'd2', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'b'})
  await phone.sync(hub.as('dev-phone'))
  await old.sync(hub.as('dev-old'))
  await old.sync(hub.as('dev-old'))
  assert.equal(hub.refusedSnapshots, 1)
  assert.ok(host.items.some(item => item.opId === 'f2'))
  assert.equal(old.cursor, hub.lastSeq)
})

// ---- review 1212 (fix/sources-sync-review-1212) ----

test('a page that failed at its second sender, compacted away meanwhile, still has its first sender\'s withdrawn fact deleted after a restart', async () => {
  const {hub, keys, now, phoneModel, phone, desktop} = space()
  const tabletModel = new PhoneWriter()
  const tablet = OpLog.open({name: 'sources', space: 'space-1', model: tabletModel, options: {identity: new FakeIdentity('dev-tablet', keys), save: () => {}}})
  phoneModel.queue.push({id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'a', now - 60000), fact('f2', 'b', now - 50000))
  tabletModel.queue.push({id: 'g2', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('t1', 'p', now - 40000))
  await phone.sync(hub.as('dev-phone'))
  await tablet.sync(hub.as('dev-tablet'))
  const a = desktop('dev-a', new LedgerHost())
  await a.sync(hub.as('dev-a'))
  // B takes the phone's inputs, then its store fails on the tablet's: the page is left for the next round.
  const hostB = new LedgerHost()
  hostB.failAt = 2
  let saved: Obj | null = null
  const b = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(hostB, 'space-1', null), options: {identity: new FakeIdentity('dev-b', keys), save: file => { saved = structuredClone(file) }}})
  await assert.rejects(b.sync(hub.as('dev-b')))
  const factA = hostB.evidence('a')
  assert.ok(saved !== null, 'what the page fed is saved before it lands')
  // Meanwhile the phone withdraws one of them and A compacts the delete away.
  phoneModel.queue.push({id: 'd1', type: 'source.delete_fact', source_id: 'chat-1', resource_id: 'a'})
  await phone.sync(hub.as('dev-phone'))
  await a.sync(hub.as('dev-a'))
  assert.ok(hub.snapshot !== null && hub.entries.length === 0)
  // B restarts from its file and restores the snapshot.
  const file = saved as unknown as {model: Obj}
  const b2 = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(hostB, 'space-1', file.model), file: saved,
    options: {identity: new FakeIdentity('dev-b', keys), save: () => {}}})
  await b2.sync(hub.as('dev-b'))
  assert.equal(hostB.retired(factA), true, 'the fact withdrawn meanwhile is deleted')
  assert.equal(hostB.retired(hostB.evidence('b')), false)
  assert.equal(hostB.retired(hostB.evidence('p')), false)
  assert.deepEqual((b2.model.state).held, undefined, 'nothing stays held once the page is settled')
})

test('an applied page leaves nothing held', async () => {
  const now = Date.now(), model = new SourcesLogModel(new Host(), 'space-1', null, () => now)
  let checkpoints = 0
  await model.apply([{id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'x', now - 60000)].map(log(now)), () => { checkpoints++ })
  assert.equal(checkpoints, 1)
  assert.equal(model.state.held, undefined)
})

test('text past retention leaves the saved state without any new op', async () => {
  const t0 = Date.now(), DAY = 86_400_000
  let clock = t0
  const model = new SourcesLogModel(new Host(), 'space-1', null, () => clock)
  await model.apply([{id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f1', 'x', t0 - 60000)].map(log(t0)))
  assert.ok(JSON.stringify(model.state).includes('text of x'))
  assert.equal(model.unsaved(), false)
  // A desktop left running: the round with nothing to send drops it, and the engine saves that.
  clock = t0 + 32 * DAY
  assert.deepEqual(await model.changes(), [])
  assert.ok(!JSON.stringify(model.state).includes('text of x'))
  assert.equal(model.unsaved(), true)
  assert.equal(model.unsaved(), true, 'still unsaved until a save succeeds')
  model.saved()
  assert.equal(model.unsaved(), false)
  // A desktop started after the month: dropped on open, held text too.
  const saved = {...structuredClone(model.state), held: {phone: {'chat-1': {grant: null, facts: {x: fact('f1', 'x', t0 - 60000)}}}}}
  const reopened = new SourcesLogModel(new Host(), 'space-1', structuredClone(saved), () => t0 + 32 * DAY)
  assert.ok(!JSON.stringify(reopened.state).includes('text of x'))
  assert.equal(reopened.unsaved(), true)
  // Through the engine: a round that sends nothing writes the file.
  const keys = new Keyring(), hub = new FakeHub('space-1'), files: Obj[] = []
  const engine = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(new Host(), 'space-1', structuredClone(saved), () => t0 + 32 * DAY),
    options: {identity: new FakeIdentity('dev-mac', keys), save: file => { files.push(file) }}})
  await engine.sync(hub.as('dev-mac'))
  assert.ok(files.length > 0 && !JSON.stringify(files.at(-1)).includes('text of x'))
  // A save that fails is tried again by the next round.
  let failing = true
  const written: Obj[] = []
  const retried = OpLog.open({name: 'sources', space: 'space-1', model: new SourcesLogModel(new Host(), 'space-1', structuredClone(saved), () => t0 + 32 * DAY),
    options: {identity: new FakeIdentity('dev-mac-2', keys), save: file => { if (failing) throw Error('disk_full'); written.push(file) }}})
  // As SpaceLogs does on open.
  assert.equal((retried.model as SourcesLogModel).unsaved(), true)
  await assert.rejects(retried.persist(), /disk_full/)
  failing = false
  await retried.sync(hub.as('dev-mac-2'))
  assert.ok(written.length > 0 && !JSON.stringify(written.at(-1)).includes('text of x'))
})

test('a failing page never writes down text already past retention', async () => {
  const now = Date.now()
  let checkpointed: Obj | null = null
  const model = new SourcesLogModel({receiveSourceInputs: async () => { throw Error('personal_memory_unavailable') }}, 'space-1', null, () => now)
  await assert.rejects(model.apply([{id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1}, fact('f-old', 'old', now - 31 * 86_400_000), fact('f-new', 'new', now - 60000)].map(log(now)),
    () => { checkpointed = structuredClone(model.state) }))
  const text = JSON.stringify(checkpointed)
  assert.ok(text.includes('text of new'))
  assert.ok(!text.includes('text of old'))
})

test('a page near the receipt cap is counted once and kept up as it adds receipts', () => {
  const {db} = ledger()
  try {
    const at = iso(Date.now() - 60000), actor = String(db.prepare('SELECT scope FROM space_source_receipts').get()!.scope)
    const insert = db.prepare('INSERT INTO space_source_receipts VALUES(?,?,?,?,?)')
    // The grant's receipt is live; expired ones never count.
    db.exec('BEGIN')
    for (let i = 0; i < SPACE_SOURCE_RECEIPT_CAP - 3; i++) insert.run(actor, 'live-' + i, 'h', '{}', Date.now())
    for (let i = 0; i < 5; i++) insert.run(actor, 'old-' + i, 'h', '{}', Date.now() - 40 * 86_400_000)
    db.exec('COMMIT')
    const item = (i: number) => ({op_id: 'f' + i, input: {kind: 'source_fact', source_id: 'calendar-1', grant_revision: 1, resource_id: 'e' + i, source_version: 'v1', source_kind: 'calendar', text: 'Event ' + i, relation: 'unknown', occurred_at: at}})
    const items = [item(0), {op_id: 'del', input: {kind: 'delete_fact', source_id: 'calendar-1', resource_id: 'e0'}}, item(1), item(2), item(3)]
    const results = memoryOperation(db, 'space_source_inputs', {prefix, space: 'space', sender: 'phone', provider: '', consumer, items}) as {op_id: string, error?: string}[]
    assert.deepEqual(results.map(r => [r.op_id, r.error ?? 'ok']), [['f0', 'ok'], ['del', 'ok'], ['f1', 'ok'], ['f2', 'STORE_INVALID_OPERATION'], ['f3', 'STORE_INVALID_OPERATION']])
    // A replay of what landed is answered from its receipt, at the cap too.
    const again = memoryOperation(db, 'space_source_inputs', {prefix, space: 'space', sender: 'phone', provider: '', consumer, items: [item(0)]}) as {error?: string}[]
    assert.equal(again[0]!.error, undefined)
  } finally { db.close() }
})

test('a page of deletes alone still lets expired receipts go', () => {
  const {db, send} = ledger()
  const real = Date.now, t = real()
  try {
    Date.now = () => t + 32 * 86_400_000
    assert.equal(send('drop', {kind: 'delete_fact', source_id: 'calendar-1', resource_id: 'gone'}).error, undefined)
    assert.deepEqual(db.prepare('SELECT op_id FROM space_source_receipts').all().map(r => r.op_id), ['drop'])
  } finally { Date.now = real; db.close() }
})
