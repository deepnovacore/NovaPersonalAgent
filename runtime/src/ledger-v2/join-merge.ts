import {randomBytes} from 'node:crypto'
import {existsSync, readFileSync, rmSync} from 'node:fs'
import {join} from 'node:path'
import {equalJson, type Json, type JsonObject} from './primitives.js'
import type {LedgerState} from './replay.js'
import {writeFileAtomic} from './space-ledger.js'
import {payloadTooLarge, type SyncFile} from './sync.js'

// 11-sync-spec §10: what a joining device brings into the Space it joins. No side wins by default: every
// difference becomes a conflict the user decides, and the decisions go into the `merge` body.

export type JoinSide = 'space' | 'mine' | 'both'
export type JoinKind = 'about' | 'diary' | 'todos' | 'ideas' | 'goals' | 'memory'

/** One difference (§10.3). `space` / `mine` are the two items; null where that side deleted it. */
export interface JoinConflict {
  key: string
  kind: JoinKind
  id: string
  space: Json | null
  mine: Json | null
  options: JoinSide[]
}

/** What the joining device writes once it has read the Space: the `merge` body, then the deletions the user chose. */
export interface JoinPlan {
  merge: JsonObject | null
  forget: string[]
  days: string[]
}

const ROWS = ['todos', 'ideas', 'goals'] as const
const BOTH: JoinSide[] = ['space', 'mine', 'both']
const PICK: JoinSide[] = ['space', 'mine']

function clone<T>(value: T): T {
  return JSON.parse(JSON.stringify(value)) as T
}

function strip(value: JsonObject): JsonObject {
  const {op: _op, ...rest} = clone(value)
  return rest
}

/** §10.3: two memories that say the same thing. */
function sameMemory(a: JsonObject, b: JsonObject): boolean {
  return a.deleted === null && a.kind === b.kind && a.origin === b.origin && equalJson(a.content!, b.content!) &&
    equalJson(a.valid_until ?? null, b.valid_until ?? null)
}

/** The user's own memories this device brings (D18): the model's are rebuilt by the owner. */
function ownMemories(state: LedgerState): JsonObject[] {
  return Object.values(state.entries).filter(e => e.written_by === 'user' && e.deleted === null)
}

/**
 * §10.3: a brought memory whose source is in the forgotten list after the merge (this device's or the Space's) is
 * treated as forgotten: replay skips it, so it is neither asked about nor brought.
 */
function forgottenIn(entry: JsonObject, space: LedgerState, mine: LedgerState): boolean {
  return (entry.hashes as string[]).some(hash => Object.hasOwn(space.forgotten, hash) || Object.hasOwn(mine.forgotten, hash))
}

function spaceMemory(space: LedgerState, id: string): JsonObject | null {
  return Object.hasOwn(space.entries, id) ? space.entries[id]! : null
}
const userGone = (entry: JsonObject): boolean => entry.deleted === 'user'

