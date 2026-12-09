import {isIP} from 'node:net';
import type {IncomingMessage, ServerResponse} from 'node:http';
import {InvalidBody, parseActive, parseEvents} from './validate.js';
import type {Envelope} from './validate.js';
import type {TelemetryStore} from './store.js';

/**
 * A day holds at most 500 events, and the longest (a crash with 8 frames) is about 1.2 KB, so a valid body stays
 * under 640 KB: 1 MB never refuses one. Clients drop a day the server refuses rather than retrying it.
 */
export const MAX_BODY_BYTES = 1024 * 1024;
/** Days a client may still deliver late: well beyond the clients' own 3-day buffer. */
export const MAX_LATE_DAYS = 31;

export interface ServerOptions {
  /** Immediate peers (the reverse proxy) allowed to name the client address in X-Forwarded-For. */
  trustedProxies?: string[];
  /** Requests per client address per minute. */
  perMinute?: number;
  /** Requests in total per minute. */
  globalPerMinute?: number;
  /** Distinct client addresses tracked at once; beyond that new addresses are refused until the window turns. */
  maxSources?: number;
  now?: () => number;
}
class HttpError extends Error {constructor(readonly status: number, code: string) {super(code);}}

const normalize = (ip: string): string => {
  const address = ip.startsWith('::ffff:') && isIP(ip.slice(7)) === 4 ? ip.slice(7) : ip;
  if (!isIP(address)) throw new HttpError(400, 'invalid_source_address');
  return isIP(address) === 6 ? new URL('http://[' + address + ']/').hostname.slice(1, -1) : address;
};
/** The client address, used only as an in-memory rate-limit key; only a trusted peer may forward one. */
export function clientAddress(req: Pick<IncomingMessage, 'headers' | 'socket'>, trusted: Set<string>): string {
  const peer = normalize(req.socket.remoteAddress ?? '');
  const header = req.headers['x-forwarded-for'];
  if (!trusted.has(peer) || header === undefined) return peer;
  if (typeof header !== 'string' || header.length > 1024) throw new HttpError(400, 'invalid_forwarded_address');
  const chain = header.split(',');
  if (chain.length > 16) throw new HttpError(400, 'invalid_forwarded_address');
  const addresses = chain.map(value => normalize(value.trim()));
  addresses.push(peer);
  while (addresses.length > 1 && trusted.has(addresses.at(-1)!)) addresses.pop();
  return addresses.at(-1)!;
}

/** Fixed one-minute windows per address and in total; addresses live only in memory and only for their window. */
export class RateLimiter {
  private readonly sources = new Map<string, {start: number; count: number}>();
  private global = {start: 0, count: 0};
  private lastSweep = 0;
  constructor(private readonly perMinute: number, private readonly globalPerMinute: number, private readonly maxSources: number, private readonly now: () => number) {
    for (const value of [perMinute, globalPerMinute, maxSources]) if (!Number.isSafeInteger(value) || value < 1) throw new Error('invalid_rate_limit');
  }
  /** Forgets every address whose window has ended; also run on a timer so no address outlives a quiet spell. */
  sweep() {
    const now = this.now();
    for (const [key, row] of this.sources) if (now - row.start >= 60_000) this.sources.delete(key);
    this.lastSweep = now;
  }
  take(source: string) {
    const now = this.now();
    if (now - this.lastSweep >= 60_000) this.sweep();
    if (now - this.global.start >= 60_000) this.global = {start: now, count: 0};
    if (++this.global.count > this.globalPerMinute) throw new HttpError(429, 'rate_limited');
    let row = this.sources.get(source);
    if (!row || now - row.start >= 60_000) {
      if (!row && this.sources.size >= this.maxSources) throw new HttpError(429, 'rate_limited');
      row = {start: now, count: 0};
      this.sources.set(source, row);
    }
    if (++row.count > this.perMinute) throw new HttpError(429, 'rate_limited');
  }
  get size() {return this.sources.size;}
}

