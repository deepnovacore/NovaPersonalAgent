import {BroadcastChannel} from 'node:worker_threads'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {z} from 'zod'
import type {LedgerDatabase} from '../memory-ledger/store.js'
import {HubClient, HubFailure} from '../ledger-v2/hub-client.js'
import {DeviceCallError, DeviceCalls} from '../ledger-v2/device-calls.js'
import {LiveChannel, logHintChannel} from '../ledger-v2/live-channel.js'
import {ServedCallForwarder} from '../ledger-v2/served-calls.js'
import {ChainFailure} from '../ledger-v2/member-chain.js'
import {readOwnerPreferences, writeOwnerPreferences} from '../ledger-v2/background-owner.js'
import {SpaceLedger} from '../ledger-v2/space-ledger.js'
import {decodeInvitation, encodeInvitation, FileBindingStore, joinCode, SpaceSync, type PendingJoin, type SpaceSyncContext} from '../ledger-v2/space-sync.js'
import type {Jwk, JsonRecord, JsonValue} from '../ledger-v2/sync-crypto.js'
import {attachSpaceLedger} from './space-mirror.js'
import {extractionOff} from '../personal-agent/settings-sync.js'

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
  // Board official-hub-1205: delete the Space from the server, then leave; only as its last member.
  z.object({action: z.literal('erase')}).strict(),
  z.object({action: z.literal('recovery_saved')}).strict(),
  // Board official-hub-1205 A⑥: does an address answer like a hub, before the user keeps it.
  z.object({action: z.literal('probe'), hubUrl: z.url()}).strict(),
  // S7: 'auto' or a member's device id; the settings log carries it to the other devices as `background.owner`.
  z.object({action: z.literal('owner'), preference: z.string().min(1).max(200), work: z.enum(['extraction', 'all']).optional()}).strict(),
  // 15 §P3: one call on another online device (12 §7.1), for the main thread's conversation loop.
  z.object({action: z.literal('call'), to: z.string().min(1).max(256), method: z.string().min(1).max(64), params: z.json(), timeoutMs: z.number().int().min(1).max(600_000).optional()}).strict(),
])
export type DesktopSpaceAction = z.infer<typeof actionSchema>

export interface DesktopSpaceHost {
  /** Runs one memory operation of the worker's store (inbound pass, purges), under its usual locks. */
  memory(operation: 'space_ledger' | 'purge', input: unknown): unknown
  database(): LedgerDatabase | undefined
}

const RECOVERY_KEY = 'recovery-code'

export class DesktopSpace {
  readonly ledger: SpaceLedger
  sync: SpaceSync | null = null
  private pending: PendingJoin | null = null
  /** Bumped by `join` and `join_cancel`: a join request answered after a cancel is dropped, not adopted. */
  private joinTicket = 0
  /**
   * The new Space's recovery code until the page confirms it saved (board official-hub-1205 A④: a card on the devices
   * page, after the first device joined). Kept with the device keys in the binding store, so a restart before it is
   * saved does not lose it.
   */
  private get recoveryCode(): string | null {return this.context.store.read(RECOVERY_KEY)}
  private set recoveryCode(code: string | null) {this.context.store.write(RECOVERY_KEY, code)}
  /** Secrets of the invitations this device made, to show the six digits of a request (12 §1.3). */
  private readonly invitations = new Map<string, string>()
  private readonly context: SpaceSyncContext
  private timer: ReturnType<typeof setInterval> | null = null
  private debounce: ReturnType<typeof setTimeout> | null = null
  /** 12 §7: "new entry" hints start a round at once; the minute timer stays as the fallback. */
  private live: LiveChannel | null = null
  /** 12 §7.1: calls to and from the other online devices, over `live`. */
  private calls: DeviceCalls | null = null
  /** Hints for the logs the main thread syncs (conversations, settings). */
  private hints: BroadcastChannel | null = null
  /** Calls the main thread answers (a delegated task's progress), handed over by served(). */
  private forwarder: ServedCallForwarder | null = null
  private hint: ReturnType<typeof setTimeout> | null = null
  /** Rounds in flight (round() may be entered by the timer, a write, a hint or an action). */
  private rounds = 0

  constructor(readonly directory: string, private readonly host: DesktopSpaceHost) {
    this.context = {store: new FileBindingStore(join(directory, 'bindings')), directory}
    this.ledger = new SpaceLedger(join(directory, 'ledger.json'), LOCAL_SPACE)
  }

  open(db: LedgerDatabase): void {
    this.sync = SpaceSync.load(LOCAL_SPACE, this.context)
    if (this.sync !== null) {this.sync.ownerPreferences = readOwnerPreferences(this.directory);this.sync.extractionOff = this.extractionOff()}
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
    this.live?.stop()
    this.live = this.calls = null
    this.hints?.close()
    this.hints = null
    this.forwarder?.close()
    this.forwarder = null
    if (this.hint !== null) clearTimeout(this.hint)
    this.hint = null
    if (db !== undefined) attachSpaceLedger(db, null)
  }

