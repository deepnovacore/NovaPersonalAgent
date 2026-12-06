import type {RelayPrincipal, SpaceLogEntry, SpaceLogSnapshot} from './protocol.js';
import type {AppendResult, SpaceLogPage, SpaceLogStatus} from './space-log.js';
import type {LoginChallenge,Invitation,PairingRequest,PairingInput} from './security.js';

export class RelayClientError extends Error {
  constructor(readonly code: string,readonly status: number) {super(code);this.name='RelayClientError';}
}
export interface RelayClientOptions {
  url: string;
  space: string;
  device: string;
  signChallenge(challenge: LoginChallenge): Promise<string> | string;
  requestTimeoutMs?: number;
}
/** Outbound hub SDK for every member device. It never decrypts business content or executes a model. */
export class RelayClient {
  private readonly base: URL;
  private session: {token: string;principal: RelayPrincipal;expiresAt:number;selected_version:number} | undefined;
  private loggingIn: Promise<void> | undefined;
  constructor(private readonly options: RelayClientOptions) {
    this.base = new URL(options.url);
    if (this.base.username || this.base.password || this.base.search || this.base.hash ||
      (this.base.protocol !== 'https:' && !(this.base.protocol === 'http:' &&
       ['127.0.0.1','localhost','[::1]','::1'].includes(this.base.hostname)))) throw new RelayClientError('tls_required',0);
    // A path prefix (a hub behind a shared reverse proxy) counts as a directory the routes resolve under.
    this.base.pathname = `${this.base.pathname.replace(/\/+$/u,'')}/`;
    for (const name of ['requestTimeoutMs'] as const) {
      if (options[name] !== undefined && (!Number.isSafeInteger(options[name]) || options[name]! <= 0)) throw new RelayClientError('invalid_options',0);
    }
  }
  async login(): Promise<void> {
    if (this.loggingIn) return this.loggingIn;
    this.loggingIn = (async () => {
      const challenge = await this.request<LoginChallenge>('POST','/v1/auth/challenge',
        {space:this.options.space,device:this.options.device},false);
      if (challenge.space!==this.options.space || challenge.device!==this.options.device ||
        !Number.isSafeInteger(challenge.epoch) || challenge.epoch<1 || !Number.isSafeInteger(challenge.expiresAt) ||
        challenge.expiresAt<=Date.now()) throw new RelayClientError('invalid_challenge',0);
      const proof = await this.options.signChallenge(challenge);
      const session = await this.request<NonNullable<typeof this.session>>('POST','/v1/auth/session',{challengeId:challenge.id,proof},false);
      if(session.selected_version!==1)throw new RelayClientError('unsupported_business_version',0);
      this.session=session;
    })();
    try {await this.loggingIn;} finally {this.loggingIn=undefined;}
  }
  private async authorized(): Promise<string> {
    if (!this.session || this.session.expiresAt <= Date.now()+5000) await this.login();
    return this.session!.token;
  }
  private async request<T>(method: string,path: string,body?: unknown,auth=true): Promise<T> {
    const headers: Record<string,string> = {'accept':'application/json'};
    if (body !== undefined) headers['content-type']='application/json';
    if (auth) headers.authorization=`Bearer ${await this.authorized()}`;
    const response = await fetch(new URL(path.replace(/^\/+/u,''),this.base),{method,headers,
      ...(body === undefined ? {} : {body:JSON.stringify(body)}),signal:AbortSignal.timeout(this.options.requestTimeoutMs ?? 10000),redirect:'error'});
    const value: unknown = await response.json();
    if (!response.ok) {
      const code = value && typeof value === 'object' && 'error' in value ? String(value.error) : 'relay_error';
      if (response.status === 401) this.session=undefined;
      throw new RelayClientError(code,response.status);
    }
    return value as T;
  }
  appendLog(log: string, entry: SpaceLogEntry): Promise<AppendResult> {return this.request('POST',`/v1/logs/${log}`,entry);}
  readLog(log: string, options: {after?:number;limit?:number}={}): Promise<SpaceLogPage> {
    const query = new URLSearchParams();
    if (options.after !== undefined) query.set('after',String(options.after));
    if (options.limit !== undefined) query.set('limit',String(options.limit));
    return this.request('GET',`/v1/logs/${log}?${query}`);
  }
  logStatus(log: string): Promise<SpaceLogStatus> {return this.request('GET',`/v1/logs/${log}/status`);}
  async putLogSnapshot(log: string, snapshot: SpaceLogSnapshot, compactThrough: number): Promise<'ok'|'stale'> {
    return (await this.request<{status:'ok'|'stale'}>('PUT',`/v1/logs/${log}/snapshot`,{snapshot,compactThrough})).status;
  }
  async getLogSnapshot(log: string): Promise<SpaceLogSnapshot|null> {
    return (await this.request<{snapshot:SpaceLogSnapshot|null}>('GET',`/v1/logs/${log}/snapshot`)).snapshot;
  }
  async deleteLog(log: string, expectLastSeq: number): Promise<'ok'|'changed'|'not_sole'> {
    return (await this.request<{status:'ok'|'changed'|'not_sole'}>('DELETE',`/v1/logs/${log}?expect=${expectLastSeq}`)).status;
  }
  /** This device's "new data" wake target (12-hub-spec §2.7); null removes it. */
  async setPushTarget(target: {handle:string;credential:string}|null): Promise<'ok'|'disabled'> {
    return (await this.request<{status:'ok'|'disabled'}>(target ? 'PUT' : 'DELETE','/v1/push',target ?? undefined)).status;
  }
  /** A short-lived gateway registration grant, or null when the hub sends no wakeups (12-hub-spec §2.7). */
  async pushGrant(): Promise<string|null> {
    return (await this.request<{grant?:string}>('POST','/v1/push/grant',{})).grant ?? null;
  }
  /** A visible notice, already encrypted to [device]'s notification key, forwarded with a wake (12-hub-spec §2.7.1). */
  async pushNotify(device: string, ciphertext: string, tag?: string): Promise<'sent'|'no_target'|'quota'|'failed'|'disabled'> {
    return (await this.request<{status:'sent'|'no_target'|'quota'|'failed'|'disabled'}>('POST','/v1/push/notify',{device,ciphertext,...(tag ? {tag} : {})})).status;
  }
  createChainInvitation(options: {ttlMs?:number}={}): Promise<Invitation> {return this.request('POST','/v1/chain/invitations',options);}
  chainRequests(): Promise<PairingRequest[]> {return this.request('GET','/v1/chain/requests');}
  /** Member chain (12-hub-spec §1). Signed records are their own authority, so these calls carry no session. */
  async createChainSpace(record: string,bootstrapToken: string): Promise<{space:string;length:number;head:string;epoch:number}> {
    const response = await fetch(new URL('v1/chain/spaces',this.base),{method:'POST',headers:{'content-type':'application/json',
      'x-relay-bootstrap-token':bootstrapToken},body:JSON.stringify({record}),redirect:'error',signal:AbortSignal.timeout(this.options.requestTimeoutMs ?? 10000)});
    const value: unknown = await response.json();
    if (!response.ok) throw new RelayClientError(value && typeof value==='object' && 'error' in value ? String(value.error) : 'relay_error',response.status);
    return value as {space:string;length:number;head:string;epoch:number};
  }
  async appendChain(record: string): Promise<{space:string;length:number;head:string;epoch:number}> {
    try {return await this.request('POST','/v1/chain',{record},false);}
    finally {this.session=undefined;}
  }
  readChain(space: string,after=0): Promise<{records:string[];length:number}> {
    return this.request('GET',`/v1/chain?space=${encodeURIComponent(space)}&after=${after}`,undefined,false);
  }
  requestChainJoin(body: PairingInput): Promise<PairingRequest> {return this.request('POST','/v1/chain/requests',body,false);}
}
