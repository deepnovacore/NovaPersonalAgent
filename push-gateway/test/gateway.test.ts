import {test} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createServer} from 'node:http';
import type {AddressInfo} from 'node:net';
import {Gateway, createGatewayServer, type GatewayOptions} from '../src/gateway.js';
import type {PushProvider, PushStatus, WakeMessage} from '../src/providers.js';
import {generateKeyPairSync} from 'node:crypto';
import {grant, hub, subject} from './grants.js';
/** A registration body with a fresh valid grant (its own subject unless given). */
const g = <T extends object>(input: T, sub = subject(), iat = Date.now()) => ({...input, grant: grant({sub, iat, exp: iat + 600_000})});

function fixture(options: Partial<GatewayOptions> = {}, status: PushStatus = 'accepted') {
  const dir = mkdtempSync(join(tmpdir(), 'nova-push-'));
  const sent: WakeMessage[] = [];
  const provider: PushProvider = {send: async m => {sent.push(m);return {status};}};
  const gateway = new Gateway({statePath: join(dir, 'state'), providers: {fcm: provider, apns: provider}, hubKeys: [hub.publicKey], ...options});
  return {gateway, sent, dir, close: () => {gateway.close();rmSync(dir, {recursive: true, force: true});}};
}

test('a wake reaches the registered token; the handle and credential reveal nothing of it', async () => {
  const f = fixture();
  try {
    const r = f.gateway.register(g({provider: 'apns', token: 'private-device-token', environment: 'sandbox'}));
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
    const r = f.gateway.register(g({provider: 'fcm', token: 't'}));
    assert.throws(() => new Gateway({statePath: join(f.dir, 'state'), providers: {}, hubKeys: [hub.publicKey]}), /locked/);
    f.gateway.close();
    const reopened = new Gateway({statePath: join(f.dir, 'state'), providers: {fcm: {send: async () => ({status: 'accepted'})}}, hubKeys: [hub.publicKey]});
    try {assert.deepEqual(await reopened.wake(r.handle, r.credential), {status: 'accepted'});} finally {reopened.close();}
  } finally {f.close();}
});

test('renew rotates the token and extends the lease under the same handle', async () => {
  let now = 1_000_000;
  const f = fixture({now: () => now, leaseMs: 10_000});
  try {
    const sub = subject();
    const at = (t: number) => grant({sub, iat: t, exp: t + 600_000});
    const r = f.gateway.register(g({provider: 'fcm', token: 'old'}, sub, now));
    now += 9_000;
    assert.deepEqual(f.gateway.renew(r.handle, r.credential, {...{provider: 'fcm', token: 'new'}, grant: at(now)}), {handle: r.handle, expiresAt: now + 10_000});
    now += 9_000;
    await f.gateway.wake(r.handle, r.credential);
    assert.equal(f.sent[0]!.token, 'new');
    assert.throws(() => f.gateway.renew(r.handle, 'wrong', {...{provider: 'fcm', token: 'x'}, grant: at(now)}), /unauthorized/);
    assert.throws(() => f.gateway.renew(r.handle, r.credential, {...{provider: 'mipush', token: 'x'}, grant: at(now)} as never), /invalid_registration/);
    now += 10_000;
    await assert.rejects(f.gateway.wake(r.handle, r.credential), /unauthorized/);
  } finally {f.close();}
});

test('unregister and invalid-token feedback stop every handle of that token', async () => {
  const f = fixture({}, 'invalid_token');
  try {
    const a = f.gateway.register(g({provider: 'fcm', token: 'same'}));
    const b = f.gateway.register(g({provider: 'fcm', token: 'same'}));
    const other = f.gateway.register(g({provider: 'fcm', token: 'other'}));
    f.gateway.unregister(other.handle, other.credential);
    await assert.rejects(f.gateway.wake(other.handle, other.credential), /unauthorized/);
    assert.deepEqual(await f.gateway.wake(a.handle, a.credential), {status: 'invalid_token'});
    await assert.rejects(f.gateway.wake(b.handle, b.credential), /unauthorized/);
  } finally {f.close();}
});

