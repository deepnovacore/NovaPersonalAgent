import assert from 'node:assert/strict'
import {test} from 'node:test'
import {spawnSync} from 'node:child_process'
import {mkdtempSync, readFileSync, statSync, symlinkSync, writeFileSync, mkdirSync, chmodSync, utimesSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PassThrough} from 'node:stream'
import {fileURLToPath} from 'node:url'
import {main, parse} from '../src/command.mjs'
import {parseEnv} from 'node:util'
import {composeEnvironment, derivedDefaults, ensureHome, languageOf, missingKeys, resolveHome, updateEnvText, userHome, writeEnvText} from '../src/home.mjs'
import {readdirSync} from 'node:fs'
import {userInfo} from 'node:os'
import {createService, defaultRun, launchdPlist, serviceNames, systemdUnit} from '../src/service.mjs'
import {doctor} from '../src/doctor.mjs'
import {onboard} from '../src/onboard.mjs'

// The server runs on Linux and macOS only (it refuses Windows, tested below); these tests use the host's own file
// modes, paths and signals, so on Windows they would test nothing the server does.
const posixOnly = {skip: process.platform === 'win32' && 'the server runs on Linux and macOS'}

const scratch = () => mkdtempSync(join(tmpdir(), 'nearside-server-cli-'))
// The desktop app's language is read from HOME: never this machine's own.
const REAL_HOME = process.env.HOME
process.env.HOME = scratch()
delete process.env.XDG_CONFIG_HOME
const ZH = {LANG: 'zh_CN.UTF-8'}
const HAN = /\p{Script=Han}/u
/** A desktop app profile under `userHome` with this language. */
function desktopApp(userHome, language, {profile = 'Nova Personal Agent', platform = process.platform} = {}) {
  const dir = join(userHome, platform === 'darwin' ? 'Library/Application Support' : '.config', profile)
  mkdirSync(dir, {recursive: true})
  writeFileSync(join(dir, 'ambient-orb-settings.json'), typeof language === 'string' ? JSON.stringify({language}) : '{broken')
  return join(dir, 'ambient-orb-settings.json')
}
const collect = () => { const lines = []; return {write: text => lines.push(text), text: () => lines.join('')} }

