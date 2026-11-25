import {randomUUID} from 'node:crypto'
import {subscribeHostModelRoutesChanges} from '../space-host/model-settings.js'
import {personalCommandSchema} from '../personal-agent/contracts.js'
import type {PersonalCommandContext} from '../personal-agent/host.js'
import {BlockingConfigurationError, type memoryStatus} from '../config/config.js'
import {DEFAULT_FRONTBRAIN_TOOL_BUDGET} from '../config/capability-registry.js'
import type {CapabilityStatus} from '../config/capability-registry.js'
import type {DesktopStopParentSource} from './desktop-session.js'
import {reportUsage, type UsageReport} from '../realtime/usage.js'
import {CODING_BACKEND_IDS, type CodingBackendId} from '../config/coding-backends.js'
import {rotateCredential} from '../config/credential-rotation.js'
import {startupConfiguration, type StartupConfiguration} from './startup-error.js'

type ParentPort = DesktopStopParentSource & {postMessage(message: unknown): void}
export interface DesktopCapabilityState extends Partial<CapabilityStatus> {
  readonly modules?: CapabilityStatus['modules'] & {readonly memory?: ReturnType<typeof memoryStatus>}
  readonly toolCount: number | null
  readonly toolBudget: number
  readonly state: 'running' | 'startup_failed'
  readonly reason?: 'configuration_required'
  readonly pipeline?: 'integrated' | 'cascaded'
  readonly missing?: readonly string[]
  readonly startupConfiguration?: StartupConfiguration
}
/** Utility IPC only: the renderer WebSocket never admits these host operations. */
export function installDesktopControl(options: {
  readonly parentPort?: ParentPort
  readonly signal: AbortSignal
  readonly status: () => DesktopCapabilityState | undefined
  readonly handle?: (method: string, params: unknown) => Promise<unknown>
  /** Changes the default for new coding sessions only; it never touches running work. */
  readonly updateCodingBackend?: (backend: CodingBackendId) => void
}): {publish(): void; publishUsage: (report: UsageReport) => void; dispose(): void} {
  const port = options.parentPort
  let disposed = false
  let last = ''
  let pending = 0
  const publish = (): void => {
    if (disposed || port === undefined) return
    const status = options.status()
    if (status === undefined) return
    const serialized = JSON.stringify(status)
    if (last === serialized) return
    last = serialized
    port.postMessage({type: 'nova.capabilities', status})
  }
  const receive = (event: unknown): void => {
    const wrapper = event as {readonly data?: unknown}
    const value = (wrapper?.data ?? event) as {readonly type?: unknown; readonly id?: unknown; readonly method?: unknown; readonly params?: unknown}
    if (disposed || value?.type !== 'nova.control.request' || typeof value.id !== 'string' || value.id.length > 80
      || typeof value.method !== 'string' || value.method.length > 80) return
    // A full port still answers, so the main process does not wait out its own timeout.
    if (pending >= 8) { port?.postMessage({type: 'nova.control.reply', id: value.id, error: 'busy'}); return }
    const id = value.id
    const method = value.method
    pending += 1
    void (async () => {
      try {
        let result: unknown
        if (method === 'coding.default.set') {
          const params = value.params as {backend?: unknown} | null
          if (params === null || typeof params !== 'object' || Array.isArray(params)
            || Object.keys(params).length !== 1 || !Object.hasOwn(params, 'backend')
            || !CODING_BACKEND_IDS.includes(params.backend as CodingBackendId) || options.updateCodingBackend === undefined) {
            throw new Error('invalid_coding_backend')
          }
          options.updateCodingBackend(params.backend as CodingBackendId)
          result = {backend: params.backend}
        } else if (method === 'credentials.rotate') {
          // Replaces keys that are already in use; the reply only counts them and never carries a value.
          const params = value.params as {rotations?: unknown} | null
          const list = params !== null && typeof params === 'object' && !Array.isArray(params) && Object.keys(params).length === 1 ? params.rotations : undefined
          if (!Array.isArray(list) || list.length < 1 || list.length > 8) throw new Error('invalid_credentials')
          let applied = 0
          for (const entry of list) {
            const pair = entry as {from?: unknown; to?: unknown} | null
            if (pair === null || typeof pair !== 'object' || Object.keys(pair).length !== 2 || !rotateCredential(pair.from, pair.to)) throw new Error('invalid_credentials')
            applied += 1
          }
          result = {applied}
        } else result = method === 'capabilities.status' ? options.status() : await options.handle?.(method, value.params)
        if (!disposed) port?.postMessage({type: 'nova.control.reply', id, ...(result === undefined ? {error: 'not_ready'} : {result})})
      } catch (error) {
        // A selected coding backend that this host cannot launch is reported by name; everything else stays opaque.
        const code = error instanceof Error && error.message === 'coding_backend_unavailable' ? error.message : 'unavailable'
        if (!disposed) port?.postMessage({type: 'nova.control.reply', id, error: code})
      } finally { pending -= 1 }
    })()
  }
  const unsubscribeModels = subscribeHostModelRoutesChanges(() => {if (!disposed) port?.postMessage({type: 'nova.space.models.changed'})})
  const timer = port === undefined ? undefined : setInterval(publish, 1000)
  timer?.unref()
  function dispose(): void {
    if (disposed) return
    disposed = true
    clearInterval(timer)
    unsubscribeModels()
    port?.off?.('message', receive)
    options.signal.removeEventListener('abort', dispose)
  }
  port?.on('message', receive)
  options.signal.addEventListener('abort', dispose, {once: true})
  if (options.signal.aborted) dispose()
  return {publish, dispose, publishUsage: report => {
    // Final metering may arrive while semantic shutdown is draining.
    reportUsage(port === undefined ? undefined : value => port.postMessage({type: 'nova.usage', report: value}), report)
  }}
}
/** Names only safe configuration keys so the host can offer an actionable startup failure. */
export function desktopConfigurationFailure(error: unknown): DesktopCapabilityState | undefined {
  const configuration = startupConfiguration(error)
  if (configuration !== undefined) return {state: 'startup_failed', toolCount: null,
    toolBudget: DEFAULT_FRONTBRAIN_TOOL_BUDGET, reason: 'configuration_required', startupConfiguration: configuration}
  if (!(error instanceof BlockingConfigurationError)) return undefined
  const missing = error.missing.filter(name => /^[A-Z][A-Z0-9_]{0,63}$/u.test(name)).slice(0, 4)
  return {state: 'startup_failed', toolCount: null, toolBudget: DEFAULT_FRONTBRAIN_TOOL_BUDGET,
    reason: 'configuration_required', pipeline: error.pipeline, missing}
}

