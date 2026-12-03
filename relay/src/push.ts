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
  /** One wake per device per window; writes inside it are merged into one trailing wake. */
  intervalMs?: number;
  fetch?: typeof fetch;
}

const OPAQUE = /^[A-Za-z0-9_-]{43}$/;
const loopback = (host: string): boolean => ['localhost', '127.0.0.1', '[::1]'].includes(host);

export class PushWake {
  private readonly db: DatabaseSync;
  private readonly gateway: URL;
  private readonly intervalMs: number;
  private readonly request: typeof fetch;
  private readonly windows = new Map<string, {timer: ReturnType<typeof setTimeout>; pending: boolean}>();
  private readonly inFlight = new Set<Promise<void>>();
  private closed = false;

  constructor(path: string, private readonly isMember: (space: string, device: string) => boolean, options: PushWakeOptions) {
    let gateway: URL;
    try {gateway = new URL(options.gatewayUrl);} catch {throw new RelayError('invalid_push_gateway');}
    if (!(gateway.protocol === 'https:' || (gateway.protocol === 'http:' && loopback(gateway.hostname)))) throw new RelayError('invalid_push_gateway');
    this.gateway = gateway;
    this.intervalMs = options.intervalMs ?? 30_000;
    if (!Number.isSafeInteger(this.intervalMs) || this.intervalMs < 1) throw new RelayError('invalid_options');
    this.request = options.fetch ?? fetch;
    this.db = new DatabaseSync(path);
    this.db.exec(`PRAGMA busy_timeout=5000;
      CREATE TABLE IF NOT EXISTS push_targets(space TEXT NOT NULL,device TEXT NOT NULL,handle TEXT NOT NULL,credential TEXT NOT NULL,PRIMARY KEY(space,device));`);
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

  /** After a new entry from [p]: wake every other member with a target. Never throws. */
  logAppended(p: RelayPrincipal): void {
    try {
      for (const row of this.db.prepare('SELECT device FROM push_targets WHERE space=? AND device<>?').all(p.space, p.device)) {
        this.schedule(p.space, String(row.device));
      }
    } catch {/* A failed wake changes nothing. */}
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
    if (window) {window.pending = true;return;}
    this.send(space, device);
    this.open(key, space, device);
  }

  private open(key: string, space: string, device: string): void {
    const timer = setTimeout(() => {
      const window = this.windows.get(key);
      this.windows.delete(key);
      if (window?.pending && !this.closed) {
        this.send(space, device);
        this.open(key, space, device);
      }
    }, this.intervalMs);
    timer.unref();
    this.windows.set(key, {timer, pending: false});
  }

  private send(space: string, device: string): void {
    const work = this.wake(space, device).catch(() => {});
    this.inFlight.add(work);
    void work.finally(() => this.inFlight.delete(work));
  }

  private async wake(space: string, device: string): Promise<void> {
    if (this.closed) return;
    const row = this.db.prepare('SELECT handle,credential FROM push_targets WHERE space=? AND device=?').get(space, device);
    if (!row) return;
    const handle = String(row.handle);
    // A removed device is never woken again; its target goes with it.
    if (!this.isMember(space, device)) {this.forget(space, device, handle);return;}
    const response = await this.request(new URL('/v1/wake', this.gateway), {
      method: 'POST',
      headers: {'content-type': 'application/json', authorization: `Bearer ${String(row.credential)}`},
      body: JSON.stringify({handle}),
      redirect: 'error',
      signal: AbortSignal.timeout(10_000),
    });
    // An expired or revoked handle, or a dead token: the device registers again when it next opens.
    if (response.status === 401) {this.forget(space, device, handle);return;}
    if (response.ok && ((await response.json()) as {status?: unknown}).status === 'invalid_token') this.forget(space, device, handle);
  }

  /** Only the target that failed: the device may have registered a new one meanwhile. */
  private forget(space: string, device: string, handle: string): void {
    if (!this.closed) this.db.prepare('DELETE FROM push_targets WHERE space=? AND device=? AND handle=?').run(space, device, handle);
  }
}
