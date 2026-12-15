import {createHash} from 'node:crypto'
import {z} from 'zod'
import type {LedgerDatabase} from '../memory-ledger/store.js'
import {canonicalJson} from '../text/canonical-json.js'
import {equalJson, type Json, type JsonObject} from '../ledger-v2/primitives.js'
import {importableDiary, importableMemory, type LedgerState} from '../ledger-v2/replay.js'
import type {LedgerAppend, LedgerOpSpec, SpaceLedger} from '../ledger-v2/space-ledger.js'
import {diaryText} from './diary.js'
import {queueMemoryFiles} from './file-authority.js'
import {processingGrantSchema} from './source-state.js'
import {EntryRevisionSchema, EvidenceRecordSchema, type EntryRevision} from './store.js'

// 13-desktop-spec.md §3: the desktop memory on the Space ledger. The ledger is the authority for the Space's personal
// memory and diary; the SQLite revisions (and the Markdown files projected from them) are this device's working copy.
// Local writes become ledger ops before their transaction commits (outbound); ledger changes from other devices are
// written back as revisions (inbound). `space_mirror` remembers, per entry, the revision and the ledger op that are
// known to agree, so neither direction echoes the other.

/** 13 §2: the entry kinds that live in the ledger. Workspace kinds stay device-local (D17); life kinds wait on §4. */
export const SPACE_KINDS = new Set(['fact', 'preference', 'plan', 'concern', 'commitment', 'entity', 'topic', 'soul'])
const HEX64 = /^[0-9a-f]{64}$/u
const ledgers = new WeakMap<LedgerDatabase, SpaceLedger>()
const configSchema = z.object({prefix: z.string().regex(/^personal:[a-f0-9]{64}:$/u), grant: processingGrantSchema.nullable()}).strict()
type Config = z.infer<typeof configSchema>

export function attachSpaceLedger(db: LedgerDatabase, ledger: SpaceLedger | null): void {
  if (ledger === null) ledgers.delete(db)
  else ledgers.set(db, ledger)
}

export function spaceLedgerOf(db: LedgerDatabase): SpaceLedger | null {
  const ledger = ledgers.get(db)
  return ledger?.available === true && !ledger.busy ? ledger : null
}

/** The ops that erase text (11 §9). */
const ERASING = new Set(['entry.forget', 'diary.delete'])

/** A purge whose forget has not reached the ledger yet: written in the purge's transaction, sent by the next outbound pass. */
const PURGE_PENDING = -2

export function initializeSpaceMirror(db: LedgerDatabase): void {
  db.exec(`CREATE TABLE IF NOT EXISTS space_mirror(entry_id TEXT PRIMARY KEY,revision INTEGER NOT NULL,op TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS space_mirror_config(slot INTEGER PRIMARY KEY CHECK(slot=1),payload_json TEXT NOT NULL);`)
}

function readConfig(db: LedgerDatabase): Config | null {
  const row = db.prepare('SELECT payload_json FROM space_mirror_config WHERE slot=1').get()
  return row ? configSchema.parse(JSON.parse(String(row.payload_json))) : null
}

/** An op id read from the ledger state ('' when absent). */
const opOf = (value: Json | undefined): string => typeof value === 'string' ? value : ''
const sha256 = (text: string): string => createHash('sha256').update(text).digest('hex')
const iso = (value: unknown): string => {
  const time = typeof value === 'string' ? Date.parse(value) : Number.NaN
  return new Date(Number.isFinite(time) ? time : 0).toISOString()
}

/** §2 value domain of the ledger (09): integers only, no undefined. Fractions are dropped, not rounded. */
function ledgerJson(value: unknown): Json | undefined {
  if (value === null || typeof value === 'boolean' || typeof value === 'string') return value
  if (typeof value === 'number') return Number.isSafeInteger(value) ? value : undefined
  if (Array.isArray(value)) return value.map(ledgerJson).filter((item): item is Json => item !== undefined)
  if (typeof value === 'object') {
    const out: JsonObject = {}
    for (const [key, item] of Object.entries(value)) {
      const converted = ledgerJson(item)
      if (converted !== undefined) out[key] = converted
    }
    return out
  }
  return undefined
}

function latest(db: LedgerDatabase, entryId: string): EntryRevision | null {
  const row = db.prepare('SELECT payload_json FROM memory_revisions WHERE entry_id=? ORDER BY revision DESC LIMIT 1').get(entryId)
  return row ? EntryRevisionSchema.parse(JSON.parse(String(row.payload_json))) : null
}

