import {createHash} from 'node:crypto'
import type {LogModel, LoggedOp, Obj} from './op-log.js'

// docs/specs/space-source-sync.md: the `sources` log on the desktop. A member phone writes its raw inputs (chat,
// calendar and reminders, photo day summaries); this side never writes, it hands them to its memory, which processes
// them with this desktop's own model. The writer is clients/flutter/lib/sync/sources_log.dart.

/** What the desktop keeps of a fact; the phone resends nothing older, and the ledger drops the text after it. */
export const SOURCE_RETENTION_MS = 30 * 86_400_000
/** How much longer than retention a delete is remembered (SourceState.deleted). */
const TOMBSTONE_EXTRA_MS = 86_400_000

const KINDS: Readonly<Record<string, string>> = {'source.grant': 'grant', 'source.fact': 'source_fact', 'source.delete_fact': 'delete_fact', 'source.delete_source': 'delete_source'}
const FACT_KINDS = new Set(['im', 'calendar', 'photo'])

export interface SourceScope {space: string, sender: string}
export interface SourceInputItem {opId: string, input: Obj}
export interface SourcesHost {
  /** One sender's inputs, in order. Throws only when they cannot be taken now (memory not open): the round retries. */
  receiveSourceInputs(scope: SourceScope, items: readonly SourceInputItem[]): Promise<void>
}

/** Per sender, per source: its grant and its current facts, as the ops that stated them (with their ids). */
/**
 * `deleted`: resources the phone deleted, with when this desktop took the delete (ms). Kept past retention by a day, so a
 * desktop restoring a snapshot after the delete was compacted away tells a deleted fact from one that merely expired.
 */
interface SourceState {grant: Obj | null, facts: Record<string, Obj>, deleted?: Record<string, number>}
interface State {senders: Record<string, Record<string, SourceState>>}

const text = (value: unknown, max = 200): value is string => typeof value === 'string' && value.length > 0 && value.length <= max
/** An op without the engine's counter and time, as the snapshot keeps it. */
const plain = (op: Obj): Obj => {
  const rest = {...op}
  Reflect.deleteProperty(rest, 'n')
  Reflect.deleteProperty(rest, 'at')
  return rest
}
const factTime = (op: Obj): number => Date.parse(String(op.fetched_at ?? op.occurred_at))

/** The ledger's input for an op (memory-substrate/space-source-input.ts). Syncing is the consent: a grant allows both. */
export function sourceInput(op: Obj): Obj {
  const kind = KINDS[op.type]
  if (kind === 'grant') return {kind, source_id: op.source_id, revision: op.revision, allow_upload: true, allow_processing: true}
  if (kind === 'delete_fact') return {kind, source_id: op.source_id, resource_id: op.resource_id}
  if (kind === 'delete_source') return {kind, source_id: op.source_id}
  return {kind, source_id: op.source_id, grant_revision: op.grant_revision, resource_id: op.resource_id, source_version: op.source_version, source_kind: op.source_kind,
    ...(op.group === undefined ? {} : {group: op.group}), text: op.text, relation: op.relation, occurred_at: op.occurred_at,
    ...(op.fetched_at === undefined ? {} : {fetched_at: op.fetched_at}), ...(op.event_at === undefined ? {} : {event_at: op.event_at})}
}

export class SourcesLogModel implements LogModel {
  #state: State

  constructor(readonly host: SourcesHost, readonly space: string, state?: Obj | null, private readonly now: () => number = Date.now) {
    this.#state = {senders: (state as Partial<State> | null | undefined)?.senders ?? {}}
  }

