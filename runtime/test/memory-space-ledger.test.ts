import assert from 'node:assert/strict'
import {test, type TestContext} from 'node:test'
import {spawn} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {createInterface} from 'node:readline'
import {DatabaseSync} from 'node:sqlite'
import {DeviceCallError} from '../src/ledger-v2/device-calls.js'
import {MemoryLedgerStore, type LedgerDatabase} from '../src/memory-ledger/store.js'
import {SpaceLedger, type LedgerSyncSetup} from '../src/ledger-v2/space-ledger.js'
import {FileBindingStore, SpaceSync} from '../src/ledger-v2/space-sync.js'
import {DesktopSpace} from '../src/memory-substrate/desktop-space.js'
import {emptyState, replayFrom} from '../src/ledger-v2/replay.js'
import {joinPlan, loadJoinPlan, saveJoinPlan} from '../src/ledger-v2/join-merge.js'
import {SyncLedger, type SyncFile} from '../src/ledger-v2/sync.js'
import {FakeIdentity, Keyring, MemoryCounters} from './support/sync-fake-hub.js'
import {spaceLedgerOf} from '../src/memory-substrate/space-mirror.js'
import {contentHash, type EntryRevision} from '../src/memory-substrate/store.js'
import type {ExplicitMemoryReceipt} from '../src/memory/explicit-memory.js'

// 13-desktop-spec §3, §5: the desktop memory on the Space ledger.

const prefix = `personal:${createHash('sha256').update('user').digest('hex')}:`
const consumer = 'chat', now = '2026-12-03T10:00:00.000Z'
const grant = {revision: 1, scope_revision: 0, extraction_provider: 'fixture', embedding_provider: null, conversation_providers: [consumer]}

function fixture(t: TestContext, name = 'a') {
  const root = mkdtempSync(join(tmpdir(), `nova-space-ledger-${name}-`)), path = join(root, 'ledger.sqlite')
  let db!: DatabaseSync
  const open = () => {
    const store = new MemoryLedgerStore(path, p => db = new DatabaseSync(p), {spaceDirectory: path + '.space'})
    store.open()
    store.memory('enable_files', {})
    return store
  }
  const f = {root, path, store: open(), db: () => db, reopen: () => {
    f.store.close()
    f.store = open()
  }}
  t.after(() => {
    f.store.close()
    rmSync(root, {recursive: true, force: true})
  })
  return f
}

const configure = (store: MemoryLedgerStore) => store.memory('space_ledger', {action: 'configure', prefix, grant: {...grant, extraction_provider: null}}) as {imported: number}

function remember(store: MemoryLedgerStore, index: number, text = `Synthetic fact ${index}`): ExplicitMemoryReceipt {
  const turn = {sourceId: `turn-${index}`, text, occurredAt: now}, id = `${prefix}e:${index}`
  store.memory('explicit_begin', {prefix, turn})
  return store.memory('explicit_write', {prefix, turn, requestId: `write-${index}`, consumer, arguments: {action: 'set', kind: 'fact', text, quote: text}, grant,
    evidence: {id, source_id: `${prefix}explicit:${index}`, source_kind: 'user_correction', locator: id, observed_at: now, recorded_at: now, raw_text: text, hash: contentHash(id), trust: 'trusted_user'}, automaticHash: contentHash(text)}) as ExplicitMemoryReceipt
}

function latest(db: DatabaseSync, entryId: string): EntryRevision | null {
  const row = db.prepare('SELECT payload_json FROM memory_revisions WHERE entry_id=? ORDER BY revision DESC LIMIT 1').get(entryId)
  return row ? JSON.parse(String(row.payload_json)) as EntryRevision : null
}

/** The ledger file on disk (version 2 while local), replayed. */
function ledgerFile(path: string) {
  const file = JSON.parse(readFileSync(path + '.space/ledger.json', 'utf8')) as {checkpoint: Parameters<typeof replayFrom>[0], ops: {type: string, by: string}[]}
  return {state: replayFrom(file.checkpoint, file.ops).state, ops: file.ops}
}

const texts = (state: ReturnType<typeof ledgerFile>['state']) =>
  Object.values(state.entries).filter(e => e.deleted === null).map(e => (e.content as {text: string}).text).sort()

