import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {z} from 'zod'
import type {LedgerDatabase} from '../memory-ledger/store.js'
import {HubFailure} from '../ledger-v2/hub-client.js'
import {ChainFailure} from '../ledger-v2/member-chain.js'
import {SpaceLedger, writeFileAtomic} from '../ledger-v2/space-ledger.js'
import {decodeInvitation, encodeInvitation, FileBindingStore, joinCode, SpaceSync, type PendingJoin, type SpaceSyncContext} from '../ledger-v2/space-sync.js'
import type {Jwk, JsonRecord} from '../ledger-v2/sync-crypto.js'
import {attachSpaceLedger} from './space-mirror.js'

// 13-desktop-spec §6: the desktop's Space, owned by the memory worker next to the database (the single writer of the
// ledger file). Network calls run here too; while a sync round is out, local revisions wait in the mirror (13 §3.1).

const LOCAL_SPACE = 'desktop'
const actionSchema = z.discriminatedUnion('action', [
  z.object({action: z.literal('status')}).strict(),
  z.object({action: z.literal('create'), hubUrl: z.url(), bootstrapToken: z.string().min(1).max(512).optional()}).strict(),
  z.object({action: z.literal('invite')}).strict(),
  z.object({action: z.literal('requests')}).strict(),
  z.object({action: z.literal('admit'), device: z.string().min(1).max(200)}).strict(),
  z.object({action: z.literal('remove'), device: z.string().min(1).max(200)}).strict(),
  z.object({action: z.literal('join'), invitation: z.string().min(1).max(4096)}).strict(),
  z.object({action: z.literal('join_poll')}).strict(),
  z.object({action: z.literal('join_cancel')}).strict(),
  z.object({action: z.literal('recover'), hubUrl: z.url(), hubSpace: z.string().min(1).max(256), code: z.string().min(1).max(64)}).strict(),
  z.object({action: z.literal('sync')}).strict(),
  z.object({action: z.literal('leave')}).strict(),
  // S7: 'auto' or a member's device id; the settings log carries it to the other devices as `background.owner`.
  z.object({action: z.literal('owner'), preference: z.string().min(1).max(200)}).strict(),
])
export type DesktopSpaceAction = z.infer<typeof actionSchema>

export interface DesktopSpaceHost {
  /** Runs one memory operation of the worker's store (inbound pass, purges), under its usual locks. */
  memory(operation: 'space_ledger' | 'purge', input: unknown): unknown
  database(): LedgerDatabase | undefined
}

export class DesktopSpace {
  readonly ledger: SpaceLedger
  sync: SpaceSync | null = null
  private pending: PendingJoin | null = null
  /** Secrets of the invitations this device made, to show the six digits of a request (12 §1.3). */
  private readonly invitations = new Map<string, string>()
  private readonly context: SpaceSyncContext
  private timer: ReturnType<typeof setInterval> | null = null
  private debounce: ReturnType<typeof setTimeout> | null = null

  constructor(readonly directory: string, private readonly host: DesktopSpaceHost) {
    this.context = {store: new FileBindingStore(join(directory, 'bindings')), directory}
    this.ledger = new SpaceLedger(join(directory, 'ledger.json'), LOCAL_SPACE)
  }

  open(db: LedgerDatabase): void {
    this.sync = SpaceSync.load(LOCAL_SPACE, this.context)
    if (this.sync !== null) this.sync.ownerPreference = this.ownerPreference()
    this.ledger.syncSetup = this.sync
    this.ledger.open()
    // A binding next to a local (version 2) ledger: the app stopped between binding and `startSync`. The creator adopts
    // its own data as the genesis; a device that joined or recovered starts from the hub and merges (as `bind` would).
    if (this.sync !== null && this.ledger.available && this.ledger.syncLedger === null) {
      this.ledger.startSync(this.sync, this.sync.chain.creator !== this.sync.device)
    }
    attachSpaceLedger(db, this.ledger.available ? this.ledger : null)
    this.ledger.onChange(() => this.written())
    this.schedule()
  }

