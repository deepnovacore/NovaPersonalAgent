import {asPromise} from '../core/guards.js'
import {randomUUID} from 'node:crypto'
import type {Obj} from '../ledger-v2/op-log.js'
import {credentialKind, type CredentialBinding, type LocalCredentials} from '../ledger-v2/credentials-log.js'
import type {SpaceCredentials} from '../personal-agent/space-logs.js'

// 17 §5 on the desktop: the main process owns the settings file and the ChatGPT accounts, so the credentials log's
// binding is a cache main fills over the control channel (`space.credentials.local`) and writes it asks main to
// make (`nova.space.credentials.write`, acknowledged by the next `space.credentials.local` carrying its id).

export const CREDENTIALS_LOCAL_METHOD = 'space.credentials.local'
export const CREDENTIALS_CLAIM_METHOD = 'space.credentials.claim'
export const CREDENTIALS_KEY_ENV = 'NOVA_SPACE_CREDENTIALS_KEY'
const WRITE_TIMEOUT_MS = 15_000

const object = (v: unknown): v is Obj => v !== null && typeof v === 'object' && !Array.isArray(v)
/** Main's values in log form; anything malformed is left out rather than read as removed. */
function localValues(v: unknown): LocalCredentials | null {
  if (!object(v)) return null
  const out: LocalCredentials = {}
  for (const [id, entry] of Object.entries(v)) {
    if (object(entry) && typeof entry.kind === 'string' && credentialKind(id) === entry.kind && object(entry.value)) out[id] = {kind: entry.kind, value: entry.value}
  }
  return out
}

export class DesktopCredentialBridge implements SpaceCredentials {
  #local: LocalCredentials | null = null
  #unmanaged: ReadonlySet<string> = new Set()
  readonly #listeners = new Set<() => void>()
  readonly #acks = new Map<string, (failed: boolean) => void>()

  constructor(readonly key: Buffer, private readonly post: (message: unknown) => void) {}

  readonly binding = {
    read: (): Promise<LocalCredentials> => asPromise(() => structuredClone(this.#local ?? {})),
    write: (values: Record<string, {kind: string, value: Obj} | null>): Promise<void> => new Promise((resolve, reject) => {
      const id = randomUUID()
      const timer = setTimeout(() => {
        this.#acks.delete(id)
        // The model rolls back and applies the same ops again next round.
        reject(Error('credentials_write_timeout'))
      }, WRITE_TIMEOUT_MS)
      timer.unref()
      this.#acks.set(id, failed => {
        clearTimeout(timer)
        // Failed partway: the values just received say what was stored.
        if (failed) reject(Error('credentials_write_failed'))
        else resolve()
      })
      this.post({type: 'nova.space.credentials.write', id, values})
    }),
    unmanaged: (): ReadonlySet<string> => this.#unmanaged,
  }

  ready(): boolean { return this.#local !== null }

  subscribe(listener: () => void): () => void {
    this.#listeners.add(listener)
    return () => this.#listeners.delete(listener)
  }

  /** `space.credentials.local {values, unmanaged?, ack? | failed?}` from main: `failed` answers a write that did not complete. */
  receive(params: unknown): {ok: true} {
    const p = object(params) ? params : {}
    const values = localValues(p.values)
    if (values === null) throw Error('invalid_credentials')
    this.#local = values
    this.#unmanaged = new Set(Array.isArray(p.unmanaged) ? p.unmanaged.filter((id): id is string => credentialKind(id) !== null) : [])
    const answered = typeof p.ack === 'string' ? p.ack : typeof p.failed === 'string' ? p.failed : undefined
    const ack = answered !== undefined ? this.#acks.get(answered) : undefined
    if (ack) {
      this.#acks.delete(answered!)
      ack(answered === p.failed)
    } else {
      // A change of main's own (a key saved, a token refreshed): the next round sends it.
      for (const listener of this.#listeners) listener()
    }
    return {ok: true}
  }
}

let bridge: SpaceCredentials | undefined
/**
 * Set once by the desktop entry when main handed over a key (or by a shared-root `nearside-server` turn from the
 * desktop's handoff); read by the assembly that opens the Space's logs.
 */
export function installDesktopCredentials(value: SpaceCredentials): void { bridge = value }
export function desktopCredentials(): SpaceCredentials | undefined { return bridge }

/**
 * One credential this runtime keeps itself instead of main (the phone's Feishu login, docs/specs/space-source-sync.md
 * Phase 2). `stored()` is what the log reconciles; its absence is never sent as a removal (`retained`).
 */
export interface CredentialSlot {
  kind: string
  stored(): Obj | null
  write(value: Obj | null): void | Promise<void>
  subscribe(listener: () => void): () => void
}

const slots = new Map<string, CredentialSlot>()
/** Set by the composition before the assembly opens the Space's logs. */
export function installCredentialSlot(id: string, slot: CredentialSlot): void {
  if (credentialKind(id) !== slot.kind) throw Error('invalid_credential_slot')
  slots.set(id, slot)
}
export function credentialSlots(): ReadonlyMap<string, CredentialSlot> { return slots }

/** Main's bridge with `owned` routed by id: main never sees a slot's id, and a slot's value never reaches main. */
export function composeCredentials(bridge: SpaceCredentials, owned: ReadonlyMap<string, CredentialSlot>): SpaceCredentials {
  if (owned.size === 0) return bridge
  const ids: ReadonlySet<string> = new Set(owned.keys())
  const binding: CredentialBinding = {
    read: async () => {
      const values: LocalCredentials = Object.fromEntries(Object.entries(await bridge.binding.read()).filter(([id]) => !ids.has(id)))
      for (const [id, slot] of owned) {
        const value = slot.stored()
        if (value !== null) values[id] = {kind: slot.kind, value: structuredClone(value)}
      }
      return values
    },
    write: async values => {
      const main: Record<string, {kind: string, value: Obj} | null> = {}
      for (const [id, value] of Object.entries(values)) {
        const slot = owned.get(id)
        if (slot === undefined) main[id] = value
        else await slot.write(value === null ? null : value.value)
      }
      if (Object.keys(main).length > 0) await bridge.binding.write(main)
    },
    unmanaged: () => new Set([...bridge.binding.unmanaged?.() ?? []].filter(id => !ids.has(id))),
    retained: () => ids,
  }
  return {
    key: bridge.key,
    binding,
    ready: () => bridge.ready(),
    subscribe: listener => {
      const off = [bridge.subscribe(listener), ...[...owned.values()].map(slot => slot.subscribe(listener))]
      return () => { for (const f of off) f() }
    },
  }
}

/** The sealing key main passes at spawn (17 §5), or undefined when it gave none. */
export function credentialsKeyFromEnvironment(environment: NodeJS.ProcessEnv): Buffer | undefined {
  const text = environment[CREDENTIALS_KEY_ENV]
  if (!text) return undefined
  const key = Buffer.from(text, 'base64')
  return key.length === 32 ? key : undefined
}
