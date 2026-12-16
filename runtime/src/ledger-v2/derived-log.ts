import {asPromise} from '../core/guards.js'
import {z} from 'zod'
import type {LogModel, LoggedOp, Obj} from './op-log.js'
import {derivedCardSchema, derivedProfileSchema, derivedRefsSchema, derivedVersion, type DerivedResults} from '../personal-agent/derived-results.js'
import {timelineOpeningSchema} from '../personal-agent/display-contract.js'

// docs/specs/space-source-sync.md Phase 3: the `derived` log. The device that updates the Timeline and profile publishes
// them here, one card per op, as display text and cited ids only (D13); phones render them read only
// (clients/flutter/lib/sync/derived_log.dart). An op whose `publisher` is not its author is dropped.

const publisher = z.string().min(1).max(200)
const cardId = z.string().min(1).max(128)
export const derivedCardSetSchema = z.object({type: z.literal('derived.card.set'), publisher, card_id: cardId, version: z.string().min(1).max(64), card: derivedCardSchema,
  refs: derivedRefsSchema, feishu_refs: derivedRefsSchema, foreign_refs: z.number().int().nonnegative()})
export const derivedCardDeleteSchema = z.object({type: z.literal('derived.card.delete'), publisher, card_id: cardId})
export const derivedTimelineSetSchema = z.object({type: z.literal('derived.timeline.set'), publisher, generation: z.number().int().positive(),
  local_date: z.iso.date(), opening: timelineOpeningSchema.optional(), card_ids: z.array(cardId).max(2000)})
export const derivedProfileSetSchema = z.object({type: z.literal('derived.profile.set'), publisher, generation: z.number().int().positive(), profile: derivedProfileSchema})
/** The publisher's profile is now empty (the user cleared it): phones drop the copy they show. */
export const derivedProfileClearSchema = z.object({type: z.literal('derived.profile.clear'), publisher, generation: z.number().int().positive()})
export const derivedOpSchema = z.discriminatedUnion('type', [derivedCardSetSchema, derivedCardDeleteSchema, derivedTimelineSetSchema, derivedProfileSetSchema, derivedProfileClearSchema])

/** One publisher's current results, as the ops that stated them. */
export interface PublisherState {cards: Record<string, Obj>, timeline: Obj | null, profile: Obj | null}
/** What this device last sent of its own results. */
interface Sent {cards: Record<string, string>, timeline: string | null, profile: string | null, generation: {timeline: number, profile: number}}
interface State {sent: Sent, publishers: Record<string, PublisherState>}

const emptySent = (): Sent => ({cards: {}, timeline: null, profile: null, generation: {timeline: 0, profile: 0}})
/** An op without the engine's counter. Its hub `at` stays: phones show when each result was updated, also after a restore. */
const plain = (op: Obj): Obj => {
  const rest = {...op}
  Reflect.deleteProperty(rest, 'n')
  return rest
}
const valid = (op: unknown): boolean => derivedOpSchema.safeParse(op).success

export interface DerivedModelOptions {
  /** This device's member id: the `publisher` of what it writes. */
  device: string
  /** What to publish now; null when it cannot say (nothing is sent or withdrawn then). */
  results: () => Promise<DerivedResults | null>
  /** timelineProfileAllows: whether this device updates the Timeline and profile now. */
  allows: () => boolean
  /** opBudget(): an op larger than this is not sent. */
  budget: number
}

export class DerivedModel implements LogModel {
  #state: State
  /** Own confirmed sets that replaced an earlier version: the old content must leave the hub. */
  readonly #superseding = new WeakSet<Obj>()

  constructor(private readonly options: DerivedModelOptions, state?: Obj | null) {
    const saved = state as Partial<State> | null | undefined
    this.#state = {sent: saved?.sent ?? emptySent(), publishers: saved?.publishers ?? {}}
  }