test('a send the provider refuses is logged with its code and what was removed, never the token', async () => {
  const lines: string[] = [];
  const dir = mkdtempSync(join(tmpdir(), 'nova-push-'));
  const gateway = new Gateway({statePath: join(dir, 'state'), hubKeys: [hub.publicKey], onEvent: line => lines.push(line),
    providers: {apns: {send: async () => ({status: 'invalid_token', reason: 'DeviceTokenNotForTopic'})}}});
  try {
    const a = gateway.register(g({provider: 'apns', token: 'secret-apns-token', environment: 'production'}));
    gateway.register(g({provider: 'apns', token: 'secret-apns-token', environment: 'production'}));
    await gateway.wake(a.handle, a.credential);
    assert.equal(lines.length, 1);
    assert.match(lines[0]!, /^push_not_accepted provider=apns environment=production kind=wake status=invalid_token reason=DeviceTokenNotForTopic device=[a-f0-9]{12} handles_removed=2$/);
    assert.ok(!lines[0]!.includes('secret-apns-token'));
  } finally {gateway.close();rmSync(dir, {recursive: true, force: true});}
});

test('a send the gateway itself holds back for quota is logged too', async () => {
  const lines: string[] = [];
  const f = fixture({onEvent: line => lines.push(line), limits: {perHandle: 1}});
  try {
    const a = f.gateway.register(g({provider: 'fcm', token: 't'}));
    await f.gateway.wake(a.handle, a.credential);
    assert.deepEqual(await f.gateway.wake(a.handle, a.credential), {status: 'quota_exceeded'});
    assert.equal(lines.length, 1);
    assert.match(lines[0]!, /status=quota_exceeded reason=gateway_quota /);
  } finally {f.close();}
});

test('an accepted send logs nothing; a throwing log never fails the send', async () => {
  const f = fixture({onEvent: () => {throw new Error('log down');}});
  try {
    const a = f.gateway.register(g({provider: 'fcm', token: 't'}));
    assert.deepEqual(await f.gateway.wake(a.handle, a.credential), {status: 'accepted'});
  } finally {f.close();}
  const r = fixture({onEvent: () => {throw new Error('log down');}}, 'rejected');
  try {
    const a = r.gateway.register(g({provider: 'fcm', token: 't'}));
    assert.deepEqual(await r.gateway.wake(a.handle, a.credential), {status: 'rejected'});
  } finally {r.close();}
});

test('a device token keeps at most handlesPerDevice handles, evicting the oldest', async () => {
  let now = 1_000_000;
  const f = fixture({handlesPerDevice: 2, now: () => now});
  try {
    const first = f.gateway.register(g({provider: 'fcm', token: 't'}, subject(), now));now++;
    const second = f.gateway.register(g({provider: 'fcm', token: 't'}, subject(), now));now++;
    const third = f.gateway.register(g({provider: 'fcm', token: 't'}, subject(), now));
    await assert.rejects(f.gateway.wake(first.handle, first.credential), /unauthorized/);
    for (const r of [second, third]) assert.equal((await f.gateway.wake(r.handle, r.credential)).status, 'accepted');
  } finally {f.close();}
});

