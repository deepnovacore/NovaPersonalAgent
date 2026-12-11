/** Internal delivery contract. This is not the public, cryptographically reviewed wire protocol. */
export interface RelayPrincipal {
  readonly space: string;
  readonly device: string;
  readonly epoch: number;
}

export interface RelayEnvelope {
  readonly v: 1;
  readonly space: string;
  readonly id: string;
  readonly from: string;
  /** Concrete device ID; encrypted fan-out is performed by the sender. */
  readonly to: string;
  readonly chan: 'mailbox' | 'stream';
  readonly epoch: number;
  readonly expiresAt: number | null;
  /** Canonical base64 opaque ciphertext, never decoded as business data. */
  readonly body: string;
  readonly sig: string;
}

export interface SpaceLogEntry {
  readonly v: 1;
  readonly space: string;
  readonly id: string;
  readonly from: string;
  readonly epoch: number;
  /** Canonical base64 opaque ciphertext, never decoded as business data. */
  readonly body: string;
  readonly sig: string;
}

export interface SpaceLogSnapshot {
  readonly v: 1;
  readonly space: string;
  readonly snapshotSeq: number;
  readonly from: string;
  readonly epoch: number;
  /** Opaque ciphertext parts, each within the single-record limit (12-hub-spec §2.4). */
  readonly parts: readonly string[];
  readonly sig: string;
}

/** Names of a Space's independent logs (12-hub-spec §2.1). */
export const LOG_NAMES = ['ledger', 'conversations', 'settings', 'work', 'credentials', 'sources', 'derived'] as const;
export type LogName = (typeof LOG_NAMES)[number];
export function assertLogName(value: unknown): asserts value is LogName {
  if (!LOG_NAMES.includes(value as LogName)) throw new RelayError('invalid_log');
}

/** Mandatory trusted adapter; never populate principals from unverified request fields.
 * assertActive checks current membership/epoch, including on reads and ACKs.
 * assertCanSend additionally verifies the entire envelope's signature and recipient membership.
 * Pairing, keys and signature suite are deliberately outside this delivery-only package.
 */
export interface RelayAuthority {
  assertActive(principal: RelayPrincipal): void;
  assertCanSend(principal: RelayPrincipal, envelope: RelayEnvelope): void;
}

export interface SpaceLogAuthority {
  assertActive(principal: RelayPrincipal): void;
  assertCanAppendLog(principal: RelayPrincipal, entry: SpaceLogEntry): void;
  assertCanWriteSnapshot(principal: RelayPrincipal, snapshot: SpaceLogSnapshot): void;
  /** True when the principal is the only active member of its Space. */
  isSoleMember(principal: RelayPrincipal): boolean;
}

export class RelayError extends Error {
  /** `retryAfterSeconds`: when a `rate_limited` caller may try again, sent as Retry-After. */
  constructor(readonly code: string, readonly retryAfterSeconds?: number) {
    super(code);
    this.name = 'RelayError';
  }
}

export function assertId(value: unknown): asserts value is string {
  if (typeof value !== 'string' || !/^[A-Za-z0-9_-]{1,200}$/.test(value)) {
    throw new RelayError('invalid_id');
  }
}

export function assertPrincipal(principal: RelayPrincipal): void {
  assertId(principal.space);
  assertId(principal.device);
  if (!Number.isSafeInteger(principal.epoch) || principal.epoch < 1) throw new RelayError('invalid_epoch');
}

function assertSignedBaseEnvelope(
  value: {readonly v: unknown; readonly space: unknown; readonly from: unknown; readonly epoch: unknown; readonly body: unknown; readonly sig: unknown},
  principal: RelayPrincipal,
  maxBytes: number,
  encoded: string,
  invalidErrorCode: string,
): number {
  assertId(value.space);
  assertId(value.from);
  if (value.v !== 1) throw new RelayError(invalidErrorCode);
  if (value.space !== principal.space || value.from !== principal.device || value.epoch !== principal.epoch) {
    throw new RelayError('sender_mismatch');
  }
  for (const field of [value.body, value.sig]) {
    if (typeof field !== 'string' || field.length === 0 || field.length > maxBytes * 2 ||
        Buffer.from(field, 'base64').toString('base64') !== field) throw new RelayError('invalid_encoding');
  }
  const bytes = Buffer.byteLength(encoded);
  if (bytes > maxBytes) throw new RelayError('message_too_large');
  return bytes;
}

