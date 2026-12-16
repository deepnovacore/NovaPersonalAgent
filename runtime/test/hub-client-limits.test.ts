import {test} from 'node:test'
import assert from 'node:assert/strict'
import {HubClient, HubFailure, HubSession, retryAfterSeconds} from '../src/ledger-v2/hub-client.js'
import {KeyPairs} from '../src/ledger-v2/sync-crypto.js'

const json = (status: number, value: unknown, headers: Record<string, string> = {}) =>
  new Response(JSON.stringify(value), {status, headers: {'content-type': 'application/json', ...headers}})

test('a rate-limited answer carries the Retry-After the hub sent', async () => {
  const client = new HubClient('https://hub.example', async () => json(429, {error: 'rate_limited'}, {'retry-after': '42'}))
  const failure = await client.request('GET', '/v1/chain?space=s').catch((error: unknown) => error)
  assert.ok(failure instanceof HubFailure)
  assert.equal(failure.code, 'rate_limited')
  assert.equal(failure.retryAfter, 42)
})

test('a 429 from a proxy in front of the hub, without its JSON, is still rate_limited', async () => {
  const client = new HubClient('https://hub.example', async () => new Response('<html>busy</html>', {status: 429, headers: {'retry-after': '7'}}))
  const failure = await client.request('GET', '/v1/chain?space=s').catch((error: unknown) => error) as HubFailure
  assert.equal(failure.code, 'rate_limited')
  assert.equal(failure.retryAfter, 7)
})

test('a proxy 429 with JSON of its own shape is still rate_limited, with its wait', async () => {
  for (const body of [{message: 'Too Many Requests'}, {error: {code: 429, message: 'slow down'}}]) {
    const client = new HubClient('https://hub.example', () => Promise.resolve(json(429, body, {'retry-after': '30'})))
    const failure = await client.request('GET', '/v1/chain?space=s').catch((error: unknown) => error) as HubFailure
    assert.equal(failure.code, 'rate_limited')
    assert.equal(failure.retryAfter, 30)
  }
})

test('Retry-After reads seconds and HTTP dates', () => {
  assert.equal(retryAfterSeconds(null), undefined)
  assert.equal(retryAfterSeconds('120'), 120)
  assert.equal(retryAfterSeconds(new Date(90_000).toUTCString(), 0), 90)
  assert.equal(retryAfterSeconds('soon'), undefined)
  assert.equal(retryAfterSeconds('45, 90'), 45)
  assert.equal(retryAfterSeconds('9'.repeat(40)), undefined)
})

test('calls made at the same time share one login', async () => {
  let challenges = 0
  const client = new HubClient('https://hub.example', async (input, init) => {
    const path = new URL(input instanceof Request ? input.url : input).pathname
    if (path === '/v1/auth/challenge') {
      challenges++
      await new Promise(resolve => setTimeout(resolve, 10))
      return json(200, {id: `c${challenges}`, nonce: 'n', space: 's', device: 'd', epoch: 1, expiresAt: 1})
    }
    if (path === '/v1/auth/session') return json(200, {token: 't'})
    assert.equal((init?.headers as Record<string, string>).authorization, 'Bearer t')
    return json(200, {ok: true})
  })
  const session = new HubSession(client, 's', 'd', KeyPairs.generate())
  await Promise.all([session.call('GET', '/v1/a'), session.call('GET', '/v1/b'), session.liveToken()])
  assert.equal(challenges, 1)
})
