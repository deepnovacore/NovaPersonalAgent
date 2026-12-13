import {randomUUID} from 'node:crypto'
import {mkdirSync, readFileSync, renameSync, rmSync, writeFileSync} from 'node:fs'
import {join} from 'node:path'
import {canonCredential, connectorId} from '../../ledger-v2/credentials-log.js'
import type {Obj} from '../../ledger-v2/op-log.js'
import {openCredentialsFile, sealCredentialsFile} from '../../personal-agent/space-logs.js'
import {FEISHU_CHATS_KEY as FEISHU_CHATS_SETTING} from '../../personal-agent/settings-sync.js'

// docs/specs/space-source-sync.md Phase 2: the phone's Feishu login, carried by the Space's `credentials` log, lets the
// computer that owns background work pull the chats itself. The value is the phone's (`clients/flutter/lib/sync/
// phone_credentials.dart`); this desktop keeps it sealed beside the connector's own state.

export const FEISHU_CREDENTIAL_ID = connectorId('feishu')

export interface FeishuSyncedValue {
  brand: 'feishu' | 'lark'
  app_id: string
  app_secret: string
  open_id: string
  tenant_key?: string
  name?: string
  access_token: string
  /** Epoch ms. */
  expires_at: number
  refresh_token: string
  /** Epoch ms. */
  refresh_expires_at: number
  scopes: string[]
}
/**
 * The phone's chat choice. `all_accessible` (default false) means every chat the login can read, `chats` being those
 * found so far: whichever device pulls also takes up chats joined later, except the `excluded` ones the user removed
 * or paused.
 */
export interface FeishuSyncedChats {chats: string[], all_history: boolean, all_accessible: boolean, excluded: string[]}

const text = (v: unknown, max = 4096): v is string => typeof v === 'string' && v.length > 0 && v.length <= max && !/[\0\r\n]/u.test(v)
const epoch = (v: unknown): v is number => Number.isSafeInteger(v) && (v as number) > 0

/** The value as the phone writes it, or null for anything else. */
export function feishuSyncedValue(v: unknown): FeishuSyncedValue | null {
  if (v === null || typeof v !== 'object' || Array.isArray(v)) return null
  const o = v as Record<string, unknown>
  if (o.brand !== 'feishu' && o.brand !== 'lark') return null
  if (typeof o.app_id !== 'string' || !/^cli_[A-Za-z0-9_-]{1,196}$/u.test(o.app_id)) return null
  // Feishu user tokens are long JWTs (about 8 KB each).
  if (!text(o.app_secret) || !text(o.access_token, 16384) || !text(o.refresh_token, 16384)) return null
  if (typeof o.open_id !== 'string' || !/^ou_[A-Za-z0-9_-]{1,128}$/u.test(o.open_id)) return null
  if (o.tenant_key !== undefined && o.tenant_key !== null && !text(o.tenant_key, 256)) return null
  if (o.name !== undefined && o.name !== null && typeof o.name !== 'string') return null
  if (!epoch(o.expires_at) || !epoch(o.refresh_expires_at)) return null
  if (!Array.isArray(o.scopes) || !o.scopes.every(s => text(s, 256))) return null
  return o as unknown as FeishuSyncedValue
}

export function feishuSyncedChats(v: unknown): FeishuSyncedChats | null {
  if (v === null || typeof v !== 'object' || Array.isArray(v)) return null
  const o = v as Record<string, unknown>
  if (!Array.isArray(o.chats) || o.chats.length > 1000 || !o.chats.every(id => typeof id === 'string' && /^oc_[A-Za-z0-9_-]{1,128}$/u.test(id))) return null
  if (typeof o.all_history !== 'boolean') return null
  if (o.all_accessible !== undefined && typeof o.all_accessible !== 'boolean') return null
  const excluded = o.excluded ?? []
  if (!Array.isArray(excluded) || excluded.length > 1000 || !excluded.every(id => typeof id === 'string' && /^oc_[A-Za-z0-9_-]{1,128}$/u.test(id))) return null
  return {chats: [...new Set(o.chats as string[])], all_history: o.all_history, all_accessible: o.all_accessible === true, excluded: [...new Set(excluded as string[])]}
}