test('existing memory is imported once; later writes and purges become ledger ops', t => {
  const f = fixture(t)
  const first = remember(f.store, 1), second = remember(f.store, 2)
  assert.equal(first.state, 'committed')
  // No configuration yet: the memory stays local and no ledger file is written.
  assert.equal(existsSync(f.path + '.space/ledger.json'), false)
  assert.equal(configure(f.store).imported, 2)
  let ledger = ledgerFile(f.path)
  assert.deepEqual(texts(ledger.state), ['Synthetic fact 1', 'Synthetic fact 2'])
  assert.ok(Object.values(ledger.state.entries).every(e => e.written_by === 'user' && e.origin === 'stated'))
  // Evidence leaves as reference and hash only.
  assert.ok(Object.values(ledger.state.entries).every(e => (e.evidence as {quote?: string}[]).every(item => item.quote === undefined)))

  f.reopen()
  assert.equal(configure(f.store).imported, 0)
  remember(f.store, 3, 'Prefers green tea')
  ledger = ledgerFile(f.path)
  assert.deepEqual(texts(ledger.state), ['Prefers green tea', 'Synthetic fact 1', 'Synthetic fact 2'])
  assert.equal(ledger.ops.filter(op => op.type === 'import').length, 1)
  assert.deepEqual(ledger.ops.at(-1), {...ledger.ops.at(-1), type: 'entry.put', by: 'user'})
  assert.equal(ledger.state.dropped, 0)

  const entryId = second.id
  const revision = latest(f.db(), entryId)!.revision
  f.store.memory('purge', {entry_prefix: prefix, request_id: 'forget-2', selection: {kind: 'entry', id: entryId, expected_revision: revision}})
  ledger = ledgerFile(f.path)
  assert.deepEqual(texts(ledger.state), ['Prefers green tea', 'Synthetic fact 1'])
  assert.equal(ledger.state.entries[entryId.slice(prefix.length)]!.deleted, 'user')
  assert.ok(Object.keys(ledger.state.forgotten).length > 0)
  // §6: the forgotten text is not on disk in the ledger file.
  assert.doesNotMatch(readFileSync(f.path + '.space/ledger.json', 'utf8'), /Synthetic fact 2/u)
})

test('ledger changes from other devices are written back as revisions, without echo', t => {
  const f = fixture(t)
  configure(f.store)
  const ledger = spaceLedgerOf(f.db())!
  ledger.append({type: 'entry.put', by: 'user', body: {entry: 'phone-1', kind: 'preference', origin: 'stated', content: {text: 'Likes hiking'}, evidence: []}})
  ledger.append({type: 'diary.write', by: 'model', body: {day: '2026-12-01', text: 'A quiet day.', sources: [], generated_at: now}})
  const before = ledger.state()
  assert.deepEqual(f.store.memory('space_ledger', {action: 'pull'}), {purge: []})
  const row = latest(f.db(), `${prefix}phone-1`)!
  assert.equal(row.kind, 'preference')
  assert.equal(row.written_by, 'user_correction')
  assert.equal(row.content.text, 'Likes hiking')
  assert.equal(latest(f.db(), `${prefix}diary:2026-12-01`)!.content.text, 'A quiet day.')
  // Nothing went back out: the ledger did not change.
  assert.deepEqual(spaceLedgerOf(f.db())!.state(), before)
  assert.deepEqual(f.store.memory('space_ledger', {action: 'pull'}), {purge: []})

  // A forget on another device purges the entry here.
  ledger.append({type: 'entry.forget', by: 'user', body: {entry: 'phone-1'}})
  assert.deepEqual(f.store.memory('space_ledger', {action: 'pull'}), {purge: [`${prefix}phone-1`]})
})

test('a grant that changes after the Space synced reaches the entries already mirrored', t => {
  // Synced without an embedding model, then one is set up: the mirrored entries are not written again, so configure
  // itself must refresh the Space source's grant (and queue its evidence), or they are never indexed.
  const f = fixture(t)
  configure(f.store)
  spaceLedgerOf(f.db())!.append({type: 'entry.put', by: 'user', body: {entry: 'phone-1', kind: 'preference', origin: 'stated', content: {text: 'Likes hiking'}, evidence: []}})
  f.store.memory('space_ledger', {action: 'pull'})
  const source = `${prefix}space:ledger`
  const stored = () => JSON.parse(String(f.db().prepare('SELECT payload_json FROM source_grants WHERE source_id=?').get(source)!.payload_json))
  assert.equal(stored().embedding_provider, null)
  const queued = () => Number(f.db().prepare('SELECT count(*) AS n FROM processing_events').get()!.n)
  f.db().exec('DELETE FROM processing_events')
  // The same grant again (every open) writes nothing and queues nothing.
  configure(f.store)
  assert.equal(queued(), 0)
  const embedded = {...grant, extraction_provider: null, embedding_provider: 'embedder'}
  f.store.memory('space_ledger', {action: 'configure', prefix, grant: embedded})
  assert.deepEqual(stored(), embedded)
  assert.ok(queued() > 0, 'the Space evidence is queued for indexing again')
})