test('daily quotas per handle, per device token and in total; spent before the provider answers', async () => {
  let calls = 0;
  const f = fixture({limits: {perHandle: 1, perDevice: 2, global: 3}});
  const failing = fixture({limits: {perHandle: 1}});
  try {
    const a = f.gateway.register(g({provider: 'fcm', token: 'one'}));
    const b = f.gateway.register(g({provider: 'fcm', token: 'one'}));
    const c = f.gateway.register(g({provider: 'fcm', token: 'one'}));
    const d = f.gateway.register(g({provider: 'fcm', token: 'two'}));
    const e = f.gateway.register(g({provider: 'fcm', token: 'three'}));
    assert.equal((await f.gateway.wake(a.handle, a.credential)).status, 'accepted');
    assert.equal((await f.gateway.wake(a.handle, a.credential)).status, 'quota_exceeded');
    assert.equal((await f.gateway.wake(b.handle, b.credential)).status, 'accepted');
    assert.equal((await f.gateway.wake(c.handle, c.credential)).status, 'quota_exceeded');
    assert.equal((await f.gateway.wake(d.handle, d.credential)).status, 'accepted');
    assert.equal((await f.gateway.wake(e.handle, e.credential)).status, 'quota_exceeded');
    assert.equal(f.sent.length, 3);
    const throwing = new Gateway({statePath: join(failing.dir, 'other'), providers: {fcm: {send: async () => {calls++;throw new Error('provider-secret-body');}}}, hubKeys: [hub.publicKey], limits: {perHandle: 1}});
    try {
      const r = throwing.register(g({provider: 'fcm', token: 'x'}));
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
    const apnsOnly = new Gateway({statePath: join(only.dir, 'apns'), providers: {apns: {send: async () => ({status: 'accepted'})}}, hubKeys: [hub.publicKey]});
    try {assert.throws(() => apnsOnly.register(g({provider: 'fcm', token: 't'})), /invalid_registration/);} finally {apnsOnly.close();}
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
    assert.equal((await call('POST', '/v1/registrations', {provider: 'fcm', token: 'device'})).status, 401);
    assert.equal((await call('POST', '/v1/registrations', {provider: 'fcm', token: 'device', grant: 'forged.grant'})).status, 401);
    const sub = subject();
    const created = await call('POST', '/v1/registrations', {provider: 'fcm', token: 'device', grant: grant({sub})});
    assert.equal(created.status, 201);
    const {handle, credential} = created.body as {handle: string; credential: string};
    assert.deepEqual(await call('POST', '/v1/wake', {handle}, credential), {status: 200, body: {status: 'accepted'}});
    assert.equal((await call('POST', '/v1/wake', {handle}, 'wrong')).status, 401);
    assert.equal((await call('POST', '/v1/wake', {handle, ciphertext: 'x'}, credential)).status, 400);
    assert.equal((await call('PUT', `/v1/registrations/${handle}`, {provider: 'fcm', token: 'rotated', grant: grant({sub})}, credential)).status, 200);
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

// Changes the signature's first character, which always changes its bytes. Rewriting the last two characters did not:
// the last one carries only two bits, so about one grant in 256 stayed valid.
const tampered = (value: string) => {const at = value.indexOf('.') + 1; return value.slice(0, at) + (value[at] === 'A' ? 'B' : 'A') + value.slice(at + 1);};
test('registration needs a valid grant from a trusted hub; one handle per subject', async () => {
  const f = fixture();
  const stranger = generateKeyPairSync('ed25519');
  try {
    const now = Date.now();
    const input = {provider: 'fcm' as const, token: 't'};
    for (const bad of [undefined, '', 'x.y', grant({}, stranger.privateKey), grant({exp: now - 1}), grant({iat: now - 1_000, exp: now + 15 * 60_000}),
      grant({iat: now + 120_000, exp: now + 300_000}), grant({v: 2}), grant({sub: 'short'}), tampered(grant({}))]) {
      assert.throws(() => f.gateway.register({...input, grant: bad} as never), /invalid_grant/);
    }
    // A second trusted hub key is accepted too.
    const second = new Gateway({statePath: join(f.dir, 'two'), providers: {fcm: {send: async () => ({status: 'accepted'})}}, hubKeys: [stranger.publicKey, hub.publicKey]});
    try {second.register({...input, grant: grant()});} finally {second.close();}
    // Registering again under the same subject replaces the earlier handle.
    const sub = subject();
    const first = f.gateway.register({...input, grant: grant({sub})});
    const again = f.gateway.register({...input, grant: grant({sub})});
    await assert.rejects(f.gateway.wake(first.handle, first.credential), /unauthorized/);
    assert.equal((await f.gateway.wake(again.handle, again.credential)).status, 'accepted');
    // Renewal needs a grant for the same subject: a removed device gets none, another device's does not fit.
    assert.throws(() => f.gateway.renew(again.handle, again.credential, {...input, grant: grant()}), /invalid_grant/);
    assert.throws(() => f.gateway.renew(again.handle, again.credential, {...input, grant: grant({sub, exp: now - 1})}), /invalid_grant/);
    f.gateway.renew(again.handle, again.credential, {...input, grant: grant({sub})});
    assert.throws(() => new Gateway({statePath: join(f.dir, 'none'), providers: {}, hubKeys: []}), /no_hub_keys/);
  } finally {f.close();}
});

// 12-hub-spec §2.7.1: an encrypted notice rides on a wake.
const jwe = (ciphertext = 'Y2lwaGVy') => `${Buffer.from('{"alg":"dir","enc":"A256GCM"}').toString('base64url')}..AAAAAAAAAAAAAAAA.${ciphertext}.AAAAAAAAAAAAAAAAAAAAAA`;

test('a notice passes through untouched; malformed ones are refused before any send', async () => {
  const f = fixture();
  try {
    const r = f.gateway.register(g({provider: 'apns', token: 't', environment: 'sandbox'}));
    assert.deepEqual(await f.gateway.wake(r.handle, r.credential, {ciphertext: jwe(), tag: 'task_1'}), {status: 'accepted'});
    assert.deepEqual(f.sent.at(-1), {token: 't', handle: r.handle, environment: 'sandbox', notice: {ciphertext: jwe(), tag: 'task_1'}});
    const other = Buffer.from('{"alg":"dir","enc":"A128GCM"}').toString('base64url');
    for (const bad of [{ciphertext: 'x'}, {ciphertext: jwe('a'.repeat(3000))}, {ciphertext: jwe().replace('..', '.key.')},
      {ciphertext: `${other}..AAAA.AAAA.AAAA`}, {ciphertext: jwe(), tag: 'bad tag'}, {ciphertext: jwe(), tag: 'x'.repeat(65)}]) {
      await assert.rejects(f.gateway.wake(r.handle, r.credential, bad), /invalid_notice/);
    }
    assert.equal(f.sent.length, 1);
  } finally {f.close();}
});

test('visible notices have their own daily allowance per handle; silent wakes keep theirs', async () => {
  const f = fixture({limits: {perHandleNotice: 2}});
  try {
    const r = f.gateway.register(g({provider: 'fcm', token: 't'}));
    for (const expected of ['accepted', 'accepted', 'quota_exceeded']) assert.equal((await f.gateway.wake(r.handle, r.credential, {ciphertext: jwe()})).status, expected);
    assert.equal((await f.gateway.wake(r.handle, r.credential)).status, 'accepted');
  } finally {f.close();}
});

test('HTTP: /v1/wake takes an optional ciphertext and tag', async () => {
  const f = fixture();
  const server = createServer(createGatewayServer(f.gateway));
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  const call = async (body: object, token: string) => (await fetch(base + '/v1/wake', {method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${token}`}, body: JSON.stringify(body)})).status;
  try {
    const r = f.gateway.register(g({provider: 'fcm', token: 'device'}));
    assert.equal(await call({handle: r.handle, ciphertext: jwe(), tag: 'k'}, r.credential), 200);
    assert.equal(await call({handle: r.handle, tag: 'k'}, r.credential), 400);
    assert.equal(await call({handle: r.handle, ciphertext: jwe(), extra: 1}, r.credential), 400);
    assert.deepEqual(f.sent.map(m => m.notice), [{ciphertext: jwe(), tag: 'k'}]);
  } finally {
    await new Promise(resolve => server.close(resolve));
    f.close();
  }
});
