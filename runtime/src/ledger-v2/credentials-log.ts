import {createHash} from 'node:crypto'
import type {LogModel, LoggedOp, Obj} from './op-log.js'
import {credentialKey, type WorkModel} from './work-log.js'

// 17-credential-sync-spec.md: the `credentials` log on the 14 op-log engine. Per credential the higher generation
// wins, an equal one the later in hub order. Local values come and go through a CredentialBinding, reconciled with
// a per-credential baseline as the settings log does (14 §3). Mirrors clients/flutter/lib/sync/credentials_log.dart.

const ID = /^([a-z_]{1,32})\.[A-Za-z0-9_-]{1,64}$/u
/** Largest value, as sorted UTF-8 JSON (17 §3). A Feishu login is about 18 KB (its JWT tokens are long); one value still fits one hub entry. */
export const CREDENTIAL_VALUE_MAX = 32 * 1024

export interface CredentialEntry {kind: string, generation: number, value?: Obj, deleted?: true}
/** What this device holds: credential id → its kind and value. */
export type LocalCredentials = Record<string, {kind: string, value: Obj}>
export interface CredentialBinding {
  read(): Promise<LocalCredentials>
  /** null removes. Values this device has no place for are ignored. */
  write(values: Record<string, {kind: string, value: Obj} | null>): Promise<void>
  /** Ids this device holds no value for right now by choice (the desktop's GitHub sign-in through `gh`): their
   * absence is not a removal, and values arriving for them are not applied. */
  unmanaged?(): ReadonlySet<string>
  /** Ids this device never removes (the phone's Feishu login on the desktop): an absent value is not a removal, it is
   * taken again from the Space; values arriving for them are applied as usual. */
  retained?(): ReadonlySet<string>
}

const hash16 = (text: string): string => createHash('sha256').update(text, 'utf8').digest('hex').slice(0, 16)
/** 17 §2: a pasted model key, by its normalised endpoint. */
export const apiKeyId = (endpoint: string): string => `api_key.${hash16(endpoint)}`
/** 17 §2: a ChatGPT account, by its `subject`. */
export const chatGptId = (subject: string): string => `chatgpt.${hash16(subject)}`
export const connectorId = (name: string): string => `connector.${name}`

const sorted = (value: unknown): unknown => Array.isArray(value) ? value.map(sorted)
  : value !== null && typeof value === 'object' ? Object.fromEntries(Object.keys(value).sort().map(k => [k, sorted((value as Obj)[k])])) : value
/** Sorted JSON: both ends compare and size values with it. */
export const canonCredential = (value: unknown): string => JSON.stringify(sorted(value ?? null))
const object = (v: unknown): v is Obj => v !== null && typeof v === 'object' && !Array.isArray(v)

/** The kind an id names, or null for an id that is malformed. */
export const credentialKind = (id: unknown): string | null => typeof id === 'string' ? ID.exec(id)?.[1] ?? null : null

/** An op that passed validCredentialOp. */
type CredentialOp = {credential: string, kind: string, generation: number} & ({type: 'credential.set', value: Obj} | {type: 'credential.delete'})

/** 17 §3: the shape of an op; values are checked by each end's binding, not here. */
export function validCredentialOp(op: Obj): boolean {
  if (op.type !== 'credential.set' && op.type !== 'credential.delete') return false
  if (credentialKind(op.credential) === null || op.kind !== credentialKind(op.credential)) return false
  if (!Number.isSafeInteger(op.generation) || op.generation < 1) return false
  if (op.type === 'credential.delete') return true
  return object(op.value) && Buffer.byteLength(canonCredential(op.value)) <= CREDENTIAL_VALUE_MAX
}

/** 17 §3: whether an op on a credential takes effect over its current entry. */
export const credentialWins = (generation: number, current: CredentialEntry | undefined): boolean =>
  current === undefined || generation >= current.generation

/** A baseline meaning "reconciled to no value": the Space's entry is a removal and this device holds none. */
const ABSENT = ''
interface CredentialsState {credentials: Record<string, CredentialEntry>, base: Record<string, string>}

