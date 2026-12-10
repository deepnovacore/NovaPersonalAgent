import {signCompact, type JsonRecord, type KeyPairs} from './sync-crypto.js'
import type {SeenDevice} from './background-owner.js'
import type {AppendResult, Hub, HubEntry, HubPage, HubSnapshot, HubStatus} from './sync.js'

// 12 §4: the relay's member-chain and log routes, mirroring clients/flutter/lib/sync/hub_client.dart. One HubClient per
// hub address; HubSession logs one device of one Space in; LogHub is the sync engine's Hub for one of the Space's logs.

export class HubFailure extends Error {
  /** `retryAfter`: seconds the hub asked a `rate_limited` caller to wait (its Retry-After header). */
  constructor(readonly code: string, readonly status = 0, readonly retryAfter?: number) {
    super(code)
  }

  /** The hub could not be reached at all (as opposed to a refusal). */
  get unreachable(): boolean {
    return this.status === 0
  }
}

export type Fetch = typeof fetch

/** Retry-After as delta seconds or an HTTP date (RFC 9110 §10.2.3); undefined when absent or unreadable. */
export function retryAfterSeconds(header: string | null, now = Date.now()): number | undefined {
  if (header === null) return undefined
  const value = header.trim()
  // Seconds, or the first of several a proxy added (joined into `45, 90`).
  const seconds = /^(\d+)\s*(?:,|$)/u.exec(value)
  if (seconds) return Number.isSafeInteger(Number(seconds[1])) ? Number(seconds[1]) : undefined
  const at = Date.parse(value)
  return Number.isNaN(at) ? undefined : Math.max(0, Math.ceil((at - now) / 1000))
}

/** [path] under a hub or gateway address that may carry a path prefix: the base counts as a directory, and a
 * leading `/` on the path does not escape it (`https://example.org/space/hub` serves `…/space/hub/v1/chain`). */
export function underBase(base: URL | string, path: string): URL {
  const root = new URL(base)
  root.pathname = `${root.pathname.replace(/\/+$/u, '')}/`
  return new URL(path.replace(/^\/+/u, ''), root)
}

export class HubClient {
  readonly base: URL
  constructor(base: string, private readonly fetcher: Fetch = fetch) {
    this.base = new URL(base)
  }

  async request(method: string, path: string, options: {body?: unknown, token?: string, headers?: Record<string, string>} = {}): Promise<unknown> {
    const headers: Record<string, string> = {...options.headers}
    if (options.token !== undefined) headers.authorization = `Bearer ${options.token}`
    if (options.body !== undefined) headers['content-type'] = 'application/json'
    let response: Response
    let text: string
    try {
      response = await this.fetcher(underBase(this.base, path), {
        method, headers, redirect: 'manual',
        ...(options.body === undefined ? {} : {body: JSON.stringify(options.body)}),
        signal: AbortSignal.timeout(60_000),
      })
    } catch {
      throw new HubFailure('unreachable')
    }
    // A 429 is a rate limit whoever answered it: the hub, or a proxy in front of it with its own body (none, HTML or
    // JSON in some other shape). Decided on the headers, so a body that never finishes cannot lose the wait.
    if (response.status === 429) {
      void response.body?.cancel().catch(() => undefined)
      throw new HubFailure('rate_limited', 429, retryAfterSeconds(response.headers.get('retry-after')))
    }
    try {
      text = await response.text()
    } catch {
      throw new HubFailure('unreachable')
    }
    let value: unknown
    try {
      value = JSON.parse(text)
    } catch {
      throw new HubFailure('invalid_response', response.status)
    }
    if (response.status !== 200) {
      const code = value !== null && typeof value === 'object' && typeof (value as {error?: unknown}).error === 'string' ? (value as {error: string}).error : 'hub_error'
      throw new HubFailure(code, response.status)
    }
    return value
  }

  // ---- member chain: signed records are their own authority ----

  async createSpace(genesis: string, bootstrapToken?: string): Promise<JsonRecord> {
    return await this.request('POST', '/v1/chain/spaces', {
      body: {record: genesis},
      ...(bootstrapToken === undefined ? {} : {headers: {'x-relay-bootstrap-token': bootstrapToken}}),
    }) as JsonRecord
  }

  async appendChain(record: string): Promise<JsonRecord> {
    return await this.request('POST', '/v1/chain', {body: {record}}) as JsonRecord
  }

  /** The whole chain from `after`. */
  async readChain(space: string, after = 0): Promise<string[]> {
    const out: string[] = []
    for (;;) {
      const page = await this.request('GET', `/v1/chain?space=${encodeURIComponent(space)}&after=${after + out.length}`) as {records: string[], length: number}
      out.push(...page.records)
      if (page.records.length === 0 || after + out.length >= page.length) return out
    }
  }

  /** A new device asks to join with an invitation secret (12 §1.3). */
  async requestJoin(input: {invitationId: string, secret: string, device: string, keys: KeyPairs}): Promise<JsonRecord> {
    const value = {
      invitationId: input.invitationId,
      secret: input.secret,
      device: input.device,
      signingPublicKey: input.keys.signingPublic,
      encryptionPublicKey: input.keys.encryptionPublic,
      business_versions: [1],
    }
    const proof = signCompact(JSON.stringify({v: 1, purpose: 'pair-request', ...value}), input.keys.seed, 'nova-control+jws')
    return await this.request('POST', '/v1/chain/requests', {body: {...value, proof}}) as JsonRecord
  }
}