  private schedule(): void {
    if (this.timer !== null) clearInterval(this.timer)
    this.timer = null
    this.live?.stop()
    this.live = this.calls = null
    if (this.hint !== null) clearTimeout(this.hint)
    this.hint = null
    const sync = this.sync
    if (sync === null) return
    this.timer = setInterval(() => this.background(), 60_000)
    this.timer.unref()
    const live = new LiveChannel(sync.session, {
      onLog: log => {
        if (log === 'ledger') this.hinted()
        else (this.hints ??= new BroadcastChannel(logHintChannel(this.directory))).postMessage(log)
      },
      onFrame: frame => calls.receive(frame),
      onState: connected => {
        if (!connected) calls.disconnected()
        // The hub is on a newer epoch than the keys here: a round that starts after this (one already running may have
        // read the old chain) fetches the rekey, so calls work at once.
        else if (live.epoch !== newest()?.epoch) this.hinted()
      },
    })
    const newest = () => {
      const epoch = Math.max(...sync.identity.contentKeys.keys())
      const key = sync.identity.contentKeys.get(epoch)
      return key === undefined ? null : {space: sync.hubSpace, device: sync.device, epoch, key, seed: sync.keys.seed,
        signer: (device: string) => sync.identity.chain.members.get(device)?.signingPublic.x ?? null}
    }
    const calls = new DeviceCalls(live, newest, (from, method, params) => this.served(from, method, params), Date.now, join(this.directory, 'calls-seen.json'))
    this.live = live
    this.calls = calls
    live.start()
    this.background()
  }

  /** Calls `method` on another online device of this Space (12 §7.1); rejects with a DeviceCallError. */
  callDevice(to: string, method: string, params: JsonValue, timeoutMs?: number): Promise<JsonValue> {
    if (this.calls === null) return Promise.reject(new DeviceCallError('offline'))
    return this.calls.call(to, method, params, timeoutMs)
  }

  /**
   * What other devices may call here: reachability, and whatever the main thread serves (a delegated task's progress,
   * asked when its card is open). The desktop publishes no tools (15 §P3); work for it comes as a delegated task (15 §P4).
   */
  private async served(from: string, method: string, params: JsonValue): Promise<JsonValue> {
    if (method === 'ping') return {}
    if (method !== 'task.progress') throw new DeviceCallError('unknown_method')
    return (this.forwarder ??= new ServedCallForwarder(this.directory)).forward(from, method, params)
  }

  /**
   * A hint earns a round that starts after it: one already running may have read the log before the hint's entry,
   * so wait for it to end. Cleared with the channel (schedule, close).
   */
  private hinted(): void {
    if (this.hint !== null) return
    this.hint = setTimeout(() => {
      this.hint = null
      if (this.sync === null) return
      if (this.rounds > 0) {
        this.hinted()
        return
      }
      this.background()
    }, 200)
    this.hint.unref()
  }

  private written(): void {
    if (this.sync === null || this.ledger.syncLedger?.hasUnsent !== true || this.debounce !== null) return
    this.debounce = setTimeout(() => {
      this.debounce = null
      this.background()
    }, 2_000)
    this.debounce.unref()
  }

  /** One sync round, then the inbound pass and the purges it asks for (13 §3.2-§3.3). */
  async round(): Promise<{health: string, syncError: string | null}> {
    this.rounds++
    try {
      return await this.runRound()
    } finally {
      this.rounds--
    }
  }

  /** A round nobody awaits (timer, write, hint): a failure is retried by the next one, never an unhandled rejection. */
  private background(): void {
    this.round().catch(() => {/* The minute timer retries; sync failures are in sync.health. */})
  }