function mirrored(db: LedgerDatabase, entryId: string): {revision: number, op: string} | null {
  const row = db.prepare('SELECT revision,op FROM space_mirror WHERE entry_id=?').get(entryId)
  return row ? {revision: Number(row.revision), op: String(row.op)} : null
}

function remember(db: LedgerDatabase, entryId: string, revision: number, op: string): void {
  db.prepare('INSERT INTO space_mirror VALUES(?,?,?) ON CONFLICT(entry_id) DO UPDATE SET revision=excluded.revision,op=excluded.op').run(entryId, revision, op)
}

/** 13 §2.3: evidence goes out as reference and hash only; quotes and raw text stay on this device. */
function evidenceOf(db: LedgerDatabase, refs: readonly string[]): JsonObject[] {
  return refs.map(ref => {
    const row = db.prepare('SELECT hash FROM memory_evidence WHERE id=?').get(ref)
    const hash = row ? String(row.hash) : ''
    return HEX64.test(hash) ? {ref, hash} : {ref}
  })
}

function diaryOp(row: EntryRevision, state: LedgerState, day: string): LedgerOpSpec | null {
  const current = state.diary.entries[day]
  if (row.op === 'tombstone') {
    if (row.written_by === 'user_correction') return state.diary.closed[day] === true ? null : {type: 'diary.delete', by: 'user', body: {day}}
    return current === undefined ? null : {type: 'diary.drop', by: 'system', body: {day, write: current.op as string}}
  }
  // 09 §5.6: the first diary of a day wins; a day already written or closed is not offered again.
  if (current !== undefined || state.diary.closed[day] === true || typeof row.content.text !== 'string') return null
  const sources = Array.isArray(row.content.sources) ? row.content.sources.filter((item): item is string => typeof item === 'string' && item !== '') : []
  return {type: 'diary.write', by: 'model', body: {day, text: diaryText(row.content.text), sources, generated_at: iso(row.content.generated_at ?? row.recorded_at)}}
}

function entryOp(db: LedgerDatabase, row: EntryRevision, state: LedgerState, id: string): LedgerOpSpec | null {
  const current = state.entries[id]
  const byUser = row.written_by === 'user_correction'
  if (row.op === 'tombstone') {
    if (byUser) return current === undefined || current.deleted === 'user' ? null : {type: 'entry.forget', by: 'user', body: {entry: id}}
    if (current?.deleted !== null || current.written_by === 'user') return null
    return {type: 'entry.retire', by: 'model', body: {entry: id, base: current.op as string}}
  }
  const body: JsonObject = {
    entry: id, kind: row.kind, origin: row.origin, content: ledgerJson(row.content) as JsonObject,
    evidence: evidenceOf(db, row.evidence_refs), valid_until: row.valid_until === null ? null : iso(row.valid_until),
  }
  // The ledger already holds this revision as it is (sent before, then the app stopped before the mirror recorded it;
  // the op may still wait for the hub): nothing to send, or every open would append it once more.
  if (current !== undefined && current.deleted === null && current.kind === row.kind && current.origin === row.origin &&
    current.written_by === (byUser ? 'user' : 'model') && equalJson(current.content!, body.content!) &&
    equalJson(current.evidence!, body.evidence!) && equalJson(current.valid_until ?? null, body.valid_until!)) return null
  if (!byUser && current !== undefined) body.base = current.op as string
  return {type: 'entry.put', by: byUser ? 'user' : 'model', body, at: iso(row.recorded_at)}
}

/**
 * Outbound (13 §3.1): every revision of a ledger kind that the mirror has not seen becomes one ledger op. It runs after
 * the local transaction committed, in its own: a revision or purge not yet marked as seen is the pending marker, so a
 * crash or failure before or after the append only means the next pass sends it (again; a repeat is harmless).
 * A refused op leaves the ledger's version standing: the next inbound pass writes it back.
 */
export function sendPending(db: LedgerDatabase): void {
  if (spaceLedgerOf(db) === null || readConfig(db) === null) return
  db.exec('BEGIN IMMEDIATE')
  try {
    mirrorOutbound(db)
    db.exec('COMMIT')
  } catch {
    // The local write already committed; what was not marked as sent is retried by the next pass.
    db.exec('ROLLBACK')
  }
}

