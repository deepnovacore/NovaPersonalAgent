import {test} from 'node:test'
import assert from 'node:assert/strict'
import {SyncLedger, type Hub, type SyncFile} from '../src/ledger-v2/sync.js'
import {emptyCheckpoint, replay, type Json, type LedgerState} from '../src/ledger-v2/index.js'
import {FakeHub, FakeIdentity, Keyring, MemoryCounters, NetworkError, reveal} from './support/sync-fake-hub.js'

// 11-sync-spec.md against an in-process hub.

const SPACE = 's1'
let clock = 0
const at = (): string => new Date(Date.UTC(2026, 11, 2, 8, 0, 0) + (clock += 1000)).toISOString()

interface Device {
  name: string
  ledger: SyncLedger
  saved: SyncFile | null
  counters: MemoryCounters
  identity: FakeIdentity
  hub: Hub
  /** Text this device erased: no later save of its file may contain it. */
  forbidden: Set<string>
  leaks: string[]
  /** The cursor of every save, in order. */
  cursors: number[]
}

function options(d: Pick<Device, 'identity' | 'counters'> & {saved?: SyncFile | null}, hub: FakeHub, sink: (file: SyncFile) => void, extra: object = {}) {
  return {identity: d.identity, counters: d.counters, save: sink, maxEntryBytes: hub.maxEntryBytes, ...extra}
}

function makeDevice(hub: FakeHub, keys: Keyring, name: string, mode: 'create' | 'join', extra: object = {}): Device {
  const identity = new FakeIdentity(name, keys)
  const counters = new MemoryCounters()
  const device = {name, identity, counters, saved: null, hub: hub.as(name), forbidden: new Set(), leaks: [], cursors: []} as unknown as Device
  const sink = (file: SyncFile): void => {
    device.saved = file
    device.cursors.push(file.cursor)
    if (device.forbidden.size > 0) {
      const text = reveal(file)
      for (const secret of device.forbidden) {
        if (!text.includes(secret)) continue
        device.leaks.push(secret)
        if (process.env.SYNC_DIAG) console.log('LEAK', device.name, (['checkpoint', 'confirmed', 'pending', 'outbox', 'open'] as const).filter(key => reveal(file[key]).includes(secret)), file.voided, file.outbox.map(r => [r.t, r.kind]), file.open.map(g => [g.from, g.t, g.records.length]))
      }
    }
  }
  device.ledger = mode === 'create' ? SyncLedger.create(SPACE, options(device, hub, sink, extra)) : SyncLedger.join(SPACE, options(device, hub, sink, extra))
  return device
}

function reopen(device: Device, hub: FakeHub, file: SyncFile, extra: object = {}): void {
  const sink = (next: SyncFile): void => {
    device.saved = next
    if (device.forbidden.size > 0) {
      const text = reveal(next)
      for (const secret of device.forbidden) if (text.includes(secret)) device.leaks.push(secret)
    }
  }
  device.ledger = SyncLedger.open(file, options(device, hub, sink, extra))
}

async function trySync(device: Device): Promise<void> {
  try {
    await device.ledger.sync(device.hub)
  } catch (error) {
    if (!(error instanceof NetworkError)) throw error
  }
}

/** Sync every reachable device until nothing changes. */
async function settle(devices: Device[], rounds = 12): Promise<void> {
  for (let round = 0; round < rounds; round += 1) {
    for (const device of devices) await trySync(device)
  }
}

const strip = (state: LedgerState): unknown => ({...state, dropped: 0})

function assertConverged(devices: Device[]): void {
  const [first, ...rest] = devices
  for (const device of rest) {
    assert.deepEqual(strip(device.ledger.state()), strip(first!.ledger.state()), `${device.name} vs ${first!.name}`)
  }
  for (const device of devices) assert.deepEqual(device.ledger.snapshotFile().pending, [], `${device.name} has pending`)
}

const put = (entry: string, text: string, by: 'user' | 'model' = 'user', base?: string) => ({
  by, at: at(), type: 'entry.put',
  body: {entry, kind: 'fact', origin: by === 'user' ? 'stated' : 'inferred', content: {text}, evidence: [{ref: `local:chat:c1:${entry}`, quote: text}], ...(base === undefined ? {} : {base})} as Json,
})
const forget = (entry: string) => ({by: 'user' as const, at: at(), type: 'entry.forget', body: {entry} as Json})
const todo = (request: string, title: string) => ({by: 'user' as const, at: at(), type: 'life.apply', body: {request, input: {op: 'create', kind: 'todo', title}} as Json})

async function twoDevices(extra: object = {}, hubOptions = {}): Promise<{hub: FakeHub, keys: Keyring, a: Device, b: Device}> {
  const hub = new FakeHub(SPACE, hubOptions)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create', extra)
  await a.ledger.sync(a.hub) // genesis + close
  const b = makeDevice(hub, keys, 'B', 'join', extra)
  await settle([a, b], 3)
  return {hub, keys, a, b}
}

test('a local ledger becomes the genesis; a joining device reads it', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(put('e1', 'likes green tea'))
  a.ledger.write(todo('r1', 'Buy milk'))
  assert.equal(a.ledger.connected, false)
  await a.ledger.sync(a.hub)
  assert.equal(a.saved!.genesis.state, 'done')
  const b = makeDevice(hub, keys, 'B', 'join')
  await settle([a, b], 2)
  assert.equal(b.saved!.genesis.state, 'done')
  assert.deepEqual(strip(b.ledger.state()), strip(a.ledger.state()))
  assert.equal(b.ledger.state().life.todos.length, 1)
})

test('offline edits on two devices converge; the user edit wins over a stale model write', async () => {
  const {hub, a, b} = await twoDevices()
  a.ledger.write(put('e1', 'v1'))
  await settle([a, b], 2)
  const base = b.ledger.state().entries.e1!.op as string
  hub.offline.add('A')
  hub.offline.add('B')
  a.ledger.write(put('e1', 'user says v2'))
  b.ledger.write(put('e1', 'model guess', 'model', base))
  b.ledger.write(todo('r2', 'Call mum'))
  hub.offline.clear()
  await settle([b, a])
  assertConverged([a, b])
  assert.deepEqual(a.ledger.state().entries.e1!.content, {text: 'user says v2'})
  assert.equal(a.ledger.state().life.todos.length, 1)
})

test('a lost ack is retried with the same bytes and applied once', async () => {
  const {hub, a, b} = await twoDevices()
  hub.dropAck.add('A')
  a.ledger.write(todo('r1', 'Buy milk'))
  await trySync(a)
  const before = hub.lastSeq
  await settle([a, b])
  assert.equal(hub.lastSeq, before)
  assertConverged([a, b])
  assert.equal(b.ledger.state().life.todos.length, 1)
})

