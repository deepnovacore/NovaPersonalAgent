import {existsSync, mkdirSync, readFileSync, rmSync} from 'node:fs'
import {join} from 'node:path'
import {randomBytes} from 'node:crypto'
import {BACKGROUND_WORKS, backgroundOwner, cachedOwns, OFFLINE_GRACE, OWNER_FILE, type BackgroundWork, type SeenDevice} from './background-owner.js'
import {DeviceSyncIdentity} from './device-identity.js'
import {HubClient, HubFailure, HubSession, type Fetch} from './hub-client.js'
import {ChainFailure, ChainMember, MemberChain, RECOVERY_RECIPIENT} from './member-chain.js'
import {type LedgerState} from './replay.js'
import {JOIN_FILES, mergeTooLarge, type JoinPlan} from './join-merge.js'
import {writeFileAtomic, type LedgerSyncSetup, type SpaceLedger} from './space-ledger.js'

/** Every log the hub keeps for a Space (12 §2.1). */
export const HUB_LOGS = ['ledger', 'conversations', 'settings', 'work', 'credentials', 'sources', 'derived'] as const
/** Logs added after the first hubs: one that refuses them (`invalid_log`) has nothing of them to keep or delete. */
export const OPTIONAL_HUB_LOGS: ReadonlySet<string> = new Set(['sources', 'derived'])
import {b64u, KeyPairs, newRecoveryCode, parseRecoveryCode, randomKey, recoveryKeys, sha256b64u, unb64u, type Jwk, type JsonRecord} from './sync-crypto.js'
import {SyncLedger, type CounterStore, type SyncFile, type SyncOptions} from './sync.js'

// One Space's link to its hub (11, 12) on the desktop, mirroring clients/flutter/lib/sync/space_sync.dart: the device's
// keys, the member chain, the content keys, and the sync rounds of its logs. Holds no ledger state of its own.

/** Where a binding is kept. The desktop keeps it in a 0600 file in the app's data directory, this device only. */
export interface BindingStore {
  read(key: string): string | null
  write(key: string, value: string | null): void
}

export class FileBindingStore implements BindingStore {
  constructor(readonly directory: string) {}

  private path(key: string): string {
    return join(this.directory, `${key.replace(/[^A-Za-z0-9_.-]/gu, '_')}.json`)
  }

  read(key: string): string | null {
    const path = this.path(key)
    return existsSync(path) ? readFileSync(path, 'utf8') : null
  }

  write(key: string, value: string | null): void {
    if (value === null) rmSync(this.path(key), {force: true})
    else writeFileAtomic(this.path(key), value, 0o600)
  }
}

/** What a QR code carries for a new device (12 §1.3). */
export interface JoinInvitation {
  hub: string
  space: string
  id: string
  secret: string
}

export function encodeInvitation(invitation: JoinInvitation): string {
  return JSON.stringify({v: 1, hub: invitation.hub, space: invitation.space, id: invitation.id, secret: invitation.secret})
}

export function decodeInvitation(text: string): JoinInvitation | null {
  try {
    const v = JSON.parse(text) as Record<string, unknown>
    if (v?.v !== 1 || [v.hub, v.space, v.id, v.secret].some(item => typeof item !== 'string')) return null
    return {hub: v.hub as string, space: v.space as string, id: v.id as string, secret: v.secret as string}
  } catch {
    return null
  }
}

/** 12 §1.3: both ends compute six digits from the invitation secret and the new device's public keys. */
export function joinCode(secret: string, signingPublic: Jwk, encryptionPublic: Jwk): string {
  const digest = sha256b64u(Buffer.from(`${secret}|${signingPublic.x}|${encryptionPublic.x}|${encryptionPublic.y}`, 'utf8'))
  const n = unb64u(digest).subarray(0, 4).readUInt32BE(0)
  return String(n % 1_000_000).padStart(6, '0')
}

class FileCounters implements CounterStore {
  constructor(readonly path: string) {}

  read(): {n: number, t: number} | null {
    try {
      if (!existsSync(this.path)) return null
      const v = JSON.parse(readFileSync(this.path, 'utf8')) as {n: number, t: number}
      return Number.isSafeInteger(v.n) && Number.isSafeInteger(v.t) ? {n: v.n, t: v.t} : null
    } catch {
      return null
    }
  }

