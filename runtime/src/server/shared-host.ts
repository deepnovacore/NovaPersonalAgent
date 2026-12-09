/**
 * Shared-root host: `nearside-server` running on the desktop's own data root. Only one runtime may own a root, and the
 * desktop has priority: while the desktop presence lock is held this supervisor stays on standby; once it is free a
 * runtime turn runs (in its own process, holding the turn lock until it exits); when the desktop comes back the turn
 * drains and exits, and the supervisor returns to standby. The supervisor never opens the data itself. Every lock is an
 * OS lock, released on process death, so there is no lease, heartbeat or IPC.
 */

/** Abort reason for a drain that hands the root back to the desktop (the host resumes such work on the other side). */
export const HANDOFF_STOP_REASON = 'handoff'

export interface SharedHostOptions {
  /** One runtime turn on the shared root; resolves when it has fully stopped (its ownership lock released). */
  readonly runOnce: (stop: AbortController) => Promise<number>
  readonly presenceHeld: () => boolean
  readonly stop: AbortController
  readonly onDiagnostic: (line: string) => void
  readonly pollMs?: number
  /** Backoff after a turn that failed by itself (configuration, a lost race for the ownership lock). */
  readonly failureBackoffMs?: readonly number[]
  readonly sleep?: (ms: number, signal: AbortSignal) => Promise<void>
  /** Told on every change between standby and running (the desktop's settings page shows the last run). */
  readonly onState?: (state: 'standby' | 'running') => void
}

const DEFAULT_BACKOFF = [2_000, 5_000, 15_000, 30_000, 60_000] as const

export function abortableSleep(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise(resolve => {
    if (signal.aborted) { resolve(); return }
    const done = (): void => { clearTimeout(timer); signal.removeEventListener('abort', done); resolve() }
    const timer = setTimeout(done, ms)
    signal.addEventListener('abort', done, {once: true})
  })
}

export async function runSharedHost(options: SharedHostOptions): Promise<0> {
  const {stop, onDiagnostic} = options
  const pollMs = options.pollMs ?? 2_000
  const backoff = options.failureBackoffMs ?? DEFAULT_BACKOFF
  const sleep = options.sleep ?? abortableSleep
  let failures = 0
  let state: 'standby' | 'running' | undefined
  const announce = (next: 'standby' | 'running'): void => {
    if (state !== next) { onDiagnostic(`[shared-host] ${next}`); try { options.onState?.(next) } catch { /* best effort */ } }
    state = next
  }
  while (!stop.signal.aborted) {
    if (options.presenceHeld()) {
      announce('standby')
      failures = 0
      await sleep(pollMs, stop.signal)
      continue
    }
    announce('running')
    const turn = new AbortController()
    const forward = (): void => turn.abort(stop.signal.reason)
    stop.signal.addEventListener('abort', forward, {once: true})
    const monitor = setInterval(() => {
      if (!turn.signal.aborted && options.presenceHeld()) {
        onDiagnostic('[shared-host] desktop is back; handing over')
        turn.abort(HANDOFF_STOP_REASON)
      }
    }, pollMs)
    let code: number
    try { code = await options.runOnce(turn) } catch { code = 2 } finally {
      clearInterval(monitor)
      stop.signal.removeEventListener('abort', forward)
    }
    if (stop.signal.aborted) break
    if (turn.signal.reason === HANDOFF_STOP_REASON) { failures = 0; continue }
    if (code === 0) {
      // Stepped aside by itself (the desktop took the root between the probe and the turn lock).
      failures = 0
      await sleep(pollMs, stop.signal)
      continue
    }
    const delay = backoff[Math.min(failures, backoff.length - 1)]!
    failures++
    onDiagnostic(`[shared-host] runtime stopped (exit ${code}); retrying in ${Math.round(delay / 1000)}s`)
    state = undefined
    await sleep(delay, stop.signal)
  }
  return 0
}
