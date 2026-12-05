import {createHash} from 'node:crypto';
import {assertId, RelayError} from './protocol.js';
import {chainRecordPayload, validatePublicKey, verifyChainRecord, type JWK} from './crypto.js';

/** Member chain (12-hub-spec §1). Pure: replaying the stored records rebuilds the state. */

export interface ChainDevice {device: string; signingPublicKey: JWK; encryptionPublicKey: JWK}
export interface ChainRecovery {signingPublicKey: JWK; encryptionPublicKey: JWK}
export type ChainKind = 'genesis' | 'add' | 'remove' | 'recover' | 'rekey';
export interface ChainRecord {
  v: 1;
  space: string;
  index: number;
  prev: string;
  kind: ChainKind;
  at: number;
  signer: string;
  device?: ChainDevice | string;
  recovery?: ChainRecovery;
  epoch?: number;
  keys: Record<string, string>;
}
export interface ChainState {
  space: string;
  length: number;
  head: string;
  epoch: number;
  members: Map<string, ChainDevice>;
  /** Device ids and signing keys ever admitted; neither may join again. */
  used: Set<string>;
  recovery: ChainRecovery;
}
export interface AppliedRecord {state: ChainState; record: ChainRecord; hash: string}

export const RECOVERY = 'recovery';
export const MAX_CHAIN_DEVICES = 16;
/** Every device reads the whole chain each round: adds and removes cannot grow it without bound. */
export const MAX_CHAIN_RECORDS = 1024;
const KINDS: readonly ChainKind[] = ['genesis', 'add', 'remove', 'recover', 'rekey'];

const digest = (bytes: Buffer): string => createHash('sha256').update(bytes).digest('base64url');
const fail = (code = 'invalid_chain_record'): never => {
  throw new RelayError(code);
};

/** Records are public forever (anyone with the Space id reads them), so only known fields are allowed: a client bug must not publish a private key. */
function exactly(value: unknown, fields: readonly string[]): void {
  if (!value || typeof value !== 'object' || Array.isArray(value)) fail();
  const keys = Object.keys(value as object);
  if (keys.length !== fields.length || keys.some(k => !fields.includes(k))) fail();
}
const BASE = ['v', 'space', 'index', 'prev', 'kind', 'at', 'signer', 'keys'];
const FIELDS: Record<ChainKind, readonly string[]> = {
  genesis: [...BASE, 'device', 'recovery'],
  add: [...BASE, 'device'],
  remove: [...BASE, 'device', 'epoch'],
  recover: [...BASE, 'device', 'epoch'],
  rekey: [...BASE, 'epoch'],
};

function publicKey(value: unknown, use: 'signing' | 'encryption'): JWK {
  exactly(value, use === 'signing' ? ['kty', 'crv', 'x'] : ['kty', 'crv', 'x', 'y']);
  try {
    validatePublicKey(value as JWK, use);
  } catch {
    fail();
  }
  const key = value as JWK;
  return use === 'signing'
    ? {kty: 'OKP', crv: 'Ed25519', x: key.x!}
    : {kty: 'EC', crv: 'P-256', x: key.x!, y: key.y!};
}

function device(value: unknown): ChainDevice {
  exactly(value, ['device', 'signingPublicKey', 'encryptionPublicKey']);
  const input = value as ChainDevice;
  try {
    assertId(input.device);
  } catch {
    fail();
  }
  if (input.device === RECOVERY) fail();
  return {
    device: input.device,
    signingPublicKey: publicKey(input.signingPublicKey, 'signing'),
    encryptionPublicKey: publicKey(input.encryptionPublicKey, 'encryption'),
  };
}

const signingId = (key: JWK) => `key:${key.x}`;

function keys(value: unknown, expected: Iterable<string>): Record<string, string> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) fail();
  const map = value as Record<string, unknown>;
  const want = new Set(expected);
  const got = Object.keys(map);
  if (got.length !== want.size || got.some(r => !want.has(r))) fail('invalid_chain_keys');
  for (const jwe of Object.values(map)) {
    if (typeof jwe !== 'string' || jwe.length > 8192 || !/^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]*){4}$/.test(jwe)) {
      fail('invalid_chain_keys');
    }
  }
  return map as Record<string, string>;
}

function nextEpoch(record: ChainRecord, state: ChainState): number {
  if (record.epoch !== state.epoch + 1 || !Number.isSafeInteger(record.epoch)) fail('invalid_chain_epoch');
  return record.epoch!;
}

