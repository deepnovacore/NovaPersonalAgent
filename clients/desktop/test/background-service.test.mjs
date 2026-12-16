import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtempSync, readFileSync, rmSync, statSync, existsSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
// The background service is a macOS LaunchAgent (createBackgroundService returns nothing elsewhere); these tests use
// POSIX paths and file modes.
const macOnly = {skip: process.platform === 'win32' && 'the background service is macOS-only'}
import {backgroundEnvironment, backgroundLabel, backgroundPlist, createBackgroundService, ensureServiceToken, serverEntryFor, serviceHomeFor} from '../src/main/background-service.mjs'

test('one job per profile; the server entry sits next to the desktop entry', macOnly, () => {
  assert.match(backgroundLabel('/a'), /^ai\.nearside\.background\.[0-9a-f]{8}$/u)
  assert.notEqual(backgroundLabel('/a'), backgroundLabel('/b'))
  assert.equal(serverEntryFor('/app/node_modules/@nova-personal-agent/runtime/dist/src/desktop-entry.js'), '/app/node_modules/@nova-personal-agent/runtime/dist/src/server-entry.js')
})

test('plist runs the app binary as Node in shared mode and escapes values', () => {
  const text = backgroundPlist({label: 'l', executable: '/A&B/NearSide', entry: '/e.js', log: '/log', environment: {ELECTRON_RUN_AS_NODE: '1', X: '<y>'}})
  assert.match(text, /<string>\/A&amp;B\/NearSide<\/string>\n {4}<string>\/e\.js<\/string>/u)
  assert.match(text, /<key>ELECTRON_RUN_AS_NODE<\/key>\n {4}<string>1<\/string>/u)
  assert.match(text, /<string>&lt;y&gt;<\/string>/u)
  assert.match(text, /<key>KeepAlive<\/key>\n {2}<true\/>/u)
  assert.match(text, /<key>ExitTimeOut<\/key>\n {2}<integer>45<\/integer>/u)
})

test('service token is private and never overwritten', macOnly, () => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-bg-token-'))
  try {
    const path = join(dir, 's', 'token')
    ensureServiceToken(path)
    const first = readFileSync(path, 'utf8')
    assert.match(first.trim(), /^[0-9a-f]{32}$/u)
    assert.equal(statSync(path).mode & 0o777, 0o600)
    ensureServiceToken(path)
    assert.equal(readFileSync(path, 'utf8'), first)
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('each profile has its own service home; the installed app shares nearside-server\'s', macOnly, () => {
  assert.equal(serviceHomeFor({packaged: false, userData: '/ud/a'}), '/ud/a/background-host')
  assert.notEqual(serviceHomeFor({packaged: false, userData: '/ud/a'}), serviceHomeFor({packaged: false, userData: '/ud/b'}))
  assert.equal(serviceHomeFor({packaged: true, userData: '/ud/a', environment: {}, home: '/h'}), '/h/.nearside-server')
  assert.equal(serviceHomeFor({packaged: true, userData: '/ud/a', environment: {NEARSIDE_SERVER_HOME: '/x'}, home: '/h'}), '/x')
  assert.equal(backgroundEnvironment({home: '/h', serviceHome: '/s', path: '/bin', resourcesPath: '/R'}).CODEX_RESOURCES_PATH, '/R')
})

test('sync registers once, leaves an unchanged loaded job alone, replaces a moved app, and removes it', macOnly, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-bg-'))
  try {
    let loaded = false, stuck = false
    const calls = []
    const run = async (command, args) => {
      calls.push(args[0])
      if (args[0] === 'print') return {status: loaded ? 0 : 113, stdout: ''}
      if (args[0] === 'bootstrap') { loaded = true; return {status: 0, stdout: ''} }
      if (args[0] === 'bootout') { if (!stuck) loaded = false; return {status: 0, stdout: ''} }
      return {status: 1, stdout: ''}
    }
    const make = executable => createBackgroundService({platform: 'darwin', userData: '/ud', home: dir, serviceHome: join(dir, '.nearside-server'),
      executable, desktopEntry: '/r/dist/src/desktop-entry.js', resourcesPath: '/R', path: '/bin', uid: 501, run, sleep: async () => {}})
    assert.equal(createBackgroundService({platform: 'linux', userData: '/ud', home: dir, serviceHome: dir, executable: '/e', desktopEntry: '/d'}), undefined)
    const service = make('/Apps/NearSide')
    assert.equal(await service.sync(true), true)
    assert.equal(loaded, true)
    const plist = readFileSync(service.file, 'utf8')
    assert.match(plist, /<string>\/r\/dist\/src\/server-entry\.js<\/string>/u)
    assert.match(plist, /<key>CODEX_RESOURCES_PATH<\/key>\n {4}<string>\/R<\/string>/u)
    assert.match(plist, new RegExp(`<key>NEARSIDE_HANDOFF_FILE</key>\\n {4}<string>${join(dir, '.nearside-server', 'handoff.env')}</string>`, 'u'))
    assert.ok(existsSync(join(dir, '.nearside-server', 'token')))
    calls.length = 0
    assert.equal(await service.sync(true), true)
    assert.deepEqual(calls.filter(call => call !== 'print'), [], 'unchanged and loaded: left running')
    calls.length = 0
    assert.equal(await make('/Moved/NearSide').sync(true), true)
    assert.deepEqual(calls.filter(call => call !== 'print'), ['bootout', 'bootstrap'])
    // A job launchd will not unload is reported, and its plist kept.
    stuck = true
    assert.equal(await service.sync(false), false)
    assert.equal(existsSync(service.file), true)
    stuck = false
    assert.equal(await service.sync(false), true)
    assert.equal(loaded, false)
    assert.equal(existsSync(service.file), false)
  } finally { rmSync(dir, {recursive: true, force: true}) }
})
