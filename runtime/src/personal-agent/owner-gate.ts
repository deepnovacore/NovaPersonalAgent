import type {DeviceInfo} from './settings-sync.js'

/**
 * D14: what the Timeline and profile pages say on a desktop that does not own background work. Null on the owner, in a
 * local-only Space and for a sole member: those show nothing.
 */
export interface OwnerGateView {readonly owner_name: string | null; readonly run_here: boolean}

export interface OwnerGatePort {
  view(): OwnerGateView | null
  /** This device only: the choice never enters the Space log. */
  setRunHere(on: boolean): Promise<void>
}

/** Reads the view from the memory worker's Space status (`space.action` status). */
export function ownerGateView(status: Readonly<Record<string, unknown>>, names: Readonly<Record<string, DeviceInfo>>): OwnerGateView | null {
  if (status.mode !== 'synced' || typeof status.device !== 'string') return null
  if (!Array.isArray(status.members) || status.members.length <= 1) return null
  const owner = (status.owner as {all?: unknown} | undefined)?.all
  if (owner === status.device) return null
  return {owner_name: typeof owner === 'string' ? names[owner]?.name ?? null : null, run_here: status.runHere === true}
}

const STALE_MS = 60_000

/**
 * The view cached for synchronous snapshots. Reading a stale view starts one refresh in the background; `changed` runs
 * only when the answer actually moved, so a refresh never loops through the snapshot that asked for it.
 */
export class OwnerGateCache implements OwnerGatePort {
  #view: OwnerGateView | null = null
  #at = Number.NEGATIVE_INFINITY
  #inflight: Promise<void> | undefined

  constructor(
    private readonly space: (input: Readonly<Record<string, unknown>>) => Promise<Record<string, unknown>>,
    private readonly names: () => Readonly<Record<string, DeviceInfo>>,
    private readonly changed: () => void,
    private readonly now: () => number = Date.now,
  ) {}

  view(): OwnerGateView | null {
    if (this.now() - this.#at >= STALE_MS) void this.refresh()
    return this.#view
  }

  refresh(): Promise<void> {
    return this.#inflight ??= (async () => {
      try {
        this.#apply(await this.space({action: 'status'}))
      } catch {
        // The Space is unreachable for now: keep the last answer and try again when it goes stale.
      } finally {
        this.#at = this.now()
        this.#inflight = undefined
      }
    })()
  }

  async setRunHere(on: boolean): Promise<void> {
    const result = await this.space({action: 'run_here', on})
    if (typeof result.error === 'string') throw new Error(result.error)
    this.#at = this.now()
    this.#apply(result)
  }

  #apply(status: Readonly<Record<string, unknown>>): void {
    if (typeof status.error === 'string') return
    const next = ownerGateView(status, this.names())
    if (JSON.stringify(next) === JSON.stringify(this.#view)) return
    this.#view = next
    this.changed()
  }
}
