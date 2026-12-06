import {createHash,createPrivateKey,sign,type KeyObject} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import {RelayError, type RelayPrincipal} from './protocol.js';

/**
 * "New data" wakeups (12-hub-spec §2.7). A device hands the hub an opaque gateway handle and credential; after a new
 * log entry the hub asks the push gateway to wake the Space's other members. The hub never sees a push token and the
 * gateway never sees a Space or device id. Every wake is content-free and best effort: sync stays authoritative.
 */
export interface PushWakeOptions {
  /** The deployment's push gateway: HTTPS, or HTTP on loopback for local development. */
  gatewayUrl: string;
  /** Ed25519 private key (PEM or KeyObject) signing registration grants; the gateway trusts its public half. */
  grantKey: KeyObject | string;
  /** One wake per device per window; writes inside it are merged into one trailing wake. */
  intervalMs?: number;
  fetch?: typeof fetch;
}

const OPAQUE = /^[A-Za-z0-9_-]{43}$/;
const DEVICE = /^[A-Za-z0-9_-]{1,256}$/;
const TAG = /^[A-Za-z0-9_-]{1,64}$/;
/** Visible notices one device may send per minute (12-hub-spec §2.7.1); the gateway keeps daily allowances besides. */
export const NOTICES_PER_MINUTE = 30;
/** The gateway's notice format: compact JWE dir/A256GCM of at most 3000 bytes, checked here too so a bad one costs nothing. */
export function validNotice(value: unknown): value is string {
  if (typeof value !== 'string' || value.length > 3000 || !/^[\w-]+\.\.[\w-]{16}\.[\w-]{2,}\.[\w-]{22}$/.test(value)) return false;
  try {
    const h = JSON.parse(Buffer.from(value.split('.')[0]!, 'base64url').toString()) as Record<string, unknown>;
    return Object.keys(h).length === 2 && h.alg === 'dir' && h.enc === 'A256GCM';
  } catch {return false;}
}
export type NoticeStatus = 'sent' | 'no_target' | 'quota' | 'failed';
/** How long a registration grant is valid. */
export const GRANT_MS = 10 * 60_000;
const loopback = (host: string): boolean => ['localhost', '127.0.0.1', '[::1]'].includes(host);

export class PushWake {
  private readonly db: DatabaseSync;
  private readonly gateway: URL;
  private readonly intervalMs: number;
  private readonly request: typeof fetch;
  private readonly grantKey: KeyObject;
  private readonly windows = new Map<string, {timer: ReturnType<typeof setTimeout>; pending: boolean; retry: boolean}>();
  private readonly inFlight = new Set<Promise<void>>();
  private readonly notices = new Map<string, {minute: number; count: number}>();
  private closed = false;

  constructor(path: string, private readonly isMember: (space: string, device: string) => boolean, options: PushWakeOptions) {
    let gateway: URL;
    try {gateway = new URL(options.gatewayUrl);} catch {throw new RelayError('invalid_push_gateway');}
    if (!(gateway.protocol === 'https:' || (gateway.protocol === 'http:' && loopback(gateway.hostname))) ||
      gateway.username || gateway.password || gateway.search || gateway.hash) throw new RelayError('invalid_push_gateway');
    // A path prefix (a gateway behind a shared reverse proxy) counts as a directory.
    gateway.pathname = `${gateway.pathname.replace(/\/+$/u, '')}/`;
    this.gateway = gateway;
    this.intervalMs = options.intervalMs ?? 30_000;
    if (!Number.isSafeInteger(this.intervalMs) || this.intervalMs < 1) throw new RelayError('invalid_options');
    this.request = options.fetch ?? fetch;
    try {this.grantKey = typeof options.grantKey === 'string' ? createPrivateKey(options.grantKey) : options.grantKey;} catch {throw new RelayError('invalid_push_grant_key');}
    if (this.grantKey.type !== 'private' || this.grantKey.asymmetricKeyType !== 'ed25519') throw new RelayError('invalid_push_grant_key');
    this.db = new DatabaseSync(path);
    this.db.exec(`PRAGMA busy_timeout=5000;
      CREATE TABLE IF NOT EXISTS push_targets(space TEXT NOT NULL,device TEXT NOT NULL,handle TEXT NOT NULL,credential TEXT NOT NULL,PRIMARY KEY(space,device));`);
  }

