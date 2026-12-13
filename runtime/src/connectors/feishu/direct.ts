import {object, type FeishuRun} from './cli.js'
import {FEISHU_DIRECT_SCOPES, messageText} from './index.js'
import type {FeishuSyncedValue} from './synced-credential.js'

// docs/specs/space-source-sync.md Phase 2: the computer pulls Feishu with the phone's synced login. lark-cli cannot take
// an imported user token, so these few reads go to the official endpoints directly (the phone's own,
// clients/flutter/lib/connectors/feishu/api.dart) and answer in the shapes the connector already parses.

export interface FeishuDirectCredential {
  /** The login to use; null once Feishu rejected it or it is gone. */
  value(): FeishuSyncedValue | null
  /** The login held here, rejected or not (for the app id an expired status names). */
  stored(): unknown
  write(value: FeishuSyncedValue): void | Promise<void>
  reject(value: FeishuSyncedValue): void
}
export interface FeishuDirectOptions {
  credential: FeishuDirectCredential
  /**
   * 17 §4: asked before every refresh, since a Feishu refresh token works once. `updated`: another device refreshed it
   * and the new value is already (or soon) here. Throws CredentialRefreshUnavailable when nobody may refresh now.
   */
  refresh: () => Promise<'refresh' | 'updated'>
  fetch?: typeof fetch
  now?: () => number
  timeoutMs?: number
}

/** Matches the connector's rejection pattern, so only this failure invalidates the login. */
export class FeishuDirectRejected extends Error {
  constructor() { super('Feishu rejected the credential (401 invalid token)') }
}
export const FEISHU_SYNCED_UNSUPPORTED = 'feishu_synced_mode_unsupported'

/** Open API codes meaning the user token itself is invalid or expired. */
const TOKEN_CODES = new Set([99991661, 99991663, 99991668, 99991677])
const MESSAGE = /^om_[A-Za-z0-9_-]{1,124}$/u
const CHAT = /^oc_[A-Za-z0-9_-]{1,128}$/u
const hosts = (brand: string): {accounts: string, open: string} => brand === 'lark'
  ? {accounts: 'accounts.larksuite.com', open: 'open.larksuite.com'} : {accounts: 'accounts.feishu.cn', open: 'open.feishu.cn'}
const flag = (args: readonly string[], name: string): string | undefined => {
  const i = args.indexOf(name)
  return i < 0 ? undefined : args[i + 1]
}
const seconds = (iso: string | undefined, round: (n: number) => number): string => {
  const ms = Date.parse(iso ?? '')
  if (!Number.isFinite(ms)) throw Error('Invalid Feishu time')
  return String(round(ms / 1000))
}
const ok = (data: unknown): string => JSON.stringify({code: 0, data})

