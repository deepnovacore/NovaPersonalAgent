/** The NearSide home: one private directory holding the service configuration, credential and data. */
import {chmodSync, existsSync, lstatSync, mkdirSync, readFileSync, renameSync, writeFileSync} from 'node:fs'
import {homedir, userInfo} from 'node:os'
import {randomBytes} from 'node:crypto'
import {join, resolve} from 'node:path'
import {parseEnv} from 'node:util'
import {desktopLanguage, systemLanguage} from './i18n.mjs'

export const DEFAULT_PORT = '19876'

export function resolveHome(explicit, environment = process.env) {
  const chosen = explicit ?? (environment.NEARSIDE_SERVER_HOME || defaultHome(environment))
  // resolve() also drops a trailing slash, so a symlinked home is seen as the link itself.
  return resolve(chosen)
}

/** The account's home: an empty HOME makes os.homedir() return '' (and paths fall into the current directory). */
export const userHome = (environment = process.env) => environment.HOME || homedir() || userInfo().homedir

export const defaultHome = (environment = process.env) => join(userHome(environment), '.nearside-server')

export function homePaths(home) {
  return {home, env: join(home, 'server.env'), handoff: join(home, 'handoff.env'), token: join(home, 'token'), data: join(home, 'data'), logs: join(home, 'logs')}
}

/**
 * `NEARSIDE_SHARED_HOST=1` (process env or server.env): run on the desktop's own data root whenever the desktop app is
 * closed. The data paths are then left to the runtime defaults, the same ones the desktop resolves.
 */
export const SHARED_HOST_KEY = 'NEARSIDE_SHARED_HOST'
export const sharedHost = (home, environment = process.env) =>
  (environment[SHARED_HOST_KEY] || readEnvFile(homePaths(home).env)[SHARED_HOST_KEY]) === '1'

/** Values the service needs that a fresh home can always supply; set ones always win. */
export function derivedDefaults(home, {shared = false} = {}) {
  const {token, data} = homePaths(home)
  if (shared) return {SERVER_PORT: DEFAULT_PORT, SERVER_TOKEN_FILE: token}
  return {
    SERVER_PORT: DEFAULT_PORT,
    SERVER_TOKEN_FILE: token,
    CAPABILITIES_CONFIG: join(data, 'capabilities.json'),
    MEMORY_LEDGER_PATH: join(data, 'workspace-graph.sqlite'),
    KNOWLEDGE_PATH: join(data, 'knowledge.sqlite'),
    BLACKBOARD_PATH: join(data, 'blackboard.sqlite'),
    MEMORY_PATH: join(data, 'memory.sqlite'),
    CODEX_MANAGED_ROOT: join(data, 'workspaces'),
    CODEX_PROJECT_STATE_ROOT: data,
  }
}

export function ensureHome(home) {
  const {data, logs} = homePaths(home)
  // A symlinked data/ or logs/ points somewhere the user chose; its permissions stay theirs.
  for (const path of [home, data, logs]) { mkdirSync(path, {recursive: true, mode: 0o700}); if (!lstatSync(path).isSymbolicLink()) chmodSync(path, 0o700) }
}

/** An explicit CAPABILITIES_CONFIG must exist; the home's own default starts as the runtime defaults. */
export function ensureDataDefaults(home, environment) {
  const path = derivedDefaults(home).CAPABILITIES_CONFIG
  if (environment.CAPABILITIES_CONFIG !== path || existsSync(path)) return
  try { writeFileSync(path, '{"version": 1}\n', {mode: 0o600, flag: 'wx'}) }
  catch (error) { if (error?.code !== 'EEXIST') throw error }
}

export function readEnvText(path) {
  return existsSync(path) ? readFileSync(path, 'utf8') : ''
}

export function readEnvFile(path) {
  return parseEnv(readEnvText(path))
}

/**
 * Process environment > handoff.env (shared host only: the desktop's effective settings, written by the desktop app)
 * > server.env > derived defaults. An unset PROMPT_LANGUAGE then follows the desktop app. Mutates and returns `environment`.
 */