  write(value: {n: number, t: number}): void {
    writeFileAtomic(this.path, JSON.stringify({n: value.n, t: value.t}), 0o600)
  }
}

export type SyncHealth = 'local' | 'syncing' | 'synced' | 'offline' | 'failed'

export interface Binding {
  localSpace: string
  hubUrl: string
  hubSpace: string
  device: string
  keys: KeyPairs
  chain: MemberChain
  contentKeys: Map<number, Buffer>
}

const newDevice = (): string => b64u(randomBytes(16))
const bindingKey = (localSpace: string): string => `nova.sync.binding.${localSpace}`

export interface SpaceSyncContext {
  store: BindingStore
  /** Holds the counter file (11 §8), next to the binding. */
  directory: string
  fetch?: Fetch
}

export class SpaceSync implements LedgerSyncSetup {
  readonly localSpace: string
  readonly hubUrl: string
  readonly hubSpace: string
  readonly device: string
  readonly keys: KeyPairs
  readonly client: HubClient
  readonly identity: DeviceSyncIdentity
  readonly session: HubSession
  health: SyncHealth = 'synced'
  lastError: string | null = null
  lastSynced: Date | null = null
  private round: Promise<void> | null = null
  private readonly listeners = new Set<() => void>()

  private constructor(binding: Binding, private readonly context: SpaceSyncContext) {
    this.localSpace = binding.localSpace
    this.hubUrl = binding.hubUrl
    this.hubSpace = binding.hubSpace
    this.device = binding.device
    this.keys = binding.keys
    this.client = new HubClient(binding.hubUrl, context.fetch)
    this.identity = new DeviceSyncIdentity(binding.device, binding.keys, binding.chain, binding.contentKeys)
    this.session = new HubSession(this.client, binding.hubSpace, binding.device, binding.keys, 'desktop')
  }

  get chain(): MemberChain {
    return this.identity.chain
  }

  get removed(): boolean {
    return !this.chain.members.has(this.device)
  }

  onChange(listener: () => void): () => void {
    this.listeners.add(listener)
    return () => this.listeners.delete(listener)
  }

  private notify(): void {
    for (const listener of this.listeners) listener()
  }

  // ---- persistence ----

  /** Writes the binding. Public for callers that made one unsaved (`save: false`) and decide later whether it stands. */
  persist(): void {
    const contentKeys: Record<string, string> = {}
    for (const [epoch, key] of this.identity.contentKeys) contentKeys[String(epoch)] = b64u(key)
    this.context.store.write(bindingKey(this.localSpace), JSON.stringify({
      v: 1, hub: this.hubUrl, space: this.hubSpace, device: this.device,
      keys: {signing: this.keys.signing, encryption: this.keys.encryption},
      content_keys: contentKeys, chain: this.chain.records,
    }))
    this.rewriteOwners()
  }

  /** The binding of `localSpace`, or null for a local-only Space. */
  static load(localSpace: string, context: SpaceSyncContext): SpaceSync | null {
    const raw = context.store.read(bindingKey(localSpace))
    if (raw === null) return null
    const v = JSON.parse(raw) as {hub: string, space: string, device: string, keys: {signing: Jwk, encryption: Jwk}, content_keys: Record<string, string>, chain: string[]}
    return new SpaceSync({
      localSpace, hubUrl: v.hub, hubSpace: v.space, device: v.device,
      keys: new KeyPairs(v.keys.signing, v.keys.encryption),
      chain: MemberChain.replay(v.chain),
      contentKeys: new Map(Object.entries(v.content_keys).map(([e, k]) => [Number.parseInt(e, 10), unb64u(k)])),
    }, context)
  }

  /** Forgets the binding (sync turned off, or this device removed). */
  static unbind(localSpace: string, store: BindingStore, directory?: string): void {
    store.write(bindingKey(localSpace), null)
    // With `directory`, also the owner decision and the Space's log files (personal-agent/space-logs.ts), so the Space
    // is plain local again and a later join starts clean.
    if (directory === undefined) return
    for (const file of [OWNER_FILE, 'conversation-sync.json', 'settings-sync.json', 'settings-push', 'owner-preference.json',
      'work-sync.json', 'sources-sync.json', 'derived-sync.json', 'credentials-sync.json', 'schedule-sync.json', 'space-tasks-delivered.json', 'space-tasks-parked.json', 'calls-seen.json', 'task-mode.json', ...JOIN_FILES]) {
      rmSync(join(directory, file), {force: true})
    }
  }