const hubServer = process.env.NOVA_TEST_RELAY_SERVER
test('two desktops share memory through a real hub', {skip: hubServer ? false : 'set NOVA_TEST_RELAY_SERVER', timeout: 120_000}, async t => {
  const child = spawn(process.execPath, [resolve(import.meta.dirname, '../../../relay/scripts/serve-dev.mjs'), hubServer!, '0'], {stdio: ['ignore', 'pipe', 'inherit']})
  t.after(() => child.kill('SIGTERM'))
  const hubUrl = await new Promise<string>(done => createInterface({input: child.stdout}).once('line', done))
  const a = fixture(t, 'a'), b = fixture(t, 'b')
  remember(a.store, 1, 'Allergic to peanuts')
  configure(a.store)
  configure(b.store)
  remember(b.store, 2, 'Plays the cello')
  const created = await a.store.space({action: 'create', hubUrl})
  assert.equal(created.mode, 'synced', JSON.stringify(created))
  assert.match(created.recoveryCode as string, /^[A-Z2-9]{24}$/u)
  // A healthy synced status carries no `error`: that key is an action's failure alone; a round's is `syncError`.
  assert.equal('error' in created, false)
  assert.equal(created.syncError, null)
  // The code waits next to the device keys until the page confirms it saved: a restart before that keeps it.
  assert.equal((await a.store.space({action: 'probe', hubUrl})).reachable, true)
  assert.equal((await a.store.space({action: 'probe', hubUrl: 'http://127.0.0.1:9'})).reachable, false)
  assert.equal((await a.store.space({action: 'status'})).recoveryCode, created.recoveryCode)
  assert.equal('recoveryCode' in await a.store.space({action: 'recovery_saved'}), false)
  assert.equal('recoveryCode' in await a.store.space({action: 'status'}), false)
  const {invitation} = await a.store.space({action: 'invite'}) as {invitation: string}
  const joining = await b.store.space({action: 'join', invitation}) as {code: string}
  const {requests} = await a.store.space({action: 'requests'}) as {requests: {device: string, code: string}[]}
  assert.equal(requests.length, 1)
  assert.equal(requests[0]!.code, joining.code)
  await a.store.space({action: 'admit', device: requests[0]!.device})
  const joined = await b.store.space({action: 'join_poll'})
  assert.deepEqual(joined, {admitted: true, reading: true})
  // 11 §10.1: nothing of the Space is taken over before the user decides; here nothing differs.
  const peeked = await b.store.space({action: 'join_peek'})
  assert.deepEqual(peeked, {admitted: true, conflicts: []})
  const resolved = await b.store.space({action: 'join_resolve', choices: {}})
  assert.equal(resolved.mode, 'synced', JSON.stringify(resolved))
  // B read A's memory and merged its own; A hears of B's on its next round.
  const textsOf = (db: DatabaseSync) => db.prepare(`SELECT payload_json FROM memory_revisions WHERE entry_id>=? AND entry_id<?`).all(prefix, prefix + '\u{10ffff}')
    .map(row => JSON.parse(String(row.payload_json)) as EntryRevision).filter(r => r.kind === 'fact' && r.op !== 'tombstone').map(r => r.content.text as string)
  await b.store.space({action: 'sync'})
  assert.deepEqual([...new Set(textsOf(b.db()))].sort(), ['Allergic to peanuts', 'Plays the cello'])
  await a.store.space({action: 'sync'})
  assert.deepEqual([...new Set(textsOf(a.db()))].sort(), ['Allergic to peanuts', 'Plays the cello'])
  const status = await a.store.space({action: 'status'})
  assert.equal((status.members as string[]).length, 2)
  // The devices page's last-online times: each member's last hub contact, on this device's clock.
  const seen = status.seen as Record<string, {at: string, kind: string | null}>
  assert.deepEqual(Object.keys(seen).sort(), [...status.members as string[]].sort())
  for (const {at, kind} of Object.values(seen)) {
    assert.ok(Math.abs(Date.parse(at) - Date.now()) < 60_000, at)
    assert.equal(kind, 'desktop')
  }
  // 12 §7: once B's live channel is up, A's next write reaches B through its "new entry" hint, well before B's
  // minute timer.
  for (let i = 0; (await b.store.space({action: 'status'})).live !== true; i++) {
    assert.ok(i < 50, 'live channel never connected')
    await new Promise(done => setTimeout(done, 100))
  }
  remember(a.store, 3, 'Drinks green tea')
  const deadline = Date.now() + 10_000
  while (!textsOf(b.db()).includes('Drinks green tea')) {
    assert.ok(Date.now() < deadline, 'B never heard of the new entry')
    await new Promise(done => setTimeout(done, 100))
  }
  // 12 §7.1: a sealed call round trip between the two, once A's channel is up too.
  for (let i = 0; (await a.store.space({action: 'status'})).live !== true; i++) {
    assert.ok(i < 50, 'live channel never connected')
    await new Promise(done => setTimeout(done, 100))
  }
  const deviceB = (await b.store.space({action: 'status'})).device as string
  assert.deepEqual(await a.store.callDevice(deviceB, 'ping', null), {})
  await assert.rejects(a.store.callDevice(deviceB, 'no.such', null), (error: unknown) => error instanceof DeviceCallError && error.code === 'unknown_method')
  await assert.rejects(a.store.callDevice('nobody', 'ping', null), (error: unknown) => error instanceof DeviceCallError && error.code === 'offline')
  // A new background owner preference is elected at once, not on the minute timer.
  const before = (await a.store.space({action: 'status'})).owner as {all: string, extraction: string}
  const other = (status.members as string[]).find(d => d !== before.all)!
  // Choosing who runs schedules and the diary leaves memory extraction on its own (automatic) choice.
  const chosen = await a.store.space({action: 'owner', preference: other})
  assert.deepEqual(chosen.owner, {preference: other, extractionPreference: 'auto', extraction: before.extraction, all: other})
  // Memory extraction is chosen on its own and leaves everything else where it was.
  const extraction = await a.store.space({action: 'owner', work: 'extraction', preference: before.all})
  assert.deepEqual(extraction.owner, {preference: other, extractionPreference: before.all, extraction: before.all, all: other})
})