/** §10.3: every difference between the Space read (`space`) and this device (`mine`), in a stable order. */
export function joinConflicts(space: LedgerState, mine: LedgerState): JoinConflict[] {
  const out: JoinConflict[] = []
  const about = mine.life.profile as {about: string, version: number}
  const spaceAbout = space.life.profile as {about: string, version: number}
  if (about.version > 0 && spaceAbout.version > 0 && about.about !== spaceAbout.about) {
    out.push({key: 'about', kind: 'about', id: 'about', space: spaceAbout.about, mine: about.about, options: BOTH})
  }
  const days = new Set([...Object.keys(mine.diary.entries), ...Object.keys(mine.diary.closed)])
  for (const day of [...days].sort()) {
    const own = Object.hasOwn(mine.diary.entries, day) ? mine.diary.entries[day]! : null
    const theirs = Object.hasOwn(space.diary.entries, day) ? space.diary.entries[day]! : null
    const key = `diary:${day}`
    if (own !== null && theirs !== null && own.text !== theirs.text) {
      out.push({key, kind: 'diary', id: day, space: strip(theirs), mine: strip(own), options: BOTH})
    } else if (own !== null && theirs === null && Object.hasOwn(space.diary.closed, day)) {
      out.push({key, kind: 'diary', id: day, space: null, mine: strip(own), options: PICK})
    } else if (own === null && theirs !== null) {
      out.push({key, kind: 'diary', id: day, space: strip(theirs), mine: null, options: PICK})
    }
  }
  for (const kind of ROWS) {
    for (const row of mine.life[kind]) {
      const theirs = space.life[kind].find(item => item.id === row.id)
      if (theirs !== undefined && !equalJson(theirs, row)) {
        out.push({key: `${kind}:${row.id as string}`, kind, id: row.id as string, space: clone(theirs), mine: clone(row), options: BOTH})
      }
    }
  }
  for (const entry of Object.values(mine.entries)) {
    if (entry.written_by !== 'user' || entry.deleted === 'system') continue
    const id = entry.id as string
    const theirs = spaceMemory(space, id)
    // Only on one side as far as the user is concerned: a retired Space copy is replaced without asking.
    if (theirs === null || theirs.deleted === 'system') continue
    if (entry.deleted === null && forgottenIn(entry, space, mine)) continue
    const key = `memory:${id}`
    if (entry.deleted === null && userGone(theirs)) {
      out.push({key, kind: 'memory', id, space: null, mine: strip(entry), options: PICK})
    } else if (entry.deleted === null && !sameMemory(theirs, entry)) {
      out.push({key, kind: 'memory', id, space: strip(theirs), mine: strip(entry), options: BOTH})
    } else if (entry.deleted === 'user' && theirs.deleted === null) {
      out.push({key, kind: 'memory', id, space: strip(theirs), mine: null, options: PICK})
    }
  }
  return out
}

const suffix = (): string => randomBytes(6).toString('base64url')

/**
 * §10.2: the body and deletions for the user's `choices` (conflict key → side). Every conflict must have a choice
 * among its options; identical items are left out.
 */
export function joinPlan(space: LedgerState, mine: LedgerState, choices: Record<string, JoinSide>, fork: () => string = suffix): JoinPlan {
  const conflicts = new Map(joinConflicts(space, mine).map(c => [c.key, c]))
  for (const [key, conflict] of conflicts) {
    if (!Object.hasOwn(choices, key) || !conflict.options.includes(choices[key]!)) throw new Error(`join_choice_missing:${key}`)
  }
  const choice = (key: string): JoinSide | null => conflicts.has(key) ? choices[key]! : null
  const replace: Record<string, JsonObject | number> = {}
  const replaced = (kind: string, id: string, base: Json): void => {
    const map = (replace[kind] ??= {}) as JsonObject
    map[id] = base
  }
  const forget: string[] = [], deleteDays: string[] = []
  const memory: JsonObject[] = []
  for (const entry of ownMemories(mine)) {
    const id = entry.id as string
    if (forgottenIn(entry, space, mine)) continue
    const theirs = spaceMemory(space, id)
    const picked = choice(`memory:${id}`)
    if (theirs === null) memory.push(strip(entry))
    else if (theirs.deleted === 'system' || picked === 'mine') {
      memory.push(strip(entry))
      replaced('memory', id, theirs.op as string)
    } else if (picked === 'both') memory.push({...strip(entry), id: `${id}~${fork()}`})
  }
  for (const entry of Object.values(mine.entries)) {
    if (entry.deleted === 'user' && choice(`memory:${entry.id as string}`) === 'mine') forget.push(entry.id as string)
  }
  const life: JsonObject = {}
  for (const kind of ROWS) {
    const rows: JsonObject[] = []
    for (const row of mine.life[kind]) {
      const id = row.id as string
      const theirs = space.life[kind].find(item => item.id === id)
      const picked = choice(`${kind}:${id}`)
      if (theirs === undefined) rows.push(clone(row))
      else if (picked === 'mine') {
        rows.push(clone(row))
        replaced(kind, id, theirs.version as number)
      } else if (picked === 'both') rows.push({...clone(row), id: `${id}~${fork()}`})
    }
    if (rows.length > 0) life[kind] = rows
  }
  const about = mine.life.profile as {about: string, version: number}
  const spaceAbout = space.life.profile as {about: string, version: number}
  if (about.version > 0 && about.about !== spaceAbout.about) {
    const picked = choice('about')
    if (picked !== 'space') life.about = {about: about.about, version: about.version}
    if (picked === 'mine') replace.about = spaceAbout.version
  }
  const entries: JsonObject[] = []
  for (const own of Object.values(mine.diary.entries)) {
    const day = own.day as string
    const theirs = Object.hasOwn(space.diary.entries, day) ? space.diary.entries[day]! : null
    if (theirs !== null && theirs.text === own.text) continue
    const picked = choice(`diary:${day}`)
    if (picked === 'space') continue
    entries.push(strip(own))
    if (picked === 'mine') replaced('diary', day, theirs === null ? 'closed' : theirs.op as string)
  }
  const closed: JsonObject = {}
  for (const day of Object.keys(mine.diary.closed)) {
    if (Object.hasOwn(mine.diary.entries, day)) continue
    if (!Object.hasOwn(space.diary.entries, day)) closed[day] = true
    else if (choice(`diary:${day}`) === 'mine') deleteDays.push(day)
  }
  const body: JsonObject = {}
  if (memory.length > 0) body.memory = memory
  const forgotten = Object.keys(mine.forgotten)
  if (forgotten.length > 0) body.forgotten = forgotten
  if (Object.keys(life).length > 0) body.life = life
  if (entries.length > 0 || Object.keys(closed).length > 0) {
    body.diary = {...(entries.length > 0 ? {entries} : {}), ...(Object.keys(closed).length > 0 ? {closed} : {})}
  }
  if (Object.keys(body).length > 0 && Object.keys(replace).length > 0) body.replace = replace as JsonObject
  return {merge: Object.keys(body).length === 0 ? null : body, forget, days: deleteDays}
}

