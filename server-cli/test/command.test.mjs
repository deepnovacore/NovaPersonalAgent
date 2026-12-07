import assert from 'node:assert/strict'
import {test} from 'node:test'
import {spawnSync} from 'node:child_process'
import {mkdtempSync, readFileSync, statSync, writeFileSync, mkdirSync, chmodSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PassThrough} from 'node:stream'
import {fileURLToPath} from 'node:url'
import {main, parse} from '../src/command.mjs'
import {composeEnvironment, derivedDefaults, missingKeys, updateEnvText} from '../src/home.mjs'
import {createService, launchdPlist, systemdUnit} from '../src/service.mjs'
import {doctor} from '../src/doctor.mjs'
import {onboard} from '../src/onboard.mjs'

const scratch = () => mkdtempSync(join(tmpdir(), 'nearside-cli-'))
const collect = () => { const lines = []; return {write: text => lines.push(text), text: () => lines.join('')} }

test('help and malformed arguments never load the runtime', async () => {
  for (const [args, code] of [[[], 0], [['--help'], 0], [['bad'], 2], [['gateway'], 2], [['gateway', 'run', 'x'], 2],
    [['start'], 2], [['space'], 2], [['space', 'remove'], 2], [['space', 'constructor'], 2], [['config', 'set', 'A'], 2],
    [['--home'], 2], [['toString'], 2], [['logs', '-x'], 2]]) {
    const out = collect()
    assert.equal(await main(args, {...out, environment: {HOME: scratch()}, load: () => assert.fail('runtime loaded'),
      createService: () => assert.fail('service created')}), code, args.join(' '))
    assert.match(out.text(), /Usage: nearside/u)
  }
  assert.deepEqual(parse(['--home', '/h', 'logs', '-f']), {command: 'logs', sub: '-f', rest: [], home: '/h'})
})

test('environment: process > server.env > derived home defaults', () => {
  const home = scratch()
  writeFileSync(join(home, 'server.env'), 'SERVER_PORT=1234\nDASHSCOPE_API_KEY=file\n')
  const env = composeEnvironment(home, {DASHSCOPE_API_KEY: 'process', MEMORY_PATH: ''})
  assert.equal(env.SERVER_PORT, '1234')
  assert.equal(env.DASHSCOPE_API_KEY, 'process')
  assert.equal(env.SERVER_TOKEN_FILE, join(home, 'token'))
  assert.equal(env.MEMORY_PATH, derivedDefaults(home).MEMORY_PATH)
})

test('env edits keep comments and order, quote when needed, remove on unset', () => {
  assert.equal(updateEnvText('# keys\nA=1\nexport B=2\nC=3\n', {B: 'two words', C: undefined, D: "it's"}),
    '# keys\nA=1\nB=\'two words\'\nD="it\'s"\n')
})

test('config set/get/list/unset with secrets masked and a private file', async () => {
  const home = join(scratch(), 'home')
  const options = {environment: {}, write: () => {}}
  assert.equal(await main(['--home', home, 'config', 'set', 'DASHSCOPE_API_KEY', 'sk-1234567890abcdef'], options), 0)
  assert.equal(await main(['--home', home, 'config', 'set', 'SERVER_PORT', '2000'], options), 0)
  assert.equal(statSync(join(home, 'server.env')).mode & 0o777, 0o600)
  assert.equal(statSync(home).mode & 0o777, 0o700)
  const list = collect()
  assert.equal(await main(['--home', home, 'config', 'list'], {...options, ...list}), 0)
  assert.equal(list.text(), 'DASHSCOPE_API_KEY=sk-…cdef\nSERVER_PORT=2000\n')
  assert.equal(await main(['--home', home, 'config', 'unset', 'SERVER_PORT'], options), 0)
  assert.equal(await main(['--home', home, 'config', 'get', 'SERVER_PORT'], options), 1)
  assert.equal(await main(['--home', home, 'config', 'set', 'bad-key', 'x'], options), 2)
})

test('gateway run needs onboarding first, then reuses the runtime entry with a home-derived environment', async () => {
  const home = scratch()
  const out = collect()
  const options = {environment: {}, ...out, platform: 'darwin', arch: 'arm64'}
  assert.equal(await main(['--home', home, 'gateway', 'run'], {...options, load: () => assert.fail('loaded')}), 2)
  assert.match(out.text(), /nearside onboard/u)
  writeFileSync(join(home, 'server.env'), 'DASHSCOPE_API_KEY=k\n', {mode: 0o600})
  const calls = []
  const modules = {
    config: {initializeServerToken: path => { calls.push(['token', path]); writeFileSync(path, 'x') }},
    entry: {runServerEntry: async ({environment}) => { calls.push(['start', environment]); return 0 }},
  }
  assert.equal(await main(['--home', home, 'gateway', 'run'], {...options, load: async name => modules[name]}), 0)
  assert.deepEqual(calls[0], ['token', join(home, 'token')])
  assert.equal(readFileSync(join(home, 'data/capabilities.json'), 'utf8'), '{"version": 1}\n')
  const env = calls[1][1]
  assert.equal(env.SERVER_PORT, '19876')
  assert.equal(env.DASHSCOPE_API_KEY, 'k')
  assert.match(env.CODEX_RESOURCES_PATH, /resources\/darwin-arm64$/u)
  assert.equal(await main(['--home', home, 'gateway', 'run'], {...options, platform: 'win32', arch: 'x64'}), 2)
})