test('a join cancelled before the other device admits it leaves this desktop local', {skip: hubServer ? false : 'set NOVA_TEST_RELAY_SERVER', timeout: 120_000}, async t => {
  const child = spawn(process.execPath, [resolve(import.meta.dirname, '../../../relay/scripts/serve-dev.mjs'), hubServer!, '0'], {stdio: ['ignore', 'pipe', 'inherit']})
  t.after(() => child.kill('SIGTERM'))
  const hubUrl = await new Promise<string>(done => createInterface({input: child.stdout}).once('line', done))
  const a = fixture(t, 'a'), b = fixture(t, 'b')
  configure(a.store)
  configure(b.store)
  await a.store.space({action: 'create', hubUrl})
  const {invitation} = await a.store.space({action: 'invite'}) as {invitation: string}
  // Cancelled while the request is still out: the answer, once it lands, is dropped rather than waited on.
  const early = b.store.space({action: 'join', invitation})
  await b.store.space({action: 'join_cancel'})
  assert.deepEqual(await early, {error: 'not_joining'})
  assert.equal((await b.store.space({action: 'status'})).joining, false)
  await b.store.space({action: 'join', invitation})
  assert.equal((await b.store.space({action: 'join_cancel'})).joining, false)
  const {requests} = await a.store.space({action: 'requests'}) as {requests: {device: string}[]}
  await a.store.space({action: 'admit', device: requests[0]!.device})
  assert.deepEqual(await b.store.space({action: 'join_poll'}), {error: 'not_joining'})
  assert.equal((await b.store.space({action: 'status'})).mode, 'local')
  // The background owner can only be a member.
  assert.deepEqual(await a.store.space({action: 'owner', preference: 'stranger'}), {error: 'not_a_member'})
  assert.equal(((await a.store.space({action: 'owner', preference: requests[0]!.device})).owner as {preference: string}).preference, requests[0]!.device)
})

test('the last member deletes the Space from the server; the recovery code then finds nothing', {skip: hubServer ? false : 'set NOVA_TEST_RELAY_SERVER', timeout: 120_000}, async t => {
  const child = spawn(process.execPath, [resolve(import.meta.dirname, '../../../relay/scripts/serve-dev.mjs'), hubServer!, '0'], {stdio: ['ignore', 'pipe', 'inherit']})
  t.after(() => child.kill('SIGTERM'))
  const hubUrl = await new Promise<string>(done => createInterface({input: child.stdout}).once('line', done))
  const a = fixture(t, 'a'), b = fixture(t, 'b'), c = fixture(t, 'c')
  remember(a.store, 1, 'Allergic to peanuts')
  configure(a.store)
  configure(b.store)
  configure(c.store)
  const created = await a.store.space({action: 'create', hubUrl})
  const code = created.recoveryCode as string, hubSpace = created.space as string
  const {invitation} = await a.store.space({action: 'invite'}) as {invitation: string}
  await b.store.space({action: 'join', invitation})
  const {requests} = await a.store.space({action: 'requests'}) as {requests: {device: string}[]}
  await a.store.space({action: 'admit', device: requests[0]!.device})
  await b.store.space({action: 'join_poll'})
  // With another member in the Space, nothing is deleted.
  assert.deepEqual(await a.store.space({action: 'erase'}), {error: 'not_sole'})
  await a.store.space({action: 'remove', device: requests[0]!.device})
  const erased = await a.store.space({action: 'erase'})
  assert.equal(erased.mode, 'local', JSON.stringify(erased))
  const textsOf = (db: DatabaseSync) => db.prepare(`SELECT payload_json FROM memory_revisions WHERE entry_id>=? AND entry_id<?`).all(prefix, prefix + '\u{10ffff}')
    .map(row => JSON.parse(String(row.payload_json)) as EntryRevision).filter(r => r.kind === 'fact' && r.op !== 'tombstone').map(r => r.content.text as string)
  assert.deepEqual([...new Set(textsOf(a.db()))], ['Allergic to peanuts'], 'the content stays here')
  // The member chain stays (public keys only), so the code still recovers membership, but no content comes back.
  assert.deepEqual(await c.store.space({action: 'recover', hubUrl, hubSpace, code}), {admitted: true, reading: true})
  assert.deepEqual(await c.store.space({action: 'join_peek'}), {admitted: true, conflicts: []})
  const recovered = await c.store.space({action: 'join_resolve', choices: {}})
  assert.equal(recovered.mode, 'synced', JSON.stringify(recovered))
  assert.deepEqual(textsOf(c.db()), [])
})

test('an erase the server never confirmed leaves sync on, so it can be tried again', {skip: hubServer ? false : 'set NOVA_TEST_RELAY_SERVER', timeout: 120_000}, async t => {
  const child = spawn(process.execPath, [resolve(import.meta.dirname, '../../../relay/scripts/serve-dev.mjs'), hubServer!, '0'], {stdio: ['ignore', 'pipe', 'inherit']})
  t.after(() => child.kill('SIGTERM'))
  const hubUrl = await new Promise<string>(done => createInterface({input: child.stdout}).once('line', done))
  const a = fixture(t, 'a')
  configure(a.store)
  await a.store.space({action: 'create', hubUrl})
  child.kill('SIGTERM')
  await new Promise(done => child.once('exit', done))
  const failed = await a.store.space({action: 'erase'}).then(result => result, (error: unknown) => ({thrown: error}))
  assert.notEqual((failed as {mode?: string}).mode, 'local', JSON.stringify(failed))
  // The binding is still here: the devices page shows the Space and its erase again.
  assert.equal((await a.store.space({action: 'status'})).mode, 'synced')
})

