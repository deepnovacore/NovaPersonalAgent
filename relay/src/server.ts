import {SeenDevices} from './seen.js';
import {WebSocketServer, WebSocket} from 'ws';
import {LiveHub, type LiveOptions, type LivePeer} from './live.js';
import {createServer, type IncomingMessage, type ServerResponse, type Server} from 'node:http';
import {createServer as createSecureServer, type ServerOptions as TlsOptions} from 'node:https';
import type {AddressInfo} from 'node:net';
import {SpaceLogStore, type SpaceLogOptions} from './space-log.js';
import {PushWake, type PushWakeOptions} from './push.js';
import {RelayError, type RelayPrincipal, type SpaceLogEntry, type SpaceLogSnapshot} from './protocol.js';
import {SecurityStore} from './security.js';
import {canonicalAddress,sourceAddress,trustedAddresses} from './source-address.js';

export interface RelayServerOptions {
  securityPath: string;
  /** Log database; `:memory:` for tests. */
  spaceLogPath: string;
  bootstrapToken: string;
  /** Anyone may create a chain Space (12 §1.3); otherwise the bootstrap token is required. */
  openSpaceCreation?: boolean;
  bind?: string;
  port?: number;
  /** Direct TLS, or an explicitly configured HTTPS reverse proxy. */
  tls?: TlsOptions;
  externalTls?: boolean;
  /** Exact transport-peer IP allowlist; only these peers may supply X-Forwarded-For. */
  trustedProxyAddresses?: string[];
  publicUrl?: string;
  maxBodyBytes?: number;
  /** Entire JSON log page budget. */
  maxResponseBytes?: number;
  maxConnections?: number;
  maxConnectionsPerIp?: number;
  requestsPerMinute?: number;
  bootstrapPerMinute?: number;
  globalRequestsPerMinute?: number;
  globalBootstrapPerMinute?: number;
  maxRateSources?: number;
  spaceLog?: SpaceLogOptions;
  /** Live channel limits (12-hub-spec §7). */
  live?: LiveOptions;
  /** Test/operator clock shared by security and log state. Defaults to Date.now. */
  clock?: () => number;
  /** "New data" wakeups through a push gateway (12-hub-spec §2.7); off when absent. */
  push?: PushWakeOptions;
}
interface RateBucket {start: number; count: number}
/**
 * Unauthenticated writes (login, pairing, chain appends) per source address per minute. A home network shares one
 * address: a desktop, a headless server and two phones joining at once, each logging in once per process and
 * retrying a failed step, stay well under it. None of these routes can be guessed through: login needs a device's
 * signing key and pairing a 256-bit invitation secret, so the limit only caps database writes from one source.
 */
const BOOTSTRAP_PER_MINUTE = 120;
const loopback = (host: string): boolean => ['localhost', '127.0.0.1', '::1', '[::1]'].includes(host);