test('space commands talk to the running gateway with the composed credentials', async () => {
  const home = scratch()
  const seen = []
  const modules = {
    config: {loadServerConfig: env => ({port: Number(env.SERVER_PORT), token: 't'})},
    space: {terminalSpace: async (config, args) => { seen.push([config, args]); return 0 }},
  }
  assert.equal(await main(['--home', home, 'space', 'create', 'https://hub.example'], {environment: {}, load: async name => modules[name]}), 0)
  assert.deepEqual(seen, [[{port: 19876, token: 't'}, ['create', 'https://hub.example']]])
})

test('service lifecycle commands drive the platform manager', async () => {
  const home = scratch()
  writeFileSync(join(home, 'server.env'), '', {mode: 0o600})
  writeFileSync(join(home, 'token'), 'x')
  const calls = []
  let installed = false
  const manager = {
    kind: 'fake', file: '/units/fake',
    installed: () => installed, install: () => { calls.push('install'); installed = true; return true },
    start: () => { calls.push('start'); return true }, stop: () => { calls.push('stop'); return false },
    restart: () => true, uninstall: () => { installed = false; return true },
    state: () => ({running: true, pid: 42}), logs: ({follow}) => { calls.push(['logs', follow]); return 0 },
  }
  const out = collect()
  const options = {environment: {}, ...out, createService: async () => manager, probe: async () => true}
  assert.equal(await main(['--home', home, 'gateway', 'start'], options), 2)
  assert.equal(await main(['--home', home, 'gateway', 'install'], options), 0)
  assert.equal(await main(['--home', home, 'gateway', 'start'], options), 0)
  assert.equal(await main(['--home', home, 'gateway', 'stop'], options), 1)
  assert.equal(await main(['--home', home, 'logs', '-f'], options), 0)
  assert.equal(await main(['--home', home, 'gateway', 'status'], options), 0)
  assert.deepEqual(calls, ['install', 'start', 'stop', ['logs', true]])
  assert.match(out.text(), /运行中（pid 42）/u)
  assert.match(out.text(), /127\.0\.0\.1:19876 可连接/u)
})

test('launchd and systemd units run the gateway from this home and quote safely', () => {
  const input = {node: '/n/node', bin: '/p/bin/nearside.mjs', home: '/h/a&b "c"', path: '/usr/bin:$X%'}
  const plist = launchdPlist(input)
  assert.match(plist, /<string>\/h\/a&amp;b "c"<\/string>/u)
  assert.match(plist, /<string>gateway<\/string>\s*<string>run<\/string>/u)
  assert.match(plist, /\/h\/a&amp;b "c"\/logs\/gateway\.log/u)
  const unit = systemdUnit(input)
  assert.match(unit, /^ExecStart="\/n\/node" "\/p\/bin\/nearside\.mjs" "--home" "\/h\/a&b \\"c\\"" "gateway" "run"$/mu)
  assert.match(unit, /^Environment="PATH=\/usr\/bin:\$\$X%%"$/mu)
})

test('launchd manager bootstraps, reports pid and boots out', () => {
  const userHome = scratch()
  const commands = []
  let loaded = false
  const run = (command, args) => {
    commands.push([command, ...args].join(' '))
    if (args[0] === 'print') return loaded ? {status: 0, stdout: '\tstate = running\n\tpid = 7\n'} : {status: 113, stdout: ''}
    if (args[0] === 'bootstrap') loaded = true
    if (args[0] === 'bootout') loaded = false
    return {status: 0, stdout: ''}
  }
  const manager = createService({platform: 'darwin', home: join(userHome, 'h'), bin: '/b', userHome, uid: 501, run})
  assert.equal(manager.install(), true)
  assert.ok(readFileSync(manager.file, 'utf8').includes('<string>nearside.gateway</string>'))
  assert.deepEqual(manager.state(), {running: true, pid: 7})
  assert.equal(manager.stop(), true)
  assert.ok(commands.includes(`launchctl bootstrap gui/501 ${manager.file}`))
  assert.ok(commands.includes('launchctl bootout gui/501/nearside.gateway'))
  assert.equal(createService({platform: 'win32'}), undefined)
})