test('forgetting offline leaves no text on this device, and the hub is compacted past it', async () => {
  const {hub, a, b} = await twoDevices()
  a.ledger.write(put('e1', 'SECRET-ONE'))
  await settle([a, b], 2)
  hub.offline.add('A')
  a.ledger.write(put('e2', 'SECRET-TWO'))
  a.ledger.write(forget('e1'))
  a.ledger.write(forget('e2'))
  assert.doesNotMatch(reveal(a.saved), /SECRET/)
  hub.offline.clear()
  await settle([a, b])
  assertConverged([a, b])
  assert.doesNotMatch(reveal(a.saved), /SECRET/)
  assert.doesNotMatch(reveal(b.saved), /SECRET/)
  assert.doesNotMatch(hub.plaintext(), /SECRET/)
  assert.equal(a.ledger.state().entries.e1!.deleted, 'user')
})

const mergeCopy = (id: string, text: string): Json => ({
  id, kind: 'fact', origin: 'stated', written_by: 'user', deleted: null, content: {text},
  evidence: [{ref: `local:chat:c9:${id}`, quote: text, hash: 'a'.repeat(64)}], hashes: ['a'.repeat(64)],
  valid_until: null, created_at: '2026-11-01T00:00:00Z', updated_at: '2026-11-01T00:00:00Z',
})

test('forgetting an item an unfolded merge skipped as identical forks no ghost and equals folding first', async () => {
  for (const foldFirst of [false, true]) {
    const hub = new FakeHub(SPACE)
    const keys = new Keyring()
    const a = makeDevice(hub, keys, 'A', 'create')
    a.ledger.write(put('e1', 'SECRET-COFFEE'))
    await a.ledger.sync(a.hub) // e1 is in the genesis checkpoint
    const b = makeDevice(hub, keys, 'B', 'join', foldFirst ? {foldAt: 1} : {})
    await settle([a, b], 3)
    b.ledger.write({by: 'system', at: at(), type: 'merge', body: {memory: [mergeCopy('e1', 'SECRET-COFFEE')]}})
    await settle([a, b], 3)
    assert.equal(b.saved!.confirmed.length, foldFirst ? 0 : 1)
    hub.offline.add('B')
    b.forbidden.add('SECRET-COFFEE')
    b.ledger.write(forget('e1'))
    assert.deepEqual(Object.keys(b.ledger.state().entries), ['e1'], `no ghost (foldFirst=${foldFirst})`)
    // 11 §10.4: a merge copy that decided by comparing keeps its text until the erase is folded in.
    if (foldFirst) assert.deepEqual(b.leaks, [])
    else assert.doesNotMatch(reveal({...b.saved!, confirmed: []}), /SECRET-COFFEE/)
    hub.offline.clear()
    await settle([a, b])
    assertConverged([a, b])
    assert.deepEqual(Object.keys(a.ledger.state().entries), ['e1'])
    assert.equal(a.ledger.state().entries.e1!.deleted, 'user')
    assert.doesNotMatch(reveal(b.saved), /SECRET-COFFEE/)
  }
})

test('11 §9: forgetting offline before an identical merge arrives forks no copy of the forgotten text', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(put('e1', 'SECRET-TEA'))
  await a.ledger.sync(a.hub)
  const b = makeDevice(hub, keys, 'B', 'join')
  await settle([a, b], 3)
  // B forgets e1 offline: its checkpoint item is blanked before the merge is read.
  hub.offline.add('B')
  b.ledger.write(forget('e1'))
  // A publishes a merge whose copy of e1 is identical: skipped on the formal log.
  a.ledger.write({by: 'system', at: at(), type: 'merge', body: {memory: [mergeCopy('e1', 'SECRET-TEA')]}})
  await a.ledger.sync(a.hub)
  hub.offline.clear()
  await settle([a, b])
  assertConverged([a, b])
  assert.deepEqual(Object.keys(b.ledger.state().entries), ['e1'])
  assert.equal(b.ledger.state().entries.e1!.deleted, 'user')
  assert.doesNotMatch(reveal(b.saved), /SECRET-TEA/)
  assert.equal(b.saved!.checkpoint.erased, undefined, 'the comparison hashes go once the erase is folded')
})

test('11 §9: forgetting offline keeps the fork a merge makes of a different copy', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(put('e1', 'SECRET-MILK'))
  await a.ledger.sync(a.hub)
  const b = makeDevice(hub, keys, 'B', 'join')
  await settle([a, b], 3)
  const blank = {...(mergeCopy('e1', '') as Record<string, Json>), content: {}, evidence: [{ref: 'local:chat:c9:e1', hash: 'a'.repeat(64)}]}
  hub.offline.add('B')
  b.ledger.write(forget('e1'))
  // Blanked in B's checkpoint, e1 now reads like this copy; on the formal log they differ and the merge forks.
  a.ledger.write({by: 'system', at: at(), type: 'merge', body: {memory: [blank]}})
  await a.ledger.sync(a.hub)
  const forked = Object.keys(a.ledger.state().entries).find(id => id.startsWith('e1~'))
  assert.ok(forked !== undefined)
  hub.offline.clear()
  await settle([a, b])
  assertConverged([a, b])
  assert.deepEqual(Object.keys(b.ledger.state().entries).sort(), ['e1', forked])
})

test('an erase after a lost ack drops the sealed bytes and never resends what already landed', async () => {
  const {hub, a, b} = await twoDevices()
  hub.dropAck.add('A')
  a.ledger.write(put('e1', 'SECRET-ACK'))
  await trySync(a)
  hub.offline.add('A')
  a.ledger.write(forget('e1'))
  assert.equal(a.saved!.outbox.length, 0)
  assert.doesNotMatch(reveal(a.saved), /SECRET/)
  hub.offline.clear()
  await settle([a, b])
  assertConverged([a, b])
  assert.doesNotMatch(reveal(a.saved), /SECRET/)
  assert.doesNotMatch(reveal(b.saved), /SECRET/)
  assert.doesNotMatch(hub.plaintext(), /SECRET/)
})

test('a device behind the compaction point starts again from the snapshot', async () => {
  const {hub, a, b} = await twoDevices({owner: true, snapshotEvery: 3})
  hub.offline.add('B')
  for (let index = 0; index < 8; index += 1) {
    a.ledger.write(todo(`r${index}`, `task ${index}`))
    await trySync(a)
  }
  await trySync(a)
  assert.ok(hub.floorSeq > b.saved!.cursor)
  hub.offline.clear()
  await settle([a, b])
  assertConverged([a, b])
  assert.equal(b.ledger.state().life.todos.length, 8)
})