export class CredentialsModel implements LogModel {
  readonly #state: CredentialsState
  readonly #listeners = new Set<() => void>()
  /** Baselines for what a failed write did store, kept over the rollback that follows. */
  #landed: Record<string, string | null> | null = null
  /** Set by the log's owner: save the engine file now, since a rollback kept baselines a restart must not lose. */
  onLanded: (() => void) | null = null

  constructor(readonly binding: CredentialBinding, state?: Obj | null) {
    const saved = state as Partial<CredentialsState> | null | undefined
    this.#state = {credentials: saved?.credentials ?? {}, base: saved?.base ?? {}}
  }

  get state(): Obj { return this.#state }
  entry(id: string): CredentialEntry | undefined { return this.#state.credentials[id] }
  get entries(): Readonly<Record<string, CredentialEntry>> { return this.#state.credentials }

  /** Called after confirmed ops or a snapshot changed the formal state (and local values were written). */
  subscribe(listener: () => void): () => void {
    this.#listeners.add(listener)
    return () => this.#listeners.delete(listener)
  }

  valid(op: Obj): boolean { return validCredentialOp(op) }
  /** Every confirmed own write leaves an old value behind on the hub: compact it away (17 §3.2). */
  erases(op: Obj): boolean { return op.type === 'credential.set' || op.type === 'credential.delete' }

  /** A local change not sent yet: a value that differs from its baseline, or a removal of a reconciled one. */
  #unsent(local: LocalCredentials, id: string): boolean {
    const base = this.#state.base[id]
    if (base === undefined) return false
    if (base === ABSENT) return id in local
    return !(id in local) || canonCredential(local[id]!.value) !== base
  }

  async changes(): Promise<Obj[]> {
    // Nothing is kept unless the adoptions below are written: a failure leaves the changes for the next round.
    const saved = structuredClone(this.#state)
    try { return await this.#changes() } catch (error) {
      this.#state.credentials = saved.credentials
      this.#state.base = saved.base
      this.#keepLanded()
      throw error
    }
  }

  async #changes(): Promise<Obj[]> {
    const local = await this.binding.read(), ops: Obj[] = [], adopt: Record<string, {kind: string, value: Obj} | null> = {}
    const credentials = this.#state.credentials, base = this.#state.base
    const unmanaged = this.binding.unmanaged?.() ?? new Set<string>()
    for (const [id, {kind, value}] of Object.entries(local)) {
      if (credentialKind(id) !== kind || !object(value) || Buffer.byteLength(canonCredential(value)) > CREDENTIAL_VALUE_MAX) continue
      const now = canonCredential(value), entry = credentials[id]
      if (base[id] === now) continue
      // Never reconciled (a device that just joined): the Space's value wins over this device's own.
      if (base[id] === undefined && entry) {
        if (entry.deleted) adopt[id] = null
        else if (canonCredential(entry.value) === now) base[id] = now
        else adopt[id] = {kind, value: entry.value!}
        continue
      }
      const generation = (entry?.generation ?? 0) + 1
      ops.push({type: 'credential.set', credential: id, kind, generation, value: structuredClone(value)})
      credentials[id] = {kind, generation, value: structuredClone(value)}
      base[id] = now
    }
    const retained = this.binding.retained?.() ?? new Set<string>()
    for (const id of retained) {
      // Lost here (a file that no longer opens): the Space's value comes back instead of a removal going out.
      const entry = credentials[id]
      if (id in local || unmanaged.has(id) || !entry || entry.deleted) continue
      delete base[id]
      adopt[id] = {kind: entry.kind, value: structuredClone(entry.value!)}
    }
    for (const id of Object.keys(base)) {
      if (id in local) continue
      const entry = credentials[id]
      // Taken up again later, it is reconciled afresh: the Space's value wins.
      if (unmanaged.has(id) || retained.has(id) || !entry) {
        delete base[id]
        continue
      }
      if (base[id] === ABSENT) continue
      base[id] = ABSENT
      if (entry.deleted) continue
      const generation = entry.generation + 1
      ops.push({type: 'credential.delete', credential: id, kind: entry.kind, generation})
      credentials[id] = {kind: entry.kind, generation, deleted: true}
    }
    if (Object.keys(adopt).length > 0) await this.#write(adopt)
    return ops
  }

  /** Writes formal values to the device and records which it now holds. */
  async #write(out: Record<string, {kind: string, value: Obj} | null>): Promise<void> {
    if (Object.keys(out).length === 0) return
    try { await this.binding.write(out) } catch (error) {
      // Part of it may be stored: those baselines must survive the rollback, or a stored Space value would read as
      // this device's own change.
      // Unreadable: nothing counts as stored, the previous baselines stand.
      const now = await this.binding.read().catch(() => null)
      this.#landed = now === null ? null : this.#stored(out, now)
      throw error
    }
    for (const [id, base] of Object.entries(this.#stored(out, await this.binding.read()))) {
      if (base !== null) this.#state.base[id] = base
    }
  }

  /** The baseline each written value now has on the device; null for one not stored. */
  #stored(out: Record<string, {kind: string, value: Obj} | null>, now: LocalCredentials): Record<string, string | null> {
    const stored: Record<string, string | null> = {}
    for (const [id, value] of Object.entries(out)) {
      stored[id] = value === null ? (id in now ? null : ABSENT)
        : id in now && canonCredential(now[id]!.value) === canonCredential(value.value) ? canonCredential(value.value) : null
    }
    return stored
  }

  #keepLanded(): void {
    let kept = false
    for (const [id, base] of Object.entries(this.#landed ?? {})) {
      if (base === null) continue
      this.#state.base[id] = base
      kept = true
    }
    this.#landed = null
    if (kept) this.onLanded?.()
  }

  /** What the device should hold for a formal entry it has no unsent change for; undefined when it already does. */
  #wanted(local: LocalCredentials, id: string, entry: CredentialEntry): {kind: string, value: Obj} | null | undefined {
    if (this.#unsent(local, id)) return undefined
    if (entry.deleted) {
      // A removal reaches a value this device reconciled, and one it held before it ever reconciled (a device that
      // just joined takes the Space's word); one added after the removal is sent next round.
      if (id in local) return null
      this.#state.base[id] = ABSENT
      return undefined
    }
    if (id in local && canonCredential(local[id]!.value) === canonCredential(entry.value)) {
      this.#state.base[id] = canonCredential(entry.value)
      return undefined
    }
    return {kind: entry.kind, value: entry.value!}
  }

  async #guard(change: () => Promise<boolean>): Promise<void> {
    const saved = structuredClone(this.#state)
    let changed: boolean
    try { changed = await change() } catch (error) {
      this.#state.credentials = saved.credentials
      this.#state.base = saved.base
      this.#keepLanded()
      throw error
    }
    if (changed) for (const listener of this.#listeners) listener()
  }

  apply(ops: LoggedOp[]): Promise<void> {
    return this.#guard(async () => {
      const touched = new Set<string>(), credentials = this.#state.credentials
      for (const {op} of ops) {
        const credentialOp = op as CredentialOp
        const {credential: id, kind, generation} = credentialOp
        if (!credentialWins(generation, credentials[id])) continue
        credentials[id] = credentialOp.type === 'credential.delete' ? {kind, generation, deleted: true}
          : {kind, generation, value: structuredClone(credentialOp.value)}
        touched.add(id)
      }
      if (touched.size === 0) return false
      await this.#reconcile(touched)
      return true
    })
  }