test('doctor names each problem with its fix', async () => {
  const home = scratch()
  chmodSync(home, 0o700)
  writeFileSync(join(home, 'server.env'), '', {mode: 0o644})
  const out = collect()
  const code = await doctor({home, environment: {PIPELINE_MODE: 'cascaded', SERVER_PORT: '1'}, target: 'darwin-arm64', write: out.write,
    service: {kind: 'launchd', installed: () => false}, probe: async () => false, nodeVersion: '22.14.0',
    loadConfig: () => ({port: 1})})
  assert.equal(code, 1)
  assert.match(out.text(), /✓ Node\.js 22\.14\.0/u)
  assert.match(out.text(), /chmod 600/u)
  assert.match(out.text(), /缺少 DOUBAO_BIGMODEL_API_KEY、DEEPSEEK_API_KEY/u)
  assert.match(out.text(), /nearside gateway install/u)
  assert.deepEqual(missingKeys({PIPELINE_MODE: 'cascaded', CASCADE_LLM_PROVIDER: 'ark', DOUBAO_BIGMODEL_API_KEY: 'x'}), [])
  assert.equal(missingKeys({PIPELINE_MODE: 'integrated', INTEGRATED_PROVIDER: 'openai'}), undefined)
})

/** Answers one line per prompt; every prompt is one chunk ending in '：' or '] '. */
function scripted(lines) {
  const input = new PassThrough()
  const output = new PassThrough()
  let text = ''
  const queue = [...lines]
  output.on('data', bytes => {
    const chunk = String(bytes)
    text += chunk
    if (/(：|\] )$/u.test(chunk) && queue.length) { const line = queue.shift(); setImmediate(() => input.write(`${line}\n`)) }
  })
  return {input, output, text: () => text}
}

test('onboard writes a private configuration, installs the service and adds a phone', async () => {
  const root = scratch()
  const home = join(root, 'home')
  const io = scripted(['2', 'volc-key', 'ds-key', '', '', 'y', 'y'])
  const events = []
  const code = await onboard({home, environment: {}, ...io, legacyEnvPath: join(root, 'missing.env'),
    service: {install: () => events.push('install') > 0, start: () => events.push('start') > 0},
    ensureToken: env => events.push(['token', env.SERVER_TOKEN_FILE]),
    waitForPort: async port => events.push(['wait', port]) > 0,
    space: async (_env, args) => { events.push(args); return 0 }})
  assert.equal(code, 0, io.text())
  const text = readFileSync(join(home, 'server.env'), 'utf8')
  assert.match(text, /PIPELINE_MODE=cascaded/u)
  assert.match(text, /DOUBAO_BIGMODEL_API_KEY=volc-key/u)
  assert.match(text, /SERVER_PORT=19876/u)
  assert.doesNotMatch(text, /TAVILY/u)
  assert.equal(statSync(join(home, 'server.env')).mode & 0o777, 0o600)
  assert.deepEqual(events, [['token', join(home, 'token')], 'install', 'start', ['wait', '19876'], ['create'], ['invite']])
  assert.doesNotMatch(io.text(), /volc-key/u)
})

test('onboard imports a legacy configuration and keeps its values', async () => {
  const root = scratch()
  const legacy = join(root, 'old.env')
  writeFileSync(legacy, '# old\nSERVER_PORT=19999\nSERVER_TOKEN_FILE=/old/token\nDASHSCOPE_API_KEY=old-key-12345\n', {mode: 0o600})
  const home = join(root, 'home')
  mkdirSync(home)
  const io = scripted(['y', '1', '', '', '', 'n'])
  const code = await onboard({home, environment: {}, ...io, legacyEnvPath: legacy,
    service: {}, ensureToken: () => {}, waitForPort: async () => true, space: async () => 0})
  assert.equal(code, 0, io.text())
  const text = readFileSync(join(home, 'server.env'), 'utf8')
  assert.match(text, /^# old\nSERVER_PORT=19999\nSERVER_TOKEN_FILE=\/old\/token\nDASHSCOPE_API_KEY=old-key-12345\n/u)
  assert.match(text, /PIPELINE_MODE=integrated/u)
  assert.match(io.text(), /已设置 old…2345/u)
})

test('onboard cancelled before writing leaves no configuration', async () => {
  const home = join(scratch(), 'home')
  const io = scripted([])
  setTimeout(() => io.input.end(), 50)
  const code = await onboard({home, environment: {}, ...io, legacyEnvPath: undefined, service: undefined,
    ensureToken: () => {}, waitForPort: async () => true, space: async () => 0})
  assert.equal(code, 130)
  assert.throws(() => statSync(join(home, 'server.env')))
})

test('CLI failures do not expose private file paths', () => {
  const privatePath = fileURLToPath(new URL('..', import.meta.url))
  const home = scratch()
  const result = spawnSync(process.execPath, [fileURLToPath(new URL('../bin/nearside.mjs', import.meta.url)), '--home', home, 'space', 'status'],
    {encoding: 'utf8', env: {PATH: process.env.PATH, HOME: home}})
  assert.equal(result.status, 2)
  assert.ok(!result.stderr.includes(privatePath))
})
