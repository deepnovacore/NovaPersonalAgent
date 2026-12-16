import {asPromise} from '../core/guards.js'
import type {LogModel, LoggedOp, Obj} from '../ledger-v2/op-log.js'
import type {PersonalSettings} from './contracts.js'
import {personaScopesSchema, personaStrengthSchema} from '../persona/persona.js'
import {deviceUsage, type DeviceUsage} from '../usage/device-usage.js'

// 14-conversation-sync-spec.md §3: the `settings` log. One op, `setting.set`; per key the later
// one in hub order wins. Mirrors clients/flutter/lib/sync/settings_sync.dart.

/** 14 §3.1. Everything else stays on the device (§3.2). */
/**
 * docs/specs/space-source-sync.md Phase 2: the Feishu chats the phone chose, `{chats: [chat_id…]}`. The computer that
 * pulls with the phone's synced login reads them; only the phone writes them. How far back is `feishu.sync`'s.
 */
export const FEISHU_CHATS_KEY = 'feishu.chats'
const feishuChats = (v: unknown): boolean => {
  const o = v as Record<string, unknown> | null
  return o !== null && typeof o === 'object' && !Array.isArray(o) && Array.isArray(o.chats) && o.chats.every(id => typeof id === 'string')
}
/**
 * Board feishu-scope-1213: the Space's Feishu switch, written by any device. `{enabled, history_days, organize}`:
 * `history_days` 14, 30 or 0 (every message); `organize` is the user's 「开始整理」 after seeing the estimate. Unset
 * reads as off, 14 days, not organized.
 */
export const FEISHU_SYNC_KEY = 'feishu.sync'
export interface FeishuSyncPolicy {enabled: boolean, history_days: 0 | 14 | 30, organize: boolean}
export const FEISHU_SYNC_DEFAULT: FeishuSyncPolicy = {enabled: false, history_days: 14, organize: false}
export const feishuSyncPolicy = (v: unknown): FeishuSyncPolicy | null => {
  const o = v as Record<string, unknown> | null
  if (o === null || typeof o !== 'object' || Array.isArray(o) || typeof o.enabled !== 'boolean' || typeof o.organize !== 'boolean'
    || (o.history_days !== 0 && o.history_days !== 14 && o.history_days !== 30)) return null
  return {enabled: o.enabled, history_days: o.history_days, organize: o.organize}
}
/**
 * What organizing the Feishu messages read so far would cost, written by the device that pulls so the others can show
 * it: `{messages, chats, low, high, daily_low, daily_high, model, at}`, amounts in CNY; null amounts when the model has
 * no known price.
 */
export const FEISHU_ESTIMATE_KEY = 'feishu.estimate'
export interface FeishuEstimate {messages: number, chats: number, low: number | null, high: number | null, daily_low: number | null, daily_high: number | null, model: string, at: string, reading?: true}
/** Nothing waits to be organized (switched off, or organizing): written instead of clearing, so the others hear it. */
export const FEISHU_ESTIMATE_SETTLED: FeishuEstimate = {messages: 0, chats: 0, low: 0, high: 0, daily_low: 0, daily_high: 0, model: '', at: '1970-01-01T00:00:00.000Z'}
const count = (v: unknown): boolean => Number.isSafeInteger(v) && (v as number) >= 0
const amount = (v: unknown): boolean => v === null || (typeof v === 'number' && Number.isFinite(v) && v >= 0)
export const feishuEstimate = (v: unknown): FeishuEstimate | null => {
  const o = v as Record<string, unknown> | null
  if (o === null || typeof o !== 'object' || Array.isArray(o) || !count(o.messages) || !count(o.chats) || !['low', 'high', 'daily_low', 'daily_high'].every(key => amount(o[key]))
    || typeof o.model !== 'string' || o.model.length > 128 || typeof o.at !== 'string' || !Number.isFinite(Date.parse(o.at)) || (o.reading !== undefined && o.reading !== true)) return null
  return {messages: o.messages as number, chats: o.chats as number, low: o.low as number | null, high: o.high as number | null,
    daily_low: o.daily_low as number | null, daily_high: o.daily_high as number | null, model: o.model, at: o.at, ...(o.reading ? {reading: true as const} : {})}
}
export const SYNCED_SETTINGS = new Set(['user_name', 'assistant_name', 'persona', 'quiet_hours', 'briefing', 'proactive_daily_cap',
  'voice_message_frequency', 'diary_enabled', 'discovery', 'news_rank_fallback', 'background.owner', 'background.owner.extraction', 'task.mode',
  FEISHU_CHATS_KEY, FEISHU_SYNC_KEY, FEISHU_ESTIMATE_KEY])
