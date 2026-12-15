import {fail, reduceLife, type LifeState} from './life.js'
import {equalJson, fingerprint, h, isDay, isKind, isTimestamp, same, type Json, type JsonObject} from './primitives.js'

// §3-§6 of 09-ledger-spec.md. replay() is pure and never throws.

export type By = 'user' | 'model' | 'system'

export interface Op {
  id: string
  device: string
  n: number
  at: string
  by: By
  type: string
  body: Json
}

export interface LedgerState {
  space: string
  entries: Record<string, JsonObject>
  forgotten: Record<string, true>
  receipts: Record<string, string>
  life: LifeState
  life_receipts: Record<string, JsonObject>
  diary: {entries: Record<string, JsonObject>, closed: Record<string, true>}
  dropped: number
}

export function emptyState(space: string): LedgerState {
  return {
    space,
    entries: {},
    forgotten: {},
    receipts: {},
    life: {todos: [], ideas: [], goals: [], profile: {about: '', version: 0}},
    life_receipts: {},
    diary: {entries: {}, closed: {}},
    dropped: 0,
  }
}

// ---- JSON value domain (§2) ----

function isObject(value: unknown): value is JsonObject {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return false
  const prototype: unknown = Object.getPrototypeOf(value)
  return prototype === Object.prototype || prototype === null
}

const MAX_DEPTH = 32

/** §2: no unpaired UTF-16 surrogate. */
function isWellFormed(s: string): boolean {
  for (let index = 0; index < s.length; index += 1) {
    const unit = s.charCodeAt(index)
    if (unit >= 0xd800 && unit <= 0xdbff) {
      const next = index + 1 < s.length ? s.charCodeAt(index + 1) : 0
      if (next < 0xdc00 || next > 0xdfff) return false
      index += 1
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      return false
    }
  }
  return true
}

/**
 * §2 value domain: integers with |n| <= 2^53-1, well-formed strings (keys too),
 * plain objects and arrays at most MAX_DEPTH levels deep, where `depth` is the
 * level of `value` itself. The depth check comes before any recursion.
 */
function isJson(value: unknown, depth: number): value is Json {
  if (value === null || typeof value === 'boolean') return true
  if (typeof value === 'string') return isWellFormed(value)
  if (typeof value === 'number') return Number.isSafeInteger(value)
  if (typeof value !== 'object' || depth > MAX_DEPTH) return false
  if (Array.isArray(value)) {
    for (let index = 0; index < value.length; index += 1) {
      if (!isJson((value as unknown[])[index], depth + 1)) return false
    }
    return true
  }
  if (!isObject(value)) return false
  for (const [key, child] of Object.entries(value)) {
    if (!isWellFormed(key) || !isJson(child, depth + 1)) return false
  }
  return true
}

function copy<T>(value: T): T {
  return JSON.parse(JSON.stringify(value)) as T
}

/** Own-property write that is safe for keys such as "__proto__". */
function put<T>(map: Record<string, T>, key: string, value: T): void {
  Object.defineProperty(map, key, {value, writable: true, enumerable: true, configurable: true})
}

function has(map: object, key: string): boolean {
  return Object.hasOwn(map, key)
}

function keysWithin(value: JsonObject, required: readonly string[], optional: readonly string[] = []): boolean {
  return required.every(key => has(value, key)) && Object.keys(value).every(key => required.includes(key) || optional.includes(key))
}

const nonEmpty = (value: Json | undefined): value is string => typeof value === 'string' && value !== ''
const isHash = (value: Json | undefined): value is string => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value)
const BY: Record<string, true> = {user: true, model: true, system: true}

// ---- §3 envelope ----

function envelope(raw: unknown): Op | null {
  if (!isObject(raw) || !isJson(raw, 1)) return null
  if (!keysWithin(raw, ['id', 'device', 'n', 'at', 'by', 'type', 'body'])) return null
  const {id, device, n, at, by, type} = raw
  if (typeof device !== 'string' || !/^[A-Za-z0-9_-]{1,200}$/.test(device)) return null
  if (typeof n !== 'number' || n < 1) return null
  if (id !== `${device}:${n}` || !isTimestamp(at) || typeof by !== 'string' || !has(BY, by) || typeof type !== 'string') return null
  return copy(raw) as unknown as Op
}

// ---- body shapes ----

function isEvidence(value: Json | undefined, fromCommit: boolean): boolean {
  if (!isObject(value) || !keysWithin(value, [], ['ref', 'quote', 'hash'])) return false
  if (has(value, 'ref') && !nonEmpty(value.ref)) return false
  if (has(value, 'quote') && typeof value.quote !== 'string') return false
  if (has(value, 'hash') && !isHash(value.hash)) return false
  // §5.4: commit evidence names a source and never carries its own hash.
  if (fromCommit) return has(value, 'ref') && !has(value, 'hash')
  // §4 asks for at least one field; a quote alone would not survive §6 redaction.
  return has(value, 'ref') || has(value, 'hash')
}

function isPutBody(value: Json | undefined, fromCommit: boolean): value is JsonObject {
  if (!isObject(value)) return false
  if (!keysWithin(value, ['entry', 'kind', 'origin', 'content', 'evidence'], ['valid_until', 'base'])) return false
  if (!nonEmpty(value.entry) || !isKind(value.kind)) return false
  if (value.origin !== 'stated' && value.origin !== 'inferred') return false
  if (!isObject(value.content) || !Array.isArray(value.evidence)) return false
  if (!value.evidence.every(item => isEvidence(item, fromCommit))) return false
  if (fromCommit && value.evidence.length === 0) return false
  if (has(value, 'valid_until') && value.valid_until !== null && !isTimestamp(value.valid_until)) return false
  return !has(value, 'base') || nonEmpty(value.base)
}

