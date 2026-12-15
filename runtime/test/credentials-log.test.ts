import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp, readFile, rm, writeFile} from 'node:fs/promises'
import {randomBytes} from 'node:crypto'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {OpLog, type Obj} from '../src/ledger-v2/op-log.js'
import {WorkModel} from '../src/ledger-v2/work-log.js'
import {CREDENTIAL_VALUE_MAX, CredentialRefresher, CredentialRefreshUnavailable, CredentialsModel, apiKeyId, canonCredential, chatGptId, connectorId, credentialKind, refreshStep,
  type CredentialBinding, type LocalCredentials} from '../src/ledger-v2/credentials-log.js'
import {composeCredentials} from '../src/desktop/space-credentials.js'
import {FeishuSyncedCredential, feishuSyncedValue} from '../src/connectors/feishu/synced-credential.js'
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
  unmanaged?: () => ReadonlySet<string>
  retained?: () => ReadonlySet<string>
  /** Writing this id fails, after the ones before it were stored. */
  failOn?: string | undefined
  async read(): Promise<LocalCredentials> { return structuredClone(this.values) }
  async write(values: Record<string, {kind: string, value: Obj} | null>): Promise<void> {
    for (const [id, v] of Object.entries(values)) {
      if (id === this.failOn) throw Error('offline')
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

test('a device that joins holding a key the Space removed drops it; one added after that is sent', async () => {
  const {a, b} = pair()
  a.store.values[deepseek] = key('old')
  await a.round()
  delete a.store.values[deepseek]
  await a.round()
  b.store.values[deepseek] = key('old')
  await b.round()
  await b.round()
  assert.equal(b.store.values[deepseek], undefined)
  await a.round()
  assert.equal(a.store.values[deepseek], undefined)

  b.store.values[deepseek] = key('new')
  await b.round()
  await a.round()
  assert.deepEqual(a.store.values[deepseek], key('new'))
  assert.equal(a.credentials.entry(deepseek)?.generation, 3)
})

test('an id the device leaves to another sign-in is not removed by its absence', async () => {
  const {a, b} = pair()
  const github = 'connector.github', unmanaged = new Set<string>()
  a.store.unmanaged = () => unmanaged
  a.store.values[github] = {kind: 'connector', value: {token: 'gho'}}
  await a.round()
  await b.round()
  delete a.store.values[github]
  unmanaged.add(github)
  await a.round()
  await b.round()
  assert.deepEqual(b.store.values[github], {kind: 'connector', value: {token: 'gho'}})
  assert.equal(a.credentials.entry(github)?.deleted, undefined)
})

test('a failed adoption keeps the round\'s own changes for the next round', async () => {
  const {a, b} = pair()
  const openai = apiKeyId('https://api.openai.com/v1')
  a.store.values[deepseek] = key('space')
  await a.round()
  // b knows the Space's entry but never held it, so its own key is adopted over.
  b.store.refuse.add(deepseek)
  await b.round()
  b.store.refuse.clear()
  b.store.values[deepseek] = key('mine')
  b.store.values[openai] = {kind: 'api_key', value: {endpoint: 'https://api.openai.com/v1', key: 'sk-o'}}
  const write = b.store.write.bind(b.store)
  b.store.write = async () => { throw Error('offline') }
  await assert.rejects(b.credentials.changes())
  b.store.write = write
  await b.round()
  await a.round()
  assert.deepEqual(a.store.values[openai]?.value.key, 'sk-o')
  assert.deepEqual(b.store.values[deepseek], key('space'))
})

test('a write that fails halfway keeps what it stored as reconciled: a removal from elsewhere still lands', async () => {
  const {a, b} = pair()
  const openai = apiKeyId('https://api.openai.com/v1')
  const o = (k: string) => ({kind: 'api_key', value: {endpoint: 'https://api.openai.com/v1', key: k}})
  a.store.values[deepseek] = key('v1')
  a.store.values[openai] = o('v1')
  await a.round()
  await b.round()
  a.store.values[deepseek] = key('v2')
  a.store.values[openai] = o('v2')
  await a.round()
  b.store.failOn = openai
  let saves = 0
  b.credentials.onLanded = () => { saves += 1 }
  await assert.rejects(b.round())
  assert.deepEqual(b.store.values[deepseek], key('v2'))
  // Saved at once, so a restart before the retry keeps it.
  assert.equal(saves, 1)
  delete a.store.values[deepseek]
  await a.round()
  b.store.failOn = undefined
  await b.round()
  await a.round()
  assert.equal(b.store.values[deepseek], undefined)
  assert.equal(a.store.values[deepseek], undefined)
  assert.deepEqual(b.store.values[openai], o('v2'))
})

test('taken up again after a spell unmanaged, an id takes the Space value', async () => {
  const {a, b} = pair()
  const github = 'connector.github', unmanaged = new Set<string>()
  const gho = (t: string) => ({kind: 'connector', value: {token: t}})
  a.store.unmanaged = () => unmanaged
  b.store.values[github] = gho('one')
  await b.round()
  await a.round()
  delete b.store.values[github]
  await b.round()
  await a.round()
  assert.equal(a.store.values[github], undefined)
  unmanaged.add(github)
  await a.round()
  b.store.values[github] = gho('two')
  await b.round()
  await a.round()
  unmanaged.clear()
  a.store.values[github] = gho('mine')
  await a.round()
  await b.round()
  assert.deepEqual(a.store.values[github], gho('two'))
  assert.deepEqual(b.store.values[github], gho('two'))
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

test('before a synced Space\'s logs are read, the refresher waits for them instead of refreshing alone', async () => {
  let ready = false
  const waiting = new CredentialRefresher({credentials: () => null, work: () => null, members: () => 1, ready: () => ready, claimTimeoutMs: 2000})
  const decision = waiting.decide(chatGptId('subject'))
  setTimeout(() => { ready = true }, 300)
  assert.equal(await decision, 'refresh')
  const never = new CredentialRefresher({credentials: () => null, work: () => null, members: () => 1, ready: () => false, claimTimeoutMs: 300})
  await assert.rejects(never.decide(chatGptId('subject')), CredentialRefreshUnavailable)
})

// docs/specs/space-source-sync.md Phase 2: the phone's Feishu login on the desktop.
const feishu = connectorId('feishu')
const feishuLogin = (token = 'u-1'): Obj => ({brand: 'feishu', app_id: 'cli_a1b2', app_secret: 'secret', open_id: 'ou_self', tenant_key: 't1', name: 'Me',
  access_token: token, expires_at: 1_765_000_000_000, refresh_token: 'r-' + token, refresh_expires_at: 1_766_000_000_000, scopes: ['offline_access', 'im:chat:read', 'im:message:readonly']})

test('connector.feishu: the phone\'s value passes; malformed ones do not', () => {
  assert.equal(credentialKind(feishu), 'connector')
  assert.ok(feishuSyncedValue(feishuLogin()))
  assert.ok(feishuSyncedValue({...feishuLogin(), tenant_key: undefined, name: undefined}))
  for (const bad of [{app_id: 'app'}, {brand: 'slack'}, {expires_at: '2026'}, {open_id: 'u1'}, {scopes: 'im:chat:read'}, {access_token: ''}]) {
    assert.equal(feishuSyncedValue({...feishuLogin(), ...bad}), null, JSON.stringify(bad))
  }
  assert.ok(Buffer.byteLength(canonCredential(feishuLogin())) <= CREDENTIAL_VALUE_MAX)
  // A real login: its two JWT tokens are about 8 KB each, about 18 KB in all.
  const real = feishuLogin('eyJ' + 'a'.repeat(8900))
  assert.ok(Buffer.byteLength(canonCredential(real)) > 16 * 1024)
  assert.ok(feishuSyncedValue(real))
  assert.ok(Buffer.byteLength(canonCredential(real)) <= CREDENTIAL_VALUE_MAX)
})

test('a retained id lost on this device is taken again from the Space, never sent as a removal', async () => {
  const {hubs, a, b} = pair()
  b.store.retained = () => new Set([feishu])
  a.store.values[feishu] = {kind: 'connector', value: feishuLogin()}
  await a.round()
  await b.round()
  assert.deepEqual(b.store.values[feishu]?.value, feishuLogin())
  delete b.store.values[feishu]
  const before = hubs.credentials.entries.length
  await b.round()
  assert.equal(hubs.credentials.entries.length, before, 'no op went out')
  assert.deepEqual(b.store.values[feishu]?.value, feishuLogin())
  assert.equal(b.credentials.entry(feishu)?.generation, 1)
  // A refresh made here goes out like any change.
  b.store.values[feishu] = {kind: 'connector', value: feishuLogin('u-2')}
  await b.round()
  await a.round()
  assert.deepEqual(a.store.values[feishu]?.value, feishuLogin('u-2'))
})

test('composeCredentials: the slot keeps connector.feishu, main keeps the rest and never sees it', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-slot-'))
  try {
    const main = new Store()
    main.unmanaged = () => new Set([feishu, 'connector.github'])
    const bridge = {key: randomBytes(32), binding: main, ready: () => true, subscribe: () => () => {}}
    const slot = new FeishuSyncedCredential(directory, bridge.key)
    const composed = composeCredentials(bridge, new Map([[feishu, slot]]))
    let told = 0
    composed.subscribe(() => { told++ })
    await composed.binding.write({[feishu]: {kind: 'connector', value: feishuLogin()}, [deepseek]: key('sk-1')})
    assert.deepEqual(main.values, {[deepseek]: key('sk-1')})
    assert.deepEqual(slot.value(), feishuLogin())
    assert.equal(told, 1, 'a new value in the slot starts a round')
    assert.deepEqual(await composed.binding.read(), {[deepseek]: key('sk-1'), [feishu]: {kind: 'connector', value: feishuLogin()}})
    assert.deepEqual([...composed.binding.unmanaged!()], ['connector.github'])
    assert.deepEqual([...composed.binding.retained!()], [feishu])
    // Sealed at rest.
    assert.ok(!(await readFile(slot.path, 'utf8')).includes('secret'))
    // Rejected by Feishu: unusable here, still held for the log, nobody told; the same value again stays rejected.
    slot.reject(feishuSyncedValue(feishuLogin())!)
    assert.equal(slot.value(), null)
    assert.deepEqual((await composed.binding.read())[feishu]?.value, feishuLogin())
    await composed.binding.write({[feishu]: {kind: 'connector', value: feishuLogin()}})
    assert.equal(slot.value(), null)
    assert.equal(told, 1)
    await composed.binding.write({[feishu]: {kind: 'connector', value: feishuLogin('u-2')}})
    assert.deepEqual(slot.value(), feishuLogin('u-2'))
    // A file that does not open is no credential.
    await writeFile(slot.path, 'garbage')
    assert.equal(slot.value(), null)
    assert.equal((await composed.binding.read())[feishu], undefined)
    await composed.binding.write({[feishu]: null})
    assert.deepEqual(main.values, {[deepseek]: key('sk-1')})
  } finally {
    await rm(directory, {recursive: true, force: true})
  }
})
