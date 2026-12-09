/**
 * Builds interrupted by a desktop <-> nearside-server handoff (one runtime drains so the other can own the shared data
 * root) are resumed by the side that takes over, instead of waiting for a click. A crash, a manual stop or an ordinary
 * restart is not a handoff and keeps the usual "resume" pause. The record lives next to the personal state, so either
 * side reads what the other wrote.
 */
import {randomBytes} from 'node:crypto'
import {chmodSync, readFileSync, renameSync, unlinkSync, writeFileSync} from 'node:fs'

let probe: (() => boolean) | undefined
let side: 'desktop' | 'background' = 'desktop'
/** Which side this process is: a Build it resumes says where the work went on ("由后台接着做" / "从后台接着做"). */
export function setHandoffSide(value: 'desktop' | 'background'): void { side = value }
export function handoffSide(): 'desktop' | 'background' { return side }
/** The entry decides what a stop means: the turn process asks the presence lock, the desktop entry asks main. */
export function setHandoffProbe(value: (() => boolean) | undefined): void { probe = value }
export function handoffArmed(): boolean {
  try { return probe?.() === true } catch { return false }
}

/** More interruptions than this inside the window and the Build waits for the user instead (a desktop opened and closed over and over). */
export const MAX_HANDOFF_RESUMES = 3
export const HANDOFF_RESUME_WINDOW_MS = 10 * 60_000

export interface HandoffBuild {readonly id: string; readonly generation: number}
export interface HandoffMarker {readonly generation: number; readonly side: 'desktop' | 'background'; readonly at: string}
export interface HandoffRecord {
  readonly pending: readonly HandoffBuild[]
  /** Interruption times per Build id, pruned to the window. */
  readonly history: Readonly<Record<string, readonly number[]>>
  /**
   * Where the other side took over each Build, for the conversation's divider. Kept here, not in the personal state, so
   * an older runtime sharing the root (or a rollback) still reads that state.
   */
  readonly markers?: Readonly<Record<string, HandoffMarker>>
}

const EMPTY: HandoffRecord = {pending: [], history: {}}

export function readHandoffRecord(path: string): HandoffRecord {
  try {
    const value = JSON.parse(readFileSync(path, 'utf8')) as {pending?: unknown, history?: unknown, markers?: unknown}
    const pending = Array.isArray(value.pending) ? (value.pending as unknown[]).filter((item): item is HandoffBuild => {
      const candidate = item as Partial<HandoffBuild> | null
      return typeof candidate?.id === 'string' && Number.isInteger(candidate.generation)
    }) : []
    const history: Record<string, number[]> = {}
    if (value.history && typeof value.history === 'object') {
      for (const [id, times] of Object.entries(value.history as Record<string, unknown>)) {
        if (Array.isArray(times)) history[id] = (times as unknown[]).filter((time): time is number => typeof time === 'number' && Number.isFinite(time))
      }
    }
    const markers: Record<string, HandoffMarker> = {}
    if (value.markers && typeof value.markers === 'object') {
      for (const [id, marker] of Object.entries(value.markers as Record<string, unknown>)) {
        const m = marker as Partial<HandoffMarker> | null
        if (Number.isInteger(m?.generation) && (m?.side === 'desktop' || m?.side === 'background') && typeof m.at === 'string') markers[id] = {generation: m.generation!, side: m.side, at: m.at}
      }
    }
    return {pending, history, ...(Object.keys(markers).length > 0 ? {markers} : {})}
  } catch { return EMPTY }
}

export function writeHandoffRecord(path: string, record: HandoffRecord): void {
  const temporary = `${path}.${randomBytes(6).toString('hex')}.tmp`
  try {
    writeFileSync(temporary, JSON.stringify(record), {mode: 0o600, flag: 'wx'})
    chmodSync(temporary, 0o600)
    renameSync(temporary, path)
  } catch (error) {
    try { unlinkSync(temporary) } catch { /* nothing written */ }
    throw error
  }
}

function prune(history: HandoffRecord['history'], now: number): Record<string, number[]> {
  const out: Record<string, number[]> = {}
  for (const [id, times] of Object.entries(history)) {
    const recent = times.filter(time => now - time < HANDOFF_RESUME_WINDOW_MS)
    if (recent.length > 0) out[id] = recent
  }
  return out
}

/** The draining side: these Builds were running when the handoff stopped them. */
export function recordInterrupted(record: HandoffRecord, builds: readonly HandoffBuild[], now: number): HandoffRecord {
  const history = prune(record.history, now)
  for (const build of builds) history[build.id] = [...(history[build.id] ?? []), now]
  const pending = [...record.pending.filter(item => !builds.some(build => build.id === item.id)), ...builds]
  return {pending, history, ...(record.markers ? {markers: record.markers} : {})}
}

/** Builds taken for resuming but never started go back as they were: not one more interruption. */
export function requeueUnstarted(record: HandoffRecord, builds: readonly HandoffBuild[]): HandoffRecord {
  const pending = [...record.pending.filter(item => !builds.some(build => build.id === item.id)), ...builds]
  return {...record, pending}
}

/** The side taking over: which pending Builds to resume, and which stay paused because they keep being interrupted. */
export function takeResumable(record: HandoffRecord, now: number): {resume: HandoffBuild[]; held: HandoffBuild[]; next: HandoffRecord} {
  const history = prune(record.history, now)
  const resume: HandoffBuild[] = [], held: HandoffBuild[] = []
  for (const build of record.pending) ((history[build.id]?.length ?? 0) > MAX_HANDOFF_RESUMES ? held : resume).push(build)
  return {resume, held, next: {pending: [], history, ...(record.markers ? {markers: record.markers} : {})}}
}