test('help and malformed arguments never load the runtime', async () => {
  for (const [args, code] of [[[], 0], [['--help'], 0], [['bad'], 2], [['gateway'], 2], [['gateway', 'run', 'x'], 2],
    [['start'], 2], [['space'], 2], [['space', 'remove'], 2], [['space', 'constructor'], 2], [['config', 'set', 'A'], 2],
    [['--home'], 2], [['toString'], 2], [['logs', '-x'], 2]]) {
    const out = collect()
    assert.equal(await main(args, {...out, environment: {HOME: scratch()}, load: () => assert.fail('runtime loaded'),
      createService: () => assert.fail('service created')}), code, args.join(' '))
    assert.match(out.text(), /Usage: nearside-server/u)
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

test('every value written to server.env reads back unchanged through util.parseEnv', () => {
  const values = ['', 'plain', 'two words', "it's", 'say "hi"', `both ' and "`, `all ' " and \``.slice(0, -1) + "x", ' padded ', '#hash', 'a\\nb',
    `a\\nb'`, '$HOME', 'tab\there', 'ünï ☃', 'k=v', 'trailing\\']
  for (const value of values) assert.equal(parseEnv(updateEnvText('', {K: value})).K, value, JSON.stringify(value))
  for (const value of ['a\nb', 'a\rb', 'a\0b', `' " \``, "one'`two\\nend"]) assert.throws(() => updateEnvText('', {K: value}), {code: 'ERR_ENV_VALUE'}, JSON.stringify(value))
})

test('changing a key removes every duplicate, including a multi-line quoted one', () => {
  const text = "A=1\nB='x\ny'\n# keep\nA=2\nB=3\nC=4\n"
  assert.equal(updateEnvText(text, {A: '9', B: undefined}), 'A=9\n# keep\nC=4\n')
  assert.deepEqual({...parseEnv(updateEnvText(text, {B: 'new'}))}, {A: '2', B: 'new', C: '4'})
  assert.equal(updateEnvText('A=1\r\nB=2\r\nA=3\r\n', {A: undefined}), 'B=2\n', 'CRLF lines match too')
  // parseEnv reads an unclosed quote as one line, so the edit must not swallow what follows.
  assert.equal(updateEnvText("NOTE='unfinished\nSERVER_PORT=19876\n", {NOTE: undefined}), 'SERVER_PORT=19876\n')
  // ...and a quote written later must not close it.
  assert.deepEqual({...parseEnv(updateEnvText("NOTE='unfinished\nSERVER_PORT=19876\n", {NAME: 'two words'}))},
    {NOTE: "'unfinished", SERVER_PORT: '19876', NAME: 'two words'})
  assert.equal(updateEnvText('A=a\u2028b\nB=1\n', {A: undefined}), 'B=1\n', 'U+2028 inside a value')
  // A value that starts with U+2028 is unquoted to parseEnv, so it does not swallow the lines after it.
  const leading = "NOTE=\u2028'x\nSERVER_PORT=1\nNAME='two words'\n"
  assert.deepEqual({...parseEnv(updateEnvText(leading, {SERVER_PORT: undefined}))}, {NOTE: "\u2028'x", NAME: 'two words'})
  // An unclosed entry keeps the exact value parseEnv read, trailing blank included.
  const open = "NOTE='abc \nB=1\n"
  assert.equal({...parseEnv(updateEnvText(open, {B: '2'}))}.NOTE, {...parseEnv(open)}.NOTE)
  // Whatever the line editor gets wrong is caught by reading the result back (cases from review):
  // either the edit reads back exactly as intended, or the file cannot be rewritten safely and the edit is refused.
  for (const [text, changes, saved] of [["NEARSIDE_SENTINEL='abc\nB=2\n", {B: undefined}, true], ["A='abc  \n\n", {B: '2'}, true],
    ["NOTE='unfinished\nSERVER_PORT=1\n", {NAME: 'two words'}, true],
    ['export\tA=keep\nA=real\n', {A: 'new'}, false], ["OTHER.NAME='start\nA=keep\nend'\nA=real\n", {A: 'new'}, false],
    ["A=\r'start\nB=1\nend'\nB=2\n", {B: 'new'}, false]]) {
    if (!saved) { assert.throws(() => updateEnvText(text, changes), {name: 'ServerConfigurationError'}, JSON.stringify(text)); continue }
    const expected = {...parseEnv(text)}
    for (const [key, value] of Object.entries(changes)) { if (value === undefined) delete expected[key]; else expected[key] = value }
    assert.deepEqual({...parseEnv(updateEnvText(text, changes))}, expected, JSON.stringify(text))
  }
  // Never silently dropped: where parseEnv cannot hold a key named __proto__ (Node 22 returns a plain object), the edit is refused.
  if (Object.hasOwn(parseEnv('__proto__=x'), '__proto__')) assert.equal(parseEnv(updateEnvText('', {['__proto__']: 'x'}))['__proto__'], 'x', 'never silently dropped')
  else assert.throws(() => updateEnvText('', {['__proto__']: 'x'}), {name: 'ServerConfigurationError'})
  const huge = `A="\n${'x\n'.repeat(200000)}"\n`
  assert.equal(updateEnvText(huge, {B: '1'}), `${huge}B=1\n`, 'a huge multi-line value does not overflow')
  // One that cannot be requoted (quotes plus a literal \n) stops the edit instead of losing what follows.
  assert.throws(() => updateEnvText("NOTE='a`\\n\nSERVER_PORT=1\n", {NAME: 'two words'}), {name: 'ServerConfigurationError', message: /fix it by hand/u, zh: /手工修正/u})
})

test('an empty HOME falls back to the account home instead of the current directory', t => {
  const scratchHome = process.env.HOME
  process.env.HOME = REAL_HOME
  t.after(() => { process.env.HOME = scratchHome })
  assert.equal(userHome({HOME: ''}), userInfo().homedir)
  assert.equal(resolveHome(undefined, {HOME: ''}), join(userInfo().homedir, '.nearside-server'))
})

test('an empty SERVER_PORT in server.env falls back to the default port', () => {
  const home = scratch()
  writeFileSync(join(home, 'server.env'), 'SERVER_PORT=\nEMPTY=\n')
  const env = composeEnvironment(home, {})
  assert.equal(env.SERVER_PORT, '19876')
  assert.equal(env.EMPTY, '')
})

test('server.env is written through a fresh private temporary file and leaves none behind', posixOnly, () => {
  const home = scratch(), path = join(home, 'server.env')
  writeEnvText(path, 'A=1\n'); writeEnvText(path, 'A=2\n')
  assert.equal(readFileSync(path, 'utf8'), 'A=2\n')
  assert.equal(statSync(path).mode & 0o777, 0o600)
  assert.deepEqual(readdirSync(home), ['server.env'])
})

test('an empty NEARSIDE_SERVER_HOME counts as unset', posixOnly, () => {
  assert.equal(resolveHome(undefined, {HOME: '/u', NEARSIDE_SERVER_HOME: ''}), '/u/.nearside-server')
  assert.equal(resolveHome(undefined, {HOME: '/u', NEARSIDE_SERVER_HOME: '/x'}), '/x')
  assert.equal(resolveHome('/x/', {}), '/x', 'a trailing slash is dropped, so a symlinked home is not followed')
})

test('the home, data and logs directories end up private even when they already existed', posixOnly, () => {
  const home = scratch()
  mkdirSync(join(home, 'data'), {mode: 0o755}); chmodSync(join(home, 'data'), 0o755)
  mkdirSync(join(home, 'logs'), {mode: 0o755}); chmodSync(join(home, 'logs'), 0o755)
  ensureHome(home)
  for (const path of [home, join(home, 'data'), join(home, 'logs')]) assert.equal(statSync(path).mode & 0o777, 0o700, path)
  const shared = scratch(), linked = scratch()
  chmodSync(shared, 0o755)
  symlinkSync(shared, join(linked, 'data'))
  ensureHome(linked)
  assert.equal(statSync(shared).mode & 0o777, 0o755, 'a symlinked data directory keeps its own permissions')
})

test('config set/get/list/unset with secrets masked and a private file', posixOnly, async () => {
  const home = join(scratch(), 'home')
  const options = {environment: {...ZH}, write: () => {}}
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
  assert.equal(await main(['--home', home, 'config', 'set', 'NOTE', 'two\nlines'], options), 2)
  assert.doesNotMatch(readFileSync(join(home, 'server.env'), 'utf8'), /NOTE/u)
  writeFileSync(join(home, 'server.env'), "NOTE='a`\\n\nSERVER_PORT=1\n", {mode: 0o600})
  const refused = collect()
  assert.equal(await main(['--home', home, 'config', 'set', 'NAME', 'two words'], {...options, ...refused}), 2)
  assert.match(refused.text(), /手工修正/u)
  assert.equal(readFileSync(join(home, 'server.env'), 'utf8'), "NOTE='a`\\n\nSERVER_PORT=1\n")
})

test('gateway run needs onboarding first, then reuses the runtime entry with a home-derived environment', posixOnly, async () => {
  const home = scratch()
  const out = collect()
  const options = {environment: {...ZH}, ...out, platform: 'darwin', arch: 'arm64'}
  assert.equal(await main(['--home', home, 'gateway', 'run'], {...options, load: () => assert.fail('loaded')}), 2)
  assert.match(out.text(), /nearside-server onboard/u)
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

test('service lifecycle commands drive the platform manager', posixOnly, async () => {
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
  const options = {environment: {...ZH}, ...out, createService: async () => manager, probe: async () => true}
  assert.equal(await main(['--home', home, 'gateway', 'start'], options), 2)
  assert.equal(await main(['--home', home, 'gateway', 'install'], options), 0)
  assert.equal(await main(['--home', home, 'gateway', 'start'], options), 0)
  assert.equal(await main(['--home', home, 'gateway', 'stop'], options), 1)
  assert.equal(await main(['--home', home, 'logs', '-f'], options), 0)
  assert.equal(await main(['--home', home, 'gateway', 'status'], options), 0)
  assert.deepEqual(calls, ['install', 'start', 'stop', ['logs', true]])
  assert.equal(await main(['--home', home, 'gateway', 'install'], {...options, platform: 'linux', arch: 'arm64'}), 2)
  assert.equal(calls.filter(call => call === 'install').length, 1, 'no install on an unsupported architecture')
  assert.match(out.text(), /运行中（pid 42）/u)
  assert.match(out.text(), /127\.0\.0\.1:19876 可连接/u)
})

test('launchd and systemd units run the gateway from this home and quote safely', posixOnly, () => {
  const input = {node: '/n/node', bin: '/p/bin/nearside-server.mjs', home: '/h/a&b "c"$d', path: '/usr/bin:$X%'}
  const plist = launchdPlist(input)
  assert.match(plist, /<string>\/h\/a&amp;b "c"\$d<\/string>/u)
  assert.match(plist, /<string>gateway<\/string>\s*<string>run<\/string>/u)
  assert.match(plist, /\/h\/a&amp;b "c"\$d\/logs\/gateway\.log/u)
  const unit = systemdUnit(input)
  assert.match(unit, /^ExecStart="\/n\/node" "\/p\/bin\/nearside-server\.mjs" "--home" "\/h\/a&b \\"c\\"\$\$d" "gateway" "run"$/mu)
  // Environment= does not expand `$`, only `%` specifiers.
  assert.match(unit, /^Environment="PATH=\/usr\/bin:\$X%%"$/mu)
  for (const bad of ['/h/a\nExecStartPre=/bin/sh', '/h/a\rb', '/h/\u0001', '/h/\u007f']) {
    assert.throws(() => systemdUnit({...input, home: bad}), {code: 'ERR_UNIT_VALUE'}, JSON.stringify(bad))
  }
  assert.throws(() => systemdUnit({...input, path: '/bin\n[Install]'}), {code: 'ERR_UNIT_VALUE'})
})

test('each home gets its own service names; the default home keeps the plain ones', () => {
  assert.deepEqual(serviceNames('/u/.nearside-server', '/u'), {label: 'nearside-server.gateway', unit: 'nearside-server-gateway.service'})
  const a = serviceNames('/u/a', '/u'), b = serviceNames('/u/b', '/u')
  assert.match(a.label, /^nearside-server\.gateway\.[0-9a-f]{8}$/u)
  assert.match(a.unit, /^nearside-server-gateway-[0-9a-f]{8}\.service$/u)
  assert.notEqual(a.label, b.label)
  assert.equal(a.unit.slice(24, 32), a.label.slice(24))
})

test('systemd manager restarts on install so a re-run picks up new configuration, and refuses unsafe paths', () => {
  const userHome = scratch()
  const commands = []
  const run = (command, args) => { commands.push([command, ...args].join(' ')); return {status: 0, stdout: ''} }
  const manager = createService({platform: 'linux', home: join(userHome, '.nearside-server'), bin: '/b', node: '/n', path: '/bin', userHome, run})
  assert.equal(manager.install(), true)
  assert.deepEqual(commands, ['systemctl --user daemon-reload', 'systemctl --user enable nearside-server-gateway.service',
    'systemctl --user restart nearside-server-gateway.service'])
  const unsafe = createService({platform: 'linux', home: join(userHome, 'x\ny'), bin: '/b', node: '/n', path: '/bin', userHome, run})
  commands.length = 0
  assert.equal(unsafe.install(), false)
  assert.deepEqual(commands, [])
})

test('Ctrl+C while following logs counts as success', posixOnly, () => {
  assert.equal(defaultRun('sh', ['-c', 'kill -INT $$'], {inherit: true}).status, 0)
  assert.equal(defaultRun('sh', ['-c', 'kill -TERM $$'], {inherit: true}).status, 1)
  assert.equal(process.listenerCount('SIGINT'), 0)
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
  const manager = createService({platform: 'darwin', home: join(userHome, '.nearside-server'), bin: '/b', userHome, uid: 501, run})
  assert.equal(manager.install(), true)
  assert.ok(readFileSync(manager.file, 'utf8').includes('<string>nearside-server.gateway</string>'))
  assert.deepEqual(manager.state(), {running: true, pid: 7})
  assert.equal(manager.stop(), true)
  assert.ok(commands.includes(`launchctl bootstrap gui/501 ${manager.file}`))
  assert.ok(commands.includes('launchctl bootout gui/501/nearside-server.gateway'))
  assert.equal(createService({platform: 'win32'}), undefined)
})

test('launchd install waits for an asynchronous bootout and retries a bootstrap that races it', () => {
  const userHome = scratch()
  const commands = [], sleeps = []
  let lingering = 0, loaded = true, failures = [5, 37]
  const run = (command, args) => {
    commands.push(args[0])
    if (args[0] === 'print') { if (!loaded && lingering > 0) { lingering--; return {status: 0, stdout: ''} } return {status: loaded ? 0 : 113, stdout: ''} }
    if (args[0] === 'bootout') { loaded = false; lingering = 3 }
    if (args[0] === 'bootstrap') { const status = failures.shift(); if (status) return {status, stdout: ''}; loaded = true }
    return {status: 0, stdout: ''}
  }
  const manager = createService({platform: 'darwin', home: join(userHome, '.nearside-server'), bin: '/b', userHome, uid: 501, run, sleep: ms => sleeps.push(ms)})
  assert.equal(manager.install(), true)
  // Still listed right after bootout: install polls instead of skipping bootstrap because the old job looks loaded.
  assert.deepEqual(commands, ['print', 'bootout', 'print', 'print', 'print', 'print', 'bootstrap', 'bootstrap', 'bootstrap'])
  assert.deepEqual(sleeps, [100, 100, 100, 500, 500])
  failures = [5, 5, 5]
  loaded = false
  assert.equal(manager.install(), false, 'gives up after two retries')
  failures = [1]
  assert.equal(manager.install(), false, 'other errors are not retried')
})

test('launchd logs explain a missing log instead of failing in tail', () => {
  const userHome = scratch()
  const manager = createService({platform: 'darwin', home: join(userHome, '.nearside-server'), bin: '/b', userHome, run: () => assert.fail('tail ran'), t: zh => zh})
  const writes = [], write = process.stdout.write
  process.stdout.write = text => { writes.push(String(text)); return true }
  try { assert.equal(manager.logs({follow: true}), 0) } finally { process.stdout.write = write }
  assert.match(writes.join(''), /还没有日志/u)
})

test('doctor names each problem with its fix', async () => {
  const home = scratch()
  chmodSync(home, 0o700)
  writeFileSync(join(home, 'server.env'), '', {mode: 0o644})
  const out = collect()
  const code = await doctor({home, environment: {...ZH, PIPELINE_MODE: 'cascaded', SERVER_PORT: '1'}, target: 'darwin-arm64', write: out.write,
    service: {kind: 'launchd', installed: () => false}, probe: async () => false, nodeVersion: '22.14.0',
    loadConfig: () => ({port: 1})})
  assert.equal(code, 1)
  assert.match(out.text(), /✓ Node\.js 22\.14\.0/u)
  assert.match(out.text(), /chmod 600/u)
  assert.match(out.text(), /缺少 DOUBAO_BIGMODEL_API_KEY、DEEPSEEK_API_KEY/u)
  assert.match(out.text(), /nearside-server gateway install/u)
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
    if (/(：|: |\] )$/u.test(chunk) && queue.length) { const line = queue.shift(); setImmediate(() => input.write(`${line}\n`)) }
  })
  return {input, output, text: () => text}
}

test('onboard writes a private configuration, installs the service and adds a phone', posixOnly, async () => {
  const root = scratch()
  const home = join(root, 'home')
  const io = scripted(['2', 'volc-key', 'ds-key', '', '', 'y', 'y', 'https://hub.example'])
  const events = []
  const code = await onboard({home, environment: {...ZH}, ...io, legacyEnvPath: join(root, 'missing.env'),
    service: {install: () => events.push('install') > 0, start: () => assert.fail('install already (re)starts')},
    // Asynchronous like the real one: the service must not be installed before the token exists.
    ensureToken: async env => { await new Promise(resolve => setTimeout(resolve, 20)); events.push(['token', env.SERVER_TOKEN_FILE]) },
    waitForPort: async port => events.push(['wait', port]) > 0,
    space: async (_env, args) => { events.push(args); return 0 }})
  assert.equal(code, 0, io.text())
  const text = readFileSync(join(home, 'server.env'), 'utf8')
  assert.match(text, /PIPELINE_MODE=cascaded/u)
  assert.match(text, /DOUBAO_BIGMODEL_API_KEY=volc-key/u)
  assert.match(text, /SERVER_PORT=19876/u)
  assert.doesNotMatch(text, /TAVILY/u)
  assert.equal(statSync(join(home, 'server.env')).mode & 0o777, 0o600)
  assert.deepEqual(events, [['token', join(home, 'token')], 'install', ['wait', '19876'], ['create', 'https://hub.example'], ['invite']])
  assert.doesNotMatch(io.text(), /volc-key/u)
})

test('onboard stops before the service when creating the token fails', async () => {
  const home = join(scratch(), 'home')
  const io = scripted(['1', 'key', '', '', 'y'])
  await assert.rejects(onboard({home, environment: {}, ...io, legacyEnvPath: undefined,
    service: {install: () => assert.fail('installed without a token')}, ensureToken: async () => { throw new Error('token_failed') },
    waitForPort: async () => true, space: async () => 0}), /token_failed/u)
})

test('onboard uses NOVA_HUB_URL when set, and without one skips sync on an empty answer', async () => {
  const base = {environment: {...ZH}, legacyEnvPath: undefined, service: {install: () => true}, ensureToken: () => {}, waitForPort: async () => true}
  const seen = []
  const space = async (_env, args) => { seen.push(args); return 0 }
  let io = scripted(['1', 'key', '', '', 'y', 'y'])
  assert.equal(await onboard({...base, home: join(scratch(), 'home'), environment: {...ZH, NOVA_HUB_URL: 'https://set.example'}, ...io, space}), 0, io.text())
  assert.deepEqual(seen, [['create', 'https://set.example'], ['invite']])
  io = scripted(['1', 'key', '', '', 'y', 'y', ''])
  assert.equal(await onboard({...base, home: join(scratch(), 'home'), ...io, space: () => assert.fail('space without a hub')}), 0, io.text())
  assert.match(io.text(), /已跳过/u)
})

test('onboard refuses a terminal whose output is redirected, so API keys are never echoed', async () => {
  const home = join(scratch(), 'home')
  const input = Object.assign(new PassThrough(), {isTTY: true})
  const output = collect()
  const code = await onboard({home, environment: {...ZH}, input, output: {write: output.write, isTTY: false}, legacyEnvPath: undefined,
    service: undefined, ensureToken: () => assert.fail('token'), waitForPort: async () => true, space: async () => 0})
  assert.equal(code, 2)
  assert.match(output.text(), /交互终端/u)
  assert.throws(() => statSync(join(home, 'server.env')))
})

test('onboard asks again for a key that server.env cannot hold', async () => {
  const home = join(scratch(), 'home')
  const io = scripted(['1', `a'b"c\`d`, 'good-key', '', '', 'n'])
  assert.equal(await onboard({home, environment: {...ZH}, ...io, legacyEnvPath: undefined, service: {install: () => true},
    ensureToken: () => {}, waitForPort: async () => true, space: async () => 0}), 0, io.text())
  assert.match(io.text(), /无法写入/u)
  assert.match(readFileSync(join(home, 'server.env'), 'utf8'), /DASHSCOPE_API_KEY=good-key/u)
})

test('onboard imports a legacy configuration and keeps its values', async () => {
  const root = scratch()
  const legacy = join(root, 'old.env')
  writeFileSync(legacy, '# old\nSERVER_PORT=19999\nSERVER_TOKEN_FILE=/old/token\nDASHSCOPE_API_KEY=old-key-12345\n', {mode: 0o600})
  const home = join(root, 'home')
  mkdirSync(home)
  const io = scripted(['y', '1', '', '', '', 'n'])
  const code = await onboard({home, environment: {...ZH}, ...io, legacyEnvPath: legacy,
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
  const code = await onboard({home, environment: {...ZH}, ...io, legacyEnvPath: undefined, service: undefined,
    ensureToken: () => {}, waitForPort: async () => true, space: async () => 0})
  assert.equal(code, 130)
  assert.throws(() => statSync(join(home, 'server.env')))
})

test('CLI failures do not expose private file paths', () => {
  const privatePath = fileURLToPath(new URL('..', import.meta.url))
  const home = scratch()
  const result = spawnSync(process.execPath, [fileURLToPath(new URL('../bin/nearside-server.mjs', import.meta.url)), '--home', home, 'space', 'status'],
    {encoding: 'utf8', env: {PATH: process.env.PATH, HOME: home}})
  assert.equal(result.status, 2)
  assert.ok(!result.stderr.includes(privatePath))
})

test('shared host: runtime default data paths, handoff.env between process env and server.env', () => {
  const home = scratch()
  writeFileSync(join(home, 'server.env'), 'NEARSIDE_SHARED_HOST=1\nDEEPSEEK_API_KEY=file\nPROMPT_LANGUAGE=en\n')
  writeFileSync(join(home, 'handoff.env'), 'DEEPSEEK_API_KEY=handoff\nPIPELINE_MODE=cascaded\nDASHSCOPE_API_KEY=\n')
  writeFileSync(join(home, 'server.env'), 'NEARSIDE_SHARED_HOST=1\nDEEPSEEK_API_KEY=file\nPROMPT_LANGUAGE=en\nDASHSCOPE_API_KEY=file\n')
  const env = composeEnvironment(home, {PIPELINE_MODE: 'integrated'})
  assert.equal(env.DEEPSEEK_API_KEY, 'handoff')
  assert.equal(env.PIPELINE_MODE, 'integrated')
  assert.equal(env.PROMPT_LANGUAGE, 'en')
  assert.equal(env.SERVER_TOKEN_FILE, join(home, 'token'))
  // Cleared on the desktop on purpose: server.env must not bring it back.
  assert.equal(env.DASHSCOPE_API_KEY, '')
  assert.equal(env.NEARSIDE_HANDOFF_FILE, join(home, 'handoff.env'))
  for (const key of ['MEMORY_PATH', 'BLACKBOARD_PATH', 'MEMORY_LEDGER_PATH', 'KNOWLEDGE_PATH', 'CAPABILITIES_CONFIG', 'CODEX_PROJECT_STATE_ROOT']) assert.equal(env[key], undefined, key)
  // Without shared mode handoff.env is ignored.
  const plain = scratch()
  writeFileSync(join(plain, 'server.env'), 'DEEPSEEK_API_KEY=file\n')
  writeFileSync(join(plain, 'handoff.env'), 'DEEPSEEK_API_KEY=handoff\n')
  assert.equal(composeEnvironment(plain, {}).DEEPSEEK_API_KEY, 'file')
})

test('shared host service keeps the process alive and gives the drain time', () => {
  const input = {node: '/n', bin: '/b', home: '/h', path: '/bin'}
  assert.match(launchdPlist({...input, shared: true}), /<key>KeepAlive<\/key>\n {2}<true\/>\n {2}<key>ExitTimeOut<\/key>\n {2}<integer>45<\/integer>/u)
  assert.match(launchdPlist(input), /<key>SuccessfulExit<\/key>/u)
  assert.match(systemdUnit({...input, shared: true}), /Restart=always\nRestartSec=5\nTimeoutStopSec=45\n/u)
  assert.match(systemdUnit(input), /Restart=on-failure\nRestartSec=5\n\n/u)
})

test('language: PROMPT_LANGUAGE, then the desktop app, then the system locale', () => {
  const user = scratch(), home = join(user, '.nearside-server')
  const at = environment => languageOf(home, {HOME: user, ...environment})
  assert.equal(at({}), 'en')
  assert.equal(at({LANG: 'C'}), 'en')
  assert.equal(at({LANG: 'zh_CN.UTF-8'}), 'zh-CN')
  assert.equal(at({LANG: 'zh_CN.UTF-8', LC_ALL: 'en_US.UTF-8'}), 'en')
  assert.equal(at({LC_MESSAGES: 'zh_TW.UTF-8', LANG: 'en_US.UTF-8'}), 'zh-CN')
  const file = desktopApp(user, undefined)
  assert.equal(at({LANG: 'zh_CN.UTF-8'}), 'zh-CN', 'a broken settings file is ignored')
  writeFileSync(file, '{"language":"en"}')
  assert.equal(at({LANG: 'zh_CN.UTF-8'}), 'en')
  // The profile written last is the one in use.
  const older = desktopApp(user, 'zh-CN', {profile: '@nova-audio-agent/ambient-orb'})
  utimesSync(older, new Date(0), new Date(0))
  assert.equal(at({}), 'en')
  utimesSync(older, new Date(Date.now() + 60_000), new Date(Date.now() + 60_000))
  assert.equal(at({}), 'zh-CN')
  ensureHome(home)
  writeFileSync(join(home, 'server.env'), 'PROMPT_LANGUAGE=en\n')
  assert.equal(at({}), 'en', 'server.env wins over the app')
  assert.equal(at({PROMPT_LANGUAGE: 'zh-CN'}), 'zh-CN', 'the process environment wins over server.env')
})

test('the gateway follows the desktop app unless a language is set', () => {
  const user = scratch(), home = scratch()
  assert.equal(composeEnvironment(home, {HOME: user, LANG: 'zh_CN.UTF-8'}).PROMPT_LANGUAGE, undefined)
  desktopApp(user, 'en')
  assert.equal(composeEnvironment(home, {HOME: user}).PROMPT_LANGUAGE, 'en')
  desktopApp(user, 'en', {platform: 'linux'})
  assert.equal(composeEnvironment(home, {HOME: user}, {platform: 'linux'}).PROMPT_LANGUAGE, 'en')
  writeFileSync(join(home, 'server.env'), 'PROMPT_LANGUAGE=zh-CN\n')
  assert.equal(composeEnvironment(home, {HOME: user}).PROMPT_LANGUAGE, 'zh-CN')
})

test('an English system sees no Chinese', async () => {
  const user = scratch(), home = join(user, '.nearside-server')
  const environment = () => ({HOME: user, LANG: 'en_US.UTF-8'})
  const out = collect()
  const manager = {kind: 'fake', file: '/units/fake', installed: () => true, state: () => ({running: true, pid: 1}),
    start: () => true, stop: () => false, restart: () => true, uninstall: () => true, install: () => true}
  const options = () => ({environment: environment(), ...out, platform: 'darwin', arch: 'arm64', createService: async () => manager, probe: async () => false,
    load: async () => ({loadServerConfig: () => ({port: 1}), initializeServerToken: path => writeFileSync(path, 'x'), runServerEntry: async () => 0})})
  for (const args of [['--help'], ['bad'], ['config', 'set', 'bad-key', 'x'], ['config', 'set', 'A', 'b'], ['config', 'unset', 'A'],
    ['gateway', 'run'], ['gateway', 'install'], ['gateway', 'status'], ['gateway', 'start'], ['gateway', 'stop'], ['doctor']]) {
    await main(args, options())
  }
  assert.match(out.text(), /Usage: nearside-server/u)
  assert.doesNotMatch(out.text(), HAN)
})

test('the help and config replies follow a Chinese system, and a newly set language at once', async () => {
  const user = scratch()
  const out = collect()
  assert.equal(await main(['--help'], {environment: {HOME: user, ...ZH}, ...out}), 0)
  assert.match(out.text(), /用法：nearside-server/u)
  const reply = collect()
  assert.equal(await main(['config', 'set', 'PROMPT_LANGUAGE', 'en'], {environment: {HOME: user, ...ZH}, ...reply}), 0)
  assert.match(reply.text(), /^Set PROMPT_LANGUAGE/u)
})

test('space speaks the language of the help, also when nothing is configured', async () => {
  const user = scratch(), seen = []
  const load = async () => ({loadServerConfig: () => ({port: 1, token: 't'}), terminalSpace: async (_c, _a, {environment}) => { seen.push(environment.PROMPT_LANGUAGE); return 0 }})
  await main(['space', 'status'], {environment: {HOME: user, LANG: 'en_US.UTF-8'}, load, write: () => {}})
  await main(['space', 'status'], {environment: {HOME: user, ...ZH, PROMPT_LANGUAGE: ' en '}, load, write: () => {}})
  assert.deepEqual(seen, ['en', 'en'])
})

test('onboard keeps a language given on the command line, even beside a desktop app', async () => {
  const user = scratch(), home = join(user, '.nearside-server'), io = scripted(['1', 'key', '', ''])
  desktopApp(user, 'zh-CN')
  assert.equal(await onboard({home, environment: {HOME: user, PROMPT_LANGUAGE: 'en'}, ...io, legacyEnvPath: undefined, service: undefined,
    ensureToken: () => {}, waitForPort: async () => true, space: async () => 0}), 0, io.text())
  assert.match(readFileSync(join(home, 'server.env'), 'utf8'), /PROMPT_LANGUAGE=en\n/u)
})

test('onboard writes the language down only when there is no desktop app to follow', async () => {
  const run = async (user, lines) => {
    const home = join(user, '.nearside-server'), io = scripted(lines)
    assert.equal(await onboard({home, environment: {HOME: user, LANG: 'en_US.UTF-8'}, ...io, legacyEnvPath: undefined, service: undefined,
      ensureToken: () => {}, waitForPort: async () => true, space: async () => 0}), 0, io.text())
    return {text: readFileSync(join(home, 'server.env'), 'utf8'), screen: io.text()}
  }
  const headless = await run(scratch(), ['1', 'key', '', ''])
  assert.match(headless.text, /PROMPT_LANGUAGE=en\n/u)
  assert.doesNotMatch(headless.screen, HAN)
  const user = scratch()
  desktopApp(user, 'zh-CN')
  const beside = await run(user, ['1', 'key', '', ''])
  assert.doesNotMatch(beside.text, /PROMPT_LANGUAGE/u)
  assert.match(beside.screen, /语音管线/u)
})