function isCommitBody(value: Json): value is JsonObject {
  if (!isObject(value) || !keysWithin(value, ['sources', 'puts'])) return false
  const {sources, puts} = value
  if (!Array.isArray(sources) || sources.length === 0 || !Array.isArray(puts)) return false
  const refs = new Set<string>()
  for (const source of sources) {
    if (!isObject(source) || !keysWithin(source, ['ref', 'hash']) || !nonEmpty(source.ref) || !isHash(source.hash)) return false
    if (refs.has(source.ref)) return false
    refs.add(source.ref)
  }
  const entries = new Set<string>()
  for (const item of puts) {
    if (!isPutBody(item, true)) return false
    const entry = item.entry as string
    if (entries.has(entry)) return false
    entries.add(entry)
    if (!(item.evidence as JsonObject[]).every(evidence => refs.has(evidence.ref as string))) return false
  }
  return true
}

function isMemoryEntry(value: Json): value is JsonObject {
  if (!isObject(value)) return false
  const fields = ['id', 'kind', 'origin', 'written_by', 'deleted', 'content', 'evidence', 'hashes', 'valid_until', 'created_at', 'updated_at']
  if (!keysWithin(value, fields, ['op'])) return false
  if (!nonEmpty(value.id) || !isKind(value.kind)) return false
  if (value.origin !== 'stated' && value.origin !== 'inferred') return false
  if (value.written_by !== 'user' && value.written_by !== 'model') return false
  if (value.deleted !== null && value.deleted !== 'user' && value.deleted !== 'system') return false
  if (!isObject(value.content) || !Array.isArray(value.evidence) || !value.evidence.every(item => isEvidence(item, false))) return false
  const hashes = value.hashes
  if (!Array.isArray(hashes) || !hashes.every(isHash)) return false
  // Hashes are lowercase hex, so plain string order is code-point order.
  if (!hashes.every((hash, index) => index === 0 || hashes[index - 1]! < hash)) return false
  // §5.7: every evidence hash must already be among the entry's hashes.
  if (!value.evidence.every(item => !isObject(item) || !has(item, 'hash') || (hashes as Json[]).includes(item.hash!))) return false
  if (value.valid_until !== null && !isTimestamp(value.valid_until)) return false
  if (!isTimestamp(value.created_at) || !isTimestamp(value.updated_at)) return false
  if (has(value, 'op') && !nonEmpty(value.op)) return false
  // A forgotten entry must already hold no text, or §6 redaction would change the replay.
  if (value.deleted === 'user' && (Object.keys(value.content).length > 0 || value.evidence.length > 0)) return false
  return true
}

function isDiaryFields(value: JsonObject): boolean {
  if (!isDay(value.day) || typeof value.text !== 'string') return false
  if (has(value, 'mood') && typeof value.mood !== 'string') return false
  return Array.isArray(value.sources) && value.sources.every(nonEmpty)
}

function isDiaryEntry(value: Json): value is JsonObject {
  if (!isObject(value) || !keysWithin(value, ['id', 'day', 'text', 'sources'], ['mood', 'generated_at', 'op'])) return false
  if (!nonEmpty(value.id) || !isDiaryFields(value)) return false
  if (has(value, 'generated_at') && !isTimestamp(value.generated_at)) return false
  return !has(value, 'op') || nonEmpty(value.op)
}

function isLifeRows(value: Json | undefined): value is JsonObject[] {
  return Array.isArray(value) && value.every(row =>
    isObject(row) && nonEmpty(row.id) && typeof row.version === 'number' && row.version >= 1)
}

function isLifeImport(value: Json | undefined): value is JsonObject {
  if (!isObject(value) || !keysWithin(value, ['state', 'receipts'])) return false
  const {state, receipts} = value
  if (!isObject(state) || !keysWithin(state, ['todos', 'ideas', 'goals', 'profile'])) return false
  if (!isLifeRows(state.todos) || !isLifeRows(state.ideas) || !isLifeRows(state.goals)) return false
  const profile = state.profile
  if (!isObject(profile) || !keysWithin(profile, ['about', 'version'])) return false
  if (typeof profile.about !== 'string' || typeof profile.version !== 'number' || profile.version < 0) return false
  return isObject(receipts) && Object.values(receipts).every(receipt =>
    isObject(receipt) && keysWithin(receipt, ['hash', 'result']) && isHash(receipt.hash) && isObject(receipt.result))
}

/** One item of an `import` body, as its validator takes it: a writer drops what would reject the whole op. */
export function importableMemory(value: Json): boolean { return isMemoryEntry(value) }
export function importableDiary(value: Json): boolean { return isDiaryEntry(value) }

function isImportBody(value: Json): value is JsonObject {
  if (!isObject(value) || !keysWithin(value, [], ['memory', 'life', 'diary']) || Object.keys(value).length === 0) return false
  if (has(value, 'memory') && !(Array.isArray(value.memory) && value.memory.every(isMemoryEntry))) return false
  if (has(value, 'life') && !isLifeImport(value.life)) return false
  if (has(value, 'diary')) {
    const diary = value.diary
    if (!isObject(diary) || !keysWithin(diary, ['entries', 'closed'])) return false
    if (!Array.isArray(diary.entries) || !diary.entries.every(isDiaryEntry)) return false
    if (!isObject(diary.closed) || !Object.entries(diary.closed).every(([day, flag]) => isDay(day) && flag === true)) return false
  }
  return true
}