function mirrorOutbound(db: LedgerDatabase): void {
  const ledger = spaceLedgerOf(db)
  const config = ledger === null ? null : readConfig(db)
  if (ledger === null || config === null) return
  const rows = db.prepare(`SELECT r.payload_json FROM memory_revisions r
    JOIN (SELECT entry_id,MAX(revision) revision FROM memory_revisions WHERE entry_id>=? AND entry_id<? GROUP BY entry_id) l USING(entry_id,revision)
    LEFT JOIN space_mirror m ON m.entry_id=r.entry_id WHERE m.revision IS NOT r.revision ORDER BY r.entry_id`)
    .all(config.prefix, config.prefix + '\u{10ffff}').map(row => EntryRevisionSchema.parse(JSON.parse(String(row.payload_json))))
  const pendingPurges = db.prepare('SELECT entry_id FROM space_mirror WHERE revision=?').all(PURGE_PENDING).map(row => String(row.entry_id))
  for (const entryId of pendingPurges) sendPurge(db, ledger, config, entryId)
  // Each row is a different entry or day, so every op is decided against the state before the pass and all of them go
  // in one append: a backlog of hundreds (a first open after memory moved in) costs one write, not one each.
  const state = ledger.state()
  const sends: {row: EntryRevision, id: string, diary: string | null, spec: LedgerOpSpec | null}[] = []
  for (const row of rows) {
    const id = row.entry_id.slice(config.prefix.length)
    const diary = row.kind === 'diary' && id.startsWith('diary:') ? id.slice('diary:'.length) : null
    if (diary === null && !SPACE_KINDS.has(row.kind)) {
      // Device-local kinds (13 §2.1) are marked seen so later passes skip them.
      remember(db, row.entry_id, row.revision, '')
      continue
    }
    sends.push({row, id, diary, spec: diary !== null ? diaryOp(row, state, diary) : entryOp(db, row, state, id)})
  }
  // The user's forgets and deleted days go first, on their own: if one fails, nothing after it is written (an erase
  // that did not reach the disk stays in force in memory, and must not carry puts along with it).
  const erases = sends.flatMap(send => send.spec !== null && ERASING.has(send.spec.type) ? [send.spec] : [])
  const others = sends.flatMap(send => send.spec !== null && !ERASING.has(send.spec.type) ? [send.spec] : [])
  // Each erase is its own write, as one that fails part way must not take back the text an earlier one blanked.
  const outcomes = new Map<LedgerOpSpec, LedgerAppend>()
  for (const batch of [...erases.map(spec => [spec]), others]) {
    if (batch.length > 0) ledger.appendAll(batch).forEach((result, index) => outcomes.set(batch[index]!, result))
  }
  const after = ledger.state()
  for (const {row, id, diary, spec} of sends) {
    const applied = spec !== null && outcomes.get(spec)!.outcome !== 'dropped'
    const op = diary !== null ? after.diary.entries[diary]?.op : after.entries[id]?.op
    // Agreement is recorded only when the ledger took this revision (or already held it): otherwise inbound restores.
    remember(db, row.entry_id, row.revision, applied || spec === null ? opOf(op) : '')
  }
}

/** 13 §3.3: marks purged entries for the outbound pass, inside the purge's own transaction. */
export function markPurgePending(db: LedgerDatabase, entryIds: Iterable<string>): void {
  const config = readConfig(db)
  if (config === null) return
  for (const entryId of entryIds) if (entryId.startsWith(config.prefix)) remember(db, entryId, PURGE_PENDING, '')
}

/** Outbound for a permanent purge (13 §3.3): the purged entries are forgotten in the Space too. */
export function mirrorPurge(db: LedgerDatabase, entryIds: readonly string[]): void {
  markPurgePending(db, entryIds)
  sendPending(db)
}

function sendPurge(db: LedgerDatabase, ledger: SpaceLedger, config: Config, entryId: string): void {
  const id = entryId.slice(config.prefix.length)
  const state = ledger.state()
  if (id.startsWith('diary:')) {
    const day = id.slice('diary:'.length)
    if (state.diary.closed[day] !== true) ledger.append({type: 'diary.delete', by: 'user', body: {day}})
  } else if (state.entries[id] !== undefined && state.entries[id].deleted !== 'user') {
    ledger.append({type: 'entry.forget', by: 'user', body: {entry: id}})
  }
  const after = ledger.state()
  remember(db, entryId, -1, opOf(id.startsWith('diary:') ? after.diary.entries[id.slice(6)]?.op : after.entries[id]?.op))
}

