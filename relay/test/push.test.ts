import assert from 'node:assert/strict';
import {test} from 'node:test';
import {createHash,generateKeyPairSync,verify} from 'node:crypto';
import {GRANT_MS,PushWake} from '../src/push.js';

const hubKey = generateKeyPairSync('ed25519');
const grantKey = hubKey.privateKey;
import type {RelayPrincipal} from '../src/protocol.js';
import {RelayServer} from '../src/server.js';

const principal = (device: string): RelayPrincipal => ({space: 'space-1', device, epoch: 1});
const target = (n: string) => ({handle: n.repeat(43), credential: n.toLowerCase().repeat(43)});
const pause = (ms: number) => new Promise(resolve => setTimeout(resolve, ms));

function fixture(reply: (handle: string) => Response | Promise<Response> = () => Response.json({status: 'accepted'}), intervalMs = 40) {
  const members = new Set(['a', 'b', 'c']);
  const calls: {handle: string; authorization: string; url: string}[] = [];
  const push = new PushWake(':memory:', (space, device) => space === 'space-1' && members.has(device), {
    gatewayUrl: 'https://push.example.invalid/base/',
    grantKey,
    intervalMs,
    fetch: async (url, init) => {
      const handle = JSON.parse(String(init!.body)).handle as string;
      calls.push({handle, authorization: (init!.headers as Record<string, string>).authorization!, url: String(url)});
      return reply(handle);
    },
  });
  const sent = async () => {await push.settled();return calls.splice(0).map(c => c.handle);};
  return {push, members, calls, sent};
}

test('wakes every other member with a target, never the writer, with its own credential', async () => {
  const f = fixture();
  try {
    f.push.register(principal('a'), target('A'));
    f.push.register(principal('b'), target('B'));
    f.push.logAppended(principal('a'));
    await f.push.settled();
    assert.deepEqual(f.calls, [{handle: target('B').handle, authorization: `Bearer ${target('B').credential}`, url: 'https://push.example.invalid/base/v1/wake'}]);
    // Another Space's append wakes nobody here.
    f.push.logAppended({space: 'space-2', device: 'x', epoch: 1});
    f.calls.length = 0;
    assert.deepEqual(await f.sent(), []);
  } finally {f.push.close();}
});

test('writes inside a window merge into one trailing wake', async () => {
  const f = fixture();
  try {
    f.push.register(principal('b'), target('B'));
    for (let i = 0; i < 5; i++) f.push.logAppended(principal('a'));
    assert.deepEqual(await f.sent(), [target('B').handle]);
    await pause(60);
    assert.deepEqual(await f.sent(), [target('B').handle]);
    // No write in the trailing window: nothing more.
    await pause(60);
    assert.deepEqual(await f.sent(), []);
    f.push.logAppended(principal('a'));
    assert.deepEqual(await f.sent(), [target('B').handle]);
  } finally {f.push.close();}
});

test('a removed member is not woken and its target is dropped', async () => {
  const f = fixture(undefined, 1);
  try {
    f.push.register(principal('b'), target('B'));
    f.members.delete('b');
    f.push.logAppended(principal('a'));
    assert.deepEqual(await f.sent(), []);
    f.members.add('b');
    f.push.logAppended(principal('a'));
    assert.deepEqual(await f.sent(), []);
  } finally {f.push.close();}
});

test('a 401 or a dead token drops the target; a newer target survives a stale failure', async () => {
  let release: () => void = () => {};
  const gate = new Promise<void>(resolve => {release = resolve;});
  const f = fixture(async handle => {
    if (handle === target('B').handle) {await gate;return Response.json({error: 'unauthorized'}, {status: 401});}
    return Response.json({status: 'invalid_token'});
  }, 1);
  try {
    f.push.register(principal('b'), target('B'));
    f.push.register(principal('c'), target('C'));
    f.push.logAppended(principal('a'));
    await pause(5);
    // B registered a fresh target while the old one was being refused.
    f.push.register(principal('b'), target('D'));
    release();
    await f.sent();
    await pause(5);
    f.push.logAppended(principal('a'));
    assert.deepEqual(await f.sent(), [target('D').handle]);
  } finally {f.push.close();}
});

test('a failing gateway changes nothing; targets are validated; unregister stops wakes', async () => {
  const f = fixture(() => {throw new Error('gateway down');}, 1);
  try {
    assert.throws(() => f.push.register(principal('b'), {handle: 'short', credential: target('B').credential}), /invalid_push_target/);
    assert.throws(() => f.push.register(principal('b'), {...target('B'), token: 'x'}), /invalid_push_target/);
    f.push.register(principal('b'), target('B'));
    f.push.logAppended(principal('a'));
    assert.deepEqual(await f.sent(), [target('B').handle]);
    // Undelivered: tried once more at the window's end, then left to the next open.
    await pause(5);
    assert.deepEqual(await f.sent(), [target('B').handle]);
    await pause(5);
    assert.deepEqual(await f.sent(), []);
    f.push.unregister(principal('b'));
    f.push.logAppended(principal('a'));
    assert.deepEqual(await f.sent(), []);
  } finally {f.push.close();}
});

