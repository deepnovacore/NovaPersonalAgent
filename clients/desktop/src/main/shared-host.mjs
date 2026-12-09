/**
 * The desktop's half of sharing its data root with a headless `nearside-server` (NEARSIDE_SHARED_HOST=1):
 * - holds the desktop presence lock for the life of the app, so the service stays on standby or hands the root back;
 * - before spawning its own runtime, waits until the service has drained and released the runtime ownership lock;
 * - when the user turned on the handoff, writes the runtime environment it launched with to the service's
 *   handoff.env, so the service runs with the same models, keys and settings while the app is closed.
 */
import * as nodeFs from 'node:fs'
import {randomBytes} from 'node:crypto'
import {homedir} from 'node:os'
import {join, resolve} from 'node:path'
import {desktopPresencePath, holdOwnerLock, ownerLockHeld, sharedHostTurnPath} from './data-root.mjs'

// Module scope on purpose: a collected DatabaseSync would close and drop the lock.
let presence = null

/** Takes the presence lock once; a service probe holds it for a moment, so wait briefly instead of failing. */
export function claimDesktopPresence(root, {hold = holdOwnerLock} = {}) {
  if (presence) return true
  presence = hold(desktopPresencePath(root), {busyMs: 3000})
  return presence !== null
}

export function releaseDesktopPresence() {
  presence?.release()
  presence = null
}

const expandHome = (path, home) => path.replace(/^~(?=\/|$)/u, home)

/** The runtime ownership lock the desktop's runtime will take (store.ts acquirePersonalLock). */
export function runtimeLockPath(root, env = {}, home = homedir()) {
  const blackboard = env.BLACKBOARD_PATH ? resolve(expandHome(env.BLACKBOARD_PATH, home)) : join(root, 'blackboard.sqlite')
  return `${blackboard}.personal.json.owner.sqlite`
}

/** What must be free before the desktop's runtime starts: a shared-root turn process (all its writes), then the runtime lock. */
export const handoffLocks = (root, env = {}, home = homedir()) => [sharedHostTurnPath(root), runtimeLockPath(root, env, home)]

/**
 * Resolves true once nobody holds the lock (or at once when nobody did), false after `timeoutMs`.
 * `onWaiting` fires once when a drain is actually being waited for.
 */
export async function waitForRuntimeRelease(paths, {timeoutMs = 45_000, pollMs = 250, held = ownerLockHeld,
  sleep = ms => new Promise(r => setTimeout(r, ms)), now = Date.now, onWaiting = () => {}} = {}) {
  const list = Array.isArray(paths) ? paths : [paths]
  const busy = () => list.some(path => held(path))
  if (!busy()) return true
  onWaiting()
  const deadline = now() + timeoutMs
  while (now() < deadline) {
    await sleep(pollMs)
    if (!busy()) return true
  }
  return false
}

/** The service home `nearside-server` uses by default (`--home` installs are not shared with the desktop). */
export const serverHome = (env = process.env, home = homedir()) => resolve(env.NEARSIDE_SERVER_HOME || join(home, '.nearside-server'))
export const handoffPath = (env = process.env, home = homedir()) => join(serverHome(env, home), 'handoff.env')

// Valid only inside this app's process tree, or set again by the service itself.
const EXCLUDED = new Set(['DESKTOP_TOKEN', 'DESKTOP_READY_ENDPOINT', 'CODEX_RESOURCES_PATH', 'LOCAL_ENGINE_BASE_URL',
  'CONVERSATION_TOOL_PROFILE', 'CODEX_API_KEY', 'NOVA_CODEX_RESPONSES_PROXY', 'PATH', 'HOME', 'USER', 'LOGNAME', 'SHELL',
  'TMPDIR', 'PWD', 'OLDPWD', 'SHLVL', '_', 'TERM', 'COMMAND_MODE', 'NODE_OPTIONS', 'NEARSIDE_SERVER_HOME', 'NEARSIDE_SHARED_HOST',
  'NEARSIDE_SHARED_TURN', 'NEARSIDE_HANDOFF_FILE', 'SERVER_PORT', 'SERVER_TOKEN_FILE'])
// Process plumbing of the app itself (Electron, macOS session, terminals, npm).
const EXCLUDED_PREFIX = /^(?:ELECTRON_|XPC_|__CF|Apple_|SSH_|TERM_|npm_|VSCODE_|ITERM_|LC_|SECURITYSESSIONID|LaunchInstanceID|MallocNano)/u

// Inherited from whatever started the app, and still meant for the runtime.
const PROXY_NAMES = ['HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy']

/**
 * The inherited names the service may receive: the runtime's declared variables (not the desktop-private ones), the
 * proxy settings, and the variables the capability registry references as `${NAME}`.
 */
export function inheritableNames(contract = [], capabilitiesDocument = null) {
  const names = new Set(PROXY_NAMES), hostPrivate = new Set()
  for (const entry of contract) (entry.owner === 'host_private' ? hostPrivate : names).add(entry.name)
  const text = JSON.stringify(capabilitiesDocument ?? null)
  for (const match of text.matchAll(/\$\{([A-Z_][A-Z0-9_]*)\}/gu)) names.add(match[1])
  // A provider configured to read its key from a named variable (search's apiKeyEnv).
  for (const match of text.matchAll(/"apiKeyEnv":"([A-Za-z_][A-Za-z0-9_]*)"/gu)) names.add(match[1])
  // The desktop's own private variables never go, whatever an (even disabled) entry references.
  for (const name of hostPrivate) names.delete(name)
  return names
}