test('a hub answering cursor_expired with an older snapshot than the cursor is a reset, not a rollback', async () => {
  const {hub, a, b} = await twoDevices({owner: true, snapshotEvery: 2})
  for (let index = 0; index < 4; index += 1) {
    a.ledger.write(todo(`r${index}`, `t${index}`))
    await trySync(a)
  }
  await settle([a, b], 2)
  const old = structuredClone(hub.snapshot)
  assert.ok(old !== null && old.snapshotSeq > 0)
  b.ledger.write(todo('rb', 'tb'))
  await trySync(b)
  await trySync(b)
  hub.offline.add('B')
  for (let index = 4; index < 8; index += 1) {
    a.ledger.write(todo(`r${index}`, `t${index}`))
    await trySync(a)
  }
  await trySync(a)
  assert.ok(hub.floorSeq > b.saved!.cursor && b.saved!.cursor > old.snapshotSeq)
  hub.offline.clear()
  hub.snapshot = old
  await trySync(b)
  assert.equal(b.ledger.broken, 'hub_reset')
  assert.ok(b.saved!.cursor > old.snapshotSeq)
})

test('a hub page that replays records at or behind the cursor is a reset, not a rewind', async () => {
  const {a, b} = await twoDevices()
  a.ledger.write(todo('r1', 't1'))
  await trySync(a)
  await trySync(b)
  const cursor = b.saved!.cursor
  assert.ok(cursor > 1)
  a.ledger.write(todo('r2', 't2'))
  await trySync(a)
  const honest = b.hub
  // The hub answers from an older position while still claiming a head past the cursor.
  b.hub = {...honest, read: async (after, limit) => honest.read(Math.max(0, after - 1), limit)}
  await trySync(b)
  assert.equal(b.ledger.broken, 'hub_reset')
  assert.equal(b.saved!.cursor, cursor)
})

test('an op too large for one record travels in parts; others keep going while a group is open', async () => {
  const {hub, a, b} = await twoDevices({}, {maxEntryBytes: 4096})
  const big = 'x'.repeat(10_000)
  hub.dropAck.add('A')
  a.ledger.write(put('big', big))
  await trySync(a) // first part lands, its answer is lost, A stops
  hub.offline.add('A')
  b.ledger.write(todo('r1', 'Buy milk'))
  await trySync(b)
  hub.offline.clear()
  await settle([a, b])
  assertConverged([a, b])
  assert.equal((b.ledger.state().entries.big!.content as {text: string}).text, big)
})

test('a joining device reads the formal log from a snapshot and later records', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create', {owner: true, snapshotEvery: 2})
  await a.ledger.sync(a.hub)
  for (let index = 0; index < 6; index += 1) {
    a.ledger.write(todo(`r${index}`, `t${index}`))
    await a.ledger.sync(a.hub)
  }
  await a.ledger.sync(a.hub)
  assert.ok(hub.snapshot !== null)
  const c = makeDevice(hub, keys, 'C', 'join')
  await settle([a, c])
  assertConverged([a, c])
})

test('a record in a newer ledger format stops reading until the app is updated', async () => {
  const {hub, keys, a, b} = await twoDevices()
  const rogue = new FakeIdentity('A', keys)
  const entry = {v: 1 as const, space: SPACE, id: 'r-999', from: 'A', epoch: 1, body: ''}
  entry.body = rogue.seal(1, `${SPACE}|A|1|r-999`, JSON.stringify({v: 1, ledger: 4, kind: 'ops', ops: []}))
  const cursor = b.saved!.cursor
  await hub.as('A').append({...entry, sig: rogue.sign(entry)})
  a.ledger.write(todo('r1', 'later'))
  await settle([a, b], 3)
  assert.equal(b.saved!.cursor, cursor)
})

test('a missing key stops reading before that record and resumes once it arrives', async () => {
  const {hub, keys, a, b} = await twoDevices()
  keys.epoch = 2
  keys.grant('A', 2)
  a.ledger.write(todo('r1', 'new epoch'))
  await settle([a, b], 3)
  assert.equal(b.ledger.state().life.todos.length, 0)
  // 11 §10.1: a read that stopped at the record is not a read to the head (a join must not compare with it).
  assert.equal(b.ledger.readToHead, false)
  keys.grant('B', 2)
  await settle([a, b], 3)
  assertConverged([a, b])
  assert.equal(b.ledger.readToHead, true)
  void hub
})

test('writeAll saves all of its ops and local values, or none of them', async () => {
  const {a} = await twoDevices()
  const before = a.ledger.state()
  assert.throws(() => a.ledger.writeAll([todo('r1', 'kept?'), {...todo('r9', 'bad'), at: 'not a time'}], {pending_merge: null, mark: true}))
  assert.deepEqual(a.ledger.state(), before)
  assert.equal(a.ledger.local.mark, undefined)
  const ops = a.ledger.writeAll([todo('r2', 'one'), todo('r3', 'two')], {mark: true})
  assert.equal(ops[1]!.n, ops[0]!.n + 1)
  assert.equal(a.ledger.local.mark, true)
  assert.equal(a.saved!.local.mark, true)
  assert.equal(a.ledger.state().life.todos.length, 2)
})

test('a rolled-back ledger file does not reuse op ids', async () => {
  const {hub, a, b} = await twoDevices()
  a.ledger.write(todo('r1', 'one'))
  await settle([a, b], 2)
  const stale = structuredClone(a.saved!)
  a.ledger.write(todo('r2', 'two'))
  await settle([a, b], 2)
  reopen(a, hub, stale)
  const op = a.ledger.write(todo('r3', 'three'))
  assert.ok(op.n > 2, `n=${op.n}`)
  await settle([a, b])
  assertConverged([a, b])
  assert.equal(b.ledger.state().life.todos.length, 3)
})

test('disabling sync on the only device deletes the hub copy; enabling again keeps ids unique', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(todo('r1', 'one'))
  await a.ledger.sync(a.hub)
  a.ledger.write(todo('r2', 'two'))
  await a.ledger.sync(a.hub)
  a.ledger.disable()
  await a.ledger.sync(a.hub)
  assert.equal(a.saved!.genesis.state, 'none')
  assert.equal(hub.lastSeq, 0)
  const op = a.ledger.write(todo('r3', 'three'))
  await a.ledger.sync(a.hub)
  assert.equal(a.saved!.genesis.state, 'done')
  assert.ok(op.n >= 3)
  const b = makeDevice(hub, keys, 'B', 'join')
  await settle([a, b])
  assertConverged([a, b])
  assert.equal(b.ledger.state().life.todos.length, 3)
})

test('disabling refuses while another device is a member', async () => {
  const {a, b} = await twoDevices()
  a.ledger.disable()
  await a.ledger.sync(a.hub)
  assert.equal(a.saved!.genesis.state, 'done')
  void b
})

