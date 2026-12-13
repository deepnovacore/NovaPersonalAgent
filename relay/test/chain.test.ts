import assert from 'node:assert/strict';
import {createHash, generateKeyPairSync} from 'node:crypto';
import {mkdtempSync, readFileSync, rmSync} from 'node:fs';
import {createServer, request} from 'node:http';
import type {AddressInfo} from 'node:net';
import {DatabaseSync} from 'node:sqlite';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {test} from 'node:test';
import {RelayClient} from '../src/client.js';
import {
  generateDeviceIdentity,
  signChainRecord,
  signControl,
  signLogEntry,
  signLogSnapshot,
  unwrapContentKey,
  type DeviceIdentity,
} from '../src/crypto.js';
import {decodeChainRecord, RECOVERY, replayChain} from '../src/chain.js';
import {SecurityStore} from '../src/security.js';
import {SeenDevices} from '../src/seen.js';
import type {RelayPrincipal} from '../src/protocol.js';
import {RelayServer} from '../src/server.js';
import {pub, Writer} from './chain-writer.js';

const bootstrapToken = 'test-deployment-token-long-enough-32';

async function fixture() {
  const dir = mkdtempSync(join(tmpdir(), 'nova-chain-'));
  const store = new SecurityStore(join(dir, 'security.sqlite'), {bootstrapToken});
  const [a, b, c, recovery] = await Promise.all([1, 2, 3, 4].map(() => generateDeviceIdentity()));
  const w = new Writer(recovery!);
  const genesis = await w.genesis(a!);
  const created = store.createChainSpace(genesis, bootstrapToken);
  w.accepted(genesis);
  const append = (jws: string) => {
    const result = store.appendChain(jws);
    w.accepted(jws);
    return result;
  };
  const login = async (d: DeviceIdentity) => {
    const ch = store.beginLogin(w.space, d.device);
    const proof = await signControl(
      {v: 1, purpose: 'relay-login', challengeId: ch.id, nonce: ch.nonce, space: ch.space, device: ch.device, epoch: ch.epoch, expiresAt: ch.expiresAt},
      d.signingPrivateKey,
    );
    return store.completeLogin({challengeId: ch.id, proof});
  };
  return {
    dir, store, a: a!, b: b!, c: c!, recovery: recovery!, w, created, genesis, append, login,
    close() {
      store.close();
      rmSync(dir, {recursive: true, force: true});
    },
  };
}

test('seen devices keep the last stated kind', () => {
  let now = 1;
  const seen = new SeenDevices(() => now);
  const p = {space: 's', device: 'd', epoch: 1} as RelayPrincipal;
  seen.touch(p, 'desktop');
  now = 5;
  seen.touch(p, undefined);
  seen.touch({...p, device: 'e'}, 'toaster');
  assert.deepEqual(seen.list(p), {d: {at: 5, kind: 'desktop'}, e: {at: 5, kind: null}});
});

test('seen devices forget removed members', () => {
  const seen = new SeenDevices(() => 1);
  const p = {space: 's', device: 'd', epoch: 1} as RelayPrincipal;
  seen.touch(p, 'desktop');
  seen.touch({...p, device: 'e'}, 'phone');
  seen.prune('s', device => device === 'd');
  assert.deepEqual(Object.keys(seen.list(p)), ['d']);
});

test('the security clock ignores rollbacks but thaws after a corrected forward jump', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-clock-'));
  let now = 1_000_000;
  const store = new SecurityStore(join(dir, 'security.sqlite'), {bootstrapToken, now: () => now});
  try {
    const [a, recovery] = await Promise.all([generateDeviceIdentity(), generateDeviceIdentity()]);
    const w = new Writer(recovery);
    const genesis = await w.genesis(a);
    store.createChainSpace(genesis, bootstrapToken);
    w.accepted(genesis);
    // A challenge lives a minute from the hub's clock.
    const clock = () => store.beginLogin(w.space, a.device).expiresAt - 60_000;
    now -= 60_000;
    assert.equal(clock(), 1_000_000);
    // A day ahead, then corrected: the stored time is held to an hour past the wall clock.
    now += 86_460_000;
    clock();
    now = 1_001_000;
    assert.equal(clock(), 1_001_000 + 3_600_000);
  } finally {
    store.close();
    rmSync(dir, {recursive: true, force: true});
  }
});

