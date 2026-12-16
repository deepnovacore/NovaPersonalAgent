import {BroadcastChannel} from 'node:worker_threads'
import {createCipheriv, createDecipheriv, randomBytes} from 'node:crypto'
import {mkdirSync, readFileSync, rmSync} from 'node:fs'
import {hostname} from 'node:os'
import {join} from 'node:path'
import {cachedShared, readOwnerPreferences, timelineProfileAllows, writeOwnerPreferences} from '../ledger-v2/background-owner.js'
import {logHintChannel} from '../ledger-v2/live-channel.js'
import {OpLog, OpLogStop, opBudget, type LogModel, type Obj, type OpLogFile, type OpLogOptions} from '../ledger-v2/op-log.js'
import {writeFileAtomic} from '../ledger-v2/space-ledger.js'
import {WorkModel} from '../ledger-v2/work-log.js'
import {CredentialRefresher, CredentialsModel, type CredentialBinding} from '../ledger-v2/credentials-log.js'
import {sealNotice, type Notice} from '../ledger-v2/push-notice.js'
import {FileBindingStore, OPTIONAL_HUB_LOGS, SpaceSync} from '../ledger-v2/space-sync.js'
import {HubFailure} from '../ledger-v2/hub-client.js'
import {SourcesLogModel, type SourceInputItem, type SourceScope} from '../ledger-v2/sources-log.js'
import {DerivedModel} from '../ledger-v2/derived-log.js'
import type {DerivedResults} from './derived-results.js'
import type {Hub, SyncIdentity} from '../ledger-v2/sync.js'
import {ConversationSyncModel, type DesktopConversations} from './conversation-sync.js'
import {BACKGROUND_OWNER_KEY, DEVICE_KEY_PREFIX, DEVICE_USAGE_SUFFIX, EXTRACTION_OWNER_KEY, TASK_MODE_KEY, taskMode, type TaskMode, joinSettingConflicts, personalSettingsView, SettingsSyncModel, type DeviceInfo, type SettingsBinding} from './settings-sync.js'
import {joinPending} from '../ledger-v2/join-merge.js'
import {initialState} from './store.js'
import {desktopPeerTools} from './source-read-peer.js'
import {USAGE_PUBLISH_INTERVAL_MS, usageDue, usageToPublish, type DeviceUsage} from '../usage/device-usage.js'

// 14 §4.2 on the desktop: the `conversations` and `settings` logs run beside the personal host, on the main
// thread. The memory worker owns the Space binding (13 §6) and is its only writer; this side only reads it each
// round, so a key the worker has not fetched yet stops the round (`missing_key`) until the next one.

/** The local Space id the desktop's binding is stored under (memory-substrate/desktop-space.ts). */
const DESKTOP_SPACE = 'desktop'
/** S7: written by the `owner` action, read by the memory worker every round. */
export {OWNER_PREFERENCE_FILE} from '../ledger-v2/background-owner.js'

export interface SpaceLogsLink {
  hubSpace: string
  device: string
  identity: SyncIdentity
  /** Writes the periodic snapshots. */
  isOwner: boolean
  /** The owner as of now (S7); wins over `isOwner`. */
  ownerNow?: () => boolean
  /** The current members' device ids (a removed device keeps its settings entries but is no longer one). */
  members?: ReadonlySet<string>
  log(name: string): Hub
  /** Hands the hub a notice already encrypted to [device]'s key (12-hub-spec §2.7.1); its status. */
  notify?(device: string, ciphertext: string, tag?: string): Promise<string>
}

export interface SpaceLogsHost {
  syncConversations(): DesktopConversations
  syncSettings(): SettingsBinding
  subscribe(listener: () => void): () => void
  /** docs/specs/space-source-sync.md: a member phone's raw inputs; throws while they cannot be taken (memory not open). */
  receiveSourceInputs(scope: SourceScope, items: readonly SourceInputItem[]): Promise<void>
  /** A member left the Space: what it sent is deleted. */
  forgetSourceSender(scope: SourceScope): Promise<void>
  /** Phase 3: this desktop's Timeline and profile as the `derived` log publishes them; null when it cannot say now. */
  derivedResults(): Promise<DerivedResults | null>
}