  // ---- LedgerSyncSetup ----

  options(save: (file: SyncFile) => void): SyncOptions {
    return {identity: this.identity, counters: new FileCounters(join(this.context.directory, `sync-counters-${this.localSpace}.json`)), save, owner: this.isOwner, ownerNow: () => this.owns('all')}
  }

  /** Writes the periodic snapshot (11 §7); refined by the background-work owner setting (S7). */
  get isOwner(): boolean {
    const chain = this.chain
    return chain.creator === this.device || chain.members.size === 1 || !chain.members.has(chain.creator)
  }

  // ---- background work (S7) ----

  /** 'auto' or a member's device id, per kind of work: the Space's `background.owner` (everything but extraction) and
   * `background.owner.extraction` settings (S6). */
  ownerPreferences: Record<BackgroundWork, string> = {extraction: 'auto', all: 'auto'}
  /** Members whose `device.<id>` setting says they learn no memories: never the extraction owner. */
  extractionOff: ReadonlySet<string> = new Set()
  private readonly owners = new Map<BackgroundWork, string | null>()
  /** When the last online decision was made, on the monotonic clock: a wall clock set back would extend it. */
  private decidedAt: number | null = null
  /** Each member's last contact with the hub, on this device's clock, from the latest owner election. */
  lastSeen = new Map<string, SeenDevice>()

  /**
   * Whether this device does `work`. A sole member always does; otherwise only after a round decided so while online.
   * Offline, a decision lasts OFFLINE_GRACE, the shortest takeover, so two devices overlap at most that long.
   */
  owns(work: BackgroundWork): boolean {
    if (this.removed || this.chain.members.size <= 1) return true
    if (this.decidedAt === null) return cachedOwns(this.context.directory, work) ?? false
    return this.owners.get(work) === this.device && performance.now() - this.decidedAt <= OFFLINE_GRACE
  }

  ownerOf(work: BackgroundWork): string | null {
    return this.owners.get(work) ?? null
  }

  private writeOwners(owns: Record<string, boolean>): void {
    mkdirSync(this.context.directory, {recursive: true})
    // The owners and when each member was last seen, for the scheduled-run planner on the main thread (15 §3.3).
    writeFileAtomic(join(this.context.directory, OWNER_FILE), JSON.stringify({...owns, sole: this.chain.members.size <= 1, at: Date.now(),
      owner: this.owners.get('all') ?? null, seen: Object.fromEntries([...this.lastSeen].map(([d, v]) => [d, v.at]))}))
  }

  /**
   * After the members changed, before the next election: a sole member keeps everything, anyone else only an
   * election's result. Never fails the caller; a missing file errs on the side of a local Space.
   */
  private rewriteOwners(): void {
    try {
      this.writeOwners(Object.fromEntries(BACKGROUND_WORKS.map(w => [w, this.chain.members.size <= 1 || (this.decidedAt !== null && this.owns(w))])))
    } catch {
      // The next round writes it again.
    }
  }

  /** Never fails the round: a hub without the route, or a failed read, leaves the last decision to age out. */
  private async decideOwners(): Promise<void> {
    let seen: Awaited<ReturnType<HubSession['seen']>>
    try {
      seen = await this.session.seen()
    } catch {
      return
    }
    // Freshness by the hub's clock: a device's clock may be off.
    const {devices, now} = seen
    const skew = Date.now() - now
    this.lastSeen = new Map([...devices].map(([d, v]) => [d, {at: v.at + skew, kind: v.kind}]))
    for (const work of BACKGROUND_WORKS) {
      this.owners.set(work, backgroundOwner({members: this.chain.members.keys(), seen: devices, preference: this.ownerPreferences[work], now, work, extractionOff: this.extractionOff}))
    }
    this.decidedAt = performance.now()
    this.writeOwners(Object.fromEntries(BACKGROUND_WORKS.map(w => [w, this.owns(w)])))
  }

  // ---- create, join, recover ----