/** 11-sync-spec §10: the joining device's own data, merged into an existing Space. */
function isMergeBody(value: Json): value is JsonObject {
  if (!isObject(value) || !keysWithin(value, [], ['memory', 'forgotten', 'life', 'diary', 'replace'])) return false
  if (!['memory', 'forgotten', 'life', 'diary'].some(key => has(value, key))) return false
  if (has(value, 'memory') && !(Array.isArray(value.memory) && value.memory.every(entry => isMemoryEntry(entry) && entry.deleted === null))) return false
  if (has(value, 'forgotten') && !(Array.isArray(value.forgotten) && value.forgotten.every(isHash))) return false
  const life = has(value, 'life') ? value.life : {}
  if (has(value, 'life')) {
    if (!isObject(life) || !keysWithin(life, [], ['todos', 'ideas', 'goals', 'about'])) return false
    for (const key of ['todos', 'ideas', 'goals']) if (has(life, key) && !isLifeRows(life[key])) return false
    if (has(life, 'about')) {
      const about = life.about
      if (!isObject(about) || !keysWithin(about, ['about', 'version'])) return false
      if (typeof about.about !== 'string' || typeof about.version !== 'number' || about.version < 1) return false
    }
  }
  const diary = has(value, 'diary') ? value.diary : {}
  if (has(value, 'diary')) {
    if (!isObject(diary) || !keysWithin(diary, [], ['entries', 'closed'])) return false
    if (has(diary, 'entries') && !(Array.isArray(diary.entries) && diary.entries.every(isDiaryEntry))) return false
    if (has(diary, 'closed') && !(isObject(diary.closed) && Object.entries(diary.closed).every(([day, flag]) => isDay(day) && flag === true))) return false
  }
  if (has(value, 'replace')) {
    // §10.2: every replacement names an item the body brings, with the base it was decided against.
    const replace = value.replace
    if (!isObject(replace) || !keysWithin(replace, [], ['memory', 'todos', 'ideas', 'goals', 'about', 'diary']) || Object.keys(replace).length === 0) return false
    const ids = (list: Json | undefined, key: string): Set<string> =>
      new Set(Array.isArray(list) ? list.map(item => (item as JsonObject)[key] as string) : [])
    const names = (map: Json | undefined, brought: Set<string>, base: (v: Json) => boolean): boolean =>
      isObject(map) && Object.keys(map).length > 0 && Object.entries(map).every(([key, v]) => brought.has(key) && base(v))
    const lifeObject = life as JsonObject, diaryObject = diary as JsonObject
    if (has(replace, 'memory') && !names(replace.memory, ids(value.memory, 'id'), nonEmpty)) return false
    for (const key of ['todos', 'ideas', 'goals']) {
      if (has(replace, key) && !names(replace[key], ids(lifeObject[key], 'id'), v => typeof v === 'number' && v >= 1)) return false
    }
    if (has(replace, 'about') && !(has(lifeObject, 'about') && typeof replace.about === 'number' && replace.about >= 1)) return false
    if (has(replace, 'diary') && !names(replace.diary, ids(diaryObject.entries, 'day'), nonEmpty)) return false
  }
  return true
}

/**
 * §10.3: two memories that say the same thing (no conflict). `hash`: `a`'s content was blanked by a pre-erase
 * (11 §9) and this is the hash of what it said, compared instead.
 */
function sameMemory(a: JsonObject, b: JsonObject, hash?: string): boolean {
  const content = hash === undefined ? equalJson(a.content!, b.content!) : fingerprint(b.content!) === hash
  return a.deleted === null && a.kind === b.kind && a.origin === b.origin && content && equalJson(a.valid_until ?? null, b.valid_until ?? null)
}

/** 11 §9: the comparison hash a pre-erase keeps for a blanked memory's content. */
export function erasedMemoryHash(content: Json): string {
  return fingerprint(content)
}

/** 11 §9: the comparison hash a pre-erase keeps for a blanked diary day's text. */
export function erasedDayHash(text: string): string {
  return h(text)
}

// ---- §5 rules ----

interface Rule {
  by: readonly By[]
  body: (body: Json) => boolean
  apply: (state: LedgerState, op: Op, erased?: Erased) => void
}

type Verdict = 'stale' | 'rejected' | 'unchanged' | 'write'

/** §5.1 decision table, rows 1-9 in order. */
function judge(state: LedgerState, body: JsonObject, by: By, sourceHashes: readonly string[], evidence: Json[]): Verdict {
  const id = body.entry as string
  const cur = has(state.entries, id) ? state.entries[id]! : null
  const guarded = by !== 'user'
  const live = cur !== null && cur.deleted === null
  const writer = by === 'user' ? 'user' : 'model'
  if (by === 'user' && body.origin !== 'stated') return 'rejected'
  if (cur !== null && cur.kind !== body.kind) return 'rejected'
  if (guarded && (body.base ?? null) !== (cur === null ? null : cur.op)) return 'stale'
  if (guarded && sourceHashes.some(hash => has(state.forgotten, hash))) return 'rejected'
  if (guarded && cur !== null && cur.deleted === 'user') return 'rejected'
  if (guarded && live && cur.written_by === 'user') return 'rejected'
  if (guarded && live && cur.origin === 'stated' && body.origin === 'inferred') return 'rejected'
  if (live && same(cur.content!, body.content!) && cur.origin === body.origin &&
    equalJson(cur.valid_until!, body.valid_until ?? null) && equalJson(cur.evidence!, evidence) && cur.written_by === writer) {
    return 'unchanged'
  }
  return 'write'
}

function mergeHashes(existing: Json | undefined, added: readonly string[]): string[] {
  const all = new Set([...(existing as string[] | undefined ?? []), ...added])
  return [...all].sort()
}

function write(state: LedgerState, op: Op, body: JsonObject, verdict: 'unchanged' | 'write', sourceHashes: readonly string[], evidence: Json[]): void {
  const id = body.entry as string
  const cur = has(state.entries, id) ? state.entries[id]! : null
  const hashes = mergeHashes(cur?.hashes, sourceHashes)
  if (verdict === 'unchanged') {
    Object.assign(cur!, {hashes, op: op.id})
    return
  }
  put(state.entries, id, {
    id,
    kind: body.kind!,
    origin: body.origin!,
    written_by: op.by === 'user' ? 'user' : 'model',
    deleted: null,
    content: body.content!,
    evidence,
    hashes,
    valid_until: body.valid_until ?? null,
    created_at: cur === null ? op.at : cur.created_at!,
    updated_at: op.at,
    op: op.id,
  })
}

function sourceHashesOf(evidence: Json[]): string[] {
  return evidence.flatMap(item => isObject(item) && isHash(item.hash) ? [item.hash] : [])
}