test('over quota, an erase still reaches the hub and frees space', async () => {
  const {hub, a, b} = await twoDevices({}, {quota: 6000, grace: 2500, maxEntryBytes: 2048})
  hub.offline.add('A')
  a.ledger.write(put('e1', 'SECRET-Q'))
  for (let index = 0; index < 12; index += 1) a.ledger.write(todo(`r${index}`, `${'pad'.repeat(80)}${index}`))
  a.ledger.write(forget('e1'))
  hub.offline.clear()
  await trySync(a)
  assert.equal(a.saved!.quota, true, 'the hub went over quota')
  assert.ok(hub.floorSeq > 0, 'emergency compaction freed space')
  await settle([a, b], 30)
  assert.doesNotMatch(hub.plaintext(), /SECRET/)
  assert.ok(hub.floorSeq > 0, 'compacted')
  assert.equal(a.ledger.state().entries.e1!.deleted, 'user')
  assert.equal(b.ledger.state().entries.e1!.deleted, 'user')
  assert.doesNotMatch(reveal(b.saved), /SECRET/)
  // Compaction lifted the limit: ordinary writes flow again.
  assert.equal(a.saved!.quota, false)
  a.ledger.write(todo('after', 'after compaction'))
  await settle([a, b], 4)
  assertConverged([a, b])
  assert.equal(a.saved!.quota, false)
})

// ---- regressions from the S4 code review ----

/** Ids in the formal log a file covers: its checkpoint's `seen` plus `confirmed`. */
function landedIds(file: SyncFile): Set<string> {
  const ids = new Set(file.confirmed.map(op => op.id))
  for (const [device, ranges] of Object.entries(file.checkpoint.seen)) {
    for (const [lo, hi] of ranges) for (let n = lo; n <= hi; n += 1) ids.add(`${device}:${n}`)
  }
  return ids
}

/** The device's hub, with appends after the first `ok` ones failing like a dropped connection. */
function failAfter(hub: Hub, ok: number): Hub {
  let left = ok
  return {
    ...hub,
    append: async entry => {
      if (left <= 0) throw new NetworkError('offline')
      left -= 1
      return hub.append(entry)
    },
  }
}

/** The device's hub, with append answers held until `release` is called. */
function holdAnswers(hub: Hub): {hub: Hub, release: () => void} {
  let release!: () => void
  const gate = new Promise<void>(resolve => {
    release = resolve
  })
  return {
    hub: {
      ...hub,
      append: async entry => {
        const result = await hub.append(entry)
        await gate
        return result
      },
    },
    release,
  }
}

const tick = (): Promise<void> => new Promise(resolve => setImmediate(resolve))

test('an answer for an abandoned genesis does not drop the next generation', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(put('e1', 'keep me'))
  const held = holdAnswers(a.hub)
  const round = a.ledger.sync(held.hub)
  await tick()
  a.ledger.write(put('s1', 'SECRET-GEN'))
  a.ledger.write(forget('s1'))
  held.release()
  await round
  await settle([a], 4)
  // The replacement generation itself reached the hub.
  assert.ok(hub.history.some(entry => entry.from === 'A' && reveal(entry).includes('"gen":2')))
  const b = makeDevice(hub, keys, 'B', 'join')
  await settle([a, b], 4)
  assertConverged([a, b])
  assert.deepEqual(b.ledger.state().entries.e1!.content, {text: 'keep me'})
  await settle([a, b], 4)
  assert.doesNotMatch(hub.plaintext(), /SECRET/)
})

test('a multipart op cut off after its first part is resent whole once its text is erased', async () => {
  const {hub, a, b} = await twoDevices({}, {maxEntryBytes: 4096})
  a.ledger.write(put('big', `SECRET-BIG ${'x'.repeat(10_000)}`))
  await a.ledger.sync(failAfter(a.hub, 1)).catch(() => undefined)
  a.ledger.write(forget('big'))
  await settle([a, b])
  assertConverged([a, b])
  assert.equal(b.ledger.state().entries.big!.deleted, 'user')
  for (const device of [a, b]) assert.doesNotMatch(reveal(device.saved), /SECRET/)
  assert.doesNotMatch(hub.plaintext(), /SECRET/)
})

test('a cut-off multipart op leaves no readable fragment in the local file once erased', async () => {
  for (const pullFirst of [false, true]) {
    const {hub, a, b} = await twoDevices({}, {maxEntryBytes: 4096})
    a.ledger.write(put('big', `SECRET-BIG ${'x'.repeat(10_000)}`))
    await a.ledger.sync(failAfter(a.hub, 1)).catch(() => undefined)
    if (pullFirst) await a.ledger.pull(a.hub)
    a.ledger.write(forget('big'))
    assert.doesNotMatch(reveal(a.saved), /SECRET/, `right after forget, pullFirst=${pullFirst}`)
    await a.ledger.pull(a.hub)
    assert.doesNotMatch(reveal(a.saved), /SECRET/, `after the next pull, pullFirst=${pullFirst}`)
    await settle([a, b])
    assertConverged([a, b])
    for (const device of [a, b]) assert.doesNotMatch(reveal(device.saved), /SECRET/)
    assert.doesNotMatch(hub.plaintext(), /SECRET/)
  }
})

/** The device's hub, with the first read held until `release` is called. */
function holdFirstRead(hub: Hub): {hub: Hub, release: () => void} {
  let release!: () => void
  const gate = new Promise<void>(resolve => {
    release = resolve
  })
  let first = true
  return {
    hub: {
      ...hub,
      read: async (after, limit) => {
        const page = await hub.read(after, limit)
        if (first) {
          first = false
          await gate
        }
        return page
      },
    },
    release,
  }
}

test('after a key change abandons a group, an offline forget leaves no fragment', async () => {
  const {keys, a, b} = await twoDevices({}, {maxEntryBytes: 4096})
  a.ledger.write(put('big', `SECRET-ROT ${'x'.repeat(10_000)}`))
  await a.ledger.sync(failAfter(a.hub, 1)).catch(() => undefined)
  keys.epoch = 2
  keys.grant('A', 2)
  keys.grant('B', 2)
  await trySync(a)
  a.forbidden.add('SECRET-ROT')
  a.ledger.write(forget('big'))
  await settle([a, b])
  assertConverged([a, b])
  assert.deepEqual(a.leaks, [])
})

