import {test} from 'node:test'
import assert from 'node:assert/strict'
import {DeviceCallError} from '../src/ledger-v2/device-calls.js'
import type {WindowQuery, WindowMessage} from '../src/memory-substrate/message-window.js'
import {desktopPeerTools, serveSourceRead, SOURCE_READ_TOOL} from '../src/personal-agent/source-read-peer.js'
import {deviceTools} from '../src/personal-agent/settings-sync.js'

// The desktop's published `source_read` (board connector-read-1211): a provider-neutral time window of synced messages,
// released only to a model this desktop's grants name.

const NOW = Date.parse('2026-12-11T10:00:00.000Z')
const message = (i: number, text = `第 ${i} 条`): WindowMessage => ({evidence_id: `e${i}`, kind: 'im', observed_at: new Date(NOW - (100 - i) * 60_000).toISOString(),
  text, group: 'personal:u:feishu:oc_1', sender: '小王', sender_kind: 'person', self: false})

// Keyset pages over (observed_at, evidence_id), as the store reads them.
const deps = (messages: WindowMessage[], seen: WindowQuery[] = [], omitted = 0) => ({
  recipients: () => ({'https://api.example.com/v1|m1': 'consumer-1'}),
  now: () => NOW,
  messageWindow: async (query: WindowQuery) => {
    seen.push(query)
    const key = (m: WindowMessage) => [Date.parse(m.observed_at), m.evidence_id] as const
    const sorted = [...messages].sort((a, b) => key(a)[0] - key(b)[0] || (key(a)[1] < key(b)[1] ? -1 : 1))
    const rest = query.after ? sorted.filter(m => key(m)[0] > query.after!.at || key(m)[0] === query.after!.at && key(m)[1] > query.after!.id) : sorted
    const limit = query.limit ?? 500, page = rest.slice(0, limit), last = page.at(-1)
    return {messages: page, next: rest.length > limit && last ? {at: key(last)[0], id: last.evidence_id} : null, omitted: query.after ? 0 : omitted}
  },
})

test('the desktop publishes source_read as a valid read-only tool', () => {
  const tools = desktopPeerTools()
  assert.ok(deviceTools(tools))
  assert.deepEqual(tools.tools.map(t => [t.name, t.readonly]), [[SOURCE_READ_TOOL, true]])
})

test('a recipient this desktop has no grant for gets nothing when this desktop has no model either', async () => {
  await assert.rejects(serveSourceRead(deps([message(1)]), {recipient: 'https://other|m9'}), (e: unknown) => e instanceof DeviceCallError && e.code === 'not_authorized')
  await assert.rejects(serveSourceRead({...deps([message(1)]), fallbackConsumer: () => undefined}, {recipient: 'https://other|m9'}), (e: unknown) => e instanceof DeviceCallError && e.code === 'not_authorized')
})

test('a phone on another model reads what this desktop grants its own text model (12-12)', async () => {
  const seen: WindowQuery[] = []
  const result = await serveSourceRead({...deps([message(1)], seen), fallbackConsumer: () => 'desktop-text'}, {recipient: 'https://other|m9'}) as Record<string, any>
  assert.equal(result.messages.length, 1)
  assert.deepEqual(seen[0]!.providers, ['desktop-text'])
  // A model this desktop knows still reads under its own grants.
  const known: WindowQuery[] = []
  await serveSourceRead({...deps([message(1)], known), fallbackConsumer: () => 'desktop-text'}, {recipient: 'https://api.example.com/v1|m1'})
  assert.deepEqual(known[0]!.providers, ['consumer-1'])
})

test('reads the last 7 days for the granted consumer and reports coverage', async () => {
  const seen: WindowQuery[] = []
  const result = await serveSourceRead(deps([message(1), message(2)], seen), {recipient: 'https://api.example.com/v1|m1'}) as Record<string, any>
  const partly = await serveSourceRead(deps([message(1)], [], 2), {recipient: 'https://api.example.com/v1|m1'}) as Record<string, any>
  assert.equal(partly.coverage.complete, false, 'messages this model may not read leave the window incomplete')
  assert.equal(partly.coverage.omitted, 2)
  assert.deepEqual(seen[0]!.providers, ['consumer-1'])
  assert.equal(seen[0]!.before, new Date(NOW).toISOString())
  assert.equal(seen[0]!.since, new Date(NOW - 7 * 86_400_000).toISOString())
  assert.equal(result.messages.length, 2)
  assert.equal(result.messages[0].text, '第 1 条')
  // The connector's own ids never leave: the conversation is an opaque label.
  assert.match(result.messages[0].conversation, /^c[0-9a-f]{8}$/u)
  assert.equal(result.next_cursor, null)
  assert.equal(result.coverage.complete, true)
  assert.equal(result.coverage.omitted, 0)
  // Senders are named when known, never by a connector id; the user is `me`.
  assert.equal(result.messages[0].sender, '小王')
})

test('a window reaching past the 30-day retention says it is incomplete; over 31 days is refused', async () => {
  const since = new Date(NOW - 31 * 86_400_000).toISOString()
  const result = await serveSourceRead(deps([]), {recipient: 'https://api.example.com/v1|m1', since}) as Record<string, any>
  assert.equal(result.coverage.complete, false)
  await assert.rejects(serveSourceRead(deps([]), {recipient: 'https://api.example.com/v1|m1', since: new Date(NOW - 40 * 86_400_000).toISOString()}),
    (e: unknown) => e instanceof DeviceCallError && e.code === 'invalid_params')
})

