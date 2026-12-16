import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtempSync, readFileSync, rmSync, statSync, existsSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {parseEnv} from 'node:util'
import {handoffEnvironment, handoffLocks, handoffOwnedBy, inheritableNames, removeHandoffOwner, writeHandoffOwner, handoffPath, handoffText, removeHandoff, runtimeLockPath, waitForRuntimeRelease, writeHandoff} from '../src/main/shared-host.mjs'

test('handoff keeps the launch environment (inherited values too), drops process plumbing and per-launch values', () => {
  const base = {PATH: '/bin', HOME: '/h', XPC_SERVICE_NAME: 'x', ELECTRON_RUN_AS_NODE: '1', DESKTOP_TOKEN: 'a'.repeat(32),
    DESKTOP_READY_ENDPOINT: '127.0.0.1:1', CODEX_RESOURCES_PATH: '/app', NOVA_SPACE_HOST_CONFIG: '/space.json', HTTPS_PROXY: 'http://p',
    PIPELINE_MODE: 'cascaded', MODEL_ROUTES: '{"a":"b"}', DEEPSEEK_API_KEY: '', lower: 'x'}
  const env = handoffEnvironment(base, {NOVA_SPACE_CREDENTIALS_KEY: 'k'})
  assert.deepEqual(env, {NOVA_SPACE_HOST_CONFIG: '/space.json', HTTPS_PROXY: 'http://p', PIPELINE_MODE: 'cascaded',
    MODEL_ROUTES: '{"a":"b"}', DEEPSEEK_API_KEY: '', NOVA_SPACE_CREDENTIALS_KEY: 'k'})
})

test('an unrelated secret only inherited from the shell never reaches the handoff file', () => {
  const inherited = {AWS_SECRET_ACCESS_KEY: 'aws', GITHUB_TOKEN: 'gh', HTTPS_PROXY: 'http://p', NOVA_SPACE_HOST_CONFIG: '/s.json',
    MCP_TOKEN: 'mcp', DEEPSEEK_API_KEY: 'from-shell', LOCAL_ENGINE_BASE_URL: 'http://127.0.0.1:1'}
  // Main set DEEPSEEK_API_KEY from the user's settings: a set value always goes, whatever the shell had.
  const base = {...inherited, DEEPSEEK_API_KEY: 'from-settings', PIPELINE_MODE: 'cascaded'}
  const allow = inheritableNames([{name: 'NOVA_SPACE_HOST_CONFIG', owner: 'core'}, {name: 'LOCAL_ENGINE_BASE_URL', owner: 'host_private'}],
    {mcpServers: {x: {headers: {Authorization: 'Bearer ${MCP_TOKEN}'}}}})
  const env = handoffEnvironment(base, {}, {inherited, allow})
  assert.deepEqual(env, {HTTPS_PROXY: 'http://p', NOVA_SPACE_HOST_CONFIG: '/s.json', MCP_TOKEN: 'mcp', DEEPSEEK_API_KEY: 'from-settings', PIPELINE_MODE: 'cascaded'})
})

test('lowercase proxies and a search key named by apiKeyEnv go; a desktop-private name never does, even when referenced', () => {
  const inherited = {https_proxy: 'http://p', no_proxy: 'localhost', My_Tavily: 'tv', NOVA_HUB_TOKEN: 'private', lower_secret: 'x'}
  const allow = inheritableNames([{name: 'NOVA_HUB_TOKEN', owner: 'host_private'}],
    {modules: {search: {tavily: {apiKeyEnv: 'My_Tavily'}}}, mcpServers: {off: {enabled: false, headers: {A: '${NOVA_HUB_TOKEN}'}}}})
  assert.deepEqual(handoffEnvironment(inherited, {}, {inherited, allow}), {https_proxy: 'http://p', no_proxy: 'localhost', My_Tavily: 'tv'})
})

test('handoff text round-trips through parseEnv; unrepresentable values are skipped', () => {
  const env = {A: 'plain', B: '{"json": "x"}', C: "it's", D: 'line\nbreak', E: `'"\``}
  const {text, skipped} = handoffText(env)
  assert.deepEqual(skipped.sort(), ['D', 'E'])
  assert.deepEqual({...parseEnv(text)}, {A: 'plain', B: '{"json": "x"}', C: "it's"})
})

