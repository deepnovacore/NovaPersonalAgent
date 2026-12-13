import {configuredChatVoiceConsumer, configuredDiscoveryConsumer} from '../memory/consumer.js'
import {FULL_MEMORY_TOOLS, memoryToolsFor, type MemoryToolCapabilities} from '../memory/tool-capabilities.js'
import {createWorkbenchGenerator} from '../model/workbench-writer.js'
import {observeOperation} from '../usage/context.js'
import {draftPersona} from '../persona/persona.js'
import {writeProfileRemark} from '../persona/profile-remark.js'
import {createChatVoiceWriter} from '../personal-agent/chat-voice.js'
import {proposeGoals,type GoalProposerInput} from '../model/goal-writer.js'
import {writeGoalCheckins,writeGoalProgress,type GoalCheckinInput,type GoalProgressUpdateInput} from '../model/goal-checkin-writer.js'
import type {UsageReporter} from '../realtime/usage.js'
import {GatewayProactivity} from '../model/proactivity.js'
import {GatewayTaskVerifier} from '../model/task-verifier.js'
import {GatewayPersonalWriter} from '../model/personal-writer.js'
import {createUnderstandingPipeline} from '../understanding/pipeline.js'
import {createJevJudge} from '../understanding/jev.js'
import {createJevNewsRanker} from '../news/jev-ranking.js'
import {createNewsRanker} from '../news/ranking.js'
import type {HostOptions} from '../personal-agent/host.js'
import {scheduledLocalToolSchemas} from '../personal-agent/scheduled-local-tools.js'
import {CodingProgressNarrationState} from '../realtime/coding-progress-narration.js'
import type {BlackboardSessionOptions} from '../memory/blackboard-session.js'
import {capabilityStatus, type CapabilityRegistry, type CapabilityStatus} from '../config/capability-registry.js'
import {McpSearchTransport} from '../executors/search-mcp.js'
import type {PreparedExternalMcp} from '../executors/mcp.js'
import type {PreparedKnowledge} from '../knowledge/assembly.js'
/**
 * Production assembly: settings in, a serving runtime out.
 *
 * This is the piece Stage 1 acceptance was missing. Everything below it was already
 * ported and tested in isolation; this wires the model gateway, the support model ports,
 * the executor adapters, and `CausalRuntime` into one object a desktop entry can serve.
 *
 * The `fast` slot is deliberately left unwired: v0.2 has no text front brain, and the
 * realtime owner supplies that port along with its own Floor arbitration.
 */

import {
  CausalRuntime,
  type ExecutorAdapter,
  type ModelPort,
} from '../core/causal-runtime.js'
import { RealClock, type Clock } from '../core/clock.js'
import { capabilitiesFromSettings, resolveSelectedModelConnection, resolveModelRoute, resolveVoiceRoute, resolveProactivity, resolveToleratingMissingCredentials, resolveWatchModelConnection, type ProviderModelConnection, type ResolvedModelRoute, type Settings } from '../config/config.js'
import { MonotonicIdFactory, type IdFactory } from '../core/ids.js'
import { GatewayCompressor } from '../model/model-adapters.js'
import { fallbackModelGateway, unconfiguredModelGateway, OpenAIModelGateway, type MetricsSink, type ModelGateway } from '../model/model-gateway.js'
import { ResponsesModelGateway } from '../model/responses-model-gateway.js'
import { classifyProactiveSelection, runProactiveSelection } from '../core/calls.js'
import {
  VisionAgentController,
  VisionAgentControllerCore,
  VisionLifecycleBridge,
  VISION_AGENT_DESCRIPTOR,
} from '../executors/vision.js'
import { DisabledFrameSource } from '../executors/frame-source.js'
import {
  SearchAdapter,
  TavilyTransport,
  type SearchTransport,
} from '../executors/search.js'
import {
  GUARD_MANIFEST,
  WATCH_MANIFEST,
  WatchAdapter,
  type FrameSource,
  type ObservationAdmission,
} from '../executors/watcher.js'
import { MediaStore } from '../core/media-store.js'
import type { ExecutorManifest } from '../core/ports.js'
import type {AgentDescriptor} from '../executors/agent-controller.js'
import { stripLikePython } from '../text/python-text.js'
import { buildSimulator, simManifestRegistry } from '../core/sims.js'
import { compileToolSchema, type CompiledTools } from '../core/tool-schema.js'
import type { ModelCall } from '../core/runtime.js'
import type { Slot } from '../core/slots.js'
import type {RealtimeTelemetry} from '../realtime/telemetry.js'
import {USER_PRIORITY} from '../core/memory.js'

