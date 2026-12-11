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

const deps = (messages: WindowMessage[], seen: WindowQuery[] = []) => ({
  recipients: () => ({'https://api.example.com/v1|m1': 'consumer-1'}),
  now: () => NOW,
  messageWindow: async (query: WindowQuery) => { seen.push(query); return {messages, next: null, omitted: 2} },
})

test('the desktop publishes source_read as a valid read-only tool', () => {
  const tools = desktopPeerTools()
  assert.ok(deviceTools(tools))
  assert.deepEqual(tools.tools.map(t => [t.name, t.readonly]), [[SOURCE_READ_TOOL, true]])
})

test('a recipient this desktop has no grant for gets nothing', async () => {
  await assert.rejects(serveSourceRead(deps([message(1)]), {recipient: 'https://other|m9'}), (e: unknown) => e instanceof DeviceCallError && e.code === 'not_authorized')
})

test('reads the last 7 days for the granted consumer and reports coverage', async () => {
  const seen: WindowQuery[] = []
  const result = await serveSourceRead(deps([message(1), message(2)], seen), {recipient: 'https://api.example.com/v1|m1'}) as Record<string, any>
  assert.deepEqual(seen[0]!.providers, ['consumer-1'])
  assert.equal(seen[0]!.before, new Date(NOW).toISOString())
  assert.equal(seen[0]!.since, new Date(NOW - 7 * 86_400_000).toISOString())
  assert.equal(result.messages.length, 2)
  assert.equal(result.messages[0].text, '第 1 条')
  // The connector's own ids never leave: the conversation is an opaque label.
  assert.match(result.messages[0].conversation, /^c[0-9a-f]{8}$/u)
  assert.equal(result.next_cursor, null)
  assert.equal(result.coverage.complete, true)
  assert.equal(result.coverage.omitted, 2)
})

test('a window reaching past the 30-day retention says it is incomplete; over 31 days is refused', async () => {
  const since = new Date(NOW - 31 * 86_400_000).toISOString()
  const result = await serveSourceRead(deps([]), {recipient: 'https://api.example.com/v1|m1', since}) as Record<string, any>
  assert.equal(result.coverage.complete, false)
  await assert.rejects(serveSourceRead(deps([]), {recipient: 'https://api.example.com/v1|m1', since: new Date(NOW - 40 * 86_400_000).toISOString()}),
    (e: unknown) => e instanceof DeviceCallError && e.code === 'invalid_params')
})

test('a page over budget ends early and its cursor starts at the first message left out', async () => {
  const long = Array.from({length: 120}, (_, i) => message(i, 'x'.repeat(1_000)))
  const seen: WindowQuery[] = []
  const first = await serveSourceRead(deps(long, seen), {recipient: 'https://api.example.com/v1|m1'}) as Record<string, any>
  assert.ok(first.messages.length > 0 && first.messages.length < 120)
  assert.equal(typeof first.next_cursor, 'string')
  await serveSourceRead(deps(long, seen), {recipient: 'https://api.example.com/v1|m1', cursor: first.next_cursor})
  assert.equal(seen[1]!.since, long[first.messages.length]!.observed_at)
})

test('unknown parameters and a forged cursor are invalid', async () => {
  await assert.rejects(serveSourceRead(deps([]), {recipient: 'https://api.example.com/v1|m1', extra: 1}), (e: unknown) => e instanceof DeviceCallError && e.code === 'invalid_params')
  await assert.rejects(serveSourceRead(deps([]), {recipient: 'https://api.example.com/v1|m1', cursor: 'not-json'}), (e: unknown) => e instanceof DeviceCallError && e.code === 'invalid_params')
})

test('the first page pulls Feishu on demand and filters by source; an unavailable pull leaves coverage partial', async () => {
  const seen: WindowQuery[] = [], pulls: {since: string; before: string; budget: number}[] = []
  let outcome: {provider: string; status: 'fresh' | 'partial' | 'unavailable'; code?: string} = {provider: 'feishu', status: 'fresh'}
  const withRefresh = {...deps([message(1)], seen), refresh: async (window: {since: string; before: string}, budget: number) => { pulls.push({...window, budget}); return [outcome] }}
  const fresh = await serveSourceRead(withRefresh, {recipient: 'https://api.example.com/v1|m1', source: 'feishu'}) as {coverage: {complete: boolean; fetch: unknown}}
  assert.equal(pulls.length, 1)
  assert.ok(pulls[0]!.budget < 5_000, 'inside a served call')
  assert.equal(seen[0]!.origin, 'feishu')
  assert.deepEqual(fresh.coverage.fetch, [outcome])
  outcome = {provider: 'feishu', status: 'unavailable', code: 'login_required'}
  const stale = await serveSourceRead(withRefresh, {recipient: 'https://api.example.com/v1|m1'}) as {coverage: {complete: boolean}}
  assert.equal(stale.coverage.complete, false)
  assert.equal(seen[1]!.origin, undefined, 'no source reads every source')
  await serveSourceRead(withRefresh, {recipient: 'https://api.example.com/v1|m1', source: 'phone'})
  assert.equal(pulls.length, 2, 'phone chats need no pull')
})
