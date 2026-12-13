/** Background gateway as a per-user system service: launchd on macOS, systemd --user on Linux. */
import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdirSync, rmSync, writeFileSync} from 'node:fs'
import {connect} from 'node:net'
import {userHome as accountHome} from './home.mjs'
import {dirname, join, resolve} from 'node:path'
import {homePaths} from './home.mjs'

/** The default home keeps the plain names; any other `--home` gets its own, so several instances can be installed. */
export function serviceNames(home, userHome = accountHome()) {
  const suffix = resolve(home) === resolve(userHome, '.nearside-server') ? '' : `-${createHash('sha256').update(resolve(home)).digest('hex').slice(0, 8)}`
  return {label: `nearside-server.gateway${suffix.replace('-', '.')}`, unit: `nearside-server-gateway${suffix}.service`}
}

const xml = value => value.replace(/&/gu, '&amp;').replace(/</gu, '&lt;').replace(/>/gu, '&gt;')
// systemd: one line per setting, so line breaks and other control characters cannot be written at all.
const unitSafe = value => {
  if (/[\u0000-\u001f\u007f]/u.test(value)) throw Object.assign(new Error('unit_value_not_representable'), {code: 'ERR_UNIT_VALUE'})
  return value
}
// Quote every word; escape backslash, quote and the specifier sigil. ExecStart also expands `$`; Environment= does not.
const unitWord = (value, {exec = true} = {}) => {
  const escaped = unitSafe(value).replace(/\\/gu, '\\\\').replace(/"/gu, '\\"').replace(/%/gu, '%%')
  return `"${exec ? escaped.replace(/\$/gu, '$$$$') : escaped}"`
}

export function launchdPlist({node, bin, home, path, label = serviceNames(home).label, shared = false}) {
  const args = [node, bin, '--home', home, 'gateway', 'run'].map(arg => `    <string>${xml(arg)}</string>`).join('\n')
  const log = xml(join(homePaths(home).logs, 'gateway.log'))
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${xml(label)}</string>
  <key>ProgramArguments</key>
  <array>
${args}
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>${xml(path)}</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
${shared ? `  <true/>
  <key>ExitTimeOut</key>
  <integer>45</integer>` : `  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>`}
  <key>ThrottleInterval</key>
  <integer>10</integer>
  <key>StandardOutPath</key>
  <string>${log}</string>
  <key>StandardErrorPath</key>
  <string>${log}</string>
</dict>
</plist>
`
}

export function systemdUnit({node, bin, home, path, shared = false}) {
  return `[Unit]
Description=NearSide gateway
After=network-online.target

[Service]
ExecStart=${[node, bin, '--home', home, 'gateway', 'run'].map(unitWord).join(' ')}
Environment=${unitWord(`PATH=${path}`, {exec: false})}
Restart=${shared ? 'always' : 'on-failure'}
RestartSec=5
${shared ? 'TimeoutStopSec=45\n' : ''}
[Install]
WantedBy=default.target
`
}

/**
 * `run(command, args)` returns {status, stdout}; `inherit` streams to the terminal (logs -f).
 * There Ctrl+C is how the user stops following: this process ignores it while the child runs, and it counts as success.
 */
export function defaultRun(command, args, {inherit = false} = {}) {
  const ignore = () => {}
  if (inherit) process.on('SIGINT', ignore)
  try {
    const result = spawnSync(command, args, {encoding: 'utf8', stdio: inherit ? 'inherit' : 'pipe'})
    return {status: result.status ?? (inherit && result.signal === 'SIGINT' ? 0 : 1), stdout: result.stdout ?? ''}
  } finally { if (inherit) process.off('SIGINT', ignore) }
}

export function createService({
  platform = process.platform, home, node = process.execPath, bin, path = process.env.PATH ?? '/usr/bin:/bin',
  userHome = accountHome(), uid = process.getuid?.() ?? 0, run = defaultRun, shared = false,
  sleep = ms => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms),
  t = (zh, _en) => zh,
} = {}) {
  if (platform !== 'darwin' && platform !== 'linux') return undefined
  const {label, unit} = serviceNames(home, userHome)
  if (platform === 'darwin') {
    const file = join(userHome, 'Library/LaunchAgents', `${label}.plist`)
    const domain = `gui/${uid}`
    const target = `${domain}/${label}`
    const loaded = () => run('launchctl', ['print', target]).status === 0
    // bootout returns before launchd has finished removing the job; wait (up to ~2 s) until it is gone.
    const bootout = () => {
      const ok = run('launchctl', ['bootout', target]).status === 0
      for (let waited = 0; loaded() && waited < 2000; waited += 100) sleep(100)
      return ok || !loaded()
    }
    // 5 (I/O error) and 37 (operation already in progress) come back while a bootout is still settling: retry.
    const load = () => {
      for (let attempt = 0; ; attempt++) {
        const {status} = run('launchctl', ['bootstrap', domain, file])
        if (status === 0) return true
        if (attempt >= 2 || (status !== 5 && status !== 37)) return false
        sleep(500)
      }
    }
    const bootstrap = () => loaded() || load()
    return {
      kind: 'launchd', file,
      installed: () => existsSync(file),
      install() {
        mkdirSync(dirname(file), {recursive: true})
        mkdirSync(homePaths(home).logs, {recursive: true, mode: 0o700})
        if (loaded()) bootout()
        writeFileSync(file, launchdPlist({node, bin, home, path, label, shared}), {mode: 0o644})
        return load()
      },
      uninstall() { if (loaded()) bootout(); rmSync(file, {force: true}); return true },
      start: () => bootstrap() && run('launchctl', ['kickstart', target]).status === 0,
      stop: () => !loaded() || bootout(),
      restart: () => (loaded() ? run('launchctl', ['kickstart', '-k', target]).status === 0 : bootstrap()),
      state() {
        const {status, stdout} = run('launchctl', ['print', target])
        if (status !== 0) return {running: false}
        const pid = /^\s*pid = (\d+)/mu.exec(stdout)?.[1]
        return {running: /^\s*state = running/mu.test(stdout), ...(pid ? {pid: Number(pid)} : {})}
      },
      logs({follow}) {
        const log = join(homePaths(home).logs, 'gateway.log')
        if (!existsSync(log)) { 
          process.stdout.write(t('还没有日志：网关尚未运行过。先运行 `nearside-server gateway install` 或 `nearside-server gateway run`。\n',
            'No log yet: the gateway has never run. Run `nearside-server gateway install` or `nearside-server gateway run` first.\n'))
          return 0
        }
        return run('tail', ['-n', '200', ...(follow ? ['-f'] : []), log], {inherit: true}).status
      },
    }
  }
  if (platform === 'linux') {
    const file = join(userHome, '.config/systemd/user', unit)
    const systemctl = (...args) => run('systemctl', ['--user', ...args]).status === 0
    return {
      kind: 'systemd', file,
      installed: () => existsSync(file),
      install() {
        let text
        try { text = systemdUnit({node, bin, home, path, shared}) } catch (error) { if (error?.code === 'ERR_UNIT_VALUE') return false; throw error }
        mkdirSync(dirname(file), {recursive: true})
        writeFileSync(file, text, {mode: 0o644})
        // `restart` also starts a stopped unit, and a re-run picks up the new configuration.
        return systemctl('daemon-reload') && systemctl('enable', unit) && systemctl('restart', unit)
      },
      uninstall() { systemctl('disable', '--now', unit); rmSync(file, {force: true}); systemctl('daemon-reload'); return true },
      start: () => systemctl('start', unit),
      stop: () => systemctl('stop', unit),
      restart: () => systemctl('restart', unit),
      state() {
        const {stdout} = run('systemctl', ['--user', 'show', unit, '-p', 'ActiveState', '-p', 'MainPID'])
        const pid = Number(/MainPID=(\d+)/u.exec(stdout)?.[1] ?? 0)
        return {running: /ActiveState=active/u.test(stdout), ...(pid ? {pid} : {})}
      },
      logs: ({follow}) => run('journalctl', ['--user', '-u', unit, '-n', '200', '--no-pager', ...(follow ? ['-f'] : [])], {inherit: true}).status,
    }
  }
  return undefined
}

/** True when something accepts TCP on the loopback port. */
export function probePort(port, timeoutMs = 1500) {
  return new Promise(resolve => {
    const socket = connect({host: '127.0.0.1', port: Number(port)})
    const done = value => { socket.destroy(); resolve(value) }
    socket.setTimeout(timeoutMs, () => done(false))
    socket.once('connect', () => done(true))
    socket.once('error', () => done(false))
  })
}

export async function waitForPort(port, {timeoutMs = 30_000, probe = probePort, sleep = ms => new Promise(r => setTimeout(r, ms))} = {}) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (await probe(port)) return true
    await sleep(500)
  }
  return false
}
