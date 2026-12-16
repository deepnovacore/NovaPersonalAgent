import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtempSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {ChainMember, MemberChain, RECOVERY_RECIPIENT} from '../src/ledger-v2/member-chain.js'
import {FileBindingStore, SpaceSync} from '../src/ledger-v2/space-sync.js'
import {formatRecoveryCode, KeyPairs, newRecoveryCode, randomKey, recoveryKeys, signCompact, wrapForRecipient, b64u} from '../src/ledger-v2/sync-crypto.js'

// The member chain as a device checks it: the same invariants as relay/src/chain.ts, so a hub that skips them
// cannot make a device accept a record the relay would refuse.

const CHAIN_TYPE = 'nova-chain+jws'
const member = (device: string, keys: KeyPairs): ChainMember => new ChainMember(device, keys.signingPublic, keys.encryptionPublic)

function space() {
  const a = KeyPairs.generate()
  const b = KeyPairs.generate()
  const code = newRecoveryCode()
  const recovery = recoveryKeys(code)
  const genesis = MemberChain.genesis({creator: member('dev-a', a), creatorKeys: a, recovery, contentKey: randomKey()})
  const chain = MemberChain.replay([genesis])
  return {a, b, code, recovery, chain}
}

/** A record built by hand on top of `chain`, signed by `seed`. */
function forge(chain: MemberChain, seed: Uint8Array, fields: Record<string, unknown>): string {
  const record = {v: 1, space: chain.space, index: chain.length, prev: chain.head, at: Date.now(), keys: {}, ...fields}
  return signCompact(JSON.stringify(record), seed, CHAIN_TYPE)
}

test('a removed device cannot be added again, under its id or its signing key', () => {
  const {a, b, chain} = space()
  chain.apply(chain.add({signer: 'dev-a', signerKeys: a, device: member('dev-b', b), keys: new Map([[1, randomKey()]])}))
  chain.apply(chain.remove({signer: 'dev-a', signerKeys: a, device: 'dev-b', newKey: randomKey()}))
  assert.equal(chain.epoch, 2)
  assert.throws(() => chain.apply(chain.add({signer: 'dev-a', signerKeys: a, device: member('dev-b', KeyPairs.generate()), keys: new Map()})), {message: 'device_exists'})
  assert.throws(() => chain.apply(chain.add({signer: 'dev-a', signerKeys: a, device: member('dev-c', b), keys: new Map()})), {message: 'device_exists'})
  // Nor can a member overwrite its own keys by adding itself again.
  assert.throws(() => chain.apply(chain.add({signer: 'dev-a', signerKeys: a, device: member('dev-a', KeyPairs.generate()), keys: new Map()})), {message: 'device_exists'})
})

test('the signer is bound to the kind and epochs only step by one', () => {
  const {a, b, recovery, chain} = space()
  // The recovery key signs only `recover`; a member never signs one.
  assert.throws(() => chain.apply(forge(chain, recovery.seed, {kind: 'add', signer: RECOVERY_RECIPIENT, device: member('dev-b', b).toJson()})), {message: 'invalid_signature'})
  assert.throws(() => chain.apply(forge(chain, a.seed, {kind: 'recover', signer: 'dev-a', device: member('dev-b', b).toJson(), epoch: 2})), {message: 'invalid_signature'})
  assert.throws(() => chain.apply(forge(chain, a.seed, {kind: 'rekey', signer: 'dev-a', epoch: 5})), {message: 'invalid_chain_epoch'})
  assert.throws(() => chain.apply(forge(chain, a.seed, {kind: 'add', signer: 'dev-a', device: member('dev-b', b).toJson(), epoch: 9})), {message: 'invalid_chain_epoch'})
  assert.throws(() => chain.apply(forge(chain, a.seed, {kind: 'remove', signer: 'dev-a', device: 'dev-a', epoch: 2})), {message: 'last_member'})
  chain.apply(forge(chain, a.seed, {kind: 'rekey', signer: 'dev-a', epoch: 2}))
  assert.equal(chain.epoch, 2)
})