/** S7 owner chooser: `auto` or a member device id. This one covers the diary, schedules, news and profile. */
export const BACKGROUND_OWNER_KEY = 'background.owner'
/** The same for memory extraction alone. */
export const EXTRACTION_OWNER_KEY = 'background.owner.extraction'
const ownerKey = (key: unknown): boolean => key === BACKGROUND_OWNER_KEY || key === EXTRACTION_OWNER_KEY
/**
 * Board task-permission-1209: how the Space's delegated tasks treat a step, on every device. `auto` (null too): only a
 * critical step asks; `confirm`: every step asks; `read_only`: every step is refused without asking.
 */
export const TASK_MODE_KEY = 'task.mode'
export type TaskMode = 'auto' | 'confirm' | 'read_only'
export const taskMode = (v: unknown): TaskMode | null => v === 'auto' || v === 'confirm' || v === 'read_only' ? v : null
/** Per-device entries `device.<id>` = `{name, model, joinedAt}`, written only by that device (14 §3.1). */
export const DEVICE_KEY_PREFIX = 'device.'
/**
 * Why a device learns no memories, carried beside `extraction: false` so other devices can say it in plain words:
 * `no_memory_key` (no embedding or extraction model key), `memory_off` (memory turned off), `memory_remote` (memory runs
 * on another service), `memory_config` (memory settings do not resolve), `memory_unavailable` (anything else).
 * Readers treat an unknown code as `memory_unavailable`.
 */
export type ExtractionOffReason = 'no_memory_key' | 'memory_off' | 'memory_remote' | 'memory_config' | 'memory_unavailable'
/** `extraction: false`: this device learns no memories (no memory models), so it never owns extraction (S7). */
export interface DeviceInfo {name: string, model: string, joinedAt?: string, extraction?: false, extractionReason?: string,
  /** This device pulls Feishu with the phone's synced login: the phone stops pulling while it owns background work. */
  feishu?: true}
const deviceInfo = (v: unknown): DeviceInfo | null => {
  const o = v as Record<string, unknown> | null
  return o && typeof o === 'object' && typeof o.name === 'string' && typeof o.model === 'string' && (o.joinedAt === undefined || typeof o.joinedAt === 'string') && (o.extraction === undefined || o.extraction === false)
    && (o.extractionReason === undefined || typeof o.extractionReason === 'string') && (o.feishu === undefined || o.feishu === true) ? o as unknown as DeviceInfo : null
}
/** The members that said they learn no memories, from a settings log model's saved state (`settings-sync.json`). */
export function extractionOff(state: unknown): Set<string> {
  const settings = (state as {settings?: unknown} | null | undefined)?.settings
  const out = new Set<string>()
  if (settings === null || typeof settings !== 'object') return out
  for (const [key, value] of Object.entries(settings)) {
    const entry = deviceKey(key)
    if (entry !== null && !entry.tools && deviceInfo(value)?.extraction === false) out.add(entry.device)
  }
  return out
}
/** Why each member in `extractionOff` learns no memories, by device id; an entry without a reason is left out. */
export function extractionOffReasons(state: unknown): Record<string, string> {
  const settings = (state as {settings?: unknown} | null | undefined)?.settings
  const out: Record<string, string> = {}
  if (settings === null || typeof settings !== 'object') return out
  for (const [key, value] of Object.entries(settings)) {
    const entry = deviceKey(key), info = entry !== null && !entry.tools ? deviceInfo(value) : null
    if (info?.extraction === false && info.extractionReason !== undefined) out[entry!.device] = info.extractionReason
  }
  return out
}
/** `device.<id>.tools`: the tools other devices may call here (15 §P3), written only by that device. */
export const DEVICE_TOOLS_SUFFIX = '.tools'
/**
 * One tool another device may call: `name` is the call's method (`tool.<name>`), `title` what the user and the model
 * see, `readonly` whether it only reads (a Plan conversation offers only those).
 */