test('a pull waiting on the network cannot overwrite a newer forget', async () => {
  const {a, b} = await twoDevices()
  a.ledger.write(put('e1', 'SECRET-RACE'))
  await settle([a, b], 2)
  const slow = holdFirstRead(a.hub)
  const first = a.ledger.pull(slow.hub)
  await tick()
  b.ledger.write(forget('e1'))
  await trySync(b)
  const second = a.ledger.sync(a.hub)
  // Give the round time to finish if nothing holds it back, then let the old read complete.
  await Promise.race([second, new Promise(resolve => setTimeout(resolve, 30))])
  slow.release()
  await Promise.all([first, second])
  // A stale read installed late would move the saved cursor back.
  for (let index = 1; index < a.cursors.length; index += 1) {
    assert.ok(a.cursors[index]! >= a.cursors[index - 1]!, `cursor went back: ${a.cursors.join(',')}`)
  }
  await settle([a, b])
  assertConverged([a, b])
  assert.doesNotMatch(reveal(a.saved), /SECRET/)
})

test('a group fully delivered is kept while reading pauses at a missing key', async () => {
  const {hub, keys, a, b} = await twoDevices({}, {maxEntryBytes: 4096})
  a.ledger.write(put('big', `kept ${'x'.repeat(10_000)}`))
  await a.ledger.sync(failAfter(a.hub, 1)).catch(() => undefined)
  await a.ledger.pull(a.hub)
  const c = new FakeIdentity('C', keys)
  const entry = {v: 1 as const, space: SPACE, id: 'r-1', from: 'C', epoch: 3, body: ''}
  entry.body = c.seal(3, `${SPACE}|C|3|r-1`, JSON.stringify({v: 1, ledger: 2, kind: 'ops', ops: []}))
  await hub.as('C').append({...entry, sig: c.sign(entry)})
  await settle([a, b], 3)
  keys.grant('A', 3)
  keys.grant('B', 3)
  await settle([a, b])
  assertConverged([a, b])
  assert.ok((a.ledger.state().entries.big!.content as {text: string}).text.startsWith('kept'))
})

test('a creator that lost its counter entry during genesis still finishes it', async () => {
  const hub = new FakeHub(SPACE, {maxEntryBytes: 2048})
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(put('e1', 'y'.repeat(5000)))
  await a.ledger.sync(failAfter(a.hub, 2)).catch(() => undefined)
  assert.equal(a.saved!.genesis.state, 'sealed')
  a.counters = new MemoryCounters()
  reopen(a, hub, a.saved!)
  await settle([a], 4)
  assert.equal(a.ledger.broken, null)
  assert.equal(a.saved!.genesis.state, 'done')
  const b = makeDevice(hub, keys, 'B', 'join')
  await settle([a, b], 3)
  assertConverged([a, b])
})

test('snapshot parts fit the record limit with wide characters', async () => {
  const {hub, a, b} = await twoDevices()
  a.ledger.write(put('cjk', '汉'.repeat(30_000)))
  a.ledger.write(put('e2', 'short'))
  await settle([a, b], 3)
  a.ledger.write(forget('e2'))
  await settle([a, b])
  assertConverged([a, b])
  assert.notEqual(hub.snapshot, null)
  const witness = makeDevice(hub, new Keyring(), 'W', 'join')
  void witness
})

test('integral numbers written as 2.0 read the same in every engine', async () => {
  const {hub, keys, a, b} = await twoDevices()
  const c = new FakeIdentity('C', keys)
  const op = {id: 'C:1', device: 'C', n: 1, at: at(), by: 'user', type: 'life.apply', body: {request: 'rf', input: {op: 'create', kind: 'todo', title: 'float'}}}
  const text = `{"v":1.0,"ledger":2.0,"kind":"ops","ops":[${JSON.stringify(op)}]}`
  const entry = {v: 1 as const, space: SPACE, id: 'r-1', from: 'C', epoch: 1, body: ''}
  entry.body = c.seal(1, `${SPACE}|C|1|r-1`, text)
  await hub.as('C').append({...entry, sig: c.sign(entry)})
  await settle([a, b], 2)
  assertConverged([a, b])
  assert.equal(b.ledger.state().life.todos[0]!.title, 'float')
})

test('a draft with a malformed envelope is refused at write time', async () => {
  const {a} = await twoDevices()
  assert.throws(() => a.ledger.write({...todo('r1', 'x'), at: 'not-a-date'}), /invalid_op/)
  a.ledger.write(todo('r2', 'fine'))
  await settle([a], 3)
  assert.deepEqual(a.ledger.snapshotFile().pending, [])
})

test('a snapshot never carries an unfinished group; the sender resends the whole op', async () => {
  for (const forgetIt of [false, true]) {
    const hub = new FakeHub(SPACE, {maxEntryBytes: 4096})
    const keys = new Keyring()
    const a = makeDevice(hub, keys, 'A', 'create')
    await a.ledger.sync(a.hub)
    const b = makeDevice(hub, keys, 'B', 'join', {owner: true, snapshotEvery: 3})
    await settle([a, b], 3)
    a.ledger.write(put('big', `SECRET-AWAY ${'x'.repeat(10_000)}`))
    await a.ledger.sync(failAfter(a.hub, 1)).catch(() => undefined)
    hub.offline.add('A')
    if (forgetIt) {
      a.ledger.write(forget('big'))
      a.forbidden.add('SECRET-AWAY')
    }
    for (let index = 0; index < 6; index += 1) b.ledger.write(todo(`r${index}`, `t${index}`))
    await settle([b], 4)
    assert.notEqual(hub.snapshot, null)
    // The first part is compacted away, not carried in the snapshot, while its sender is still away.
    assert.doesNotMatch(hub.plaintext(), /SECRET-AWAY/, `forget=${forgetIt}`)
    hub.offline.delete('A')
    await settle([a, b])
    assertConverged([a, b])
    const big = a.ledger.state().entries.big!
    if (forgetIt) assert.equal(big.deleted, 'user')
    else assert.ok((big.content as {text: string}).text.startsWith('SECRET-AWAY'))
    // A device starting from the latest snapshot reads the same.
    const c = makeDevice(hub, keys, 'C', 'join')
    await settle([a, b, c], 3)
    assertConverged([a, b, c])
    assert.deepEqual(a.leaks, [])
    if (forgetIt) assert.doesNotMatch(hub.plaintext(), /SECRET/)
  }
})

test('a cut in the middle of a send keeps the device order of its ops', async () => {
  const hub = new FakeHub(SPACE, {maxEntryBytes: 4096})
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  await a.ledger.sync(a.hub)
  const b = makeDevice(hub, keys, 'B', 'join', {owner: true, snapshotEvery: 0})
  await settle([a, b], 3)
  for (let index = 0; index < 4; index += 1) b.ledger.write(todo(`r${index}`, `t${index}`))
  await trySync(b)
  a.ledger.write(put('e1', `first ${'x'.repeat(10_000)}`))
  a.ledger.write(put('e1', 'second'))
  // B pulls A's first part and cuts the group while A is still sending the rest.
  let calls = 0
  const cutting: Hub = {
    ...a.hub,
    append: async entry => {
      calls += 1
      if (calls === 2) await b.ledger.sync(b.hub)
      return a.hub.append(entry)
    },
  }
  await a.ledger.sync(cutting)
  assert.ok(hub.history.some(entry => entry.from === 'B' && reveal(entry).includes('"kind":"cut"')), 'B cut the group')
  await settle([a, b])
  assertConverged([a, b])
  assert.deepEqual(a.ledger.state().entries.e1!.content, {text: 'second'})
})