const RULES: Record<string, Rule> = {
  'entry.put': {
    by: ['user', 'model', 'system'],
    body: body => isPutBody(body, false),
    apply(state, op) {
      const body = op.body as JsonObject
      const evidence = body.evidence as Json[]
      const hashes = sourceHashesOf(evidence)
      const verdict = judge(state, body, op.by, hashes, evidence)
      if (verdict === 'stale' || verdict === 'rejected') fail(verdict)
      write(state, op, body, verdict, hashes, evidence)
    },
  },
  'entry.forget': {
    by: ['user'],
    body: body => isObject(body) && keysWithin(body, ['entry']) && nonEmpty(body.entry),
    apply(state, op) {
      const id = (op.body as JsonObject).entry as string
      const cur = has(state.entries, id) ? state.entries[id]! : fail('not_found')
      if (cur.deleted === 'user') return
      for (const hash of cur.hashes as string[]) put(state.forgotten, hash, true)
      Object.assign(cur, {content: {}, evidence: [], deleted: 'user', written_by: 'user', updated_at: op.at, op: op.id})
    },
  },
  'entry.retire': {
    by: ['model', 'system'],
    body: body => isObject(body) && keysWithin(body, ['entry', 'base']) && nonEmpty(body.entry) && nonEmpty(body.base),
    apply(state, op) {
      const body = op.body as JsonObject
      const id = body.entry as string
      const cur = has(state.entries, id) ? state.entries[id]! : fail('not_found')
      if (cur.deleted !== null || cur.written_by === 'user' || cur.op !== body.base) fail('rejected')
      Object.assign(cur, {content: {}, evidence: [], deleted: 'system', updated_at: op.at, op: op.id})
    },
  },
  'extract.commit': {
    by: ['model'],
    body: isCommitBody,
    apply(state, op) {
      const body = op.body as JsonObject
      const sources = body.sources as JsonObject[]
      // §5.4 rule 1: any receipted source rejects the whole batch.
      if (sources.some(source => has(state.receipts, source.ref as string))) fail('receipted')
      const hashOf = new Map(sources.map(source => [source.ref as string, source.hash as string]))
      const judged = (body.puts as JsonObject[]).map(item => {
        // §5.4: stored evidence takes its hash from the named source.
        const evidence: Json[] = (item.evidence as JsonObject[]).map(e => ({...e, hash: hashOf.get(e.ref as string)!}))
        const hashes = sourceHashesOf(evidence)
        return {item, evidence, hashes, verdict: judge(state, item, 'model', hashes, evidence)}
      })
      // §5.4 rule 3: one stale put rejects the batch and leaves no receipts.
      if (judged.some(entry => entry.verdict === 'stale')) fail('stale')
      for (const {item, evidence, hashes, verdict} of judged) {
        if (verdict === 'unchanged' || verdict === 'write') write(state, op, item, verdict, hashes, evidence)
      }
      for (const source of sources) put(state.receipts, source.ref as string, op.id)
    },
  },
  'life.apply': {
    by: ['user', 'model', 'system'],
    body: body => isObject(body) && keysWithin(body, ['request', 'input']) && nonEmpty(body.request) && isObject(body.input),
    apply(state, op) {
      const body = op.body as JsonObject
      const request = body.request as string
      const input = body.input as JsonObject
      const hash = fingerprint(input)
      if (has(state.life_receipts, request)) {
        if (state.life_receipts[request]!.hash !== hash) fail('op_id_conflict')
        return
      }
      const result = reduceLife(state.life, input, {request, at: op.at, byUser: op.by === 'user'})
      put(state.life_receipts, request, {hash, result})
    },
  },
  'diary.write': {
    by: ['model'],
    body: body => isObject(body) && keysWithin(body, ['day', 'text', 'sources', 'generated_at'], ['mood']) &&
      isDiaryFields(body) && isTimestamp(body.generated_at),
    apply(state, op) {
      const body = op.body as JsonObject
      const day = body.day as string
      if (has(state.diary.closed, day) || has(state.diary.entries, day)) fail('day_taken')
      put(state.diary.entries, day, {id: `diary:${day}`, ...body, op: op.id})
    },
  },
  'diary.delete': {
    by: ['user'],
    body: body => isObject(body) && keysWithin(body, ['day']) && isDay(body.day),
    apply(state, op) {
      const day = (op.body as JsonObject).day as string
      delete state.diary.entries[day]
      put(state.diary.closed, day, true)
    },
  },
  'diary.drop': {
    by: ['system'],
    body: body => isObject(body) && keysWithin(body, ['day', 'write']) && isDay(body.day) && nonEmpty(body.write),
    apply(state, op) {
      const body = op.body as JsonObject
      const day = body.day as string
      if (!has(state.diary.entries, day) || state.diary.entries[day]!.op !== body.write) fail('not_that_write')
      delete state.diary.entries[day]
    },
  },
  import: {
    by: ['system'],
    body: isImportBody,
    apply(state, op) {
      const body = op.body as JsonObject
      const memory = (body.memory ?? []) as JsonObject[]
      const ids = memory.map(entry => entry.id as string)
      if (new Set(ids).size !== ids.length || ids.some(id => has(state.entries, id))) fail('memory_conflict')
      const life = body.life as JsonObject | undefined
      if (life !== undefined) {
        const current = state.life
        if (current.todos.length + current.ideas.length + current.goals.length > 0 || current.profile.version !== 0 ||
          Object.keys(state.life_receipts).length > 0) {
          fail('life_not_empty')
        }
      }
      const diary = body.diary as {entries: JsonObject[], closed: Record<string, true>} | undefined
      if (diary !== undefined) {
        const days = [...diary.entries.map(entry => entry.day as string), ...Object.keys(diary.closed)]
        if (new Set(days).size !== days.length) fail('diary_overlap')
        if (days.some(day => has(state.diary.entries, day) || has(state.diary.closed, day))) fail('diary_conflict')
      }
      for (const entry of memory) {
        put(state.entries, entry.id as string, {...entry, op: op.id})
        if (entry.deleted === 'user') for (const hash of entry.hashes as string[]) put(state.forgotten, hash, true)
      }
      if (life !== undefined) {
        state.life = life.state as unknown as LifeState
        for (const [request, receipt] of Object.entries(life.receipts as JsonObject)) put(state.life_receipts, request, receipt as JsonObject)
      }
      if (diary !== undefined) {
        for (const entry of diary.entries) put(state.diary.entries, entry.day as string, {...entry, op: op.id})
        for (const day of Object.keys(diary.closed)) put(state.diary.closed, day, true)
      }
    },
  },
  // 11-sync-spec §10.4. No side wins by default: the joining device's body says what replaces what (against a
  // base), identical items are skipped, and every other collision keeps both sides.
  merge: {
    by: ['system'],
    body: isMergeBody,
    apply(state, op, erased) {
      const body = op.body as JsonObject
      const replace = (body.replace ?? {}) as Record<string, Json>
      const replaces = (key: string, id: string): Json | undefined => {
        const map = replace[key] as Record<string, Json> | undefined
        return map !== undefined && has(map, id) ? map[id] : undefined
      }
      const forked = (id: string): string => `${id}~${op.id}`
      // 11 §9: an item a pre-erase blanked compares by the hash of what it said, while its op still wrote it.
      const blanked = (key: 'memory' | 'diary', id: string, cur: JsonObject): string | undefined => {
        const map = erased?.[key]
        return map !== undefined && has(map, id) && map[id]!.op === cur.op ? map[id]!.hash : undefined
      }
      for (const hash of (body.forgotten ?? []) as string[]) put(state.forgotten, hash, true)
      const seen = new Set<string>()
      for (const entry of (body.memory ?? []) as JsonObject[]) {
        const id = entry.id as string
        if (seen.has(id)) continue
        seen.add(id)
        if ((entry.hashes as string[]).some(hash => has(state.forgotten, hash))) continue
        const cur = has(state.entries, id) ? state.entries[id]! : null
        if (cur === null) put(state.entries, id, {...entry, op: op.id})
        else if (sameMemory(cur, entry, blanked('memory', id, cur))) continue
        else if (replaces('memory', id) === cur.op) put(state.entries, id, {...entry, op: op.id})
        else if (!has(state.entries, forked(id))) put(state.entries, forked(id), {...entry, id: forked(id), op: op.id})
      }
      const life = (body.life ?? {}) as JsonObject
      for (const key of ['todos', 'ideas', 'goals'] as const) {
        const rows = state.life[key]
        const taken = new Set<string>()
        for (const row of (life[key] ?? []) as JsonObject[]) {
          const id = row.id as string
          if (taken.has(id)) continue
          taken.add(id)
          const at = rows.findIndex(item => item.id === id)
          if (at < 0) { rows.push(row); continue }
          const cur = rows[at]!
          if (equalJson(cur, row)) continue
          if (replaces(key, id) === cur.version) rows[at] = {...row, version: Math.max(cur.version as number, row.version as number) + 1}
          else if (!rows.some(item => item.id === forked(id))) rows.push({...row, id: forked(id)})
        }
      }
      const about = life.about as {about: string, version: number} | undefined
      const profile = state.life.profile as {about: string, version: number}
      if (about !== undefined && about.about !== profile.about) {
        if (profile.version === 0) state.life.profile = {about: about.about, version: about.version}
        else {
          const version = Math.max(profile.version, about.version) + 1
          const text = replace.about === profile.version ? about.about : `${profile.about}\n\n${about.about}`
          state.life.profile = {about: text, version}
        }
      }
      const diary = (body.diary ?? {}) as {entries?: JsonObject[], closed?: Record<string, true>}
      const days = state.diary.entries, closed = state.diary.closed
      for (const day of Object.keys(diary.closed ?? {})) if (!has(days, day)) put(closed, day, true)
      const written = new Set<string>()
      for (const entry of diary.entries ?? []) {
        const day = entry.day as string
        if (written.has(day)) continue
        written.add(day)
        const cur = has(days, day) ? days[day]! : null
        if (cur !== null) {
          const hash = blanked('diary', day, cur)
          if (hash === undefined ? cur.text === entry.text : erasedDayHash(entry.text as string) === hash) continue
        }
        const base = replaces('diary', day)
        if (cur === null || base === cur.op) {
          put(days, day, {...entry, op: op.id})
        } else {
          const sources = [...(cur.sources as Json[])]
          for (const source of entry.sources as Json[]) if (!sources.some(item => equalJson(item, source))) sources.push(source)
          put(days, day, {...cur, text: `${cur.text as string}\n\n${entry.text as string}`, sources, op: op.id})
        }
        delete closed[day]
      }
    },
  },
}

