import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp, rm, readFile, writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {ChatGptAccounts} from '../src/main/chatgpt-auth.mjs'
import {API_KEY_SLOTS, apiKeyId, chatGptId, connectorId, localCredentials, planCredentialWrites, spaceCredentialsKey, unmanagedCredentials} from '../src/main/space-credentials.mjs'

// 17-credential-sync-spec.md §2 and §5 on the desktop's main process.

const codec = {available: () => true, encrypt: s => Buffer.from(`sealed:${s}`), decrypt: b => String(b).replace(/^sealed:/u, '')}
const vectors = JSON.parse(await readFile(resolve(import.meta.dirname, '../../../tests/fixtures/credentials/v1/vectors.json'), 'utf8'))

test('ids match the shared vectors', () => {
  for (const v of vectors.ids) assert.equal(v.endpoint !== undefined ? apiKeyId(v.endpoint) : chatGptId(v.subject), v.id)
})

test('saved keys, the GitHub token and signed-in accounts in log form', () => {
  const account = {clientId: 'c1', subject: 'user-1', email: 'a@b.c', accessToken: 'at', refreshToken: 'rt', idToken: 'it', scopes: ['x'], expiresAt: 5}
  const local = localCredentials({secrets: {deepseekApiKey: 'sk-d', githubToken: 'gh', selfHostedLlmApiKey: 'never', tavilyApiKey: ' '}, githubAuth: 'token',
    chatgpt: [account, {clientId: 'c2', subject: 'user-2', scopes: []}]})
  assert.deepEqual(local, {
    [apiKeyId('https://api.deepseek.com')]: {kind: 'api_key', value: {endpoint: 'https://api.deepseek.com', key: 'sk-d'}},
    [connectorId('github')]: {kind: 'connector', value: {token: 'gh'}},
    [chatGptId('user-1')]: {kind: 'chatgpt', value: {subject: 'user-1', email: 'a@b.c', clientId: 'c1', accessToken: 'at', refreshToken: 'rt', idToken: 'it', scopes: ['x'], expiresAt: 5}},
  })
  // A token from the gh CLI is that tool's login, not a saved key.
  assert.equal(connectorId('github') in localCredentials({secrets: {githubToken: 'gh'}, githubAuth: 'gh'}), false)
  assert.equal(Object.keys(API_KEY_SLOTS).length, 7)
})

test('values from the log become a settings patch and account changes; foreign or bad ones are left out', () => {
  const deepseek = apiKeyId('https://api.deepseek.com'), openai = apiKeyId('https://api.openai.com/v1')
  const plan = planCredentialWrites({
    [deepseek]: {kind: 'api_key', value: {endpoint: 'https://api.deepseek.com', key: 'sk-new'}},
    [openai]: null,
    [apiKeyId('https://api.minimax.cn/v1')]: {kind: 'api_key', value: {endpoint: 'https://api.minimax.cn/v1', key: 'mm'}},
    [apiKeyId('https://api.stepfun.com/v1')]: {kind: 'api_key', value: {endpoint: 'https://api.deepseek.com', key: 'mismatch'}},
    [connectorId('github')]: {kind: 'connector', value: {token: 'gh\nbad'}},
    [connectorId('tavily')]: {kind: 'connector', value: {token: 'tv'}},
    [chatGptId('user-1')]: {kind: 'chatgpt', value: {subject: 'user-1', clientId: 'c', accessToken: 'a', scopes: [], expiresAt: 9}},
    [chatGptId('spoof')]: {kind: 'chatgpt', value: {subject: 'someone-else', clientId: 'c', accessToken: 'a', scopes: [], expiresAt: 9}},
    [chatGptId('user-2')]: null,
  }, {current: {'user-2': {}}})
  assert.deepEqual(plan.secrets, {deepseekApiKey: 'sk-new', openaiApiKey: '', tavilyApiKey: 'tv'})
  assert.deepEqual(plan.upsert.map(a => a.subject), ['user-1'])
  assert.deepEqual(plan.remove, ['user-2'])
  assert.deepEqual(planCredentialWrites({[connectorId('github')]: {kind: 'connector', value: {token: 'gh'}}}, {githubAuth: 'gh'}).secrets, {})
})

test('the sealing key is made once and kept sealed', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'nova-space-cred-'))
  t.after(() => rm(dir, {recursive: true, force: true}))
  const file = join(dir, 'space-credentials.key')
  const key = await spaceCredentialsKey(file, codec)
  assert.equal(Buffer.from(key, 'base64').length, 32)
  assert.equal(await spaceCredentialsKey(file, codec), key)
  assert.match(String(await readFile(file)), /^sealed:/u)
  assert.equal(await spaceCredentialsKey(file, {...codec, available: () => false}), null)
  // A damaged file is never replaced: the engine file sealed with it would be lost.
  await writeFile(file, 'garbage')
  assert.equal(await spaceCredentialsKey(file, {...codec, decrypt: () => { throw Error('bad') }}), null)
  await writeFile(file, codec.encrypt(Buffer.alloc(8).toString('base64')))
  assert.equal(await spaceCredentialsKey(file, codec), null)
  assert.match(String(await readFile(file)), /^sealed:AAAA/u)
})