test('11 §10.1: a desktop with data of its own cannot join a Space whose content was deleted from the server', {skip: hubServer ? false : 'set NOVA_TEST_RELAY_SERVER', timeout: 120_000}, async t => {
  const child = spawn(process.execPath, [resolve(import.meta.dirname, '../../../relay/scripts/serve-dev.mjs'), hubServer!, '0'], {stdio: ['ignore', 'pipe', 'inherit']})
  t.after(() => child.kill('SIGTERM'))
  const hubUrl = await new Promise<string>(done => createInterface({input: child.stdout}).once('line', done))
  const a = fixture(t, 'a'), c = fixture(t, 'c')
  configure(a.store)
  remember(c.store, 1, 'Plays the cello')
  configure(c.store)
  const created = await a.store.space({action: 'create', hubUrl})
  assert.equal((await a.store.space({action: 'erase'})).mode, 'local')
  assert.deepEqual(await c.store.space({action: 'recover', hubUrl, hubSpace: created.space as string, code: created.recoveryCode as string}), {admitted: true, reading: true})
  // No member can write the genesis the merge would wait for: nothing is merged, nothing is stranded.
  assert.deepEqual(await c.store.space({action: 'join_peek'}), {admitted: true, unread: true, reason: 'space_without_genesis'})
  assert.deepEqual(await c.store.space({action: 'join_resolve', choices: {}}), {error: 'not_joining'})
  assert.equal((await c.store.space({action: 'join_cancel'})).mode, 'local')
  assert.equal(spaceLedgerOf(c.db())!.syncLedger, null)
})

test('11 §10.1: a join that changed here after the Space was read asks again; one never decided is dropped on restart', {skip: hubServer ? false : 'set NOVA_TEST_RELAY_SERVER', timeout: 120_000}, async t => {
  const child = spawn(process.execPath, [resolve(import.meta.dirname, '../../../relay/scripts/serve-dev.mjs'), hubServer!, '0'], {stdio: ['ignore', 'pipe', 'inherit']})
  t.after(() => child.kill('SIGTERM'))
  const hubUrl = await new Promise<string>(done => createInterface({input: child.stdout}).once('line', done))
  const a = fixture(t, 'a'), b = fixture(t, 'b')
  configure(a.store)
  configure(b.store)
  await a.store.space({action: 'create', hubUrl})
  const ledgerA = spaceLedgerOf(a.db())!
  ledgerA.append({type: 'life.apply', by: 'user', body: {request: 'about-a', input: {op: 'profile', about: 'space about'}}})
  await a.store.space({action: 'sync'})
  const admit = async () => {
    const {invitation} = await a.store.space({action: 'invite'}) as {invitation: string}
    await b.store.space({action: 'join', invitation})
    const {requests} = await a.store.space({action: 'requests'}) as {requests: {device: string}[]}
    await a.store.space({action: 'admit', device: requests.at(-1)!.device})
    assert.deepEqual(await b.store.space({action: 'join_poll'}), {admitted: true, reading: true})
  }
  // Admitted, never decided, the app stops: even with nothing of this desktop's to merge, the join is dropped, so
  // the Space's settings never land here unasked.
  await admit()
  b.reopen()
  assert.equal((await b.store.space({action: 'status'})).mode, 'local')
  assert.equal(spaceLedgerOf(b.db())!.syncLedger, null)
  await admit()
  assert.deepEqual(await b.store.space({action: 'join_peek'}), {admitted: true, conflicts: []})
  // A write after the read: the about now differs, and the page gets the new list to answer.
  spaceLedgerOf(b.db())!.append({type: 'life.apply', by: 'user', body: {request: 'about-b', input: {op: 'profile', about: 'my about'}}})
  const again = await b.store.space({action: 'join_resolve', choices: {}}) as {changed: boolean, conflicts: {key: string}[]}
  assert.equal(again.changed, true)
  assert.deepEqual(again.conflicts.map(c => c.key), ['about'])
  const resolved = await b.store.space({action: 'join_resolve', choices: {about: 'mine'}})
  assert.equal(resolved.mode, 'synced', JSON.stringify(resolved))
  await a.store.space({action: 'sync'})
  assert.equal((ledgerA.state().life.profile as {about: string}).about, 'my about')
})

test('writes and purges made while a sync round is out reach the ledger before the inbound pass', t => {
  const f = fixture(t)
  const kept = remember(f.store, 1, 'Drinks oat milk'), purged = remember(f.store, 2, 'Lives near the river')
  configure(f.store)
  const ledger = spaceLedgerOf(f.db())!
  const busy = (value: boolean) => Reflect.set(ledger, 'running', value)
  busy(true)
  // While the round is out: the user forgets one entry and purges another; the Space meanwhile edits the first.
  const entry = latest(f.db(), kept.id)!
  const fields: Record<string, unknown> = {...entry}
  delete fields.revision
  delete fields.supersedes
  f.store.memory('forget', {entry_id: kept.id, candidate: {...fields, expected_revision: entry.revision, op: 'tombstone', written_by: 'user_correction', content: {}, recorded_at: now}})
  f.store.memory('purge', {entry_prefix: prefix, request_id: 'purge-2', selection: {kind: 'entry', id: purged.id, expected_revision: latest(f.db(), purged.id)!.revision}})
  busy(false)
  ledger.append({type: 'entry.put', by: 'user', body: {entry: kept.id.slice(prefix.length), kind: 'fact', origin: 'stated', content: {text: 'Drinks soy milk'}, evidence: []}})
  assert.deepEqual(f.store.memory('space_ledger', {action: 'pull'}), {purge: []})
  assert.equal(latest(f.db(), kept.id)!.op, 'tombstone')
  assert.equal(latest(f.db(), purged.id), null)
  const state = ledger.state()
  assert.equal(state.entries[kept.id.slice(prefix.length)]!.deleted, 'user')
  assert.equal(state.entries[purged.id.slice(prefix.length)]!.deleted, 'user')
})