/** The worker's binding in `directory`, read only; null while the Space is local. */
export function bindingLink(directory: string): SpaceLogsLink | null {
  const sync = SpaceSync.load(DESKTOP_SPACE, {store: new FileBindingStore(join(directory, 'bindings')), directory})
  if (sync === null || sync.removed) return null
  return linkOf(sync)
}

/**
 * For a join still being decided: the saved binding with the chain read again. The join's own read of the Space
 * (peekLedger) does not save what it learned, so keys handed out since the admission are only on the hub.
 */
async function joiningLink(directory: string): Promise<SpaceLogsLink | null> {
  const sync = SpaceSync.load(DESKTOP_SPACE, {store: new FileBindingStore(join(directory, 'bindings')), directory})
  if (sync === null) return null
  await sync.refreshChain(false)
  return sync.removed ? null : linkOf(sync)
}

function linkOf(sync: SpaceSync): SpaceLogsLink {
  return {hubSpace: sync.hubSpace, device: sync.device, identity: sync.identity, isOwner: sync.isOwner, ownerNow: () => sync.owns('all'), members: new Set(sync.chain.members.keys()), log: name => sync.session.log(name),
    notify: async (device, ciphertext, tag) => String(((await sync.session.call('POST', '/v1/push/notify', {device, ciphertext, ...(tag ? {tag} : {})})) as {status?: unknown}).status)}
}

const PUSH_MARKER = 'settings-push'

/**
 * 14 §3.3, for the join flow: the next settings round writes this desktop's values of `keys` (the ones the user chose
 * to keep from here) to the Space instead of taking the Space's. The marker stays until a round has sent them.
 */
export function useThisDeviceSettings(directory: string, keys: string[]): void {
  mkdirSync(directory, {recursive: true})
  writeFileAtomic(join(directory, PUSH_MARKER), JSON.stringify(keys))
}

function pushedKeys(directory: string): string[] | null {
  try {
    const keys = JSON.parse(readFileSync(join(directory, PUSH_MARKER), 'utf8')) as unknown
    return Array.isArray(keys) ? keys.filter((key): key is string => typeof key === 'string') : null
  } catch {
    return null
  }
}

/** What this desktop says about itself on the devices page. */
export const thisDesktop = (): DeviceInfo => ({name: hostname(), model: process.platform === 'darwin' ? 'Mac' : process.platform === 'win32' ? 'Windows PC' : 'Linux PC'})

/** Where a desktop keeps the Space's task mode (the `task.mode` setting); the Space's tasks read it at every step. */
export const TASK_MODE_FILE = 'task-mode.json'
export function readTaskMode(directory: string): TaskMode {
  try {
    return taskMode((JSON.parse(readFileSync(join(directory, TASK_MODE_FILE), 'utf8')) as {mode?: unknown}).mode) ?? 'auto'
  } catch {
    return 'auto'
  }
}

/**
 * The S7 owner choices and the task mode kept in the Space directory: the Space-wide settings' place on the desktop.
 * `auto` reads as null, so an untouched desktop sends nothing.
 */
function ownerBinding(directory: string, inner: SettingsBinding): SettingsBinding {
  const choice = (v: unknown): string => typeof v === 'string' ? v : 'auto'
  return {
    read: () => {
      const values = inner.read(), owners = readOwnerPreferences(directory), mode = readTaskMode(directory)
      values[BACKGROUND_OWNER_KEY] = owners.all
      values[EXTRACTION_OWNER_KEY] = owners.extraction
      values[TASK_MODE_KEY] = mode === 'auto' ? null : mode
      return values
    },
    write: async values => {
      const {[BACKGROUND_OWNER_KEY]: all, [EXTRACTION_OWNER_KEY]: extraction, [TASK_MODE_KEY]: mode, ...rest} = values
      if (BACKGROUND_OWNER_KEY in values || EXTRACTION_OWNER_KEY in values) {
        const owners = readOwnerPreferences(directory)
        writeOwnerPreferences(directory, {all: BACKGROUND_OWNER_KEY in values ? choice(all) : owners.all, extraction: EXTRACTION_OWNER_KEY in values ? choice(extraction) : owners.extraction})
      }
      if (TASK_MODE_KEY in values) writeFileAtomic(join(directory, TASK_MODE_FILE), JSON.stringify({mode: taskMode(mode) ?? 'auto'}))
      if (Object.keys(rest).length > 0) await inner.write(rest)
    },
  }
}