test('GitHub through gh is not this desktop\'s to share, and its absence is not a removal', () => {
  assert.deepEqual(unmanagedCredentials({githubAuth: 'token'}), [])
  assert.deepEqual(unmanagedCredentials({githubAuth: 'gh'}), [connectorId('github')])
})

const signedIn = (dir, extra = {}) => {
  let refreshes = 0
  const accounts = new ChatGptAccounts({file: join(dir, 'accounts.enc'), codec, openBrowser: async () => {}, fetcher: async (url, init) => {
    if (new URLSearchParams(init?.body).get('grant_type') === 'refresh_token') { refreshes += 1; return Response.json({access_token: 'renewed', refresh_token: 'rotated', token_type: 'Bearer', expires_in: 3600}) }
    throw Error('unexpected')
  }, ...extra})
  return {accounts, refreshes: () => refreshes}
}
const expiring = {subject: 'user-1', clientId: 'c1', email: 'a@b.c', accessToken: 'old', refreshToken: 'r1', scopes: ['chatgpt.tokens.use.direct'], expiresAt: 1}

test('an account from the Space is stored by subject; a sign-out elsewhere drops its tokens', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'nova-space-cred-'))
  t.after(() => rm(dir, {recursive: true, force: true}))
  let saved = 0, changed = 0
  const {accounts} = signedIn(dir, {onSaved: () => { saved += 1 }, onAccountChanged: () => { changed += 1 }})
  await accounts.load()
  saved = 0
  // Without an email, none is stored: what is read back is what arrived.
  const {email: _, ...noEmail} = expiring
  await accounts.applySynced([noEmail], [])
  assert.equal(accounts.syncRecords()[0].email, undefined)
  assert.equal(accounts.view().accounts[0].email, 'ChatGPT')
  await accounts.applySynced([expiring], [])
  assert.equal(accounts.syncRecords()[0].email, 'a@b.c')
  // An email dropped elsewhere is dropped here too.
  await accounts.applySynced([noEmail], [])
  assert.equal(accounts.syncRecords()[0].email, undefined)
  await accounts.applySynced([expiring], [])
  await accounts.configure({active: 'c1'})
  // Fresh tokens for the active account leave running requests alone.
  changed = 0
  await accounts.applySynced([{...expiring, accessToken: 'fresher'}], [])
  assert.equal(changed, 0)
  // Another device signed the same person in with its own client: one account, the newer client, still active.
  await accounts.applySynced([{...expiring, clientId: 'c9', accessToken: 'other', expiresAt: Date.now() + 3600_000}], [])
  assert.deepEqual(accounts.syncRecords().map(a => [a.clientId, a.accessToken]), [['c9', 'other']])
  assert.equal(accounts.view().active, 'c9')
  assert.equal(changed, 1)
  assert.equal(await accounts.accessToken(), 'other')
  await accounts.applySynced([], ['user-1'])
  assert.deepEqual(accounts.syncRecords(), [])
  await assert.rejects(accounts.accessToken())
  // Only the configure() save is told; synced writes are answered by main itself.
  assert.equal(saved, 1)
})

test('refresh asks first: refreshes when told to, takes the other device\'s tokens when updated, fails otherwise', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'nova-space-cred-'))
  t.after(() => rm(dir, {recursive: true, force: true}))
  let decision = 'refresh'
  const gate = async account => {
    assert.equal(account.subject, 'user-1')
    if (decision === 'updated') await accounts.applySynced([{...expiring, accessToken: 'from-phone', refreshToken: 'r2', expiresAt: Date.now() + 3600_000}], [])
    if (decision === 'fail') throw Error('credential_refresh_unavailable')
    return decision
  }
  const {accounts, refreshes} = signedIn(dir, {beforeRefresh: gate})
  await accounts.applySynced([expiring], [])
  await accounts.configure({active: 'c1'})
  decision = 'updated'
  assert.equal(await accounts.accessToken(), 'from-phone')
  assert.equal(refreshes(), 0)

  await accounts.applySynced([{...expiring, accessToken: 'stale', refreshToken: 'r2', expiresAt: 1}], [])
  decision = 'fail'
  await assert.rejects(accounts.accessToken(), /chatgpt_refresh_failed/u)
  assert.equal(refreshes(), 0)
  decision = 'refresh'
  assert.equal(await accounts.accessToken(), 'renewed')
  assert.equal(refreshes(), 1)
  assert.equal(accounts.syncRecords()[0].refreshToken, 'rotated')
})

test('signing out while the Space decides a refresh sends no refresh grant', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'nova-space-cred-'))
  t.after(() => rm(dir, {recursive: true, force: true}))
  let signingOut
  const gate = async () => {
    signingOut = accounts.logout()
    await new Promise(resolve => setTimeout(resolve, 20))
    return 'refresh'
  }
  const {accounts, refreshes} = signedIn(dir, {beforeRefresh: gate})
  await accounts.applySynced([expiring], [])
  await accounts.configure({active: 'c1'})
  await assert.rejects(accounts.accessToken(), /chatgpt_sign_in_required/u)
  await signingOut
  assert.equal(refreshes(), 0)
})
