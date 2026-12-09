/**
 * The background host the app registers itself (macOS) when "关掉 NearSide 后在后台继续" is on: a LaunchAgent that
 * runs this app's own Electron binary as Node (ELECTRON_RUN_AS_NODE, so the bundled runtime and its native modules
 * match) on runtime/dist/src/server-entry.js in shared-root mode. It never opens the data while the app holds the
 * desktop presence lock; see runtime/src/server/shared-host.ts. `nearside-server` stays available on its own for
 * people who only want a headless host.
 *
 * Requires Electron's RunAsNode fuse to stay enabled (electron-builder.yml flips no fuses today).
 */
import * as nodeFs from 'node:fs'
import {execFile} from 'node:child_process'
import {createHash, randomBytes} from 'node:crypto'
import {homedir} from 'node:os'
import {dirname, join, resolve} from 'node:path'

/**
 * Where this profile's background host keeps its token, logs and the files the app hands it. The installed app shares
 * `~/.nearside-server` with nearside-server (one per machine, so a nearside-server shared host reads the same handoff);
 * any other profile (a source build, a second profile) keeps its own, so profiles never import each other's credentials.
 */
export function serviceHomeFor({packaged, userData, environment = process.env, home = homedir()}) {
  if (!packaged) return join(userData, 'background-host')
  return resolve(environment.NEARSIDE_SERVER_HOME || join(home, '.nearside-server'))
}

const xml = value => String(value).replace(/&/gu, '&amp;').replace(/</gu, '&lt;').replace(/>/gu, '&gt;')

/** One job per app profile, so a source build and the installed app never replace each other's. */
export function backgroundLabel(userData) {
  return `ai.nearside.background.${createHash('sha256').update(userData).digest('hex').slice(0, 8)}`
}

export function serverEntryFor(desktopEntry) {
  return join(dirname(desktopEntry), 'server-entry.js')
}

/**
 * Everything the job needs that does not change with settings; the settings themselves are read from handoff.env by
 * each turn, so a settings change never needs the job re-registered.
 */
export function backgroundEnvironment({home, serviceHome, path, resourcesPath}) {
  return {
    ELECTRON_RUN_AS_NODE: '1',
    // The app's native helpers (Calendar, Mail, Codex sandbox); the job is re-registered when the app moves.
    ...(resourcesPath ? {CODEX_RESOURCES_PATH: resourcesPath} : {}),
    NEARSIDE_SHARED_HOST: '1',
    HOME: home,
    PATH: path,
    SERVER_PORT: '19876',
    SERVER_TOKEN_FILE: join(serviceHome, 'token'),
    NEARSIDE_HANDOFF_FILE: join(serviceHome, 'handoff.env'),
  }
}

export function backgroundPlist({label, executable, entry, environment, log}) {
  const env = Object.entries(environment).map(([key, value]) => `    <key>${xml(key)}</key>\n    <string>${xml(value)}</string>`).join('\n')
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${xml(label)}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${xml(executable)}</string>
    <string>${xml(entry)}</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
${env}
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>10</integer>
  <key>ExitTimeOut</key>
  <integer>45</integer>
  <key>StandardOutPath</key>
  <string>${xml(log)}</string>
  <key>StandardErrorPath</key>
  <string>${xml(log)}</string>
</dict>
</plist>
`
}

/** The service's own credential (the runtime refuses to start without one): 128 bits, private, never overwritten. */
export function ensureServiceToken(path, {fs = nodeFs} = {}) {
  fs.mkdirSync(dirname(path), {recursive: true, mode: 0o700})
  try { fs.writeFileSync(path, `${randomBytes(16).toString('hex')}\n`, {mode: 0o600, flag: 'wx'}) }
  catch (error) { if (error?.code !== 'EEXIST') throw error }
}

/** Never on the main thread's clock: launchctl can take seconds, and Settings, IPC and quit must keep running. */
export function defaultRun(command, args) {
  return new Promise(done => {
    execFile(command, args, {encoding: 'utf8', timeout: 10_000}, (error, stdout) => {
      done({status: error ? (typeof error.code === 'number' ? error.code : 1) : 0, stdout: stdout ?? ''})
    })
  })
}

/**
 * Registers, refreshes or removes the job. `sync(true)` is idempotent: an unchanged, loaded job is left alone (it keeps
 * running, standing by while the app is open); a changed plist (the app moved or updated) is replaced.
 */
export function createBackgroundService({platform = process.platform, userData, home, serviceHome, executable, desktopEntry, resourcesPath,
  path = process.env.PATH ?? '/usr/bin:/bin', uid = process.getuid?.() ?? 0, fs = nodeFs, run = defaultRun,
  sleep = ms => new Promise(done => setTimeout(done, ms))}) {
  if (platform !== 'darwin') return undefined
  const label = backgroundLabel(userData)
  const file = join(home, 'Library/LaunchAgents', `${label}.plist`)
  const target = `gui/${uid}/${label}`
  const log = join(serviceHome, 'logs', 'background.log')
  const loaded = async () => (await run('launchctl', ['print', target])).status === 0
  const bootout = async () => {
    await run('launchctl', ['bootout', target])
    for (let waited = 0; await loaded() && waited < 3000; waited += 100) await sleep(100)
    return !await loaded()
  }
  const bootstrap = async () => {
    for (let attempt = 0; ; attempt++) {
      const {status} = await run('launchctl', ['bootstrap', `gui/${uid}`, file])
      if (status === 0) return true
      // 5 and 37 come back while a bootout is still settling.
      if (attempt >= 2 || (status !== 5 && status !== 37)) return false
      await sleep(500)
    }
  }
  const plist = () => backgroundPlist({label, executable, entry: serverEntryFor(desktopEntry), log,
    environment: backgroundEnvironment({home, serviceHome, path, resourcesPath})})
  const current = () => { try { return fs.readFileSync(file, 'utf8') } catch { return null } }
  return {
    label, file,
    installed: () => current() !== null,
    async sync(enabled) {
      if (!enabled) {
        // Never installed (the default): nothing to ask launchctl about on every start.
        if (current() === null) return true
        // Still loaded: keep the plist so the job is not orphaned, and report it; without a handoff it stays on standby.
        if (await loaded() && !await bootout()) return false
        fs.rmSync(file, {force: true})
        return true
      }
      ensureServiceToken(join(serviceHome, 'token'), {fs})
      fs.mkdirSync(join(serviceHome, 'logs'), {recursive: true, mode: 0o700})
      const text = plist()
      if (current() === text && await loaded()) return true
      if (await loaded() && !await bootout()) return false
      fs.mkdirSync(dirname(file), {recursive: true})
      fs.writeFileSync(file, text, {mode: 0o644})
      return await bootstrap()
    },
  }
}