test('handoff file is private, atomic, and removable', () => {
  const home = mkdtempSync(join(tmpdir(), 'nova-handoff-'))
  try {
    const path = handoffPath({}, home)
    assert.equal(path, join(home, '.nearside-server', 'handoff.env'))
    assert.equal(handoffPath({NEARSIDE_SERVER_HOME: join(home, 'x')}, home), join(home, 'x', 'handoff.env'))
    writeHandoff(path, {K: 'v'})
    // Windows has no POSIX modes; there the profile folder's own access rules apply.
    if (process.platform !== 'win32') {
      assert.equal(statSync(path).mode & 0o777, 0o600)
      assert.equal(statSync(join(home, '.nearside-server')).mode & 0o777, 0o700)
    }
    assert.equal(parseEnv(readFileSync(path, 'utf8')).K, 'v')
    removeHandoff(path); removeHandoff(path)
    assert.equal(existsSync(path), false)
  } finally { rmSync(home, {recursive: true, force: true}) }
})

test('runtime lock path follows BLACKBOARD_PATH, default under the root', () => {
  assert.equal(runtimeLockPath('/r', {}, '/h'), join('/r', 'blackboard.sqlite.personal.json.owner.sqlite'))
  assert.equal(runtimeLockPath('/r', {BLACKBOARD_PATH: '~/x/b.sqlite'}, '/h'), resolve('/h', 'x', 'b.sqlite.personal.json.owner.sqlite'))
  assert.deepEqual(handoffLocks('/r', {}, '/h'), [join('/r', 'shared-host.owner.sqlite'), join('/r', 'blackboard.sqlite.personal.json.owner.sqlite')])
})

test('wait for runtime release: immediate when free, polls while draining, gives up at the deadline', async () => {
  let waited = 0
  assert.equal(await waitForRuntimeRelease('/p', {held: () => false, onWaiting: () => waited++}), true)
  assert.equal(waited, 0)
  let polls = 0
  assert.equal(await waitForRuntimeRelease('/p', {held: () => polls++ < 3, sleep: () => Promise.resolve(), onWaiting: () => waited++}), true)
  assert.equal(waited, 1)
  const seen = new Set()
  assert.equal(await waitForRuntimeRelease(['/a', '/b'], {held: path => { seen.add(path); return false }}), true)
  assert.deepEqual([...seen], ['/a', '/b'])
  let clock = 0
  assert.equal(await waitForRuntimeRelease('/p', {held: () => true, timeoutMs: 100, pollMs: 30, now: () => clock, sleep: ms => { clock += ms; return Promise.resolve() }}), false)
})

test('a pending credential queue that cannot be read is not an empty queue', async () => {
  const {readPendingCredentialWrites} = await import('../src/main/shared-host.mjs')
  const {writeFileSync} = await import('node:fs')
  const dir = mkdtempSync(join(tmpdir(), 'nova-pending-'))
  try {
    const path = join(dir, 'p.json')
    assert.deepEqual(readPendingCredentialWrites(path), [])
    writeFileSync(path, '{not json')
    assert.equal(readPendingCredentialWrites(path), null)
    writeFileSync(path, '{"other": 1}')
    assert.equal(readPendingCredentialWrites(path), null)
    writeFileSync(path, '{"writes": [{"connector.github": null}, 3]}')
    assert.deepEqual(readPendingCredentialWrites(path), [{'connector.github': null}])
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('a handoff belongs to the profile that wrote it; with no owner yet, any profile may take it', () => {
  const home = mkdtempSync(join(tmpdir(), 'nova-handoff-owner-'))
  try {
    assert.equal(handoffOwnedBy(home, 'ai.nearside.background.aaaa'), true)
    assert.equal(handoffOwnedBy(home, 'ai.nearside.background.aaaa', {strict: true}), false, 'nothing is imported from an unmarked handoff')
    writeHandoffOwner(home, 'ai.nearside.background.aaaa')
    assert.equal(handoffOwnedBy(home, 'ai.nearside.background.aaaa'), true)
    assert.equal(handoffOwnedBy(home, 'ai.nearside.background.bbbb'), false)
    removeHandoffOwner(home)
    assert.equal(handoffOwnedBy(home, 'ai.nearside.background.bbbb'), true)
  } finally { rmSync(home, {recursive: true, force: true}) }
})

test('a Codex key the user set and a mixed-case variable the registry references both reach the background', () => {
  const inherited = {my_mcp_token: 'mcp'}
  const base = {...inherited, CODEX_API_KEY: 'user-codex-key', NOVA_CODEX_RESPONSES_PROXY: 'http://127.0.0.1:1'}
  const allow = inheritableNames([], {mcpServers: {x: {headers: {A: 'Bearer ${my_mcp_token}'}}}})
  assert.deepEqual(handoffEnvironment(base, {}, {inherited, allow}), {my_mcp_token: 'mcp', CODEX_API_KEY: 'user-codex-key'})
})
