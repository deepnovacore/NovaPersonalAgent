import {test} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createServer} from 'node:http';
import type {AddressInfo} from 'node:net';
import {Gateway, createGatewayServer, type GatewayOptions} from '../src/gateway.js';
import type {PushProvider, PushStatus, WakeMessage} from '../src/providers.js';

function fixture(options: Partial<GatewayOptions> = {}, status: PushStatus = 'accepted') {
  const dir = mkdtempSync(join(tmpdir(), 'nova-push-'));
  const sent: WakeMessage[] = [];
  const provider: PushProvider = {send: async m => {sent.push(m);return {status};}};
  const gateway = new Gateway({statePath: join(dir, 'state'), providers: {fcm: provider, apns: provider}, ...options});
  return {gateway, sent, dir, close: () => {gateway.close();rmSync(dir, {recursive: true, force: true});}};
}

test('a wake reaches the registered token; the handle and credential reveal nothing of it', async () => {
  const f = fixture();
  try {
    const r = f.gateway.register({provider: 'apns', token: 'private-device-token', environment: 'sandbox'});
    assert.match(r.handle, /^[\w-]{43}$/);
    assert.ok(!JSON.stringify(r).includes('private-device-token'));
    assert.deepEqual(await f.gateway.wake(r.handle, r.credential), {status: 'accepted'});
    assert.deepEqual(f.sent, [{token: 'private-device-token', handle: r.handle, environment: 'sandbox'}]);
    await assert.rejects(f.gateway.wake(r.handle, 'wrong'), /unauthorized/);
    await assert.rejects(f.gateway.wake('not-a-handle', r.credential), /unauthorized/);
    assert.ok(!readFileSync(join(f.dir, 'state.sqlite'), 'latin1').includes(r.credential));
  } finally {f.close();}
});

test('registrations survive a restart; a second process on the same state is refused', async () => {
  const f = fixture();
  try {
    const r = f.gateway.register({provider: 'fcm', token: 't'});
    assert.throws(() => new Gateway({statePath: join(f.dir, 'state'), providers: {}}), /locked/);
    f.gateway.close();
    const reopened = new Gateway({statePath: join(f.dir, 'state'), providers: {fcm: {send: async () => ({status: 'accepted'})}}});
    try {assert.deepEqual(await reopened.wake(r.handle, r.credential), {status: 'accepted'});} finally {reopened.close();}
  } finally {f.close();}
});

test('renew rotates the token and extends the lease under the same handle', async () => {
  let now = 1_000_000;
  const f = fixture({now: () => now, leaseMs: 10_000});
  try {
    const r = f.gateway.register({provider: 'fcm', token: 'old'});
    now += 9_000;
    assert.deepEqual(f.gateway.renew(r.handle, r.credential, {provider: 'fcm', token: 'new'}), {handle: r.handle, expiresAt: now + 10_000});
    now += 9_000;
    await f.gateway.wake(r.handle, r.credential);
    assert.equal(f.sent[0]!.token, 'new');
    assert.throws(() => f.gateway.renew(r.handle, 'wrong', {provider: 'fcm', token: 'x'}), /unauthorized/);
    assert.throws(() => f.gateway.renew(r.handle, r.credential, {provider: 'mipush', token: 'x'} as never), /invalid_registration/);
    now += 10_000;
    await assert.rejects(f.gateway.wake(r.handle, r.credential), /unauthorized/);
  } finally {f.close();}
});

test('unregister and invalid-token feedback stop every handle of that token', async () => {
  const f = fixture({}, 'invalid_token');
  try {
    const a = f.gateway.register({provider: 'fcm', token: 'same'});
    const b = f.gateway.register({provider: 'fcm', token: 'same'});
    const other = f.gateway.register({provider: 'fcm', token: 'other'});
    f.gateway.unregister(other.handle, other.credential);
    await assert.rejects(f.gateway.wake(other.handle, other.credential), /unauthorized/);
    assert.deepEqual(await f.gateway.wake(a.handle, a.credential), {status: 'invalid_token'});
    await assert.rejects(f.gateway.wake(b.handle, b.credential), /unauthorized/);
  } finally {f.close();}
});

test('a device token keeps at most handlesPerDevice handles, evicting the oldest', async () => {
  let now = 1_000_000;
  const f = fixture({handlesPerDevice: 2, now: () => now});
  try {
    const first = f.gateway.register({provider: 'fcm', token: 't'});now++;
    const second = f.gateway.register({provider: 'fcm', token: 't'});now++;
    const third = f.gateway.register({provider: 'fcm', token: 't'});
    await assert.rejects(f.gateway.wake(first.handle, first.credential), /unauthorized/);
    for (const r of [second, third]) assert.equal((await f.gateway.wake(r.handle, r.credential)).status, 'accepted');
  } finally {f.close();}
});