test('a binding left without startSync (the app stopped in between) is resumed on open', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-space-resume-'))
  t.after(() => rmSync(dir, {recursive: true, force: true}))
  const local = new SpaceLedger(join(dir, 'ledger.json'), 'desktop')
  local.open()
  local.append({type: 'entry.put', by: 'user', body: {entry: 'e1', kind: 'fact', origin: 'stated', content: {text: 'Kept across the crash'}, evidence: []}})
  // The hub accepted the Space and the binding was written; the app stopped before `startSync`.
  const accept: typeof fetch = () => Promise.resolve(new Response('{}', {status: 200}))
  await SpaceSync.create({localSpace: 'desktop', hubUrl: 'http://127.0.0.1:9/', store: new FileBindingStore(join(dir, 'bindings')), directory: dir, fetch: accept})
  const space = new DesktopSpace(dir, {memory: () => ({purge: []}), database: () => undefined})
  const db = {} as unknown as LedgerDatabase
  space.open(db)
  t.after(() => space.close(db))
  await space.round()
  assert.notEqual(space.ledger.syncLedger, null)
  assert.equal(space.status().mode, 'synced')
  assert.equal((space.ledger.state().entries.e1!.content as {text: string}).text, 'Kept across the crash')
})

function fakeSetup(saves: SyncFile[]): LedgerSyncSetup {
  const identity = new FakeIdentity('B', new Keyring()), counters = new MemoryCounters()
  return {hubSpace: 's1', device: 'B', options: save => ({identity, counters, save: file => { saves.push(file); save(file) }})}
}

test('11 §8: a join from a Space read just now stores the counters it read, so the first write need not wait', t => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-space-join-counters-'))
  t.after(() => rmSync(dir, {recursive: true, force: true}))
  const ledger = new SpaceLedger(join(dir, 'ledger.json'), 'desktop')
  ledger.open()
  const identity = new FakeIdentity('B', new Keyring()), counters = new MemoryCounters()
  const setup: LedgerSyncSetup = {hubSpace: 's1', device: 'B', options: save => ({identity, counters, save})}
  const peeked = {...SyncLedger.join('s1', setup.options(() => {})).snapshotFile(), n: 5, t: 7}
  assert.equal(counters.read(), null)
  ledger.startSync(setup, {plan: null, peeked})
  assert.deepEqual(counters.read(), {n: 5, t: 7})
})

test('11 §10.1: a join saves this device\'s values and its merge plan in one write', t => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-space-join-save-'))
  t.after(() => rmSync(dir, {recursive: true, force: true}))
  const ledger = new SpaceLedger(join(dir, 'ledger.json'), 'desktop')
  ledger.open()
  ledger.append({type: 'entry.put', by: 'user', body: {entry: 'e1', kind: 'fact', origin: 'stated', content: {text: 'Mine'}, evidence: []}})
  ledger.setLocal('mark', true)
  ledger.setLocal('other', 'kept')
  const saves: SyncFile[] = []
  const plan = joinPlan(emptyState('s1'), ledger.state(), {})
  ledger.startSync(fakeSetup(saves), {plan, peeked: null, planId: 'p1'})
  assert.equal(saves.length, 1)
  assert.deepEqual(saves[0]!.local, {mark: true, other: 'kept', pending_merge: plan as unknown as SyncFile['local'][string], join_plan_done: 'p1'})
})

test('11 §10.1: a plan file a stop left behind after the join was saved is deleted on open, never applied again', t => {
  for (const mergedBeforeRestart of [false, true]) {
    const dir = mkdtempSync(join(tmpdir(), 'nova-space-join-done-'))
    t.after(() => rmSync(dir, {recursive: true, force: true}))
    const space = new DesktopSpace(dir, {memory: () => ({purge: []}), database: () => undefined})
    space.ledger.open()
    space.ledger.append({type: 'entry.put', by: 'user', body: {entry: 'e1', kind: 'fact', origin: 'stated', content: {text: 'Mine'}, evidence: []}})
    const plan = {...joinPlan(emptyState('s1'), space.ledger.state(), {}), forget: ['e7']}
    const planId = saveJoinPlan(dir, plan, null)
    // The join saved its plan with the ledger, then the app stopped before the plan file was removed.
    space.ledger.startSync(fakeSetup([]), {plan, peeked: null, planId})
    assert.equal(space.ledger.syncLedger!.local.join_plan_done, planId)
    // Restarted with the merge still pending, or after a round wrote it (the mark cleared, the file still here).
    if (mergedBeforeRestart) space.ledger.syncLedger!.setLocal('pending_merge', null)
    const resume = (space as unknown as {resumeJoin(sync: unknown): void})
    resume.resumeJoin({})
    assert.equal(loadJoinPlan(dir), null, 'the file is gone')
    assert.deepEqual(space.ledger.syncLedger!.local.pending_merge, mergedBeforeRestart ? undefined : plan)
    // Another restart finds nothing to apply.
    resume.resumeJoin({})
    assert.deepEqual(space.ledger.syncLedger!.local.pending_merge, mergedBeforeRestart ? undefined : plan)
  }
})

