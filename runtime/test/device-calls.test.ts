import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {test} from 'node:test'
import {callAd, DeviceCallError, DeviceCalls, FRAME_LIMIT, type CallHandler} from '../src/ledger-v2/device-calls.js'
import type {LiveAck} from '../src/ledger-v2/live-channel.js'
import {openRecord, sealRecord, type JsonValue} from '../src/ledger-v2/sync-crypto.js'

const KEY = Buffer.alloc(32, 7)

/** Two devices on an in-memory hub: frames are delivered on the next tick, like the relay would. */
function pair(handlers: {a?: CallHandler, b?: CallHandler} = {}, clock = {now: 1_000_000}) {
  const online = new Set(['a', 'b'])
  const sent: {from: string, to: string, id: string, body: string}[] = []
  const calls = new Map<string, DeviceCalls>()
  const make = (device: string, handler: CallHandler) => new DeviceCalls({
    epoch: 3,
    async send(to: string, id: string, body: string): Promise<LiveAck> {
      if (!online.has(to)) return 'offline'
      sent.push({from: device, to, id, body})
      setImmediate(() => calls.get(to)?.receive({from: device, epoch: 3, id, body}))
      return 'sent'
    },
  }, () => ({space: 'sp1', device, epoch: 3, key: KEY}), handler, () => clock.now)
  const fallback: CallHandler = async (_from, method) => {
    if (method === 'ping') return {}
    throw new DeviceCallError('unknown_method')
  }
  calls.set('a', make('a', handlers.a ?? fallback))
  calls.set('b', make('b', handlers.b ?? fallback))
  return {a: calls.get('a')!, b: calls.get('b')!, online, sent, clock}
}

test('a call returns the callee value or its error code', async () => {
  const seen: [string, string, JsonValue][] = []
  const {a} = pair({b: async (from, method, params) => {
    seen.push([from, method, params])
    if (method === 'boom') throw new Error('internal detail')
    if (method === 'nothing') return undefined as unknown as JsonValue
    return {echo: params}
  }})
  assert.deepEqual(await a.call('b', 'echo', {x: [1, '日']}), {echo: {x: [1, '日']}})
  assert.deepEqual(seen, [['a', 'echo', {x: [1, '日']}]])
  await assert.rejects(a.call('b', 'boom', null), {code: 'failed'})
  assert.equal(await a.call('b', 'nothing', null), null)
  await assert.rejects(a.call('b', 'Bad-Method', null), {code: 'bad_method'})
})

test('offline, timeout, disconnect and too large end the call at once', async t => {
  // The call deadline is unreferenced; keep the loop alive while the test waits on it.
  const hold = setInterval(() => {}, 1000)
  t.after(() => clearInterval(hold))
  const {a, online} = pair({b: () => new Promise(() => {})})
  online.delete('b')
  await assert.rejects(a.call('b', 'ping', null), {code: 'offline'})
  online.add('b')
  await assert.rejects(a.call('b', 'slow', null, 50), {code: 'timeout'})
  const waiting = a.call('b', 'slow', null)
  setImmediate(() => a.disconnected())
  await assert.rejects(waiting, {code: 'offline'})
  await assert.rejects(a.call('b', 'ping', 'x'.repeat(FRAME_LIMIT)), {code: 'too_large'})
})

test('a reply too large for one frame becomes too_large', async () => {
  const {a} = pair({b: async () => 'y'.repeat(FRAME_LIMIT)})
  await assert.rejects(a.call('b', 'big', null), {code: 'too_large'})
})

test('replayed or stale calls are not run, and stray results are ignored', async () => {
  let runs = 0
  const {a, b, sent, clock} = pair({b: async () => ++runs})
  assert.equal(await a.call('b', 'count', null), 1)
  const call = sent.find(frame => frame.to === 'b')!
  // The hub sends the same call again: dropped.
  b.receive({from: 'a', epoch: 3, id: call.id, body: call.body})
  await new Promise(done => setImmediate(done))
  assert.equal(runs, 1)
  // A call written six minutes ago (or ahead) is not run.
  const stale = (at: number, id: string) => sealRecord(KEY, callAd('sp1', 'a', 'b', 3, id), JSON.stringify({v: 1, kind: 'call', method: 'count', params: null, at}))
  b.receive({from: 'a', epoch: 3, id: 'cBBBBBBBBBBBBBBBBBBBBBB', body: stale(clock.now - 6 * 60_000, 'cBBBBBBBBBBBBBBBBBBBBBB')})
  b.receive({from: 'a', epoch: 3, id: 'cCCCCCCCCCCCCCCCCCCCCCC', body: stale(clock.now + 6 * 60_000, 'cCCCCCCCCCCCCCCCCCCCCCC')})
  // Moved under another sender, or under an older epoch (a removed device's key): not run.
  b.receive({from: 'x', epoch: 3, id: call.id, body: call.body})
  b.receive({from: 'a', epoch: 4, id: call.id, body: call.body})
  await new Promise(done => setImmediate(done))
  assert.equal(runs, 1)
  // A result nobody waits for, or from the wrong device, changes nothing.
  const reply = sent.find(frame => frame.from === 'b')!
  a.receive({from: 'b', epoch: 3, id: reply.id, body: reply.body})
  const pending = a.call('b', 'count', null)
  assert.equal(await pending, 2)
})

test('only the newest epoch carries calls', async () => {
  let epoch = 3
  let runs = 0
  const b = new DeviceCalls({epoch: 3, send: async () => 'sent'}, () => ({space: 'sp1', device: 'b', epoch, key: KEY}), async () => ++runs, () => 1_000_000)
  const id = 'cDDDDDDDDDDDDDDDDDDDDDD'
  const body = sealRecord(KEY, callAd('sp1', 'a', 'b', 3, id), JSON.stringify({v: 1, kind: 'call', method: 'count', params: null, at: 1_000_000}))
  epoch = 4
  b.receive({from: 'a', epoch: 3, id, body})
  await new Promise(done => setImmediate(done))
  assert.equal(runs, 0)
  // Sending while the hub session is on another epoch than the newest key: offline.
  await assert.rejects(b.call('a', 'ping', null), {code: 'offline'})
  // Reconnected to a newer epoch before the rekey arrived: the older-epoch call is still not run.
  const behind = {epoch: 4 as number | null, send: async (): Promise<LiveAck> => 'sent'}
  const c = new DeviceCalls(behind, () => ({space: 'sp1', device: 'b', epoch: 3, key: KEY}), async () => ++runs, () => 1_000_000)
  c.receive({from: 'a', epoch: 3, id, body})
  await new Promise(done => setImmediate(done))
  assert.equal(runs, 0)
  // A destination the hub would reject as malformed never leaves.
  const healthy = pair()
  await assert.rejects(healthy.a.call('bad id', 'ping', null), {code: 'offline'})
  assert.equal(healthy.sent.length, 0)
})

test('shared vectors open on this side', () => {
  const vectors = JSON.parse(readFileSync(resolve(import.meta.dirname, '../../../tests/fixtures/device-calls/v1/vectors.json'), 'utf8')) as
    {key: string, frames: {space: string, from: string, to: string, epoch: number, id: string, ad: string, plaintext: string, body: string}[]}
  for (const frame of vectors.frames) {
    assert.equal(callAd(frame.space, frame.from, frame.to, frame.epoch, frame.id), frame.ad)
    assert.equal(openRecord(Buffer.from(vectors.key, 'base64'), frame.ad, frame.body), frame.plaintext)
  }
})