test('a gateway 5xx is retried once; quota exhaustion is not', async () => {
  const replies = [Response.json({}, {status: 503}), Response.json({status: 'accepted'}), Response.json({status: 'quota_exceeded'})];
  const f = fixture(() => replies.shift()!, 1);
  try {
    f.push.register(principal('b'), target('B'));
    f.push.logAppended(principal('a'));
    await f.sent();
    await pause(5);
    assert.deepEqual(await f.sent(), [target('B').handle]);
    await pause(5);
    f.push.logAppended(principal('a'));
    assert.deepEqual(await f.sent(), [target('B').handle]);
    await pause(5);
    assert.deepEqual(await f.sent(), []);
  } finally {f.push.close();}
});

test('a throwing membership lookup is retried once, never an unhandled rejection', async () => {
  const unhandled: unknown[] = [];
  const onUnhandled = (reason: unknown) => {unhandled.push(reason);};
  process.on('unhandledRejection', onUnhandled);
  let lookups = 0;
  const calls: string[] = [];
  const push = new PushWake(':memory:', () => {if (++lookups === 1) throw new Error('database is locked');return true;}, {
    gatewayUrl: 'https://push.example.invalid/', grantKey, intervalMs: 1,
    fetch: async (_url, init) => {calls.push(JSON.parse(String(init!.body)).handle as string);return Response.json({status: 'accepted'});},
  });
  try {
    push.register(principal('b'), target('B'));
    push.logAppended(principal('a'));
    await push.settled();
    assert.deepEqual(calls, []);
    await pause(5);
    await push.settled();
    assert.deepEqual(calls, [target('B').handle]);
    await pause(5);
    assert.deepEqual(unhandled, []);
  } finally {push.close();process.off('unhandledRejection', onUnhandled);}
});

test('a 401, 429 or 5xx response body is released, not left unread', async () => {
  let cancelled = 0;
  const body = () => new ReadableStream({cancel() {cancelled++;}});
  const replies = [new Response(body(), {status: 503}), new Response(body(), {status: 429}), new Response(body(), {status: 401})];
  const f = fixture(() => replies.shift()!, 1);
  try {
    f.push.register(principal('b'), target('B'));
    // 503 now, 429 on the one retry at the window's end, then 401 on the next write.
    f.push.logAppended(principal('a'));
    assert.equal((await f.sent()).length, 1);
    await pause(5);
    assert.equal((await f.sent()).length, 1);
    await pause(5);
    f.push.logAppended(principal('a'));
    assert.equal((await f.sent()).length, 1);
    assert.equal(cancelled, 3);
  } finally {f.push.close();}
});

test('prune drops the targets of devices no longer in the chain', async () => {
  const f = fixture(undefined, 1);
  try {
    f.push.register(principal('b'), target('B'));
    f.push.register(principal('c'), target('C'));
    f.members.delete('b');
    f.push.prune('space-1');
    f.members.add('b');
    f.push.logAppended(principal('a'));
    assert.deepEqual(await f.sent(), [target('C').handle]);
  } finally {f.push.close();}
});

test('a grant binds a hashed Space and device, is signed by the hub key and lives ten minutes', () => {
  const f = fixture();
  try {
    const now = 1_800_000_000_000;
    const grant = f.push.grant(principal('a'), now);
    const [body, signature] = grant.split('.');
    assert.ok(verify(null, Buffer.from(`nova-push-grant-v1.${body}`), hubKey.publicKey, Buffer.from(signature!, 'base64url')));
    const claims = JSON.parse(Buffer.from(body!, 'base64url').toString());
    assert.deepEqual(claims, {v: 1, sub: createHash('sha256').update('nova-push-grant\0space-1\0a').digest('base64url'), iat: now, exp: now + GRANT_MS});
    assert.ok(!grant.includes('space-1') && !Buffer.from(body!, 'base64url').toString().includes('space-1'));
    assert.notEqual(JSON.parse(Buffer.from(f.push.grant(principal('b'), now).split('.')[0]!, 'base64url').toString()).sub, claims.sub);
  } finally {f.push.close();}
});

test('the gateway must be HTTPS except on loopback', () => {
  for (const gatewayUrl of ['http://push.example.invalid', 'ftp://x', 'not a url', 'https://u:p@push.example.invalid', 'https://push.example.invalid/?k=v', 'https://push.example.invalid/#f']) {
    assert.throws(() => new PushWake(':memory:', () => true, {gatewayUrl, grantKey}), /invalid_push_gateway/);
  }
  new PushWake(':memory:', () => true, {gatewayUrl: 'http://127.0.0.1:8788', grantKey}).close();
  assert.throws(() => new PushWake(':memory:', () => true, {gatewayUrl: 'http://127.0.0.1:8788', grantKey: hubKey.publicKey}), /invalid_push_grant_key/);
  assert.throws(() => new PushWake(':memory:', () => true, {gatewayUrl: 'http://127.0.0.1:8788', grantKey: generateKeyPairSync('ec', {namedCurve: 'P-256'}).privateKey}), /invalid_push_grant_key/);
  assert.throws(() => new PushWake(':memory:', () => true, {gatewayUrl: 'http://127.0.0.1:8788', grantKey: 'not a key'}), /invalid_push_grant_key/);
});