  /**
   * A short-lived grant letting the caller (an authenticated current member) register or renew with the gateway.
   * The subject hides the Space and device from the gateway yet binds the grant to both (12-hub-spec §2.7).
   */
  grant(p: RelayPrincipal, now = Date.now()): string {
    const sub = createHash('sha256').update(`nova-push-grant\0${p.space}\0${p.device}`).digest('base64url');
    const body = Buffer.from(JSON.stringify({v: 1, sub, iat: now, exp: now + GRANT_MS})).toString('base64url');
    return `${body}.${sign(null, Buffer.from(`nova-push-grant-v1.${body}`), this.grantKey).toString('base64url')}`;
  }

  /** The caller's wake target for this Space, replacing any earlier one. */
  register(p: RelayPrincipal, body: Record<string, unknown>): void {
    if (Object.keys(body).some(key => key !== 'handle' && key !== 'credential') ||
      typeof body.handle !== 'string' || !OPAQUE.test(body.handle) ||
      typeof body.credential !== 'string' || !OPAQUE.test(body.credential)) throw new RelayError('invalid_push_target');
    this.db.prepare('INSERT INTO push_targets VALUES(?,?,?,?) ON CONFLICT DO UPDATE SET handle=excluded.handle,credential=excluded.credential')
      .run(p.space, p.device, body.handle, body.credential);
  }

  unregister(p: RelayPrincipal): void {
    this.db.prepare('DELETE FROM push_targets WHERE space=? AND device=?').run(p.space, p.device);
  }

  /** After a chain change: devices no longer members lose their targets now, not at the next wake. */
  prune(space: string): void {
    try {
      for (const row of this.db.prepare('SELECT device FROM push_targets WHERE space=?').all(space)) {
        if (!this.isMember(space, String(row.device))) this.db.prepare('DELETE FROM push_targets WHERE space=? AND device=?').run(space, String(row.device));
      }
    } catch {/* The next wake drops them anyway. */}
  }

  /** After a new entry from [p]: wake every other member with a target. Never throws. */
  logAppended(p: RelayPrincipal): void {
    try {
      for (const row of this.db.prepare('SELECT device FROM push_targets WHERE space=? AND device<>?').all(p.space, p.device)) {
        this.schedule(p.space, String(row.device));
      }
    } catch {/* A failed wake changes nothing. */}
  }

  /**
   * A visible notice from [p] to one other member (12-hub-spec §2.7.1): the sender encrypted it to that phone's own
   * notification key, so the hub forwards bytes it cannot read. Sent at once, never merged or retried: the content is
   * also in the logs. `no_target` covers a device that is not a member or registered no target.
   */
  async notify(p: RelayPrincipal, body: Record<string, unknown>, now = Date.now()): Promise<NoticeStatus> {
    if (Object.keys(body).some(key => !['device', 'ciphertext', 'tag'].includes(key)) ||
      typeof body.device !== 'string' || !DEVICE.test(body.device) || body.device === p.device || !validNotice(body.ciphertext) ||
      (body.tag !== undefined && (typeof body.tag !== 'string' || !TAG.test(body.tag)))) throw new RelayError('invalid_notice');
    const sender = `${p.space}\0${p.device}`, minute = Math.floor(now / 60_000), spent = this.notices.get(sender);
    const count = spent?.minute === minute ? spent.count : 0;
    if (count >= NOTICES_PER_MINUTE) throw new RelayError('rate_limited');
    if (this.notices.size > 10_000) this.notices.clear();
    this.notices.set(sender, {minute, count: count + 1});
    if (this.closed) return 'failed';
    // The sender may have been removed while its request body was read.
    if (!this.isMember(p.space, p.device)) throw new RelayError('device_inactive');
    const row = this.db.prepare('SELECT handle,credential FROM push_targets WHERE space=? AND device=?').get(p.space, body.device);
    if (!row) return 'no_target';
    const handle = String(row.handle);
    if (!this.isMember(p.space, body.device)) {this.forget(p.space, body.device, handle);return 'no_target';}
    let response: Response;
    try {
      response = await this.request(new URL('v1/wake', this.gateway), {
        method: 'POST',
        headers: {'content-type': 'application/json', authorization: `Bearer ${String(row.credential)}`},
        body: JSON.stringify({handle, ciphertext: body.ciphertext, ...(body.tag !== undefined ? {tag: body.tag} : {})}),
        redirect: 'error',
        signal: AbortSignal.timeout(10_000),
      });
    } catch {return 'failed';}
    // An unread body holds the gateway connection until it is collected.
    if (response.status === 401) {await response.body?.cancel().catch(() => {});this.forget(p.space, body.device, handle);return 'no_target';}
    if (!response.ok) {await response.body?.cancel().catch(() => {});return response.status === 429 ? 'quota' : 'failed';}
    try {
      const status = ((await response.json()) as {status?: unknown}).status;
      if (status === 'invalid_token') {this.forget(p.space, body.device, handle);return 'no_target';}
      return status === 'accepted' ? 'sent' : status === 'quota_exceeded' ? 'quota' : 'failed';
    } catch {return 'failed';}
  }

