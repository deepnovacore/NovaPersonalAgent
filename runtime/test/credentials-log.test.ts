import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import {resolve} from 'node:path'
import {OpLog, type Obj} from '../src/ledger-v2/op-log.js'
import {WorkModel} from '../src/ledger-v2/work-log.js'
import {CredentialRefresher, CredentialRefreshUnavailable, CredentialsModel, apiKeyId, chatGptId, refreshStep,
  type CredentialBinding, type LocalCredentials} from '../src/ledger-v2/credentials-log.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'

// 17-credential-sync-spec.md on the desktop: the shared vectors, and devices on the in-process hub.

interface Vectors {
  ids: {endpoint?: string, subject?: string, id: string}[]
  scenarios: {name: string, ops: {from: string, op: Obj}[], expect: Obj}[]
  refresh: {members: number, generation: number | null, start: number | null, standing: 'pending' | 'won' | 'lost' | null, step: string}[]
}
const vectorsPath = resolve(import.meta.dirname, '../../../tests/fixtures/credentials/v1/vectors.json')
const vectors = async (): Promise<Vectors> => JSON.parse(await readFile(vectorsPath, 'utf8')) as Vectors
const none: CredentialBinding = {read: async () => ({}), write: async () => {}}

test('shared vectors: ids', async () => {
  for (const v of (await vectors()).ids) assert.equal(v.endpoint !== undefined ? apiKeyId(v.endpoint) : chatGptId(v.subject!), v.id)
})

test('shared vectors: every credential ends with the expected entry', async () => {
  const {scenarios} = await vectors()
  assert.ok(scenarios.length >= 6)
  for (const scenario of scenarios) {
    const model = new CredentialsModel(none)
    const ops = scenario.ops.filter(({op}) => model.valid(op))
    await model.apply(ops.map(({from, op}) => ({op, from, own: false})))
    assert.deepEqual(model.snapshot().credentials, scenario.expect, scenario.name)
  }
})

test('shared vectors: refresh steps', async () => {
  for (const v of (await vectors()).refresh) assert.equal(refreshStep(v), v.step, JSON.stringify(v))
})

/** A device's own credential store, as its binding sees it. */
class Store implements CredentialBinding {
  values: LocalCredentials = {}
  /** Ids this device has no place for. */
  refuse = new Set<string>()
  async read(): Promise<LocalCredentials> { return structuredClone(this.values) }
  async write(values: Record<string, {kind: string, value: Obj} | null>): Promise<void> {
    for (const [id, v] of Object.entries(values)) {
      if (this.refuse.has(id)) continue
      if (v === null) delete this.values[id]
      else this.values[id] = structuredClone(v)
    }
  }
}

function device(hubs: {credentials: FakeHub, work: FakeHub}, keys: Keyring, name: string) {
  const store = new Store(), credentials = new CredentialsModel(store), work = new WorkModel(name)
  const identity = new FakeIdentity(name, keys)
  const open = (log: string, model: CredentialsModel | WorkModel) => OpLog.open({name: log, space: 'space-1', model, options: {identity, save: () => {}, maxEntryBytes: hubs.work.maxEntryBytes}})
  const logs = {credentials: open('credentials', credentials), work: open('work', work)}
  const round = async () => {
    await logs.credentials.sync(hubs.credentials.as(name))
    await logs.work.sync(hubs.work.as(name))
  }
  return {store, credentials, work, logs, round}
}
const pair = () => {
  const hubs = {credentials: new FakeHub('space-1'), work: new FakeHub('space-1')}, keys = new Keyring()
  return {hubs, a: device(hubs, keys, 'a'), b: device(hubs, keys, 'b')}
}
const deepseek = apiKeyId('https://api.deepseek.com')
const key = (k: string) => ({kind: 'api_key', value: {endpoint: 'https://api.deepseek.com', key: k}})

test('a key saved on one device reaches the other; removing it removes it there', async () => {
  const {hubs, a, b} = pair()
  a.store.values[deepseek] = key('sk-1')
  await a.round()
  await b.round()
  assert.deepEqual(b.store.values[deepseek], key('sk-1'))
  // Compacted: the hub holds a snapshot, not the record with the value (17 §3.2).
  await a.round()
  assert.ok(hubs.credentials.snapshot !== null)
  assert.equal(hubs.credentials.entries.length, 0)

  b.store.values[deepseek] = key('sk-2')
  await b.round()
  await a.round()
  assert.deepEqual(a.store.values[deepseek], key('sk-2'))
  assert.equal(a.credentials.entry(deepseek)?.generation, 2)

  delete a.store.values[deepseek]
  await a.round()
  await b.round()
  assert.equal(b.store.values[deepseek], undefined)
  assert.deepEqual(b.credentials.entry(deepseek), {kind: 'api_key', generation: 3, deleted: true})
})