  async #reconcile(ids: Iterable<string>): Promise<void> {
    const local = await this.binding.read(), out: Record<string, {kind: string, value: Obj} | null> = {}
    const unmanaged = this.binding.unmanaged?.() ?? new Set<string>()
    for (const id of ids) {
      const entry = this.#state.credentials[id]
      if (!entry) continue
      if (unmanaged.has(id)) continue
      const wanted = this.#wanted(local, id, entry)
      if (wanted !== undefined) out[id] = wanted
    }
    await this.#write(out)
  }

  snapshot(): Obj { return {credentials: structuredClone(this.#state.credentials)} }

  restore(snapshot: Obj): Promise<void> {
    return this.#guard(async () => {
      const next = object(snapshot.credentials) ? structuredClone(snapshot.credentials) as Record<string, CredentialEntry> : {}
      this.#state.credentials = next
      await this.#reconcile(Object.keys(next))
      return true
    })
  }
}

// ---- single refresher (17 §4) ----

export type RefreshDecision = 'refresh' | 'updated'
export type RefreshStep = RefreshDecision | 'claim' | 'wait'

/**
 * 17 §4.1, shared with the phone: what a device that must refresh `id` does next. `generation` is the credential's
 * current one (null when not in the log or removed), `start` the one it was at when this refresh began, `standing`
 * this device's on the claim for `start`.
 */