  get state(): Obj { return this.#state }
  /** Members whose inputs this desktop holds. */
  get senders(): string[] { return Object.keys(this.#state.senders) }
  /** After the host forgot a member's inputs. */
  drop(sender: string): void { delete this.#state.senders[sender] }

  async changes(): Promise<Obj[]> { return [] }

  valid(op: Obj): boolean {
    if (!(op.type in KINDS) || !text(op.id, 128) || !text(op.source_id)) return false
    switch (op.type) {
      case 'source.grant': return Number.isSafeInteger(op.revision) && op.revision > 0
      case 'source.delete_fact': return text(op.resource_id)
      case 'source.delete_source': return true
      default: return text(op.resource_id) && text(op.source_version, 100) && text(op.text, 16000) && FACT_KINDS.has(op.source_kind) &&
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

  async apply(ops: LoggedOp[]): Promise<void> {
    const bySender = new Map<string, Obj[]>()
    for (const {op, from, own} of ops) {
      if (own) continue
      const list = bySender.get(from) ?? []
      list.push(plain(op))
      bySender.set(from, list)
    }
    // The state changes only once every sender's inputs were taken: a failure leaves the page for the next round, and
    // the ledger's receipts make the replay of what did land a no-op.
    const next = structuredClone(this.#state)
    for (const [sender, list] of bySender) {
      await this.host.receiveSourceInputs({space: this.space, sender}, list.map(op => ({opId: op.id, input: sourceInput(op)})))
      for (const op of list) this.#record(next, sender, op)
    }
    this.#prune(next)
    this.#state = next
  }

  #record(state: State, sender: string, op: Obj): void {
    const sources = state.senders[sender] ??= {}
    if (op.type === 'source.delete_source') {
      delete sources[op.source_id]
    } else if (op.type === 'source.grant') {
      const source = sources[op.source_id] ??= {grant: null, facts: {}}
      if (!source.grant || source.grant.revision < op.revision) source.grant = op
    } else if (op.type === 'source.delete_fact') {
      const source = sources[op.source_id]
      if (source) {
        delete source.facts[op.resource_id]
        ;(source.deleted ??= {})[op.resource_id] = this.now()
      }
    } else {
      const source = sources[op.source_id] ??= {grant: null, facts: {}}
      source.facts[op.resource_id] = op
      if (source.deleted) delete source.deleted[op.resource_id]
    }
    if (Object.keys(sources).length === 0) delete state.senders[sender]
  }

  #prune(state: State): void {
    const cutoff = this.now() - SOURCE_RETENTION_MS
    for (const sources of Object.values(state.senders)) {
      for (const source of Object.values(sources)) {
        for (const [id, op] of Object.entries(source.facts)) if (!(factTime(op) > cutoff)) delete source.facts[id]
        for (const [id, at] of Object.entries(source.deleted ?? {})) if (typeof at !== 'number' || !(at > cutoff - TOMBSTONE_EXTRA_MS)) delete source.deleted![id]
      }
    }
  }

  /** The grants and the facts still within retention, each with the id of the op that stated it. */
  snapshot(): Obj {
    const state = structuredClone(this.#state)
    this.#prune(state)
    return state
  }

  /**
   * Feeds the snapshot's inputs to memory again; its receipts make what it already holds a no-op. What this desktop held
   * that the snapshot says was deleted meanwhile (the hub compacted those deletes away) is deleted here too: a source the
   * snapshot no longer has, a fact it lists as deleted. A fact that only expired is left to expire here as well.
   */
  async restore(snapshot: Obj): Promise<void> {
    const state: State = {senders: structuredClone((snapshot as Partial<State>).senders ?? {})}
    this.#prune(state)
    const gone = (...parts: string[]): string => 'gone-' + createHash('sha256').update(JSON.stringify(parts)).digest('hex').slice(0, 40)
    for (const [sender, held] of Object.entries(this.#state.senders)) {
      const items: SourceInputItem[] = []
      for (const [sourceId, source] of Object.entries(held)) {
        const now = state.senders[sender]?.[sourceId]
        if (!now) {
          items.push({opId: gone(sender, sourceId), input: {kind: 'delete_source', source_id: sourceId}})
          continue
        }
        for (const [resource, op] of Object.entries(source.facts)) {
          if (!(resource in now.facts) && Number.isFinite(now.deleted?.[resource])) items.push({opId: gone(sender, sourceId, resource, String(op.id)), input: {kind: 'delete_fact', source_id: sourceId, resource_id: resource}})
        }
      }
      if (items.length > 0) await this.host.receiveSourceInputs({space: this.space, sender}, items)
    }
    for (const [sender, sources] of Object.entries(state.senders)) {
      const items: SourceInputItem[] = []
      for (const source of Object.values(sources)) {
        if (source.grant) items.push({opId: source.grant.id, input: sourceInput(source.grant)})
        for (const op of Object.values(source.facts).sort((a, b) => factTime(a) - factTime(b))) items.push({opId: op.id, input: sourceInput(op)})
      }
      if (items.length > 0) await this.host.receiveSourceInputs({space: this.space, sender}, items)
    }
    this.#state = state
  }
}
