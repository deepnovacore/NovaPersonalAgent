import {joinConflicts, joinPlan, mergeTooLarge} from '../src/ledger-v2/join-merge.js'
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {spawn, type ChildProcess} from 'node:child_process'
import {existsSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {createInterface} from 'node:readline'
import {cachedOwns, OFFLINE_GRACE, OWNER_FILE} from '../src/ledger-v2/background-owner.js'
import {HubClient, HubFailure, HubSession, underBase} from '../src/ledger-v2/hub-client.js'
import {SpaceLedger} from '../src/ledger-v2/space-ledger.js'
import {decodeInvitation, encodeInvitation, FileBindingStore, joinCode, SpaceSync, type SpaceSyncContext} from '../src/ledger-v2/space-sync.js'
import {KeyPairs, type Jwk} from '../src/ledger-v2/sync-crypto.js'

// The desktop's sync stack against a real relay, mirroring clients/flutter/test/sync/space_sync_hub_test.dart.
// NOVA_TEST_HUB=<url> uses a running hub; NOVA_TEST_RELAY_SERVER=<compiled relay server.js> starts one with
// relay/scripts/serve-dev.mjs. Skipped otherwise.

const put = (entry: string, text: string) => ({entry, kind: 'fact', origin: 'stated', content: {text}, evidence: []})
const todo = (title: string) => ({request: `req-${title}`, input: {op: 'create', kind: 'todo', title}})

class Device {
  readonly dir: string
  readonly context: SpaceSyncContext
  ledger!: SpaceLedger
  sync: SpaceSync | null = null

  constructor(readonly name: string) {
    this.dir = mkdtempSync(join(tmpdir(), `nova-sync-${name}-`))
    this.context = {store: new FileBindingStore(join(this.dir, 'bindings')), directory: this.dir}
  }

  open(): SpaceLedger {
    this.ledger = new SpaceLedger(join(this.dir, 'ledger.json'), this.name, this.sync)
    this.ledger.open()
    assert.equal(this.ledger.available, true, `${this.name} ledger`)
    return this.ledger
  }

  texts(): string[] {
    return Object.values(this.ledger.state().entries).map(e => (e.content as {text: string}).text).sort()
  }

  todos(): string[] {
    return this.ledger.state().life.todos.map(t => t.title as string).sort()
  }
}

async function startHub(): Promise<{url: string, stop: () => void} | null> {
  if (process.env.NOVA_TEST_HUB) return {url: process.env.NOVA_TEST_HUB, stop: () => undefined}
  const server = process.env.NOVA_TEST_RELAY_SERVER
  if (!server) return null
  const script = resolve(import.meta.dirname, '../../../relay/scripts/serve-dev.mjs')
  const child: ChildProcess = spawn(process.execPath, [script, server, '0'], {stdio: ['ignore', 'pipe', 'inherit']})
  const url = await new Promise<string>((done, fail) => {
    createInterface({input: child.stdout!}).once('line', done)
    child.once('exit', code => fail(new Error(`relay exited ${code}`)))
  })
  return {url, stop: () => child.kill('SIGTERM')}
}

test('a cached owner decision dated in the future has expired: the clock went back', () => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-owner-'))
  try {
    const now = 10 * OFFLINE_GRACE
    writeFileSync(join(dir, OWNER_FILE), JSON.stringify({extraction: true, all: true, sole: false, at: now}))
    assert.equal(cachedOwns(dir, 'extraction', now), true)
    assert.equal(cachedOwns(dir, 'extraction', now + OFFLINE_GRACE), true)
    assert.equal(cachedOwns(dir, 'extraction', now + OFFLINE_GRACE + 1), false)
    assert.equal(cachedOwns(dir, 'extraction', now - 1), false)
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
})

test('a round over a ledger that did not open fails instead of reporting a sync', async () => {
  // A joined desktop whose ledger.json was cut short: runSync skips it, so the round must not say it synced.
  const dir = mkdtempSync(join(tmpdir(), 'nova-damaged-ledger-'))
  try {
    writeFileSync(join(dir, 'ledger.json'), '{"v":')
    const ledger = new SpaceLedger(join(dir, 'ledger.json'), 'a')
    ledger.open()
    assert.equal(ledger.available, false)
    // The round's own steps around the ledger, without a hub.
    const sync = Object.assign(Object.create(SpaceSync.prototype) as object, {
      health: 'synced', lastError: null, lastSynced: null, notify: () => {}, refreshChain: async () => {},
      session: {log: () => ({})}, applyPendingMerge: () => {}, decideOwners: async () => {},
    })
    Object.defineProperty(sync, 'removed', {value: false})
    await (sync as unknown as {runRound(ledger: SpaceLedger): Promise<void>}).runRound(ledger)
    const after = sync as unknown as SpaceSync
    assert.equal(after.health, 'failed')
    assert.equal(after.lastError, 'ledger_damaged')
    assert.equal(after.lastSynced, null)
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
})

test('a join merge too large to write is kept, takes no number, and the round still decides owners and says why', async () => {
  const plan = {merge: {memory: [{text: 'x'.repeat(4000)}]}, forget: ['e9'], days: []}
  const local: Record<string, unknown> = {pending_merge: plan}
  let owners = 0, syncs = 0, appended = 0
  const ledger = {
    available: true,
    syncLedger: {get local() { return {...local} }, reachedGenesis: true, payloadCapacity: 4000 * 4},
    runSync: async () => { syncs += 1 },
    appendAll: () => { appended += 1; return [] },
    setLocal: (key: string, value: unknown) => { if (value === null) delete local[key]; else local[key] = value },
  }
  const sync = Object.assign(Object.create(SpaceSync.prototype) as object, {
    health: 'synced', lastError: null, lastSynced: null, notify: () => {}, refreshChain: async () => {},
    session: {log: () => ({})}, decideOwners: async () => { owners += 1 }, device: 'B',
  })
  Object.defineProperty(sync, 'removed', {value: false})
  const round = (sync as unknown as {runRound(ledger: unknown): Promise<void>})
  const after = sync as unknown as SpaceSync
  for (const rounds of [1, 2]) {
    await round.runRound(ledger)
    assert.equal(after.health, 'failed')
    assert.equal(after.lastError, 'merge_too_large')
    assert.equal(owners, rounds)
    assert.equal(syncs, rounds, 'the ledger log still syncs')
    assert.equal(appended, 0, 'nothing written, no number taken')
    assert.deepEqual(local.pending_merge, plan, 'this device\'s only copy of what it brings is kept')
  }
})

test('a join plan whose merge the ledger would refuse is measured like the op it becomes', () => {
  assert.equal(mergeTooLarge('dev', {memory: []}), false)
  const big = {memory: [{text: 'x'.repeat(1000)}]}
  assert.equal(mergeTooLarge('dev', big, 1000 * 4), true)
  assert.equal(mergeTooLarge('dev', big, 1_000_000), false)
})

test('a hub session keeps its token past the stated expiry and logs in again only on 401', async () => {
  const calls: string[] = []
  let refuse = false
  class Fake extends HubClient {
    override async request(_method: string, path: string, options: {token?: string} = {}): Promise<unknown> {
      calls.push(path)
      if (path === '/v1/auth/challenge') return {id: 'c', nonce: 'n', space: 's', device: 'd', epoch: 1, expiresAt: 0}
      // The hub's clock says this session expired long ago.
      if (path === '/v1/auth/session') return {token: `t${calls.length}`, expiresAt: 1}
      if (refuse && options.token === 't2') throw new HubFailure('unauthorized', 401)
      return {ok: options.token}
    }
  }
  const session = new HubSession(new Fake('http://hub.test'), 's', 'd', KeyPairs.generate())
  assert.deepEqual(await session.call('GET', '/x'), {ok: 't2'})
  assert.deepEqual(await session.call('GET', '/x'), {ok: 't2'})
  assert.equal(calls.filter(p => p === '/v1/auth/session').length, 1)
  refuse = true
  assert.deepEqual(await session.call('GET', '/x'), {ok: 't7'})
  assert.equal(calls.filter(p => p === '/v1/auth/session').length, 2)
})

test('a hub address with a path prefix keeps it on every route', async () => {
  for (const base of ['https://hub.test/space/hub', 'https://hub.test/space/hub/', 'https://hub.test/space/hub//']) {
    assert.equal(underBase(base, '/v1/chain?space=s&after=0').href, 'https://hub.test/space/hub/v1/chain?space=s&after=0')
    assert.equal(underBase(new URL(base), 'v1/live').href, 'https://hub.test/space/hub/v1/live')
  }
  assert.equal(underBase('https://hub.test', '/v1/live').href, 'https://hub.test/v1/live')
  const urls: string[] = []
  const client = new HubClient('https://hub.test/space/hub', async url => {
    urls.push(url instanceof Request ? url.url : url.toString())
    return Response.json({records: [], length: 0})
  })
  await client.request('GET', '/v1/chain?space=s&after=0')
  assert.deepEqual(urls, ['https://hub.test/space/hub/v1/chain?space=s&after=0'])
  // The address the device stores and shares in invitations stays as entered.
  assert.equal(client.base.href, 'https://hub.test/space/hub')
})

const hubAvailable = Boolean(process.env.NOVA_TEST_HUB ?? process.env.NOVA_TEST_RELAY_SERVER)

test('create, invite, admit, join with merge, remove and recover over a real hub', {skip: hubAvailable ? false : 'set NOVA_TEST_HUB or NOVA_TEST_RELAY_SERVER', timeout: 120_000}, async () => {
  const hub = (await startHub())!
  const devices: Device[] = []
  try {
    const a = new Device('a'), b = new Device('b')
    devices.push(a, b)
    // A has local data before turning sync on: it becomes the genesis.
    a.open()
    a.ledger.append({type: 'entry.put', by: 'user', body: put('e1', 'tea')})
    a.ledger.append({type: 'life.apply', by: 'user', body: todo('milk')})
    const {sync: syncA, code} = await SpaceSync.create({localSpace: 'a', hubUrl: hub.url, ...a.context})
    a.sync = syncA
    a.open()
    a.ledger.startSync(syncA)
    await syncA.syncLedger(a.ledger)
    assert.equal(syncA.lastError, null)
    assert.equal(a.ledger.syncLedger!.reachedGenesis, true)
    assert.deepEqual(a.texts(), ['tea'])

    // B has its own memory: it is merged into the Space it joins.
    b.open()
    b.ledger.append({type: 'entry.put', by: 'user', body: put('b1', 'coffee')})
    const invitation = decodeInvitation(encodeInvitation(await syncA.invite()))!
    const pending = await SpaceSync.requestJoin(invitation)
    const requests = await syncA.joinRequests()
    assert.equal(requests.length, 1)
    const request = requests[0]!
    assert.equal(joinCode(invitation.secret, request.signingPublicKey as Jwk, request.encryptionPublicKey as Jwk), pending.code)
    assert.equal(await pending.poll({localSpace: 'b', ...b.context}), null)
    await syncA.admit(request)
    const syncB = (await pending.poll({localSpace: 'b', ...b.context}))!
    b.sync = syncB
    b.open()
    // 11 §10.1: B reads the Space first; nothing differs (B's memory is its own), so no choice is needed.
    const peeked = await syncB.peekLedger()
    assert.equal(peeked.genesis, true)
    // Read only: not even the counter entry next to the device key is written.
    assert.equal(existsSync(join(b.dir, 'sync-counters-b.json')), false)
    assert.deepEqual(joinConflicts(peeked.state, b.ledger.state()), [])
    b.ledger.startSync(syncB, {plan: joinPlan(peeked.state, b.ledger.state(), {}), peeked: peeked.file})
    await syncB.syncLedger(b.ledger)
    assert.equal(syncB.lastError, null)
    assert.deepEqual(b.texts(), ['coffee', 'tea'])
    assert.deepEqual(b.todos(), ['milk'])
    b.ledger.append({type: 'life.apply', by: 'user', body: todo('bread')})
    await syncB.syncLedger(b.ledger)

    await syncA.syncLedger(a.ledger)
    assert.deepEqual(a.texts(), ['coffee', 'tea'])
    assert.deepEqual(a.todos(), ['bread', 'milk'])

    // S7: both decided from the hub's view, agree on one owner, and wrote it for code without a hub link.
    for (const work of ['extraction', 'all'] as const) {
      const owner = syncA.ownerOf(work)
      assert.equal(owner, [syncA.device, syncB.device].sort()[0])
      assert.equal(syncB.ownerOf(work), owner)
      assert.equal(syncA.owns(work), owner === syncA.device)
      assert.equal(syncB.owns(work), owner === syncB.device)
      assert.equal(cachedOwns(a.dir, work), owner === syncA.device)
    }
    syncB.ownerPreferences = {extraction: 'auto', all: syncB.device}
    await syncB.syncLedger(b.ledger)
    await syncA.syncLedger(a.ledger)
    assert.equal(syncA.ownerOf('all'), syncA.device < syncB.device ? syncA.device : syncB.device, 'A has no preference set')
    assert.equal(syncB.owns('all'), true)
    // Extraction has its own choice: the other work stays put.
    syncB.ownerPreferences = {extraction: syncA.device, all: syncB.device}
    await syncB.syncLedger(b.ledger)
    assert.equal(syncB.ownerOf('extraction'), syncA.device)
    assert.equal(syncB.ownerOf('all'), syncB.device)

    // A binding survives a restart.
    const reloaded = SpaceSync.load('a', a.context)!
    a.sync = reloaded
    a.open()
    assert.deepEqual(a.texts(), ['coffee', 'tea'])
    await reloaded.syncLedger(a.ledger)
    assert.equal(reloaded.lastError, null)

    // A removes B: B's next round fails and its session is gone.
    await reloaded.remove(syncB.device)
    assert.equal(reloaded.chain.epoch, 2)
    await syncB.syncLedger(b.ledger)
    assert.equal(syncB.lastError, 'device_removed')
    await assert.rejects(syncB.session.log('ledger').status(), HubFailure)

    // After the rekey A still writes and reads.
    a.ledger.append({type: 'entry.put', by: 'user', body: put('e2', 'after rekey')})
    await reloaded.syncLedger(a.ledger)
    assert.equal(reloaded.lastError, null)

    // A new device recovers the Space with the recovery code.
    const c = new Device('c')
    devices.push(c)
    c.sync = await SpaceSync.recover({localSpace: 'c', hubUrl: hub.url, hubSpace: syncA.hubSpace, code, ...c.context})
    c.open()
    c.ledger.startSync(c.sync, {plan: null, peeked: null})
    await c.sync.syncLedger(c.ledger)
    assert.equal(c.sync.lastError, null)
    assert.deepEqual(c.texts(), ['after rekey', 'coffee', 'tea'])

    // A removed device falls back to a local ledger that keeps what it had.
    b.ledger.stopSync()
    SpaceSync.unbind('b', b.context.store)
    b.sync = null
    b.open()
    assert.deepEqual(b.texts(), ['coffee', 'tea'])
  } finally {
    hub.stop()
    for (const d of devices) rmSync(d.dir, {recursive: true, force: true})
  }
})
