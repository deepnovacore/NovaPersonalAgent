import assert from 'node:assert/strict'
import test from 'node:test'
import {createGitHubAuth, ghCandidates, readGhToken} from '../src/main/github-cli.mjs'
import {capabilityEnvironment, resolveSecretConfiguration} from '../src/main/backend.mjs'
import {normalizeSettings, publicSettings} from '../src/main/settings-store.mjs'
import {GITHUB_MCP_TOOLS, githubMcpPreset} from '../src/renderer/github-mcp-preset.mjs'
import {assertEditorSafe, prepareCapabilityCommit} from '../src/main/capabilities-settings.mjs'
import {chmod, mkdir, mkdtemp, readFile, rm, writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {parseCapabilityRegistry} from '@nova-personal-agent/runtime'

const executableAt = wanted => async path => { if (path !== wanted) throw new Error('missing') }

test('gh is looked up on PATH first, then in the usual GUI-invisible locations', () => {
  assert.deepEqual(ghCandidates({PATH: '/tools:/opt/homebrew/bin'}, 'darwin'), ['/tools/gh', '/opt/homebrew/bin/gh', '/usr/local/bin/gh'])
})

test('gh token reading is a fixed argv and any failure is an empty token', async () => {
  const calls = []
  const token = await readGhToken({environment: {PATH: ''}, platform: 'darwin', isExecutable: executableAt('/opt/homebrew/bin/gh'),
    run: async (file, args, options) => { calls.push([file, args, options.timeout]); return {stdout: 'fixture-token\n'} }})
  assert.equal(token, 'fixture-token')
  assert.deepEqual(calls, [['/opt/homebrew/bin/gh', ['auth', 'token', '--hostname', 'github.com'], 5000]])
  const read = run => readGhToken({environment: {PATH: ''}, platform: 'darwin', isExecutable: executableAt('/opt/homebrew/bin/gh'), run})
  assert.equal(await read(async () => { throw new Error('secret output') }), '')
  assert.equal(await read(async () => ({stdout: 'two tokens'})), '')
  assert.equal(await read(async () => ({stdout: 'bad\u0007'})), '')
  assert.equal(await readGhToken({environment: {PATH: ''}, platform: 'darwin', isExecutable: async () => { throw new Error('missing') }}), '')
})

test('a directory named gh is passed over', {skip: process.platform === 'win32'}, async () => {
  const root = await mkdtemp(join(tmpdir(), 'nova-gh-')), first = join(root, 'first'), second = join(root, 'second')
  try {
    await mkdir(join(first, 'gh'), {recursive: true}); await mkdir(second); await writeFile(join(second, 'gh'), ''); await chmod(join(second, 'gh'), 0o755)
    const calls = []
    assert.equal(await readGhToken({environment: {PATH: first + ':' + second}, run: async file => { calls.push(file); return {stdout: 'login'} }}), 'login')
    assert.deepEqual(calls, [join(second, 'gh')])
  } finally { await rm(root, {recursive: true, force: true}) }
})

test('gh never sees an ambient token, whatever its case, so the chosen login is the one that answers', async () => {
  let env
  await readGhToken({environment: {PATH: '', HOME: '/home/fixture', GH_CONFIG_DIR: '/config', GH_TOKEN: 'a', GITHUB_TOKEN: 'b', Gh_Enterprise_Token: 'c', GITHUB_ENTERPRISE_TOKEN: 'd'}, platform: 'darwin', isExecutable: executableAt('/opt/homebrew/bin/gh'),
    run: async (file, args, options) => { env = options.env; return {stdout: 'login'} }})
  assert.deepEqual(env, {PATH: '', HOME: '/home/fixture', GH_CONFIG_DIR: '/config'})
})

test('a probe or an unsaved commit reads gh without changing the launched token', async () => {
  let value = 'first'
  const auth = createGitHubAuth({read: async () => value}), gh = {githubAuth: 'gh'}
  await auth.refresh(gh)
  value = 'second'
  assert.equal((await auth.draft(gh)).apply(gh, {}).githubToken, 'second')
  assert.equal(auth.apply(gh, {}).githubToken, 'first')
  await auth.draft({githubAuth: 'token'})
  assert.equal(auth.apply(gh, {}).githubToken, 'first')
})

test('the preset saves through the desktop commit, and its token can still be cleared afterwards', async t => {
  const root = await mkdtemp(join(tmpdir(), 'nova-github-preset-'))
  t.after(() => rm(root, {recursive: true, force: true}))
  const path = join(root, 'capabilities.json'), settings = {capabilitiesConfigPath: path}, document = {version: 1, mcpServers: {github: githubMcpPreset()}}
  assertEditorSafe(document)
  const token = 'fixture-value-0001'
  await prepareCapabilityCommit({settings, document, environment: {NOVA_GITHUB_TOKEN: token}, knownSecrets: [token]})
  const saved = await readFile(path, 'utf8')
  assert.deepEqual(JSON.parse(saved), document)
  assert.equal(saved.includes(token), false)
  let reached = false
  await prepareCapabilityCommit({settings, environment: {NOVA_GITHUB_TOKEN: ''}, beforeWrite: async () => { reached = true }})
  assert.equal(reached, true, 'clearing the token is a settings-only save')
  await assert.rejects(prepareCapabilityCommit({settings, document, environment: {NOVA_GITHUB_TOKEN: ''}}), error => JSON.stringify(error.problems).includes('missing_environment:NOVA_GITHUB_TOKEN'))
  const broken = structuredClone(document)
  broken.mcpServers.other = {...githubMcpPreset(), url: 'http://example.test/mcp', headers: {authorization: 'Bearer ${NOVA_OTHER}'}}
  await writeFile(path, JSON.stringify(broken))
  await assert.rejects(prepareCapabilityCommit({settings, environment: {NOVA_GITHUB_TOKEN: '', NOVA_OTHER: 'other-fixture'}}), 'a really invalid server still stops a save')
})

test('gh mode replaces the saved token, masks an inherited one when signed out, and is never read in token mode', async () => {
  let value = 'gh-fixture', reads = 0
  const auth = createGitHubAuth({read: async () => { reads += 1; return value }})
  await auth.refresh({githubAuth: 'token'})
  assert.equal(reads, 0)
  assert.equal(auth.apply({githubAuth: 'token'}, {githubToken: 'saved'}).githubToken, 'saved')
  await auth.refresh({githubAuth: 'gh'})
  assert.equal(auth.apply({githubAuth: 'gh'}, {githubToken: 'saved'}).githubToken, 'gh-fixture')
  value = ''
  await auth.refresh({githubAuth: 'gh'})
  const secrets = auth.apply({githubAuth: 'gh'}, {githubToken: 'saved'})
  assert.equal(capabilityEnvironment({}, secrets, {NOVA_GITHUB_TOKEN: 'inherited'}).NOVA_GITHUB_TOKEN, '')
})

test('the GitHub token uses its own variable and GITHUB_TOKEN never enables it', () => {
  assert.equal(resolveSecretConfiguration({}, {GITHUB_TOKEN: 'ambient'}).secretsPresent.githubToken, false)
  assert.equal(capabilityEnvironment({}, {githubToken: 'saved'}, {}).NOVA_GITHUB_TOKEN, 'saved')
  assert.equal(normalizeSettings({githubAuth: 'other'}).githubAuth, 'token')
  assert.equal(publicSettings({githubAuth: 'gh'}).githubAuth, 'gh')
})

test('the GitHub MCP preset is read-only, bounded, and off without a token', () => {
  const document = {version: 1, mcpServers: {github: githubMcpPreset()}}
  assert.doesNotMatch(JSON.stringify(document), /ghp_|github_pat_/)
  assert.ok(GITHUB_MCP_TOOLS.length <= 8)
  assert.deepEqual(parseCapabilityRegistry(document, {}).serverStatuses, [{name: 'github', status: 'failed', reason: 'missing_environment:NOVA_GITHUB_TOKEN'}])
  const server = parseCapabilityRegistry(document, {NOVA_GITHUB_TOKEN: 'fixture'}).mcpServers.github
  assert.equal(server.url, 'https://api.githubcopilot.com/mcp/readonly')
  assert.equal(server.headers.authorization, 'Bearer fixture')
  assert.deepEqual(server.exposeTo, {frontbrain: true, codex: false})
})
