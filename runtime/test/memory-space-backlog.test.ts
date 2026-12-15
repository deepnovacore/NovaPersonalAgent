import assert from 'node:assert/strict'
import {test, type TestContext} from 'node:test'
import {createHash} from 'node:crypto'
import {mkdtempSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {DatabaseSync} from 'node:sqlite'
import {MemoryLedgerStore} from '../src/memory-ledger/store.js'
import type {LedgerSyncSetup} from '../src/ledger-v2/space-ledger.js'
import {SyncLedger, type SyncFile} from '../src/ledger-v2/sync.js'
import {FakeIdentity, Keyring, MemoryCounters} from './support/sync-fake-hub.js'
import {sendPending, spaceLedgerOf} from '../src/memory-substrate/space-mirror.js'

// 13-desktop-spec §3.1: a backlog of local revisions the Space has not seen (memory moved in from elsewhere, or
// written while the ledger was busy) goes out on the next open. It must take time in proportion to the backlog, not
// its square: the desktop gives the whole open 30 s (`personalMemoryOpenTimeoutMs`).

const prefix = `personal:${createHash('sha256').update('user').digest('hex')}:`
const consumer = 'chat', now = '2026-12-03T10:00:00.000Z'
const grant = {revision: 1, scope_revision: 0, extraction_provider: 'fixture', embedding_provider: null, conversation_providers: [consumer]}

function fixture(t: TestContext) {
  const root = mkdtempSync(join(tmpdir(), 'nova-space-backlog-')), path = join(root, 'ledger.sqlite')
  let db!: DatabaseSync
  const open = () => {
    const store = new MemoryLedgerStore(path, p => db = new DatabaseSync(p), {spaceDirectory: path + '.space'})
    store.open()
    return store
  }
  const f = {root, path, store: open(), db: () => db}
  t.after(() => {
    f.store.close()
    rmSync(root, {recursive: true, force: true})
  })
  return f
}

const configure = (store: MemoryLedgerStore) => store.memory('space_ledger', {action: 'configure', prefix, grant: {...grant, extraction_provider: null}})

/**
 * Revisions `from` to `to` written straight into the store, as a migration from another data root leaves them: half
 * stated by the user, half inferred by the model. (Explicit writes through the memory tools cost far more per entry.)
 */
function seed(db: DatabaseSync, from: number, to: number): void {
  const insert = db.prepare('INSERT INTO memory_revisions VALUES(?,?,?)')
  db.exec('BEGIN')
  for (let index = from; index < to; index += 1) {
    const byUser = index % 2 === 0, entryId = `${prefix}e:${String(index).padStart(5, '0')}`
    const text = `Synthetic backlog fact ${index}, with some detail on what was said and when it was said`
    insert.run(entryId, 1, JSON.stringify({
      entry_id: entryId, revision: 1, supersedes: null, kind: byUser ? 'fact' : 'preference', origin: byUser ? 'stated' : 'inferred',
      written_by: byUser ? 'user_correction' : 'merge', evidence_refs: [`${prefix}ev:${index}`], entity_refs: [],
      content: {text, quote: text}, valid_until: null, op: 'add', recorded_at: now,
    }))
  }
  db.exec('COMMIT')
}

/** A synced ledger connected to its hub: own writes wait in `pending` until the hub confirms them. */
function connect(ledger: NonNullable<ReturnType<typeof spaceLedgerOf>>, saving: () => void = () => {}, counting: () => void = () => {}): () => SyncFile {
  const identity = new FakeIdentity('B', new Keyring()), counters = new MemoryCounters()
  const write = counters.write.bind(counters)
  counters.write = value => { counting(); write(value) }
  const setup: LedgerSyncSetup = {hubSpace: 's1', device: 'B', options: save => ({identity, counters, save: file => { saving(); save(file) }})}
  const peeked: SyncFile = {...SyncLedger.join('s1', setup.options(() => {})).snapshotFile(), genesis: {state: 'done', gen: 1}}
  ledger.startSync(setup, {plan: null, peeked})
  assert.equal(ledger.syncLedger?.connected, true)
  return () => ledger.syncLedger!.snapshotFile()
}

const IMPORTED = 300, BACKLOG = 500

test('a backlog of unsent revisions goes out in time linear in its size, and a repeated open sends none of it again', {timeout: 120_000}, t => {
  const f = fixture(t)
  const ledger = spaceLedgerOf(f.db())!
  const file = connect(ledger)
  // Memory the Space already holds (one import op), so every later put replays against a full state.
  seed(f.db(), 0, IMPORTED)
  assert.deepEqual(configure(f.store), {imported: IMPORTED})
  assert.equal(file().pending.length, 1)

  // The backlog: revisions the mirror has never sent, as a migration into the data root leaves them.
  seed(f.db(), IMPORTED, IMPORTED + BACKLOG)
  assert.equal(file().pending.length, 1)

  const started = performance.now()
  configure(f.store)
  const elapsed = performance.now() - started
  t.diagnostic(`backlog of ${BACKLOG} sent in ${Math.round(elapsed)} ms`)
  const pending = file().pending
  assert.equal(pending.length, 1 + BACKLOG)
  assert.equal(Object.values(ledger.state().entries).filter(entry => entry.deleted === null).length, IMPORTED + BACKLOG)
  assert.ok(elapsed < 2_000, `backlog took ${Math.round(elapsed)} ms`)

  // Sent, then the app stopped before the mirror recorded it: the next open finds the ledger holding each revision
  // (still pending, the hub has not confirmed it) and records that instead of appending it again.
  f.db().exec(`DELETE FROM space_mirror WHERE entry_id IN (SELECT entry_id FROM space_mirror ORDER BY entry_id DESC LIMIT ${BACKLOG})`)
  configure(f.store)
  configure(f.store)
  assert.equal(file().pending.length, 1 + BACKLOG)
  assert.equal(Number(f.db().prepare('SELECT count(*) AS n FROM space_mirror WHERE op<>\'\'').get()!.n), IMPORTED + BACKLOG)
})

test('a send whose save failed is not taken as sent: the next open sends it', t => {
  const f = fixture(t)
  const ledger = spaceLedgerOf(f.db())!
  let fail = false
  const file = connect(ledger, () => { if (fail) throw new Error('simulated_disk_full') })
  seed(f.db(), 0, 2)
  configure(f.store)
  seed(f.db(), 2, 5)
  fail = true
  configure(f.store)
  fail = false
  // Nothing reached the disk, so nothing of it is shown or kept in memory either.
  assert.equal(file().pending.length, 1)
  assert.equal(ledger.syncLedger!.head().state.entries['e:00002'], undefined)
  ledger.refresh()
  assert.equal(ledger.state().entries['e:00002'], undefined)
  configure(f.store)
  assert.equal(file().pending.length, 4)
  assert.equal(Number(f.db().prepare('SELECT count(*) AS n FROM space_mirror WHERE op<>\'\'').get()!.n), 5)
})

test('a forget whose save failed still keeps its text from going out', t => {
  const f = fixture(t)
  const ledger = spaceLedgerOf(f.db())!
  let fail = false
  const file = connect(ledger, () => { if (fail) throw new Error('simulated_disk_full') })
  seed(f.db(), 0, 1)
  configure(f.store)
  seed(f.db(), 1, 3)
  configure(f.store)
  assert.match(JSON.stringify(file().pending), /Synthetic backlog fact 2,/u)
  // The user forgets entry 2 (and a third arrives in the same pass): the write of the forget fails.
  const entryId = `${prefix}e:00002`
  f.db().prepare('INSERT INTO memory_revisions VALUES(?,?,?)').run(entryId, 2, JSON.stringify({
    entry_id: entryId, revision: 2, supersedes: 1, kind: 'fact', origin: 'stated', written_by: 'user_correction',
    evidence_refs: [`${prefix}ev:2`], entity_refs: [], content: {}, valid_until: null, op: 'tombstone', recorded_at: now,
  }))
  seed(f.db(), 3, 4)
  fail = true
  configure(f.store)
  fail = false
  // The erase stays in force in memory, so a round before the retry sends no text of it; the put did not go along.
  assert.doesNotMatch(JSON.stringify(file().pending), /Synthetic backlog fact 2,/u)
  assert.equal(ledger.syncLedger!.head().state.entries['e:00003'], undefined)
  configure(f.store)
  assert.equal(ledger.state().entries['e:00002']!.deleted, 'user')
  assert.equal(ledger.state().entries['e:00003']!.deleted, null)
  assert.doesNotMatch(JSON.stringify(file()), /Synthetic backlog fact 2,/u)
})

test('two forgets in one pass: the second failing does not take back the text the first blanked', t => {
  const f = fixture(t)
  const ledger = spaceLedgerOf(f.db())!
  let fail = false
  // Counters are reserved 64 at a time: the import takes n 1, the puts 2-63, the first forget 64, and the second
  // forget's reservation fails.
  const file = connect(ledger, () => {}, () => {
    if (!fail) return
    fail = false
    throw new Error('simulated_counter_failure')
  })
  seed(f.db(), 0, 1)
  configure(f.store)
  seed(f.db(), 1, 63)
  configure(f.store)
  assert.equal(file().n, 63)
  const forget = (index: number) => {
    const entryId = `${prefix}e:${String(index).padStart(5, '0')}`
    f.db().prepare('INSERT INTO memory_revisions VALUES(?,?,?)').run(entryId, 2, JSON.stringify({
      entry_id: entryId, revision: 2, supersedes: 1, kind: 'fact', origin: 'stated', written_by: 'user_correction',
      evidence_refs: [`${prefix}ev:${index}`], entity_refs: [], content: {}, valid_until: null, op: 'tombstone', recorded_at: now,
    }))
  }
  forget(2)
  forget(4)
  fail = true
  sendPending(f.db())
  assert.equal(fail, false)
  assert.doesNotMatch(JSON.stringify(file()), /Synthetic backlog fact 2,/u)
  assert.match(JSON.stringify(file()), /Synthetic backlog fact 4,/u)
  configure(f.store)
  assert.doesNotMatch(JSON.stringify(file()), /Synthetic backlog fact [24],/u)
})