  /** A new Space on `hubUrl` from this device. Returns the binding and the recovery code, shown once. */
  /** With `save: false` (all three) the binding is not written: the caller persists it once it knows it still stands. */
  static async create(input: {localSpace: string, hubUrl: string, bootstrapToken?: string, save?: boolean} & SpaceSyncContext): Promise<{sync: SpaceSync, code: string}> {
    const device = newDevice()
    const keys = KeyPairs.generate()
    const code = newRecoveryCode()
    const contentKey = randomKey()
    const genesis = MemberChain.genesis({
      creator: new ChainMember(device, keys.signingPublic, keys.encryptionPublic),
      creatorKeys: keys, recovery: recoveryKeys(code), contentKey,
    })
    await new HubClient(input.hubUrl, input.fetch).createSpace(genesis, input.bootstrapToken)
    const chain = MemberChain.replay([genesis])
    const sync = new SpaceSync({localSpace: input.localSpace, hubUrl: input.hubUrl, hubSpace: chain.space, device, keys, chain, contentKeys: new Map([[1, contentKey]])}, input)
    if (input.save !== false) sync.persist()
    return {sync, code}
  }

  /** A pending join: this device asked, an existing member confirms (12 §1.3). */
  static async requestJoin(invitation: JoinInvitation, fetcher?: Fetch): Promise<PendingJoin> {
    const device = newDevice()
    const keys = KeyPairs.generate()
    const client = new HubClient(invitation.hub, fetcher)
    await client.requestJoin({invitationId: invitation.id, secret: invitation.secret, device, keys})
    return new PendingJoin(invitation, device, keys, client)
  }

  /** @internal PendingJoin's admission. */
  static admitted(binding: Binding, context: SpaceSyncContext & {save?: boolean}): SpaceSync {
    const sync = new SpaceSync(binding, context)
    if (context.save !== false) sync.persist()
    return sync
  }

  /** 12 §1.1 `recover`: the recovery code admits this device and rekeys. */
  /**
   * `cancelled`, asked right before each chain write: true throws `not_joining` and the hub is left as it was. Once a
   * write has gone out the recovery is committed: a later cancel is not asked about.
   */
  static async recover(input: {localSpace: string, hubUrl: string, hubSpace: string, code: string, save?: boolean, cancelled?: () => boolean} & SpaceSyncContext): Promise<SpaceSync> {
    // As typed: case, spaces and dashes do not matter.
    const code = parseRecoveryCode(input.code)
    if (code === null) throw new ChainFailure('wrong_recovery_code')
    const recovery = recoveryKeys(code)
    const client = new HubClient(input.hubUrl, input.fetch)
    const device = newDevice()
    const keys = KeyPairs.generate()
    let chain: MemberChain
    // Another chain write may land first (12 §1.2 chain_conflict): read the chain again and retry once.
    for (let attempt = 0; ; attempt += 1) {
      chain = MemberChain.replay(await client.readChain(input.hubSpace))
      // A hub could answer with a chain it made up; only the Space asked for counts.
      if (chain.space !== input.hubSpace) throw new ChainFailure('chain_forked')
      if (chain.recoverySigning.x !== recovery.signingPublic.x) throw new ChainFailure('wrong_recovery_code')
      const record = chain.recover({recovery, device: new ChainMember(device, keys.signingPublic, keys.encryptionPublic), newKey: randomKey()})
      if (input.cancelled?.() === true) throw new Error('not_joining')
      try {
        await client.appendChain(record)
      } catch (error) {
        if (!(error instanceof HubFailure) || error.code !== 'chain_conflict' || attempt > 0) throw error
        continue
      }
      chain.apply(record)
      break
    }
    const old = chain.keysFor(RECOVERY_RECIPIENT, recovery.encryption)
    return SpaceSync.admitted({
      localSpace: input.localSpace, hubUrl: input.hubUrl, hubSpace: input.hubSpace, device, keys, chain,
      contentKeys: new Map([...old, ...chain.keysFor(device, keys.encryption)]),
    }, input)
  }

  // ---- members ----

  /** A QR invitation for a new device. */
  async invite(): Promise<JoinInvitation> {
    const v = await this.session.createInvitation()
    return {hub: this.hubUrl, space: this.hubSpace, id: v.id, secret: v.secret}
  }