test('a bounded pull overtaken by a newer snapshot stops at it', async () => {
  const hub = new FakeHub(SPACE, {maxEntryBytes: 4096})
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  await a.ledger.sync(a.hub)
  const b = makeDevice(hub, keys, 'B', 'join', {owner: true, snapshotEvery: 0})
  const c = makeDevice(hub, keys, 'C', 'join', {owner: true, snapshotEvery: 1})
  await settle([a, b, c], 3)
  a.ledger.write(put('big', `kept ${'x'.repeat(10_000)}`))
  await a.ledger.sync(failAfter(a.hub, 1)).catch(() => undefined)
  // Right after B's cut lands, C snapshots past it; B's read up to the cut finds the floor beyond.
  let cut = false
  const racing: Hub = {
    ...b.hub,
    append: async entry => {
      const result = await b.hub.append(entry)
      if (!cut) {
        cut = true
        c.ledger.write(todo('rc', 'past the cut'))
        await c.ledger.sync(c.hub)
      }
      return result
    },
  }
  await b.ledger.sync(racing)
  assert.ok(cut)
  assert.ok(hub.floorSeq > 0)
  await settle([a, b, c])
  assertConverged([a, b, c])
})

test('forgetting an own op whose parts are out leaves no fragment and still converges', async () => {
  for (const lostLastAnswer of [false, true]) {
    const {hub, a, b} = await twoDevices({}, {maxEntryBytes: 4096})
    a.ledger.write(put('e1', `SECRET-PART ${'x'.repeat(10_000)}`))
    // Two parts out and read back, so the prefix sits in this file's unfinished groups.
    await a.ledger.sync(failAfter(a.hub, 2)).catch(() => undefined)
    await a.ledger.pull(a.hub)
    assert.ok(a.saved!.open.some(group => group.from === 'A'))
    // The rest goes out; the last answer may be lost.
    const parts = a.saved!.outbox.length
    let sent = 0
    const tail: Hub = {
      ...a.hub,
      read: async () => ({entries: [], lastSeq: 0, hasMore: false}),
      append: async entry => {
        const result = await a.hub.append(entry)
        sent += 1
        if (lostLastAnswer && sent === parts) throw new NetworkError('ack lost')
        return result
      },
    }
    await (a.ledger as unknown as {send(hub: Hub): Promise<void>}).send(tail).catch(() => undefined)
    hub.offline.add('A')
    a.forbidden.add('SECRET-PART')
    a.ledger.write(forget('e1'))
    assert.deepEqual(a.leaks, [], `right after forget, lost=${lostLastAnswer}`)
    b.ledger.write(put('e2', 'meanwhile'))
    await settle([b], 2)
    hub.offline.delete('A')
    await settle([a, b])
    assertConverged([a, b])
    assert.equal(a.ledger.state().entries.e1!.deleted, 'user')
    assert.equal(a.saved!.rebuild, false)
    assert.deepEqual(a.leaks, [])
    assert.doesNotMatch(hub.plaintext(), /SECRET/)
  }
})

test('a lost answer to the hub delete still finishes disabling after a restart', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(todo('r1', 'one'))
  await a.ledger.sync(a.hub)
  await a.ledger.sync(a.hub)
  a.ledger.disable()
  const lossy: Hub = {
    ...a.hub,
    deleteSpace: async expect => {
      await a.hub.deleteSpace(expect)
      throw new NetworkError('answer lost')
    },
  }
  await a.ledger.sync(lossy).catch(() => undefined)
  reopen(a, hub, a.saved!)
  await a.ledger.sync(a.hub)
  assert.equal(a.ledger.broken, null)
  assert.equal(a.saved!.genesis.state, 'none')
  a.ledger.write(todo('r2', 'two'))
  assert.equal(a.ledger.state().life.todos.length, 2)
})

test('a confirmed diary.drop is compacted off the hub', async () => {
  const {hub, a, b} = await twoDevices()
  b.ledger.write({by: 'model', at: at(), type: 'diary.write', body: {day: '2026-12-01', text: 'SECRET-DIARY', sources: ['local:chat:c9:e1'], generated_at: at()}})
  await settle([a, b], 2)
  const write = b.ledger.state().diary.entries['2026-12-01']!.op as string
  b.ledger.write({by: 'system', at: at(), type: 'diary.drop', body: {day: '2026-12-01', write}})
  await settle([a, b])
  assertConverged([a, b])
  assert.ok(hub.floorSeq > 0)
  assert.doesNotMatch(hub.plaintext(), /SECRET/)
  for (const device of [a, b]) assert.doesNotMatch(reveal(device.saved), /SECRET/)
})

test('a refused erase blanks nothing, even while genesis is unsent', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(put('e1', 'keep me'))
  await a.ledger.sync(failAfter(a.hub, 0)).catch(() => undefined)
  assert.equal(a.saved!.genesis.state, 'sealed')
  a.ledger.write({by: 'model', at: at(), type: 'entry.forget', body: {entry: 'e1'}})
  await settle([a], 3)
  const b = makeDevice(hub, keys, 'B', 'join')
  await settle([a, b], 3)
  assertConverged([a, b])
  assert.deepEqual(b.ledger.state().entries.e1!.content, {text: 'keep me'})
})

test('parts are decoded one by one; padding inside a non-final part is fine', async () => {
  const {hub, keys, a, b} = await twoDevices()
  const c = new FakeIdentity('C', keys)
  const op = {id: 'C:1', device: 'C', n: 1, at: at(), by: 'user', type: 'life.apply', body: {request: 'rc', input: {op: 'create', kind: 'todo', title: 'from parts'}}}
  const raw = Buffer.from(JSON.stringify(op), 'utf8')
  const chunks = [raw.subarray(0, 1), raw.subarray(1)]
  for (const [index, chunk] of chunks.entries()) {
    const id = `r-${index + 1}`
    const entry = {v: 1 as const, space: SPACE, id, from: 'C', epoch: 1, body: ''}
    entry.body = c.seal(1, `${SPACE}|C|1|${id}`, JSON.stringify({v: 1, ledger: 2, kind: 'part', of: 'op', k: index + 1, total: 2, data: chunk.toString('base64')}))
    assert.equal(chunk.toString('base64').endsWith('='), index === 0)
    await hub.as('C').append({...entry, sig: c.sign(entry)})
  }
  await settle([a, b], 2)
  assertConverged([a, b])
  assert.equal(b.ledger.state().life.todos[0]!.title, 'from parts')
})