  close(db: LedgerDatabase | undefined): void {
    if (this.timer !== null) clearInterval(this.timer)
    if (this.debounce !== null) clearTimeout(this.debounce)
    this.timer = this.debounce = null
    if (db !== undefined) attachSpaceLedger(db, null)
  }

  private schedule(): void {
    if (this.timer !== null) clearInterval(this.timer)
    this.timer = null
    if (this.sync === null) return
    this.timer = setInterval(() => void this.round(), 60_000)
    this.timer.unref()
    void this.round()
  }

  private written(): void {
    if (this.sync === null || this.ledger.syncLedger?.hasUnsent !== true || this.debounce !== null) return
    this.debounce = setTimeout(() => {
      this.debounce = null
      void this.round()
    }, 2_000)
    this.debounce.unref()
  }

  /** One sync round, then the inbound pass and the purges it asks for (13 §3.2-§3.3). */
  async round(): Promise<{health: string, error: string | null}> {
    const sync = this.sync
    if (sync === null) return {health: 'local', error: null}
    // The Space's `background.owner` setting arrives through the settings log (personal-agent/space-logs.ts).
    sync.ownerPreference = this.ownerPreference()
    await sync.syncLedger(this.ledger)
    if (sync.removed) {
      this.ledger.stopSync()
      SpaceSync.unbind(LOCAL_SPACE, this.context.store, this.directory)
      this.sync = null
      this.schedule()
    }
    this.pull()
    return {health: sync.health, error: sync.lastError}
  }

  private pull(): void {
    if (this.host.database() === undefined) return
    const {purge} = this.host.memory('space_ledger', {action: 'pull'}) as {purge: string[]}
    for (const entryId of purge) {
      const db = this.host.database()!
      const row = db.prepare('SELECT MAX(revision) revision FROM memory_revisions WHERE entry_id=?').get(entryId)
      const prefix = /^personal:[a-f0-9]{64}:/u.exec(entryId)?.[0]
      if (row?.revision === null || row?.revision === undefined || prefix === undefined) continue
      try {
        this.host.memory('purge', {entry_prefix: prefix, request_id: `space-forget:${entryId}:${String(row.revision)}`, selection: {kind: 'entry', id: entryId, expected_revision: Number(row.revision)}})
      } catch {
        // A purge blocked by pending hand edits retries on the next round: the mirror still disagrees.
      }
    }
    if (purge.length > 0) this.host.memory('space_ledger', {action: 'pull'})
  }

  status(): JsonRecord {
    const sync = this.sync
    if (sync === null) return {mode: 'local', available: this.ledger.available, joining: this.pending !== null, ...(this.pending ? {code: this.pending.code} : {})}
    return {
      mode: 'synced', hub: sync.hubUrl, space: sync.hubSpace, device: sync.device, health: sync.health, error: sync.lastError,
      lastSynced: sync.lastSynced?.toISOString() ?? null, epoch: sync.chain.epoch,
      members: [...sync.chain.members.keys()], unsent: this.ledger.syncLedger?.hasUnsent ?? false,
      owner: {preference: sync.ownerPreference, extraction: sync.ownerOf('extraction'), all: sync.ownerOf('all')},
      seen: Object.fromEntries([...sync.lastSeen].map(([d, v]) => [d, {at: new Date(v.at).toISOString(), kind: v.kind}])),
    }
  }

  /** The desktop's Space actions (13 §6). Failures come back as `{error}`, never as a thrown store error. */
  async action(input: unknown): Promise<JsonRecord> {
    const parsed = actionSchema.safeParse(input)
    if (!parsed.success) return {error: 'invalid_action'}
    try {
      return await this.run(parsed.data)
    } catch (error) {
      if (error instanceof HubFailure || error instanceof ChainFailure) return {error: error.code}
      return {error: error instanceof Error && /^[a-z_]+$/u.test(error.message) ? error.message : 'space_action_failed'}
    }
  }