/**
 * What the desktop's runtime was launched with, minus the app's own process plumbing and per-launch endpoints.
 * Values main set from the user's settings always go; a value only inherited unchanged from `inherited` (the app's own
 * environment, which may hold unrelated secrets of the user's shell) goes only when `allow` names it, as an isolated
 * Space's NOVA_SPACE_HOST_CONFIG or a proxy does. `base` is the launch environment before main attached in-process
 * brokers (ChatGPT, local engine), which stop with the app. Empty values stay: the service must not fall back to its
 * server.env for a key the desktop cleared.
 */
export function handoffEnvironment(base, extra = {}, {inherited = {}, allow = new Set()} = {}) {
  const out = {}
  for (const [key, value] of Object.entries(base)) {
    if (typeof value !== 'string' || EXCLUDED.has(key) || EXCLUDED_PREFIX.test(key) || !(/^[A-Z_][A-Z0-9_]*$/u.test(key) || allow.has(key))) continue
    if (inherited[key] === value && !allow.has(key)) continue
    out[key] = value
  }
  for (const [key, value] of Object.entries(extra)) if (typeof value === 'string') out[key] = value
  return out
}

/** Same rules as server-cli's server.env writer (Node's util.parseEnv has no escapes). */
function quoted(value) {
  if (/[\n\r\0]/u.test(value)) return undefined
  if (/^[\w@%+=:,./~-]*$/u.test(value)) return value
  if (!value.includes("'")) return `'${value}'`
  if (!value.includes('"') && !value.includes('\\n')) return `"${value}"`
  if (!value.includes('`')) return `\`${value}\``
  return undefined
}

export function handoffText(env) {
  const skipped = []
  const lines = ['# Written by the NearSide desktop app for nearside-server (NEARSIDE_SHARED_HOST=1). Contains secrets; do not edit.']
  for (const key of Object.keys(env).sort()) {
    const text = quoted(env[key])
    if (text === undefined) { skipped.push(key); continue }
    lines.push(`${key}=${text}`)
  }
  return {text: `${lines.join('\n')}\n`, skipped}
}

export const handoffCredentialsPath = (env = process.env, home = homedir()) => join(serverHome(env, home), 'handoff-credentials.json')
export const handoffCredentialsPendingPath = (env = process.env, home = homedir()) => join(serverHome(env, home), 'handoff-credentials.pending.json')

/**
 * Credential writes the service queued while the desktop was closed (runtime/src/server/handoff-credentials.ts).
 * Null when the queue exists but cannot be read: the caller must not sync on as if nothing were queued.
 */
export function readPendingCredentialWrites(path, {fs = nodeFs} = {}) {
  let text
  try { text = fs.readFileSync(path, 'utf8') } catch (error) { return error?.code === 'ENOENT' ? [] : null }
  try {
    const value = JSON.parse(text)
    if (!Array.isArray(value?.writes)) return null
    return value.writes.filter(item => item !== null && typeof item === 'object' && !Array.isArray(item))
  } catch { return null }
}

/** Atomic, private write; the service home is created private when missing. */
export function writeHandoff(path, env, {fs = nodeFs} = {}) {
  const {text, skipped} = handoffText(env)
  writePrivateFile(path, text, {fs})
  return {skipped}
}

export function writePrivateFile(path, text, {fs = nodeFs} = {}) {
  const directory = resolve(path, '..')
  fs.mkdirSync(directory, {recursive: true, mode: 0o700})
  const temporary = `${path}.${randomBytes(6).toString('hex')}.tmp`
  try {
    fs.writeFileSync(temporary, text, {mode: 0o600, flag: 'wx'})
    fs.chmodSync(temporary, 0o600)
    fs.renameSync(temporary, path)
  } catch (error) {
    try { fs.unlinkSync(temporary) } catch { /* nothing written */ }
    throw error
  }
}

export function removeHandoff(path, {fs = nodeFs} = {}) {
  fs.rmSync(path, {force: true})
}

/**
 * Which app profile wrote the service home's handoff. Installed profiles share one service home with nearside-server,
 * so a profile reads (imports the pending credentials) or clears the handoff only when it is the one that wrote it.
 */
const ownerPath = home => join(home, 'handoff.owner')
export function writeHandoffOwner(home, owner, {fs = nodeFs} = {}) { writePrivateFile(ownerPath(home), owner, {fs}) }
/** `strict`: an unmarked handoff (written before owners were recorded) is nobody's, so nothing is imported from it. */
export function handoffOwnedBy(home, owner, {fs = nodeFs, strict = false} = {}) {
  try { return fs.readFileSync(ownerPath(home), 'utf8').trim() === owner } catch (error) { return !strict && error?.code === 'ENOENT' }
}
export function removeHandoffOwner(home, {fs = nodeFs} = {}) { fs.rmSync(ownerPath(home), {force: true}) }