test('pulling the security clock back does not revive an expired session', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-clock-'));
  let now = 10_000_000;
  const store = new SecurityStore(join(dir, 'security.sqlite'), {bootstrapToken, now: () => now});
  try {
    const [a, recovery] = await Promise.all([generateDeviceIdentity(), generateDeviceIdentity()]);
    const w = new Writer(recovery);
    const genesis = await w.genesis(a);
    store.createChainSpace(genesis, bootstrapToken);
    w.accepted(genesis);
    const login = async () => {
      const ch = store.beginLogin(w.space, a.device);
      const proof = await signControl(
        {v: 1, purpose: 'relay-login', challengeId: ch.id, nonce: ch.nonce, space: ch.space, device: ch.device, epoch: ch.epoch, expiresAt: ch.expiresAt},
        a.signingPrivateKey,
      );
      return `Bearer ${store.completeLogin({challengeId: ch.id, proof}).token}`;
    };
    const token = await login();
    assert.equal(store.authenticate(token).device, a.device);
    // A day ahead: the 15-minute session expires.
    now += 86_400_000;
    assert.throws(() => store.authenticate(token), /unauthorized/);
    // Corrected to two hours before the login: the held clock would land inside the session's lifetime again.
    now = 10_000_000 - 7_200_000;
    assert.throws(() => store.authenticate(token), /unauthorized/);
    assert.equal(store.authenticate(await login()).device, a.device);
  } finally {
    store.close();
    rmSync(dir, {recursive: true, force: true});
  }
});

