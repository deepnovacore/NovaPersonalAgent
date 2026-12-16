import {asPromise} from '../core/guards.js'
import {createHash} from 'node:crypto'
import type {LogModel, LoggedOp, Obj} from './op-log.js'

// docs/specs/space-source-sync.md: the `sources` log on the desktop. A member phone writes its raw inputs (chat,
// calendar and reminders, photo day summaries); this side never writes, it hands them to its memory, which processes
// them with this desktop's own model. The writer is clients/flutter/lib/sync/sources_log.dart.

/** What the desktop keeps of a fact; the phone resends nothing older, and the ledger drops the text after it. */
export const SOURCE_RETENTION_MS = 30 * 86_400_000
/**
 * The snapshot's format. A snapshot of this format that says it is complete lists every grant and every fact within
 * retention the log stated up to its seq, so a desktop restoring it deletes what it holds that the snapshot lacks.
 */
export const SOURCES_SNAPSHOT_FORMAT = 2
/**
 * How long a desktop whose state may lack facts (restored from a snapshot that was not complete, or kept from before
 * the format) writes snapshots that say so: until every fact it may lack has expired, with a day for the phone's clock.
 */
const PARTIAL_MS = SOURCE_RETENTION_MS + 86_400_000

const KINDS: Readonly<Record<string, string>> = {'source.grant': 'grant', 'source.fact': 'source_fact', 'source.delete_fact': 'delete_fact', 'source.delete_source': 'delete_source'}
const FACT_KINDS = new Set(['im', 'calendar', 'photo'])

export interface SourceScope {space: string, sender: string}
export interface SourceInputItem {opId: string, input: Obj}
export interface SourcesHost {
  /** One sender's inputs, in order. Throws only when they cannot be taken now (memory not open): the round retries. */
  receiveSourceInputs(scope: SourceScope, items: readonly SourceInputItem[]): Promise<void>
}

/** Per sender, per source: its grant and its current facts, as the ops that stated them (with their ids). */
interface SourceState {grant: Obj | null, facts: Record<string, Obj>}
/** An op that passed valid(); `resource_id` is set on fact and delete_fact ops. */
interface SourceOp extends Obj {id: string, type: string, source_id: string, resource_id: string}
interface State {senders: Record<string, Record<string, SourceState>>}
/** Why a restore deleted nothing: the snapshot cannot say what was deleted. */
export type ReconcileSkip = 'unknown_format' | 'partial' | 'malformed' | 'truncated'

const text = (value: unknown, max = 200): value is string => typeof value === 'string' && value.length > 0 && value.length <= max
/** An op without the engine's counter and time, as the snapshot keeps it. */
const plain = (op: Obj): Obj => {
  const rest = {...op}
  Reflect.deleteProperty(rest, 'n')
  Reflect.deleteProperty(rest, 'at')
  return rest
}
const factTime = (op: Obj): number => Date.parse(String(op.fetched_at ?? op.occurred_at))
const isObject = (value: unknown): value is Obj => typeof value === 'object' && value !== null && !Array.isArray(value)
const entries = (state: State): number => Object.values(state.senders).reduce((n, sources) =>
  n + Object.values(sources).reduce((m, source) => m + 1 + Object.keys(source.facts).length, 0), 0)

/** The ledger's input for an op (memory-substrate/space-source-input.ts). Syncing is the consent: a grant allows both. */
export function sourceInput(op: Readonly<Record<string, unknown>>): Obj {
  const kind = typeof op.type === 'string' ? KINDS[op.type] : undefined
  if (kind === 'grant') return {kind, source_id: op.source_id, revision: op.revision, allow_upload: true, allow_processing: true}
  if (kind === 'delete_fact') return {kind, source_id: op.source_id, resource_id: op.resource_id}
  if (kind === 'delete_source') return {kind, source_id: op.source_id}
  return {kind, source_id: op.source_id, grant_revision: op.grant_revision, resource_id: op.resource_id, source_version: op.source_version, source_kind: op.source_kind,
    ...(op.group === undefined ? {} : {group: op.group}), text: op.text, relation: op.relation, occurred_at: op.occurred_at,
    ...(op.fetched_at === undefined ? {} : {fetched_at: op.fetched_at}), ...(op.event_at === undefined ? {} : {event_at: op.event_at})}
}

