import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createServer, request} from 'node:http';
import type {AddressInfo} from 'node:net';
import {TelemetryStore, retentionCutoff} from '../src/store.js';
import {createTelemetryHandler, clientAddress, RateLimiter, MAX_BODY_BYTES} from '../src/server.js';
import type {IncomingMessage} from 'node:http';

const NOW = Date.parse('2026-12-07T10:00:00Z');
const envelope = {v: 1, install_id: '9c4f0e2b7a1d4c3e8f6a5b2c1d0e9f8a', platform: 'ios', app_version: '1.2.0', os_major: 18, lang: 'zh', form: 'phone', day: '2026-12-06'};

async function serve(options: Parameters<typeof createTelemetryHandler>[1] = {}) {
  const store = new TelemetryStore(':memory:');
  const handler = createTelemetryHandler(store, {now: () => NOW, ...options});
  const server = createServer((req, res) => {void handler(req, res);});
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  const post = (path: string, body: unknown, headers: Record<string, string> = {}) =>
    fetch(base + path, {method: 'POST', headers: {'content-type': 'application/json', ...headers}, body: typeof body === 'string' ? body : JSON.stringify(body)});
  return {store, base, post, close: () => new Promise<void>(resolve => {server.closeAllConnections(); server.close(() => {store.close(); resolve();});})};
}
const rows = (store: TelemetryStore, sql: string) => store.db.prepare(sql).all().map(row => ({...row}));

test('active: 204, deduplicated by day and install, nothing about the request stored', async () => {
  const s = await serve();
  try {
    assert.equal((await s.post('/v1/active', envelope)).status, 204);
    assert.equal((await s.post('/v1/active', {...envelope, app_version: '1.2.1'})).status, 204);
    assert.equal((await s.post('/v1/active', {...envelope, install_id: 'a'.repeat(32)})).status, 204);
    assert.equal((await s.post('/v1/active', {...envelope, day: '2026-12-07'})).status, 204);
    assert.deepEqual(rows(s.store, 'SELECT day,count(*) AS n FROM active GROUP BY day ORDER BY day'), [{day: '2026-12-06', n: 2}, {day: '2026-12-07', n: 1}]);
    assert.deepEqual(rows(s.store, "SELECT app_version FROM active WHERE install_id='9c4f0e2b7a1d4c3e8f6a5b2c1d0e9f8a' AND day='2026-12-06'"), [{app_version: '1.2.0'}]);
    const columns = ['active', 'events', 'event_receipts'].flatMap(table => rows(s.store, `PRAGMA table_info(${table})`).map(c => String(c.name)));
    assert.ok(!columns.some(name => /ip|addr|time|agent/u.test(name)), columns.join());
    const res = await s.post('/v1/active', {...envelope, extra: true});
    assert.equal(res.status, 400);
    assert.deepEqual(await res.json(), {error: 'unknown_field'});
  } finally {await s.close();}
});

test('events: summed by day and dimensions, a repeated delivery is not counted twice', async () => {
  const s = await serve();
  try {
    const events = [{e: 'usage', group: 'tab', key: 'chat', count: 9}, {e: 'usage', key: 'chat', group: 'tab', count: 1}, {e: 'sync_error', kind: 'hub', count: 2}];
    assert.equal((await s.post('/v1/events', {...envelope, events})).status, 204);
    assert.equal((await s.post('/v1/events', {...envelope, events})).status, 204);
    assert.equal((await s.post('/v1/events', {...envelope, install_id: 'b'.repeat(32), events: [{e: 'usage', group: 'tab', key: 'chat', count: 5}]})).status, 204);
    assert.deepEqual(rows(s.store, 'SELECT day,platform,app_version,event,dims,count FROM events ORDER BY event'), [
      {day: '2026-12-06', platform: 'ios', app_version: '1.2.0', event: 'sync_error', dims: '{"kind":"hub"}', count: 2},
      {day: '2026-12-06', platform: 'ios', app_version: '1.2.0', event: 'usage', dims: '{"group":"tab","key":"chat"}', count: 15},
    ]);
    assert.equal((await s.post('/v1/events', {...envelope, events: [{e: 'usage', group: 'tab', key: 'chat', count: 1, text: 'hi'}]})).status, 400);
  } finally {await s.close();}
});

