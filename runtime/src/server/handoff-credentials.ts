/**
 * 17 §5 for a shared-root `nearside-server` turn: the desktop main process owns this device's synced credentials (its
 * saved keys, ChatGPT accounts), so while it is closed the turn works from the snapshot the desktop handed over in
 * handoff-credentials.json, and queues what the Space writes in handoff-credentials.pending.json for the desktop to
 * store (sealed, in its own settings) when it opens. Both files are private, like handoff.env next to them.
 */
import {randomBytes} from 'node:crypto'
import {chmodSync, existsSync, readFileSync, renameSync, unlinkSync, writeFileSync} from 'node:fs'
import {join} from 'node:path'
import type {Obj} from '../ledger-v2/op-log.js'
import {credentialKind, type LocalCredentials} from '../ledger-v2/credentials-log.js'
import type {SpaceCredentials} from '../personal-agent/space-logs.js'

export const HANDOFF_CREDENTIALS = 'handoff-credentials.json'
export const HANDOFF_CREDENTIALS_PENDING = 'handoff-credentials.pending.json'

type Values = Record<string, {kind: string, value: Obj} | null>
const object = (v: unknown): v is Obj => v !== null && typeof v === 'object' && !Array.isArray(v)

function localValues(v: unknown): LocalCredentials {
  const out: LocalCredentials = {}
  if (!object(v)) return out
  for (const [id, entry] of Object.entries(v)) {
    if (object(entry) && typeof entry.kind === 'string' && credentialKind(id) === entry.kind && object(entry.value)) out[id] = {kind: entry.kind, value: entry.value}
  }
  return out
}

function writePrivate(path: string, value: unknown): void {
  const temporary = `${path}.${randomBytes(6).toString('hex')}.tmp`
  try {
    writeFileSync(temporary, JSON.stringify(value), {mode: 0o600, flag: 'wx'})
    chmodSync(temporary, 0o600)
    renameSync(temporary, path)
  } catch (error) {
    try { unlinkSync(temporary) } catch { /* nothing written */ }
    throw error
  }
}

function readJson(path: string): unknown {
  try { return JSON.parse(readFileSync(path, 'utf8')) as unknown } catch { return undefined }
}

/** Null when the desktop handed over no snapshot: credentials then wait for the desktop, as before. */
export function handoffCredentials(home: string, key: Buffer): SpaceCredentials | null {
  const snapshotPath = join(home, HANDOFF_CREDENTIALS), pendingPath = join(home, HANDOFF_CREDENTIALS_PENDING)
  if (!existsSync(snapshotPath)) return null
  const snapshot = readJson(snapshotPath)
  if (!object(snapshot)) return null
  let local = localValues(snapshot.values)
  const unmanaged: ReadonlySet<string> = new Set(Array.isArray(snapshot.unmanaged)
    ? snapshot.unmanaged.filter((id): id is string => typeof id === 'string' && credentialKind(id) !== null) : [])
  // Writes the desktop has not stored yet are this device's values too.
  const queued = readJson(pendingPath)
  const writes: Values[] = object(queued) && Array.isArray(queued.writes) ? (queued.writes.filter(object) as unknown[] as Values[]) : []
  const apply = (values: Values): void => {
    const next = {...local}
    for (const [id, entry] of Object.entries(values)) {
      if (unmanaged.has(id)) continue
      if (entry === null) delete next[id]
      else if (object(entry) && credentialKind(id) === entry.kind && object(entry.value)) next[id] = {kind: entry.kind, value: entry.value}
    }
    local = next
  }
  for (const values of writes) apply(values)
  return {
    key,
    binding: {
      read: () => Promise.resolve(structuredClone(local)),
      write: values => {
        // Pending first: if the snapshot write fails, the desktop still gets the change on its next start.
        writes.push(values)
        writePrivate(pendingPath, {writes})
        apply(values)
        writePrivate(snapshotPath, {values: local, unmanaged: [...unmanaged]})
        return Promise.resolve()
      },
      unmanaged: () => unmanaged,
    },
    ready: () => true,
    // Nothing on this device changes credentials by itself while the desktop is closed.
    subscribe: () => () => undefined,
  }
}