/**
 * 11 §1: whether the `merge` op this device would write for `merge` is over what one op may carry: the ledger refuses
 * it at write time, so a plan with it is refused before it is saved. Counted with the widest envelope.
 */
export function mergeTooLarge(device: string, merge: JsonObject, capacity?: number): boolean {
  const n = Number.MAX_SAFE_INTEGER
  return payloadTooLarge({id: `${device}:${n}`, device, n, at: '0000-00-00T00:00:00.000Z', by: 'system', type: 'merge', body: merge}, capacity)
}

/** Whether this device has anything of its own a join would merge (no Space read needed to tell). */
export function hasJoinContent(mine: LedgerState): boolean {
  const empty = emptyLike()
  return joinPlan(empty, mine, {}).merge !== null || Object.values(mine.entries).some(e => e.deleted === 'user')
}

function emptyLike(): LedgerState {
  return {space: '', entries: {}, forgotten: {}, receipts: {}, life: {todos: [], ideas: [], goals: [], profile: {about: '', version: 0}}, life_receipts: {}, diary: {entries: {}, closed: {}}, dropped: 0}
}

// ---- the decided join, kept in the Space directory until the ledger joins (11 §10.1) ----

const PLAN_FILE = 'join-plan.json'
/** While present the join is undecided: the logs stay detached and nothing of the Space is taken over yet. */
export const JOIN_PENDING = 'join-pending'
export const JOIN_FILES = [PLAN_FILE, JOIN_PENDING]

/** A decided join as saved: `id` names it, so the ledger can say it has taken this plan (`join_plan_done`). */
export interface SavedJoinPlan {id: string, plan: JoinPlan, peeked: SyncFile | null}

/** Saves the decided join under a new id, which is returned. */
export function saveJoinPlan(directory: string, plan: JoinPlan, peeked: SyncFile | null): string {
  const id = randomBytes(12).toString('base64url')
  writeFileAtomic(join(directory, PLAN_FILE), JSON.stringify({id, plan, peeked}))
  return id
}

export function loadJoinPlan(directory: string): SavedJoinPlan | null {
  try {
    const saved = JSON.parse(readFileSync(join(directory, PLAN_FILE), 'utf8')) as Partial<SavedJoinPlan>
    // A plan saved without an id (an older build) gets one that no ledger has taken.
    return {id: typeof saved.id === 'string' ? saved.id : '', plan: saved.plan!, peeked: saved.peeked ?? null}
  } catch {
    return null
  }
}

export function clearJoinPlan(directory: string): void {
  for (const file of JOIN_FILES) rmSync(join(directory, file), {force: true})
}

export const joinPending = (directory: string): boolean => existsSync(join(directory, JOIN_PENDING))
export function markJoinPending(directory: string, on: boolean): void {
  if (on) writeFileAtomic(join(directory, JOIN_PENDING), '1')
  else rmSync(join(directory, JOIN_PENDING), {force: true})
}
