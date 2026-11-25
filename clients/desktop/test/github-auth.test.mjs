import assert from 'node:assert/strict'
import test from 'node:test'
import {createGitHubAuth, ghCandidates, readGhToken} from '../src/main/github-cli.mjs'
import {capabilityEnvironment, resolveSecretConfiguration} from '../src/main/backend.mjs'
import {normalizeSettings, publicSettings} from '../src/main/settings-store.mjs'
import {GITHUB_MCP_TOOLS, githubMcpPreset} from '../src/renderer/github-mcp-preset.mjs'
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
