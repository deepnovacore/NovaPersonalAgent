import assert from 'node:assert/strict'
import test from 'node:test'
import {parseFeishuJson} from '../src/connectors/feishu/cli.js'
import {createFeishuDirectRunner, FEISHU_SYNCED_UNSUPPORTED, type FeishuDirectCredential} from '../src/connectors/feishu/direct.js'
import type {FeishuSyncedValue} from '../src/connectors/feishu/synced-credential.js'

const NOW = Date.parse('2026-12-11T00:00:00Z')
const login = (over: Partial<FeishuSyncedValue> = {}): FeishuSyncedValue => ({brand: 'feishu', app_id: 'cli_app', app_secret: 'secret', open_id: 'ou_self', tenant_key: 't1', name: 'Me',
  access_token: 'u-1', expires_at: NOW + 3_600_000, refresh_token: 'r-1', refresh_expires_at: NOW + 30 * 86_400_000, scopes: ['offline_access', 'im:chat:read', 'im:message:readonly'], ...over})

function slot(initial: FeishuSyncedValue): FeishuDirectCredential & {current: FeishuSyncedValue, rejected: boolean, writes: FeishuSyncedValue[]} {
  const s = {current: initial, rejected: false, writes: [] as FeishuSyncedValue[],
    value: () => s.rejected ? null : s.current, stored: () => s.current,
    write: (value: FeishuSyncedValue) => { s.writes.push(value); s.current = value; s.rejected = false },
    reject: (value: FeishuSyncedValue) => { if (value.access_token === s.current.access_token) s.rejected = true }}
  return s
}
interface Call {method: string, url: URL, auth: string | null, body: string | null}
function server(answer: (call: Call) => {status?: number, body: unknown}): {calls: Call[], fetch: typeof fetch} {
  const calls: Call[] = []
  return {calls, fetch: (async (input: URL, init: RequestInit) => {
    const call = {method: String(init.method), url: new URL(String(input)), auth: new Headers(init.headers).get('authorization'), body: typeof init.body === 'string' ? init.body : null}
    calls.push(call)
    assert.equal(init.redirect, 'manual')
    const {status = 200, body} = answer(call)
    return new Response(JSON.stringify(body), {status})
  }) as unknown as typeof fetch}
}