function readBody(req: IncomingMessage): Promise<Buffer> {
  const declared = req.headers['content-length'];
  if (declared !== undefined && !(Number(declared) <= MAX_BODY_BYTES)) return Promise.reject(new HttpError(413, 'body_too_large'));
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0, failed = false;
    req.on('data', (chunk: Buffer) => {
      if (failed) return;
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {failed = true; chunks.length = 0; reject(new HttpError(413, 'body_too_large')); return;}
      chunks.push(chunk);
    });
    req.on('end', () => {if (!failed) resolve(Buffer.concat(chunks));});
    req.on('error', error => {if (!failed) {failed = true; reject(error);}});
  });
}

function send(res: ServerResponse, status: number, body?: object) {
  if (res.headersSent) return;
  const text = body === undefined ? '' : JSON.stringify(body);
  res.writeHead(status, {'cache-control': 'no-store', 'x-content-type-options': 'nosniff',
    ...(text ? {'content-type': 'application/json', 'content-length': Buffer.byteLength(text)} : {}),
    ...(status === 413 ? {connection: 'close'} : {})});
  res.end(text);
}

export function createTelemetryHandler(store: TelemetryStore, options: ServerOptions = {}) {
  const now = options.now ?? Date.now;
  const trusted = new Set((options.trustedProxies ?? []).map(normalize));
  const limiter = new RateLimiter(options.perMinute ?? 60, options.globalPerMinute ?? 20_000, options.maxSources ?? 50_000, now);
  setInterval(() => limiter.sweep(), 15_000).unref();
  const dayInWindow = (envelope: Envelope) => {
    const day = Date.parse(envelope.day + 'T00:00:00Z'), today = Date.parse(new Date(now()).toISOString().slice(0, 10) + 'T00:00:00Z');
    // Local dates run up to a day ahead of UTC.
    if (day > today + 86400_000 || day < today - MAX_LATE_DAYS * 86400_000) throw new InvalidBody('invalid_day');
  };
  return async (req: IncomingMessage, res: ServerResponse): Promise<void> => {
    try {
      const path = (req.url ?? '').split('?')[0];
      if (path === '/healthz') {
        if (req.method !== 'GET' && req.method !== 'HEAD') throw new HttpError(405, 'method_not_allowed');
        return send(res, 200, {status: 'ok'});
      }
      if (path !== '/v1/active' && path !== '/v1/events') throw new HttpError(404, 'not_found');
      if (req.method !== 'POST') throw new HttpError(405, 'method_not_allowed');
      limiter.take(clientAddress(req, trusted));
      const type = String(req.headers['content-type'] ?? '').split(';')[0]!.trim().toLowerCase();
      if (type !== 'application/json') throw new HttpError(415, 'unsupported_media_type');
      const raw = await readBody(req);
      let body: unknown;
      try {body = JSON.parse(raw.toString('utf8'));} catch {throw new InvalidBody('invalid_json');}
      if (path === '/v1/active') {
        const envelope = parseActive(body);
        dayInWindow(envelope);
        store.recordActive(envelope);
      } else {
        const parsed = parseEvents(body);
        dayInWindow(parsed.envelope);
        store.recordEvents(parsed.envelope, parsed.events);
      }
      send(res, 204);
    } catch (error) {
      if (error instanceof InvalidBody) send(res, 400, {error: error.message});
      else if (error instanceof HttpError) {
        if (error.status === 405) res.setHeader('allow', path405(req));
        send(res, error.status, {error: error.message});
      } else {
        console.error('telemetry request failed:', error instanceof Error ? error.name + ': ' + error.message : 'unknown');
        send(res, 500, {error: 'internal_error'});
      }
    }
  };
}
const path405 = (req: IncomingMessage) => (req.url ?? '').startsWith('/healthz') ? 'GET, HEAD' : 'POST';
