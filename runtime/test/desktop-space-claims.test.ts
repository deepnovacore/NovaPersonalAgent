import assert from 'node:assert/strict'
import {test, type TestContext} from 'node:test'
import {mkdtempSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import type {LedgerDatabase} from '../src/memory-ledger/store.js'
import {ChainMember, MemberChain} from '../src/ledger-v2/member-chain.js'
import {encodeInvitation, FileBindingStore, SpaceSync} from '../src/ledger-v2/space-sync.js'
import {KeyPairs, newRecoveryCode, randomKey, recoveryKeys, type Jwk} from '../src/ledger-v2/sync-crypto.js'
import {DesktopSpace} from '../src/memory-substrate/desktop-space.js'

// create, recover and join each make the desktop's one binding: they never overlap, and an answer that comes back
// after a cancel writes nothing.

const reply = (status: number, body: unknown) => new Response(JSON.stringify(body), {status, headers: {'content-type': 'application/json'}})

/** A hub whose chain reads wait for `release`, with an existing Space made by `dev-a`. */
function stubHub(t: TestContext) {
  const a = KeyPairs.generate()
  const code = newRecoveryCode()
  const contentKey = randomKey()
  const genesis = MemberChain.genesis({creator: new ChainMember('dev-a', a.signingPublic, a.encryptionPublic), creatorKeys: a, recovery: recoveryKeys(code), contentKey})
  const chain = MemberChain.replay([genesis])
  const records = [genesis]
  let gate: Promise<void> = Promise.resolve()
  let open = () => {}
  let writeGate: Promise<void> = Promise.resolve()
  let openWrite = () => {}
  let writing = () => {}
  let written = new Promise<void>(done => writing = done)
  const joins: {device: string, signingPublicKey: Jwk, encryptionPublicKey: Jwk}[] = []
  const original = globalThis.fetch
  globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : input)
    const method = init?.method ?? 'GET'
    if (method === 'POST' && url.pathname.endsWith('/v1/chain/spaces')) return reply(200, {})
    if (method === 'POST' && url.pathname.endsWith('/v1/chain/requests')) {
      joins.push(JSON.parse(init!.body as string) as typeof joins[number])
      return reply(200, {})
    }
    if (method === 'GET' && url.pathname.endsWith('/v1/chain') && url.searchParams.get('space') === chain.space) {
      await gate
      const after = Number(url.searchParams.get('after') ?? 0)
      return reply(200, {records: records.slice(after), length: records.length})
    }
    if (method === 'POST' && url.pathname.endsWith('/v1/chain')) {
      writing()
      await writeGate
      records.push((JSON.parse(init!.body as string) as {record: string}).record)
      return reply(200, {length: records.length})
    }
    return reply(404, {error: 'invalid_route'})
  })
  t.after(() => {
    globalThis.fetch = original
  })
  return {
    space: chain.space, code, joins, records,
    hold: () => {
      gate = new Promise(done => open = done)
    },
    release: () => open(),
    /** Chain writes reach the hub but wait for `releaseWrite` before they are answered. */
    holdWrite: () => {
      writeGate = new Promise(done => openWrite = done)
      written = new Promise(done => writing = done)
    },
    releaseWrite: () => openWrite(),
    writeSent: () => written,
    /** dev-a admits the last device that asked. */
    admit: () => {
      const request = joins.at(-1)!
      const replica = MemberChain.replay(records)
      records.push(replica.add({signer: 'dev-a', signerKeys: a, device: new ChainMember(request.device, request.signingPublicKey, request.encryptionPublicKey), keys: new Map([[1, contentKey]])}))
    },
  }
}

function desktop(t: TestContext) {
  const dir = mkdtempSync(join(tmpdir(), 'nova-space-claims-'))
  const space = new DesktopSpace(dir, {memory: () => ({purge: []}), database: () => undefined})
  const db = {} as unknown as LedgerDatabase
  space.open(db)
  t.after(() => {
    space.close(db)
    rmSync(dir, {recursive: true, force: true})
  })
  const binding = () => SpaceSync.load('desktop', {store: new FileBindingStore(join(dir, 'bindings')), directory: dir})
  return {space, binding}
}

test('a recovery cancelled before its chain write writes no binding, and nothing else claims the Space meanwhile', async t => {
  const hub = stubHub(t)
  const {space, binding} = desktop(t)
  hub.hold()
  const recovering = space.action({action: 'recover', hubUrl: 'http://hub.invalid', hubSpace: hub.space, code: hub.code})
  await space.action({action: 'join_cancel'})
  // Still on its way: a create now would race it for the binding.
  assert.deepEqual(await space.action({action: 'create', hubUrl: 'http://hub.invalid'}), {error: 'space_already_synced'})
  assert.deepEqual(await space.action({action: 'recover', hubUrl: 'http://hub.invalid', hubSpace: hub.space, code: hub.code}), {error: 'space_already_synced'})
  hub.release()
  assert.deepEqual(await recovering, {error: 'not_joining'})
  assert.equal(binding(), null)
  // Nor was the hub's chain written: no member added, no key rotated for a device that is gone.
  assert.equal(hub.records.length, 1)
  // Then a Space of its own is made, and its binding is the one kept.
  const created = await space.action({action: 'create', hubUrl: 'http://hub.invalid'})
  assert.equal(created.mode, 'synced', JSON.stringify(created))
  assert.equal(binding()?.hubSpace, created.space)
})