export interface PeerTool {name: string, title: string, description: string, parameters: Record<string, unknown>, readonly: boolean}
export interface DeviceTools {kind: 'desktop' | 'phone', tools: PeerTool[]}
const TOOL_NAME = /^[a-z0-9_]{1,48}$/u
const DEVICE_ID = /^[A-Za-z0-9_-]{1,256}$/u
const MAX_TOOLS = 32
const isRecord = (v: unknown): v is Record<string, unknown> => v !== null && typeof v === 'object' && !Array.isArray(v)
const peerTool = (v: unknown): v is PeerTool => isRecord(v) && typeof v.name === 'string' && TOOL_NAME.test(v.name) &&
  typeof v.title === 'string' && v.title.length >= 1 && v.title.length <= 40 && typeof v.description === 'string' && v.description.length <= 1000 && isRecord(v.parameters) && v.parameters.type === 'object' && typeof v.readonly === 'boolean'
export const deviceTools = (v: unknown): DeviceTools | null => isRecord(v) && (v.kind === 'desktop' || v.kind === 'phone') && Array.isArray(v.tools) &&
  v.tools.length <= MAX_TOOLS && v.tools.every(peerTool) && new Set(v.tools.map(t => (t).name)).size === v.tools.length ? v as unknown as DeviceTools : null
/** `device.<id>` or `device.<id>.tools` → `{device, tools}`; null for any other key. Device ids carry no dots. */
export const deviceKey = (key: string): {device: string, tools: boolean} | null => {
  if (!key.startsWith(DEVICE_KEY_PREFIX)) return null
  const rest = key.slice(DEVICE_KEY_PREFIX.length)
  const tools = rest.endsWith(DEVICE_TOOLS_SUFFIX)
  const device = tools ? rest.slice(0, -DEVICE_TOOLS_SUFFIX.length) : rest
  return DEVICE_ID.test(device) ? {device, tools} : null
}
/** "Use this device's settings" leaves out the owner choice and the device entries. */
/** `device.<id>.push`: a phone's notification key (12-hub-spec §2.7.1), written only by that phone. */
export const DEVICE_PUSH_SUFFIX = '.push'
export interface DevicePush {v: 1, key: string}
export const devicePush = (v: unknown): DevicePush | null =>
  isRecord(v) && Object.keys(v).length === 2 && v.v === 1 && typeof v.key === 'string' && /^[A-Za-z0-9_-]{43}$/u.test(v.key) ? {v: 1, key: v.key} : null