export function refreshStep(input: {members: number, generation: number | null, start: number | null, standing: 'pending' | 'won' | 'lost' | null}): RefreshStep {
  const {members, generation, start, standing} = input
  if (members <= 1 || generation === null || start === null) return 'refresh'
  if (generation > start) return 'updated'
  if (standing === null) return 'claim'
  if (standing === 'won') return 'refresh'
  return 'wait'
}

export class CredentialRefreshUnavailable extends Error {
  constructor() { super('credential_refresh_unavailable') }
}

export interface CredentialRefresherOptions {
  credentials: () => CredentialsModel | null
  work: () => WorkModel | null
  /** The Space's member count (1 when alone or unknown). */
  members: () => number
  /**
   * False while a synced Space's logs are not read yet in this process (startup, an engine file that did not open):
   * the decision waits for them rather than refreshing a token another device may be refreshing too.
   */
  ready?: () => boolean
  claimTimeoutMs?: number
  valueTimeoutMs?: number
}

/** Decides, per refresh, whether this device refreshes a rotating token or waits for another one's (17 §4). */
export class CredentialRefresher {
  constructor(private readonly options: CredentialRefresherOptions) {}

  async decide(id: string): Promise<RefreshDecision> {
    const began = Date.now(), claimTimeout = this.options.claimTimeoutMs ?? 20_000
    while (this.options.ready?.() === false) {
      if (Date.now() - began >= claimTimeout) throw new CredentialRefreshUnavailable()
      await new Promise(resolve => setTimeout(resolve, 250))
    }
    const credentials = this.options.credentials(), work = this.options.work()
    const generationOf = (): number | null => {
      const entry = credentials?.entry(id)
      return entry && !entry.deleted ? entry.generation : null
    }
    const start = credentials && work ? generationOf() : null
    if (credentials === null || work === null || start === null) return 'refresh'
    const key = credentialKey(id, start)
    let lostAt: number | null = null
    for (;;) {
      const standing = work.claim(key).standing
      const step = refreshStep({members: this.options.members(), generation: generationOf(), start, standing})
      if (step === 'refresh' || step === 'updated') return step
      if (step === 'claim') {
        if (!work.write({type: 'credential.refresh.claim', credential: id, generation: start})) throw new CredentialRefreshUnavailable()
        continue
      }
      const now = Date.now()
      if (standing === 'lost') lostAt ??= now
      const deadline = lostAt !== null ? lostAt + (this.options.valueTimeoutMs ?? 30_000) : began + claimTimeout
      if (now >= deadline) throw new CredentialRefreshUnavailable()
      await this.#change(credentials, work, deadline - now)
    }
  }

  #change(credentials: CredentialsModel, work: WorkModel, ms: number): Promise<void> {
    return new Promise(resolve => {
      let done = false
      const finish = (): void => {
        if (done) return
        done = true
        clearTimeout(timer)
        offCredentials()
        offWork()
        resolve()
      }
      const timer = setTimeout(finish, ms)
      const offCredentials = credentials.subscribe(finish)
      const offWork = work.subscribe(finish)
    })
  }
}