test('two creates at once make one Space', async t => {
  stubHub(t)
  const {space, binding} = desktop(t)
  const [first, second] = await Promise.all([
    space.action({action: 'create', hubUrl: 'http://hub.invalid'}),
    space.action({action: 'create', hubUrl: 'http://hub.invalid'}),
  ])
  assert.equal(first.mode, 'synced', JSON.stringify(first))
  assert.deepEqual(second, {error: 'space_already_synced'})
  assert.equal(binding()?.hubSpace, first.space)
})

test('polls that overlap share one answer; the admission stays bound', async t => {
  const hub = stubHub(t)
  const {space, binding} = desktop(t)
  const invitation = encodeInvitation({hub: 'http://hub.invalid', space: hub.space, id: 'inv-1', secret: 'secret-1'})
  const asked = await space.action({action: 'join', invitation})
  assert.equal(typeof asked.code, 'string', JSON.stringify(asked))
  hub.admit()
  hub.hold()
  const polls = [space.action({action: 'join_poll'}), space.action({action: 'join_poll'})]
  hub.release()
  assert.deepEqual(await Promise.all(polls), [{admitted: true, reading: true}, {admitted: true, reading: true}])
  assert.equal(binding()?.hubSpace, hub.space)
})

test('an admission that arrives after a cancel writes no binding', async t => {
  const hub = stubHub(t)
  const {space, binding} = desktop(t)
  const invitation = encodeInvitation({hub: 'http://hub.invalid', space: hub.space, id: 'inv-1', secret: 'secret-1'})
  await space.action({action: 'join', invitation})
  hub.admit()
  hub.hold()
  const poll = space.action({action: 'join_poll'})
  await space.action({action: 'join_cancel'})
  hub.release()
  assert.deepEqual(await poll, {error: 'not_joining'})
  assert.equal(binding(), null)
})

test('a second invitation replaces a join still waiting; the first admission binds nothing', async t => {
  const hub = stubHub(t)
  const {space, binding} = desktop(t)
  const first = encodeInvitation({hub: 'http://hub.invalid', space: hub.space, id: 'inv-1', secret: 'secret-1'})
  await space.action({action: 'join', invitation: first})
  hub.admit()
  hub.hold()
  const poll = space.action({action: 'join_poll'})
  const second = encodeInvitation({hub: 'http://hub.invalid', space: hub.space, id: 'inv-2', secret: 'secret-2'})
  const asked = await space.action({action: 'join', invitation: second})
  assert.equal(typeof asked.code, 'string', JSON.stringify(asked))
  hub.release()
  assert.deepEqual(await poll, {error: 'not_joining'})
  assert.equal(binding(), null)
})

test('a recovery cancelled after its chain write went out completes, so the hub keeps no orphaned member', async t => {
  const hub = stubHub(t)
  const {space, binding} = desktop(t)
  hub.holdWrite()
  const recovering = space.action({action: 'recover', hubUrl: 'http://hub.invalid', hubSpace: hub.space, code: hub.code})
  await hub.writeSent()
  assert.equal((await space.action({action: 'join_cancel'})).mode, 'local')
  hub.releaseWrite()
  assert.deepEqual(await recovering, {admitted: true, reading: true})
  // Said as it is, though the page was told "local" by the cancel: a join waiting to be decided, so nothing
  // else starts until it is cancelled again.
  const status = space.status()
  assert.equal(status.joining, true)
  assert.equal(status.admitted, true)
  assert.deepEqual(await space.action({action: 'create', hubUrl: 'http://hub.invalid'}), {error: 'space_already_synced'})
  assert.equal(hub.records.length, 2)
  assert.equal(binding()?.hubSpace, hub.space)
  assert.equal(binding()?.chain.members.has(binding()!.device), true)
})

test('a recovered join cancelled again leaves this desktop local and free to start over', async t => {
  const hub = stubHub(t)
  const {space, binding} = desktop(t)
  assert.deepEqual(await space.action({action: 'recover', hubUrl: 'http://hub.invalid', hubSpace: hub.space, code: hub.code}), {admitted: true, reading: true})
  const cancelled = await space.action({action: 'join_cancel'})
  assert.equal(cancelled.mode, 'local')
  assert.equal(cancelled.joining, false)
  assert.equal(binding(), null)
  const created = await space.action({action: 'create', hubUrl: 'http://hub.invalid'})
  assert.equal(created.mode, 'synced', JSON.stringify(created))
})
