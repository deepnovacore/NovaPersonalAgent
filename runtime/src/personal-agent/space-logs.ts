import {BroadcastChannel} from 'node:worker_threads'
import {existsSync, mkdirSync, readFileSync, rmSync} from 'node:fs'
import {hostname} from 'node:os'
import {join} from 'node:path'
import {logHintChannel} from '../ledger-v2/live-channel.js'
import {OpLog, OpLogStop, opBudget, type LogModel, type Obj, type OpLogFile, type OpLogOptions} from '../ledger-v2/op-log.js'
import {writeFileAtomic} from '../ledger-v2/space-ledger.js'
import {WorkModel} from '../ledger-v2/work-log.js'
import {sealNotice, type Notice} from '../ledger-v2/push-notice.js'
import {FileBindingStore, SpaceSync} from '../ledger-v2/space-sync.js'
import type {Hub, SyncIdentity} from '../ledger-v2/sync.js'
import {ConversationSyncModel, type DesktopConversations} from './conversation-sync.js'
import {BACKGROUND_OWNER_KEY, SettingsSyncModel, type DeviceInfo, type SettingsBinding} from './settings-sync.js'

// 14 §4.2 on the desktop: the `conversations` and `settings` logs run beside the personal host, on the main
// thread. The memory worker owns the Space binding (13 §6) and is its only writer; this side only reads it each
// round, so a key the worker has not fetched yet stops the round (`missing_key`) until the next one.

/** The local Space id the desktop's binding is stored under (memory-substrate/desktop-space.ts). */
const DESKTOP_SPACE = 'desktop'
/** S7: written by the `owner` action, read by the memory worker every round. */
export const OWNER_PREFERENCE_FILE = 'owner-preference.json'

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
}

/** The worker's binding in `directory`, read only; null while the Space is local. */
export function bindingLink(directory: string): SpaceLogsLink | null {
  const sync = SpaceSync.load(DESKTOP_SPACE, {store: new FileBindingStore(join(directory, 'bindings')), directory})
  if (sync === null || sync.removed) return null
  return {hubSpace: sync.hubSpace, device: sync.device, identity: sync.identity, isOwner: sync.isOwner, ownerNow: () => sync.owns('all'), members: new Set(sync.chain.members.keys()), log: name => sync.session.log(name),
    notify: async (device, ciphertext, tag) => String(((await sync.session.call('POST', '/v1/push/notify', {device, ciphertext, ...(tag ? {tag} : {})})) as {status?: unknown}).status)}
}

const PUSH_MARKER = 'settings-push'

/**
 * 14 §3.3, for the join flow: the next settings round writes all of this desktop's settings to the Space instead
 * of taking the Space's. The marker stays until a round has sent them.
 */
export function useThisDeviceSettings(directory: string): void {
  mkdirSync(directory, {recursive: true})
  writeFileAtomic(join(directory, PUSH_MARKER), '1')
}

/** What this desktop says about itself on the devices page. */
export const thisDesktop = (): DeviceInfo => ({name: hostname(), model: process.platform === 'darwin' ? 'Mac' : process.platform === 'win32' ? 'Windows PC' : 'Linux PC'})

/** The S7 owner choice kept in the Space directory: the `background.owner` setting's place on the desktop. */
function ownerBinding(directory: string, inner: SettingsBinding): SettingsBinding {
  const path = join(directory, OWNER_PREFERENCE_FILE)
  return {
    read: () => {
      const values = inner.read()
      try {
        const v = JSON.parse(readFileSync(path, 'utf8')) as {preference?: unknown}
        values[BACKGROUND_OWNER_KEY] = typeof v.preference === 'string' ? v.preference : 'auto'
      } catch {
        values[BACKGROUND_OWNER_KEY] = 'auto'
      }
      return values
    },
    write: async values => {
      const {[BACKGROUND_OWNER_KEY]: owner, ...rest} = values
      if (BACKGROUND_OWNER_KEY in values) writeFileAtomic(join(directory, OWNER_PREFERENCE_FILE), JSON.stringify({preference: typeof owner === 'string' ? owner : 'auto'}))
      if (Object.keys(rest).length > 0) await inner.write(rest)
    },
  }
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
}

