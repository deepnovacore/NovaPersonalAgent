import {createHash} from 'node:crypto'
import type {LogModel, LoggedOp, Obj} from './op-log.js'
import {credentialKey, type WorkModel} from './work-log.js'

// 17-credential-sync-spec.md: the `credentials` log on the 14 op-log engine. Per credential the higher generation
// wins, an equal one the later in hub order. Local values come and go through a CredentialBinding, reconciled with
// a per-credential baseline as the settings log does (14 §3). Mirrors clients/flutter/lib/sync/credentials_log.dart.

const ID = /^([a-z_]{1,32})\.[A-Za-z0-9_-]{1,64}$/u
/** Largest value, as sorted UTF-8 JSON (17 §3). */
export const CREDENTIAL_VALUE_MAX = 16 * 1024

export interface CredentialEntry {kind: string, generation: number, value?: Obj, deleted?: true}
/** What this device holds: credential id → its kind and value. */
export type LocalCredentials = Record<string, {kind: string, value: Obj}>
export interface CredentialBinding {
  read(): Promise<LocalCredentials>
  /** null removes. Values this device has no place for are ignored. */
  write(values: Record<string, {kind: string, value: Obj} | null>): Promise<void>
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

interface CredentialsState {credentials: Record<string, CredentialEntry>, base: Record<string, string>}

export class CredentialsModel implements LogModel {
  readonly #state: CredentialsState
  readonly #listeners = new Set<() => void>()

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
    return !(id in local) || canonCredential(local[id]!.value) !== base
  }

  async changes(): Promise<Obj[]> {
    const local = await this.binding.read(), ops: Obj[] = [], adopt: Record<string, {kind: string, value: Obj}> = {}
    const credentials = this.#state.credentials, base = this.#state.base
    for (const [id, {kind, value}] of Object.entries(local)) {
      if (credentialKind(id) !== kind || !object(value) || Buffer.byteLength(canonCredential(value)) > CREDENTIAL_VALUE_MAX) continue
      const now = canonCredential(value), entry = credentials[id]
      if (base[id] === now) continue
      // Never reconciled (a device that just joined): the Space's value wins over this device's own.
      if (base[id] === undefined && entry && !entry.deleted) {
        if (canonCredential(entry.value) === now) base[id] = now
        else adopt[id] = {kind, value: entry.value!}
        continue
      }
      const generation = (entry?.generation ?? 0) + 1
      ops.push({type: 'credential.set', credential: id, kind, generation, value: structuredClone(value)})
      credentials[id] = {kind, generation, value: structuredClone(value)}
      base[id] = now
    }
    for (const id of Object.keys(base)) {
      if (id in local) continue
      delete base[id]
      const entry = credentials[id]
      if (!entry || entry.deleted) continue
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
    await this.binding.write(out)
    const now = await this.binding.read()
    for (const [id, value] of Object.entries(out)) {
      if (value === null) {
        if (!(id in now)) delete this.#state.base[id]
      } else if (id in now && canonCredential(now[id]!.value) === canonCredential(value.value)) {
        this.#state.base[id] = canonCredential(value.value)
      }
    }
  }

  /** What the device should hold for a formal entry it has no unsent change for; undefined when it already does. */
  #wanted(local: LocalCredentials, id: string, entry: CredentialEntry): {kind: string, value: Obj} | null | undefined {
    if (this.#unsent(local, id)) return undefined
    if (entry.deleted) {
      // A removal reaches only a value this device reconciled; one it brought itself is sent next round.
      return id in local && this.#state.base[id] !== undefined ? null : undefined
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
      throw error
    }
    if (changed) for (const listener of this.#listeners) listener()
  }

  apply(ops: LoggedOp[]): Promise<void> {
    return this.#guard(async () => {
      const touched = new Set<string>(), credentials = this.#state.credentials
      for (const {op} of ops) {
        const id = op.credential as string
        if (!credentialWins(op.generation as number, credentials[id])) continue
        credentials[id] = op.type === 'credential.delete' ? {kind: op.kind, generation: op.generation, deleted: true}
          : {kind: op.kind, generation: op.generation, value: structuredClone(op.value)}
        touched.add(id)
      }
      if (touched.size === 0) return false
      await this.#reconcile(touched)
      return true
    })
  }

  async #reconcile(ids: Iterable<string>): Promise<void> {
    const local = await this.binding.read(), out: Record<string, {kind: string, value: Obj} | null> = {}
    for (const id of ids) {
      const entry = this.#state.credentials[id]
      if (!entry) continue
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
  claimTimeoutMs?: number
  valueTimeoutMs?: number
}

/** Decides, per refresh, whether this device refreshes a rotating token or waits for another one's (17 §4). */
export class CredentialRefresher {
  constructor(private readonly options: CredentialRefresherOptions) {}

  async decide(id: string): Promise<RefreshDecision> {
    const credentials = this.options.credentials(), work = this.options.work()
    const generationOf = (): number | null => {
      const entry = credentials?.entry(id)
      return entry && !entry.deleted ? entry.generation : null
    }
    const start = credentials && work ? generationOf() : null
    if (credentials === null || work === null || start === null) return 'refresh'
    const key = credentialKey(id, start)
    const began = Date.now()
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
      const deadline = lostAt !== null ? lostAt + (this.options.valueTimeoutMs ?? 30_000) : began + (this.options.claimTimeoutMs ?? 20_000)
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