test('routing, media type, size, JSON and day window', async () => {
  const s = await serve();
  try {
    const health = await fetch(s.base + '/healthz');
    assert.equal(health.status, 200);
    assert.deepEqual(await health.json(), {status: 'ok'});
    assert.equal((await fetch(s.base + '/v1/active')).status, 405);
    assert.equal((await s.post('/v1/other', envelope)).status, 404);
    assert.equal((await s.post('/v1/active', envelope, {'content-type': 'text/plain'})).status, 415);
    assert.equal((await s.post('/v1/active', '{"v":')).status, 400);
    // The declared length is refused before any body is read. Only the headers go out: a client still uploading when
    // the server closes can see the connection reset before the answer (macOS does).
    const oversized = await new Promise<number>((resolve, reject) => {
      const req = request(s.base + '/v1/active', {method: 'POST', headers: {'content-type': 'application/json', 'content-length': MAX_BODY_BYTES + 1}},
        res => {res.resume(); resolve(res.statusCode ?? 0);});
      req.on('error', reject);
      req.flushHeaders();
    });
    assert.equal(oversized, 413);
    assert.equal((await s.post('/v1/active', {...envelope, day: '2026-12-09'})).status, 400);
    assert.equal((await s.post('/v1/active', {...envelope, day: '2026-12-08'})).status, 204);
    assert.equal((await s.post('/v1/active', {...envelope, day: '2026-11-01'})).status, 400);
  } finally {await s.close();}
});

test('per-address rate limit honours only a trusted proxy', async () => {
  const s = await serve({perMinute: 2, trustedProxies: ['127.0.0.1']});
  try {
    const from = (ip: string) => s.post('/v1/active', envelope, {'x-forwarded-for': ip});
    assert.equal((await from('192.0.2.1')).status, 204);
    assert.equal((await from('192.0.2.1')).status, 204);
    assert.equal((await from('192.0.2.1')).status, 429);
    assert.equal((await from('192.0.2.2')).status, 204);
  } finally {await s.close();}
  const req = (peer: string, forwarded?: string) => ({socket: {remoteAddress: peer}, headers: forwarded ? {'x-forwarded-for': forwarded} : {}}) as IncomingMessage;
  assert.equal(clientAddress(req('192.0.2.1', '198.51.100.2'), new Set()), '192.0.2.1');
  assert.equal(clientAddress(req('::ffff:127.0.0.1', '198.51.100.2'), new Set(['127.0.0.1'])), '198.51.100.2');
  assert.throws(() => clientAddress(req('127.0.0.1', 'nope'), new Set(['127.0.0.1'])), /invalid_source_address/);
  let now = 0;
  const limiter = new RateLimiter(1, 3, 1, () => now);
  limiter.take('a');
  assert.throws(() => limiter.take('b'), /rate_limited/);
  now = 60_000;
  limiter.take('b');
  assert.equal(limiter.size, 1);
  now = 120_000;
  limiter.sweep();
  assert.equal(limiter.size, 0, 'no address outlives its window without traffic');
});

test('retention keeps 400 days', () => {
  const store = new TelemetryStore(':memory:');
  try {
    const now = Date.parse('2027-12-31T12:00:00Z');
    const cutoff = retentionCutoff(now);
    assert.equal(cutoff, '2026-11-26');
    for (const day of ['2026-11-25', cutoff]) {
      store.recordActive({...envelope, day} as never);
      store.recordEvents({...envelope, day} as never, [{e: 'sync_error', dims: '{"kind":"hub"}', count: 1}]);
    }
    store.prune(now);
    for (const table of ['active', 'events', 'event_receipts']) assert.deepEqual(rows(store, `SELECT day FROM ${table}`), [{day: cutoff}]);
  } finally {store.close();}
});