test('a device may sign its own remove (a phone deleting the Space): the others drop it', () => {
  const {a, b, chain} = space()
  chain.apply(chain.add({signer: 'dev-a', signerKeys: a, device: member('dev-b', b), keys: new Map([[1, randomKey()]])}))
  chain.apply(chain.remove({signer: 'dev-b', signerKeys: b, device: 'dev-b', newKey: randomKey()}))
  // The desktop replaying the chain from the hub sees only itself, and the new key reaches only who stays.
  const seen = MemberChain.replay(chain.records)
  assert.deepEqual([...seen.members.keys()], ['dev-a'])
  assert.equal(seen.epoch, 2)
  assert.equal(seen.keysFor('dev-a', a.encryption).has(2), true)
  assert.equal(seen.keysFor('dev-b', b.encryption).has(2), false)
  // Once out, it signs nothing more.
  assert.throws(() => seen.apply(forge(seen, b.seed, {kind: 'rekey', signer: 'dev-b', epoch: 3})), {message: 'invalid_signature'})
})

test('a key delivery counts only for its Space and the epoch its record set', () => {
  const {a, b, chain} = space()
  chain.apply(chain.add({signer: 'dev-a', signerKeys: a, device: member('dev-b', b), keys: new Map([[1, randomKey()]])}))
  const wrong = randomKey()
  const deliver = (epoch: number, space = chain.space): string =>
    wrapForRecipient({v: 1, space, epoch, recipient: 'dev-b', key: b64u(wrong)}, b.encryptionPublic)
  // A rekey to epoch 2 that hands dev-b a key labelled epoch 1, then one for another Space.
  chain.apply(forge(chain, a.seed, {kind: 'rekey', signer: 'dev-a', epoch: 2, keys: {'dev-b': deliver(1)}}))
  chain.apply(forge(chain, a.seed, {kind: 'rekey', signer: 'dev-a', epoch: 3, keys: {'dev-b': deliver(3, 'other')}}))
  const keys = chain.keysFor('dev-b', b.encryption)
  assert.notDeepEqual(keys.get(1), wrong)
  assert.equal(keys.has(3), false)
})

/** A chain-only hub over fetch; `race` lands another member's record just before the next append. */
function chainHub(genesis: string, race?: () => string) {
  const records = [genesis]
  const reply = (status: number, value: unknown): Response => new Response(JSON.stringify(value), {status})
  const fetcher = (async (input: string | URL | Request, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : input)
    if (init?.method === 'GET' && url.pathname === '/v1/chain') {
      const after = Number(url.searchParams.get('after') ?? 0)
      return reply(200, {records: records.slice(after), length: records.length})
    }
    if (init?.method === 'POST' && url.pathname === '/v1/chain') {
      const pending = race
      race = undefined
      if (pending !== undefined) records.push(pending())
      const record = (JSON.parse(init.body as string) as {record: string}).record
      try {
        MemberChain.replay([...records, record])
      } catch (error) {
        return reply(409, {error: (error as Error).message})
      }
      records.push(record)
      return reply(200, {length: records.length})
    }
    return reply(404, {error: 'invalid_route'})
  }) as typeof fetch
  return {records, fetcher}
}

test('recover takes the code as typed and retries once after a chain_conflict', async () => {
  const {a, b, code, chain} = space()
  const hub = chainHub(chain.records[0]!, () => {
    const replica = MemberChain.replay(chain.records)
    return replica.add({signer: 'dev-a', signerKeys: a, device: member('dev-b', b), keys: new Map()})
  })
  const dir = mkdtempSync(join(tmpdir(), 'nova-recover-'))
  const typed = ` ${formatRecoveryCode(code).toLowerCase()} `
  const sync = await SpaceSync.recover({localSpace: 'l', hubUrl: 'http://hub.invalid', hubSpace: chain.space, code: typed, store: new FileBindingStore(join(dir, 'b')), directory: dir, fetch: hub.fetcher})
  assert.equal(hub.records.length, 3)
  assert.equal(sync.chain.epoch, 2)
  assert.ok(sync.chain.members.has('dev-b'))
  assert.ok(sync.chain.members.has(sync.device))
})
