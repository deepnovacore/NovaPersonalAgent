import {createHash} from 'node:crypto'
import type {JsonValue} from '../core/events.js'
import type {CascadedLlmTool} from '../realtime/cascaded/llm.js'
import type {DeviceInfo, DeviceTools} from './settings-sync.js'

// 15 §P3: single tool calls between the devices of a Space. Each device publishes what the others may call as the
// `device.<id>.tools` setting; the conversation loop offers the others' tools under a device prefix and calls them over
// the live channel (12 §7.1, method `tool.<name>`). The callee applies its own approval rules. Mirrors
// clients/flutter/lib/sync/peer_tools.dart.
//
// The desktop publishes one read-only tool, `source_read` (source-read-peer.ts): its synced connector messages for a
// time window. Other work for the computer goes to it as a delegated task (15 §P4), run by its own agent.

/** How long a caller waits for a peer's tool (the callee's own limits are shorter). */
export const PEER_TOOL_TIMEOUT_MS = 120_000

type Language = 'zh-CN' | 'en'
const KIND_LABEL: Record<Language, Record<DeviceTools['kind'], string>> = {'zh-CN': {desktop: '电脑', phone: '手机'}, en: {desktop: 'Computer', phone: 'Phone'}}

/** The model-facing name of `tool` on `device`: stable, and within the 64 characters providers allow. */
export const peerToolName = (device: string, tool: string): string => `peer_${createHash('sha256').update(device).digest('hex').slice(0, 8)}_${tool}`

export interface PeerToolEntry extends CascadedLlmTool {
  readonly description: string
  readonly device: string
  readonly tool: string
  /** "电脑", or "电脑（名字）" when the Space has two of that kind. */
  readonly label: string
  readonly readonly: boolean
}

/**
 * The other members' published tools as model tools, prefixed with the device they run on. A removed device's
 * entries stay in the settings log, so only current `members` count (all, when not known yet).
 */
export function peerToolEntries(tools: Record<string, DeviceTools>, names: Record<string, DeviceInfo>, self: string | null | undefined, language: Language, members?: ReadonlySet<string> | null): PeerToolEntry[] {
  const others = Object.entries(tools).filter(([device]) => device !== self && (members?.has(device) ?? true)).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)
  const kinds = new Map<string, number>()
  for (const [, entry] of others) kinds.set(entry.kind, (kinds.get(entry.kind) ?? 0) + 1)
  const out: PeerToolEntry[] = []
  for (const [device, entry] of others) {
    const base = KIND_LABEL[language][entry.kind]
    const name = names[device]?.name ?? device.slice(0, 8)
    const label = (kinds.get(entry.kind) ?? 0) > 1 ? (language === 'en' ? `${base} (${name})` : `${base}（${name}）`) : base
    const hint = language === 'en'
      ? 'Runs on that device. If it is offline the result says so at once: delegate the work or tell the user instead.'
      : '在那台设备上运行。设备不在线时立刻返回“设备不在线”，可改为委派或告诉用户。'
    for (const tool of entry.tools) {
      // A desktop's `source_read` is reached through the reader's own messages tool, which names the receiving model
      // and keeps the read behind the personal-data fence; it is never offered as a raw peer tool.
      if (tool.name === 'source_read') continue
      out.push({name: peerToolName(device, tool.name), description: `${label}${language === 'en' ? ': ' : '：'}${tool.title}. ${hint} ${tool.description}`.slice(0, 1400),
        parameters: tool.parameters as CascadedLlmTool['parameters'], device, tool: tool.name, label, readonly: tool.readonly})
    }
  }
  return out
}

const FAILURES: Record<string, Record<Language, string>> = {
  offline: {'zh-CN': '设备不在线', en: 'The device is offline'},
  busy: {'zh-CN': '对方设备正忙，没有执行', en: 'The device is busy and did not run it'},
  timeout: {'zh-CN': '等待超时，不确定对方是否已执行', en: 'Timed out; it may or may not have run'},
  disconnected: {'zh-CN': '连接中途断开，不确定对方是否已执行，先在那台设备上确认再决定是否重做', en: 'The connection dropped after sending; it may have run, so check there before repeating it'},
  // TODO(15 §P5): the approval card should come back to this device; until then the user approves on the callee.
  approval_required: {'zh-CN': '对方设备的规则要求先批准，这次没有执行；请用户在那台设备上操作，或把规则改为无需批准', en: 'That device requires approval first, so it did not run; ask the user to act on that device'},
  unknown_method: {'zh-CN': '对方设备不再提供这个工具', en: 'That device no longer offers this tool'},
  unknown_tool: {'zh-CN': '对方设备不再提供这个工具', en: 'That device no longer offers this tool'},
  invalid_params: {'zh-CN': '参数不符合要求', en: 'Invalid arguments'},
  // A call from before the callee's restart: not run now, but it may have run before; never a plain retry.
  stale: {'zh-CN': '对方设备刚重启，这次没有执行；重启前可能已经执行过，先在那台设备上确认再决定是否重做', en: 'That device just restarted and did not run it now; it may have run before the restart, so check there before repeating it'},
  too_large: {'zh-CN': '内容太大，无法传输', en: 'Too large to transfer'},
  unavailable: {'zh-CN': '对方设备暂时无法执行工具', en: 'That device cannot run tools right now'},
}

/** Outcomes after which the call certainly did not run there; after any other (timeout, a lost connection or worker, a restart, the callee's own failure) it may have. */
const NOT_RUN = new Set(['offline', 'busy', 'bad_method', 'unknown_method', 'unknown_tool', 'invalid_params', 'approval_required', 'unavailable'])

/** Main thread → memory worker: one call on another device; `{value}` or `{error: code}`. */
export type DeviceCaller = (to: string, method: string, params: JsonValue, timeoutMs: number) => Promise<{value?: JsonValue, error?: string}>

/** Calls a peer tool and shapes the outcome for the model. Never throws for a call that did not run. */
export async function callPeerTool(call: DeviceCaller, entry: PeerToolEntry, args: JsonValue, language: Language): Promise<JsonValue> {
  let outcome: {value?: JsonValue, error?: string}
  try {
    outcome = await call(entry.device, `tool.${entry.tool}`, args, PEER_TOOL_TIMEOUT_MS)
  } catch {
    // A failure outside the call protocol (the worker lost mid-call): the frame may already be out, so not 'offline'.
    outcome = {error: 'disconnected'}
  }
  if (outcome.error === undefined) return {status: 'completed', device: entry.label, result: outcome.value ?? null}
  const code = outcome.error === 'offline' ? 'device_offline' : outcome.error
  const message = FAILURES[outcome.error]?.[language] ?? (language === 'en' ? `Failed (${outcome.error})` : `执行失败（${outcome.error}）`)
  return {status: 'failed', device: entry.label, code, message, ...(NOT_RUN.has(outcome.error) ? {} : {verified: false})}
}

/** What the conversation loop needs from the Space (set on the personal host by the assembly). */
export interface PeerToolAccess {
  list(language: Language): PeerToolEntry[]
  call(entry: PeerToolEntry, args: JsonValue, language: Language): Promise<JsonValue>
}
