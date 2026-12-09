import {randomBytes, randomUUID} from 'node:crypto'
import {mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync} from 'node:fs'
import {join, relative, sep} from 'node:path'
import {fileURLToPath} from 'node:url'

// The daily active signal (on by default) and usage statistics (off until the
// person says yes), mirroring clients/flutter/lib/telemetry/telemetry.dart.
// Every count is checked against the schema when it is made, so text never
// enters the queue; every body is checked again before it is sent.

/** A copy of docs/telemetry/schema.json (a test keeps them equal); docs/ is not packaged. */
export const TELEMETRY_SCHEMA = Object.freeze(JSON.parse(readFileSync(new URL('./telemetry-schema.json', import.meta.url), 'utf8')))
export const TELEMETRY_DOCS_URL = 'https://github.com/deepnovacore/NovaPersonalAgent/blob/main/docs/telemetry.md'
const KEEP_DAYS = 3, TIMEOUT_MS = 8000, STATE_MAX = 65_536, PENDING_MAX = 4_000_000
const DEFAULT_STATE = Object.freeze({installId: '', dailyActive: true, usage: false, asked: false, lastActiveDay: '', lastSent: ''})

function fieldOk(rule, value) {
  if (Array.isArray(rule.enum)) return rule.enum.includes(value)
  if (typeof rule.pattern === 'string') return typeof value === 'string' && new RegExp(rule.pattern, 'u').test(value)
  if (typeof rule.min === 'number') return Number.isInteger(value) && value >= rule.min && value <= rule.max
  return false
}

/** Exactly the fields `event` allows, each within its rule. */
export function telemetryDimsValid(event, dims) {
  const rules = Object.hasOwn(TELEMETRY_SCHEMA.events, event) ? TELEMETRY_SCHEMA.events[event] : null
  if (!rules || !dims || typeof dims !== 'object' || Object.keys(dims).length !== Object.keys(rules).length) return false
  return Object.entries(rules).every(([key, rule]) => Object.hasOwn(dims, key) && fieldOk(rule, dims[key]))
}

/** A whole request body: envelope fields, plus `events` for usage statistics. Anything else fails. */
export function telemetryBodyValid(body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) return false
  for (const [key, value] of Object.entries(body)) {
    if (key === 'events') continue
    const rule = Object.hasOwn(TELEMETRY_SCHEMA.envelope, key) ? TELEMETRY_SCHEMA.envelope[key] : null
    if (!rule || !fieldOk(rule, value)) return false
  }
  if (!Object.hasOwn(body, 'events')) return true
  const {events} = body, {min, max} = TELEMETRY_SCHEMA.count
  if (!Array.isArray(events) || events.length > TELEMETRY_SCHEMA.max_events) return false
  return events.every(event => {
    if (!event || typeof event !== 'object' || Array.isArray(event)) return false
    const {e, count, ...dims} = event
    return typeof e === 'string' && Number.isInteger(count) && count >= min && count <= max
      && Object.values(dims).every(value => typeof value === 'string') && telemetryDimsValid(e, dims)
  })
}

/** YYYY-MM-DD in local time. */
export function telemetryDay(date) {
  return `${String(date.getFullYear()).padStart(4, '0')}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`
}

export function telemetryPlatform(platform) {
  return {darwin: 'macos', win32: 'windows', linux: 'linux'}[platform] ?? platform
}

/** The first integer of an OS version string, clamped to the schema. */
export function telemetryOsMajor(version) {
  const major = Number.parseInt(String(version ?? '').match(/\d+/u)?.[0] ?? '0', 10)
  return Math.min(999, Math.max(0, Number.isSafeInteger(major) ? major : 0))
}

const FRAME_PATTERN = /^[a-z0-9_/-]{1,120}\.(?:mjs|js|ts)$/u
/**
 * An error's constructor name and up to eight frames from this package's own
 * `src/` files (relative to `root`), without the message or any argument.
 * Frames whose path the schema cannot carry (an uppercase letter) are dropped.
 */
export function telemetryCrash(error, root) {
  let type = 'Unknown'
  try { type = error?.constructor?.name ?? 'Unknown' } catch {}
  if (typeof type !== 'string' || !/^[A-Za-z_$][A-Za-z0-9_$]{0,79}$/u.test(type)) type = 'Unknown'
  const frames = []
  let stack = ''
  try { stack = typeof error?.stack === 'string' ? error.stack : '' } catch {}
  for (const line of stack.split('\n')) {
    const match = /^\s*at (?:.*\()?(.+?):(\d{1,6}):\d+\)?$/u.exec(line)
    if (!match) continue
    let file = match[1]
    try { if (file.startsWith('file:')) file = fileURLToPath(file) } catch { continue }
    const path = relative(root, file).split(sep).join('/')
    if (!path.startsWith('src/') || !FRAME_PATTERN.test(path)) continue
    frames.push(`${path}:${match[2]}`)
    if (frames.length === 8) break
  }
  return {type, frames: frames.join(';')}
}

