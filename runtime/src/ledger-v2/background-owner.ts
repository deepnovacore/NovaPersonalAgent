import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {writeFileAtomic} from './space-ledger.js'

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
export function backgroundOwner(input: {members: Iterable<string>, seen: ReadonlyMap<string, SeenDevice>, preference: string, now: number, work: BackgroundWork, extractionOff?: ReadonlySet<string>}): string | null {
  const limit = takeoverAfter(input.work)
  // A device without memory models cannot extract: it never owns extraction, even when chosen (`device.<id>` says so).
  const list = [...input.members].filter(d => input.work !== 'extraction' || !input.extractionOff?.has(d))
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

/** D14: this device's own choice to update the Timeline and profile while another device owns that work. Device-local:
 * the file sits beside the owner decision and never enters the Space log. */
export const RUN_HERE_FILE = 'run-here.json'

export function runsHere(directory: string | null): boolean {
  if (directory === null) return false
  try {
    return (JSON.parse(readFileSync(join(directory, RUN_HERE_FILE), 'utf8')) as {on?: unknown}).on === true
  } catch {
    return false
  }
}

/** Whether the Timeline and profile may call the model on this desktop: the owner decision, or the user's choice. */
export const timelineProfileAllows = (directory: string | null): boolean =>
  backgroundAllows(directory, 'all') || runsHere(directory)
/**
 * The owner of `all` and each member's last contact with the hub (this device's clock) from the last decision in
 * `directory`; null when there is none or it is older than OFFLINE_GRACE (a device that cannot reach the hub claims
 * nothing, D13).
 */
/** Whether the last owner decision found other members (any age): a synced Space even before its logs are read. */
/** Whether the Space was last seen shared. Only a missing file means alone; one that does not read counts as shared. */
export function cachedShared(directory: string): boolean {
  try {
    return (JSON.parse(readFileSync(join(directory, OWNER_FILE), 'utf8')) as Record<string, unknown>).sole === false
  } catch (error) {
    return (error as NodeJS.ErrnoException).code !== 'ENOENT'
  }
}

export function cachedPresence(directory: string, now = Date.now()): {owner: string | null, seen: Record<string, number>} | null {
  try {
    const v = JSON.parse(readFileSync(join(directory, OWNER_FILE), 'utf8')) as Record<string, unknown>
    const age = typeof v.at === 'number' ? now - v.at : -1
    if (age < 0 || age > OFFLINE_GRACE) return null
    const seen: Record<string, number> = {}
    if (v.seen !== null && typeof v.seen === 'object') for (const [d, at] of Object.entries(v.seen)) if (typeof at === 'number') seen[d] = at
    return {owner: typeof v.owner === 'string' ? v.owner : null, seen}
  } catch {
    return null
  }
}

/** Where a desktop keeps the Space's owner choices (the `background.owner*` settings). */
export const OWNER_PREFERENCE_FILE = 'owner-preference.json'

/** The S7 owner choices as kept in the Space directory: `preference` for everything but memory extraction,
 * `extraction` for that alone; `auto` when unset. */
export interface OwnerPreferences {all: string, extraction: string}
export function readOwnerPreferences(directory: string): OwnerPreferences {
  try {
    const v = JSON.parse(readFileSync(join(directory, OWNER_PREFERENCE_FILE), 'utf8')) as {preference?: unknown, extraction?: unknown}
    return {all: typeof v.preference === 'string' ? v.preference : 'auto', extraction: typeof v.extraction === 'string' ? v.extraction : 'auto'}
  } catch {
    return {all: 'auto', extraction: 'auto'}
  }
}
export function writeOwnerPreferences(directory: string, owners: OwnerPreferences): void {
  writeFileAtomic(join(directory, OWNER_PREFERENCE_FILE), JSON.stringify({preference: owners.all, extraction: owners.extraction}))
}