  joinRequests(): Promise<JsonRecord[]> {
    return this.session.joinRequests()
  }

  /** Admits a requesting device after the six digits matched (12 §1.3). */
  admit(request: JsonRecord): Promise<void> {
    return this.chainWrite(() => this.chain.add({signer: this.device, signerKeys: this.keys, device: ChainMember.fromJson(request), keys: this.identity.contentKeys}))
  }

  /** Removes a device and rekeys (12 §1.1). */
  /**
   * Deletes what the hub keeps of this Space: every log with its snapshots, and this device's push registration. Only
   * the sole member may (12 §2.6); otherwise `not_sole`. The member chain stays: public keys and wrapped keys only.
   */
  async eraseHub(): Promise<void> {
    // A device admitted elsewhere since the last round: the check below sees it, not only the hub.
    await this.refreshChain()
    if (this.chain.members.size !== 1) throw new HubFailure('not_sole', 409)
    for (const name of HUB_LOGS) {
      const log = this.session.log(name)
      for (let attempt = 0; ; attempt++) {
        let lastSeq: number
        try {
          lastSeq = (await log.status()).lastSeq
        } catch (error) {
          // A hub older than this log never kept it.
          if (error instanceof HubFailure && error.code === 'invalid_log' && OPTIONAL_HUB_LOGS.has(name)) break
          throw error
        }
        const status = await log.deleteSpace(lastSeq)
        if (status === 'ok') break
        if (status === 'not_sole') throw new HubFailure('not_sole', 409)
        // A round appended between reading and deleting: read again.
        if (attempt === 4) throw new HubFailure(status, 409)
      }
    }
    await this.session.call('DELETE', '/v1/push').catch(() => {/* Nothing registered, or no push on this hub. */})
  }

  remove(member: string): Promise<void> {
    return this.chainWrite(() => this.chain.remove({signer: this.device, signerKeys: this.keys, device: member, newKey: randomKey()}))
  }

  /** Reads the chain again and retries once when another write got there first (12 §1.2 chain_conflict). */
  private async chainWrite(build: () => string): Promise<void> {
    for (let attempt = 0; ; attempt += 1) {
      await this.refreshChain()
      try {
        await this.client.appendChain(build())
        break
      } catch (error) {
        if (!(error instanceof HubFailure) || error.code !== 'chain_conflict' || attempt > 0) throw error
      }
    }
    await this.refreshChain()
    this.session.forget()
  }

  /** New chain records and the content keys they carry. */
  /** [persist] false: only this run knows the newer chain (a join still being read may yet be cancelled). */
  async refreshChain(persist = true): Promise<void> {
    const records = await this.client.readChain(this.hubSpace)
    if (records.length < this.chain.length) throw new ChainFailure('chain_shortened')
    for (let i = 0; i < this.chain.length; i += 1) {
      if (records[i] !== this.chain.records[i]) throw new ChainFailure('chain_forked')
    }
    if (records.length === this.chain.length) return
    const next = MemberChain.replay(records)
    this.identity.update(next, next.keysFor(this.device, this.keys.encryption))
    if (persist) this.persist()
    this.notify()
  }

  // ---- rounds ----

  /** One sync round of the ledger log (11 §4); concurrent calls share it. */
  syncLedger(ledger: SpaceLedger): Promise<void> {
    this.round ??= this.runRound(ledger).finally(() => {
      this.round = null
    })
    return this.round
  }

  private async runRound(ledger: SpaceLedger): Promise<void> {
    this.health = 'syncing'
    this.notify()
    try {
      await this.refreshChain()
      if (this.removed) throw new ChainFailure('device_removed')
      const hub = this.session.log('ledger')
      // runSync skips a ledger that did not open (ledger.json damaged): that round exchanged nothing, so it fails.
      if (!ledger.available) throw new Error(ledger.unavailable ?? 'ledger_unavailable')
      await ledger.runSync(engine => engine.sync(hub))
      // The join's merge goes out in the round that read the genesis, not one round later. One too large for an op is
      // kept (it is this device's only copy of what it brings) and the round says so, without holding back the rest.
      const merged = this.applyPendingMerge(ledger)
      if (merged === true) await ledger.runSync(engine => engine.sync(hub))
      await this.decideOwners()
      if (merged === 'too_large') throw new Error('merge_too_large')
      this.health = 'synced'
      this.lastError = null
      this.lastSynced = new Date()
    } catch (error) {
      if (error instanceof HubFailure) {
        this.health = error.unreachable ? 'offline' : 'failed'
        this.lastError = error.code
      } else if (error instanceof ChainFailure) {
        this.health = 'failed'
        this.lastError = error.code
      } else {
        this.health = 'failed'
        this.lastError = error instanceof Error ? error.message : String(error)
      }
    }
    this.notify()
  }