function spaceEvidence(db: LedgerDatabase, config: Config, id: string, item: JsonObject): string {
  const sourceId = `${config.prefix}space:ledger`
  const evidenceId = `${config.prefix}space:e:${sha256(`${id}\u0000${opOf(item.op)}`)}`
  const content = (item.content ?? {}) as JsonObject
  const text = typeof content.text === 'string' ? content.text : typeof item.text === 'string' ? item.text : null
  const at = iso(item.updated_at ?? item.generated_at)
  const record = EvidenceRecordSchema.parse({
    id: evidenceId, source_id: sourceId, source_kind: item.written_by === 'user' ? 'user_correction' : 'conversation',
    locator: id, observed_at: at, recorded_at: at, raw_text: text, hash: sha256(canonicalJson(item)),
    trust: item.origin === 'inferred' || item.day !== undefined ? 'trusted_system' : 'trusted_user',
  })
  db.prepare('INSERT OR IGNORE INTO memory_evidence(id,source_id,hash,payload_json) VALUES(?,?,?,?)').run(record.id, record.source_id, record.hash, canonicalJson(record))
  // 13 §2.4: processing consent is Space-level: the Space's own data may be used as this device's memories are.
  if (config.grant !== null) db.prepare('INSERT INTO source_grants(source_id,payload_json) VALUES(?,?) ON CONFLICT(source_id) DO UPDATE SET payload_json=excluded.payload_json').run(sourceId, canonicalJson(config.grant))
  return evidenceId
}

function writeRevision(db: LedgerDatabase, revision: Omit<EntryRevision, 'revision' | 'supersedes'>, current: EntryRevision | null, op: string): void {
  const next = EntryRevisionSchema.parse({...revision, revision: (current?.revision ?? 0) + 1, supersedes: current?.revision ?? null})
  db.prepare('INSERT INTO memory_revisions VALUES(?,?,?)').run(next.entry_id, next.revision, canonicalJson(next))
  db.prepare('DELETE FROM memory_vectors WHERE entry_id=?').run(next.entry_id)
  remember(db, next.entry_id, next.revision, op)
  queueMemoryFiles(db)
}

const DESKTOP_KINDS = new Set([...SPACE_KINDS, 'memory_summary'])

/** A local revision or purge the outbound pass has not sent yet: inbound leaves it for the next send to settle. */
const unsent = (known: {revision: number} | null, current: EntryRevision | null): boolean =>
  known?.revision === PURGE_PENDING || (current !== null && known?.revision !== current.revision)

/**
 * Inbound (13 §3.2): writes the ledger's entries and diary days that changed elsewhere into this device's revisions.
 * An entry with a local change still unsent (the outbound pass failed) is skipped, not overwritten: once sent, the
 * ledger's conflict rules decide it and a later pass writes back the outcome.
 * Returns the entries the user forgot on another device: the caller purges them locally (13 §3.3).
 */
