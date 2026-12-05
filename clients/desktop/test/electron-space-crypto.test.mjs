import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {existsSync} from 'node:fs'
import {createRequire} from 'node:module'
import {resolve} from 'node:path'
import test from 'node:test'

// The Space sync code runs inside Electron, whose crypto is BoringSSL, not the OpenSSL of the Node the runtime
// tests use: 'id-aes256-wrap' passed every Node test and failed in the app. Run the Space crypto tests and the
// create–join–recover path over a real hub with Electron's own binary, so an algorithm the app lacks fails here.
// NOVA_RUNTIME_DIST / NOVA_TEST_RELAY_SERVER point at isolated builds; the defaults are the in-tree outputs.

const runtimeDist = process.env.NOVA_RUNTIME_DIST ?? resolve(import.meta.dirname, '../../../runtime/dist')
const relayServer = process.env.NOVA_TEST_RELAY_SERVER ?? resolve(import.meta.dirname, '../../../relay/dist/src/server.js')
const files = ['sync-crypto', 'member-chain', 'push-notice', 'space-sync-hub'].map(name => resolve(runtimeDist, `test/${name}.test.js`))

test('Space crypto and create–join–recover run in the Electron runtime', {timeout: 300_000}, () => {
  for (const file of [...files, relayServer]) assert.ok(existsSync(file), `missing ${file}: build the runtime and relay first`)
  const electronPath = createRequire(import.meta.url)('electron')
  // Not a child of this runner: its own TAP goes to stdout.
  const {NODE_TEST_CONTEXT: _, ...env} = process.env
  const result = spawnSync(electronPath, ['--test', '--test-concurrency=1', '--test-reporter=tap', ...files], {
    cwd: resolve(runtimeDist, '..'),
    encoding: 'utf8',
    env: {...env, ELECTRON_RUN_AS_NODE: '1', NOVA_TEST_RELAY_SERVER: relayServer},
    timeout: 280_000,
  })
  assert.equal(result.status, 0, result.stdout + result.stderr)
  assert.match(result.stdout, /^# fail 0$/mu)
  // The real-hub path must have run, not skipped.
  assert.match(result.stdout, /^\s*ok \d+ - create, invite, admit, join with merge, remove and recover over a real hub$/mu)
})