export function composeEnvironment(home, environment = process.env, {platform = process.platform} = {}) {
  const paths = homePaths(home), file = readEnvFile(paths.env)
  const shared = (environment[SHARED_HOST_KEY] || file[SHARED_HOST_KEY]) === '1'
  const handoff = shared ? readEnvFile(paths.handoff) : {}
  const derived = derivedDefaults(home, {shared})
  if (shared) derived.NEARSIDE_HANDOFF_FILE = paths.handoff
  // An empty value counts as unset at every level (`SERVER_PORT=` falls back to the default port), except in the
  // handoff: an empty value there is one the desktop cleared on purpose and must not come back from server.env.
  for (const key of new Set([...Object.keys(derived), ...Object.keys(file), ...Object.keys(handoff)])) {
    if (environment[key] !== undefined && environment[key] !== '') continue
    environment[key] = Object.hasOwn(handoff, key) ? handoff[key] : file[key] || derived[key] || file[key]
  }
  if (!environment.PROMPT_LANGUAGE) {
    const language = desktopLanguage(userHome(environment), environment, platform)
    if (language !== undefined) environment.PROMPT_LANGUAGE = language
  }
  return environment
}

/** The language this home's terminal output uses; reading it must never stop a command. */
export function languageOf(home, environment = process.env, {platform = process.platform} = {}) {
  let composed = environment
  try { composed = composeEnvironment(home, {...environment}, {platform}) } catch { /* the command reports the file itself */ }
  const chosen = composed.PROMPT_LANGUAGE?.trim()
  return chosen === 'zh-CN' || chosen === 'en' ? chosen : systemLanguage(environment)
}

const KEY = /^[A-Z_][A-Z0-9_]*$/u
export const validKey = key => KEY.test(key)

/** Quotes for Node's `util.parseEnv`, which has no escapes: single quotes and backticks are literal; double quotes turn `\n` into a newline. */
function quoted(value) {
  if (/[\n\r\0]/u.test(value)) return undefined
  if (/^[\w@%+=:,./~-]*$/u.test(value)) return value
  if (!value.includes("'")) return `'${value}'`
  if (!value.includes('"') && !value.includes('\\n')) return `"${value}"`
  if (!value.includes('`')) return `\`${value}\``
  return undefined
}

/** True when `value` can be written to server.env and read back unchanged. */
export const representable = value => quoted(value) !== undefined

function quote(value) {
  const text = quoted(value)
  if (text === undefined) throw Object.assign(new Error('value_not_representable'), {code: 'ERR_ENV_VALUE'})
  return text
}