function writeAtomic(path: string, contents: string): void {
  const temporary = `${path}.${randomUUID()}.tmp`
  writeFileSync(temporary, contents, {mode: 0o600})
  renameSync(temporary, path)
}

interface Stored {value: FeishuSyncedValue, rejected?: true}

/**
 * The synced login in `<host.path>.feishu/synced-credential.json`, sealed with the credentials key. A rejection by
 * Feishu keeps the value (marked) instead of removing it: an absent value would read as a removal and the next round
 * would delete the phone's login too. A file that does not open reads as no credential.
 */
export class FeishuSyncedCredential {
  readonly kind = 'connector'
  readonly path: string
  readonly #listeners = new Set<() => void>()
  constructor(readonly directory: string, private readonly key: Buffer) {
    this.path = join(directory, 'synced-credential.json')
  }

  #load(): Stored | null {
    try {
      const stored = JSON.parse(openCredentialsFile(this.key, readFileSync(this.path, 'utf8'))) as Stored
      const value = feishuSyncedValue(stored?.value)
      return value === null ? null : {value, ...(stored.rejected === true ? {rejected: true as const} : {})}
    } catch {
      return null
    }
  }

  /** The value held here, rejected or not: what the credentials log reconciles. */
  stored(): Obj | null { return (this.#load()?.value as Obj | undefined) ?? null }
  /** The value the connector may use: held and not rejected by Feishu. */
  value(): FeishuSyncedValue | null {
    const stored = this.#load()
    return stored === null || stored.rejected ? null : stored.value
  }
  get rejected(): boolean { return this.#load()?.rejected === true }

  /** From the Space (or a refresh here). The same value as a rejected one stays rejected; null removes it. */
  write(value: Obj | null): void {
    if (value === null) {
      rmSync(this.path, {force: true})
      this.#changed()
      return
    }
    const next = feishuSyncedValue(value)
    if (next === null) return
    const current = this.#load()
    if (current !== null && canonCredential(current.value) === canonCredential(next)) return
    mkdirSync(this.directory, {recursive: true, mode: 0o700})
    writeAtomic(this.path, sealCredentialsFile(this.key, JSON.stringify({value: next})))
    this.#changed()
  }

  /** Feishu refused `value`: the connector stops using it. Listeners are not told (nothing to send, nothing to adopt). */
  reject(value: FeishuSyncedValue): void {
    const current = this.#load()
    if (current === null || current.rejected || current.value.access_token !== value.access_token) return
    writeAtomic(this.path, sealCredentialsFile(this.key, JSON.stringify({value: current.value, rejected: true})))
  }

  subscribe(listener: () => void): () => void {
    this.#listeners.add(listener)
    return () => this.#listeners.delete(listener)
  }

  #changed(): void {
    for (const listener of this.#listeners) {
      try { listener() } catch { /* A listener's failure is its own. */ }
    }
  }
}

/** The phone's chat choice (`feishu.chats`), kept here so a restart has it before the settings log is read. */
export class FeishuSyncedChatsSetting {
  readonly path: string
  readonly keys: ReadonlySet<string> = new Set([FEISHU_CHATS_SETTING])
  readonly #listeners = new Set<() => void>()
  constructor(readonly directory: string) {
    this.path = join(directory, 'synced-chats.json')
  }

  value(): FeishuSyncedChats | null {
    try { return feishuSyncedChats(JSON.parse(readFileSync(this.path, 'utf8'))) } catch { return null }
  }

  read(): Record<string, unknown> {
    const value = this.value()
    return value === null ? {} : {[FEISHU_CHATS_SETTING]: value}
  }

  async write(values: Record<string, unknown>): Promise<void> {
    if (!(FEISHU_CHATS_SETTING in values)) return
    const value = values[FEISHU_CHATS_SETTING]
    if (value === null || value === undefined) rmSync(this.path, {force: true})
    else {
      const next = feishuSyncedChats(value)
      if (next === null) return
      mkdirSync(this.directory, {recursive: true, mode: 0o700})
      writeAtomic(this.path, JSON.stringify(next))
    }
    for (const listener of this.#listeners) {
      try { listener() } catch { /* A listener's failure is its own. */ }
    }
  }

  subscribe(listener: () => void): () => void {
    this.#listeners.add(listener)
    return () => this.#listeners.delete(listener)
  }
}