/**
 * Adds to `into` what `from` has; a grant goes to the higher revision, a fact to the later one (the version the ledger
 * holds last, so the one a later delete must reach). With `grantsOnly`, only grants of sources `into` already has.
 */
function merge(into: State, from: State, grantsOnly = false): void {
  for (const [sender, sources] of Object.entries(from.senders)) {
    for (const [sourceId, source] of Object.entries(sources)) {
      if (grantsOnly && !into.senders[sender]?.[sourceId]) continue
      const target = (into.senders[sender] ??= {})[sourceId] ??= {grant: null, facts: {}}
      if (source.grant && (!target.grant || target.grant.revision < source.grant.revision)) target.grant = source.grant
      if (grantsOnly) continue
      for (const [resource, op] of Object.entries(source.facts)) {
        const kept = target.facts[resource]
        if (!kept || factTime(op) > factTime(kept)) target.facts[resource] = op
      }
    }
  }
}

const readState = (value: unknown): State => {
  const state: State = {senders: {}}
  for (const [sender, sources] of Object.entries(isObject(value) ? value : {})) {
    if (!isObject(sources)) continue
    for (const [sourceId, source] of Object.entries(sources)) {
      if (isObject(source)) (state.senders[sender] ??= {})[sourceId] = {grant: isObject(source.grant) ? source.grant : null, facts: isObject(source.facts) ? source.facts : {}}
    }
  }
  return state
}

export class SourcesLogModel implements LogModel {
  /** What the log stated, as far as this desktop knows: what its snapshots publish. */
  #state: State
  /**
   * What its memory may still hold beyond that, never published: what a restore fed or kept without knowing whether it
   * was deleted meanwhile. A later complete snapshot deletes what of it the snapshot lacks.
   */
  #held: State
  /** Until when (this desktop's clock) its state may lack facts, so its snapshots say they are not complete. */
  #partialUntil: number | null
  /**
   * Whether its state may lack a source. Unlike a fact, a missing grant never expires: this lasts until a restore from
   * a snapshot that has every source.
   */
  #sourcesPartial: boolean
  /** The latest retention cutoff a restored snapshot had: facts at or before it may be missing here, expired elsewhere. */
  #floor: number | null
  /** Expired facts were dropped since the engine file was last saved with this state. */
  #dirty = false

  constructor(readonly host: SourcesHost, readonly space: string, state?: Obj | null, private readonly now: () => number = Date.now,
    private readonly diagnostic: (line: string) => void = () => { /* no diagnostics wanted */ }) {
    const saved = isObject(state) ? state : null
    this.#state = readState(saved?.senders)
    this.#held = readState(saved?.held)
    // A new log holds everything it will be sent. State kept before the format may come from a snapshot an older phone
    // wrote with nothing in it: it may lack facts.
    const current = saved?.v === SOURCES_SNAPSHOT_FORMAT
    if (saved === null) this.#partialUntil = null
    else if (current) this.#partialUntil = Number.isFinite(saved.partial_until) ? saved.partial_until as number : null
    else this.#partialUntil = this.now() + PARTIAL_MS
    this.#sourcesPartial = saved !== null && (!current || saved.sources_partial === true)
    this.#floor = current && Number.isFinite(saved.floor) ? saved.floor as number : null
    this.#expire()
  }

