import assert from 'node:assert/strict';
import {mkdtempSync, rmSync} from 'node:fs';
import {createConnection} from 'node:net';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {test} from 'node:test';
import {WebSocket} from 'ws';
import {generateDeviceIdentity, signControl, signLogEntry, type DeviceIdentity} from '../src/crypto.js';
import {LiveHub, type LivePeer} from '../src/live.js';
import type {RelayPrincipal} from '../src/protocol.js';
import {RelayServer} from '../src/server.js';
import {Writer} from './chain-writer.js';

const bootstrapToken = 'test-deployment-token-long-enough-32';

/** A connected test socket that collects parsed frames and its close code. */
class Socket {
  readonly frames: Record<string, unknown>[] = [];
  closed: Promise<number>;
  private waiters: (() => void)[] = [];
  constructor(readonly ws: WebSocket) {
    ws.on('message', data => {this.frames.push(JSON.parse(data.toString()) as Record<string, unknown>);for (const w of this.waiters.splice(0)) w();});
    this.closed = new Promise(resolve => ws.on('close', code => resolve(code)));
  }
  /** The first collected frame matching `match`, waiting up to two seconds for it. */
  async next(match: (f: Record<string, unknown>) => boolean): Promise<Record<string, unknown>> {
    const deadline = Date.now() + 2000;
    for (;;) {
      const found = this.frames.find(match);
      if (found) return found;
      if (Date.now() > deadline) throw new Error(`no matching frame in ${JSON.stringify(this.frames)}`);
      await new Promise<void>(resolve => {this.waiters.push(resolve);setTimeout(resolve, 50).unref();});
    }
  }
  send(value: unknown): void {this.ws.send(typeof value === 'string' ? value : JSON.stringify(value));}
}

async function fixture() {
  const dir = mkdtempSync(join(tmpdir(), 'nova-live-'));
  const service = new RelayServer({securityPath: join(dir, 'security.sqlite'), spaceLogPath: ':memory:', bootstrapToken});
  const url = await service.listen();
  const [a, b, c, recovery] = await Promise.all([1, 2, 3, 4].map(() => generateDeviceIdentity()));
  const w = new Writer(recovery!);
  const genesis = await w.genesis(a!);
  service.security.createChainSpace(genesis, bootstrapToken);
  w.accepted(genesis);
  for (const d of [b!, c!]) {
    const add = await w.add(a!, d);
    service.security.appendChain(add);
    w.accepted(add);
  }
  const token = async (d: DeviceIdentity): Promise<string> => {
    const ch = service.security.beginLogin(w.space, d.device);
    const proof = await signControl(
      {v: 1, purpose: 'relay-login', challengeId: ch.id, nonce: ch.nonce, space: ch.space, device: ch.device, epoch: ch.epoch, expiresAt: ch.expiresAt},
      d.signingPrivateKey,
    );
    return service.security.completeLogin({challengeId: ch.id, proof}).token;
  };
  const connect = async (d: DeviceIdentity, auth?: string): Promise<Socket> => {
    const ws = new WebSocket(url.replace('http', 'ws') + '/v1/live', {headers: {authorization: `Bearer ${auth ?? await token(d)}`, 'x-nova-device-kind': 'desktop'}});
    const socket = new Socket(ws);
    await new Promise<void>((resolve, reject) => {ws.once('open', () => resolve());ws.once('error', reject);});
    await socket.next(f => f.type === 'ready');
    return socket;
  };
  return {
    service, url, a: a!, b: b!, c: c!, w, token, connect,
    async close() {await service.close();rmSync(dir, {recursive: true, force: true});},
  };
}