export function mirrorInbound(db: LedgerDatabase): string[] {
  const ledger = spaceLedgerOf(db)
  const config = ledger === null ? null : readConfig(db)
  if (ledger === null || config === null) return []
  const state = ledger.state()
  const purge: string[] = []
  for (const [id, entry] of Object.entries(state.entries)) {
    const kind = entry.kind as string
    if (!DESKTOP_KINDS.has(kind) || id.startsWith('diary:')) continue
    const entryId = config.prefix + id
    const known = mirrored(db, entryId)
    if (known?.op === entry.op) continue
    const current = latest(db, entryId)
    if (unsent(known, current)) continue
    if (current !== null && current.kind !== kind) {
      remember(db, entryId, current.revision, opOf(entry.op))
      continue
    }
    if (entry.deleted === 'user') {
      if (current !== null && current.op !== 'tombstone') purge.push(entryId)
      else remember(db, entryId, current?.revision ?? -1, opOf(entry.op))
      continue
    }
    if (entry.deleted === 'system') {
      if (current === null || current.op === 'tombstone') remember(db, entryId, current?.revision ?? -1, opOf(entry.op))
      else writeRevision(db, {...current, written_by: 'merge', op: 'tombstone', content: {}, recorded_at: iso(entry.updated_at)}, current, opOf(entry.op))
      continue
    }
    writeRevision(db, {
      entry_id: entryId, kind, origin: entry.origin as 'stated' | 'inferred',
      written_by: entry.written_by === 'user' ? 'user_correction' : 'merge',
      evidence_refs: [spaceEvidence(db, config, id, entry)], entity_refs: current?.entity_refs ?? [],
      content: entry.content as EntryRevision['content'], valid_until: (entry.valid_until as string | null) ?? null,
      op: current === null || current.op === 'tombstone' ? 'add' : 'update', recorded_at: iso(entry.updated_at),
    }, current, opOf(entry.op))
  }
  const days = new Set([...Object.keys(state.diary.entries), ...Object.keys(state.diary.closed)])
  for (const row of db.prepare("SELECT DISTINCT entry_id FROM memory_revisions WHERE entry_id>=? AND entry_id<?").all(`${config.prefix}diary:`, `${config.prefix}diary:\u{10ffff}`)) {
    days.add(String(row.entry_id).slice(`${config.prefix}diary:`.length))
  }
  for (const day of days) {
    const entryId = `${config.prefix}diary:${day}`
    const entry = state.diary.entries[day]
    const op = entry === undefined ? (state.diary.closed[day] === true ? `closed:${day}` : '') : opOf(entry.op)
    const known = mirrored(db, entryId)
    if (known === null && op === '') continue
    if (known?.op === op) continue
    const current = latest(db, entryId)
    if (unsent(known, current)) continue
    if (entry === undefined) {
      if (known === null || current === null || current.op === 'tombstone') {
        remember(db, entryId, current?.revision ?? -1, op)
        continue
      }
      if (state.diary.closed[day] === true) {
        purge.push(entryId)
        continue
      }
      writeRevision(db, {...current, written_by: 'merge', op: 'tombstone', content: {}, recorded_at: new Date().toISOString()}, current, op)
      continue
    }
    // A diary this device wrote for the same day before it heard of the Space's is replaced: first wins (09 §5.6).
    const sources = (entry.sources as string[]).slice(0, 16)
    writeRevision(db, {
      entry_id: entryId, kind: 'diary', origin: 'inferred', written_by: 'merge',
      evidence_refs: [spaceEvidence(db, config, `diary:${day}`, entry)], entity_refs: [],
      content: {text: entry.text as string, day, basis: [], sources: sources.length > 0 ? sources : ['space:ledger'], generated_at: iso(entry.generated_at)},
      valid_until: null, op: current === null || current.op === 'tombstone' ? 'add' : 'update', recorded_at: iso(entry.generated_at),
    }, current, op)
  }
  return purge
}

/** Marks a locally purged entry as agreeing with the ledger's forget. */
export function mirrorPurged(db: LedgerDatabase, entryId: string): void {
  const ledger = spaceLedgerOf(db)
  const config = ledger === null ? null : readConfig(db)
  if (ledger === null || config === null) return
  const id = entryId.slice(config.prefix.length)
  const state = ledger.state()
  const op = id.startsWith('diary:') ? (state.diary.closed[id.slice(6)] === true ? `closed:${id.slice(6)}` : '') : opOf(state.entries[id]?.op)
  remember(db, entryId, -1, op)
}

/**
 * 13 §5 (S5c): the first time this device's memory meets an empty ledger, all of it goes in as one `import` op. Only
 * what the ledger can hold goes: workspace and life kinds stay out, a revision that does not convert is skipped.
 */