test('every supported command is one official GET with the user token, in the shapes the connector parses', async () => {
  const s = slot(login())
  const {calls, fetch} = server(call => {
    if (call.url.pathname === '/open-apis/authen/v1/user_info') return {body: {code: 0, data: {open_id: 'ou_self', tenant_key: 't1', name: 'Me'}}}
    if (call.url.pathname === '/open-apis/im/v1/chats') return {body: {code: 0, data: {items: [{chat_id: 'oc_a', name: 'A'}], has_more: false}}}
    if (call.url.pathname === '/open-apis/im/v1/messages/mget') return {body: {code: 0, data: {items: [{message_id: 'om_1', msg_type: 'text', body: {content: JSON.stringify({text: 'hello'})}, sender: {id: 'ou_x', sender_type: 'user'}}]}}}
    return {body: {code: 0, data: {items: [], has_more: false}}}
  })
  const run = createFeishuDirectRunner({credential: s, refresh: () => { throw Error('no refresh') }, fetch, now: () => NOW})
  const status = parseFeishuJson(await run(['auth', 'status', '--json', '--verify']))
  assert.equal(status.appId, 'cli_app')
  assert.deepEqual((status.identities as {user: Record<string, unknown>}).user, {openId: 'ou_self', tenantKey: 't1', name: 'Me', scopes: s.current.scopes, status: 'authenticated', tokenStatus: 'valid', verified: true})
  assert.deepEqual(parseFeishuJson(await run(['im', '+chat-list', '--as', 'user', '--types', 'p2p,group', '--sort', 'active_time', '--format', 'json', '--page-size', '50', '--page-token', 'p2'])).items, [{chat_id: 'oc_a', name: 'A'}])
  await run(['im', '+chat-messages-list', '--as', 'user', '--chat-id', 'oc_a', '--start', '2026-12-01T00:00:00.000Z', '--end', '2026-12-10T00:00:00.500Z', '--order', 'desc', '--page-size', '50', '--format', 'json', '--no-reactions'])
  await run(['api', 'GET', '/open-apis/im/v1/messages', '--params', JSON.stringify({container_id_type: 'chat', container_id: 'oc_a', start_time: '1', end_time: '2', sort_type: 'ByCreateTimeAsc', page_size: 50}), '--as', 'user', '--format', 'json'])
  await run(['api', 'GET', '/open-apis/im/v1/messages/om_1', '--as', 'user', '--format', 'json'])
  const mget = parseFeishuJson(await run(['im', '+messages-mget', '--message-ids', 'om_1,om_2', '--as', 'user', '--no-reactions', '--format', 'json']))
  assert.equal((mget.messages as {content: string}[])[0]!.content, 'hello')
  assert.ok(calls.every(call => call.method === 'GET' && call.url.host === 'open.feishu.cn' && call.auth === 'Bearer u-1'))
  assert.deepEqual(calls.map(call => call.url.pathname), ['/open-apis/authen/v1/user_info', '/open-apis/im/v1/chats', '/open-apis/im/v1/messages', '/open-apis/im/v1/messages', '/open-apis/im/v1/messages/om_1', '/open-apis/im/v1/messages/mget'])
  assert.equal(calls[1]!.url.searchParams.get('page_token'), 'p2')
  const list = calls[2]!.url.searchParams
  assert.deepEqual([list.get('container_id'), list.get('sort_type'), list.get('start_time'), list.get('end_time'), list.get('page_size')], ['oc_a', 'ByCreateTimeDesc', String(Date.parse('2026-12-01T00:00:00Z') / 1000), String(Date.parse('2026-12-10T00:00:01Z') / 1000), '50'])
  assert.equal(calls[3]!.url.searchParams.get('sort_type'), 'ByCreateTimeAsc')
  assert.deepEqual(calls[5]!.url.searchParams.getAll('message_ids'), ['om_1', 'om_2'])
  // Forgetting is local; nothing else is served.
  assert.deepEqual(JSON.parse(await run(['auth', 'logout', '--json'])), {ok: true})
  assert.equal(calls.length, 6)
  for (const args of [['im', '+messages-send', '--as', 'bot'], ['event', 'consume', 'card.action.trigger'], ['auth', 'login', '--scope', 'x'], ['config', 'init', '--new']]) {
    await assert.rejects(run(args), new RegExp(FEISHU_SYNCED_UNSUPPORTED))
  }
})

test('an expiring token asks the Space first; updated takes the other device\'s token without a refresh request', async () => {
  const s = slot(login({expires_at: NOW + 10_000}))
  const {calls, fetch} = server(() => ({body: {code: 0, data: {open_id: 'ou_self'}}}))
  const decisions: string[] = []
  const run = createFeishuDirectRunner({credential: s, fetch, now: () => NOW, refresh: async () => {
    decisions.push('asked')
    // The phone's refreshed value lands while this device waits.
    s.current = login({access_token: 'u-phone', refresh_token: 'r-phone'})
    return 'updated'
  }})
  await run(['auth', 'status', '--json', '--verify'])
  assert.deepEqual(decisions, ['asked'])
  assert.deepEqual(calls.map(call => call.url.pathname), ['/open-apis/authen/v1/user_info'])
  assert.equal(calls[0]!.auth, 'Bearer u-phone')
  assert.equal(s.writes.length, 0)
})