  /**
   * 11 §10.1: once the Space joined has been read, this device's own data goes in as one `merge` op, as the user
   * decided; then the deletions the user chose, as the user's own forget and delete ops. One write with the pending
   * mark cleared, so a stop halfway never sends the merge twice.
   */
  private applyPendingMerge(ledger: SpaceLedger): boolean | 'too_large' {
    const engine = ledger.syncLedger
    const pending = engine?.local.pending_merge as unknown as JoinPlan | undefined
    if (engine === null || engine === undefined || pending === undefined || !engine.reachedGenesis) return false
    // 11 §1: checked before any number is taken; the plan stays pending.
    if (pending.merge !== null && mergeTooLarge(this.device, pending.merge, engine.payloadCapacity)) return 'too_large'
    ledger.appendAll([
      ...(pending.merge !== null ? [{type: 'merge', by: 'system' as const, body: pending.merge}] : []),
      ...pending.forget.map(entry => ({type: 'entry.forget', by: 'user' as const, body: {entry}})),
      ...pending.days.map(day => ({type: 'diary.delete', by: 'user' as const, body: {day}})),
    ], {local: {pending_merge: null}})
    return true
  }

  /**
   * 11 §10.1: the Space's ledger read once, read only, before this device's ledger joins it: the engine file to start
   * from (so it is not downloaded again), the state to compare with, and whether the Space has its genesis. Throws
   * when the hub cannot be read to the end (offline, a key not here yet, a newer ledger version, a broken read): then
   * nothing is merged. Writes nothing here, the counters included. A Space with no genesis (its content deleted from
   * the server, or the creator's genesis still unfinished) reads as empty with `genesis: false`.
   */
  async peekLedger(): Promise<{file: SyncFile, state: LedgerState, genesis: boolean}> {
    // Keys handed out since the admission are on chain records not read yet. Not saved: a join cancelled while
    // this reads must not have its binding written back.
    await this.refreshChain(false)
    let file: SyncFile | null = null
    let counters: {n: number, t: number} | null = null
    const options: SyncOptions = {
      ...this.options(next => { file = next }),
      counters: {read: () => counters, write: value => { counters = {...value} }},
      owner: false,
      ownerNow: () => false,
    }
    const engine = SyncLedger.join(this.hubSpace, options)
    await engine.sync(this.session.log('ledger'))
    if (engine.broken !== null) throw new Error(`join_read_broken:${engine.broken}`)
    if (!engine.readToHead) throw new Error('join_read_incomplete')
    return {file: file ?? engine.snapshotFile(), state: engine.state(), genesis: engine.reachedGenesis}
  }
}

/** A device waiting for a member to admit it. */
export class PendingJoin {
  constructor(readonly invitation: JoinInvitation, readonly device: string, readonly keys: KeyPairs, readonly client: HubClient) {}

  /** The six digits this device shows. */
  get code(): string {
    return joinCode(this.invitation.secret, this.keys.signingPublic, this.keys.encryptionPublic)
  }

  /** The binding once admitted; null while still waiting. */
  async poll(input: {localSpace: string, save?: boolean} & SpaceSyncContext): Promise<SpaceSync | null> {
    const chain = MemberChain.replay(await this.client.readChain(this.invitation.space))
    if (chain.space !== this.invitation.space) throw new ChainFailure('chain_forked')
    if (!chain.members.has(this.device)) return null
    return SpaceSync.admitted({
      localSpace: input.localSpace, hubUrl: this.invitation.hub, hubSpace: this.invitation.space,
      device: this.device, keys: this.keys, chain, contentKeys: chain.keysFor(this.device, this.keys.encryption),
    }, input)
  }
}