  /** Resolves once every wake already started has finished (tests, shutdown). */
  async settled(): Promise<void> {
    while (this.inFlight.size) await Promise.all([...this.inFlight]);
  }

  close(): void {
    this.closed = true;
    for (const window of this.windows.values()) clearTimeout(window.timer);
    this.windows.clear();
    this.db.close();
  }

  /** Leading wake now, then at most one trailing wake per window for writes made during it. */
  private schedule(space: string, device: string): void {
    const key = `${space}\0${device}`;
    const window = this.windows.get(key);
    if (window) {window.pending = true;window.retry = false;return;}
    this.send(space, device, false);
    this.open(key, space, device);
  }

  private open(key: string, space: string, device: string): void {
    const timer = setTimeout(() => {
      const window = this.windows.get(key);
      this.windows.delete(key);
      if (window?.pending && !this.closed) {
        this.send(space, device, window.retry);
        this.open(key, space, device);
      }
    }, this.intervalMs);
    timer.unref();
    this.windows.set(key, {timer, pending: false, retry: false});
  }

  /** A wake that could not be delivered (network, gateway 5xx or 429) is tried once more at the window's end. */
  private send(space: string, device: string, retry: boolean): void {
    // A throw (database or membership lookup) counts as undelivered: it must never become an unhandled rejection.
    const work = this.wake(space, device).catch(() => false).then(delivered => {
      const window = this.windows.get(`${space}\0${device}`);
      if (!delivered && !retry && window && !window.pending) {window.pending = true;window.retry = true;}
    });
    this.inFlight.add(work);
    void work.finally(() => this.inFlight.delete(work));
  }

  /** False only when trying again could help. */
  private async wake(space: string, device: string): Promise<boolean> {
    if (this.closed) return true;
    const row = this.db.prepare('SELECT handle,credential FROM push_targets WHERE space=? AND device=?').get(space, device);
    if (!row) return true;
    const handle = String(row.handle);
    // A removed device is never woken again; its target goes with it.
    if (!this.isMember(space, device)) {this.forget(space, device, handle);return true;}
    let response: Response;
    try {
      response = await this.request(new URL('v1/wake', this.gateway), {
      method: 'POST',
      headers: {'content-type': 'application/json', authorization: `Bearer ${String(row.credential)}`},
      body: JSON.stringify({handle}),
      redirect: 'error',
      signal: AbortSignal.timeout(10_000),
      });
    } catch {return false;}
    // An expired or revoked handle, or a dead token: the device registers again when it next opens.
    if (response.status === 401 || response.status === 429 || response.status >= 500) {
      // An unread body would hold its connection until garbage collection.
      await response.body?.cancel().catch(() => {});
      if (response.status !== 401) return false;
      this.forget(space, device, handle);
      return true;
    }
    try {
      const status = ((await response.json()) as {status?: unknown}).status;
      if (status === 'invalid_token') this.forget(space, device, handle);
      return status !== 'unknown';
    } catch {return false;}
  }

  /** Only the target that failed: the device may have registered a new one meanwhile. */
  private forget(space: string, device: string, handle: string): void {
    if (!this.closed) this.db.prepare('DELETE FROM push_targets WHERE space=? AND device=? AND handle=?').run(space, device, handle);
  }
}