// Only spaces and tabs separate the parts: parseEnv keeps other whitespace (U+2028…) as part of the value.
const ENTRY = /^[ \t]*(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(.*)$/su

/** Lines grouped by entry: a quoted value left open on its line continues until its closing quote, as parseEnv reads it. */
function entries(text) {
  const lines = text === '' ? [] : text.replace(/\r?\n$/u, '').split(/\r?\n/u)
  const out = []
  for (let index = 0; index < lines.length; index++) {
    const match = ENTRY.exec(lines[index])
    const quoteChar = match && /^['"`]/u.test(match[2]) ? match[2][0] : undefined
    let end = index
    if (quoteChar && !match[2].slice(1).includes(quoteChar)) {
      let close = index + 1
      while (close < lines.length && !lines[close].includes(quoteChar)) close++
      if (close < lines.length) end = close
    }
    out.push({key: match?.[1], lines: lines.slice(index, end + 1)})
    index = end
  }
  return out
}

const sameEnv = (a, b) => {
  const sorted = env => JSON.stringify(Object.entries(env).sort(([x], [y]) => (x < y ? -1 : x > y ? 1 : 0)))
  return sorted(a) === sorted(b)
}

/**
 * Edit KEY entries in place so comments and order survive; every duplicate of a changed key goes; `undefined` removes it.
 * The line editor only approximates parseEnv, so its result is checked against parseEnv: when an unusual file
 * (unclosed quotes, stray carriage returns…) would read back differently, the file is rewritten one entry per line
 * from what parseEnv reads, without comments; a value that cannot be written that way stops the edit.
 */
export function updateEnvText(text, changes) {
  const expected = Object.assign(Object.create(null), parseEnv(text))
  for (const [key, value] of Object.entries(changes)) { if (value === undefined) delete expected[key]; else expected[key] = value }
  const pending = new Map(Object.entries(changes))
  const out = []
  for (const {key, lines} of entries(text)) {
    // A loop, not push(...lines): one huge multi-line value would overflow the argument list.
    if (key === undefined || !Object.hasOwn(changes, key)) { for (const line of lines) out.push(line); continue }
    if (!pending.has(key)) continue
    const value = pending.get(key)
    pending.delete(key)
    if (value !== undefined) out.push(`${key}=${quote(value)}`)
  }
  for (const [key, value] of pending) if (value !== undefined) out.push(`${key}=${quote(value)}`)
  const edited = out.length === 0 ? '' : `${out.join('\n')}\n`
  if (sameEnv(parseEnv(edited), expected)) return edited
  const entriesOut = Object.entries(expected)
  const canonical = entriesOut.length === 0 ? '' : `${entriesOut.map(([key, value]) => `${key}=${quoted(value) ?? ''}`).join('\n')}\n`
  if (validEnvKeys(expected) && entriesOut.every(([, value]) => representable(value)) && sameEnv(parseEnv(canonical), expected)) return canonical
  throw Object.assign(new Error('server.env has content that cannot be rewritten safely (an unclosed quote, say); fix it by hand first'),
    {name: 'ServerConfigurationError', zh: 'server.env 有无法安全改写的内容（例如没有闭合的引号），请先手工修正'})
}

const validEnvKeys = env => Object.keys(env).every(key => /^[A-Za-z_][A-Za-z0-9_]*$/u.test(key))

/** Atomic, private write. */
export function writeEnvText(path, text) {
  const temporary = `${path}.${randomBytes(6).toString('hex')}.tmp`
  writeFileSync(temporary, text, {mode: 0o600, flag: 'wx'})
  chmodSync(temporary, 0o600)
  renameSync(temporary, path)
}

export function updateEnvFile(path, changes) {
  writeEnvText(path, updateEnvText(readEnvText(path), changes))
}

export const isSecretKey = key => /(KEY|TOKEN|SECRET|PASSWORD)$/u.test(key) && key !== 'SERVER_TOKEN_FILE'

export function mask(key, value) {
  if (!isSecretKey(key) || value === '') return value
  return value.length <= 8 ? '********' : `${value.slice(0, 3)}…${value.slice(-4)}`
}

/** The remote host speaks only these two pipelines (runtime validateRemoteAudioSettings). */
export const PIPELINES = {
  qwen: {
    label: ['Qwen 实时语音（集成）', 'Qwen realtime voice (integrated)'],
    settings: {PIPELINE_MODE: 'integrated', INTEGRATED_PROVIDER: 'qwen'},
    keys: [['DASHSCOPE_API_KEY', ['阿里云百炼 DashScope API Key', 'Alibaba Cloud Model Studio (DashScope) API key']]],
  },
  volcengine: {
    label: ['火山引擎 ASR/TTS + DeepSeek（级联）', 'Volcengine ASR/TTS + DeepSeek (cascaded)'],
    settings: {PIPELINE_MODE: 'cascaded', CASCADE_ASR_PROVIDER: 'volcengine', CASCADE_TTS_PROVIDER: 'volcengine', CASCADE_LLM_PROVIDER: 'deepseek'},
    keys: [['DOUBAO_BIGMODEL_API_KEY', ['火山引擎豆包语音 API Key', 'Volcengine Doubao speech API key']], ['DEEPSEEK_API_KEY', ['DeepSeek API Key', 'DeepSeek API key']]],
  },
}

export function pipelineOf(environment) {
  const mode = environment.PIPELINE_MODE ?? 'integrated'
  if (mode === 'integrated' && (environment.INTEGRATED_PROVIDER ?? 'qwen') === 'qwen') return 'qwen'
  if (mode === 'cascaded' && (environment.CASCADE_ASR_PROVIDER ?? 'volcengine') === 'volcengine'
    && (environment.CASCADE_TTS_PROVIDER ?? 'volcengine') === 'volcengine') return 'volcengine'
  return undefined
}

export function missingKeys(environment) {
  const pipeline = pipelineOf(environment)
  if (pipeline === undefined) return undefined
  const llm = environment.CASCADE_LLM_PROVIDER ?? 'deepseek'
  return PIPELINES[pipeline].keys.map(([key]) => key)
    .filter(key => key !== 'DEEPSEEK_API_KEY' || llm === 'deepseek')
    .filter(key => !environment[key])
}