export class AssemblyError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'AssemblyError'
  }
}

export interface AssemblyOptions {
  readonly memoryTools?: MemoryToolCapabilities
  readonly taskHost?: boolean
  readonly includeSchedules?: boolean
  readonly scheduledContext?: boolean
  /** Borrow deployment resources; this scoped core closes only its own state. */
  readonly sharedResources?: boolean
  readonly blackboard?: BlackboardSessionOptions
  readonly conversationId?: string
  readonly settings: Settings
  readonly capabilities?: CapabilityRegistry
  /** Discovery is async and owned by the production entry before synchronous compilation. */
  readonly externalMcp?: PreparedExternalMcp
  readonly knowledge?: PreparedKnowledge
  readonly clock?: Clock
  readonly ids?: IdFactory
  readonly gateway?: ModelGateway
  readonly metrics?: MetricsSink
  readonly onUsage?: UsageReporter
  /** Extra adapters beyond the simulators, keyed by the manifest name they serve. */
  readonly executors?: readonly ExecutorAdapter[]
  /** Test/host seam below SearchAdapter; production constructs TavilyTransport. */
  readonly searchTransport?: SearchTransport
  /** Host capture seam; production is disabled until the desktop capture task wires one. */
  readonly frameSource?: FrameSource
  readonly mediaStore?: MediaStore
  readonly telemetry?: RealtimeTelemetry
  /** False removes all camera-facing model tools, including watch and guard. */
  readonly cameraModuleEnabled?: boolean
  /** Public host-agent descriptors. Codex is registered by the production composition when enabled. */
  readonly agentDescriptors?: readonly AgentDescriptor[]
}

export interface Assembly {
  readonly memoryTools: MemoryToolCapabilities
  readonly taskVerifier?: Pick<GatewayTaskVerifier, 'evaluateTask'>
  readonly settings: Settings
  readonly personalAgentConfig?: {
    path: string
    userScope: string
    newsLanguage: string
    profileParticipantMessages?: boolean
    models: Required<Pick<HostOptions,
      'generateProfile' | 'generateDigests' | 'generateContext' | 'generateWorkbench' | 'generateTimeline' | 'rankNews' | 'understand'
      | 'prepareBrief' | 'prepareProposal' | 'summarizeMemory' | 'discover' | 'proposeGoals' | 'prepareGoalCheckin' | 'updateGoalProgress'>> & Pick<HostOptions, 'rankNewsFallback' | 'discoveryMemoryConsumer' | 'chatVoiceMemoryConsumer' | 'draftPersona' | 'writeProfileRemark' | 'writeChatVoice' | 'replyToFeishuCard'>
    taskVerifier: Pick<GatewayTaskVerifier, 'evaluateTask'>
  }

  readonly capabilities: CapabilityRegistry
  readonly capabilityStatus: CapabilityStatus
  readonly runtime: CausalRuntime
  /** Shell/schedule/intake fallback gateway; the routed support lane when one is configured. */
  readonly gateway: ModelGateway
  readonly supportGateway: ModelGateway
  /** What the assistant says outside a live turn: the routed voice lane, the recommended Gemini model, or the support lane. */
  readonly voiceGateway: ModelGateway
  readonly voiceModel: string
  readonly compressorGateway: ModelGateway
  readonly watchGateway: ModelGateway
  readonly tools: CompiledTools
  readonly manifests: readonly ExecutorManifest[]
  readonly mediaStore: MediaStore
  readonly frameSource: FrameSource
  readonly visionController: VisionAgentController | undefined
  readonly knowledge?: PreparedKnowledge
  start(): Promise<void>
  stop(): Promise<void>
}

