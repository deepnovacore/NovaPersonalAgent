// 15 §3.2–3.3 (T7): which device runs one slot of a synced scheduled task. Every device asks the same question of
// the same facts; the `work` log's first `schedule.claim` then picks one winner among those that answered `claim`.
// Mirrors clients/flutter/lib/sync/schedule_plan.dart; shared vectors in tests/fixtures/schedules/v1/plan.json.

/** A slot is still run this long after its time (the desktop's existing rule, `SCHEDULE_CATCHUP_MS`). */
export const CATCHUP_MS = 2 * 60 * 60 * 1000
/** T7: a slot nobody claimed this long after its time may be taken over, if the owner was not seen for as long. */
export const TAKEOVER_MS = 30 * 60 * 1000

export interface PlanInput {
  /** `auto` (the background owner, 15 §3.1) or the one device that must run it (it needs that device). */
  executor: string
  enabled: boolean
  /** The slot's time and now, epoch milliseconds. */
  slot: number
  now: number
  self: string
  /** This device is a phone: it runs only while the app is open (15 §3.3). */
  phone: boolean
  foreground: boolean
  /** Current members; a pinned executor that left makes the task `auto`. */
  members: readonly string[]
  /** The owner of background work `all` as last decided with fresh hub data (S7); null when unknown. */
  owner: string | null
  /** When the hub last saw the owner, epoch milliseconds; null when never. */
  ownerSeen: number | null
  /** Whether the slot's key already has a claim (any device's, read back). */
  claimed: boolean
  /**
   * Whether this device can read what the task reads: false only for a task that reads connected messages (`knowledge`)
   * on a device that neither holds them nor reaches one that does (board connector-read-1211). Absent counts as true.
   */
  reads?: boolean
}

/**
 * `claim`: write `schedule.claim` now and run once it reads back `won`. `wait`: ask again later. `skip`: not this
 * device's, or already claimed. `missed`: unclaimed past the catch-up window.
 */
export type PlanDecision = 'claim' | 'wait' | 'skip' | 'missed'

export function planSlot(i: PlanInput): PlanDecision {
  if (!i.enabled || i.claimed) return 'skip'
  if (i.now < i.slot) return 'wait'
  if (i.now > i.slot + CATCHUP_MS) return 'missed'
  // A phone runs only in the foreground: the user opening the app is when it catches up.
  const run = (): PlanDecision => i.phone && !i.foreground ? 'wait' : 'claim'
  const pinned = i.executor !== 'auto' && i.members.includes(i.executor)
  if (pinned) return i.executor === i.self ? run() : 'skip'
  // Not where its messages can be read: wait for a device that can, rather than run without them.
  if (i.reads === false) return 'wait'
  if (i.owner === i.self) return run()
  // T7: per-slot takeover once the slot waited 30 minutes and the owner has not been seen for 30 minutes.
  const ownerAway = i.owner === null || !i.members.includes(i.owner) || i.ownerSeen === null || i.now - i.ownerSeen > TAKEOVER_MS
  return i.now >= i.slot + TAKEOVER_MS && ownerAway ? run() : 'wait'
}