test('live frames reach an online member, an offline one is refused at once, log appends are announced', async () => {
  const f = await fixture();
  try {
    const sa = await f.connect(f.a);
    const sb = await f.connect(f.b);
    assert.deepEqual(f.service.live.online(f.w.space).sort(), [f.a.device, f.b.device].sort());
    sa.send({type: 'send', to: f.b.device, id: 'call-1', body: 'aGVsbG8='});
    assert.equal((await sa.next(x => x.id === 'call-1')).status, 'sent');
    assert.deepEqual(await sb.next(x => x.type === 'frame'), {type: 'frame', from: f.a.device, epoch: 1, id: 'call-1', body: 'aGVsbG8='});
    // C is a member but not connected; an unknown id and the sender itself are just as offline.
    for (const [id, to] of [['c', f.c.device], ['u', 'nobody'], ['s', f.a.device]] as const) {
      sa.send({type: 'send', to, id, body: ''});
      assert.equal((await sa.next(x => x.id === id)).status, 'offline');
    }
    // An open live connection counts as seen (S7).
    assert.equal(f.service.seen.list({space: f.w.space} as RelayPrincipal)[f.b.device]?.kind, 'desktop');
    // A log append over HTTP is announced to the other online devices only, without content.
    const entry = await signLogEntry({v: 1, space: f.w.space, id: 'r-1', from: f.a.device, epoch: 1, body: 'd29yaw=='}, f.a.signingPrivateKey);
    const response = await fetch(`${f.url}/v1/logs/work`, {method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${await f.token(f.a)}`}, body: JSON.stringify(entry)});
    assert.equal(response.status, 200);
    assert.deepEqual(await sb.next(x => x.type === 'log'), {type: 'log', log: 'work', seq: 1});
    assert.equal(sa.frames.some(x => x.type === 'log'), false);
  } finally {await f.close();}
});

test('a malformed frame closes the socket; a second connection replaces the first; no session, no socket', async () => {
  const f = await fixture();
  try {
    for (const body of ['not base64!', 'Zh==']) {
      const bad = await f.connect(f.a);
      bad.send({type: 'send', to: f.b.device, id: 'x', body});
      assert.equal(await bad.closed, 1008, body);
    }
    const first = await f.connect(f.b);
    const second = await f.connect(f.b);
    assert.equal(await first.closed, 4000);
    assert.deepEqual(f.service.live.online(f.w.space), [f.b.device]);
    second.ws.close();
    const refused = new WebSocket(f.url.replace('http', 'ws') + '/v1/live', {headers: {authorization: `Bearer ${'x'.repeat(43)}`}});
    const status = await new Promise<number>(resolve => refused.once('unexpected-response', (_req, res) => resolve(res.statusCode ?? 0)));
    assert.equal(status, 401);
  } finally {await f.close();}
});

test('removing a device closes its live socket at once; the new epoch drops the others until they log in again', async () => {
  const f = await fixture();
  try {
    const sa = await f.connect(f.a);
    const sb = await f.connect(f.b);
    const removal = await f.w.remove(f.a, f.b.device);
    const response = await fetch(`${f.url}/v1/chain`, {method: 'POST', headers: {'content-type': 'application/json'}, body: JSON.stringify({record: removal})});
    assert.equal(response.status, 200);
    assert.equal(await sb.closed, 4401);
    assert.equal(await sa.closed, 4401);
    const again = await f.connect(f.a);
    assert.equal((await again.next(x => x.type === 'ready')).epoch, 2);
  } finally {await f.close();}
});

test('live hub: frame size, recipient backpressure and per-connection rate', () => {
  let now = 0;
  const hub = new LiveHub({maxFrameBytes: 8, maxBufferedBytes: 10, framesPerMinute: 3}, () => now);
  const peer = (device: string, buffered = 0, open = true) => {
    const sent: string[] = [];
    const value: LivePeer & {sent: string[]; backlog: number} = {
      principal: {space: 's', device, epoch: 1}, backlog: buffered, open: () => open, buffered: () => value.backlog,
      send: t => {if (!open) return false;sent.push(t);return true;}, close: () => {}, sent,
    };
    return value;
  };
  const a = peer('a'), full = peer('full', 11);
  hub.attach(a);hub.attach(full);
  assert.throws(() => hub.receive(a, JSON.stringify({type: 'send', to: 'full', id: '1', body: 'QUFBQUFBQUFB'})), /message_too_large/);
  hub.receive(a, JSON.stringify({type: 'send', to: 'full', id: '2', body: 'QUFB'}));
  assert.equal(JSON.parse(a.sent.at(-1)!).status, 'busy');
  assert.throws(() => hub.receive(a, JSON.stringify({type: 'send', to: 'full', id: '3', body: '', extra: 1})), /invalid_frame/);
  assert.throws(() => hub.receive(a, JSON.stringify({type: 'send', to: 'full', id: '4', body: ''})), /rate_limited/);
  now = 60_000;
  hub.receive(a, JSON.stringify({type: 'send', to: 'gone', id: '5', body: ''}));
  assert.equal(JSON.parse(a.sent.at(-1)!).status, 'offline');
});

test('live hub: a closing or dropped peer neither receives nor sends; pings and a non-reading sender are budgeted', () => {
  const hub = new LiveHub({maxBufferedBytes: 10, framesPerMinute: 3}, () => 0);
  const peer = (device: string, open = true) => {
    const sent: string[] = [];
    const value: LivePeer & {sent: string[]; backlog: number; closes: number[]} = {
      principal: {space: 's', device, epoch: 1}, backlog: 0, open: () => open, buffered: () => value.backlog,
      send: t => {if (!open) return false;sent.push(t);return true;}, close: code => {value.closes.push(code);}, sent, closes: [],
    };
    return value;
  };
  const a = peer('a'), closing = peer('closing', false), other = peer('o', true);
  // A closing recipient with a backlog is offline, not busy.
  const shut = peer('shut', false);
  shut.backlog = 99;
  hub.attach(a);hub.attach(closing);hub.attach(other);
  hub.attach(shut);
  hub.receive(a, JSON.stringify({type: 'send', to: 'shut', id: '0', body: ''}));
  assert.equal(JSON.parse(a.sent.at(-1)!).status, 'offline');
  // The transport declined the frame: the sender hears offline, not sent.
  hub.receive(a, JSON.stringify({type: 'send', to: 'closing', id: '1', body: ''}));
  assert.equal(JSON.parse(a.sent.at(-1)!).status, 'offline');
  // An invalidated peer leaves the map before its close starts: frames from it are refused, nothing reaches it.
  hub.sweep(p => p !== other);
  assert.deepEqual(other.closes, [4401]);
  assert.deepEqual(hub.online('s').sort(), ['a', 'closing', 'shut']);
  assert.throws(() => hub.receive(other, JSON.stringify({type: 'send', to: 'a', id: '2', body: ''})), /inactive/);
  // Pings share the frame budget (3 per minute here; the two sends above used two).
  hub.control(a);
  assert.throws(() => hub.control(a), /rate_limited/);
  // A sender that stopped reading its acks is refused before another ack is queued.
  const slow = peer('slow');
  hub.attach(slow);
  slow.backlog = 11;
  assert.throws(() => hub.control(slow), /backpressure/);
  // A sweep scoped to one Space leaves the others alone.
  const elsewhere: LivePeer = {principal: {space: 't', device: 'x', epoch: 1}, open: () => true, buffered: () => 0, send: () => true, close: () => {}};
  hub.attach(elsewhere);
  hub.sweep(() => false, 's');
  assert.deepEqual(hub.online('t'), ['x']);
});

test('a rejected upgrade is answered and its socket destroyed; an upgrade still arriving at shutdown is refused', async () => {
  const f = await fixture();
  const port = Number(new URL(f.url).port);
  const raw = (request: string) => {
    const socket = createConnection({host: '127.0.0.1', port});
    let response = '';
    socket.on('data', b => {response += b.toString();});
    const closed = new Promise<string>(resolve => socket.on('close', () => resolve(response)));
    socket.write(request);
    return {socket, closed};
  };
  const upgrade = 'GET /v1/live HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n';
  try {
    // No session: 401, and the hub closes the TCP connection itself even though the client keeps its side open.
    const rejected = raw(upgrade + '\r\n');
    assert.match(await rejected.closed, /^HTTP\/1.1 401/);
    // Headers not yet complete when shutdown begins; once they arrive the upgrade is refused and shutdown finishes.
    const late = raw(upgrade);
    await new Promise(resolve => setTimeout(resolve, 50));
    const closing = f.close();
    late.socket.write(`Authorization: Bearer ${await f.token(f.a).catch(() => 'x'.repeat(43))}\r\n\r\n`);
    assert.match(await late.closed, /^HTTP\/1.1 503/);
    await closing;
  } finally {await f.close().catch(() => {});}
});


test('over HTTP a sources snapshot from a device that is not a desktop is refused with 403 snapshot_not_allowed', async () => {
  const f = await fixture();
  try {
    const put = async (kind: string | null) => {
      const response = await fetch(`${f.url}/v1/logs/sources/snapshot`, {method: 'PUT', headers: {'content-type': 'application/json', authorization: `Bearer ${await f.token(f.a)}`, ...(kind ? {'x-nova-device-kind': kind} : {})},
        body: JSON.stringify({snapshot: {v: 1}, compactThrough: 0})});
      return {status: response.status, body: await response.json() as Record<string, unknown>};
    };
    assert.deepEqual(await put('phone'), {status: 403, body: {error: 'snapshot_not_allowed'}});
    // A desktop gets past the rule (to the snapshot's own validation); a later request without the header keeps the kind it stated.
    assert.notEqual((await put('desktop')).body.error, 'snapshot_not_allowed');
    assert.notEqual((await put(null)).body.error, 'snapshot_not_allowed');
  } finally {await f.close();}
});
