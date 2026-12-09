import {randomUUID} from 'node:crypto'
import type {Obj} from '../ledger-v2/op-log.js'
import {credentialKind, type LocalCredentials} from '../ledger-v2/credentials-log.js'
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
    read: async (): Promise<LocalCredentials> => structuredClone(this.#local ?? {}),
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

/** The sealing key main passes at spawn (17 §5), or undefined when it gave none. */
export function credentialsKeyFromEnvironment(environment: NodeJS.ProcessEnv): Buffer | undefined {
  const text = environment[CREDENTIALS_KEY_ENV]
  if (!text) return undefined
  const key = Buffer.from(text, 'base64')
  return key.length === 32 ? key : undefined
}