test('a device that just joined takes the Space value over its own', async () => {
  const {a, b} = pair()
  a.store.values[deepseek] = key('space')
  await a.round()
  b.store.values[deepseek] = key('mine')
  await b.round()
  await a.round()
  assert.deepEqual(b.store.values[deepseek], key('space'))
  assert.deepEqual(a.store.values[deepseek], key('space'))
  assert.equal(b.credentials.entry(deepseek)?.generation, 1)
})

test('both change at once: the later in hub order wins on both, and an older generation never overwrites', async () => {
  const {a, b} = pair()
  a.store.values[deepseek] = key('one')
  await a.round()
  await b.round()
  a.store.values[deepseek] = key('from-a')
  b.store.values[deepseek] = key('from-b')
  await a.round()
  await b.round()
  await a.round()
  assert.deepEqual(a.store.values[deepseek], key('from-b'))
  assert.deepEqual(b.store.values[deepseek], key('from-b'))
  assert.deepEqual(a.credentials.snapshot(), b.credentials.snapshot())
})

test('a value this device has no place for stays in the log only and is never sent back as removed', async () => {
  const {a, b} = pair()
  const minimax = apiKeyId('https://api.minimax.cn/v1')
  b.store.refuse.add(minimax)
  a.store.values[minimax] = {kind: 'api_key', value: {endpoint: 'https://api.minimax.cn/v1', key: 'mm'}}
  await a.round()
  await b.round()
  await b.round()
  assert.equal(b.store.values[minimax], undefined)
  assert.equal(b.credentials.entry(minimax)?.generation, 1)
  await a.round()
  assert.deepEqual(a.store.values[minimax]?.value.key, 'mm')
})

const account = chatGptId('user-1')
const tokens = (n: number) => ({kind: 'chatgpt', value: {subject: 'user-1', clientId: 'c', accessToken: `a${n}`, refreshToken: `r${n}`, scopes: ['x'], expiresAt: n}})

test('two devices due to refresh at once: one refreshes, the other gets its new token', async () => {
  const {a, b} = pair()
  a.store.values[account] = tokens(1)
  await a.round()
  await b.round()
  assert.deepEqual(b.store.values[account], tokens(1))

  const refresher = (d: ReturnType<typeof device>) => new CredentialRefresher({credentials: () => d.credentials, work: () => d.work, members: () => 2, claimTimeoutMs: 5000, valueTimeoutMs: 5000})
  let refreshed = 0
  // What each end does around a refresh: ask, then either call the token endpoint (and store) or take the new value.
  const due = async (d: ReturnType<typeof device>) => {
    const decision = await refresher(d).decide(account)
    if (decision === 'refresh') {
      refreshed += 1
      d.store.values[account] = tokens(2)
    }
    return decision
  }
  const decisions = Promise.all([due(a), due(b)])
  // Rounds as the live hints would drive them, until both have an answer.
  let settled = false
  void decisions.then(() => { settled = true })
  for (let i = 0; i < 10 && !settled; i++) {
    await a.round()
    await b.round()
    await new Promise(r => setTimeout(r, 5))
  }
  const [da, db] = await decisions
  assert.deepEqual([da, db].sort(), ['refresh', 'updated'])
  assert.equal(refreshed, 1)
  await a.round()
  await b.round()
  assert.deepEqual(a.store.values[account], tokens(2))
  assert.deepEqual(b.store.values[account], tokens(2))
  assert.equal(a.credentials.entry(account)?.generation, 2)
  assert.equal(b.credentials.entry(account)?.generation, 2)
})

test('alone, or with no hub to claim on', async () => {
  const {a} = pair()
  a.store.values[account] = tokens(1)
  await a.round()
  assert.equal(await new CredentialRefresher({credentials: () => a.credentials, work: () => a.work, members: () => 1}).decide(account), 'refresh')
  // Two members but no round reads the claim back: give up rather than refresh blind (17 §4 step 6).
  const blind = new CredentialRefresher({credentials: () => a.credentials, work: () => a.work, members: () => 2, claimTimeoutMs: 30})
  await assert.rejects(blind.decide(account), CredentialRefreshUnavailable)
  // A credential not in the log is refreshed locally as before.
  assert.equal(await new CredentialRefresher({credentials: () => a.credentials, work: () => a.work, members: () => 2}).decide(chatGptId('other')), 'refresh')
})

test('the loser of a claim whose winner never writes back gives up (re-sign-in, 17 §4)', async () => {
  const {a, b} = pair()
  a.store.values[account] = tokens(1)
  await a.round()
  await b.round()
  a.work.write({type: 'credential.refresh.claim', credential: account, generation: 1})
  await a.round()
  await b.round()
  const late = new CredentialRefresher({credentials: () => b.credentials, work: () => b.work, members: () => 2, claimTimeoutMs: 1000, valueTimeoutMs: 40})
  const decision = late.decide(account)
  await b.round()
  await assert.rejects(decision, CredentialRefreshUnavailable)
})
