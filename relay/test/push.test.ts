import assert from 'node:assert/strict';
import {test} from 'node:test';
import {PushWake} from '../src/push.js';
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
    assert.deepEqual(f.calls, [{handle: target('B').handle, authorization: `Bearer ${target('B').credential}`, url: 'https://push.example.invalid/v1/wake'}]);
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

test('the gateway must be HTTPS except on loopback', () => {
  for (const gatewayUrl of ['http://push.example.invalid', 'ftp://x', 'not a url']) {
    assert.throws(() => new PushWake(':memory:', () => true, {gatewayUrl}), /invalid_push_gateway/);
  }
  new PushWake(':memory:', () => true, {gatewayUrl: 'http://127.0.0.1:8788'}).close();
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