test('11 §10.1: a joined ledger missing its merge mark while the decided plan is still saved writes the merge as decided', t => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-space-join-restore-'))
  t.after(() => rmSync(dir, {recursive: true, force: true}))
  const space = new DesktopSpace(dir, {memory: () => ({purge: []}), database: () => undefined})
  space.ledger.open()
  space.ledger.append({type: 'entry.put', by: 'user', body: {entry: 'e1', kind: 'fact', origin: 'stated', content: {text: 'Mine'}, evidence: []}})
  const plan = joinPlan(emptyState('s1'), space.ledger.state(), {})
  // An older build: the values went out one save at a time and the app stopped before the plan's mark.
  space.ledger.startSync(fakeSetup([]), {plan: {merge: null, forget: [], days: []}, peeked: null})
  const planId = saveJoinPlan(dir, plan, null)
  ;(space as unknown as {resumeJoin(sync: unknown): void}).resumeJoin({})
  assert.deepEqual(space.ledger.syncLedger!.local.pending_merge, plan)
  assert.equal(space.ledger.syncLedger!.local.join_plan_done, planId)
  assert.equal(loadJoinPlan(dir), null)
})

test('11 §10.1: a Space read empty takes nothing once this desktop has written since the read', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-space-join-empty-'))
  t.after(() => rmSync(dir, {recursive: true, force: true}))
  const space = new DesktopSpace(dir, {memory: () => ({purge: []}), database: () => undefined})
  space.ledger.open()
  Reflect.set(space, 'joined', {sync: {device: 'B'}, peeked: {genesis: false, state: emptyState('s1'), file: null}})
  space.ledger.append({type: 'entry.put', by: 'user', body: {entry: 'e1', kind: 'fact', origin: 'stated', content: {text: 'Written after the read'}, evidence: []}})
  const result = await (space as unknown as {resolveJoin(choices: object): Promise<unknown>}).resolveJoin({})
  assert.deepEqual(result, {admitted: true, unread: true, reason: 'space_without_genesis'})
  assert.equal(loadJoinPlan(dir), null)
})

test('status names the members that learn no memories as the settings log has them now, not as the last round saw', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-space-extraction-'))
  t.after(() => rmSync(dir, {recursive: true, force: true}))
  const accept: typeof fetch = () => Promise.resolve(new Response('{}', {status: 200}))
  await SpaceSync.create({localSpace: 'desktop', hubUrl: 'http://127.0.0.1:9/', store: new FileBindingStore(join(dir, 'bindings')), directory: dir, fetch: accept})
  const space = new DesktopSpace(dir, {memory: () => ({purge: []}), database: () => undefined})
  const db = {} as unknown as LedgerDatabase
  space.open(db)
  t.after(() => space.close(db))
  assert.deepEqual(space.status().extractionOff, [])
  // The desktop's SpaceLogs writes the settings log between rounds.
  writeFileSync(join(dir, 'settings-sync.json'), JSON.stringify({model: {settings: {'device.p1': {name: 'iPhone', model: 'iPhone', extraction: false}}, base: {}}}))
  assert.deepEqual(space.status().extractionOff, ['p1'])
})

/** Fails the `nth` COMMIT the database sees from now on (a crash or failure at that point of the two-phase write). */
function failCommit(db: DatabaseSync, nth: number): void {
  const exec = db.exec.bind(db)
  let seen = 0
  db.exec = (sql: string) => {
    if (sql === 'COMMIT' && ++seen === nth) {
      db.exec = exec
      throw new Error('simulated_commit_failure')
    }
    exec(sql)
  }
}

/** Fails the next ledger append (the app stopped after the local commit, before the op went out). */
function failAppend(ledger: SpaceLedger): void {
  const crash = () => {
    Reflect.deleteProperty(ledger, 'append')
    Reflect.deleteProperty(ledger, 'appendAll')
    throw new Error('simulated_crash')
  }
  Reflect.set(ledger, 'append', crash)
  Reflect.set(ledger, 'appendAll', crash)
}

function forget(store: MemoryLedgerStore, db: DatabaseSync, entryId: string): void {
  const entry = latest(db, entryId)!
  const fields: Record<string, unknown> = {...entry}
  delete fields.revision
  delete fields.supersedes
  store.memory('forget', {entry_id: entryId, candidate: {...fields, expected_revision: entry.revision, op: 'tombstone', written_by: 'user_correction', content: {}, recorded_at: now}})
}