test('pages over budget end on exact positions: same-instant messages are neither repeated nor skipped', async () => {
  // 120 long messages at one instant: far more than a page.
  const at = new Date(NOW - 3_600_000).toISOString()
  const long = Array.from({length: 120}, (_, i) => ({...message(i, '长'.repeat(1_000)), observed_at: at, evidence_id: `e${String(i).padStart(3, '0')}`}))
  const read: string[] = []
  let cursor: string | undefined, pages = 0, last: Record<string, any> = {}
  do {
    last = await serveSourceRead(deps(long), {recipient: 'https://api.example.com/v1|m1', ...(cursor ? {cursor} : {})}) as Record<string, any>
    read.push(...last.messages.map((m: {text: string; at: string}) => m.at))
    assert.ok(Buffer.byteLength(JSON.stringify(last)) < 70_000, 'a page stays within the frame')
    if (last.next_cursor) assert.equal(last.coverage.complete, false, 'more pages: not complete yet')
    cursor = last.next_cursor ?? undefined
    pages++
  } while (cursor && pages < 50)
  assert.equal(read.length, 120)
  assert.ok(pages > 1 && pages < 50)
  assert.equal(last.coverage.complete, true)
})

test('chats are named as the user sees them; unknown senders get an opaque label', async () => {
  const named = {...deps([{...message(1), sender: '0123456789ab'}, {...message(2), self: true}]), chatNames: () => ({'personal:u:feishu:oc_1': '项目群'})}
  const result = await serveSourceRead(named, {recipient: 'https://api.example.com/v1|m1'}) as Record<string, any>
  assert.equal(result.messages[0].conversation, '项目群')
  assert.match(result.messages[0].sender, /^p[0-9a-f]{8}$/u)
  assert.equal(result.messages[1].sender, 'me')
})

test('unknown parameters and a forged cursor are invalid', async () => {
  await assert.rejects(serveSourceRead(deps([]), {recipient: 'https://api.example.com/v1|m1', extra: 1}), (e: unknown) => e instanceof DeviceCallError && e.code === 'invalid_params')
  await assert.rejects(serveSourceRead(deps([]), {recipient: 'https://api.example.com/v1|m1', cursor: 'not-json'}), (e: unknown) => e instanceof DeviceCallError && e.code === 'invalid_params')
})

test('the first page pulls Feishu on demand and filters by source; an unavailable pull leaves coverage partial', async () => {
  const seen: WindowQuery[] = [], pulls: {since: string; before: string; budget: number}[] = []
  let outcome: {provider: string; status: 'fresh' | 'partial' | 'unavailable'; code?: string} = {provider: 'feishu', status: 'fresh'}
  const asked: boolean[] = []
  const withRefresh = {...deps([message(1)], seen), refresh: async (window: {since: string; before: string}, budget: number, options: {interactive: boolean}) => { pulls.push({...window, budget}); asked.push(options.interactive); return [outcome] }}
  const fresh = await serveSourceRead(withRefresh, {recipient: 'https://api.example.com/v1|m1', source: 'feishu'}) as {coverage: {complete: boolean; fetch: unknown}}
  assert.equal(pulls.length, 1)
  assert.ok(pulls[0]!.budget < 5_000, 'inside a served call')
  assert.equal(seen[0]!.origin, 'feishu')
  assert.deepEqual(fresh.coverage.fetch, [outcome])
  assert.deepEqual(asked, [false], 'a read is background unless the calling device says the user asked')
  await serveSourceRead(withRefresh, {recipient: 'https://api.example.com/v1|m1', source: 'feishu', interactive: true})
  assert.equal(asked.at(-1), true)
  outcome = {provider: 'feishu', status: 'unavailable', code: 'login_required'}
  const stale = await serveSourceRead(withRefresh, {recipient: 'https://api.example.com/v1|m1'}) as {coverage: {complete: boolean}}
  assert.equal(stale.coverage.complete, false)
  assert.equal(seen.at(-1)!.origin, undefined, 'no source reads every source')
  await serveSourceRead(withRefresh, {recipient: 'https://api.example.com/v1|m1', source: 'phone'})
  assert.equal(pulls.length, 3, 'phone chats need no pull')
})

test('a window first read while its pull was partial stays incomplete on every later page', async () => {
  const at = new Date(NOW - 3_600_000).toISOString()
  const long = Array.from({length: 120}, (_, i) => ({...message(i, '长'.repeat(1_000)), observed_at: at, evidence_id: `e${String(i).padStart(3, '0')}`}))
  const partial = {...deps(long), refresh: async () => [{provider: 'feishu', status: 'partial' as const}]}
  let cursor: string | undefined, last: Record<string, any> = {}, pages = 0
  do {
    last = await serveSourceRead(partial, {recipient: 'https://api.example.com/v1|m1', ...(cursor ? {cursor} : {})}) as Record<string, any>
    cursor = last.next_cursor ?? undefined
    pages++
  } while (cursor && pages < 50)
  assert.ok(pages > 1)
  assert.equal(last.coverage.complete, false, 'the last page still reports the partial pull')
})