test('seen devices survive a restart, so the first device back does not look like the only one', () => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-seen-'));
  try {
    let now = 1_000;
    const path = join(dir, 'log.sqlite');
    const p = {space: 's', device: 'd', epoch: 1} as RelayPrincipal;
    let seen = new SeenDevices(() => now, path);
    seen.touch(p, 'desktop');
    now += 30_000;
    // Within a minute only memory moves; a kind change or a minute later is written.
    seen.touch(p, undefined);
    seen.touch({...p, device: 'e'}, 'phone');
    seen.close();
    seen = new SeenDevices(() => now, path);
    assert.deepEqual(seen.list(p), {d: {at: 1_000, kind: 'desktop'}, e: {at: 31_000, kind: 'phone'}});
    seen.close();
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('genesis names the Space by its payload hash, and the chain is readable by Space id', async () => {
  const f = await fixture();
  try {
    const payload = Buffer.from(f.genesis.split('.')[1]!, 'base64url');
    assert.equal(f.created.space, createHash('sha256').update(payload).digest('base64url'));
    assert.deepEqual(f.created, {space: f.w.space, length: 1, head: f.w.space, epoch: 1});
    assert.throws(() => f.store.createChainSpace(f.genesis, bootstrapToken), /space_exists/);
    assert.throws(() => f.store.createChainSpace(f.genesis, 'wrong'), /bootstrap_denied/);
    assert.deepEqual(f.store.readChain(f.w.space), {records: [f.genesis], length: 1});
    assert.throws(() => f.store.readChain('nobody'), /space_unknown/);
    const session = await f.login(f.a);
    assert.equal(session.principal.epoch, 1);
    const delivery = await unwrapContentKey(decodeChainRecord(f.genesis).record.keys[RECOVERY]!, f.recovery.encryptionPrivateKey);
    assert.equal(delivery.recipient, RECOVERY);
  } finally {
    f.close();
  }
});

test('any member invites; the new device asks with the secret; an add admits it and clears the request', async () => {
  const f = await fixture();
  try {
    f.append(await f.w.add(f.a, f.b));
    const b = (await f.login(f.b)).principal;
    const invite = f.store.createInvitation(b);
    assert.equal(invite.host, f.b.device);
    const value = {invitationId: invite.id, secret: invite.secret, ...pub(f.c), business_versions: [1]};
    const request = f.store.requestPairing({...value, proof: await signControl({v: 1, purpose: 'pair-request', ...value}, f.c.signingPrivateKey)});
    assert.deepEqual(f.store.pendingPairings(b).map(r => r.id), [request.id]);
    f.append(await f.w.add(f.b, f.c));
    assert.deepEqual(f.store.pendingPairings(b), []);
    assert.equal((await f.login(f.c)).principal.device, f.c.device);
    assert.equal(f.store.readChain(f.w.space).length, 3);
  } finally {
    f.close();
  }
});

test('a new epoch drops invitations and join requests made before it; the chain length is capped', async () => {
  const f = await fixture();
  try {
    f.append(await f.w.add(f.a, f.b));
    const b = (await f.login(f.b)).principal;
    // b invites (and a device asks), then b is removed: neither may outlive it.
    const asked = f.store.createInvitation(b);
    const kept = f.store.createInvitation(b);
    const value = {invitationId: asked.id, secret: asked.secret, ...pub(f.c), business_versions: [1]};
    f.store.requestPairing({...value, proof: await signControl({v: 1, purpose: 'pair-request', ...value}, f.c.signingPrivateKey)});
    f.append(await f.w.remove(f.a, f.b.device));
    const a = (await f.login(f.a)).principal;
    assert.deepEqual(f.store.pendingPairings(a), []);
    const late = {invitationId: kept.id, secret: kept.secret, ...pub(f.c), business_versions: [1]};
    const proof = await signControl({v: 1, purpose: 'pair-request', ...late}, f.c.signingPrivateKey);
    assert.throws(() => f.store.requestPairing({...late, proof}), /invalid_invitation/);
    const records = f.store.readChain(f.w.space).records;
    assert.equal(records.length, 3);
    assert.throws(() => replayChain(records, 16, 2), /chain_capacity/);
  } finally {
    f.close();
  }
});

test('a device removes itself (a phone deleting the Space): the hub takes it and keeps it out', async () => {
  const f = await fixture();
  try {
    f.append(await f.w.add(f.a, f.b));
    f.append(await f.w.remove(f.b, f.b.device));
    const state = replayChain(f.store.readChain(f.w.space).records)!;
    assert.deepEqual([...state.members.keys()], [f.a.device]);
    assert.equal(state.epoch, 2);
    await assert.rejects(f.login(f.b));
  } finally {
    f.close();
  }
});

test('logins are single-use, and one device repeating challenges keeps only its newest two', async () => {
  const f = await fixture();
  try {
    const sign = (c: {id: string; nonce: string; space: string; device: string; epoch: number; expiresAt: number}, d: DeviceIdentity) =>
      signControl({v: 1, purpose: 'relay-login', challengeId: c.id, nonce: c.nonce, space: c.space, device: c.device, epoch: c.epoch, expiresAt: c.expiresAt}, d.signingPrivateKey);
    const once = f.store.beginLogin(f.w.space, f.a.device);
    const proof = await sign(once, f.a);
    const session = f.store.completeLogin({challengeId: once.id, proof});
    assert.deepEqual(f.store.authenticate(`Bearer ${session.token}`), session.principal);
    assert.throws(() => f.store.completeLogin({challengeId: once.id, proof}), /invalid_challenge/);
    assert.throws(() => f.store.authenticate('Bearer forged'), /unauthorized/);
    const issued = Array.from({length: 100}, () => f.store.beginLogin(f.w.space, f.a.device));
    assert.throws(() => f.store.completeLogin({challengeId: issued[97]!.id, proof: 'unused'}), /invalid_challenge/);
    const newest = issued[99]!;
    assert.equal(f.store.completeLogin({challengeId: newest.id, proof: await sign(newest, f.a)}).principal.device, f.a.device);
  } finally {
    f.close();
  }
});

test('two devices removing each other at once: the first wins, the other is out and its later records fail', async () => {
  const f = await fixture();
  try {
    f.append(await f.w.add(f.a, f.b));
    const sessionB = await f.login(f.b);
    const aRemovesB = await f.w.remove(f.a, f.b.device);
    const bRemovesA = await f.w.remove(f.b, f.a.device);
    f.append(aRemovesB);
    assert.throws(() => f.store.appendChain(bRemovesA), /chain_conflict/);
    // Re-signed on the fresh head, B is no longer a member.
    f.w.members.delete(f.b.device);
    assert.throws(() => f.store.appendChain(signedLike(f, f.b)), /not_a_member/);
    assert.throws(() => f.store.authenticate(`Bearer ${sessionB.token}`), /unauthorized/);
    assert.throws(() => f.store.beginLogin(f.w.space, f.b.device), /device_inactive/);
    assert.equal(f.store.getSpace(f.w.space).epoch, 2);
    assert.equal((await f.login(f.a)).principal.epoch, 2);
  } finally {
    f.close();
  }
});

async function refuses(f: Awaited<ReturnType<typeof fixture>>, record: Promise<string>, error: RegExp): Promise<void> {
  const jws = await record;
  assert.throws(() => f.store.appendChain(jws), error);
}

/** A rekey signed by `signer` on the current head. */
function signedLike(f: Awaited<ReturnType<typeof fixture>>, signer: DeviceIdentity): string {
  const header = Buffer.from(JSON.stringify({alg: 'EdDSA', typ: 'nova-chain+jws'})).toString('base64url');
  const body = Buffer.from(JSON.stringify({v: 1, space: f.w.space, index: f.w.length, prev: f.w.head, kind: 'rekey', at: 1, signer: signer.device, epoch: f.w.epoch + 1, keys: {}})).toString('base64url');
  return `${header}.${body}.${Buffer.alloc(64).toString('base64url')}`;
}

test('the recovery code adds a device and rekeys; old sessions go stale; a removed device stays out', async () => {
  const f = await fixture();
  try {
    f.append(await f.w.add(f.a, f.b));
    f.append(await f.w.remove(f.a, f.b.device));
    f.w.members.delete(f.b.device);
    const sessionA = await f.login(f.a);
    const d = await generateDeviceIdentity();
    const record = await f.w.recover(d);
    assert.deepEqual(f.append(record).epoch, 3);
    assert.throws(() => f.store.authenticate(`Bearer ${sessionA.token}`), /unauthorized/);
    const sessionD = await f.login(d);
    assert.equal(sessionD.principal.epoch, 3);
    const mine = await unwrapContentKey(decodeChainRecord(record).record.keys[d.device]!, d.encryptionPrivateKey);
    assert.equal(mine.epoch, 3);
    assert.equal(decodeChainRecord(record).record.keys[f.b.device], undefined);
    assert.throws(() => f.store.beginLogin(f.w.space, f.b.device), /device_inactive/);
    // Recovery only adds: a member signing as recovery is refused.
    const forged = await signChainRecord({...decodeChainRecord(await f.w.recover(await generateDeviceIdentity())).record}, f.a.signingPrivateKey);
    assert.throws(() => f.store.appendChain(forged), /invalid_signature/);
  } finally {
    f.close();
  }
});

test('forgeries are refused: non-member, tampered payload, stale prev, re-joins, wrong keys or epoch, past 16 devices', async () => {
  const f = await fixture();
  try {
    const stranger = await generateDeviceIdentity();
    assert.throws(() => f.store.appendChain(signedLike(f, stranger)), /not_a_member/);
    // A whole identity (with private keys) or any unknown field in a record is refused, never published.
    const leaky = decodeChainRecord(await f.w.add(f.a, f.b)).record;
    f.w.members.delete(f.b.device);
    await refuses(f, signChainRecord({...leaky, device: f.b}, f.a.signingPrivateKey), /invalid_chain_record/);
    await refuses(f, signChainRecord({...leaky, note: 'x'}, f.a.signingPrivateKey), /invalid_chain_record/);
    const add = await f.w.add(f.a, f.b);
    const [h, , s] = add.split('.');
    const tampered = JSON.parse(Buffer.from(add.split('.')[1]!, 'base64url').toString());
    tampered.device.device = 'someone-else';
    assert.throws(() => f.store.appendChain(`${h}.${Buffer.from(JSON.stringify(tampered)).toString('base64url')}.${s}`), /invalid_signature/);
    f.append(add);
    assert.throws(() => f.store.appendChain(add), /chain_conflict/);
    f.w.members.delete(f.b.device);
    await refuses(f, f.w.add(f.a, f.b), /device_exists/);
    f.append(await f.w.remove(f.a, f.b.device));
    f.w.members.delete(f.b.device);
    // A removed device id or signing key never comes back.
    await refuses(f, f.w.add(f.a, f.b), /device_exists/);
    f.w.members.delete(f.b.device);
    const fresh = await generateDeviceIdentity();
    await refuses(f, f.w.add(f.a, {...fresh, signingPublicKey: f.b.signingPublicKey}), /device_exists/);
    f.w.members.delete(fresh.device);
    const badKeys = await signChainRecord({...decodeChainRecord(await f.w.add(f.a, fresh)).record, keys: {}}, f.a.signingPrivateKey);
    f.w.members.delete(fresh.device);
    assert.throws(() => f.store.appendChain(badKeys), /invalid_chain_keys/);
    const {device: _unused, ...rekey} = decodeChainRecord(await f.w.remove(f.a, 'nobody')).record;
    await refuses(f, signChainRecord({...rekey, kind: 'rekey', epoch: f.w.epoch + 2}, f.a.signingPrivateKey), /invalid_chain_epoch/);
    await refuses(f, f.w.remove(f.a, f.a.device), /last_member/);
    for (let i = 1; i < 16; i++) f.append(await f.w.add(f.a, await generateDeviceIdentity()));
    assert.equal(f.w.members.size, 16);
    await refuses(f, f.w.add(f.a, await generateDeviceIdentity()), /chain_capacity/);
  } finally {
    f.close();
  }
});

test('a hub behind a path prefix: the client keeps the prefix on every route', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-chain-prefix-'));
  const service = new RelayServer({securityPath: join(dir, 'security.sqlite'), spaceLogPath: join(dir, 'log.sqlite'), bootstrapToken});
  const origin = new URL(await service.listen());
  // A shared reverse proxy serving the hub under /space/hub/ and stripping the prefix, as nginx does.
  const seen: string[] = [];
  const proxy = createServer((req, res) => {
    seen.push(req.url!);
    if (!req.url!.startsWith('/space/hub/')) {res.writeHead(404).end();return;}
    const upstream = request({host: origin.hostname, port: origin.port, method: req.method, path: req.url!.slice('/space/hub'.length), headers: req.headers},
      reply => {res.writeHead(reply.statusCode!, reply.headers);reply.pipe(res);});
    req.pipe(upstream);
  });
  await new Promise<void>(done => proxy.listen(0, '127.0.0.1', done));
  const url = `http://127.0.0.1:${(proxy.address() as AddressInfo).port}/space/hub`;
  try {
    const [a, recovery] = await Promise.all([1, 2].map(() => generateDeviceIdentity()));
    const w = new Writer(recovery!);
    const anon = new RelayClient({url, space: 'x', device: 'x', signChallenge: () => ''});
    const genesis = await w.genesis(a!);
    assert.equal((await anon.createChainSpace(genesis, bootstrapToken)).length, 1);
    w.accepted(genesis);
    assert.equal((await anon.readChain(w.space)).length, 1);
    const member = new RelayClient({url: `${url}/`, space: w.space, device: a!.device, signChallenge: c =>
      signControl({v: 1, purpose: 'relay-login', challengeId: c.id, nonce: c.nonce, space: c.space, device: c.device, epoch: c.epoch, expiresAt: c.expiresAt}, a!.signingPrivateKey)});
    const entry = await signLogEntry({v: 1, space: w.space, id: 'r-1', from: a!.device, epoch: 1, body: 'aGk='}, a!.signingPrivateKey);
    assert.deepEqual(await member.appendLog('ledger', entry), {status: 'ok', seq: 1});
    assert.equal((await member.readLog('ledger')).entries.length, 1);
    assert.ok(seen.length >= 5 && seen.every(path => path.startsWith('/space/hub/v1/')), seen.join(' '));
  } finally {
    await new Promise(done => proxy.close(done));
    await service.close();
    rmSync(dir, {recursive: true, force: true});
  }
});

test('over HTTP: chain Space, member logs, removal locks the device out, the database holds no secrets', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-chain-http-'));
  // Handles the push gateway was asked to wake (12 §2.7).
  const wakes: string[] = [];
  const service = new RelayServer({
    securityPath: join(dir, 'security.sqlite'),
    spaceLogPath: join(dir, 'mailbox.sqlite.log.sqlite'),
    bootstrapToken,
    push: {gatewayUrl: 'https://push.example.invalid', grantKey: generateKeyPairSync('ed25519').privateKey, intervalMs: 1, fetch: async (_url, init) => {
      wakes.push(JSON.parse(String(init!.body)).handle);
      return Response.json({status: 'accepted'});
    }},
  });
  const target = (n: string) => ({handle: n.repeat(43), credential: `${n}c`.repeat(22).slice(0, 43)});
  const woken = async () => {await new Promise(resolve => setTimeout(resolve, 5));await service.push!.settled();return wakes.splice(0);};
  const url = await service.listen();
  const [a, b, recovery] = await Promise.all([1, 2, 3].map(() => generateDeviceIdentity()));
  const w = new Writer(recovery!);
  const client = (d: DeviceIdentity) =>
    new RelayClient({
      url,
      space: w.space,
      device: d.device,
      signChallenge: c =>
        signControl({v: 1, purpose: 'relay-login', challengeId: c.id, nonce: c.nonce, space: c.space, device: c.device, epoch: c.epoch, expiresAt: c.expiresAt}, d.signingPrivateKey),
    });
  const anon = new RelayClient({url, space: 'x', device: 'x', signChallenge: () => ''});
  try {
    const genesis = await w.genesis(a!);
    await assert.rejects(() => anon.createChainSpace(genesis, 'wrong'), /bootstrap_denied/);
    assert.equal((await anon.createChainSpace(genesis, bootstrapToken)).length, 1);
    w.accepted(genesis);
    const add = await w.add(a!, b!);
    await anon.appendChain(add);
    w.accepted(add);
    assert.equal((await anon.readChain(w.space)).length, 2);
    const ca = client(a!);
    const cb = client(b!);
    const key = w.contentKeys.get(1)!;
    assert.equal(await ca.setPushTarget(target('A')), 'ok');
    assert.equal(await cb.setPushTarget(target('B')), 'ok');
    assert.match((await cb.pushGrant())!, /^[\w-]+\.[\w-]+$/);
    const entry = await signLogEntry({v: 1, space: w.space, id: 'r-1', from: b!.device, epoch: 1, body: Buffer.from('c2VjcmV0', 'base64').toString('base64')}, b!.signingPrivateKey);
    await assert.rejects(() => cb.appendLog('ledger', {...entry, body: 'dGFtcGVyZWQ='}), /signature/);
    assert.deepEqual(await cb.appendLog('ledger', entry), {status: 'ok', seq: 1});
    assert.deepEqual(await cb.appendLog('ledger', entry), {status: 'duplicate', seq: 1});
    // A content-free wakeup for the other member, never the writer; a duplicate wakes nobody.
    assert.deepEqual(await woken(), [target('A').handle]);
    await assert.rejects(() => cb.appendLog('mail', entry), /invalid_log/);
    const snap = await signLogSnapshot({v: 1, space: w.space, snapshotSeq: 1, from: a!.device, epoch: 1, parts: ['YQ==', 'Yg==']}, a!.signingPrivateKey);
    assert.equal(await ca.putLogSnapshot('ledger', snap, 1), 'ok');
    assert.deepEqual((await cb.getLogSnapshot('ledger'))?.parts, ['YQ==', 'Yg==']);
    // S7: the hub notes when each member last reached it.
    const seen = service.seen.list({space: w.space} as RelayPrincipal);
    assert.deepEqual(Object.keys(seen).sort(), [a!.device, b!.device].sort());
    assert.equal(seen[a!.device]!.kind, null);
    await assert.rejects(() => cb.readLog('ledger', {after: 0}), /cursor_expired/);
    assert.deepEqual((await cb.logStatus('ledger')).maxT, {[b!.device]: 1});
    assert.equal(await ca.deleteLog('ledger', 1), 'not_sole');
    const removal = await w.remove(a!, b!.device);
    await anon.appendChain(removal);
    w.accepted(removal);
    w.members.delete(b!.device);
    await assert.rejects(() => cb.readLog('ledger'), /device_inactive|unauthorized/);
    // A removed device gets no new registration grant, so its gateway lease runs out.
    await assert.rejects(() => cb.pushGrant(), /device_inactive|unauthorized/);
    // A's session is at the old epoch; the client logs in again at the new one.
    await assert.rejects(() => ca.logStatus('ledger'), /unauthorized/);
    assert.equal((await ca.logStatus('ledger')).lastSeq, 1);
    assert.equal(await ca.deleteLog('ledger', 1), 'ok');
    // The recovery code brings in D at epoch 3; D writes and reads logs and a snapshot at the size limit, B gets nothing.
    const d = await generateDeviceIdentity();
    const recovered = await w.recover(d);
    await anon.appendChain(recovered);
    w.accepted(recovered);
    const cd = client(d);
    const e3 = await signLogEntry({v: 1, space: w.space, id: 'r-1', from: d.device, epoch: 3, body: 'ZXBvY2gz'}, d.signingPrivateKey);
    assert.deepEqual(await cd.appendLog('ledger', e3), {status: 'ok', seq: 1});
    // The removed device is not woken, and its target is gone.
    assert.deepEqual(await woken(), [target('A').handle]);
    const targets = new DatabaseSync(join(dir, 'mailbox.sqlite.log.sqlite'));
    assert.deepEqual(targets.prepare('SELECT device FROM push_targets').all().map(r => r.device), [a!.device]);
    targets.close();
    // Thirteen 64 KiB parts: the signed payload is past both the compact-JWS cap and the default body limit, within the snapshot limit.
    const part = 'QUFB'.repeat(16_384);
    const parts = Array.from({length: 13}, () => part);
    const full = await signLogSnapshot({v: 1, space: w.space, snapshotSeq: 1, from: d.device, epoch: 3, parts}, d.signingPrivateKey);
    assert.ok(JSON.stringify(full).length > 13 * 65_536);
    assert.equal(await cd.putLogSnapshot('ledger', full, 0), 'ok');
    assert.deepEqual((await ca.getLogSnapshot('ledger').catch(() => ca.getLogSnapshot('ledger')))?.parts, parts);
    // The engine asks for 256 per page; the hub clamps instead of refusing.
    assert.deepEqual((await cd.readLog('ledger', {after: 0, limit: 256})).entries.map(x => x.entry.body), ['ZXBvY2gz']);
    await assert.rejects(() => cb.getLogSnapshot('ledger'), /device_inactive|unauthorized/);
    for (const jws of (await anon.readChain(w.space)).records) {
      assert.equal(/"d":/.test(Buffer.from(jws.split('.')[1]!, 'base64url').toString()), false);
    }
    const db = Buffer.concat([readFileSync(join(dir, 'security.sqlite')), readFileSync(join(dir, 'mailbox.sqlite.log.sqlite'))]);
    for (const secret of [a!.signingPrivateKey.d!, b!.signingPrivateKey.d!, recovery!.signingPrivateKey.d!, recovery!.encryptionPrivateKey.d!, Buffer.from(key).toString('base64url')]) {
      assert.equal(db.includes(Buffer.from(secret)), false);
    }
  } finally {
    await service.close();
    rmSync(dir, {recursive: true, force: true});
  }
});
