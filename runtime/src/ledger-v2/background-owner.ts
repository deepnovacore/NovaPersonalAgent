import {readFileSync} from 'node:fs'
import {join} from 'node:path'

// S7 (D13, D26): which device of a synced Space does background work, mirroring
// clients/flutter/lib/sync/background_owner.dart. Memory extraction moves after the owner has been away about half an
// hour; everything else (diary, schedules, news, profile) only after about two days. "auto" prefers a desktop. Only a
// device that has just heard from the hub decides anything new: an offline device never takes work over.

export type BackgroundWork = 'extraction' | 'all'
export const BACKGROUND_WORKS: readonly BackgroundWork[] = ['extraction', 'all']
export interface SeenDevice {at: number, kind: string | null}

const EXTRACTION_TAKEOVER = 30 * 60_000
const FULL_TAKEOVER = 2 * 24 * 60 * 60_000

export const takeoverAfter = (work: BackgroundWork): number => work === 'extraction' ? EXTRACTION_TAKEOVER : FULL_TAKEOVER

/** How long an owner that cannot reach the hub keeps working: the shortest takeover, so a device taking over and a
 * returning one overlap at most this long. */
export const OFFLINE_GRACE = EXTRACTION_TAKEOVER

/** The owner of `work` among `members`, from when each was last seen by the hub; null when nobody qualifies. */
export function backgroundOwner(input: {members: Iterable<string>, seen: ReadonlyMap<string, SeenDevice>, preference: string, now: number, work: BackgroundWork}): string | null {
  const limit = takeoverAfter(input.work)
  const list = [...input.members]
  const fresh = (d: string): boolean => {
    const s = input.seen.get(d)
    return s !== undefined && input.now - s.at <= limit
  }
  if (list.includes(input.preference) && fresh(input.preference)) return input.preference
  // Every device computes the same answer from the same hub data: the lowest id among recently seen desktops, else
  // among the rest. Plain code-unit order, as Dart's String.compareTo.
  const candidates = list.filter(fresh).sort((a, b) => a < b ? -1 : a > b ? 1 : 0)
  if (candidates.length === 0) return null
  return candidates.find(d => input.seen.get(d)?.kind === 'desktop') ?? candidates[0]!
}

export const OWNER_FILE = 'sync-owner.json'

/**
 * The last decision written in `directory` (a Space's sync directory), for code that opens no hub link. Null when the
 * Space has never synced (no file: everything allowed). A sole member keeps everything; otherwise a decision lasts
 * OFFLINE_GRACE. Unreadable means a synced Space errs on not doing the work.
 */
export function cachedOwns(directory: string, work: BackgroundWork, now = Date.now()): boolean | null {
  let raw: string
  try {
    raw = readFileSync(join(directory, OWNER_FILE), 'utf8')
  } catch (error) {
    return (error as NodeJS.ErrnoException).code === 'ENOENT' ? null : false
  }
  try {
    const v = JSON.parse(raw) as Record<string, unknown>
    if (v[work] !== true) return false
    if (v.sole === true) return true
    if (typeof v.at !== 'number') return false
    // A decision dated in the future means the clock went back: it no longer says how old it is.
    const age = now - v.at
    return age >= 0 && age <= OFFLINE_GRACE
  } catch {
    return false
  }
}

/** Whether this desktop may start `work` now: a local-only Space always may. */
export const backgroundAllows = (directory: string | null, work: BackgroundWork): boolean =>
  directory === null || (cachedOwns(directory, work) ?? true)
