/** The NearSide home: one private directory holding the service configuration, credential and data. */
import {chmodSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync} from 'node:fs'
import {homedir} from 'node:os'
import {isAbsolute, join, resolve} from 'node:path'
import {parseEnv} from 'node:util'

export const DEFAULT_PORT = '19876'

export function resolveHome(explicit, environment = process.env) {
  const chosen = explicit ?? (environment.NEARSIDE_HOME || defaultHome(environment))
  return isAbsolute(chosen) ? chosen : resolve(chosen)
}

export const defaultHome = (environment = process.env) => join(environment.HOME || homedir(), '.nearside')

export function homePaths(home) {
  return {home, env: join(home, 'server.env'), token: join(home, 'token'), data: join(home, 'data'), logs: join(home, 'logs')}
}

/** Values the service needs that a fresh home can always supply; set ones always win. */
export function derivedDefaults(home) {
  const {token, data} = homePaths(home)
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
  for (const path of [home, data, logs]) { mkdirSync(path, {recursive: true, mode: 0o700}); chmodSync(path, 0o700) }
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

/** Process environment > server.env > derived defaults. Mutates and returns `environment`. */
export function composeEnvironment(home, environment = process.env) {
  const file = readEnvFile(homePaths(home).env)
  for (const [key, value] of Object.entries({...derivedDefaults(home), ...file})) {
    if (environment[key] === undefined || environment[key] === '') environment[key] = value
  }
  return environment
}

const KEY = /^[A-Z_][A-Z0-9_]*$/u
export const validKey = key => KEY.test(key)

/** True when `value` can be written to server.env and read back unchanged (no line breaks or NUL). */
export const representable = value => !/[\n\r\0]/u.test(value) && !(value.includes("'") && value.includes('"') && value.includes('`'))

/** Quotes for Node's `util.parseEnv`, which has no escapes: single quotes are literal; double quotes turn `\n` into a newline. */
function quote(value) {
  if (!representable(value)) throw Object.assign(new Error('value_not_representable'), {code: 'ERR_ENV_VALUE'})
  if (/^[\w@%+=:,./~-]*$/u.test(value)) return value
  if (!value.includes("'")) return `'${value}'`
  if (!value.includes('"') && !value.includes('\\n')) return `"${value}"`
  return `\`${value}\``
}

const ENTRY = /^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/u

/** Lines grouped by entry: a quoted value left open on its line continues until its closing quote, as parseEnv reads it. */
function entries(text) {
  const lines = text === '' ? [] : text.replace(/\n$/u, '').split('\n')
  const out = []
  for (let index = 0; index < lines.length; index++) {
    const match = ENTRY.exec(lines[index])
    const quoteChar = match && /^['"`]/u.test(match[2]) ? match[2][0] : undefined
    let end = index
    if (quoteChar && !match[2].slice(1).includes(quoteChar)) {
      while (end + 1 < lines.length && !lines[end + 1].includes(quoteChar)) end++
      if (end + 1 < lines.length) end++
    }
    out.push({key: match?.[1], lines: lines.slice(index, end + 1)})
    index = end
  }
  return out
}

/** Edit KEY entries in place so comments and order survive; every duplicate of a changed key goes; `undefined` removes it. */
export function updateEnvText(text, changes) {
  const pending = new Map(Object.entries(changes))
  const out = []
  for (const {key, lines} of entries(text)) {
    if (key === undefined || !Object.hasOwn(changes, key)) { out.push(...lines); continue }
    if (!pending.has(key)) continue
    const value = pending.get(key)
    pending.delete(key)
    if (value !== undefined) out.push(`${key}=${quote(value)}`)
  }
  for (const [key, value] of pending) if (value !== undefined) out.push(`${key}=${quote(value)}`)
  return out.length === 0 ? '' : `${out.join('\n')}\n`
}

/** Atomic, private write. */
export function writeEnvText(path, text) {
  const temporary = `${path}.${process.pid}.tmp`
  writeFileSync(temporary, text, {mode: 0o600})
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
    label: 'Qwen 实时语音（集成）',
    settings: {PIPELINE_MODE: 'integrated', INTEGRATED_PROVIDER: 'qwen'},
    keys: [['DASHSCOPE_API_KEY', '阿里云百炼 DashScope API Key']],
  },
  volcengine: {
    label: '火山引擎 ASR/TTS + DeepSeek（级联）',
    settings: {PIPELINE_MODE: 'cascaded', CASCADE_ASR_PROVIDER: 'volcengine', CASCADE_TTS_PROVIDER: 'volcengine', CASCADE_LLM_PROVIDER: 'deepseek'},
    keys: [['DOUBAO_BIGMODEL_API_KEY', '火山引擎豆包语音 API Key'], ['DEEPSEEK_API_KEY', 'DeepSeek API Key']],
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