/** The device of a `device.<id>.push` key, else null. */
export const devicePushKey = (key: string): string | null => {
  if (!key.startsWith(DEVICE_KEY_PREFIX) || !key.endsWith(DEVICE_PUSH_SUFFIX) || key.length <= DEVICE_KEY_PREFIX.length + DEVICE_PUSH_SUFFIX.length) return null
  const device = key.slice(DEVICE_KEY_PREFIX.length, -DEVICE_PUSH_SUFFIX.length)
  return DEVICE_ID.test(device) ? device : null
}
/** `device.<id>.usage`: that device's monthly usage summary (docs/specs/usage-cross-device.md §2), written only by it. */
export const DEVICE_USAGE_SUFFIX = '.usage'
export {deviceUsage, type DeviceUsage}
/** The device of a `device.<id>.usage` key, else null. */
export const deviceUsageKey = (key: string): string | null => {
  if (!key.startsWith(DEVICE_KEY_PREFIX) || !key.endsWith(DEVICE_USAGE_SUFFIX) || key.length <= DEVICE_KEY_PREFIX.length + DEVICE_USAGE_SUFFIX.length) return null
  const device = key.slice(DEVICE_KEY_PREFIX.length, -DEVICE_USAGE_SUFFIX.length)
  return DEVICE_ID.test(device) ? device : null
}
/** The device that alone may write [key], for per-device entries. */
export const keyOwner = (key: string): string | null => deviceKey(key)?.device ?? devicePushKey(key) ?? deviceUsageKey(key)
// The Space's own choices (owners, task mode) are not one device's settings: joining never pushes them.
// Nor the phone's Feishu chats: a computer never chooses them. Nor the Feishu switch and its estimate: joining never
// turns Feishu on for the whole Space.
const pushedKey = (key: string): boolean => !ownerKey(key) && key !== TASK_MODE_KEY && key !== FEISHU_CHATS_KEY && key !== FEISHU_SYNC_KEY && key !== FEISHU_ESTIMATE_KEY && !key.startsWith(DEVICE_KEY_PREFIX)
const pushes = (push: boolean | string[] | undefined, key: string): boolean => pushedKey(key) && (push === true || (Array.isArray(push) && push.includes(key)))

/** 14 §3.3: the persona's portable part, which both kinds of device keep. */
const portable = (key: string, value: unknown): unknown => key === 'persona' && value !== null && typeof value === 'object'
  ? {style: (value as Record<string, unknown>).style ?? null, preset: (value as Record<string, unknown>).preset ?? null} : value

/**
 * 14 §3.3, 11 §10.3: the synced settings a joining device and the Space both set, to different values. A value equal to
 * `defaults` (this device never changed it) is not set.
 */
export function joinSettingConflicts(space: Record<string, unknown>, mine: Record<string, unknown>, defaults: Record<string, unknown>): {key: string, space: unknown, mine: unknown}[] {
  const out: {key: string, space: unknown, mine: unknown}[] = []
  for (const key of SYNCED_SETTINGS) {
    if (!pushedKey(key)) continue
    const theirs = space[key] ?? null, own = mine[key] ?? null
    if (theirs === null || own === null || canon(own) === canon(defaults[key] ?? null)) continue
    if (canon(portable(key, theirs)) !== canon(portable(key, own))) out.push({key, space: theirs, mine: own})
  }
  return out
}
const syncedKey = (key: unknown): key is string => typeof key === 'string' && (SYNCED_SETTINGS.has(key) || keyOwner(key) !== null)

export interface SettingsBinding {
  /** Current local values, only keys this device keeps. */
  read(): Record<string, unknown>
  /** Takes formal values; keys this device has no place for are ignored. */
  write(values: Record<string, unknown>): Promise<void>
}

/** `inner` with `extra` keeping the keys it names (the Feishu chats beside the personal settings). */
export function withSettings(inner: SettingsBinding, extra: SettingsBinding & {keys: ReadonlySet<string>}): SettingsBinding {
  return {
    read: () => ({...inner.read(), ...extra.read()}),
    write: async values => {
      const own = Object.fromEntries(Object.entries(values).filter(([key]) => extra.keys.has(key)))
      const rest = Object.fromEntries(Object.entries(values).filter(([key]) => !extra.keys.has(key)))
      if (Object.keys(own).length > 0) await extra.write(own)
      if (Object.keys(rest).length > 0) await inner.write(rest)
    },
  }
}

/** Key order does not matter: both ends compare sorted JSON. */
const sorted = (value: unknown): unknown => Array.isArray(value) ? value.map(sorted)
  : value !== null && typeof value === 'object' ? Object.fromEntries(Object.keys(value).sort().map(k => [k, sorted((value as Record<string, unknown>)[k])])) : value
const canon = (value: unknown): string => JSON.stringify(sorted(value ?? null))

