import {createHash, randomBytes} from 'node:crypto'
import {mkdir, readFile, rename, writeFile} from 'node:fs/promises'
import {dirname} from 'node:path'

// 17-credential-sync-spec.md §2 and §5 on the desktop's main process: which saved keys and accounts the Space's
// `credentials` log carries, in the log's form, and what a value arriving from the log changes here. The runtime
// runs the log; main owns the settings file and the ChatGPT accounts. Ids mirror runtime/src/ledger-v2/credentials-log.ts.

/** 17 §2: the fixed endpoints the desktop keeps a key slot for. */
export const API_KEY_SLOTS = Object.freeze({
  'https://api.deepseek.com': 'deepseekApiKey',
  'https://dashscope.aliyuncs.com/compatible-mode/v1': 'dashscopeApiKey',
  'https://api.openai.com/v1': 'openaiApiKey',
  'https://generativelanguage.googleapis.com/v1beta/openai': 'geminiApiKey',
  'https://api.stepfun.com/v1': 'stepfunApiKey',
  'https://ark.cn-beijing.volces.com/api/v3': 'arkApiKey',
  'https://openrouter.ai/api/v1': 'openrouterApiKey',
})
export const CONNECTOR_SLOTS = Object.freeze({github: 'githubToken', tavily: 'tavilyApiKey', composio: 'composioApiKey'})

const hash16 = text => createHash('sha256').update(text, 'utf8').digest('hex').slice(0, 16)
export const apiKeyId = endpoint => `api_key.${hash16(endpoint)}`
export const chatGptId = subject => `chatgpt.${hash16(subject)}`
export const connectorId = name => `connector.${name}`

const token = value => typeof value === 'string' && value.trim() !== '' && value.length <= 8192 && !/[\u0000-\u001f\u007f]/u.test(value)
const record = value => value !== null && typeof value === 'object' && !Array.isArray(value)

/** A ChatGPT account as the log carries it, from main's account record; null when it holds no tokens. */
export function chatGptValue(account) {
  if (!record(account) || !token(account.subject) || !token(account.clientId) || !token(account.accessToken) || !Number.isFinite(account.expiresAt)) return null
  return {subject: account.subject, ...(typeof account.email === 'string' ? {email: account.email} : {}), clientId: account.clientId,
    accessToken: account.accessToken, ...(token(account.refreshToken) ? {refreshToken: account.refreshToken} : {}),
    ...(token(account.idToken) ? {idToken: account.idToken} : {}), scopes: Array.isArray(account.scopes) ? account.scopes.filter(s => typeof s === 'string') : [], expiresAt: account.expiresAt}
}

/**
 * This desktop's synced credentials in log form. `secrets` is the saved keys in the clear (settings only, never
 * the environment or a dotenv file); `githubAuth` decides whether the GitHub token is this desktop's to share.
 */
export function localCredentials({secrets = {}, githubAuth = 'token', chatgpt = []} = {}) {
  const out = {}
  for (const [endpoint, slot] of Object.entries(API_KEY_SLOTS)) {
    if (token(secrets[slot])) out[apiKeyId(endpoint)] = {kind: 'api_key', value: {endpoint, key: secrets[slot]}}
  }
  for (const [name, slot] of Object.entries(CONNECTOR_SLOTS)) {
    if (name === 'github' && githubAuth !== 'token') continue
    if (token(secrets[slot])) out[connectorId(name)] = {kind: 'connector', value: {token: secrets[slot]}}
  }
  for (const account of chatgpt) {
    const value = chatGptValue(account)
    if (value) out[chatGptId(value.subject)] = {kind: 'chatgpt', value}
  }
  return out
}

/** Ids this desktop holds no value for by choice: their absence is not a removal (GitHub through `gh`). */
export const unmanagedCredentials = ({githubAuth = 'token'} = {}) => githubAuth === 'token' ? [] : [connectorId('github')]

/**
 * What values arriving from the log change here: `secrets` is a settings patch (an empty string clears a slot),
 * `upsert` ChatGPT accounts to store, `remove` ChatGPT subjects to drop. Values this desktop has no place for, or
 * that do not check out, are left out (17 §3).
 */
export function planCredentialWrites(values, {githubAuth = 'token', current = {}} = {}) {
  const slotById = new Map(Object.entries(API_KEY_SLOTS).map(([endpoint, slot]) => [apiKeyId(endpoint), {slot, endpoint}]))
  const connectorById = new Map(Object.entries(CONNECTOR_SLOTS).map(([name, slot]) => [connectorId(name), {slot, name}]))
  const secrets = {}, upsert = [], remove = []
  for (const [id, entry] of Object.entries(record(values) ? values : {})) {
    const value = entry === null ? null : entry?.value
    if (slotById.has(id)) {
      const {slot, endpoint} = slotById.get(id)
      if (value === null) secrets[slot] = ''
      else if (entry.kind === 'api_key' && value?.endpoint === endpoint && token(value.key) && value.key.length <= 4096) secrets[slot] = value.key
    } else if (connectorById.has(id)) {
      const {slot, name} = connectorById.get(id)
      if (name === 'github' && githubAuth !== 'token') continue
      if (value === null) secrets[slot] = ''
      else if (entry.kind === 'connector' && token(value?.token) && value.token.length <= 4096) secrets[slot] = value.token
    } else if (id.startsWith('chatgpt.')) {
      if (value === null) {
        const subject = Object.keys(current).find(s => chatGptId(s) === id)
        if (subject) remove.push(subject)
      } else if (entry.kind === 'chatgpt') {
        const account = chatGptValue(value)
        if (account && chatGptId(account.subject) === id) upsert.push(account)
      }
    }
  }
  return {secrets, upsert, remove}
}

/**
 * 17 §5: the key the runtime seals its credentials engine file with, kept sealed by the OS keychain. Null when the
 * keychain is unavailable: then the desktop does not sync credentials.
 */
export async function spaceCredentialsKey(file, codec) {
  if (!codec.available()) return null
  try {
    const key = Buffer.from(codec.decrypt(await readFile(file)), 'base64')
    // Damaged: never replaced, which would lose the engine file sealed with it.
    return key.length === 32 ? key.toString('base64') : null
  } catch (error) {
    if (error.code !== 'ENOENT') return null
  }
  const key = randomBytes(32).toString('base64')
  await mkdir(dirname(file), {recursive: true, mode: 0o700})
  const temporary = `${file}.${randomBytes(6).toString('hex')}.tmp`
  await writeFile(temporary, codec.encrypt(key), {mode: 0o600, flag: 'wx'})
  await rename(temporary, file)
  return key
}