export function createFeishuDirectRunner(options: FeishuDirectOptions): FeishuRun {
  const now = options.now ?? Date.now, fetcher = options.fetch ?? fetch, timeoutMs = options.timeoutMs ?? 30_000
  let refreshing: Promise<FeishuSyncedValue> | null = null

  async function request(url: URL, init: RequestInit, signal?: AbortSignal): Promise<{status: number, body: Record<string, unknown>}> {
    const timeout = AbortSignal.timeout(timeoutMs)
    let response: Response
    // Never attach a body or token to an error: only the status says what happened.
    try { response = await fetcher(url, {...init, redirect: 'manual', signal: signal ? AbortSignal.any([signal, timeout]) : timeout}) }
    catch { signal?.throwIfAborted(); throw Error('feishu_network_unavailable') }
    const text = await response.text().catch(() => { throw Error('feishu_network_unavailable') })
    if (text.length > 2_000_000) throw Error('Feishu output limit exceeded')
    let body: Record<string, unknown> = {}
    try { if (text.trim()) body = object(JSON.parse(text)) } catch { body = {} }
    return {status: response.status, body}
  }

  /** 17 §4: one refresh at a time, and only after the Space said this device refreshes. */
  function refreshed(used: FeishuSyncedValue, signal?: AbortSignal): Promise<FeishuSyncedValue> {
    refreshing ??= (async () => {
      if (used.refresh_expires_at <= now()) { options.credential.reject(used); throw new FeishuDirectRejected() }
      const decision = await options.refresh()
      const current = options.credential.value()
      if (current === null) throw new FeishuDirectRejected()
      // Another device refreshed (or the Space's newer value landed while this one waited): use it.
      if (decision === 'updated' || current.refresh_token !== used.refresh_token) {
        if (current.expires_at > now() + 60_000) return current
        throw Error('feishu_refresh_pending')
      }
      const {status, body} = await request(new URL(`https://${hosts(current.brand).accounts}/oauth/v3/token`), {method: 'POST',
        headers: {'content-type': 'application/x-www-form-urlencoded'},
        body: new URLSearchParams({grant_type: 'refresh_token', refresh_token: current.refresh_token, client_id: current.app_id, client_secret: current.app_secret}).toString()}, signal)
      if (status >= 500 || status === 429) throw Error('feishu_refresh_unavailable')
      if (status !== 200 || body.error !== undefined || typeof body.access_token !== 'string' || typeof body.refresh_token !== 'string'
        || !Number.isSafeInteger(body.expires_in) || !Number.isSafeInteger(body.refresh_token_expires_in)) {
        // An explicit refusal of the refresh token; anything else malformed proves nothing.
        if (status >= 400 && status < 500 || typeof body.error === 'string') { options.credential.reject(current); throw new FeishuDirectRejected() }
        throw Error('feishu_refresh_unavailable')
      }
      // Only the scopes this connector reads with: the answer names every scope the app was ever granted, which can push the
      // family past the credentials log's 16 KiB value limit and keep it from the other devices.
      const granted = typeof body.scope === 'string' && body.scope.trim() ? body.scope.split(/\s+/u) : current.scopes
      const scopes = FEISHU_DIRECT_SCOPES.filter(scope => granted.includes(scope))
      const next: FeishuSyncedValue = {...current, access_token: body.access_token, refresh_token: body.refresh_token, scopes,
        expires_at: now() + (body.expires_in as number) * 1000, refresh_expires_at: now() + (body.refresh_token_expires_in as number) * 1000}
      await options.credential.write(next)
      return next
    })().finally(() => { refreshing = null })
    return refreshing
  }

  async function current(signal?: AbortSignal): Promise<FeishuSyncedValue> {
    const value = options.credential.value()
    if (value === null) throw new FeishuDirectRejected()
    return value.expires_at > now() + 60_000 ? value : refreshed(value, signal)
  }

  /** A GET on the Open API with the user token; data on success. */
  async function get(path: string, query: [string, string][], signal?: AbortSignal, retried = false): Promise<Record<string, unknown>> {
    const value = await current(signal)
    const url = new URL(`https://${hosts(value.brand).open}${path}`)
    for (const [key, v] of query) url.searchParams.append(key, v)
    const {status, body} = await request(url, {method: 'GET', headers: {authorization: `Bearer ${value.access_token}`}}, signal)
    if (status === 401 || status === 403 || TOKEN_CODES.has(body.code as number)) {
      // A newer value may have arrived from the Space while this request ran.
      if (!retried && options.credential.value()?.access_token !== value.access_token) return get(path, query, signal, true)
      options.credential.reject(value)
      throw new FeishuDirectRejected()
    }
    if (status === 429) throw Error('feishu_rate_limited')
    // The Open API code names the failure (99991400 rate limit, 99991672 missing scope); never the body itself.
    if (status !== 200 || body.code !== 0 || !body.data || typeof body.data !== 'object') throw Error(`Invalid or failed Feishu response (status ${status}${Number.isSafeInteger(body.code) ? `, code ${String(body.code)}` : ''})`)
    return object(body.data)
  }

  async function status(signal?: AbortSignal): Promise<string> {
    const expired = (): string => {
      const stored = options.credential.stored() as {app_id?: unknown} | null
      return JSON.stringify({appId: typeof stored?.app_id === 'string' ? stored.app_id : '', identities: {user: {openId: '', status: 'expired', tokenStatus: 'expired', verified: false}}})
    }
    let user: Record<string, unknown>
    try { user = await get('/open-apis/authen/v1/user_info', [], signal) } catch (error) {
      if (error instanceof FeishuDirectRejected) return expired()
      throw error
    }
    const value = options.credential.value()
    if (value === null) return expired()
    return JSON.stringify({appId: value.app_id, identities: {user: {openId: typeof user.open_id === 'string' ? user.open_id : '',
      tenantKey: typeof user.tenant_key === 'string' ? user.tenant_key : value.tenant_key ?? null, name: typeof user.name === 'string' ? user.name : value.name ?? '',
      scopes: value.scopes, status: 'authenticated', tokenStatus: 'valid', verified: true}}})
  }

  return async (args, runOptions = {}) => {
    const signal = runOptions.signal, key = args.slice(0, 2).join(' ')
    if (args[0] === '--version') return '1.0.69 (direct)'
    if (key === 'auth status') return status(signal)
    // Forgetting the synced login is local: the phone's login is never revoked from here.
    if (key === 'auth logout') return JSON.stringify({ok: true})
    if (key === 'im +chat-list') {
      const page = flag(args, '--page-token')
      // Most recently active first, as the CLI's `--sort active_time`: a capped read takes the chats in use.
      return ok(await get('/open-apis/im/v1/chats', [['page_size', '50'], ['sort_type', 'ByActiveTimeDesc'], ['types', 'p2p,group'], ['user_id_type', 'open_id'], ...(page ? [['page_token', page] as [string, string]] : [])], signal))
    }
    if (key === 'im +chat-messages-list') {
      const chat = flag(args, '--chat-id'), order = flag(args, '--order'), page = flag(args, '--page-token')
      if (!chat || !CHAT.test(chat) || (order !== 'asc' && order !== 'desc')) throw Error('Invalid Feishu message query')
      return ok(await get('/open-apis/im/v1/messages', [['container_id_type', 'chat'], ['container_id', chat], ['page_size', '50'],
        ['sort_type', order === 'desc' ? 'ByCreateTimeDesc' : 'ByCreateTimeAsc'], ['start_time', seconds(flag(args, '--start'), Math.floor)],
        ['end_time', seconds(flag(args, '--end'), Math.ceil)], ...(page ? [['page_token', page] as [string, string]] : [])], signal))
    }
    if (key === 'api GET' && args[2] === '/open-apis/im/v1/messages' && args[3] === '--params') {
      const query = object(JSON.parse(args[4] ?? ''))
      return ok(await get('/open-apis/im/v1/messages', Object.entries(query).map(([k, v]) => [k, String(v)]), signal))
    }
    if (key === 'api GET' && /^\/open-apis\/im\/v1\/messages\/om_[A-Za-z0-9_-]+$/u.test(args[2] ?? '')) {
      return ok(await get(args[2]!, [], signal))
    }
    if (key === 'im +messages-mget') {
      const ids = (flag(args, '--message-ids') ?? '').split(',')
      if (ids.length > 50 || ids.some(id => !MESSAGE.test(id))) throw Error('Invalid Feishu message IDs')
      const data = await get('/open-apis/im/v1/messages/mget', [...ids.map(id => ['message_ids', id] as [string, string]), ['user_id_type', 'open_id']], signal)
      const items = Array.isArray(data.items) ? data.items : []
      // The CLI's shape: rendered text in `content`.
      return ok({messages: items.map(item => {
        const row = object(item)
        let content = ''
        try { content = messageText(row) ?? '' } catch { content = '' }
        return {...row, content}
      })})
    }
    throw Error(FEISHU_SYNCED_UNSUPPORTED)
  }
}