/**
 * Rules that refuse (throw) only before their first write, and whose writes cannot throw: they apply to the replay's
 * own state in place. Copying the whole state for every op made a replay, and so every append, cost its length times
 * the state's size. `life.apply` (its reducer checks as it goes) and `merge` keep working on a copy.
 */
const CHECKS_FIRST = new Set(['entry.put', 'entry.forget', 'entry.retire', 'extract.commit', 'diary.write', 'diary.delete', 'diary.drop', 'import'])

/** 11-sync-spec §1: ledger format version. v1.1 ops plus `merge`, decided item by item (§10). */
export const LEDGER_VERSION = 3

// ---- §7.1 checkpoints ----

/** Seen ids per device as sorted, disjoint, non-touching closed ranges of n. */
export type Seen = Record<string, [number, number][]>

/**
 * 11 §9: local only, never sent or shown. For each item a pre-erase blanked in the checkpoint: the op that wrote it
 * then and the hash of what it said, so a `merge` compares with the item as the Space has it.
 */
export interface ErasedItem {op: string, hash: string}
export interface Erased {memory?: Record<string, ErasedItem>, diary?: Record<string, ErasedItem>}

export interface Checkpoint {
  state: LedgerState
  seen: Seen
  erased?: Erased
}

/** `checkpoint` without its local `erased` table (11 §9): what may be sent, shown or exported. */
export function withoutErased(checkpoint: Checkpoint): Checkpoint {
  if (checkpoint.erased === undefined) return checkpoint
  const {erased: _erased, ...rest} = checkpoint
  return rest
}