export function importIntoLedger(db: LedgerDatabase): number {
  const ledger = spaceLedgerOf(db)
  const config = ledger === null ? null : readConfig(db)
  if (ledger === null || config === null || ledger.local.desktop_import === true) return 0
  const state = ledger.state()
  if (Object.keys(state.entries).length > 0 || Object.keys(state.diary.entries).length > 0) {
    ledger.setLocal('desktop_import', true)
    return 0
  }
  const rows = db.prepare(`SELECT r.payload_json FROM memory_revisions r
    JOIN (SELECT entry_id,MAX(revision) revision FROM memory_revisions WHERE entry_id>=? AND entry_id<? GROUP BY entry_id) l USING(entry_id,revision)
    ORDER BY r.entry_id`).all(config.prefix, config.prefix + '\u{10ffff}').map(row => EntryRevisionSchema.parse(JSON.parse(String(row.payload_json))))
  const created = new Map<string, string>()
  for (const row of db.prepare('SELECT entry_id,MIN(revision) revision FROM memory_revisions WHERE entry_id>=? AND entry_id<? GROUP BY entry_id').all(config.prefix, config.prefix + '\u{10ffff}')) {
    const first = db.prepare('SELECT payload_json FROM memory_revisions WHERE entry_id=? AND revision=?').get(String(row.entry_id), Number(row.revision))
    if (first) created.set(String(row.entry_id), iso(EntryRevisionSchema.parse(JSON.parse(String(first.payload_json))).recorded_at))
  }
  const memory: JsonObject[] = []
  const entries: JsonObject[] = []
  const closed: Record<string, true> = {}
  const imported: EntryRevision[] = []
  for (const row of rows) {
    const id = row.entry_id.slice(config.prefix.length)
    if (row.kind === 'diary' && id.startsWith('diary:')) {
      const day = id.slice('diary:'.length)
      // A day the person deleted stays deleted in the Space (a later write for it is refused there too).
      if (row.op === 'tombstone') {
        if (/^\d{4}-\d{2}-\d{2}$/u.test(day)) {closed[day] = true;imported.push(row)}
        continue
      }
      if (typeof row.content.text !== 'string') continue
      const sources = Array.isArray(row.content.sources) ? row.content.sources.filter((item): item is string => typeof item === 'string' && item !== '') : []
      const entry: JsonObject = {id: `diary:${day}`, day, text: diaryText(row.content.text), sources, generated_at: iso(row.content.generated_at ?? row.recorded_at)}
      // One entry the ledger would refuse must not take the whole import with it.
      if (!importableDiary(entry)) continue
      entries.push(entry)
      imported.push(row)
      continue
    }
    if (!SPACE_KINDS.has(row.kind) || row.op === 'tombstone') continue
    const evidence = evidenceOf(db, row.evidence_refs)
    const hashes = [...new Set(evidence.flatMap(item => typeof item.hash === 'string' ? [item.hash] : []))].sort()
    const entry: JsonObject = {
      id, kind: row.kind, origin: row.origin, written_by: row.written_by === 'user_correction' ? 'user' : 'model', deleted: null,
      content: ledgerJson(row.content) as JsonObject, evidence, hashes, valid_until: row.valid_until === null ? null : iso(row.valid_until),
      created_at: created.get(row.entry_id) ?? iso(row.recorded_at), updated_at: iso(row.recorded_at),
    }
    if (!importableMemory(entry)) continue
    memory.push(entry)
    imported.push(row)
  }
  const body: JsonObject = {}
  if (memory.length > 0) body.memory = memory
  if (entries.length > 0 || Object.keys(closed).length > 0) body.diary = {entries, closed}
  if (Object.keys(body).length > 0) {
    const result = ledger.append({type: 'import', by: 'system', body})
    // Not applied (the ledger took other ops meanwhile, or refused it): the next pass decides again.
    if (result.outcome !== 'applied') return 0
    for (const row of imported) remember(db, row.entry_id, row.revision, row.op === 'tombstone' ? `closed:${row.entry_id.slice(config.prefix.length + 'diary:'.length)}` : result.id)
  }
  ledger.setLocal('desktop_import', true)
  return imported.length
}

/** `space_ledger` memory operation: configuration from the resource and the inbound pass after a sync round (`memoryOperation` sends what is pending first). */
export function spaceMirrorOperation(db: LedgerDatabase, input: unknown): unknown {
  const value = z.discriminatedUnion('action', [
    z.object({action: z.literal('configure'), prefix: configSchema.shape.prefix, grant: processingGrantSchema.nullable()}).strict(),
    z.object({action: z.literal('pull')}).strict(),
  ]).parse(input)
  if (value.action === 'configure') {
    db.prepare('INSERT INTO space_mirror_config VALUES(1,?) ON CONFLICT(slot) DO UPDATE SET payload_json=excluded.payload_json').run(canonicalJson({prefix: value.prefix, grant: value.grant}))
    // The grant changes with the models (one set up after the Space synced, another chat model): entries already
    // mirrored are not written again, so refresh the Space source's grant (once it has one) here. Only a change rewrites it, and then the
    // grant trigger queues that source's evidence for indexing again.
    if (value.grant !== null) db.prepare('UPDATE source_grants SET payload_json=? WHERE source_id=? AND payload_json<>?').run(canonicalJson(value.grant), `${value.prefix}space:ledger`, canonicalJson(value.grant))
    return {imported: importIntoLedger(db)}
  }
  return {purge: mirrorInbound(db)}
}