test('daily quotas per handle, per device token and in total; spent before the provider answers', async () => {
  let calls = 0;
  const f = fixture({limits: {perHandle: 1, perDevice: 2, global: 3}});
  const failing = fixture({limits: {perHandle: 1}});
  try {
    const a = f.gateway.register({provider: 'fcm', token: 'one'});
    const b = f.gateway.register({provider: 'fcm', token: 'one'});
    const c = f.gateway.register({provider: 'fcm', token: 'one'});
    const d = f.gateway.register({provider: 'fcm', token: 'two'});
    const e = f.gateway.register({provider: 'fcm', token: 'three'});
    assert.equal((await f.gateway.wake(a.handle, a.credential)).status, 'accepted');
    assert.equal((await f.gateway.wake(a.handle, a.credential)).status, 'quota_exceeded');
    assert.equal((await f.gateway.wake(b.handle, b.credential)).status, 'accepted');
    assert.equal((await f.gateway.wake(c.handle, c.credential)).status, 'quota_exceeded');
    assert.equal((await f.gateway.wake(d.handle, d.credential)).status, 'accepted');
    assert.equal((await f.gateway.wake(e.handle, e.credential)).status, 'quota_exceeded');
    assert.equal(f.sent.length, 3);
    const throwing = new Gateway({statePath: join(failing.dir, 'other'), providers: {fcm: {send: async () => {calls++;throw new Error('provider-secret-body');}}}, limits: {perHandle: 1}});
    try {
      const r = throwing.register({provider: 'fcm', token: 'x'});
      assert.deepEqual(await throwing.wake(r.handle, r.credential), {status: 'unknown'});
      assert.deepEqual(await throwing.wake(r.handle, r.credential), {status: 'quota_exceeded'});
      assert.equal(calls, 1);
    } finally {throwing.close();}
  } finally {f.close();failing.close();}
});

test('registration validates provider, token and fields', () => {
  const f = fixture();
  const only = fixture();
  try {
    for (const bad of [{provider: 'mipush', token: 't'}, {provider: 'fcm', token: ''}, {provider: 'fcm', token: 'x'.repeat(4097)},
      {provider: 'apns', token: 't', environment: 'staging'}, {provider: 'fcm', token: 't', extra: 1}]) {
      assert.throws(() => f.gateway.register(bad as never), /invalid_registration|invalid_fields/);
    }
    const apnsOnly = new Gateway({statePath: join(only.dir, 'apns'), providers: {apns: {send: async () => ({status: 'accepted'})}}});
    try {assert.throws(() => apnsOnly.register({provider: 'fcm', token: 't'}), /invalid_registration/);} finally {apnsOnly.close();}
  } finally {f.close();only.close();}
});

test('HTTP contract: register, wake, renew, unregister; old routes are gone', async () => {
  const f = fixture();
  const server = createServer(createGatewayServer(f.gateway));
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  const call = async (method: string, path: string, body?: object, token?: string) => {
    const response = await fetch(base + path, {method, headers: {'content-type': 'application/json', ...(token ? {authorization: `Bearer ${token}`} : {})}, ...(body ? {body: JSON.stringify(body)} : {})});
    return {status: response.status, body: await response.json() as Record<string, unknown>};
  };
  try {
    const created = await call('POST', '/v1/registrations', {provider: 'fcm', token: 'device'});
    assert.equal(created.status, 201);
    const {handle, credential} = created.body as {handle: string; credential: string};
    assert.deepEqual(await call('POST', '/v1/wake', {handle}, credential), {status: 200, body: {status: 'accepted'}});
    assert.equal((await call('POST', '/v1/wake', {handle}, 'wrong')).status, 401);
    assert.equal((await call('POST', '/v1/wake', {handle, ciphertext: 'x'}, credential)).status, 400);
    assert.equal((await call('PUT', `/v1/registrations/${handle}`, {provider: 'fcm', token: 'rotated'}, credential)).status, 200);
    assert.equal((await call('POST', '/v1/push', {handle}, credential)).status, 404);
    assert.equal((await call('POST', '/v1/installations', {credential: 'x'})).status, 404);
    assert.deepEqual(await call('DELETE', `/v1/registrations/${handle}`, undefined, credential), {status: 200, body: {status: 'unregistered'}});
    assert.equal((await call('POST', '/v1/wake', {handle}, credential)).status, 401);
    assert.deepEqual(f.sent.map(m => m.token), ['device']);
  } finally {
    await new Promise(resolve => server.close(resolve));
    f.close();
  }
});