function isErased(value: Json | undefined): boolean {
  if (!isObject(value) || !keysWithin(value, [], ['memory', 'diary'])) return false
  const items = (map: Json | undefined, key: (id: string) => boolean): boolean => map === undefined || (isObject(map) &&
    Object.entries(map).every(([id, item]) => key(id) && isObject(item) && keysWithin(item, ['op', 'hash']) && nonEmpty(item.op) && isHash(item.hash)))
  return items(value.memory, id => id !== '') && items(value.diary, isDay)
}

export function emptyCheckpoint(space: string): Checkpoint {
  return {state: emptyState(space), seen: {}}
}

const DEVICE = /^[A-Za-z0-9_-]{1,200}$/

function inRanges(ranges: readonly (readonly [number, number])[] | undefined, n: number): boolean {
  if (ranges === undefined) return false
  let lo = 0
  let hi = ranges.length - 1
  while (lo <= hi) {
    const mid = (lo + hi) >> 1
    const [start, end] = ranges[mid]!
    if (n < start) hi = mid - 1
    else if (n > end) lo = mid + 1
    else return true
  }
  return false
}

function seenHas(seen: Seen, op: {device: string, n: number}): boolean {
  return has(seen, op.device) && inRanges(seen[op.device], op.n)
}

/** `seen` plus `added` (device, n) pairs, in canonical form. */
function seenWith(seen: Seen, added: readonly {device: string, n: number}[]): Seen {
  const byDevice = new Map<string, number[]>()
  for (const {device, n} of added) {
    const list = byDevice.get(device) ?? []
    list.push(n)
    byDevice.set(device, list)
  }
  const out: Seen = {}
  for (const device of Object.keys(seen)) put(out, device, seen[device]!.map(([a, b]) => [a, b] as [number, number]))
  for (const [device, ns] of byDevice) {
    const ranges: [number, number][] = [...(has(out, device) ? out[device]! : []), ...ns.map(n => [n, n] as [number, number])]
    ranges.sort((a, b) => a[0] - b[0])
    const merged: [number, number][] = []
    for (const [a, b] of ranges) {
      const last = merged[merged.length - 1]
      if (last !== undefined && a <= last[1] + 1) last[1] = Math.max(last[1], b)
      else merged.push([a, b])
    }
    put(out, device, merged)
  }
  return out
}

function isSeen(value: Json | undefined): value is JsonObject {
  if (!isObject(value)) return false
  return Object.entries(value).every(([device, ranges]) => {
    if (!DEVICE.test(device) || !Array.isArray(ranges) || ranges.length === 0) return false
    let previous = -1
    for (const range of ranges) {
      if (!Array.isArray(range) || range.length !== 2) return false
      const [a, b] = range
      if (typeof a !== 'number' || typeof b !== 'number' || !Number.isSafeInteger(a) || !Number.isSafeInteger(b)) return false
      if (a < 1 || b < a || a <= previous + 1) return false
      previous = b
    }
    return true
  })
}

/** §7.1: a checkpoint read back from storage holds for `space`. */
export function isCheckpoint(space: string, value: unknown): value is Checkpoint {
  if (!isObject(value) || !keysWithin(value, ['state', 'seen'], ['erased'])) return false
  if (has(value, 'erased') && !isErased(value.erased)) return false
  const {state, seen} = value
  // The state may nest one level deeper than an op.
  if (!isObject(state) || !isJson(state, 0) || !isSeen(seen)) return false
  if (!keysWithin(state, ['space', 'entries', 'forgotten', 'receipts', 'life', 'life_receipts', 'diary', 'dropped'])) return false
  if (state.space !== space) return false
  const {entries, forgotten, receipts, diary, dropped} = state
  if (typeof dropped !== 'number' || dropped < 0) return false
  if (!isObject(entries) || !Object.entries(entries).every(([id, entry]) =>
    isMemoryEntry(entry) && has(entry, 'op') && entry.id === id)) return false
  if (!isObject(forgotten) || !Object.entries(forgotten).every(([hash, flag]) => isHash(hash) && flag === true)) return false
  if (!isObject(receipts) || !Object.entries(receipts).every(([ref, op]) => ref !== '' && nonEmpty(op))) return false
  if (!isLifeImport({state: state.life ?? null, receipts: state.life_receipts ?? null})) return false
  if (!isObject(diary) || !keysWithin(diary, ['entries', 'closed'])) return false
  if (!isObject(diary.entries) || !Object.entries(diary.entries).every(([day, entry]) =>
    isDiaryEntry(entry) && has(entry, 'op') && entry.day === day)) return false
  return isObject(diary.closed) && Object.entries(diary.closed).every(([day, flag]) => isDay(day) && flag === true)
}

/**
 * One op (envelope checked, not seen before) on `state`: the state to go on with and whether its rule refused it.
 * A CHECKS_FIRST rule works on `state` itself; any other on a copy, so a refusal leaves `state` as it was.
 */
function applyOne(state: LedgerState, op: Op, erased: Erased | undefined): {state: LedgerState, refused: boolean} {
  try {
    const rule = has(RULES, op.type) ? RULES[op.type]! : null
    if (rule === null) return {state, refused: false}
    if (!rule.by.includes(op.by) || !rule.body(op.body)) return {state, refused: true}
    if (CHECKS_FIRST.has(op.type)) {
      rule.apply(state, op, erased)
      return {state, refused: false}
    }
    const next = copy(state)
    rule.apply(next, op, erased)
    return {state: next, refused: false}
  } catch {
    // A §3 step-6 refusal (Rejected) or a value too deep to inspect.
    return {state, refused: true}
  }
}

/**
 * Rules whose every accepted op changes the state (each writes its own new op id, or adds or removes a diary day), so
 * a writer need not compare whole states to tell an applied op from an unchanged one.
 */
const ALWAYS_CHANGES = new Set(['entry.put', 'entry.retire', 'diary.write', 'diary.drop'])

/** Whether `advance` takes ops of this type. */
export const advances = (type: string): boolean => ALWAYS_CHANGES.has(type)

/**
 * The single writer's step (09 §7): `op`, a new op of this device, applied to `checkpoint` in place, as replayFrom
 * would apply it. 'applied': the checkpoint moved and the state changed. 'dropped': refused, the checkpoint is as it
 * was. null: an op this step does not take (another type, malformed or seen already), the checkpoint untouched: use
 * replayFrom. The caller owns `checkpoint` (a copy of anything it shows). Never throws.
 */