/**
 * Resolve the executor adapters the configured names require.
 *
 * A configured name with no adapter is an assembly failure rather than a silent
 * omission: the tool schema would still advertise it to the model, and the first
 * delegation would then fail at dispatch instead of at startup.
 */
function resolveExecutors(
  settings: Settings,
  supplied: readonly ExecutorAdapter[],
  codingEnabled: boolean,
): readonly ExecutorAdapter[] {
  const byName = new Map<string, ExecutorAdapter>()
  for (const adapter of supplied) {
    if (byName.has(adapter.manifest.name)) {
      throw new AssemblyError(`duplicate executor adapter: ${adapter.manifest.name}`)
    }
    byName.set(adapter.manifest.name, adapter)
  }
  const resolved: ExecutorAdapter[] = []
  const missing: string[] = []
  for (const name of settings.executors) {
    const adapter = byName.get(name) ?? buildSimulator(name)
    if (adapter === undefined) {
      missing.push(name)
      continue
    }
    if (codingEnabled || !adapter.manifest.roles.includes('coding')) resolved.push(adapter)
  }
  if (missing.length > 0) {
    throw new AssemblyError(`no adapter for configured executor(s): ${missing.join(', ')}`)
  }
  return resolved
}

/** A missing endpoint is configuration and stays fatal; a missing key only leaves the lane unconfigured. */
function requireEndpoint(connection: ProviderModelConnection): ProviderModelConnection {
  // Never echo configuration values; the name is enough to act on.
  if (connection.baseUrl === '') throw new AssemblyError(`缺少 ${connection.missing ?? 'API_KEY'}`)
  return connection
}

function credentialMissing(connection: ProviderModelConnection): boolean {
  return connection.missing !== null && connection.apiKey === ''
}

function requireTavilyApiKey(settings: Settings, capabilities: CapabilityRegistry): string {
  const key = stripLikePython(capabilities.modules.search.tavily.apiKey ?? (capabilities.modules.search.tavily.apiKeyEnv === 'TAVILY_API_KEY' ? settings.tavily_api_key : null) ?? '')
  if (key === '') {
    throw new AssemblyError(`缺少 ${capabilities.modules.search.tavily.apiKeyEnv}`)
  }
  return key
}

export interface FileBackedFrameSource extends FrameSource {
  readonly isFileBackedFrameSource: true
  restart(): Promise<void>
}

export function isFileBackedFrameSource(source: FrameSource): source is FileBackedFrameSource {
  return 'isFileBackedFrameSource' in source
    && source.isFileBackedFrameSource === true
    && 'restart' in source
    && typeof source.restart === 'function'
}

interface AdmissionGatedFrameSource extends FrameSource {
  admitObservation(): Promise<ObservationAdmission>
}

function isAdmissionGatedFrameSource(source: FrameSource): source is AdmissionGatedFrameSource {
  return 'admitObservation' in source && typeof source.admitObservation === 'function'
}

/**
 * Build the gateway for one explicitly routed lane.
 *
 * A route whose credential is missing becomes an unconfigured gateway: voice still starts
 * and only auxiliary work that needs that lane fails locally. The routed provider owns its
 * canonical endpoint, so provider thinking controls stay exact.
 */
export function buildModelRouteGateway(route: ResolvedModelRoute, options: {
  readonly clock: Clock
  readonly protocol?: 'chat-completions' | 'responses'
  readonly onUsage?: UsageReporter
  readonly metrics?: MetricsSink
}): ModelGateway {
  if (route.missing !== null) return unconfiguredModelGateway
  const usage = options.onUsage === undefined ? {} : {onUsage: options.onUsage}
  if (route.provider === 'openai-compatible' && options.protocol === 'responses') {
    return new ResponsesModelGateway({baseUrl: route.baseUrl, apiKey: route.apiKey, ...usage})
  }
  return new OpenAIModelGateway({
    ...usage,
    baseUrl: route.baseUrl,
    apiKey: route.apiKey,
    allowAnonymous: route.provider === 'self-hosted',
    redirect: route.provider === 'self-hosted' || route.provider === 'openai-compatible' ? 'error' : 'follow',
    ...(route.provider === 'deepseek' || route.provider === 'openai' || route.provider === 'qwen'
      ? {thinkingControl: route.provider} : {}),
    clock: options.clock,
    ...(options.metrics === undefined ? {} : {metrics: options.metrics}),
  })
}