  get state(): Obj { return this.#state }
  /** A publisher's current results; null when it published nothing. */
  publisher(device: string): PublisherState | null { return this.#state.publishers[device] ?? null }

  async changes(): Promise<Obj[]> {
    if (!this.options.allows()) return []
    let results: DerivedResults | null
    try { results = await this.options.results() } catch { results = null }
    if (results === null) return []
    const {device, budget} = this.options
    const fits = (op: Obj): boolean => Buffer.byteLength(JSON.stringify(op)) <= budget
    const sent = this.#state.sent, ops: Obj[] = [], fitting = new Map<string, {op: Obj, version: string}>()
    for (const entry of results.cards) {
      const version = derivedVersion({card: entry.card, refs: entry.refs, feishu_refs: entry.feishu_refs, foreign_refs: entry.foreign_refs})
      const op = {type: 'derived.card.set', publisher: device, card_id: entry.card_id, version, card: entry.card, refs: entry.refs, feishu_refs: entry.feishu_refs, foreign_refs: entry.foreign_refs}
      if (fits(op) && valid(op)) fitting.set(entry.card_id, {op, version})
    }
    const {local_date, opening} = results.timeline
    const timelineOp = (card_ids: string[]): Obj => ({type: 'derived.timeline.set', publisher: device, generation: sent.generation.timeline + 1, local_date, ...(opening === undefined ? {} : {opening}), card_ids})
    // The cards sent are exactly the ones the timeline lists: a timeline too large for one entry lists fewer (the first
    // ones kept), and one that cannot be sent at all leaves what was published as it was.
    let card_ids = results.timeline.card_ids.filter(id => fitting.has(id))
    while (card_ids.length > 0 && !(fits(timelineOp(card_ids)) && valid(timelineOp(card_ids)))) card_ids = card_ids.slice(0, Math.floor(card_ids.length * 0.9))
    if (fits(timelineOp(card_ids)) && valid(timelineOp(card_ids))) {
      const cards: Record<string, string> = {}
      for (const id of card_ids) {
        const {op, version} = fitting.get(id)!
        cards[id] = version
        if (sent.cards[id] !== version) ops.push(op)
      }
      const timeline = derivedVersion({local_date, opening: opening ?? null, card_ids})
      if (sent.timeline !== timeline) {
        ops.push(timelineOp(card_ids))
        sent.generation.timeline++
        sent.timeline = timeline
      }
      // After the timeline that no longer lists them.
      for (const id of Object.keys(sent.cards)) if (!(id in cards)) ops.push({type: 'derived.card.delete', publisher: device, card_id: id})
      sent.cards = cards
    }
    if (results.profile === 'cleared') {
      // Withdrawn only once: what was never published, or is already cleared, needs no op.
      if (sent.profile !== null) {
        ops.push({type: 'derived.profile.clear', publisher: device, generation: sent.generation.profile + 1})
        sent.generation.profile++
        sent.profile = null
      }
    } else if (results.profile !== null) {
      const profile = derivedVersion(results.profile)
      const op = {type: 'derived.profile.set', publisher: device, generation: sent.generation.profile + 1, profile: results.profile}
      if (sent.profile !== profile && fits(op) && valid(op)) {
        ops.push(op)
        sent.generation.profile++
        sent.profile = profile
      }
    }
    return ops
  }

  valid(op: Obj): boolean { return valid(op) }

  /** A withdrawn card or profile, or a set that replaced what this device published before. */
  erases(op: Obj): boolean { return op.type === 'derived.card.delete' || op.type === 'derived.profile.clear' || this.#superseding.has(op) }

  apply(ops: LoggedOp[]): Promise<void> {
    return asPromise(() => {
      for (const {op, from, own} of ops) {
        // Only the author speaks for itself.
        if (op.publisher !== from) continue
        const state = this.#state.publishers[from] ??= {cards: {}, timeline: null, profile: null}
        const value = plain(op)
        let replaced = false
        switch (op.type) {
          case 'derived.card.set':
            replaced = (op.card_id as string) in state.cards
            state.cards[op.card_id as string] = value
            break
          case 'derived.card.delete':
            delete state.cards[op.card_id as string]
            break
          case 'derived.timeline.set':
            replaced = state.timeline !== null
            state.timeline = value
            break
          case 'derived.profile.set':
            replaced = state.profile !== null
            state.profile = value
            break
          case 'derived.profile.clear':
            replaced = state.profile !== null
            state.profile = null
            break
        }
        if (own && replaced) this.#superseding.add(op)
      }
    })
  }

  /** Publishers that are no longer members of the Space: their results go with them. */
  forget(members: ReadonlySet<string>): boolean {
    const gone = Object.keys(this.#state.publishers).filter(device => !members.has(device))
    for (const device of gone) delete this.#state.publishers[device]
    return gone.length > 0
  }

  snapshot(): Obj { return {publishers: structuredClone(this.#state.publishers)} }

  /** Keeps only what each publisher stated for itself. */
  restore(snapshot: Obj): Promise<void> {
    return asPromise(() => {
      const publishers: Record<string, PublisherState> = {}
      const given = (snapshot as {publishers?: unknown}).publishers
      if (given !== null && typeof given === 'object') {
        for (const [device, raw] of Object.entries(given as Record<string, Partial<PublisherState>>)) {
          const own = (op: unknown): op is Obj => valid(op) && (op as Obj).publisher === device
          const cards: Record<string, Obj> = {}
          for (const [id, op] of Object.entries(raw?.cards ?? {})) if (own(op) && op.type === 'derived.card.set' && op.card_id === id) cards[id] = op
          const timeline = own(raw?.timeline) && raw.timeline.type === 'derived.timeline.set' ? raw.timeline : null
          const profile = own(raw?.profile) && raw.profile.type === 'derived.profile.set' ? raw.profile : null
          publishers[device] = {cards, timeline, profile}
        }
      }
      this.#state.publishers = structuredClone(publishers)
    })
  }
}