test('an own record carrying an old duplicate next to a fresh op is compacted', async () => {
  const {hub, keys, a, b} = await twoDevices()
  const old = a.ledger.write(put('e1', 'SECRET-MIX'))
  await settle([a, b], 2)
  a.ledger.write(forget('e1'))
  await settle([a, b])
  assert.doesNotMatch(hub.plaintext(), /SECRET/)
  const rogue = new FakeIdentity('A', keys)
  const t = hub.status().maxT.A! + 1
  const fresh = {id: `A:${old.n + 50}`, device: 'A', n: old.n + 50, at: at(), by: 'user', type: 'life.apply', body: {request: 'rm', input: {op: 'create', kind: 'todo', title: 'fresh'}}}
  const entry = {v: 1 as const, space: SPACE, id: `r-${t}`, from: 'A', epoch: 1, body: ''}
  entry.body = rogue.seal(1, `${SPACE}|A|1|r-${t}`, JSON.stringify({v: 1, ledger: 2, kind: 'ops', ops: [old, fresh]}))
  await hub.as('A').append({...entry, sig: rogue.sign(entry)})
  await settle([a, b])
  assertConverged([a, b])
  assert.doesNotMatch(hub.plaintext(), /SECRET/)
  assert.equal(b.ledger.state().life.todos[0]!.title, 'fresh')
})

test('genesis parts from anyone but the creator are ignored', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(put('e1', 'real'))
  // The creator's genesis lands; its closing record does not, yet.
  await a.ledger.sync(failAfter(a.hub, 1)).catch(() => undefined)
  assert.equal(a.saved!.genesis.state, 'closing')
  const m = new FakeIdentity('M', keys)
  const fake = emptyCheckpoint(SPACE)
  fake.state.life.todos.push({id: 'evil', version: 1, title: 'evil'} as never)
  const entry = {v: 1 as const, space: SPACE, id: 'r-1', from: 'M', epoch: 1, body: ''}
  entry.body = m.seal(1, `${SPACE}|M|1|r-1`, JSON.stringify({v: 1, ledger: 2, kind: 'part', of: 'genesis', k: 1, total: 1, gen: 9, data: Buffer.from(JSON.stringify(fake)).toString('base64')}))
  await hub.as('M').append({...entry, sig: m.sign(entry)})
  await settle([a], 3)
  const b = makeDevice(hub, keys, 'B', 'join')
  await settle([a, b], 3)
  assertConverged([a, b])
  assert.equal(b.ledger.state().life.todos.length, 0)
  assert.deepEqual(b.ledger.state().entries.e1!.content, {text: 'real'})
})

test('a record sealed under an old key is resealed after the key changes', async () => {
  const {hub, keys, a, b} = await twoDevices()
  a.ledger.write(todo('r1', 'before rotation'))
  await a.ledger.sync(failAfter(a.hub, 0)).catch(() => undefined)
  assert.equal(a.saved!.outbox[0]!.entry.epoch, 1)
  keys.epoch = 2
  keys.grant('A', 2)
  keys.grant('B', 2)
  await settle([a, b])
  assertConverged([a, b])
  assert.equal(b.ledger.state().life.todos.length, 1)
  assert.ok(hub.entries.filter(item => item.entry.from === 'A').every(item => item.entry.epoch === 1 || item.entry.epoch === 2))
  assert.equal(hub.entries.filter(item => item.entry.from === 'A').at(-1)!.entry.epoch, 2)
})

test('a joining file copied to another device is refused', async () => {
  const {hub, keys} = await twoDevices()
  const c = makeDevice(hub, keys, 'C', 'join')
  const d = makeDevice(hub, keys, 'D', 'join')
  reopen(d, hub, c.ledger.snapshotFile())
  assert.equal(d.ledger.broken, 'foreign_file')
})

test('a creator resuming genesis on a reset hub stops', async () => {
  const hub = new FakeHub(SPACE, {maxEntryBytes: 2048})
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create')
  a.ledger.write(put('e1', 'y'.repeat(5000)))
  await a.ledger.sync(failAfter(a.hub, 1)).catch(() => undefined)
  assert.equal(a.saved!.genesis.state, 'sealed')
  assert.equal(await hub.as('A').deleteSpace(hub.lastSeq), 'ok')
  reopen(a, hub, a.saved!)
  await a.ledger.sync(a.hub)
  assert.equal(a.ledger.broken, 'hub_reset')
})

test('a payload over a quarter of the capacity is refused at write time', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create', {capacity: 8000})
  assert.throws(() => a.ledger.write(put('e1', 'z'.repeat(3000))), /payload_too_large/)
  a.ledger.write(put('e1', 'small'))
  await a.ledger.sync(a.hub)
  assert.equal(a.ledger.broken, null)
})

test('the owner also snapshots when the tail grows past the byte threshold', async () => {
  const hub = new FakeHub(SPACE)
  const keys = new Keyring()
  const a = makeDevice(hub, keys, 'A', 'create', {owner: true, snapshotBytes: 4000})
  await a.ledger.sync(a.hub)
  for (let index = 0; index < 4; index += 1) {
    a.ledger.write(todo(`r${index}`, 'w'.repeat(1500)))
    await a.ledger.sync(a.hub)
  }
  await a.ledger.sync(a.hub)
  assert.notEqual(hub.snapshot, null)
})

test('a snapshot with a malformed unfinished group is not installed', async () => {
  const {hub, keys, a} = await twoDevices({owner: true, snapshotEvery: 2})
  for (let index = 0; index < 4; index += 1) {
    a.ledger.write(todo(`r${index}`, `t${index}`))
    await a.ledger.sync(a.hub)
  }
  await a.ledger.sync(a.hub)
  assert.ok(hub.floorSeq > 0)
  const rogue = new FakeIdentity('A', keys)
  const seq = hub.lastSeq
  const text = JSON.stringify({v: 1, ledger: 2, seq, checkpoint: emptyCheckpoint(SPACE), open: [null]})
  const head = {v: 1 as const, space: SPACE, snapshotSeq: seq, from: 'A', epoch: 1}
  const unsigned = {...head, parts: [rogue.seal(1, `${SPACE}|A|1|snapshot-${seq}|1`, text)]}
  assert.equal(await hub.as('A').putSnapshot({...unsigned, sig: rogue.signSnapshot(unsigned)}, seq), 'ok')
  const c = makeDevice(hub, keys, 'C', 'join')
  await settle([c], 2)
  assert.equal(c.ledger.broken, null)
  assert.equal(c.saved?.genesis.state ?? 'pre', 'pre')
})

// ---- property test ----