export class SpaceLogs {
  #logs: {space: string, conversations: OpLog, settings: OpLog, work: OpLog} | null = null
  #round: Promise<void> | null = null
  #timer: ReturnType<typeof setInterval> | null = null
  #debounce: ReturnType<typeof setTimeout> | null = null
  #unsubscribe: (() => void) | null = null
  #hints: BroadcastChannel | null = null
  readonly #workWatchers = new Set<() => void>()
  lastError: string | null = null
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
        if (await link.notify(device, sealNotice(Buffer.from(key, 'base64url'), notice), tag) === 'sent') sent++
      } catch { /* Best effort. */ }
    }
    return sent
  }

  get settings(): SettingsSyncModel | null {
    return (this.#logs?.settings.model as SettingsSyncModel | undefined) ?? null
  }

  start(): void {
    this.stop()
    this.#timer = setInterval(() => void this.round(), this.options.intervalMs ?? 60_000)
    this.#timer.unref()
    this.#unsubscribe = this.options.host.subscribe(() => this.#nudge())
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
    if (this.#timer !== null) clearInterval(this.#timer)
    if (this.#debounce !== null) clearTimeout(this.#debounce)
    this.#timer = this.#debounce = null
    this.#unsubscribe?.()
    this.#unsubscribe = null
    this.#hints?.close()
    this.#hints = null
  }

  #nudge(): void {
    if (this.#debounce !== null) return
    this.#debounce = setTimeout(() => {
      this.#debounce = null
      void this.round()
    }, this.options.debounceMs ?? 2_000)
    this.#debounce.unref()
  }

  /** One round of the logs; concurrent calls share it. Never throws: the failure is in `lastError`. */
  round(): Promise<void> {
    this.#round ??= this.#run().finally(() => { this.#round = null })
    return this.#round
  }

  async #run(): Promise<void> {
    let link: SpaceLogsLink | null
    try {
      link = (this.options.link ?? (() => bindingLink(this.options.directory)))()
    } catch {
      link = null
    }
    if (link === null) {
      if (this.#logs) {
        this.#logs.work.closed = true
        this.#logs = null
        this.#workChanged()
      }
      return
    }
    this.#members = link.members ?? null
    this.#device = link.device
    const logs = this.#open(link)
    const marker = join(this.options.directory, PUSH_MARKER), settings = logs.settings.model as SettingsSyncModel
    if (existsSync(marker)) settings.pushLocal()
    // One log stopping (capacity, a key not fetched yet) does not hold back the other.
    let failure: unknown = null
    for (const [name, log] of [['conversations', logs.conversations], ['settings', logs.settings], ['work', logs.work]] as const) {
      try {
        await log.sync(link.log(name))
      } catch (error) {
        failure ??= error
      }
    }
    if (!settings.pushPending) rmSync(marker, {force: true})
    this.lastError = failure === null ? null : failure instanceof OpLogStop ? failure.reason : failure instanceof Error ? failure.message : String(failure)
  }

  #open(link: SpaceLogsLink): {conversations: OpLog, settings: OpLog, work: OpLog} {
    if (this.#logs?.space === link.hubSpace) {
      // The binding is read again every round: after an add, remove, recover or rekey the identity (epoch, content
      // keys, chain) and the owner are new, and the logs must use them.
      for (const log of [this.#logs.conversations, this.#logs.settings, this.#logs.work]) {
        log.options.identity = link.identity
        log.options.owner = link.isOwner
        log.options.ownerNow = link.ownerNow
      }
      return this.#logs
    }
    if (this.#logs) this.#logs.work.closed = true
    const {directory, host} = this.options
    const open = (name: string, file: string, model: (state: Obj | null) => LogModel): OpLog => {
      const path = join(directory, file)
      let saved: OpLogFile | null = null
      try {
        saved = JSON.parse(readFileSync(path, 'utf8')) as OpLogFile
        if (saved.space !== link.hubSpace || saved.log !== name) saved = null
      } catch {
        saved = null
      }
      const options: OpLogOptions = {identity: link.identity, owner: link.isOwner, ownerNow: link.ownerNow, save: (value: OpLogFile) => writeFileAtomic(path, JSON.stringify(value), 0o600)}
      return OpLog.open({name, space: link.hubSpace, model: model(saved?.model ?? null), options, file: saved})
    }
    this.#logs = {
      space: link.hubSpace,
      conversations: open('conversations', 'conversation-sync.json', state => new ConversationSyncModel(host.syncConversations(), state, opBudget())),
      settings: open('settings', 'settings-sync.json', state => new SettingsSyncModel(ownerBinding(directory, host.syncSettings()), state, link.device, this.options.self ?? thisDesktop())),
      work: open('work', 'work-sync.json', state => new WorkModel(link.device, state, opBudget())),
    }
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