/** The server will never take this body (413): the day is dropped instead of holding up the days after it. */
export class TelemetryRefused extends Error {
  constructor(status) { super(`telemetry_refused_${status}`); this.status = status }
}

/**
 * POST a JSON body; any other non-2xx, redirect, timeout or network error is a failure to retry. 413 (too large never
 * succeeds) throws TelemetryRefused; a 400 may come from a proxy fault, so it is retried.
 */
export async function telemetryPost(url, body, fetcher = fetch) {
  const response = await fetcher(url, {method: 'POST', headers: {'content-type': 'application/json'}, body, redirect: 'error', credentials: 'omit', signal: AbortSignal.timeout(TIMEOUT_MS)})
  try { await response.body?.cancel?.() } catch {}
  const status = response.status
  if (status === 413) throw new TelemetryRefused(status)
  return status >= 200 && status < 300
}

function readJson(file, limit) {
  try { const raw = readFileSync(file, 'utf8'); return raw.length > limit ? null : JSON.parse(raw) } catch { return null }
}

function writeJson(file, value) {
  const temporary = `${file}.${randomUUID()}.tmp`
  try { writeFileSync(temporary, JSON.stringify(value), {mode: 0o600, flag: 'wx'}); renameSync(temporary, file) } finally { try { unlinkSync(temporary) } catch {} }
}

function normalizeState(raw) {
  const value = raw && typeof raw === 'object' ? raw : {}
  const bool = (key) => typeof value[key] === 'boolean' ? value[key] : DEFAULT_STATE[key]
  return {
    installId: typeof value.installId === 'string' && /^[0-9a-f]{32}$/u.test(value.installId) ? value.installId : '',
    dailyActive: bool('dailyActive'), usage: bool('usage'), asked: bool('asked'),
    lastActiveDay: typeof value.lastActiveDay === 'string' && /^\d{4}-\d{2}-\d{2}$/u.test(value.lastActiveDay) ? value.lastActiveDay : '',
    lastSent: typeof value.lastSent === 'string' && value.lastSent.length <= STATE_MAX / 2 ? value.lastSent : '',
  }
}

function savedKeyValid(key) {
  const split = key.indexOf('|')
  try { return split > 0 && telemetryDimsValid(key.slice(0, split), JSON.parse(key.slice(split + 1))) } catch { return false }
}

const pretty = body => JSON.stringify(body, null, 2)

/**
 * `directory` holds state.json (local switches and the random install ID) and
 * pending.json (counts by local day). `envelope()` supplies platform,
 * app_version, os_major and lang. An empty `url` sends nothing and never asks.
 */