function rng(seed: number): () => number {
  let x = seed >>> 0
  return () => {
    x ^= x << 13
    x ^= x >>> 17
    x ^= x << 5
    return (x >>> 0) / 4294967296
  }
}

test('random offline writes, lost acks and reorderings always converge to the formal log', async () => {
  let snapshots = 0
  let parts = 0
  const seeds = Number(process.env.SYNC_SEEDS ?? 25)
  for (let seed = 1; seed <= seeds; seed += 1) {
    const random = rng(seed)
    const hub = new FakeHub(SPACE, {maxEntryBytes: 3000})
    const keys = new Keyring()
    const a = makeDevice(hub, keys, 'A', 'create', {owner: true, snapshotEvery: 6, foldAt: 5})
    await a.ledger.sync(a.hub)
    const b = makeDevice(hub, keys, 'B', 'join', {foldAt: 5})
    const c = makeDevice(hub, keys, 'C', 'join', {foldAt: 7})
    const devices = [a, b, c]
    await settle(devices, 2)
    const entries = ['e1', 'e2', 'e3']
    // Independent of the engines: every op a write returned must land in the formal log.
    const written: string[] = []
    /** Ops too large for one record: they travel in parts. */
    const large: string[] = []
    const write = (device: Device, draft: Parameters<SyncLedger['write']>[0]): void => {
      written.push(device.ledger.write(draft).id)
    }
    for (let step = 0; step < 40; step += 1) {
      const device = devices[Math.floor(random() * devices.length)]!
      const roll = random()
      const entry = entries[Math.floor(random() * entries.length)]!
      try {
        if (roll < 0.3) {
          const tea = '🍵'.repeat(Math.floor(random() * 40))
          const big = random() < 0.1
          write(device, put(entry, `${device.name}-${step}🍵${tea}${big ? 'y'.repeat(4000) : ''}`))
          if (big) large.push(written.at(-1)!)
        }
        else if (roll < 0.33) {
          // A secret that is forgotten right away on the same device, possibly offline.
          write(device, put(`s${step}`, `SECRET-${seed}-${step}🍵`))
          if (random() < 0.5) await trySync(device)
          write(device, forget(`s${step}`))
          device.forbidden.add(`SECRET-${seed}-${step}🍵`)
          // 11 §9: the text leaves the device file at once, online or not.
          assert.doesNotMatch(reveal(device.saved), new RegExp(`SECRET-${seed}-${step}\\b`), `seed ${seed} step ${step} right after forget`)
        }
        else if (roll < 0.4) {
          const current = device.ledger.state().entries[entry]
          write(device, put(entry, `model-${step}`, 'model', current?.op as string | undefined))
        } else if (roll < 0.5 && device.ledger.state().entries[entry] !== undefined) write(device, forget(entry))
        else if (roll < 0.62) write(device, todo(`r${step}`, `t${step}`))
        else if (roll < 0.72) hub.offline.has(device.name) ? hub.offline.delete(device.name) : hub.offline.add(device.name)
        else if (roll < 0.8) hub.dropAck.add(device.name)
        else await trySync(device)
      } catch (error) {
        if (!(error instanceof Error && error.message === 'counter_unknown')) throw error
      }
    }
    hub.offline.clear()
    hub.dropAck.clear()
    await settle(devices, 15)
    for (const device of devices) assert.equal(device.ledger.broken, null, `seed ${seed} ${device.name} broken`)
    assertConverged(devices)
    // A fresh device reading the hub agrees with all of them.
    const fresh = makeDevice(hub, keys, 'Z', 'join')
    await settle([fresh], 3)
    assert.deepEqual(strip(fresh.ledger.state()), strip(a.ledger.state()), `seed ${seed} fresh`)
    const landed = landedIds(fresh.ledger.snapshotFile())
    for (const id of written) assert.ok(landed.has(id), `seed ${seed}: ${id} never landed`)
    // Independent of every snapshot: the full, uncompacted log replays to the same state.
    const full = FakeHub.fromHistory(hub)
    const witness = makeDevice(full, keys, 'Y', 'join')
    await settle([witness], 3)
    assert.deepEqual(strip(witness.ledger.state()), strip(a.ledger.state()), `seed ${seed} full log`)
    // No save after a forget held the forgotten text, not just the last one.
    for (const device of devices) assert.deepEqual(device.leaks, [], `seed ${seed} ${device.name} leaked on a save`)
    // Forgotten secrets leave no text on any device or, once compacted, on the hub.
    for (const device of [...devices, fresh]) {
      const text = reveal(device.saved)
      const at = text.indexOf('SECRET')
      if (at >= 0) {
        const file = device.saved!
        const where = (['checkpoint', 'confirmed', 'pending', 'outbox', 'open'] as const).filter(key => JSON.stringify(file[key]).includes('SECRET'))
        console.log('DIAG', seed, device.name, where, text.slice(Math.max(0, at - 300), at + 60))
      }
      assert.doesNotMatch(text, /SECRET/, `seed ${seed} ${device.name}`)
    }
    if (/SECRET/.test(hub.plaintext())) {
      await settle(devices, 4)
      assert.doesNotMatch(hub.plaintext(), /SECRET/, `seed ${seed} hub`)
    }
    if (hub.snapshot !== null) snapshots += 1
    if (large.some(id => landed.has(id))) parts += 1
  }
  assert.ok(snapshots >= seeds * 0.4, `snapshots in ${snapshots} seeds`)
  assert.ok(parts >= seeds * 0.1, `large ops in ${parts} seeds`)
  void replay
})

// ---- shared scenario vectors (also run by the Dart engine) ----

test('shared sync scenarios end in their expected state', async () => {
  const {readFileSync} = await import('node:fs')
  const {resolve} = await import('node:path')
  const {runScenario} = await import('./support/sync-scenarios.js')
  const path = resolve(import.meta.dirname, '../../../tests/fixtures/personal-agent/v1/contract/sync/scenarios.json')
  const {scenarios} = JSON.parse(readFileSync(path, 'utf8')) as {scenarios: import('./support/sync-scenarios.js').Scenario[]}
  assert.ok(scenarios.length >= 10)
  for (const scenario of scenarios) {
    const out = await runScenario(scenario)
    assert.deepEqual(out.state, scenario.expect!.state, scenario.name)
    assert.deepEqual(out.genesis, scenario.expect!.genesis, scenario.name)
    for (const [name, pending] of Object.entries(out.pending)) assert.equal(pending, 0, `${scenario.name} ${name}`)
    for (const [name, file] of Object.entries(out.files)) assert.doesNotMatch(JSON.stringify(file), /SECRET/, `${scenario.name} ${name}`)
    assert.doesNotMatch(out.hubPlaintext, /SECRET/, scenario.name)
  }
})