test('the ledger hears of a local write only once it committed, and a send cut short is retried', t => {
  const f = fixture(t)
  const a = remember(f.store, 1), b = remember(f.store, 2), c = remember(f.store, 3)
  configure(f.store)
  const ledger = spaceLedgerOf(f.db())!
  const deleted = (receipt: ExplicitMemoryReceipt) => ledger.state().entries[receipt.id.slice(prefix.length)]!.deleted
  // Rolled back locally: nothing reaches the ledger.
  failCommit(f.db(), 1)
  assert.throws(() => forget(f.store, f.db(), a.id))
  assert.notEqual(latest(f.db(), a.id)!.op, 'tombstone')
  assert.equal(deleted(a), null)
  // Committed, then the app stopped before the op went out: the next pass sends it.
  failAppend(ledger)
  forget(f.store, f.db(), b.id)
  assert.equal(latest(f.db(), b.id)!.op, 'tombstone')
  assert.equal(deleted(b), null)
  // Sent, then the app stopped before the mirror recorded it: the next pass finds the forget there and records it.
  failCommit(f.db(), 2)
  forget(f.store, f.db(), c.id)
  assert.equal(deleted(c), 'user')
  assert.deepEqual(f.store.memory('space_ledger', {action: 'pull'}), {purge: []})
  assert.equal(deleted(b), 'user')
  assert.equal(deleted(c), 'user')
  assert.equal(latest(f.db(), b.id)!.op, 'tombstone')
  assert.equal(ledgerFile(f.path).state.dropped, 0)
})

test('a purge cut short before its forget went out is sent by the next pass', t => {
  const f = fixture(t)
  const a = remember(f.store, 1), b = remember(f.store, 2)
  configure(f.store)
  const ledger = spaceLedgerOf(f.db())!
  failAppend(ledger)
  f.store.memory('purge', {entry_prefix: prefix, request_id: 'purge-1', selection: {kind: 'entry', id: a.id, expected_revision: latest(f.db(), a.id)!.revision}})
  assert.equal(latest(f.db(), a.id), null)
  assert.equal(ledger.state().entries[a.id.slice(prefix.length)]!.deleted, null)
  // Any later write sends it; so would the pull after a sync round.
  remember(f.store, 3, 'Takes the early train')
  assert.equal(ledger.state().entries[a.id.slice(prefix.length)]!.deleted, 'user')
  assert.deepEqual(f.store.memory('space_ledger', {action: 'pull'}), {purge: []})
  assert.equal(latest(f.db(), a.id), null)
  assert.equal(ledger.state().entries[b.id.slice(prefix.length)]!.deleted, null)
})

test('a failed send leaves unsent local changes and purges alone in the inbound pass', t => {
  const f = fixture(t)
  const a = remember(f.store, 1, 'Drinks oat milk'), b = remember(f.store, 2, 'Lives near the river')
  configure(f.store)
  const ledger = spaceLedgerOf(f.db())!
  const id = (receipt: ExplicitMemoryReceipt) => receipt.id.slice(prefix.length)
  // Committed locally, the send failed: a forget of A and a purge of B are still unsent.
  failAppend(ledger)
  forget(f.store, f.db(), a.id)
  failAppend(ledger)
  f.store.memory('purge', {entry_prefix: prefix, request_id: 'purge-b', selection: {kind: 'entry', id: b.id, expected_revision: latest(f.db(), b.id)!.revision}})
  // Another device edits both meanwhile; the pull's own send fails too.
  ledger.append({type: 'entry.put', by: 'user', body: {entry: id(a), kind: 'fact', origin: 'stated', content: {text: 'Drinks soy milk'}, evidence: []}})
  ledger.append({type: 'entry.put', by: 'user', body: {entry: id(b), kind: 'fact', origin: 'stated', content: {text: 'Lives by the sea'}, evidence: []}})
  failAppend(ledger)
  assert.deepEqual(f.store.memory('space_ledger', {action: 'pull'}), {purge: []})
  assert.equal(latest(f.db(), a.id)!.op, 'tombstone')
  assert.equal(latest(f.db(), b.id), null)
  // The next pull sends both first; the ledger's rules decide and nothing comes back.
  assert.deepEqual(f.store.memory('space_ledger', {action: 'pull'}), {purge: []})
  assert.equal(ledger.state().entries[id(a)]!.deleted, 'user')
  assert.equal(ledger.state().entries[id(b)]!.deleted, 'user')
  assert.equal(latest(f.db(), a.id)!.op, 'tombstone')
  assert.equal(latest(f.db(), b.id), null)
})

test('a refused import loses nothing: each entry is sent on its own by the next pass', t => {
  const f = fixture(t)
  const a = remember(f.store, 1), b = remember(f.store, 2)
  const ledger = spaceLedgerOf(f.db())!
  const append = ledger.append.bind(ledger)
  Reflect.set(ledger, 'append', (spec: Parameters<SpaceLedger['append']>[0]) => spec.type === 'import' ? {id: 'x:1', outcome: 'dropped', at: now} : append(spec))
  configure(f.store)
  Reflect.deleteProperty(ledger, 'append')
  // The outbound pass after configure's commit sends the entries the import did not mark as sent.
  const file = ledgerFile(f.path)
  assert.deepEqual(texts(file.state), ['Synthetic fact 1', 'Synthetic fact 2'])
  assert.deepEqual(file.ops.map(op => op.type), ['entry.put', 'entry.put'])
  assert.deepEqual(f.store.memory('space_ledger', {action: 'pull'}), {purge: []})
  assert.equal(ledgerFile(f.path).ops.length, 2)
  assert.equal(latest(f.db(), a.id)!.content.text, 'Synthetic fact 1')
  assert.equal(latest(f.db(), b.id)!.content.text, 'Synthetic fact 2')
})
