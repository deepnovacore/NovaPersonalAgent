import assert from 'node:assert/strict'
import {mkdtempSync, readFileSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {test} from 'node:test'
import {callAcceptance, callAd, DeviceCallError, DeviceCalls, FRAME_LIMIT, type CallHandler} from '../src/ledger-v2/device-calls.js'
import type {LiveAck} from '../src/ledger-v2/live-channel.js'
import {ed25519PublicX, openRecord, sealRecord, signDetached, verifyDetached, type JsonValue} from '../src/ledger-v2/sync-crypto.js'

const KEY = Buffer.alloc(32, 7)
const SEEDS: Record<string, Buffer> = {a: Buffer.alloc(32, 1), b: Buffer.alloc(32, 2), x: Buffer.alloc(32, 3)}
/** a and b are members; x holds the content key but is not (a removed device, or a stranger). */
const signer = (device: string): string | null => device === 'a' || device === 'b' ? ed25519PublicX(SEEDS[device]!) : null
const keysOf = (device: string, epoch = 3) => ({space: 'sp1', device, epoch, key: KEY, seed: SEEDS[device]!, signer})
/** A frame body as `from` would seal and sign it. */
const frameBody = (from: string, to: string, id: string, message: unknown, seed = SEEDS[from]!) => {
  const ad = callAd('sp1', from, to, 3, id)
  const m = JSON.stringify(message)
  return sealRecord(KEY, ad, JSON.stringify({m, sig: signDetached(`${ad}\n${m}`, seed, 'nova-call')}))
}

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
  }, () => keysOf(device), handler, () => clock.now)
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
  // Dropped after sending: it may have run there, so not `offline`.
  setImmediate(() => a.disconnected())
  await assert.rejects(waiting, {code: 'disconnected'})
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
  const stale = (at: number, id: string) => frameBody('a', 'b', id, {v: 1, kind: 'call', method: 'count', params: null, at})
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
  const b = new DeviceCalls({epoch: 3, send: async () => 'sent'}, () => keysOf('b', epoch), async () => ++runs, () => 1_000_000)
  const id = 'cDDDDDDDDDDDDDDDDDDDDDD'
  const body = frameBody('a', 'b', id, {v: 1, kind: 'call', method: 'count', params: null, at: 1_000_001})
  epoch = 4
  b.receive({from: 'a', epoch: 3, id, body})
  await new Promise(done => setImmediate(done))
  assert.equal(runs, 0)
  // Sending while the hub session is on another epoch than the newest key: offline.
  await assert.rejects(b.call('a', 'ping', null), {code: 'offline'})
  // Reconnected to a newer epoch before the rekey arrived: the older-epoch call is still not run.
  const behind = {epoch: 4 as number | null, send: async (): Promise<LiveAck> => 'sent'}
  const c = new DeviceCalls(behind, () => keysOf('b'), async () => ++runs, () => 1_000_000)
  c.receive({from: 'a', epoch: 3, id, body})
  await new Promise(done => setImmediate(done))
  assert.equal(runs, 0)
  // A destination the hub would reject as malformed never leaves.
  const healthy = pair()
  await assert.rejects(healthy.a.call('bad id', 'ping', null), {code: 'offline'})
  assert.equal(healthy.sent.length, 0)
})

test('only signed frames from current members are run', async () => {
  let runs = 0
  const b = new DeviceCalls({epoch: 3, send: async () => 'sent'}, () => keysOf('b'), async () => ++runs, () => 1_000_000)
  const call = {v: 1, kind: 'call', method: 'count', params: null, at: 1_000_001}
  // x holds the content key (say, removed but not yet rekeyed) but is not a member.
  b.receive({from: 'x', epoch: 3, id: 'cEEEEEEEEEEEEEEEEEEEEEE', body: frameBody('x', 'b', 'cEEEEEEEEEEEEEEEEEEEEEE', call)})
  // x speaks as a: the signature does not match a's key.
  b.receive({from: 'a', epoch: 3, id: 'cFFFFFFFFFFFFFFFFFFFFFF', body: frameBody('a', 'b', 'cFFFFFFFFFFFFFFFFFFFFFF', call, SEEDS.x)})
  // An unsigned frame, as the first version sent it.
  b.receive({from: 'a', epoch: 3, id: 'cGGGGGGGGGGGGGGGGGGGGGG', body: sealRecord(KEY, callAd('sp1', 'a', 'b', 3, 'cGGGGGGGGGGGGGGGGGGGGGG'), JSON.stringify(call))})
  await new Promise(done => setImmediate(done))
  assert.equal(runs, 0)
  b.receive({from: 'a', epoch: 3, id: 'cHHHHHHHHHHHHHHHHHHHHHH', body: frameBody('a', 'b', 'cHHHHHHHHHHHHHHHHHHHHHH', call)})
  await new Promise(done => setImmediate(done))
  assert.equal(runs, 1)
})