export class SettingsSyncModel implements LogModel {
  /**
   * `base`: per key, the local value as of the last time it matched the Space (sorted JSON). A key
   * without one was never reconciled: on joining, the Space's value wins over this device's own.
   */
  readonly #state: {settings: Record<string, unknown>, base: Record<string, string>, push?: boolean | string[]}
  /** This device's `device.<id>.tools` (15 §P3); undefined leaves the entry alone. */
  tools?: DeviceTools
  /** This device's `device.<id>.usage`; undefined leaves the entry alone. Set only when it should be written (30 min apart). */
  usage?: DeviceUsage
  constructor(readonly binding: SettingsBinding, state?: Obj | null, readonly device?: string, public self?: DeviceInfo) {
    this.#state = (state as {settings: Record<string, unknown>, base: Record<string, string>} | undefined) ?? {settings: {}, base: {}}
    this.#state.base ??= {}
  }

  #unsent(local: Record<string, unknown>, key: string): boolean {
    return key in local && ((pushes(this.#state.push, key) && local[key] != null) || (key in this.#state.base && canon(local[key]) !== this.#state.base[key]))
  }

  /** Whether the join flow asked the next round to write some of this device's values (14 §3.3). */
  get pushPending(): boolean { return this.#state.push !== undefined && this.#state.push !== false }
  /**
   * 14 §3.3: the next round writes this device's values of `keys` (all pushed keys when omitted), even those equal to
   * the Space's, and keeps them over what it reads first.
   */
  pushLocal(keys?: string[]): void { this.#state.push = keys ?? true }

  /** Runs `change`; if it fails the state is as before, so the engine can apply the same ops again. */
  async #guard(change: () => Promise<void>): Promise<void> {
    const saved = structuredClone(this.#state)
    try { await change() } catch (error) {
      this.#state.settings = saved.settings
      this.#state.base = saved.base
      throw error
    }
  }

  /** Writes formal values and records what the device now holds. */
  async #write(out: Record<string, unknown>): Promise<void> {
    if (Object.keys(out).length === 0) return
    await this.binding.write(out)
    const now = this.binding.read()
    for (const key of Object.keys(out)) if (key in now) this.#state.base[key] = canon(now[key])
  }

  get state(): Obj { return this.#state }
  valid(op: Obj): boolean {
    if (op.type !== 'setting.set' || !syncedKey(op.key)) return false
    if (devicePushKey(op.key) !== null) return op.value === null || devicePush(op.value) !== null
    if (deviceUsageKey(op.key) !== null) return op.value === null || deviceUsage(op.value) !== null
    const entry = deviceKey(op.key)
    return (entry === null || op.value === null || (entry.tools ? deviceTools(op.value) : deviceInfo(op.value)) !== null) &&
      (!ownerKey(op.key) || op.value === null || typeof op.value === 'string') &&
      (op.key !== TASK_MODE_KEY || op.value === null || taskMode(op.value) !== null) &&
      (op.key !== FEISHU_CHATS_KEY || op.value === null || feishuChats(op.value)) &&
      (op.key !== FEISHU_SYNC_KEY || op.value === null || feishuSyncPolicy(op.value) !== null) &&
      (op.key !== FEISHU_ESTIMATE_KEY || op.value === null || feishuEstimate(op.value) !== null)
  }
  /** Every member's name and model, by device id. */
  get deviceNames(): Record<string, DeviceInfo> {
    const out: Record<string, DeviceInfo> = {}
    for (const [key, value] of Object.entries(this.#state.settings)) {
      const entry = deviceKey(key)
      const info = entry !== null && !entry.tools ? deviceInfo(value) : null
      if (info) out[entry!.device] = info
    }
    return out
  }
  /** What each member lets the others call, by device id (15 §P3). */
  get deviceTools(): Record<string, DeviceTools> {
    const out: Record<string, DeviceTools> = {}
    for (const [key, value] of Object.entries(this.#state.settings)) {
      const entry = deviceKey(key)
      const tools = entry?.tools === true ? deviceTools(value) : null
      if (tools) out[entry!.device] = tools
    }
    return out
  }
  /** Each member phone's notification key, by device id (12-hub-spec §2.7.1). */
  get devicePush(): Record<string, DevicePush> {
    const out: Record<string, DevicePush> = {}
    for (const [key, value] of Object.entries(this.#state.settings)) {
      const device = devicePushKey(key), push = device === null ? null : devicePush(value)
      if (push) out[device!] = push
    }
    return out
  }
  /** Each member's monthly usage summary, by device id; a value breaking any rule is left out. */
  get deviceUsage(): Record<string, DeviceUsage> {
    const out: Record<string, DeviceUsage> = {}
    for (const [key, value] of Object.entries(this.#state.settings)) {
      const device = deviceUsageKey(key), usage = device === null ? null : deviceUsage(value)
      if (usage) out[device!] = usage
    }
    return out
  }
  get backgroundOwner(): string { const v = this.#state.settings[BACKGROUND_OWNER_KEY]; return typeof v === 'string' ? v : 'auto' }
  get extractionOwner(): string { const v = this.#state.settings[EXTRACTION_OWNER_KEY]; return typeof v === 'string' ? v : 'auto' }
  erases(): boolean { return false }

  changes(): Promise<Obj[]> {
    return asPromise(() => {
      const ops: Obj[] = []
      const local = this.binding.read()
      // The keys the join flow chose (or true for all), not whether there are any: `pushes` reads the list.
      const push = this.#state.push
      delete this.#state.push
      if (this.device && this.self) local[DEVICE_KEY_PREFIX + this.device] = {...this.self}
      if (this.device && this.tools) local[DEVICE_KEY_PREFIX + this.device + DEVICE_TOOLS_SUFFIX] = structuredClone(this.tools)
      if (this.device && this.usage) local[DEVICE_KEY_PREFIX + this.device + DEVICE_USAGE_SUFFIX] = structuredClone(this.usage)
      for (const [key, value] of Object.entries(local)) {
        if (!syncedKey(key)) continue
        // Only this device writes its own entries.
        const owner = keyOwner(key)
        if (owner !== null && owner !== this.device) continue
        // An unset value is not pushed: it would clear what the Space has.
        const now = canon(value), forced = pushes(push, key) && value != null
        // This device's own entries say what it is now. If the Space holds something else for them (an op another
        // process sent under this device id, or a snapshot from before the last change), they go out again even though
        // `base` already matches: nobody else may correct them.
        const stale = owner !== null && value != null && now !== canon(this.#state.settings[key])
        if (this.#state.base[key] === now && !forced && !stale) continue
        this.#state.base[key] = now
        if (now === canon(this.#state.settings[key]) && !forced) continue
        ops.push({type: 'setting.set', key, value: value ?? null})
        this.#state.settings[key] = value ?? null
      }
      return ops
    })
  }

  apply(ops: LoggedOp[]): Promise<void> {
    return this.#guard(async () => {
      const local = this.binding.read(), out: Record<string, unknown> = {}
      for (const {op, own, from} of ops) {
        const key = op.key as string
        const owner = keyOwner(key)
        if (owner !== null && owner !== from) continue
        // A local change not sent yet is sent next and wins.
        this.#state.settings[key] = op.value
        if (!this.#unsent(local, key) && !own) out[key] = op.value
      }
      await this.#write(out)
    })
  }

  snapshot(): Obj { return {settings: {...this.#state.settings}} }

  restore(snapshot: Obj): Promise<void> {
    return this.#guard(async () => {
      const local = this.binding.read(), next = {...(snapshot.settings as Record<string, unknown> | undefined ?? {})}, out: Record<string, unknown> = {}
      for (const [key, value] of Object.entries(next)) if (!this.#unsent(local, key)) out[key] = value
      this.#state.settings = next
      await this.#write(out)
    })
  }
}

/** The desktop's personal settings as synced keys (14 §3.1); grouped keys travel as one value. */
export function personalSettingsView(settings: PersonalSettings): Record<string, unknown> {
  const pick = (value: unknown): unknown => value === undefined ? null : value
  const briefing = [settings.briefing_outlook_enabled, settings.briefing_review_enabled, settings.briefing_outlook_time,
    settings.briefing_review_time, settings.briefing_weekdays]
  return {
    user_name: pick(settings.user_name), assistant_name: pick(settings.assistant_name),
    // The portable part only: the avatar is a local file and the version a local counter. Strength and scopes travel as
    // the phone writes them (`{style, preset?, strength, scopes}`); a value this device never set is left out, so the other keeps its own.
    // A persona with nothing portable left (only a local avatar) reads as unset, the way the phone writes it.
    persona: settings.persona && (settings.persona.style || settings.persona.preset || settings.persona.strength || settings.persona.scopes) ? {style: settings.persona.style, ...(settings.persona.preset ? {preset: settings.persona.preset} : {}),
      ...(settings.persona.strength ? {strength: settings.persona.strength} : {}), ...(settings.persona.scopes ? {scopes: [...settings.persona.scopes]} : {})} : null,
    quiet_hours: settings.quiet_start || settings.quiet_end ? {start: pick(settings.quiet_start), end: pick(settings.quiet_end)} : null,
    // Unset is null, not a group of nulls: "use this device's settings" must not clear the Space's briefing.
    briefing: briefing.every(v => v === undefined) ? null
      : {outlook_enabled: pick(briefing[0]), review_enabled: pick(briefing[1]), outlook_time: pick(briefing[2]), review_time: pick(briefing[3]), weekdays: pick(briefing[4])},
    proactive_daily_cap: settings.proactive_daily_cap, voice_message_frequency: pick(settings.voice_message_frequency),
    diary_enabled: pick(settings.diary_enabled), discovery: {enabled: settings.discovery_enabled, interval_minutes: settings.discovery_interval_minutes},
    news_rank_fallback: pick(settings.news_rank_fallback),
  }
}

/** Applies synced values to a copy of the settings; the caller validates with the settings schema. */
export function applyPersonalSettings(settings: PersonalSettings, values: Record<string, unknown>): PersonalSettings {
  const next: Record<string, unknown> = {...settings}
  const put = (key: string, value: unknown): void => { if (value === null || value === undefined) delete next[key]; else next[key] = value }
  for (const [key, value] of Object.entries(values)) {
    const group = (value ?? {}) as Record<string, unknown>
    switch (key) {
      case 'persona': {
        const current = settings.persona
        // Unset elsewhere: the portable part goes, the avatar (a local file) stays.
        if (value === null || value === undefined) {
          if (current?.avatar) next.persona = {avatar: current.avatar, style: '', version: (current.version ?? 0) + 1}
          else delete next.persona
          break
        }
        // A strength or scope list the value carries wins; one it leaves out (or one this runtime cannot read) keeps this device's.
        const strength = personaStrengthSchema.safeParse(group.strength), scopes = personaScopesSchema.safeParse(group.scopes)
        const keptStrength = strength.success ? strength.data : current?.strength, keptScopes = scopes.success ? scopes.data : current?.scopes
        next.persona = {...(current?.avatar ? {avatar: current.avatar} : {}), ...(keptStrength ? {strength: keptStrength} : {}), ...(keptScopes ? {scopes: keptScopes} : {}), style: typeof group.style === 'string' ? group.style : '',
          ...(typeof group.preset === 'string' ? {preset: group.preset} : {}), version: (current?.version ?? settings.persona_base_version ?? 0) + 1}
        break
      }
      case 'user_name': case 'assistant_name': case 'voice_message_frequency': case 'diary_enabled': case 'news_rank_fallback': put(key, value); break
      case 'proactive_daily_cap': if (typeof value === 'number') next.proactive_daily_cap = value; break
      case 'quiet_hours': put('quiet_start', group.start); put('quiet_end', group.end); break
      case 'briefing': put('briefing_outlook_enabled', group.outlook_enabled); put('briefing_review_enabled', group.review_enabled)
        put('briefing_outlook_time', group.outlook_time); put('briefing_review_time', group.review_time); put('briefing_weekdays', group.weekdays); break
      case 'discovery': if (typeof group.enabled === 'boolean') next.discovery_enabled = group.enabled
        if (typeof group.interval_minutes === 'number') next.discovery_interval_minutes = group.interval_minutes; break
    }
  }
  return next as unknown as PersonalSettings
}