  private async run(value: DesktopSpaceAction): Promise<JsonRecord> {
    switch (value.action) {
      case 'status':
        return this.status()
      case 'create': {
        if (this.sync !== null) return {error: 'space_already_synced'}
        const {sync, code} = await SpaceSync.create({localSpace: LOCAL_SPACE, hubUrl: value.hubUrl, ...(value.bootstrapToken ? {bootstrapToken: value.bootstrapToken} : {}), ...this.context})
        this.bind(sync, false)
        await this.round()
        // The recovery code is shown once and never stored (S2 board A).
        return {...this.status(), recoveryCode: code}
      }
      case 'invite': {
        const invitation = await this.requireSync().invite()
        this.invitations.set(invitation.id, invitation.secret)
        return {invitation: encodeInvitation(invitation)}
      }
      case 'requests': {
        const sync = this.requireSync()
        const requests = await sync.joinRequests()
        const secret = (r: JsonRecord): string | undefined => this.invitations.get(typeof r.invitationId === 'string' ? r.invitationId : '') ?? [...this.invitations.values()].at(-1)
        return {requests: requests.map(r => {
          const known = secret(r)
          return {device: r.device as string, ...(known === undefined ? {} : {code: joinCode(known, r.signingPublicKey as Jwk, r.encryptionPublicKey as Jwk)})}
        })}
      }
      case 'admit': {
        const sync = this.requireSync()
        const request = (await sync.joinRequests()).find(r => r.device === value.device)
        if (request === undefined) return {error: 'request_not_found'}
        await sync.admit(request)
        return this.status()
      }
      case 'remove':
        await this.requireSync().remove(value.device)
        await this.round()
        return this.status()
      case 'join': {
        if (this.sync !== null) return {error: 'space_already_synced'}
        const invitation = decodeInvitation(value.invitation)
        if (invitation === null) return {error: 'invalid_invitation'}
        this.pending = await SpaceSync.requestJoin(invitation)
        return {code: this.pending.code}
      }
      case 'join_poll': {
        const pending = this.pending
        if (pending === null) return {error: 'not_joining'}
        const sync = await pending.poll({localSpace: LOCAL_SPACE, ...this.context})
        // Cancelled while the answer was on its way: drop the binding so the Space is not joined behind the user's back.
        if (this.pending !== pending) {
          if (sync !== null) SpaceSync.unbind(LOCAL_SPACE, this.context.store, this.directory)
          return {error: 'not_joining'}
        }
        if (sync === null) return {admitted: false, code: pending.code}
        this.pending = null
        this.bind(sync, true)
        await this.round()
        return {admitted: true, ...this.status()}
      }
      case 'join_cancel':
        this.pending = null
        return this.status()
      case 'recover': {
        if (this.sync !== null) return {error: 'space_already_synced'}
        const sync = await SpaceSync.recover({localSpace: LOCAL_SPACE, hubUrl: value.hubUrl, hubSpace: value.hubSpace, code: value.code, ...this.context})
        this.bind(sync, true)
        await this.round()
        return this.status()
      }
      case 'sync':
        return {...await this.round(), ...this.status()}
      case 'owner':
        if (value.preference !== 'auto' && this.sync?.chain.members.has(value.preference) !== true) return {error: 'not_a_member'}
        writeFileAtomic(join(this.directory, 'owner-preference.json'), JSON.stringify({preference: value.preference}))
        if (this.sync !== null) this.sync.ownerPreference = value.preference
        return this.status()
      case 'leave':
        if (this.sync === null) return this.status()
        this.ledger.stopSync()
        SpaceSync.unbind(LOCAL_SPACE, this.context.store, this.directory)
        this.sync = null
        this.schedule()
        return this.status()
    }
  }

  private requireSync(): SpaceSync {
    if (this.sync === null) throw new Error('space_not_synced')
    return this.sync
  }

  /** `join`: start from the hub and merge this device's own data once read (11 §10). */
  private ownerPreference(): string {
    try {
      const v = JSON.parse(readFileSync(join(this.directory, 'owner-preference.json'), 'utf8')) as {preference?: unknown}
      return typeof v.preference === 'string' ? v.preference : 'auto'
    } catch {
      return 'auto'
    }
  }

  private bind(sync: SpaceSync, join: boolean): void {
    sync.ownerPreference = this.ownerPreference()
    this.sync = sync
    this.ledger.startSync(sync, join)
    this.schedule()
  }
}