test('a callee serving too many calls at once answers busy', async () => {
  const release: (() => void)[] = []
  const {a, b, sent} = pair({b: () => new Promise(done => release.push(() => done(null)))})
  const first = Array.from({length: 8}, () => a.call('b', 'slow', null))
  await assert.rejects(a.call('b', 'slow', null), {code: 'busy'})
  for (const done of release) done()
  assert.deepEqual(await Promise.all(first), Array(8).fill(null))
  // The refused call, delivered again once there is room, still does not run.
  const refused = sent.filter(frame => frame.to === 'b')[8]!
  b.receive({from: 'a', epoch: 3, id: refused.id, body: refused.body})
  await new Promise(done => setImmediate(done))
  assert.equal(release.length, 8)
})

test('a call is remembered until it can no longer be accepted', async () => {
  let runs = 0
  const clock = {now: 1_000_000}
  const b = new DeviceCalls({epoch: 3, send: async () => 'sent'}, () => keysOf('b'), async () => ++runs, () => clock.now)
  clock.now += 1
  const id = 'cJJJJJJJJJJJJJJJJJJJJJJ'
  // Stamped five minutes ahead: valid until ten minutes from now.
  const body = frameBody('a', 'b', id, {v: 1, kind: 'call', method: 'count', params: null, at: clock.now + 5 * 60_000})
  b.receive({from: 'a', epoch: 3, id, body})
  await new Promise(done => setImmediate(done))
  clock.now += 10 * 60_000
  b.receive({from: 'a', epoch: 3, id, body})
  await new Promise(done => setImmediate(done))
  assert.equal(runs, 1)
})

test('shared vectors open on this side', () => {
  const vectors = JSON.parse(readFileSync(resolve(import.meta.dirname, '../../../tests/fixtures/device-calls/v1/vectors.json'), 'utf8')) as
    {key: string, frames: {space: string, from: string, to: string, epoch: number, id: string, ad: string, signer: string, message: string, plaintext: string, body: string}[]}
  for (const frame of vectors.frames) {
    assert.equal(callAd(frame.space, frame.from, frame.to, frame.epoch, frame.id), frame.ad)
    const text = openRecord(Buffer.from(vectors.key, 'base64'), frame.ad, frame.body)
    assert.equal(text, frame.plaintext)
    const signed = JSON.parse(text!) as {m: string, sig: string}
    assert.equal(signed.m, frame.message)
    assert.ok(verifyDetached(signed.sig, `${frame.ad}\n${signed.m}`, frame.signer, 'nova-call'))
  }
})


test('a call seen before a restart is not run again when the hub delivers it once more', async () => {
  let runs = 0
  const clock = {now: 1_000_000}
  const dir = mkdtempSync(join(tmpdir(), 'nova-calls-'))
  const transport = {epoch: 3, send: async (): Promise<LiveAck> => 'sent'}
  const call = (at: number, id: string) => ({from: 'a', epoch: 3, id, body: frameBody('a', 'b', id, {v: 1, kind: 'call', method: 'count', params: null, at})})
  // The caller's clock runs 4 minutes ahead: its stamp is later than the callee's restart.
  const frame = call(clock.now + 4 * 60_000, 'cKKKKKKKKKKKKKKKKKKKKKK')
  try {
    const first = new DeviceCalls(transport, () => keysOf('b'), async () => ++runs, () => clock.now, join(dir, 'calls-seen.json'))
    first.receive(frame)
    await new Promise(done => setImmediate(done))
    clock.now += 60_000
    const restarted = new DeviceCalls(transport, () => keysOf('b'), async () => ++runs, () => clock.now, join(dir, 'calls-seen.json'))
    restarted.receive(frame)
    // A new call stamped by a caller whose clock runs behind still runs right after the restart.
    restarted.receive(call(clock.now - 4 * 60_000, 'cLLLLLLLLLLLLLLLLLLLLLL'))
    await new Promise(done => setImmediate(done))
    assert.equal(runs, 2)
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
})

test('shared acceptance vectors decide alike on this side', () => {
  const vectors = JSON.parse(readFileSync(resolve(import.meta.dirname, '../../../tests/fixtures/device-calls/v1/acceptance.json'), 'utf8')) as
    {cases: {name: string, now: number, at: number, outcome: string}[]}
  for (const c of vectors.cases) assert.equal(callAcceptance(c.now, c.at), c.outcome, c.name)
})
