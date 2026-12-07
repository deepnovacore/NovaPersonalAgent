/** Background gateway as a per-user system service: launchd on macOS, systemd --user on Linux. */
import {spawnSync} from 'node:child_process'
import {existsSync, mkdirSync, rmSync, writeFileSync} from 'node:fs'
import {connect} from 'node:net'
import {homedir} from 'node:os'
import {dirname, join} from 'node:path'
import {homePaths} from './home.mjs'

export const LABEL = 'nearside.gateway'
export const UNIT = 'nearside-gateway.service'

const xml = value => value.replace(/&/gu, '&amp;').replace(/</gu, '&lt;').replace(/>/gu, '&gt;')
// systemd: quote every word; escape backslash, quote and the specifier/variable sigils.
const unitWord = value => `"${value.replace(/\\/gu, '\\\\').replace(/"/gu, '\\"').replace(/%/gu, '%%').replace(/\$/gu, '$$$$')}"`

export function launchdPlist({node, bin, home, path}) {
  const args = [node, bin, '--home', home, 'gateway', 'run'].map(arg => `    <string>${xml(arg)}</string>`).join('\n')
  const log = xml(join(homePaths(home).logs, 'gateway.log'))
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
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
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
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

export function systemdUnit({node, bin, home, path}) {
  return `[Unit]
Description=NearSide gateway
After=network-online.target

[Service]
ExecStart=${[node, bin, '--home', home, 'gateway', 'run'].map(unitWord).join(' ')}
Environment=${unitWord(`PATH=${path}`)}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
`
}

/** `run(command, args)` returns {status, stdout}; `inherit` streams to the terminal (logs -f). */
export function defaultRun(command, args, {inherit = false} = {}) {
  const result = spawnSync(command, args, {encoding: 'utf8', stdio: inherit ? 'inherit' : 'pipe'})
  return {status: result.status ?? 1, stdout: result.stdout ?? ''}
}

export function createService({
  platform = process.platform, home, node = process.execPath, bin, path = process.env.PATH ?? '/usr/bin:/bin',
  userHome = homedir(), uid = process.getuid?.() ?? 0, run = defaultRun,
} = {}) {
  if (platform === 'darwin') {
    const file = join(userHome, 'Library/LaunchAgents', `${LABEL}.plist`)
    const domain = `gui/${uid}`
    const target = `${domain}/${LABEL}`
    const loaded = () => run('launchctl', ['print', target]).status === 0
    const bootstrap = () => loaded() || run('launchctl', ['bootstrap', domain, file]).status === 0
    return {
      kind: 'launchd', file,
      installed: () => existsSync(file),
      install() {
        mkdirSync(dirname(file), {recursive: true})
        mkdirSync(homePaths(home).logs, {recursive: true, mode: 0o700})
        if (loaded()) run('launchctl', ['bootout', target])
        writeFileSync(file, launchdPlist({node, bin, home, path}), {mode: 0o644})
        return bootstrap()
      },
      uninstall() { if (loaded()) run('launchctl', ['bootout', target]); rmSync(file, {force: true}); return true },
      start: () => bootstrap() && run('launchctl', ['kickstart', target]).status === 0,
      stop: () => !loaded() || run('launchctl', ['bootout', target]).status === 0,
      restart: () => (loaded() ? run('launchctl', ['kickstart', '-k', target]).status === 0 : bootstrap()),
      state() {
        const {status, stdout} = run('launchctl', ['print', target])
        if (status !== 0) return {running: false}
        const pid = /^\s*pid = (\d+)/mu.exec(stdout)?.[1]
        return {running: /^\s*state = running/mu.test(stdout), ...(pid ? {pid: Number(pid)} : {})}
      },
      logs: ({follow}) => run('tail', ['-n', '200', ...(follow ? ['-f'] : []), join(homePaths(home).logs, 'gateway.log')], {inherit: true}).status,
    }
  }
  if (platform === 'linux') {
    const file = join(userHome, '.config/systemd/user', UNIT)
    const systemctl = (...args) => run('systemctl', ['--user', ...args]).status === 0
    return {
      kind: 'systemd', file,
      installed: () => existsSync(file),
      install() {
        mkdirSync(dirname(file), {recursive: true})
        writeFileSync(file, systemdUnit({node, bin, home, path}), {mode: 0o644})
        return systemctl('daemon-reload') && systemctl('enable', '--now', UNIT)
      },
      uninstall() { systemctl('disable', '--now', UNIT); rmSync(file, {force: true}); systemctl('daemon-reload'); return true },
      start: () => systemctl('start', UNIT),
      stop: () => systemctl('stop', UNIT),
      restart: () => systemctl('restart', UNIT),
      state() {
        const {stdout} = run('systemctl', ['--user', 'show', UNIT, '-p', 'ActiveState', '-p', 'MainPID'])
        const pid = Number(/MainPID=(\d+)/u.exec(stdout)?.[1] ?? 0)
        return {running: /ActiveState=active/u.test(stdout), ...(pid ? {pid} : {})}
      },
      logs: ({follow}) => run('journalctl', ['--user', '-u', UNIT, '-n', '200', '--no-pager', ...(follow ? ['-f'] : [])], {inherit: true}).status,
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