/** 17 §5: where this desktop's synced credentials live, and the key its engine file is sealed with. */
export interface SpaceCredentials {
  binding: CredentialBinding
  /** False until the binding knows this device's values: a round before then would read them as removed. */
  ready(): boolean
  /** Told when this device's values changed (a key saved, a token refreshed). */
  subscribe(listener: () => void): () => void
  /** 32 bytes for AES-256-GCM. */
  key: Buffer
}

/** 17 §5: the credentials engine file holds values in the clear, so it is sealed as a whole. */
export function sealCredentialsFile(key: Buffer, text: string): string {
  const iv = randomBytes(12), cipher = createCipheriv('aes-256-gcm', key, iv)
  const data = Buffer.concat([cipher.update(text, 'utf8'), cipher.final()])
  return JSON.stringify({v: 1, iv: iv.toString('base64'), data: data.toString('base64'), tag: cipher.getAuthTag().toString('base64')})
}
export function openCredentialsFile(key: Buffer, sealed: string): string {
  const v = JSON.parse(sealed) as {v: number, iv: string, data: string, tag: string}
  if (v.v !== 1) throw Error('credentials_file_version')
  const decipher = createDecipheriv('aes-256-gcm', key, Buffer.from(v.iv, 'base64'))
  decipher.setAuthTag(Buffer.from(v.tag, 'base64'))
  return Buffer.concat([decipher.update(Buffer.from(v.data, 'base64')), decipher.final()]).toString('utf8')
}

export interface SpaceLogsOptions {
  /** The Space directory beside the memory database (`<ledger>.space`). */
  directory: string
  host: SpaceLogsHost
  /** The hub link; by default the worker's binding, read again every round. */
  link?: () => SpaceLogsLink | null
  self?: DeviceInfo
  intervalMs?: number
  debounceMs?: number
  /** 17: the `credentials` log; without it the desktop does not sync credentials. */
  credentials?: SpaceCredentials
  /** Where the one-line diagnostics go; console.error by default. */
  diagnostic?: (line: string) => void
  /** This device's monthly usage summary (docs/specs/usage-cross-device.md); without it none is published. */
  usage?: (() => Promise<DeviceUsage | null>) | undefined
}