test('refresh: decided first, then one token request, and the new token is written to the slot', async () => {
  const s = slot(login({expires_at: NOW - 1}))
  const order: string[] = []
  const {calls, fetch} = server(call => {
    order.push(call.url.pathname)
    if (call.url.pathname === '/oauth/v3/token') return {body: {code: 0, access_token: 'u-2', refresh_token: 'r-2', expires_in: 7200, refresh_token_expires_in: 604800, scope: 'offline_access im:chat:read im:message:readonly ' + Array.from({length: 600}, (_, i) => `contact:user.employee_id:readonly_${i}`).join(' '), token_type: 'Bearer'}}
    return {body: {code: 0, data: {items: [], has_more: false}}}
  })
  const run = createFeishuDirectRunner({credential: s, fetch, now: () => NOW, refresh: async () => { order.push('decide'); return 'refresh' }})
  await Promise.all([run(['api', 'GET', '/open-apis/im/v1/messages/om_1', '--as', 'user', '--format', 'json']), run(['api', 'GET', '/open-apis/im/v1/messages/om_2', '--as', 'user', '--format', 'json'])])
  assert.deepEqual(order.slice(0, 2), ['decide', '/oauth/v3/token'])
  assert.equal(order.filter(step => step === 'decide').length, 1)
  const token = calls.find(call => call.url.pathname === '/oauth/v3/token')!
  assert.equal(token.url.host, 'accounts.feishu.cn')
  assert.equal(token.method, 'POST')
  assert.deepEqual(Object.fromEntries(new URLSearchParams(token.body!)), {grant_type: 'refresh_token', refresh_token: 'r-1', client_id: 'cli_app', client_secret: 'secret'})
  assert.equal(s.writes.length, 1)
  assert.deepEqual({...s.current}, {...login(), access_token: 'u-2', refresh_token: 'r-2', expires_at: NOW + 7_200_000, refresh_expires_at: NOW + 604_800_000})
  // Every scope the app was ever granted would push the family past the credentials log's value limit: only the read scopes stay.
  assert.deepEqual(s.current.scopes, ['offline_access', 'im:chat:read', 'im:message:readonly'])
  assert.ok(calls.filter(call => call.url.pathname.startsWith('/open-apis')).every(call => call.auth === 'Bearer u-2'))
})

test('only an explicit rejection marks the login rejected; a network failure or a refresh nobody may make does not', async () => {
  // Network down: a plain failure, the login stays.
  const offline = slot(login())
  const down = createFeishuDirectRunner({credential: offline, now: () => NOW, refresh: async () => 'refresh', fetch: (async () => { throw TypeError('fetch failed') }) as unknown as typeof fetch})
  await assert.rejects(down(['auth', 'status', '--json', '--verify']), /feishu_network_unavailable/)
  assert.equal(offline.rejected, false)
  // The Space could not decide: this round is skipped, nothing is requested.
  const waiting = slot(login({expires_at: NOW - 1})), none = server(() => ({body: {}}))
  const skip = createFeishuDirectRunner({credential: waiting, now: () => NOW, fetch: none.fetch, refresh: async () => { throw Error('credential_refresh_unavailable') }})
  await assert.rejects(skip(['auth', 'status', '--json', '--verify']), /credential_refresh_unavailable/)
  assert.equal(none.calls.length, 0)
  assert.equal(waiting.rejected, false)
  // A 401: rejected, and status says expired rather than failing.
  const refused = slot(login()), unauthorized = server(() => ({status: 401, body: {code: 99991663, msg: 'invalid access token'}}))
  const run = createFeishuDirectRunner({credential: refused, now: () => NOW, fetch: unauthorized.fetch, refresh: async () => 'refresh'})
  const status = parseFeishuJson(await run(['auth', 'status', '--json', '--verify']))
  assert.equal(refused.rejected, true)
  assert.deepEqual(status, {appId: 'cli_app', identities: {user: {openId: '', status: 'expired', tokenStatus: 'expired', verified: false}}})
  await assert.rejects(run(['api', 'GET', '/open-apis/im/v1/messages/om_1', '--as', 'user', '--format', 'json']), /401 invalid token/)
  // A refused refresh token.
  const stale = slot(login({expires_at: NOW - 1})), grant = server(() => ({status: 400, body: {error: 'invalid_grant'}}))
  const refresh = createFeishuDirectRunner({credential: stale, now: () => NOW, fetch: grant.fetch, refresh: async () => 'refresh'})
  await assert.rejects(refresh(['api', 'GET', '/open-apis/im/v1/messages/om_1', '--as', 'user', '--format', 'json']), /401 invalid token/)
  assert.equal(stale.rejected, true)
})