export function advance(checkpoint: Checkpoint, raw: Op): 'applied' | 'dropped' | null {
  try {
    if (!ALWAYS_CHANGES.has(raw.type)) return null
    const op = envelope(raw)
    if (op === null || seenHas(checkpoint.seen, op)) return null
    if (applyOne(checkpoint.state, op, checkpoint.erased).refused) return 'dropped'
    checkpoint.seen = seenWith(checkpoint.seen, [op])
    return 'applied'
  } catch {
    return null
  }
}

/**
 * §7.1: continue from `checkpoint` with `ops` in the order given and return the
 * new checkpoint. Pure: `checkpoint` is not modified. Never throws.
 */
export function replayFrom(checkpoint: Checkpoint, ops: unknown): Checkpoint {
  let state = copy(checkpoint.state)
  let dropped = state.dropped
  const fresh = new Set<string>()
  const added: {device: string, n: number}[] = []
  for (const raw of Array.isArray(ops) ? ops as unknown[] : []) {
    try {
      const op = envelope(raw)
      if (op === null) {
        dropped = Math.min(dropped + 1, Number.MAX_SAFE_INTEGER)
        continue
      }
      if (fresh.has(op.id) || seenHas(checkpoint.seen, op)) continue
      fresh.add(op.id)
      added.push({device: op.device, n: op.n})
      const step = applyOne(state, op, checkpoint.erased)
      state = step.state
      if (step.refused) dropped = Math.min(dropped + 1, Number.MAX_SAFE_INTEGER)
    } catch {
      // A §3 step-6 refusal (Rejected) or a value too deep to inspect: replay never throws.
      dropped = Math.min(dropped + 1, Number.MAX_SAFE_INTEGER)
    }
  }
  state.dropped = dropped
  // 11 §9: `erased` goes along unchanged; an entry a later op rewrote no longer matches its op.
  const next: Checkpoint = {state, seen: seenWith(checkpoint.seen, added)}
  if (checkpoint.erased !== undefined) next.erased = checkpoint.erased
  return next
}

/** §3 + §5: fold `ops` in the order given. Never throws. */
export function replay(space: string, ops: unknown): LedgerState {
  return replayFrom(emptyCheckpoint(space), ops).state
}

function redactEvidence(evidence: Json | undefined): Json[] {
  return (evidence as JsonObject[]).map(item => {
    const {quote: _quote, ...rest} = item
    return rest
  })
}

function redactPut(item: JsonObject): JsonObject {
  return {...item, content: {}, evidence: redactEvidence(item.evidence)}
}

/** §3 step 1: the op with a sound envelope, else null. Never throws. */
export function opEnvelope(raw: unknown): Op | null {
  try {
    return envelope(raw)
  } catch {
    return null
  }
}

/** §3 steps 1 and 5: a sound envelope, an allowed `by` and a well-shaped body. Never throws. */
export function isValidOp(raw: unknown): boolean {
  return validOp(raw) !== null
}

/** §3 steps 1 and 5: a sound envelope, an allowed `by` and a well-shaped body. */
function validOp(raw: unknown): Op | null {
  try {
    const op = envelope(raw)
    if (op === null || !has(RULES, op.type)) return null
    const rule = RULES[op.type]!
    return rule.by.includes(op.by) && rule.body(op.body) ? op : null
  } catch {
    return null
  }
}

/**
 * §6: a pure log -> log function. Every valid op that wrote an entry (or diary
 * day) before a later effective entry.forget (or diary.delete) of it loses its
 * text, and an effective diary.drop blanks that day's text in the earlier op its
 * `write` names. Invalid ops are returned untouched. Never throws; idempotent.
 */
/**
 * 11 §10.4: replaying `list` from `base`, for each `merge` replay applies (by op index): the id each merged memory
 * landed under (its own or `<id>~<op>`; absent when skipped) and the diary days it wrote; `heads`, the checkpoint it
 * was replayed from; `kept`, the items a merge compared with (`<op> <entry id>` or `<op> @<day>`, the op that wrote the
 * Space's item at the time): blanking those would change the comparison. Their text leaves with the compaction the
 * erase triggers (§9).
 */
interface MergeReplay {
  landed: Map<number, {memory: Map<string, string>, days: Set<string>}>
  heads: Map<number, Checkpoint>
  kept: Set<string>
}

function mergeReplay(list: unknown[], valid: (Op | null)[], base: Checkpoint): MergeReplay {
  const out: MergeReplay = {landed: new Map(), heads: new Map(), kept: new Set()}
  if (!valid.some(op => op?.type === 'merge')) return out
  let head = base
  for (const [index, raw] of list.entries()) {
    const op = valid[index]
    // §3 step 2, §7.1: a merge whose id replay has already taken does nothing.
    const isMerge = op?.type === 'merge' && !seenHas(head.seen, op)
    const body = isMerge ? op!.body as JsonObject : {}
    const memory = (body.memory ?? []) as JsonObject[]
    const diary = ((body.diary as JsonObject | undefined)?.entries ?? []) as JsonObject[]
    if (isMerge) {
      const entries = head.state.entries, days = head.state.diary.entries
      for (const entry of memory) if (has(entries, entry.id as string)) out.kept.add(`${entries[entry.id as string]!.op as string} ${entry.id as string}`)
      for (const entry of diary) if (has(days, entry.day as string)) out.kept.add(`${days[entry.day as string]!.op as string} @${entry.day as string}`)
      out.heads.set(index, head)
    }
    head = replayFrom(head, [raw])
    if (!isMerge) continue
    const entries = head.state.entries, days = head.state.diary.entries
    const landedMemory = new Map<string, string>()
    for (const entry of memory) {
      const id = entry.id as string, forked = `${id}~${op!.id}`
      if (has(entries, id) && entries[id]!.op === op!.id) landedMemory.set(id, id)
      else if (has(entries, forked) && entries[forked]!.op === op!.id) landedMemory.set(id, forked)
    }
    const landedDays = new Set<string>()
    for (const entry of diary) if (has(days, entry.day as string) && days[entry.day as string]!.op === op!.id) landedDays.add(entry.day as string)
    out.landed.set(index, {memory: landedMemory, days: landedDays})
  }
  return out
}