/** The record a JWS carries, without checking its signature. */
export function decodeChainRecord(jws: string): {record: ChainRecord; hash: string} {
  const bytes = chainRecordPayload(jws);
  let record: ChainRecord;
  try {
    record = JSON.parse(bytes.toString('utf8'));
  } catch {
    return fail();
  }
  if (!record || typeof record !== 'object' || record.v !== 1 || !KINDS.includes(record.kind)) fail();
  exactly(record, FIELDS[record.kind]);
  if (!Number.isSafeInteger(record.index) || record.index < 0) fail();
  if (!Number.isSafeInteger(record.at) || record.at < 0) fail();
  if (typeof record.space !== 'string' || typeof record.prev !== 'string' || typeof record.signer !== 'string') fail();
  return {record, hash: digest(bytes)};
}

/**
 * Checks one record against the chain so far and returns the new state. Throws chain_conflict when the record
 * does not extend the current head, so the writer re-reads the chain and decides again.
 */
export function applyChainRecord(state: ChainState | null, jws: string, maxDevices = MAX_CHAIN_DEVICES, maxRecords = MAX_CHAIN_RECORDS): AppliedRecord {
  const {record, hash} = decodeChainRecord(jws);
  if (state === null) {
    if (record.kind !== 'genesis' || record.index !== 0 || record.space !== '' || record.prev !== '') fail();
    const creator = device(record.device);
    if (record.signer !== creator.device) fail();
    verifyChainRecord(jws, creator.signingPublicKey);
    const recovery = record.recovery as ChainRecovery | undefined;
    exactly(recovery, ['signingPublicKey', 'encryptionPublicKey']);
    const rec = {
      signingPublicKey: publicKey(recovery!.signingPublicKey, 'signing'),
      encryptionPublicKey: publicKey(recovery!.encryptionPublicKey, 'encryption'),
    };
    if (rec.signingPublicKey.x === creator.signingPublicKey.x) fail();
    keys(record.keys, [creator.device, RECOVERY]);
    return {
      record,
      hash,
      state: {
        space: hash,
        length: 1,
        head: hash,
        epoch: 1,
        members: new Map([[creator.device, creator]]),
        used: new Set([creator.device, signingId(creator.signingPublicKey), signingId(rec.signingPublicKey)]),
        recovery: rec,
      },
    };
  }
  if (record.space !== state.space) fail('space_mismatch');
  if (record.index !== state.length || record.prev !== state.head) fail('chain_conflict');
  if (state.length >= maxRecords) fail('chain_capacity');
  if (record.kind === 'genesis') fail();
  if (record.kind === 'recover') {
    if (record.signer !== RECOVERY) fail();
    verifyChainRecord(jws, state.recovery.signingPublicKey);
  } else {
    const signer = state.members.get(record.signer);
    if (!signer) fail('not_a_member');
    verifyChainRecord(jws, signer!.signingPublicKey);
  }
  const members = new Map(state.members);
  const used = new Set(state.used);
  let epoch = state.epoch;
  const admit = (value: unknown): ChainDevice => {
    const d = device(value);
    if (used.has(d.device) || used.has(signingId(d.signingPublicKey))) fail('device_exists');
    if (members.size >= maxDevices) fail('chain_capacity');
    members.set(d.device, d);
    used.add(d.device).add(signingId(d.signingPublicKey));
    return d;
  };
  switch (record.kind) {
    case 'add': {
      const d = admit(record.device);
      keys(record.keys, [d.device]);
      break;
    }
    case 'remove': {
      if (typeof record.device !== 'string' || !members.has(record.device)) fail('device_inactive');
      if (members.size === 1) fail('last_member');
      members.delete(record.device as string);
      epoch = nextEpoch(record, state);
      keys(record.keys, [...members.keys(), RECOVERY]);
      break;
    }
    case 'recover':
      admit(record.device);
      epoch = nextEpoch(record, state);
      keys(record.keys, [...members.keys(), RECOVERY]);
      break;
    case 'rekey':
      epoch = nextEpoch(record, state);
      keys(record.keys, [...members.keys(), RECOVERY]);
      break;
  }
  return {record, hash, state: {...state, length: state.length + 1, head: hash, epoch, members, used}};
}

/** Rebuilds the state from the full chain. */
export function replayChain(records: readonly string[], maxDevices = MAX_CHAIN_DEVICES, maxRecords = MAX_CHAIN_RECORDS): ChainState | null {
  let state: ChainState | null = null;
  for (const jws of records) state = applyChainRecord(state, jws, maxDevices, maxRecords).state;
  return state;
}