/** Effective settings: explicit route models replace the legacy lane defaults. */
function settingsWithRouteModels(
  settings: Settings,
  conversationTextRoute: ResolvedModelRoute | null,
  supportRoute: ResolvedModelRoute | null,
  compressorRoute: ResolvedModelRoute | null,
  watchRoute: ResolvedModelRoute | null,
): Settings {
  // A loader that already applied the routes (the desktop path) yields an unchanged object, so
  // the historical plain settings object survives. Only a caller that parsed the schema directly
  // needs the route models layered on, and that layering must not enumerate unselected slots.
  const overrides: Record<string, unknown> = {}
  if (conversationTextRoute !== null
    && (settings.cascade_llm_provider !== conversationTextRoute.provider || settings.cascade_llm_model !== conversationTextRoute.model)) {
    overrides.cascade_llm_provider = conversationTextRoute.provider
    overrides.cascade_llm_model = conversationTextRoute.model
  }
  if (supportRoute !== null && settings.support_model !== supportRoute.model) overrides.support_model = supportRoute.model
  if (compressorRoute !== null && settings.compressor_model !== compressorRoute.model) overrides.compressor_model = compressorRoute.model
  if (watchRoute !== null && settings.watch_model !== watchRoute.model) overrides.watch_model = watchRoute.model
  if (Object.keys(overrides).length === 0) return settings
  const routed = Object.create(settings) as Settings
  Object.assign(routed, overrides)
  return Object.freeze(routed)
}

/**
 * Build the runtime the desktop entry serves.
 *
 * The support model ports are wired as `ModelPort`s over one gateway; Proactive selection and
 * compressor are single completions, matching the oracle.
 */