/** One device of one Space, logged in on demand. */
export class HubSession {
  /** Kept until the hub refuses it: the expiry it states is on the hub's clock, which this device's may not match. */
  private token: string | null = null
  /** A login under way: calls that need one at the same time share it, so they cost the hub one login, not many. */
  private loggingIn: Promise<string> | null = null

  /** `kind`: 'phone' or 'desktop', told to the hub for background ownership (S7). */
  constructor(readonly client: HubClient, readonly space: string, readonly device: string, readonly keys: KeyPairs, readonly kind: string | null = null) {}

  private login(): Promise<string> {
    if (this.token !== null) return Promise.resolve(this.token)
    this.loggingIn ??= this.freshLogin().finally(() => { this.loggingIn = null })
    return this.loggingIn
  }

  private async freshLogin(): Promise<string> {
    const challenge = await this.client.request('POST', '/v1/auth/challenge', {body: {space: this.space, device: this.device}}) as Record<string, unknown>
    if (challenge.space !== this.space || challenge.device !== this.device) throw new HubFailure('challenge_binding')
    const proof = signCompact(JSON.stringify({
      v: 1, purpose: 'relay-login', challengeId: challenge.id, nonce: challenge.nonce, space: this.space,
      device: this.device, epoch: challenge.epoch, expiresAt: challenge.expiresAt,
    }), this.keys.seed, 'nova-control+jws')
    const session = await this.client.request('POST', '/v1/auth/session', {body: {challengeId: challenge.id, proof}}) as {token: string}
    this.token = session.token
    return this.token
  }

  forget(): void {
    this.token = null
  }

  /** A current session token for the live channel's upgrade request (12 §7). */
  liveToken(): Promise<string> {
    return this.login()
  }

  /** Headers every authenticated request carries. */
  get deviceHeaders(): Record<string, string> {
    return this.kind === null ? {} : {'x-nova-device-kind': this.kind}
  }

  /** An authenticated call; a session made stale by a rekey logs in again once. */
  async call(method: string, path: string, body?: unknown): Promise<unknown> {
    const headers = this.kind === null ? {} : {'x-nova-device-kind': this.kind}
    const options = (token: string) => ({token, headers, ...(body === undefined ? {} : {body})})
    try {
      return await this.client.request(method, path, options(await this.login()))
    } catch (error) {
      if (!(error instanceof HubFailure) || error.status !== 401) throw error
      this.forget()
      return await this.client.request(method, path, options(await this.login()))
    }
  }

  async createInvitation(): Promise<{id: string, secret: string}> {
    return await this.call('POST', '/v1/chain/invitations', {ttlMs: 600_000}) as {id: string, secret: string}
  }

  async joinRequests(): Promise<JsonRecord[]> {
    return await this.call('GET', '/v1/chain/requests') as JsonRecord[]
  }

  /** When each member last reached the hub, its kind, and the hub's clock (S7). */
  async seen(): Promise<{devices: Map<string, SeenDevice>, now: number}> {
    const r = await this.call('GET', '/v1/chain/seen') as {devices: Record<string, {at: number, kind?: string | null}>, now?: number}
    // A hub from before the clock was added: this device's own.
    return {devices: new Map(Object.entries(r.devices).map(([d, v]) => [d, {at: v.at, kind: v.kind ?? null}])), now: r.now ?? Date.now()}
  }

  log(name: string): LogHub {
    return new LogHub(this, name)
  }
}

/** The sync engine's hub for one log (11 §13, 12 §2). */
export class LogHub implements Hub {
  constructor(readonly session: HubSession, readonly name: string) {}

  private get path(): string {
    return `/v1/logs/${this.name}`
  }

  async append(entry: HubEntry): Promise<AppendResult> {
    const r = await this.session.call('POST', this.path, entry) as {status: string, seq?: number, overQuota?: boolean}
    if (r.status === 'ok' || r.status === 'duplicate') return {status: r.status, seq: r.seq ?? 0, overQuota: r.overQuota === true}
    return {status: r.status as 'compacted' | 'conflict' | 'capacity' | 'rate'}
  }

  async read(after: number, limit: number): Promise<HubPage | 'cursor_expired'> {
    try {
      return await this.session.call('GET', `${this.path}?after=${after}&limit=${limit}`) as HubPage
    } catch (error) {
      if (error instanceof HubFailure && error.code === 'cursor_expired') return 'cursor_expired'
      throw error
    }
  }

  async status(): Promise<HubStatus> {
    const r = await this.session.call('GET', `${this.path}/status`) as HubStatus
    return {lastSeq: r.lastSeq, floorSeq: r.floorSeq, snapshotSeq: r.snapshotSeq, maxT: r.maxT, tailBytes: r.tailBytes, overQuota: r.overQuota === true}
  }

  async getSnapshot(): Promise<HubSnapshot | null> {
    return (await this.session.call('GET', `${this.path}/snapshot`) as {snapshot: HubSnapshot | null}).snapshot
  }

  async putSnapshot(snapshot: HubSnapshot, compactThrough: number): Promise<'ok' | 'stale'> {
    return (await this.session.call('PUT', `${this.path}/snapshot`, {snapshot, compactThrough}) as {status: 'ok' | 'stale'}).status
  }

  async deleteSpace(expectLastSeq: number): Promise<'ok' | 'changed' | 'not_sole'> {
    return (await this.session.call('DELETE', `${this.path}?expect=${expectLastSeq}`) as {status: 'ok' | 'changed' | 'not_sole'}).status
  }
}