  get state(): Obj {
    return {v: SOURCES_SNAPSHOT_FORMAT, senders: this.#state.senders, ...(Object.keys(this.#held.senders).length === 0 ? {} : {held: this.#held.senders}), ...(this.#partialUntil === null ? {} : {partial_until: this.#partialUntil}),
      ...(this.#sourcesPartial ? {sources_partial: true} : {}), ...(this.#floor === null ? {} : {floor: this.#floor})}
  }
  /** Members whose inputs this desktop holds. */
  get senders(): string[] { return [...new Set([...Object.keys(this.#state.senders), ...Object.keys(this.#held.senders)])] }
  /** After the host forgot a member's inputs. */
  drop(sender: string): void { delete this.#state.senders[sender]; delete this.#held.senders[sender] }

  /** This side never writes the log; it only lets what passed retention go, and saves that (PRIVACY.md). */
  changes(): Promise<Obj[]> {
    return asPromise(() => {
      this.#expire()
      return []
    })
  }

  /** Until a save of the engine file succeeds: a failed one is tried again with the next round. */
  unsaved(): boolean { return this.#dirty }

  saved(): void { this.#dirty = false }

  /** Drops the text past retention from what this desktop keeps, though no op arrives to prompt it. */
  #expire(): void {
    const before = entries(this.#state) + entries(this.#held)
    this.#prune(this.#state, true)
    this.#prune(this.#held)
    if (entries(this.#state) + entries(this.#held) !== before) this.#dirty = true
  }

  valid(op: Obj): boolean {
    if (!(op.type in KINDS) || !text(op.id, 128) || !text(op.source_id)) return false
    switch (op.type) {
      case 'source.grant': return Number.isSafeInteger(op.revision) && op.revision > 0
      case 'source.delete_fact': return text(op.resource_id)
      case 'source.delete_source': return true
      default: return text(op.resource_id) && text(op.source_version, 100) && text(op.text, 16000) && typeof op.source_kind === 'string' && FACT_KINDS.has(op.source_kind) &&
        Number.isSafeInteger(op.grant_revision) && Number.isFinite(Date.parse(String(op.occurred_at)))
    }
  }

  /** This side never writes the log. */
  erases(): boolean { return false }

  /**
   * A phone's delete leaves the deleted text behind on the hub until a snapshot compacts it. The phone holds none of the
   * log's state, so the desktop, which holds all of it, writes that snapshot.
   */
  erasesForeign(op: Obj): boolean { return op.type === 'source.delete_fact' || op.type === 'source.delete_source' }

  async apply(ops: LoggedOp[], checkpoint?: () => void): Promise<void> {
    const bySender = new Map<string, SourceOp[]>()
    for (const {op, from, own} of ops) {
      if (own) continue
      const list = bySender.get(from) ?? []
      list.push(plain(op) as SourceOp)
      bySender.set(from, list)
    }
    // What this batch hands memory is held, and saved, before any of it lands: if a later sender fails and the history
    // is compacted before the page is read again, the restore that follows still deletes what the log withdrew meanwhile
    // (as restore() does for what it feeds).
    // Text already past retention is never written down for this.
    const guard = structuredClone(this.#held), cutoff = this.now() - SOURCE_RETENTION_MS
    let guarded = false
    for (const [sender, list] of bySender) {
      for (const op of list) {
        if (op.type !== 'source.grant' && !(op.type === 'source.fact' && factTime(op) > cutoff)) continue
        this.#record(guard, sender, op)
        guarded = true
      }
    }
    if (guarded) {
      this.#prune(guard)
      this.#held = guard
      checkpoint?.()
    }
    // The state changes only once every sender's inputs were taken: a failure leaves the page for the next round, and
    // the ledger's receipts make the replay of what did land a no-op.
    const next = structuredClone(this.#state), held = structuredClone(this.#held)
    for (const [sender, list] of bySender) {
      await this.host.receiveSourceInputs({space: this.space, sender}, list.map(op => ({opId: op.id, input: sourceInput(op)})))
      for (const op of list) {
        this.#record(next, sender, op)
        // What the log now states (a delete, a new version) settles what a restore held of it.
        const source = held.senders[sender]?.[op.source_id]
        if (op.type === 'source.delete_source') delete held.senders[sender]?.[op.source_id]
        else if (op.type !== 'source.grant' && source) delete source.facts[op.resource_id]
        // A held source the log speaks of again is published with the grant held for it (the phone does not resend it).
        const published = next.senders[sender]?.[op.source_id]
        if (published && source?.grant && (!published.grant || published.grant.revision < source.grant.revision)) published.grant = source.grant
        // Published now, so no longer only held.
        if (published?.grant && source?.grant && published.grant.revision >= source.grant.revision) source.grant = null
      }
    }
    for (const [sender, sources] of Object.entries(held.senders)) {
      for (const [id, source] of Object.entries(sources)) if (!source.grant && Object.keys(source.facts).length === 0) delete sources[id]
      if (Object.keys(sources).length === 0) delete held.senders[sender]
    }
    this.#prune(next, true)
    this.#prune(held)
    this.#state = next
    this.#held = held
  }

  #record(state: State, sender: string, op: SourceOp): void {
    const sources = state.senders[sender] ??= {}
    if (op.type === 'source.delete_source') {
      delete sources[op.source_id]
    } else if (op.type === 'source.grant') {
      const source = sources[op.source_id] ??= {grant: null, facts: {}}
      if (!source.grant || source.grant.revision < op.revision) source.grant = op
    } else if (op.type === 'source.delete_fact') {
      const source = sources[op.source_id]
      if (source) delete source.facts[op.resource_id]
    } else {
      const source = sources[op.source_id] ??= {grant: null, facts: {}}
      source.facts[op.resource_id] = op
    }
    if (Object.keys(sources).length === 0) delete state.senders[sender]
  }

  /**
   * Drops the facts past retention; returns the cutoff (a fact of that time or older is gone). For the state this
   * desktop keeps (`own`), the cutoff never goes back, even if the clock does: its snapshots must not claim facts it
   * dropped as expired.
   */
  #prune(state: State, own = false): number {
    const cutoff = this.now() - SOURCE_RETENTION_MS
    if (own) this.#floor = Math.max(cutoff, this.#floor ?? -Infinity)
    for (const sources of Object.values(state.senders)) {
      for (const source of Object.values(sources)) {
        for (const [id, op] of Object.entries(source.facts)) if (!(factTime(op) > cutoff)) delete source.facts[id]
      }
    }
    return cutoff
  }

  /** Read, never cleared: a clock that jumps ahead and back must not end it early. */
  #partial(): boolean { return this.#partialUntil !== null && this.now() < this.#partialUntil }

  /**
   * The grants and the facts still within retention, each with the id of the op that stated it. `complete` says this is
   * everything the log stated within retention; `cutoff` is where retention ended when it was written; `entries` counts
   * its sources and facts, so a cut-short snapshot shows.
   */
  snapshot(): Obj {
    const state = structuredClone(this.#state)
    // Grants hold no text: those of held sources go out too, so a desktop restoring this takes their later facts.
    merge(state, {senders: Object.fromEntries(Object.entries(this.#held.senders).map(([sender, sources]) =>
      [sender, Object.fromEntries(Object.entries(sources).filter(([, source]) => source.grant).map(([id, source]) => [id, {grant: source.grant, facts: {}}]))]))})
    for (const [sender, sources] of Object.entries(state.senders)) if (Object.keys(sources).length === 0) delete state.senders[sender]
    // A restored snapshot's writer may have dropped facts this clock still keeps: those count as expired, not deleted.
    const cutoff = Math.max(this.#prune(state), this.#floor ?? -Infinity)
    return {format: SOURCES_SNAPSHOT_FORMAT, complete: !this.#partial(), sources_complete: !this.#sourcesPartial, cutoff, entries: entries(state), senders: state.senders}
  }

  /** The snapshot's well-formed grants and facts, and whether it can say what was deleted (null) or why not. */
  #read(snapshot: Obj): {state: State, cutoff: number, skip: ReconcileSkip | null, sources: boolean} {
    const state: State = {senders: {}}
    let skip: ReconcileSkip | null = snapshot.format !== SOURCES_SNAPSHOT_FORMAT ? 'unknown_format' : snapshot.complete !== true ? 'partial' : null
    const malformed = (): void => { skip ??= 'malformed' }
    const cutoff = Number.isFinite(snapshot.cutoff) ? snapshot.cutoff as number : NaN
    if (Number.isNaN(cutoff)) malformed()
    if (!isObject(snapshot.senders)) malformed()
    for (const [sender, sources] of Object.entries(isObject(snapshot.senders) ? snapshot.senders : {})) {
      if (!isObject(sources)) { malformed(); continue }
      for (const [sourceId, source] of Object.entries(sources)) {
        if (!isObject(source)) { malformed(); continue }
        const grant: unknown = source.grant
        if (!isObject(source.facts) || !(grant === null || isObject(grant))) { malformed(); continue }
        const kept: SourceState = {grant: null, facts: {}}
        if (isObject(grant)) {
          if (grant.type === 'source.grant' && grant.source_id === sourceId && this.valid(grant)) kept.grant = grant
          else malformed()
        }
        for (const [resource, op] of Object.entries(source.facts)) {
          if (isObject(op) && op.type === 'source.fact' && op.source_id === sourceId && op.resource_id === resource && this.valid(op)) kept.facts[resource] = op
          else malformed()
        }
        ;(state.senders[sender] ??= {})[sourceId] = kept
      }
    }
    if (skip === null && snapshot.entries !== entries(state)) skip = 'truncated'
    return {state, cutoff, skip, sources: snapshot.sources_complete === true}
  }

  /**
   * Feeds the snapshot's inputs to memory again; its receipts make what it already holds a no-op. Then, from a complete
   * snapshot, what this desktop held that the snapshot lacks was deleted while the deletes were compacted away (the
   * hub dropped the history it holds): a source it no longer has, a fact newer than its cutoff (an older one only
   * expired). A snapshot that cannot say so deletes nothing, and this desktop keeps what it held.
   */
  async restore(snapshot: Obj, checkpoint?: () => void): Promise<void> {
    const {state: listed, cutoff, skip, sources} = this.#read(snapshot)
    // What this desktop's memory may hold from here on: what it held, and what it is about to feed. Saved before any
    // input lands, so a restore that fails midway (or a restart) and is retried from a newer snapshot still deletes what
    // the first one fed. Never published: it may be what was deleted.
    const known = structuredClone(this.#state)
    merge(known, this.#held)
    merge(known, listed)
    this.#held = structuredClone(known)
    checkpoint?.()
    const state = structuredClone(listed)
    this.#prune(state)
    for (const [sender, sourcesOf] of Object.entries(state.senders)) {
      const items: SourceInputItem[] = []
      for (const source of Object.values(sourcesOf)) {
        if (source.grant) items.push({opId: source.grant.id as string, input: sourceInput(source.grant)})
        for (const op of Object.values(source.facts).sort((a, b) => factTime(a) - factTime(b))) items.push({opId: op.id as string, input: sourceInput(op)})
      }
      if (items.length > 0) await this.host.receiveSourceInputs({space: this.space, sender}, items)
    }
    // Only once every input landed (each in slices): a failure before leaves this restore to the next round. The
    // difference is taken against the snapshot as written, not as this clock prunes it.
    const gone = (...parts: string[]): string => 'gone-' + createHash('sha256').update(JSON.stringify(parts)).digest('hex').slice(0, 40)
    const held: State = {senders: {}}
    if (skip === null) {
      for (const [sender, knownSources] of Object.entries(known.senders)) {
        const items: SourceInputItem[] = []
        for (const [sourceId, source] of Object.entries(knownSources)) {
          const now = listed.senders[sender]?.[sourceId]
          if (!now) {
            // A source missing from a snapshot whose writer may lack sources is not known to be deleted: still held.
            if (sources) items.push({opId: gone(sender, sourceId), input: {kind: 'delete_source', source_id: sourceId}})
            else (held.senders[sender] ??= {})[sourceId] = source
            continue
          }
          for (const [resource, op] of Object.entries(source.facts)) {
            if (!(resource in now.facts) && factTime(op) > cutoff) items.push({opId: gone(sender, sourceId, resource, String(op.id)), input: {kind: 'delete_fact', source_id: sourceId, resource_id: resource}})
          }
        }
        if (items.length > 0) await this.host.receiveSourceInputs({space: this.space, sender}, items)
      }
      this.#partialUntil = null
      this.#sourcesPartial = !sources
    } else {
      this.diagnostic(`[sources] reconcile_skipped reason=${skip}`)
      // What it held stays known, so a later complete snapshot can still delete it.
      Object.assign(held.senders, known.senders)
      this.#partialUntil = this.now() + PARTIAL_MS
      this.#sourcesPartial = true
    }
    // The published state is the snapshot's, which replaces what was published before, and so does the cutoff below
    // which facts may be missing here. A grant is never lost by a restore: a source listed without one keeps the one known.
    merge(state, known, true)
    this.#floor = null
    this.#prune(state, true)
    // A snapshot without a usable cutoff (an older format) says nothing about where facts may be missing.
    if (Number.isFinite(cutoff)) this.#floor = Math.max(cutoff, this.#floor ?? -Infinity)
    this.#prune(held)
    this.#state = state
    this.#held = held
  }
}