test('without a gateway the hub answers disabled and keeps nothing', async () => {
  const service = new RelayServer({securityPath: ':memory:', spaceLogPath: ':memory:', bootstrapToken: 'operator-only-bootstrap-secret'});
  try {
    assert.equal(service.push, null);
    const url = await service.listen();
    // Unauthenticated: refused before the body is read.
    assert.equal((await fetch(`${url}/v1/push`, {method: 'PUT', headers: {'content-type': 'application/json'}, body: JSON.stringify(target('A'))})).status, 401);
  } finally {await service.close();}
});

// 12-hub-spec §2.7.1: a visible notice for one member, forwarded with its ciphertext.
const notice = `${Buffer.from('{"alg":"dir","enc":"A256GCM"}').toString('base64url')}..AAAAAAAAAAAAAAAA.Y2lwaGVy.AAAAAAAAAAAAAAAAAAAAAA`;

function noticeFixture(reply: () => Response = () => Response.json({status: 'accepted'})) {
  const members = new Set(['a', 'b', 'c']);
  const bodies: Record<string, unknown>[] = [];
  const push = new PushWake(':memory:', (space, device) => space === 'space-1' && members.has(device), {
    gatewayUrl: 'https://push.example.invalid/', grantKey,
    fetch: async (_url, init) => {bodies.push(JSON.parse(String(init!.body)));return reply();},
  });
  return {push, members, bodies};
}

test('a notice goes to the one named member with its ciphertext and tag, at once', async () => {
  const f = noticeFixture();
  try {
    f.push.register(principal('b'), target('B'));
    f.push.register(principal('c'), target('C'));
    assert.equal(await f.push.notify(principal('a'), {device: 'b', ciphertext: notice, tag: 'schedule_1'}), 'sent');
    assert.equal(await f.push.notify(principal('a'), {device: 'b', ciphertext: notice}), 'sent');
    assert.deepEqual(f.bodies, [{handle: target('B').handle, ciphertext: notice, tag: 'schedule_1'}, {handle: target('B').handle, ciphertext: notice}]);
    // No target, not a member, or the gateway says the handle is gone: no_target, and a dead target is dropped.
    assert.equal(await f.push.notify(principal('b'), {device: 'a', ciphertext: notice}), 'no_target');
    f.members.delete('c');
    assert.equal(await f.push.notify(principal('a'), {device: 'c', ciphertext: notice}), 'no_target');
    assert.equal(f.bodies.length, 2);
  } finally {f.push.close();}
});

test('a notice is validated before anything is sent, and limited per sender per minute', async () => {
  const f = noticeFixture();
  try {
    f.push.register(principal('b'), target('B'));
    for (const bad of [{device: 'a', ciphertext: notice}, {device: 'b', ciphertext: 'plain text'}, {device: 'b', ciphertext: notice, tag: 'bad tag'},
      {device: 'b', ciphertext: notice, extra: 1}, {device: 'b/../x', ciphertext: notice}, {device: 'b', ciphertext: notice.replace('..', '.k.')}]) {
      await assert.rejects(f.push.notify(principal('a'), bad), /invalid_notice/);
    }
    assert.equal(f.bodies.length, 0);
    const minute = 60_000 * 1000;
    for (let i = 0; i < 30; i++) await f.push.notify(principal('a'), {device: 'b', ciphertext: notice}, minute);
    await assert.rejects(f.push.notify(principal('a'), {device: 'b', ciphertext: notice}, minute + 1), /rate_limited/);
    assert.equal(await f.push.notify(principal('c'), {device: 'b', ciphertext: notice}, minute + 1), 'sent');
    assert.equal(await f.push.notify(principal('a'), {device: 'b', ciphertext: notice}, minute + 60_000), 'sent');
  } finally {f.push.close();}
});

test('gateway answers map to quota, failed and no_target', async () => {
  const replies = [new Response('', {status: 401}), Response.json({status: 'quota_exceeded'}), new Response('', {status: 503}), Response.json({status: 'invalid_token'})];
  const f = noticeFixture(() => replies.shift()!);
  try {
    f.push.register(principal('b'), target('B'));
    assert.equal(await f.push.notify(principal('a'), {device: 'b', ciphertext: notice}), 'no_target');
    f.push.register(principal('b'), target('B'));
    assert.equal(await f.push.notify(principal('a'), {device: 'b', ciphertext: notice}), 'quota');
    assert.equal(await f.push.notify(principal('a'), {device: 'b', ciphertext: notice}), 'failed');
    assert.equal(await f.push.notify(principal('a'), {device: 'b', ciphertext: notice}), 'no_target');
    assert.equal(await f.push.notify(principal('a'), {device: 'b', ciphertext: notice}), 'no_target');
  } finally {f.push.close();}
});