/** 11 §10.4: where replay put things, not what they say: every item's id with the op that wrote it. */
function landing(state: LedgerState): string {
  const life = state.life
  return JSON.stringify({
    memory: Object.keys(state.entries).sort().map(id => [id, state.entries[id]!.op]),
    life: (['todos', 'ideas', 'goals'] as const).map(key => (life[key] as JsonObject[]).map(row => row.id)),
    about: (life.profile as {version: number}).version,
    diary: Object.keys(state.diary.entries).sort().map(day => [day, state.diary.entries[day]!.op]),
  })
}

/**
 * §6: blank the text a later effective forget, delete or drop erases, so that replaying the result from `base` gives
 * the same state as replaying `ops`. `base` is the checkpoint `ops` follow (or only its `seen`, for logs without a
 * `merge`): a `merge` decides by comparing with the state before it (11 §10.4).
 */
export function redact(ops: unknown, base: Checkpoint | Seen = {}): unknown[] {
  if (!Array.isArray(ops)) return []
  const list = ops as unknown[]
  // A checkpoint-shaped base that does not hold is the empty checkpoint; anything else is a `seen` (or none).
  const state = isObject(base as Json) ? (base as JsonObject).state : undefined
  const space = isObject(state) ? state.space : undefined
  const checkpoint: Checkpoint = isObject(state)
    ? typeof space === 'string' && isCheckpoint(space, base) ? base as Checkpoint : emptyCheckpoint('')
    : {state: emptyState(''), seen: isSeen(base as Json) ? base as Seen : {}}
  const seen = checkpoint.seen
  const valid = list.map(validOp)
  const merges = mergeReplay(list, valid, checkpoint)
  const kept = (op: Op, item: string): boolean => merges.kept.has(`${op.id} ${item}`)
  // A forget/delete only triggers redaction when replay would apply it: its id
  // must not have been taken by an earlier envelope-valid op (§3 step 2).
  const taken = new Set<string>()
  const triggers = list.map((raw, index) => {
    let op: Op | null = null
    try {
      op = envelope(raw)
    } catch {
      op = null
    }
    if (op === null) return false
    const id = op.id
    // §7.1: an id the checkpoint has seen is not a first occurrence either.
    const first = !taken.has(id) && !seenHas(seen, op)
    taken.add(id)
    const type = valid[index]?.type
    return first && (type === 'entry.forget' || type === 'diary.delete' || type === 'diary.drop')
  })
  const forgotten = new Set<string>()
  const closed = new Set<string>()
  // "<op id> <day>" pairs named by an effective diary.drop.
  const dropped = new Set<string>()
  const named = (op: Op, day: Json | undefined): boolean => dropped.has(`${op.id} ${day as string}`)
  const erasedDay = (op: Op, day: Json | undefined): boolean => (closed.has(day as string) || named(op, day)) && !kept(op, `@${day as string}`)
  const erasedEntry = (op: Op, id: string): boolean => forgotten.has(id) && !kept(op, id)
  const out = list.slice()
  for (let index = list.length - 1; index >= 0; index -= 1) {
    const op = valid[index]
    if (op === null || op === undefined) continue
    const body = op.body as JsonObject
    if (triggers[index]) {
      if (op.type === 'entry.forget') forgotten.add(body.entry as string)
      else if (op.type === 'diary.delete') closed.add(body.day as string)
      else dropped.add(`${body.write as string} ${body.day as string}`)
      continue
    }
    if (op.type === 'entry.put' && erasedEntry(op, body.entry as string)) {
      out[index] = {...op, body: redactPut(body)}
    } else if (op.type === 'extract.commit' && (body.puts as JsonObject[]).some(item => erasedEntry(op, item.entry as string))) {
      out[index] = {...op, body: {...body, puts: (body.puts as JsonObject[]).map(item => erasedEntry(op, item.entry as string) ? redactPut(item) : item)}}
    } else if (op.type === 'diary.write' && erasedDay(op, body.day)) {
      out[index] = {...op, body: {...body, text: ''}}
    } else if (op.type === 'import' || op.type === 'merge') {
      const memory = body.memory as JsonObject[] | undefined
      const diary = body.diary as {entries?: JsonObject[], closed?: JsonObject} | undefined
      // 11 §10.4: a merged item is erased where replay put it (its own id or `<id>~<op>`) and only where the merge
      // wrote it: a skipped copy is not the Space's item.
      const landed = op.type === 'merge' ? merges.landed.get(index) ?? {memory: new Map<string, string>(), days: new Set<string>()} : null
      const gone = (entry: JsonObject): boolean => {
        const at = landed === null ? entry.id as string : landed.memory.get(entry.id as string)
        return at !== undefined && erasedEntry(op, at)
      }
      const blank = (day: Json | undefined): boolean => (landed === null || landed.days.has(day as string)) && erasedDay(op, day)
      const touchesMemory = memory?.some(gone) ?? false
      const touchesDiary = diary?.entries?.some(entry => blank(entry.day)) ?? false
      if (!touchesMemory && !touchesDiary) continue
      const next: JsonObject = {...body}
      if (memory !== undefined) next.memory = memory.map(entry => gone(entry) ? redactPut(entry) : entry)
      if (diary?.entries !== undefined) {
        next.diary = {...diary, entries: diary.entries.map(entry => blank(entry.day) ? {...entry, text: ''} : entry)}
      }
      const redacted = {...op, body: next}
      // 11 §10.4: a merge that would land differently with its copies blank (one now equal to the item it meets, or
      // to a fork it made itself) keeps them; their text leaves with the compaction the erase triggers (§9).
      const head = landed === null ? undefined : merges.heads.get(index)
      if (head !== undefined && landing(replayFrom(head, [list[index]]).state) !== landing(replayFrom(head, [redacted]).state)) continue
      out[index] = redacted
    }
  }
  return out
}