export class SpaceLogs {
  #logs: {space: string, device: string, conversations: OpLog, settings: OpLog, work: OpLog, sources: OpLog, derived: OpLog, credentials: OpLog | null} | null = null
  #unsubscribeCredentials: (() => void) | null = null
  /** 17 §4: decides whether this desktop refreshes a rotating token or takes another device's. */
  readonly refresher = new CredentialRefresher({credentials: () => this.credentials, work: () => this.work, members: () => this.#members?.size ?? 1,
    // A synced Space whose credentials this desktop holds: wait for its values and logs before deciding alone.
    ready: () => this.options.credentials === undefined || !cachedShared(this.options.directory) ||
      (this.options.credentials.ready() && this.#members !== null && this.#logs?.work.caughtUp === true && this.#logs.credentials?.caughtUp === true)})
  #round: Promise<void> | null = null
  /** The round queued behind the running one. */
  #again: Promise<void> | null = null
  /** Bumped by stop(): a round queued before it is dropped. */
  #epoch = 0
  #timer: ReturnType<typeof setInterval> | null = null
  #debounce: ReturnType<typeof setTimeout> | null = null
  #unsubscribe: (() => void) | null = null
  #hints: BroadcastChannel | null = null
  readonly #workWatchers = new Set<() => void>()
  lastError: string | null = null
  #hubMissing: readonly string[] = []
  /**
   * Optional logs (sources, derived) the hub refused as unknown: a hub older than this desktop. The round still
   * succeeds and only those features wait, so this is the only trace; a log leaves it once it syncs.
   */
  get hubMissingLogs(): readonly string[] { return this.#hubMissing }
  #members: ReadonlySet<string> | null = null
  #device: string | null = null
  /** This desktop's member id as of the last round. */
  get device(): string | null { return this.#device }
  /** The Space's members as of the last round; null before one (or when the link does not say). */
  get members(): ReadonlySet<string> | null { return this.#members }

  constructor(private readonly options: SpaceLogsOptions) {}

  /** Members' names and the owner choice, once a round has read the settings log. */
  /** 16: tasks, approvals, scheduled runs and token refreshes; ops written to it go out with the next round. */
  get work(): WorkModel | null {
    return (this.#logs?.work.model as WorkModel | undefined) ?? null
  }

  /** Told when `work` may have become another model (logs opened for a Space, or closed). */
  watchWork(listener: () => void): () => void {
    this.#workWatchers.add(listener)
    return () => this.#workWatchers.delete(listener)
  }

  #workChanged(): void {
    for (const listener of this.#workWatchers) listener()
  }

  /** 17: the synced credentials, once logs are open and the binding was ready. */
  get credentials(): CredentialsModel | null {
    return (this.#logs?.credentials?.model as CredentialsModel | undefined) ?? null
  }

  /**
   * Sends [notice] to every other member phone that published a notification key (12-hub-spec §2.7.1); [tag] makes
   * one task's notices replace each other. Best effort: the content is in the logs. Returns how many were forwarded.
   */
  async notifyPhones(notice: Notice, tag?: string): Promise<number> {
    let link: SpaceLogsLink | null
    try { link = (this.options.link ?? (() => bindingLink(this.options.directory)))() } catch { link = null }
    const keys = this.settings?.devicePush ?? {}
    if (link?.notify === undefined) return 0
    let sent = 0
    for (const [device, {key}] of Object.entries(keys)) {
      if (device === link.device || (link.members !== undefined && !link.members.has(device))) continue
      try {
        if (await link.notify(device, sealNotice(Buffer.from(key, 'base64url'), tag === undefined ? notice : {...notice, tag}), tag) === 'sent') sent++
      } catch { /* Best effort. */ }
    }
    return sent
  }

  get settings(): SettingsSyncModel | null {
    return (this.#logs?.settings.model as SettingsSyncModel | undefined) ?? null
  }

  /**
   * What this desktop now says about itself (`device.<id>`), e.g. once its memory opened or changed: whether it learns
   * memories. A changed entry goes out with a round right away while the logs run, else with the next one.
   */
  setSelf(self: DeviceInfo): void {
    const before = JSON.stringify(this.options.self ?? null)
    this.options.self = self
    const model = this.settings
    if (model !== null) model.self = self
    if (before !== JSON.stringify(self) && this.running) void this.round()
  }

  start(): void {
    this.stop()
    this.#timer = setInterval(() => void this.round(), this.options.intervalMs ?? 60_000)
    this.#timer.unref()
    this.#unsubscribe = this.options.host.subscribe(() => this.#nudge())
    // A saved key or a refreshed token goes out at once: another device may be waiting for it (17 §4).
    this.#unsubscribeCredentials = this.options.credentials?.subscribe(() => void (this.#round ?? Promise.resolve()).then(() => {
      if (this.#timer !== null) void this.round()
    })) ?? null
    // 12 §7: the memory worker's live channel heard of a new entry; a round that starts after any running one (which
    // may have read the log before it) picks it up.
    const hints = new BroadcastChannel(logHintChannel(this.options.directory))
    // A hint queued behind a running round is dropped if stop() came first.
    hints.onmessage = () => void (this.#round ?? Promise.resolve()).then(() => {
      if (this.#hints === hints) void this.round()
    })
    hints.unref()
    this.#hints = hints
    void this.round()
  }

  stop(): void {
    this.#epoch++
    // The round queued before stop() is dropped; a call after start() queues its own.
    this.#again = null
    if (this.#timer !== null) clearInterval(this.#timer)
    if (this.#debounce !== null) clearTimeout(this.#debounce)
    this.#timer = this.#debounce = null
    this.#unsubscribe?.()
    this.#unsubscribe = null
    this.#unsubscribeCredentials?.()
    this.#unsubscribeCredentials = null
    this.#hints?.close()
    this.#hints = null
  }

  /** Where this device's usage summary comes from; set once the usage ledger exists. */
  set usageSource(source: (() => Promise<DeviceUsage | null>) | undefined) { this.options.usage = source }

  /** A summary computed off the round path, waiting for the next round; and whether one is being computed. */
  #usageReady: DeviceUsage | null | undefined = undefined
  #usageComputing = false

  /**
   * Metering is a side path and never delays a round: when this device's summary is due, it is computed in the background
   * and goes out with a later round (if it changed and the last write is 30 minutes old). Any failure only leaves the other
   * devices' merged view one device short.
   */
  #publishUsage(model: SettingsSyncModel, now: number = Date.now()): void {
    try {
      const source = this.options.usage, device = model.device
      if (source === undefined || device === undefined) return
      const published = (model.state as {settings: Record<string, unknown>}).settings[DEVICE_KEY_PREFIX + device + DEVICE_USAGE_SUFFIX]
      const ready = this.#usageReady
      this.#usageReady = undefined
      // A result left over from long ago (the machine slept) is recomputed rather than published with an old time.
      const age = ready ? now - Date.parse(ready.updatedAt) : 0
      if (ready !== undefined && age >= 0 && age < USAGE_PUBLISH_INTERVAL_MS) {
        const next = usageToPublish(published, ready, now)
        if (next !== null) model.usage = next
        return
      }
      if (!usageDue(published, now) || this.#usageComputing) return
      this.#usageComputing = true
      void Promise.resolve().then(source).then(value => { this.#usageReady = value }, () => { /* Usage never holds back a round. */ })
        .finally(() => { this.#usageComputing = false })
    } catch { /* Usage never holds back a round. */ }
  }

  /** Whether start() runs rounds now (not stopped). */
  get running(): boolean { return this.#timer !== null }

  /** Waits until no round is in flight; with the host stopped, none starts on its own after. */
  async settle(): Promise<void> {
    while (this.#round !== null) await this.#round
  }

  #nudge(): void {
    if (this.#debounce !== null) return
    this.#debounce = setTimeout(() => {
      this.#debounce = null
      void this.round()
    }, this.options.debounceMs ?? 2_000)
    this.#debounce.unref()
  }

  /**
   * One round of the logs. A call while a round runs may carry something that round already passed (a new owner
   * choice), so it gets one more round right after; calls in the meantime share that one. Never throws: the failure is
   * in `lastError`.
   */
  round(): Promise<void> {
    if (this.#round === null) {
      this.#round = this.#run().finally(() => { this.#round = null })
      return this.#round
    }
    if (this.#again === null) {
      // A round that failed still lets the queued one run; one queued before stop() never does.
      const epoch = this.#epoch
      const again: Promise<void> = this.#round.catch(() => undefined).then(() => {
        if (this.#again === again) this.#again = null
        return epoch === this.#epoch ? this.round() : undefined
      })
      this.#again = again
    }
    return this.#again
  }

  async #run(): Promise<void> {
    let link: SpaceLogsLink | null
    // 11 §10.1: a join the user has not decided yet takes nothing of the Space's.
    if (joinPending(this.options.directory)) return
    try {
      link = (this.options.link ?? (() => bindingLink(this.options.directory)))()
    } catch {
      link = null
    }
    if (link === null) {
      if (this.#logs) {
        this.#logs.work.closed = true
        if (this.#logs.credentials) this.#logs.credentials.closed = true
        this.#logs = null
        this.#workChanged()
      }
      this.#setHubMissing([])
      return
    }
    this.#members = link.members ?? null
    this.#device = link.device
    const logs = this.#open(link)
    const marker = join(this.options.directory, PUSH_MARKER), settings = logs.settings.model as SettingsSyncModel
    const keys = pushedKeys(this.options.directory)
    if (keys !== null) settings.pushLocal(keys)
    this.#publishUsage(settings)
    // One log stopping (capacity, a key not fetched yet) does not hold back the other.
    let failure: unknown = null
    const missing = new Set(this.#hubMissing)
    const each: [string, OpLog][] = [['conversations', logs.conversations], ['settings', logs.settings], ['work', logs.work], ['sources', logs.sources], ['derived', logs.derived]]
    if (logs.credentials !== null && this.options.credentials?.ready()) each.push(['credentials', logs.credentials])
    for (const [name, log] of each) {
      try {
        await log.sync(link.log(name))
        missing.delete(name)
      } catch (error) {
        // A hub that does not keep this log yet: only the feature waits, the round is fine.
        if (OPTIONAL_HUB_LOGS.has(name) && error instanceof HubFailure && error.code === 'invalid_log') missing.add(name)
        else failure ??= error
      }
    }
    this.#setHubMissing([...missing].sort())
    // After the sync: inputs a removed member sent before it left were read in by now.
    try {
      await this.#forgetRemoved(link, logs.sources)
      if (link.members !== undefined && (logs.derived.model as DerivedModel).forget(link.members)) await logs.derived.persist()
    } catch (error) {
      failure ??= error
    }
    if (!settings.pushPending) rmSync(marker, {force: true})
    // eslint-disable-next-line @typescript-eslint/no-base-to-string -- objects are JSON above; what reaches String() is a primitive TS cannot narrow `{}` to
    this.lastError = failure === null ? null : failure instanceof OpLogStop ? failure.reason : failure instanceof Error ? failure.message : typeof failure === 'object' ? JSON.stringify(failure) : String(failure)
  }

  #setHubMissing(next: readonly string[]): void {
    if (next.join() === this.#hubMissing.join()) return
    this.#hubMissing = next
    const say = this.options.diagnostic ?? (line => { console.error(line) })
    say(next.length > 0 ? `[space-logs] hub_outdated logs=${next.join(',')}` : '[space-logs] hub_outdated cleared')
  }

  /** A member no longer in the Space: its phone's inputs go from memory, then from the log's state. */
  async #forgetRemoved(link: SpaceLogsLink, log: OpLog): Promise<void> {
    if (link.members === undefined) return
    const model = log.model as SourcesLogModel
    const removed = model.senders.filter(sender => !link.members!.has(sender))
    for (const sender of removed) {
      await this.options.host.forgetSourceSender({space: link.hubSpace, sender})
      model.drop(sender)
    }
    if (removed.length > 0) await log.persist()
  }

  /**
   * 14 §3.3, 11 §10.1: the join flow's read of the Space's settings, before any log is attached: the synced settings
   * both sides set to different values. Throws when the Space cannot be read.
   */
  async joinSettings(): Promise<{key: string, space: unknown, mine: unknown}[]> {
    const link = this.options.link ? this.options.link() : await joiningLink(this.options.directory)
    if (link === null) throw new Error('not_joining')
    const model = new SettingsSyncModel({read: () => ({}), write: () => Promise.resolve()})
    const log = OpLog.open({name: 'settings', space: link.hubSpace, model, options: {identity: link.identity, owner: false, ownerNow: () => false, save: () => { /* a one-off pull keeps nothing */ }}})
    await log.pull(link.log('settings'))
    const space = (model.state as {settings: Record<string, unknown>}).settings
    return joinSettingConflicts(space, this.options.host.syncSettings().read(), personalSettingsView(initialState().settings))
  }

  /** 14 §3.3: the settings the user kept from this desktop when joining go out with the next round. */
  keepThisDeviceSettings(keys: string[]): void {
    useThisDeviceSettings(this.options.directory, keys)
  }

  #open(link: SpaceLogsLink): {conversations: OpLog, settings: OpLog, work: OpLog, sources: OpLog, derived: OpLog, credentials: OpLog | null} {
    // A recover gives this desktop a new device id: the settings model writes `device.<id>` for it, so reopen.
    if (this.#logs?.space === link.hubSpace && this.#logs.device === link.device) {
      // The binding is read again every round: after an add, remove or rekey the identity (epoch, content keys,
      // chain) and the owner are new, and the logs must use them.
      for (const log of [this.#logs.conversations, this.#logs.settings, this.#logs.work, this.#logs.sources, this.#logs.derived, this.#logs.credentials]) {
        if (log === null) continue
        log.options.identity = link.identity
        log.options.owner = link.isOwner
        log.options.ownerNow = link.ownerNow
      }
      return this.#logs
    }
    if (this.#logs) {
      this.#logs.work.closed = true
      if (this.#logs.credentials) this.#logs.credentials.closed = true
    }
    const {directory, host} = this.options
    const open = (name: string, file: string, model: (state: Obj | null) => LogModel, key?: Buffer): OpLog => {
      const path = join(directory, file)
      let saved: OpLogFile | null = null
      try {
        const text = readFileSync(path, 'utf8')
        saved = JSON.parse(key ? openCredentialsFile(key, text) : text) as OpLogFile
        if (saved.space !== link.hubSpace || saved.log !== name) saved = null
        // Credentials: baselines belong to the device that reconciled them. A file left by an earlier join of this
        // Space (another device id) would read every value this device has not adopted yet as removed.
        else if (key && (saved as OpLogFile & {device?: unknown}).device !== link.device) saved = null
      } catch {
        saved = null
      }
      const options: OpLogOptions = {identity: link.identity, owner: link.isOwner, ownerNow: link.ownerNow, diagnostic: this.options.diagnostic,
        save: (value: OpLogFile) => writeFileAtomic(path, key ? sealCredentialsFile(key, JSON.stringify({...value, device: link.device})) : JSON.stringify(value), 0o600)}
      return OpLog.open({name, space: link.hubSpace, model: model(saved?.model ?? null), options, file: saved})
    }
    this.#logs = {
      space: link.hubSpace,
      device: link.device,
      conversations: open('conversations', 'conversation-sync.json', state => new ConversationSyncModel(host.syncConversations(), state, opBudget())),
      // 15 §P3: the desktop publishes one read-only tool, `source_read` (board connector-read-1211).
      settings: open('settings', 'settings-sync.json', state => Object.assign(new SettingsSyncModel(ownerBinding(directory, host.syncSettings()), state, link.device, this.options.self ?? thisDesktop()), {tools: desktopPeerTools()})),
      work: open('work', 'work-sync.json', state => new WorkModel(link.device, state, opBudget())),
      // A phone's raw inputs (docs/specs/space-source-sync.md); this desktop only reads them.
      sources: open('sources', 'sources-sync.json', state => new SourcesLogModel(host, link.hubSpace, state, Date.now, this.options.diagnostic ?? (line => { console.error(line) }))),
      // Phase 3: this desktop's Timeline and profile for phones, published only while it updates them (D14).
      derived: open('derived', 'derived-sync.json', state => new DerivedModel({device: link.device, results: () => host.derivedResults(), allows: () => timelineProfileAllows(directory), budget: opBudget()}, state)),
      // 17 §5: sealed, since it holds the values themselves.
      credentials: this.options.credentials ? open('credentials', 'credentials-sync.json', state => new CredentialsModel(this.options.credentials!.binding, state), this.options.credentials.key) : null,
    }
    // Text that passed retention while this desktop was off leaves the file now, not at the next op (PRIVACY.md).
    const sources = this.#logs.sources
    if ((sources.model as SourcesLogModel).unsaved()) void sources.persist().catch(() => { /* still unsaved: the next round writes it */ })
    const credentials = this.#logs.credentials
    // 17 §3.1: baselines kept over a failed round's rollback are saved once that round has ended.
    if (credentials) (credentials.model as CredentialsModel).onLanded = () => { if (this.#logs?.credentials === credentials) void credentials.persist() }
    const work = this.#logs.work
    // A model kept from before a rebind must not overwrite the current log's file.
    ;(work.model as WorkModel).onWrite = () => {
      // Nor one kept while this host is stopped: the next round after start() saves what it queued.
      if (this.#logs?.work !== work || this.#timer === null) return
      void work.persist()
      // An answer or claim goes out at once (another device's card folds within seconds, 15 §P5), after any round
      // already running, which may have collected the queue before this write.
      void (this.#round ?? Promise.resolve()).then(() => {
        if (this.#logs?.work === work && this.#timer !== null) void this.round()
      })
    }
    this.#workChanged()
    return this.#logs
  }
}