export function validateEnvelope(envelope: RelayEnvelope, principal: RelayPrincipal, maxBytes: number): number {
  assertPrincipal(principal);
  if (!envelope || typeof envelope !== 'object') throw new RelayError('invalid_envelope');
  assertId(envelope.id);
  assertId(envelope.to);
  if (!['mailbox', 'stream'].includes(envelope.chan)) throw new RelayError('invalid_envelope');
  if (envelope.expiresAt !== null && (!Number.isSafeInteger(envelope.expiresAt) || envelope.expiresAt < 0)) {
    throw new RelayError('invalid_deadline');
  }
  if (envelope.chan === 'mailbox' && envelope.expiresAt !== null) throw new RelayError('mailbox_deadline_forbidden');
  if (envelope.chan === 'stream' && envelope.expiresAt === null) throw new RelayError('deadline_required');
  return assertSignedBaseEnvelope(envelope, principal, maxBytes, encodeEnvelope(envelope), 'invalid_envelope');
}

/** Stable field order also prevents extra caller properties from entering relay storage. */
export function encodeEnvelope(value: RelayEnvelope): string {
  return JSON.stringify({v: value.v, space: value.space, id: value.id, from: value.from, to: value.to,
    chan: value.chan, epoch: value.epoch, expiresAt: value.expiresAt, body: value.body, sig: value.sig});
}

export function validateLogEntry(entry: SpaceLogEntry, principal: RelayPrincipal, maxBytes: number): number {
  assertPrincipal(principal);
  if (!entry || typeof entry !== 'object') throw new RelayError('invalid_log_entry');
  assertId(entry.id);
  if (!/^r-[1-9][0-9]{0,15}$/.test(entry.id) || !Number.isSafeInteger(Number(entry.id.slice(2)))) {
    throw new RelayError('invalid_log_entry');
  }
  return assertSignedBaseEnvelope(entry, principal, maxBytes, encodeLogEntry(entry), 'invalid_log_entry');
}

export function encodeLogEntry(value: SpaceLogEntry): string {
  return JSON.stringify({v: value.v, space: value.space, id: value.id, from: value.from,
    epoch: value.epoch, body: value.body, sig: value.sig});
}

const canonicalBase64 = (value: unknown): value is string =>
  typeof value === 'string' && value.length > 0 && Buffer.from(value, 'base64').toString('base64') === value;

/** Returns the total bytes of the parts. */
export function validateLogSnapshot(
  snapshot: SpaceLogSnapshot,
  principal: RelayPrincipal,
  maxPartBytes: number,
  maxTotalBytes: number,
): number {
  assertPrincipal(principal);
  if (!snapshot || typeof snapshot !== 'object' || snapshot.v !== 1) throw new RelayError('invalid_log_snapshot');
  if (!Number.isSafeInteger(snapshot.snapshotSeq) || snapshot.snapshotSeq < 0) {
    throw new RelayError('invalid_snapshot_seq');
  }
  assertId(snapshot.space);
  assertId(snapshot.from);
  if (snapshot.space !== principal.space || snapshot.from !== principal.device || snapshot.epoch !== principal.epoch) {
    throw new RelayError('sender_mismatch');
  }
  // Parts are cut close to the record limit (clients fill at least half of one), so the total bounds the count.
  const maxParts = Math.ceil((4 * maxTotalBytes) / maxPartBytes) + 1;
  if (!Array.isArray(snapshot.parts) || snapshot.parts.length === 0 || snapshot.parts.length > maxParts) {
    throw new RelayError('invalid_log_snapshot');
  }
  let total = 0;
  for (const part of snapshot.parts) {
    if (!canonicalBase64(part)) throw new RelayError('invalid_encoding');
    if (part.length > maxPartBytes) throw new RelayError('message_too_large');
    total += part.length;
  }
  if (total > maxTotalBytes) throw new RelayError('message_too_large');
  if (!canonicalBase64(snapshot.sig) || snapshot.sig.length > 1024) throw new RelayError('invalid_encoding');
  return total;
}

export function encodeLogSnapshot(value: SpaceLogSnapshot): string {
  return JSON.stringify({v: value.v, space: value.space, snapshotSeq: value.snapshotSeq, from: value.from,
    epoch: value.epoch, parts: [...value.parts], sig: value.sig});
}