  private async runRound(): Promise<{health: string, syncError: string | null}> {
    const sync = this.sync
    if (sync === null) return {health: 'local', syncError: null}
    // The Space's `background.owner` setting arrives through the settings log (personal-agent/space-logs.ts).
    sync.ownerPreferences = readOwnerPreferences(this.directory)
    sync.extractionOff = this.extractionOff()
    await sync.syncLedger(this.ledger)
    if (sync.removed) {
      this.ledger.stopSync()
      SpaceSync.unbind(LOCAL_SPACE, this.context.store, this.directory)
      this.sync = null
      this.recoveryCode = null
      this.schedule()
    }
    this.pull()
    return {health: sync.health, syncError: sync.lastError}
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

  /** `syncError` is the last round's failure, not this answer's: action failures alone come back as `{error}`. */
  status(): JsonRecord {
    const sync = this.sync
    // Why the ledger is not available (ledger_damaged, sync_setup_missing...): the devices page names it.
    if (sync === null) return {mode: 'local', available: this.ledger.available, ...(this.ledger.available ? {} : {unavailable: this.ledger.unavailable ?? 'ledger_unavailable'}), joining: this.pending !== null, ...(this.pending ? {code: this.pending.code} : {})}
    // Read again, not the last round's copy: the owner action checks the file, so the page must offer what it accepts.
    sync.extractionOff = this.extractionOff()
    return {
      mode: 'synced', hub: sync.hubUrl, space: sync.hubSpace, device: sync.device, health: sync.health, syncError: sync.lastError, live: this.live?.connected === true,
      available: this.ledger.available, ...(this.ledger.available ? {} : {unavailable: this.ledger.unavailable ?? 'ledger_unavailable'}),
      lastSynced: sync.lastSynced?.toISOString() ?? null, epoch: sync.chain.epoch,
      members: [...sync.chain.members.keys()], unsent: this.ledger.syncLedger?.hasUnsent ?? false,
      owner: {preference: sync.ownerPreferences.all, extractionPreference: sync.ownerPreferences.extraction, extraction: sync.ownerOf('extraction'), all: sync.ownerOf('all')},
      // Members that learn no memories: never chosen for memory extraction.
      extractionOff: [...sync.extractionOff],
      seen: Object.fromEntries([...sync.lastSeen].map(([d, v]) => [d, {at: new Date(v.at).toISOString(), kind: v.kind}])),
      ...(this.recoveryCode === null ? {} : {recoveryCode: this.recoveryCode}),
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
        this.recoveryCode = code
        this.bind(sync, false)
        await this.round()
        return this.status()
      }
      case 'probe':
        // A relay refuses a Space nobody created with the JSON error space_unknown (12 §4); any other answer, page or
        // silence is something else, such as an address missing its path prefix.
        try {
          await new HubClient(value.hubUrl, this.context.fetch).request('GET', 'v1/chain?space=probe')
          return {reachable: false}
        } catch (error) {
          return {reachable: error instanceof HubFailure && error.code === 'space_unknown'}
        }
      case 'recovery_saved':
        this.recoveryCode = null
        return this.status()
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
        const ticket = ++this.joinTicket
        const pending = await SpaceSync.requestJoin(invitation)
        // Cancelled while the request was out: nothing waits for it, so a later approval binds nothing.
        if (ticket !== this.joinTicket) return {error: 'not_joining'}
        this.pending = pending
        return {code: pending.code}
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
        this.joinTicket++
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
        await this.round()
        return this.status()
      case 'call':
        return {value: await this.callDevice(value.to, value.method, value.params as JsonValue, value.timeoutMs)}
      case 'owner':
        if (value.preference !== 'auto' && this.sync?.chain.members.has(value.preference) !== true) return {error: 'not_a_member'}
        // A device without memory models cannot extract (S7): it is not offered, and not taken.
        if (value.work === 'extraction' && this.extractionOff().has(value.preference)) return {error: 'cannot_extract'}
        writeOwnerPreferences(this.directory, {...readOwnerPreferences(this.directory), [value.work ?? 'all']: value.preference})
        // A round elects the owners under the new preference now, not on the minute timer; one already running read the
        // old choice, so another follows it.
        if (this.sync !== null) {
          const running = this.rounds > 0
          await this.round()
          if (running) await this.round()
        }
        return this.status()
      case 'erase': {
        const sync = this.requireSync()
        if (!this.ledger.available) return {error: 'ledger_unavailable'}
        await sync.eraseHub()
        this.leave()
        // Erased again once nothing here syncs: a round in flight may have written once more.
        await sync.eraseHub().catch(() => {/* Gone already, or offline: the first pass did the work. */})
        return this.status()
      }
      case 'leave':
        if (this.sync === null) return this.status()
        this.leave()
        return this.status()
    }
  }

  /** Sync off here: the ledger goes local, the binding and the unsaved recovery code go. */
  private leave(): void {
    this.ledger.stopSync()
    SpaceSync.unbind(LOCAL_SPACE, this.context.store, this.directory)
    this.sync = null
    this.recoveryCode = null
    this.schedule()
  }

  private requireSync(): SpaceSync {
    if (this.sync === null) throw new Error('space_not_synced')
    return this.sync
  }

  /** `join`: start from the hub and merge this device's own data once read (11 §10). */

  /** Who learns no memories, from the settings log the desktop's SpaceLogs keeps here (personal-agent/space-logs.ts). */
  private extractionOff(): Set<string> {
    try {
      return extractionOff((JSON.parse(readFileSync(join(this.directory, 'settings-sync.json'), 'utf8')) as {model?: unknown}).model)
    } catch {
      return new Set()
    }
  }

  private bind(sync: SpaceSync, join: boolean): void {
    sync.ownerPreferences = readOwnerPreferences(this.directory)
    sync.extractionOff = this.extractionOff()
    this.sync = sync
    this.ledger.startSync(sync, join)
    this.schedule()
  }
}