export function buildAssembly(options: AssemblyOptions): Assembly {
  const {settings} = options
  const loadedCapabilities = options.capabilities ?? options.externalMcp?.capabilities ?? capabilitiesFromSettings(settings)
  if (Object.values(loadedCapabilities.mcpServers).some(server => server.enabled && server.exposeTo.frontbrain)
    && options.externalMcp === undefined) throw new AssemblyError('external_mcp_discovery_required')
  if (options.externalMcp !== undefined && options.externalMcp.capabilities !== loadedCapabilities) {
    throw new AssemblyError('external_mcp_configuration_mismatch')
  }
  const capabilities = options.cameraModuleEnabled === undefined ? loadedCapabilities : {
    ...loadedCapabilities, modules: {...loadedCapabilities.modules, camera: {enabled: options.cameraModuleEnabled}},
  }
  if (capabilities.modules.knowledge.enabled && options.knowledge === undefined) throw new AssemblyError('knowledge_preparation_required')
  if (options.knowledge !== undefined && (options.knowledge.capabilities !== loadedCapabilities || !capabilities.modules.knowledge.enabled)) {
    throw new AssemblyError('knowledge_configuration_mismatch')
  }
  const clock = options.clock ?? new RealClock()
  const ids = options.ids ?? new MonotonicIdFactory()
  // Explicit lanes own their provider/model; an unrouted lane keeps the historical defaults.
  const conversationTextRoute = resolveModelRoute(settings, 'conversationText')
  const supportRoute = resolveModelRoute(settings, 'support')
  const compressorRoute = resolveModelRoute(settings, 'compressor')
  const watchRoute = resolveModelRoute(settings, 'watch')
  const routedSettings = settingsWithRouteModels(settings, conversationTextRoute, supportRoute, compressorRoute, watchRoute)

  // Preserve Python's validation order: the model credential is checked before
  // Tavily when neither production transport is injected.
  const nativeWithoutSupport = settings.pipeline_mode === 'integrated' && settings.integrated_provider === 'personaplex'
  const selectedConnection = resolveSelectedModelConnection(settings)
  let baseGateway: ModelGateway | undefined = options.gateway
  const legacyBaseGateway = (): ModelGateway => baseGateway ??= (nativeWithoutSupport || selectedConnection === null
    || credentialMissing(requireEndpoint(selectedConnection)) ? unconfiguredModelGateway : new OpenAIModelGateway({
    ...(options.onUsage?{onUsage:options.onUsage}:{}),
    baseUrl: selectedConnection.baseUrl,
    apiKey: selectedConnection.apiKey,
    allowAnonymous: selectedConnection.provider === 'self-hosted',
    clock,
    ...(options.metrics === undefined ? {} : {metrics: options.metrics}),
  }))
  const routeGateway = (route: ResolvedModelRoute): ModelGateway => buildModelRouteGateway(route, {
    clock,
    protocol: settings.openai_compatible_protocol,
    ...(options.onUsage?{onUsage:options.onUsage}:{}),
    ...(options.metrics === undefined ? {} : {metrics: options.metrics}),
  })
  const supportGateway = supportRoute === null ? legacyBaseGateway() : routeGateway(supportRoute)
  const compressorGateway = compressorRoute === null ? supportGateway : routeGateway(compressorRoute)
  const voiceRoute = resolveVoiceRoute(settings)
  // Falls back to the support model on any call-time failure, not only when the route is missing.
  const voiceGateway = voiceRoute === null || voiceRoute.missing !== null ? supportGateway : fallbackModelGateway(routeGateway(voiceRoute), voiceRoute.model, supportGateway, routedSettings.support_model)
  const voiceModel = voiceRoute === null || voiceRoute.missing !== null ? routedSettings.support_model : voiceRoute.model
  const searchTransport: SearchTransport | undefined = !capabilities.modules.search.enabled ? undefined : options.searchTransport
    ?? (capabilities.modules.search.provider === 'mcp'
      ? new McpSearchTransport(capabilities.modules.search.mcp!)
      : new TavilyTransport(requireTavilyApiKey(settings, capabilities)))
  const mediaStore = options.mediaStore ?? new MediaStore()
  const frameSource = options.frameSource ?? new DisabledFrameSource()
  const cameraModuleEnabled = options.cameraModuleEnabled ?? capabilities.modules.camera.enabled
  const cameraReserved = new Set(['mcp__nova_camera', 'mcp__nova_knowledge', 'watch', 'guard'])
  const suppliedReserved = (options.executors ?? []).find(adapter => cameraReserved.has(adapter.manifest.name))
  const configuredReserved = settings.executors.find(name => cameraReserved.has(name))
  if (suppliedReserved !== undefined || configuredReserved !== undefined) {
    throw new AssemblyError(`built-in executor cannot be overridden: ${suppliedReserved?.manifest.name ?? configuredReserved}`)
  }
  const watchModel = stripLikePython(routedSettings.watch_model ?? '') || routedSettings.fast_model
  // A vision watch model without its key fails per call, like an unconfigured routed lane.
  const watchResolution = watchRoute === null
    && (cameraModuleEnabled || routedSettings.executors.some(name => ['browser', 'computer', 'mobile'].includes(name)))
    ? resolveToleratingMissingCredentials(() => resolveWatchModelConnection(routedSettings)) : null
  const watchConnection = watchResolution?.value ?? null
  const watchGateway = watchRoute !== null ? routeGateway(watchRoute)
    : watchResolution !== null && watchResolution.missing.length > 0 ? unconfiguredModelGateway
    : watchConnection === null ? baseGateway ?? supportGateway : new OpenAIModelGateway({
      ...(options.onUsage?{onUsage:options.onUsage}:{}),
      ...watchConnection, clock, ...(options.metrics === undefined ? {} : {metrics: options.metrics}),
    })
  const visionLifecycle = cameraModuleEnabled ? new VisionLifecycleBridge() : undefined

  const search = searchTransport === undefined ? undefined : new SearchAdapter(searchTransport)
  const admissionOptions = isAdmissionGatedFrameSource(frameSource)
    ? {
        admitObservation: () => frameSource.admitObservation(),
        ...(options.telemetry === undefined
          ? {}
          : {onObservationAdmission: (
              status: ObservationAdmission,
              executor: 'watch' | 'guard',
            ): void => {
              try {
                options.telemetry?.record('camera.admission', {
                  executor,
                  status,
                  phase: 'pre_arm',
                  admitted: status === 'granted',
                })
              } catch { /* telemetry cannot change admission */ }
            }}),
      }
    : {}
  const captureEnabled = !(frameSource instanceof DisabledFrameSource)
  const watch = cameraModuleEnabled ? new WatchAdapter({
    manifest: WATCH_MANIFEST, source: frameSource, gateway: watchGateway, mediaStore, model: watchModel,
    captureEnabled, deviceId: settings.monitor_camera_device_id, ...admissionOptions,
    ...(visionLifecycle === undefined ? {} : {onMonitorLifecycle: {
      admission: (delegateId, status) => visionLifecycle.admission(delegateId, status),
      hit: delegateId => visionLifecycle.hit(delegateId),
      terminal: delegateId => visionLifecycle.terminal(delegateId),
    }}),
  }) : undefined
  const guard = cameraModuleEnabled ? new WatchAdapter({
    manifest: GUARD_MANIFEST, source: frameSource, gateway: watchGateway, mediaStore, model: watchModel,
    captureEnabled, deviceId: settings.monitor_camera_device_id, ...admissionOptions,
    ...(visionLifecycle === undefined ? {} : {onMonitorLifecycle: {
      admission: (delegateId, status) => visionLifecycle.admission(delegateId, status),
      hit: delegateId => visionLifecycle.hit(delegateId),
      terminal: delegateId => visionLifecycle.terminal(delegateId),
    }}),
  }) : undefined
  const configuredExecutors = resolveExecutors(settings, options.executors ?? [], capabilities.modules.coding.enabled)
  const executors = [
    ...(options.knowledge === undefined ? [] : [options.knowledge.adapter]),
    ...options.externalMcp?.adapters ?? [],
    ...(search === undefined ? [] : [search]),
    ...(watch === undefined || guard === undefined ? [] : [watch, guard]),
    ...configuredExecutors,
  ]
  const manifests = executors.map(adapter => adapter.manifest)
  const agentDescriptors = [
    ...(options.agentDescriptors ?? []).filter(descriptor => capabilities.modules.coding.enabled
      || !descriptor.ownedChannels.some(channel => (options.executors ?? []).some(adapter => adapter.manifest.name === channel && adapter.manifest.roles.includes('coding')))),
    ...(cameraModuleEnabled ? [VISION_AGENT_DESCRIPTOR] : []),
  ]
  const tools = compileToolSchema(manifests.filter(manifest => manifest.name !== 'mcp__nova_knowledge'), {memory: memoryToolsFor(options.memoryTools ?? FULL_MEMORY_TOOLS, {scheduled: options.scheduledContext === true}), agentDescriptors, includeTasks: options.taskHost === true, includeSchedules:options.includeSchedules===true, includeAppContext:options.scheduledContext===true,...(options.scheduledContext===true?{scheduledLocalTools:scheduledLocalToolSchemas()}:{})})

  const proactive = new GatewayProactivity({
    gateway: supportGateway,
    model: routedSettings.support_model,
    proactivityPreset: settings.proactivity_preset,
  })
  const writer = new GatewayPersonalWriter({gateway: supportGateway,model:routedSettings.support_model})
  const taskVerifier = new GatewayTaskVerifier({gateway: supportGateway,model:routedSettings.support_model,vision:{gateway:watchGateway,model:watchModel}})
  const jev = {apiKey:settings.openrouter_api_key ?? '',...(options.onUsage?{onUsage:options.onUsage}:{})}
  const compressor = new GatewayCompressor({gateway: compressorGateway, model: routedSettings.compressor_model})

  const proactivity = resolveProactivity(settings)
  const models: Partial<Record<Slot, ModelPort>> = {
    'surrogate.watch': {
      complete: async (call: ModelCall, signal: AbortSignal) => {
        const view = call.context_view
        if (view === undefined) throw new AssemblyError('surrogate slot requires a ContextView')
        const record = await runProactiveSelection(proactive, {view, reason: call.reason, signal})
        try {
          options.telemetry?.record('surrogate.verdict', {
            disposition: classifyProactiveSelection(record),
            offered_count: record.offered.length,
            preset: settings.proactivity_preset,
            progress_class: record.output.progress_class,
            suppressed: call.reason.kind === 'progress'
              && record.output.speak
              && record.output.progress_class === null,
            trigger_kind: call.reason.kind,
          })
        } catch { /* telemetry cannot change arbitration */ }
        return record.output
      },
    },
    compress: {
      complete: async (call: ModelCall, signal: AbortSignal) => {
        const channel = call.channel
        const items = call.compression_items
        if (channel === undefined || items === undefined) {
          throw new AssemblyError('compress slot requires a channel and its items')
        }
        return {
          channel,
          summary: await compressor.compress(items, signal),
        }
      },
    },
  }

  const runtime = new CausalRuntime({
    codingProgressNarration: new CodingProgressNarrationState(settings.coding_progress_narration),
    ...(options.blackboard === undefined ? {} : {blackboard: options.blackboard}),
    ...(options.conversationId === undefined ? {} : {conversationId: options.conversationId}),
    clock,
    ids,
    models,
    executors,
    suggestionCooldown: proactivity.cooldown,
    freshWindow: proactivity.fresh_window,
    ...(options.scheduledContext === true ? {triggers: true} : {}),
  })
  const visionController = visionLifecycle === undefined ? undefined : (() => {
    const vision = new VisionAgentControllerCore({
      gateway: watchGateway, watchModel, requestIdFactory: () => ids.next('vision'), lifecycleSink: visionLifecycle,
      runtimePort: {dispatch: async request => {
        if (!request.stillWanted()) return {accepted: false, delegate_id: null}
        const admission = await runtime.dispatchExternal({
          executor: request.channel, op: request.op, request: request.request, origin_ref: request.origin_ref,
        }, {
          kind: 'realtime_tool', priority: USER_PRIORITY, routing_class: 'user_awaited',
          origin: null, selected_suggestion: null,
        }, undefined, request.stillWanted)
        return {accepted: admission.accepted, delegate_id: admission.delegate_id}
      }},
    })
    visionLifecycle.attach(vision)
    return new VisionAgentController({core: vision})
  })()

  let started = false
  let memoryStopped = false
  let lifecycle = Promise.resolve()
  const serializeLifecycle = (operation: () => Promise<void>): Promise<void> => {
    const pending = lifecycle.catch(() => undefined).then(operation)
    lifecycle = pending
    return pending
  }
  return {
    settings: routedSettings, taskVerifier,
    ...(options.blackboard===undefined?{}:{personalAgentConfig: {path: options.blackboard.path + '.personal.json', userScope: settings.blackboard_owner_id, newsLanguage: settings.news_language, profileParticipantMessages: settings.profile_participant_messages, taskVerifier, models: {
      generateProfile: observeOperation('profile',writer.generateProfile),
      generateDigests: observeOperation('digest',writer.generateDigests),
      generateContext: observeOperation('context',writer.generateContext),
      replyToFeishuCard: async (prompt,signal)=>(await supportGateway.complete({
        model:routedSettings.support_model,
        system:'You are a NearSide assistant handling a Feishu card. Use only the provided evidence and user messages. Never claim to have used tools or contacted anyone.',
        prompt,signal,timeoutSeconds:90,reasoning:'disabled',maxTokens:800,
      })).text,
      generateWorkbench: observeOperation('context',createWorkbenchGenerator(supportGateway,routedSettings.support_model)),
      generateTimeline:observeOperation('timeline',writer.generateTimeline),
      rankNews: observeOperation('news',createJevNewsRanker(jev)),
      // Used when the OpenRouter key is missing or Jev fails (expired key, arrears, outage); the host decides per ranking whether the user still allows it.
      rankNewsFallback: observeOperation('news',createNewsRanker(supportGateway,routedSettings.support_model)),
      understand: observeOperation('understanding',createUnderstandingPipeline({gateway:supportGateway,model:routedSettings.support_model,...(jev.apiKey.trim()?{judge:createJevJudge(jev)}:{})})),
      prepareBrief: observeOperation('digest',writer.prepareBrief.bind(writer)),
      prepareProposal: observeOperation('proactivity',writer.prepareProposal.bind(writer)),
      summarizeMemory: observeOperation('memory',writer.summarizeMemory.bind(writer)),
      discoveryMemoryConsumer:()=>configuredDiscoveryConsumer(settings),
      chatVoiceMemoryConsumer:()=>configuredChatVoiceConsumer(settings),
      discover: observeOperation('proactivity',async (snapshot,signal)=>{
        const {proposals,diagnostics}=await proactive.discoverDetailed(snapshot,signal)
        try{options.telemetry?.record('discovery.candidates',{evidence_refs:snapshot.evidence_refs,snippet_refs:snapshot.retrieval?.snippets.map(row=>row.evidence_id)??[],memory_refs:snapshot.memory.map(row=>({entry_id:row.id,version:row.version})),daily_budget_remaining:snapshot.daily_budget_remaining??null,diagnostics:{...diagnostics},proposals:proposals.map(({timing,...proposal})=>timing?{...proposal,timing}:proposal)})}catch{/* diagnostics must not change admission */}
        return proposals
      }),
      proposeGoals: observeOperation('proactivity',(input:GoalProposerInput,signal:AbortSignal)=>proposeGoals(supportGateway,routedSettings.support_model,input,signal)),
      prepareGoalCheckin: observeOperation('proactivity',(input:GoalCheckinInput,signal:AbortSignal)=>writeGoalCheckins(supportGateway,routedSettings.support_model,input,signal)),
      updateGoalProgress: observeOperation('proactivity',(input:GoalProgressUpdateInput,signal:AbortSignal)=>writeGoalProgress(supportGateway,routedSettings.support_model,input,signal)),
      writeProfileRemark: observeOperation('profile',(input,signal)=>writeProfileRemark(voiceGateway,voiceModel,input,signal)),
      writeChatVoice: observeOperation('proactivity',createChatVoiceWriter(voiceGateway,voiceModel)),
      draftPersona: observeOperation('other',(input,signal)=>draftPersona({gateway:supportGateway,model:routedSettings.support_model,signal,...input})),
    }}}),
    capabilities,
    capabilityStatus: capabilityStatus(capabilities, tools.schemas.length),
    runtime,
    gateway: supportGateway,
    supportGateway,
    voiceGateway,
    voiceModel,
    compressorGateway,
    watchGateway,
    tools,
    memoryTools: options.memoryTools ?? FULL_MEMORY_TOOLS,
    manifests,
    mediaStore,
    frameSource,
    visionController,
    ...(options.knowledge === undefined ? {} : {knowledge: options.knowledge}),
    start(): Promise<void> {
      return serializeLifecycle(async () => {
        if (memoryStopped) throw new AssemblyError('persistent assembly cannot restart after stop')
        if (started) return
        if (options.blackboard !== undefined) await runtime.openMemory()
        started = true
      })
    },
    stop(): Promise<void> {
      return serializeLifecycle(async () => {
        memoryStopped = options.blackboard !== undefined
        const failures: unknown[] = []
        watch?.close()
        guard?.close()
        for (const close of [
          () => runtime.closeMemory(),
          () => options.sharedResources ? undefined : options.knowledge?.close(),
          () => options.sharedResources ? undefined : options.externalMcp?.close(),
          () => searchTransport?.close?.(),
          async () => {
            if (!options.sharedResources && started && cameraModuleEnabled) {
              await frameSource.stop()
            }
            started = false
          },
        ]) {
          try {await close()} catch (error) {failures.push(error)}
        }
        if (failures.length > 0) throw failures[0]
      })
    },
  }
}

export { simManifestRegistry }