export function desktopBudgetFailure(error: unknown): DesktopCapabilityState | undefined {
  const value = error as {readonly code?: unknown; readonly toolCount?: unknown; readonly toolBudget?: unknown}
  if (value?.code !== 'frontbrain_tool_budget_exceeded' || typeof value.toolCount !== 'number' || typeof value.toolBudget !== 'number'
    || !Number.isSafeInteger(value.toolCount) || value.toolCount < 0 || value.toolCount > 100000
    || !Number.isSafeInteger(value.toolBudget) || value.toolBudget < 1 || value.toolBudget > 256) return undefined
  return {state: 'startup_failed', toolCount: value.toolCount, toolBudget: value.toolBudget}
}


/** The settings window may manage Space pairing, sources, connectors and discovery scheduling; nothing that reads memory, feeds or conversations. */
export const PERSONAL_SETTINGS_METHODS: readonly string[] = Object.freeze([
  'space.status', 'space.models.status', 'space.models.configure', 'space.invitation', 'space.pairings', 'space.confirm_pairing', 'space.revoke',
  'state', 'identity.configure', 'sources.add', 'sources.authorize_computer', 'sources.consent', 'sources.pause', 'sources.resume', 'sources.sync', 'sources.disconnect', 'sources.delete',
  'connector.status', 'connector.link', 'connector.complete', 'connector.scopes', 'connector.configure', 'connector.consent',
  'connector.sync', 'connector.pause', 'connector.resume', 'connector.disconnect', 'connector.delete',
  'connector.local_status', 'connector.local_connect', 'connector.local_access',
  'connector.mail_status', 'connector.mail_connect', 'connector.mail_access', 'connector.github_connect', 'discovery.configure',
])
/** The only snapshot fields the settings window may see: no conversations, memory, feed, life, news or understanding. */
export function connectionsProjection(snapshot: unknown): Record<string, unknown> {
  const s = (snapshot ?? {}) as Record<string, unknown>
  const capabilities = (s.capabilities ?? {}) as Record<string, unknown>
  return {
    revision: s.revision,
    sources: Array.isArray(s.sources) ? s.sources : [],
    connectors: s.connectors ?? null,
    settings: s.settings ?? {},
    capabilities: {sources: capabilities.sources === true, discovery: capabilities.discovery === true, voice_messages: capabilities.voice_messages === true},
  }
}
export async function handlePersonalSettings(command: (input: unknown, context?: PersonalCommandContext) => Promise<unknown>, method: string, params: unknown): Promise<unknown> {
  if (!PERSONAL_SETTINGS_METHODS.includes(method)) return {error: 'unsupported'}
  const parsed = personalCommandSchema.safeParse({type: 'personal.command', request_id: randomUUID(), method, params})
  if (!parsed.success) return {error: 'invalid_request'}
  const result = await command(parsed.data, {client_id: 'desktop:local'}) as {ok?: boolean; data?: unknown; error?: string}
  if (result.ok !== true) return {error: result.error ?? 'unavailable'}
  if (method === 'state') return connectionsProjection(result.data)
  // Commands that persist without a payload (discovery.configure) must still read as success across the port.
  return result.data === undefined ? {ok: true} : result.data
}

/** Settings may configure IM; they cannot read memory or authorize tasks through this port. */
export async function handleFeishuSettings(command: (input: unknown) => Promise<unknown>, method: string, params: unknown): Promise<unknown> {
  if (!method.startsWith('feishu.') && !['notifications.status','notifications.configure','notifications.retry'].includes(method)) return {error: 'unsupported'}
  const parsed = personalCommandSchema.safeParse({type: 'personal.command', request_id: randomUUID(), method, params})
  if (!parsed.success) return {error: 'invalid_request'}
  const result = await command(parsed.data) as {ok?: boolean; data?: unknown; error?: string}
  return result.ok === true ? result.data : {error: result.error ?? 'unavailable'}
}