export function createTelemetry({url = '', directory, envelope, post = telemetryPost, now = () => new Date(), onChange = () => {}}) {
  const base = String(url ?? '').trim().replace(/\/+$/u, ''), configured = base !== ''
  const stateFile = join(directory, 'state.json'), pendingFile = join(directory, 'pending.json')
  let state = normalizeState(readJson(stateFile, STATE_MAX)), saveTimer = null, sending = null
  // Pending counts by local day, then by `event|sorted dims json`.
  const days = new Map()
  const saved = readJson(pendingFile, PENDING_MAX)?.days
  if (saved && typeof saved === 'object') for (const [day, counts] of Object.entries(saved)) {
    if (!/^\d{4}-\d{2}-\d{2}$/u.test(day) || !counts || typeof counts !== 'object') continue
    days.set(day, new Map(Object.entries(counts).filter(([key, count]) => Number.isInteger(count) && count > 0 && count <= TELEMETRY_SCHEMA.count.max && savedKeyValid(key)).slice(0, TELEMETRY_SCHEMA.max_events)))
  }
  if (!state.usage) days.clear()

  function saveState(patch) {
    state = {...state, ...patch}
    try { mkdirSync(directory, {recursive: true, mode: 0o700}); writeJson(stateFile, state) } catch {}
    onChange()
  }
  function savePending() {
    clearTimeout(saveTimer); saveTimer = null
    try {
      if (!days.size) { try { unlinkSync(pendingFile) } catch {} return }
      mkdirSync(directory, {recursive: true, mode: 0o700})
      writeJson(pendingFile, {days: Object.fromEntries([...days].map(([day, counts]) => [day, Object.fromEntries(counts)]))})
    } catch {}
  }
  function installId() {
    if (!state.installId) saveState({installId: randomBytes(16).toString('hex')})
    return state.installId
  }
  function fullEnvelope() {
    const {platform, app_version, os_major, lang} = envelope()
    return {v: TELEMETRY_SCHEMA.version, install_id: installId(), platform, app_version, os_major, lang: lang === 'zh' ? 'zh' : 'en', form: 'desktop'}
  }
  const activeBody = day => ({...fullEnvelope(), day})
  const eventsBody = day => ({...fullEnvelope(), day, events: [...(days.get(day) ?? [])].map(([key, count]) => {
    const split = key.indexOf('|')
    return {e: key.slice(0, split), ...JSON.parse(key.slice(split + 1)), count}
  })})
  /** True when sent, false to try again later, null when the server refused it for good. */
  async function deliver(route, body) {
    if (!telemetryBodyValid(body)) return false
    try { return await post(`${base}/v1/${route}`, JSON.stringify(body)) === true }
    catch (error) { return error instanceof TelemetryRefused ? null : false }
  }
  async function send() {
    if (!configured) return
    const today = telemetryDay(now())
    if (state.dailyActive && state.lastActiveDay !== today) {
      const body = activeBody(today)
      const sent = await deliver('active', body)
      // Refused (null) is done for today too: it would be refused again.
      if (sent === true) saveState({lastActiveDay: today, lastSent: pretty(body)})
      else if (sent === null) saveState({lastActiveDay: today})
    }
    if (!state.usage) return
    const cutoff = new Date(now()); cutoff.setDate(cutoff.getDate() - KEEP_DAYS)
    for (const day of [...days.keys()]) if (day < telemetryDay(cutoff)) days.delete(day)
    for (const day of [...days.keys()].filter(day => day !== today).sort()) {
      // Switched off while a day was being sent: the rest is gone, not sent.
      if (!state.usage || !days.has(day)) break
      if (!days.get(day).size) { days.delete(day); continue }
      const body = eventsBody(day)
      const sent = await deliver('events', body)
      // Refused for good: drop this day, send the next ones.
      if (sent === null) { days.delete(day); continue }
      if (!sent) break
      // Sent is sent, even if switched off while it was on its way.
      saveState({lastSent: pretty(body)})
      if (!state.usage) break
      days.delete(day)
    }
    savePending()
  }

  return {
    get configured() { return configured },
    view: () => ({configured, dailyActive: configured && state.dailyActive, usage: configured && state.usage}),
    /** Ask once, and only in a build that could send anything. */
    shouldAsk: () => configured && !state.asked,
    setDailyActive(value) { saveState({dailyActive: value === true}) },
    /** Off clears what was counted and not yet sent. */
    setUsage(value) {
      if (value !== true) { days.clear(); savePending() }
      saveState({asked: true, usage: value === true})
    },
    /** The question was shown and closed without a choice: that is no. */
    markAsked() { saveState({asked: true}) },
    /** Counts one event; dropped unless usage statistics are on and `dims` match the schema exactly. */
    count(event, dims, {by = 1, flush = false} = {}) {
      if (!configured || !state.usage || !Number.isInteger(by) || by < 1 || !telemetryDimsValid(event, dims)) return false
      const key = `${event}|${JSON.stringify(Object.fromEntries(Object.keys(dims).sort().map(name => [name, dims[name]])))}`
      const day = telemetryDay(now())
      if (!days.has(day)) days.set(day, new Map())
      const counts = days.get(day)
      if (!counts.has(key) && counts.size >= TELEMETRY_SCHEMA.max_events) return false
      counts.set(key, Math.min(TELEMETRY_SCHEMA.count.max, (counts.get(key) ?? 0) + by))
      if (flush) savePending()
      else if (!saveTimer) { saveTimer = setTimeout(savePending, 2000); saveTimer.unref?.() }
      return true
    },
    /** Exactly what would be sent today, and the body last accepted by the server. */
    preview() {
      if (!configured) return {pending: null, lastSent: null}
      const today = telemetryDay(now())
      return {pending: state.usage ? pretty(eventsBody(today)) : state.dailyActive ? pretty(activeBody(today)) : null, lastSent: state.lastSent || null}
    },
    /** On start and each return to the foreground: the day's active signal, then earlier days' statistics. */
    foreground() { return sending ??= send().finally(() => { sending = null }) },
    flush: savePending,
  }
}