/** The blind hub (12-hub-spec): member chain, encrypted logs, login. No model or plaintext API. */
export class RelayServer {
  readonly security: SecurityStore;
  readonly spaceLog: SpaceLogStore;
  readonly seen: SeenDevices;
  readonly push: PushWake | null;
  readonly live: LiveHub;
  readonly http: Server;
  private readonly sockets: WebSocketServer;
  /** The authorization each live peer connected with, re-checked on every sweep. */
  private readonly liveAuth = new WeakMap<LivePeer,string>();
  private readonly liveSweep: ReturnType<typeof setInterval>;
  private closing = false;
  private readonly rates = new Map<string, RateBucket>();
  private readonly trustedProxies:ReadonlySet<string>;
  private readonly forwardedConnections=new Map<string,number>();
  private readonly requestSources=new WeakMap<IncomingMessage,string>();
  private readonly ipConnections = new Map<string, number>();
  private readonly options: Required<Pick<RelayServerOptions, 'bind' | 'port' | 'maxBodyBytes' | 'maxConnections' |
    'maxResponseBytes' | 'maxConnectionsPerIp' | 'requestsPerMinute' | 'bootstrapPerMinute' | 'maxRateSources' | 'globalRequestsPerMinute' | 'globalBootstrapPerMinute'>> & RelayServerOptions;
  private readonly maintenance: ReturnType<typeof setInterval>;
  constructor(options: RelayServerOptions) {
    this.options = {bind:'127.0.0.1',port:0,maxBodyBytes:768*1024,maxResponseBytes:1536*1024,maxConnections:1024,
      maxConnectionsPerIp:32,requestsPerMinute:600,bootstrapPerMinute:BOOTSTRAP_PER_MINUTE,maxRateSources:10000,globalRequestsPerMinute:30000,globalBootstrapPerMinute:1200,...options};
    for (const key of ['maxBodyBytes','maxResponseBytes','maxConnections','maxConnectionsPerIp','requestsPerMinute','bootstrapPerMinute','maxRateSources','globalRequestsPerMinute','globalBootstrapPerMinute'] as const) {
      if (!Number.isSafeInteger(this.options[key]) || this.options[key] < 1) throw new RelayError('invalid_options');
    }
    if (!Number.isSafeInteger(this.options.port) || this.options.port < 0 || this.options.port > 65535) throw new RelayError('invalid_port');
    if (!loopback(this.options.bind) && !options.tls &&
      !(options.externalTls && options.publicUrl && new URL(options.publicUrl).protocol === 'https:')) throw new RelayError('tls_required');
    this.trustedProxies=trustedAddresses(options.trustedProxyAddresses);
    this.security = new SecurityStore(options.securityPath,{bootstrapToken:options.bootstrapToken,...(options.openSpaceCreation?{openSpaceCreation:true}:{}),...(options.clock===undefined?{}:{now:options.clock})});
    this.spaceLog = new SpaceLogStore(options.spaceLogPath,this.security,{...(options.clock===undefined?{}:{now:options.clock}),...options.spaceLog});
    this.seen = new SeenDevices(options.clock ?? Date.now,options.spaceLogPath);
    this.push = options.push ? new PushWake(options.spaceLogPath,(space,device) => this.security.isMember(space,device),options.push) : null;
    this.live = new LiveHub(options.live,options.clock ?? Date.now);
    // Pings are answered by hand so they count against the connection's frame budget (12 §7).
    this.sockets = new WebSocketServer({noServer:true,maxPayload:this.live.maxFrameBytes+1024,perMessageDeflate:false,autoPong:false});
    const listener = (req: IncomingMessage,res: ServerResponse): void => {void this.route(req,res);};
    this.http = options.tls ? createSecureServer(options.tls,listener) : createServer(listener);
    this.http.maxConnections = this.options.maxConnections;
    this.http.requestTimeout = 60000;
    this.http.headersTimeout = 10000;
    this.http.keepAliveTimeout = 5000;
    this.http.maxHeadersCount = 32;
    this.http.on('connection',socket => {
      let ip:string;try{ip=canonicalAddress(socket.remoteAddress??'0.0.0.0');}catch{socket.destroy();return;}
      // Before HTTP headers exist, a trusted proxy is bounded by the global TCP cap.
      // Its clients are counted separately for each HTTP request and WS lifetime below.
      if(this.trustedProxies.has(ip))return;
      const count = this.ipConnections.get(ip) ?? 0;
      if (count >= this.options.maxConnectionsPerIp) {socket.destroy();return;}
      this.ipConnections.set(ip,count+1);
      socket.on('close',() => {
        const left = (this.ipConnections.get(ip) ?? 1)-1;
        if (left) this.ipConnections.set(ip,left); else this.ipConnections.delete(ip);
      });
    });
    this.http.on('upgrade',(req,socket,head) => {
      socket.on('error',() => socket.destroy());
      try {
        if (this.closing) throw new RelayError('unavailable');
        // The forwarded-source slot is held until the TCP socket itself closes, on every path.
        socket.once('close',this.reserveForwardedConnection(req));
        this.rate(req,false);
        const url = new URL(req.url ?? '/', 'http://relay.invalid');
        if (url.search || url.pathname !== '/v1/live') throw new RelayError('invalid_route');
        const p = this.security.authenticate(req.headers.authorization);
        this.sockets.handleUpgrade(req,socket,head,ws => {if (this.closing) {ws.terminate();return;}this.connected(p,ws,req);});
      } catch (error) {
        const code = this.errorCode(error);
        socket.once('finish',() => socket.destroy());
        const wait = this.retryAfter(error);
        socket.end(`HTTP/1.1 ${this.errorStatus(code)} Rejected\r\nConnection: close\r\n${wait ? `Retry-After: ${wait}\r\n` : ''}Content-Length: 0\r\n\r\n`);
      }
    });
    this.liveSweep = setInterval(() => this.sweepLive(),5000);
    this.liveSweep.unref();
    this.maintenance = setInterval(() => {
      const before = Date.now()-60000;
      for (const [key,value] of this.rates) if (value.start <= before) this.rates.delete(key);
    },1000);
    this.maintenance.unref();
  }
  async listen(): Promise<string> {
    await new Promise<void>((resolve,reject) => {
      const failed = (error: Error): void => {reject(error);};
      this.http.once('error',failed);
      this.http.listen(this.options.port,this.options.bind,() => {this.http.off('error',failed);resolve();});
    });
    const address = this.http.address() as AddressInfo;
    return `${this.options.tls ? 'https' : 'http'}://${address.address.includes(':') ? `[${address.address}]` : address.address}:${address.port}`;
  }
  async close(): Promise<void> {
    this.closing = true;
    clearInterval(this.maintenance);clearInterval(this.liveSweep);
    for (const ws of this.sockets.clients) ws.terminate();
    try {
      await new Promise<void>((resolve,reject) => this.http.close(error => {
        if (error && (error as NodeJS.ErrnoException).code !== 'ERR_SERVER_NOT_RUNNING') reject(error); else resolve();
      }));
    } finally {this.security.close(); this.spaceLog.close(); this.seen.close(); this.push?.close();}
  }
  private source(req:IncomingMessage):string {
    let value=this.requestSources.get(req);if(value===undefined){value=sourceAddress(req,this.trustedProxies);this.requestSources.set(req,value);}return value;
  }
  private reserveForwardedConnection(req:IncomingMessage):()=>void {
    if(!this.trustedProxies.has(canonicalAddress(req.socket.remoteAddress??'0.0.0.0')))return ()=>{};
    const ip=this.source(req),count=this.forwardedConnections.get(ip)??0;
    if(count>=this.options.maxConnectionsPerIp)throw new RelayError('rate_limited',5);
    this.forwardedConnections.set(ip,count+1);let released=false;
    return ()=>{if(released)return;released=true;const remaining=(this.forwardedConnections.get(ip)??1)-1;if(remaining>0)this.forwardedConnections.set(ip,remaining);else this.forwardedConnections.delete(ip);};
  }
  private rate(req: IncomingMessage,bootstrap: boolean): void {
    const now = Date.now();
    const prefix=bootstrap?'bootstrap':'all';
    for (const [key,limit] of [[`${prefix}:source:${this.source(req)}`,bootstrap?this.options.bootstrapPerMinute:this.options.requestsPerMinute],
      [`${prefix}:global`,bootstrap?this.options.globalBootstrapPerMinute:this.options.globalRequestsPerMinute]] as const) {
      let bucket = this.rates.get(key);
      if (!bucket || now-bucket.start >= 60000) {
        if (!bucket && this.rates.size >= this.options.maxRateSources) throw new RelayError('rate_limited',60);
        bucket = {start:now,count:0};this.rates.set(key,bucket);
      }
      // The window is fixed: the caller may come back once it ends.
      if (++bucket.count > limit) throw new RelayError('rate_limited',Math.max(1,Math.ceil((bucket.start+60000-now)/1000)));
    }
  }
  private async body(req: IncomingMessage, max = this.options.maxBodyBytes): Promise<Record<string,unknown>> {
    if (req.headers['content-type']?.split(';')[0]?.trim() !== 'application/json') throw new RelayError('json_required');
    const declared = req.headers['content-length'];
    if (declared && (!/^\d+$/.test(declared) || Number(declared) > max)) throw new RelayError('body_too_large');
    const chunks: Buffer[] = [];let bytes = 0;
    for await (const chunk of req) {
      const value = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk as string);
      bytes += value.length;if (bytes > max) throw new RelayError('body_too_large');
      chunks.push(value);
    }
    let body: unknown;
    try {body = JSON.parse(Buffer.concat(chunks).toString('utf8'));} catch {throw new RelayError('invalid_json');}
    if (!body || typeof body !== 'object' || Array.isArray(body)) throw new RelayError('invalid_json');
    return body as Record<string,unknown>;
  }
  private integer(value: string | null): number | undefined {
    if (value === null) return undefined;
    if (!/^\d+$/.test(value) || !Number.isSafeInteger(Number(value))) throw new RelayError('invalid_cursor');
    return Number(value);
  }
  private async route(req: IncomingMessage,res: ServerResponse): Promise<void> {
    try {
      const release=this.reserveForwardedConnection(req);res.once('finish',release);res.once('close',release);
      this.rate(req,false);
      const url = new URL(req.url ?? '/', 'http://relay.invalid');
      // Log routes carry the log name as a path segment (12-hub-spec §3).
      const logMatch = /^\/v1\/logs\/([a-z]{1,32})(\/status|\/snapshot)?$/.exec(url.pathname);
      const log = logMatch?.[1] ?? '';
      const route = logMatch ? `${req.method} /v1/logs/:log${logMatch[2] ?? ''}` : `${req.method} ${url.pathname}`;
      let result: unknown;
      // Source-limited bootstrap endpoints require proof of key possession; no caller-supplied principal.
      if (route === 'GET /v1/chain') {
        // Public keys only; a recovering device has no session yet. Every sync round reads it, so it counts
        // against the normal source rate, not the bootstrap one.
        const after = this.integer(url.searchParams.get('after'));const limit = this.integer(url.searchParams.get('limit'));
        result = this.security.readChain(url.searchParams.get('space') ?? '',after ?? 0,limit ?? 64);
      } else if (['POST /v1/auth/challenge','POST /v1/auth/session','POST /v1/chain/spaces','POST /v1/chain','POST /v1/chain/requests'].includes(route)) {
        this.rate(req,true);
        const body = await this.body(req);
        if (route === 'POST /v1/chain/spaces') result = this.security.createChainSpace(String(body.record ?? ''),String(req.headers['x-relay-bootstrap-token'] ?? ''));
        else if (route === 'POST /v1/chain') {const appended = this.security.appendChain(String(body.record ?? ''));result = appended;this.push?.prune(appended.space);this.seen.prune(appended.space,device => this.security.isMember(appended.space,device));this.sweepLive(appended.space);}
        else if (route === 'POST /v1/chain/requests') result = this.security.requestPairing(body as unknown as Parameters<SecurityStore['requestPairing']>[0]);
        else if (route === 'POST /v1/auth/challenge') result = this.security.beginLogin(String(body.space ?? ''),String(body.device ?? ''));
        else result = this.security.completeLogin(body as unknown as Parameters<SecurityStore['completeLogin']>[0]);
      } else {
        const p = this.security.authenticate(req.headers.authorization);
        this.seen.touch(p,req.headers['x-nova-device-kind']);
        switch (route) {
          case 'GET /v1/chain/seen': result = {devices:this.seen.list(p),now:this.seen.time()};break;
          case 'POST /v1/logs/:log': {
            const appended = this.spaceLog.append(p,log,await this.body(req) as unknown as SpaceLogEntry);result = appended;
            if (appended.status === 'ok') {
              this.live.announce(p,log,appended.seq);
              this.push?.logAppended(p);
            }
            break;
          }
          case 'GET /v1/logs/:log': {
            const after = this.integer(url.searchParams.get('after'));const limit = this.integer(url.searchParams.get('limit'));
            result = this.spaceLog.read(p,log,{maxBytes:this.options.maxResponseBytes-256,...(after===undefined?{}:{after}),...(limit===undefined?{}:{limit})});break;
          }
          case 'GET /v1/logs/:log/status': result = this.spaceLog.status(p,log);break;
          case 'PUT /v1/logs/:log/snapshot': {
            // The kind this request stands for, read before the body arrives: another request meanwhile cannot change it.
            const kind = this.seen.list(p)[p.device]?.kind ?? null;
            const body = await this.body(req,this.spaceLog.limits.maxSnapshotBytes+65_536);
            result = {status:this.spaceLog.putSnapshot(p,log,body.snapshot as SpaceLogSnapshot,body.compactThrough as number,kind)};break;
          }
          case 'GET /v1/logs/:log/snapshot': result = {snapshot:this.spaceLog.getSnapshot(p,log)};break;
          case 'DELETE /v1/logs/:log': result = {status:this.spaceLog.deleteLog(p,log,this.integer(url.searchParams.get('expect')) ?? 0)};break;
          case 'POST /v1/chain/invitations': result = this.security.createInvitation(p,await this.body(req));break;
          case 'GET /v1/chain/requests': result = this.security.pendingPairings(p);break;
          case 'PUT /v1/push': {
            const body = await this.body(req);
            if (this.push) this.push.register(p,body);
            result = {status:this.push ? 'ok' : 'disabled'};break;
          }
          case 'POST /v1/push/grant': result = this.push ? {grant:this.push.grant(p,(this.options.clock ?? Date.now)())} : {status:'disabled'};break;
          case 'DELETE /v1/push': this.push?.unregister(p);result = {status:'ok'};break;
          case 'POST /v1/push/notify': {
            const body = await this.body(req);
            result = {status:this.push ? await this.push.notify(p,body,(this.options.clock ?? Date.now)()) : 'disabled'};break;
          }
          default: throw new RelayError('invalid_route');
        }
      }
      this.json(res,200,result);
    } catch (error) {
      const code = this.errorCode(error);this.json(res,this.errorStatus(code),{error:code},this.retryAfter(error));
    }
  }
  private json(res: ServerResponse,status: number,value: unknown,retryAfter?: number): void {
    if (res.destroyed || res.headersSent) return;
    const body = JSON.stringify(value);
    res.writeHead(status,{'content-type':'application/json; charset=utf-8','cache-control':'no-store',
      'x-content-type-options':'nosniff','content-length':Buffer.byteLength(body),...(retryAfter ? {'retry-after':String(retryAfter)} : {})});res.end(body);
  }
  /** Seconds a rate-limited caller should wait (RFC 9110 Retry-After); none for other refusals. */
  private retryAfter(error: unknown): number | undefined {
    return error instanceof RelayError && error.code === 'rate_limited' ? error.retryAfterSeconds ?? 60 : undefined;
  }
  private errorCode(error: unknown): string {return error instanceof RelayError ? error.code : 'invalid_request';}
  private errorStatus(code: string): number {
    if (code === 'rate_limited') return 429;
    if (['body_too_large','message_too_large'].includes(code)) return 413;
    if (code === 'invalid_route') return 404;
    if (code === 'snapshot_not_allowed') return 403;
    if (code === 'unavailable') return 503;
    if (['offline','id_conflict','cursor_expired','capacity_exceeded','history_capacity_exceeded','backpressure','page_too_small','snapshot_stale','chain_conflict','space_exists','device_exists','chain_capacity','last_member'].includes(code)) return 409;
    // A bad signature is a bad request: a 401 would send the client to log in again and re-upload.
    if (code === 'invalid_signature') return 400;
    if (/auth|session|token|signature|proof|revoked|epoch|forbidden|host_required|inactive|unknown_device/.test(code)) return 401;
    return 400;
  }
  /** Drops live peers whose session expired, whose device was removed or whose epoch moved on. */
  private sweepLive(space?: string): void {
    this.live.sweep(peer => {this.security.authenticate(this.liveAuth.get(peer));return true;},space);
  }
  private connected(p: RelayPrincipal,ws: WebSocket,req: IncomingMessage): void {
    const kind = req.headers['x-nova-device-kind'];
    const peer: LivePeer = {
      principal: p,
      open: () => ws.readyState === WebSocket.OPEN,
      buffered: () => ws.bufferedAmount,
      send: text => {if (ws.readyState !== WebSocket.OPEN) return false;ws.send(text);return true;},
      close: (code,reason) => {ws.close(code,reason);setTimeout(() => ws.terminate(),1000).unref();},
    };
    this.liveAuth.set(peer,String(req.headers.authorization ?? ''));
    const detach = this.live.attach(peer);
    this.seen.touch(p,kind);
    // An open live connection counts as being seen (S7 ownership); a missed pong ends it.
    let alive = true;
    const timer = setInterval(() => {
      if (!alive) {ws.terminate();return;}
      alive = false;
      if (ws.readyState === WebSocket.OPEN) ws.ping();
    },25_000);
    timer.unref();
    // Unsolicited pongs are allowed by the protocol, so they share the frame budget too.
    ws.on('pong',() => {
      if (ws.readyState !== WebSocket.OPEN) return;
      try {this.live.control(peer);alive = true;this.seen.touch(p,kind);} catch (error) {ws.close(1008,this.errorCode(error));}
    });
    ws.on('ping',data => {
      if (ws.readyState !== WebSocket.OPEN) return;
      try {this.live.control(peer);ws.pong(data);} catch (error) {ws.close(1008,this.errorCode(error));}
    });
    ws.on('message',(data,isBinary) => {
      // A peer the sweep or a newer connection already dropped may still deliver frames during its close handshake.
      if (ws.readyState !== WebSocket.OPEN) return;
      try {
        if (isBinary) throw new RelayError('invalid_frame');
        this.live.receive(peer,data.toString());
      } catch (error) {
        ws.close(1008,this.errorCode(error));
      }
    });
    ws.on('error',() => ws.terminate());
    ws.on('close',() => {clearInterval(timer);detach();});
  }
}
