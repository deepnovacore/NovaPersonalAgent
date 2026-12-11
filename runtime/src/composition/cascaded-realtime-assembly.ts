import {LOCAL_TOOL_SCOPE, localMemoryTools, usesLocalToolProfile} from '../personal-agent/conversation-tool-policy.js'
import {configuredPrerecallMeta, retrievalPrerecall} from '../memory/prerecall-port.js'
import {SglangNativeDuplexAdapter} from '../realtime/sglang-native.js'
import {ResponsesModelGateway} from '../model/responses-model-gateway.js'
import {createCompatibleAsrFactory,createCompatibleTtsFactory} from '../realtime/cascaded/openai-compatible-speech.js'
import type {CompatibleSpeechConfig} from '../config/cascaded-realtime-config.js'
import {SelfHostedAsrClient} from '../realtime/cascaded/self-hosted-asr.js'
import {SelfHostedTtsClient} from '../realtime/cascaded/self-hosted-tts.js'
import type {SelfHostedSpeechConfig} from '../config/cascaded-realtime-config.js'
import {createGeminiAsrFactory,createGeminiTtsFactory} from '../realtime/cascaded/gemini-speech.js'
import type {GeminiSpeechConfig} from '../config/cascaded-realtime-config.js'
import {createOpenAIWireProfile} from '../realtime/openai-wire-profile.js'
import {GeminiLiveAdapter} from '../realtime/gemini.js'
import {cascadedAuxiliaryModels, resolveToleratingMissingCredentials} from '../config/config.js'
import {credentialMissingProvider} from '../realtime/credential-missing-provider.js'
import type {CommittedConversationPair} from '../realtime/history.js'
import {transcribeDraft} from '../realtime/cascaded/transcribe.js'
import {DictationError} from '../realtime/dictation.js'
import {createVolcengineFlashAsrFactory,servesOfficialVolcengine} from '../realtime/volcengine/flash-asr.js'
import type {PromptLanguage} from '../realtime/prompt-language.js'
import type {RealtimeTelemetry} from '../realtime/telemetry.js'
import {usageReporterForEndpoint, type UsageReporter} from '../realtime/usage.js'
import {
  capabilitiesFromSettings,
  resolveProviderModelConnection,
  type CascadedEndpointingProviderName,
  type CascadedLlmProviderName,
  type Settings,
  requireQwenRealtime,
  type QwenRealtimeConfig,
  ConfigurationError,
  requireIntegratedRealtime,
  type IntegratedProviderName,
} from '../config/config.js'
import {buildAssembly, type AssemblyOptions} from './assembly.js'
import {
  requireSelectedCascadedRealtimeConfig,
  requireSelectedCascadedLlmConfig,
  requireSelectedCascadedAsrConfig,
  type ArkCascadedLlmConfig,
  type AutoEndpointingConfig,
  type QwenCascadedLlmConfig,
  type VolcengineAsrConfig,
  type VolcengineTtsConfig,
} from '../config/cascaded-realtime-config.js'
import {RealClock, type Clock} from '../core/clock.js'
import {type CodingExecutorResource} from '../executors/coding-executor.js'
import {MonotonicIdFactory, type IdFactory} from '../core/ids.js'
import {factoryForMemoryComposition, personalMemoryFactory} from '../memory/factory.js'
import {unconfiguredModelGateway, OpenAIModelGateway, type ModelGateway} from '../model/model-gateway.js'
import {
  composeRealtime,
  configuredMemoryConsumer,
  plannedMemoryTools,
  validateCodingResource,
  filterDisabledCoding,
  defaultIntake,
  type RealtimeAssembly,
  type RealtimeAssemblyOptions,
} from './realtime-assembly.js'
import {createArkCascadedLlmFactory} from '../realtime/cascaded/ark-llm.js'
import {type CascadedLlmFactory} from '../realtime/cascaded/llm.js'
import type {LlmTransportOptions} from '../realtime/cascaded/llm-stream-limits.js'
import {
  type AsrClient,
  type AsrFactory,
  type EndpointingFactory,
  type TtsClient,
  type TtsFactory,
} from '../realtime/cascaded/ports.js'
import {CascadedRealtimeAdapter,CascadedRealtimeError,type CascadedRealtimeAdapterOptions} from '../realtime/cascaded/adapter.js'
import {CascadedRealtimeProvider} from '../realtime/cascaded/provider.js'
import {createQwenCascadedLlmFactory} from '../realtime/cascaded/qwen-llm.js'
import {frontendInstructions, type FrontendModuleSelection} from '../realtime/frontend-instructions.js'
import {DoubaoAsrClient} from '../realtime/volcengine/asr.js'
import {
  createEndpointingCapabilityFactory,
  type EndpointingCapabilityFactory,
  type LiveKitExecutor,
  type PreparedEndpointingCapability,
} from '../realtime/volcengine/endpointing-capability.js'
import {LiveKitVolcEndpointing} from '../realtime/volcengine/livekit-endpointing.js'
import {SilenceVolcEndpointing} from '../realtime/volcengine/silence-endpointing.js'
import {DoubaoTtsClient} from '../realtime/volcengine/tts.js'
import {type RealtimeProvider} from '../realtime/protocol.js'
import {QwenAudioRealtimeAdapter, type QwenConnector} from '../realtime/qwen.js'
import {createStepFunWireProfile, type IntegratedWireProfile} from '../realtime/integrated-wire-profile.js'
import {webSocketQwenConnector} from '../realtime/qwen-transport.js'

export type {
  ArkCascadedLlmConfig,
  AutoEndpointingConfig,
  QwenCascadedLlmConfig,
  VolcengineAsrConfig,
  VolcengineTtsConfig,
} from '../config/cascaded-realtime-config.js'

export type CascadedAsrClientFactory = (input: {
  readonly onUsage?: UsageReporter
  readonly config: VolcengineAsrConfig
  readonly idFactory: () => string
}) => AsrClient

export type CascadedTtsClientFactory = (input: {
  readonly onUsage?: UsageReporter
  readonly config: VolcengineTtsConfig
  readonly idFactory: () => string
}) => TtsClient

export type QwenCascadedFactory = (input: {
  readonly transport?:LlmTransportOptions
  readonly onUsage?: UsageReporter
  readonly config: QwenCascadedLlmConfig
  readonly clock: Clock
  readonly idFactory: () => string
  readonly instructions: string
}) => CascadedLlmFactory

export type ArkCascadedFactory = (input: {
  readonly transport?:LlmTransportOptions
  readonly onUsage?: UsageReporter
  readonly config: ArkCascadedLlmConfig
  readonly instructions: string
}) => CascadedLlmFactory

export interface BuildCascadedRealtimeAssemblyOptions
  extends Omit<AssemblyOptions, 'gateway'>, Omit<
    RealtimeAssemblyOptions,
    | 'core'
    | 'provider'
    | 'idFactory'
    | 'controlledPreemptiveAlertReconnect'
    | 'preemptiveAlertHistoryRecovery'
    | 'preemptiveAlertHistoryPairs'
  > {
  readonly prerecallPolicy?: CascadedRealtimeAdapterOptions['prerecallPolicy']
  readonly registries?: CascadedProviderRegistries
  readonly supportGateway?: ModelGateway
  readonly endpointingCapability?: EndpointingCapabilityFactory
  readonly asrClient?: CascadedAsrClientFactory
  readonly qwenLlmFactory?: QwenCascadedFactory
  readonly arkLlmFactory?: ArkCascadedFactory
  readonly ttsClient?: CascadedTtsClientFactory
  readonly liveKitExecutor?: LiveKitExecutor
  readonly codexResource?: CodingExecutorResource
}

export interface AutoEndpointingFactoryInput {
  readonly config: AutoEndpointingConfig
  readonly clock: Clock
  readonly capability?: EndpointingCapabilityFactory
  readonly liveKitExecutor?: LiveKitExecutor
}

export interface VolcengineAsrFactoryInput {
  readonly onUsage?: UsageReporter
  readonly config: VolcengineAsrConfig
  readonly ids: IdFactory
  readonly clientFactory?: CascadedAsrClientFactory
}

export interface QwenLlmFactoryInput {
  readonly transport?:LlmTransportOptions
  readonly onUsage?: UsageReporter
  readonly config: QwenCascadedLlmConfig
  readonly clock: Clock
  readonly ids: IdFactory
  readonly instructions: string
  readonly factory?: QwenCascadedFactory
}

export interface ArkLlmFactoryInput {
  readonly transport?:LlmTransportOptions
  readonly onUsage?: UsageReporter
  readonly config: ArkCascadedLlmConfig
  readonly clock: Clock
  readonly ids: IdFactory
  readonly instructions: string
  readonly factory?: ArkCascadedFactory
}

export interface VolcengineTtsFactoryInput {
  readonly onUsage?: UsageReporter
  readonly config: VolcengineTtsConfig
  readonly ids: IdFactory
  readonly clientFactory?: CascadedTtsClientFactory
}

export interface CascadedProviderRegistries {
  readonly endpointing: Readonly<Record<
    CascadedEndpointingProviderName,
    (input: AutoEndpointingFactoryInput) => EndpointingFactory
  >>
  /** `volcengine-flash` transcribes finished dictation clips; calls keep streaming `volcengine`. */
  readonly asr: Readonly<{'openai-compatible'?:(input:CompatibleSpeechFactoryInput)=>AsrFactory;'volcengine-flash'?:(input:VolcengineAsrFactoryInput)=>AsrFactory;volcengine:(input:VolcengineAsrFactoryInput)=>AsrFactory; gemini:(input:GeminiSpeechFactoryInput)=>AsrFactory; 'self-hosted':(input:{config:SelfHostedSpeechConfig})=>AsrFactory}>
  readonly llm: Readonly<{
    readonly qwen: (input: QwenLlmFactoryInput) => CascadedLlmFactory
    readonly ark: (input: ArkLlmFactoryInput) => CascadedLlmFactory
  }>
  readonly tts: Readonly<{'openai-compatible'?:(input:CompatibleSpeechFactoryInput)=>TtsFactory;volcengine:(input:VolcengineTtsFactoryInput)=>TtsFactory; gemini:(input:GeminiSpeechFactoryInput)=>TtsFactory; 'self-hosted':(input:{config:SelfHostedSpeechConfig})=>TtsFactory}>
}

export const cascadedProviderRegistries: CascadedProviderRegistries = Object.freeze({
  endpointing: Object.freeze({
    auto: (input: AutoEndpointingFactoryInput) => {
      const capability = input.capability
        ?? createEndpointingCapabilityFactory({
          clock: input.clock,
          ...(process.env.CODEX_RESOURCES_PATH === undefined ? {}
            : {resourcesPath: process.env.CODEX_RESOURCES_PATH}),
          ...(input.liveKitExecutor === undefined
            ? {}
            : {executor: input.liveKitExecutor}),
        })
      return async (request: Parameters<EndpointingFactory>[0]) => (
        buildEndpointing(await capability(request), input.config, request.telemetry)
      )
    },
  }),
  asr: Object.freeze({
    'openai-compatible':(input:CompatibleSpeechFactoryInput)=>createCompatibleAsrFactory({...input.config,...(input.onUsage?{onUsage:input.onUsage}:{})}),
    'self-hosted':(input:{config:SelfHostedSpeechConfig})=>({openClient:()=>new SelfHostedAsrClient(input.config)}),
    gemini:(input:GeminiSpeechFactoryInput)=>createGeminiAsrFactory({...input.config,...(input.onUsage?{onUsage:input.onUsage}:{})}),
    'volcengine-flash':(input:VolcengineAsrFactoryInput)=>createVolcengineFlashAsrFactory({apiKey:input.config.apiKey,...(input.onUsage?{onUsage:input.onUsage}:{})}),
    volcengine: (input: VolcengineAsrFactoryInput) => ({
      openClient: () => (input.clientFactory ?? defaultAsrClient)({
        ...(input.onUsage === undefined ? {} : {onUsage: input.onUsage}),
        config: input.config,
        idFactory: () => input.ids.next('volcengine'),
      }),
    }),
  }),
  llm: Object.freeze({
    qwen: (input: QwenLlmFactoryInput) => (
      input.factory ?? defaultQwenLlmFactory
    )({
      ...(input.transport?{transport:input.transport}:{}),
      ...(input.onUsage === undefined ? {} : {onUsage: input.onUsage}),
      config: input.config,
      clock: input.clock,
      idFactory: () => input.ids.next('qwen-cascaded'),
      instructions: input.instructions,
    }),
    ark: (input: ArkLlmFactoryInput) => (
      input.factory ?? defaultArkLlmFactory
    )({
      ...(input.transport?{transport:input.transport}:{}),
      ...(input.onUsage === undefined ? {} : {onUsage: input.onUsage}),
      config: input.config,
      instructions: input.instructions,
    }),
  }),
  tts: Object.freeze({
    'openai-compatible':(input:CompatibleSpeechFactoryInput)=>createCompatibleTtsFactory({...input.config,...(input.onUsage?{onUsage:input.onUsage}:{})}),
    'self-hosted':(input:{config:SelfHostedSpeechConfig})=>({openClient:()=>new SelfHostedTtsClient(input.config)}),
    gemini:(input:GeminiSpeechFactoryInput)=>createGeminiTtsFactory({...input.config,...(input.onUsage?{onUsage:input.onUsage}:{})}),
    volcengine: (input: VolcengineTtsFactoryInput) => ({
      openClient: () => (input.clientFactory ?? defaultTtsClient)({
        ...(input.onUsage === undefined ? {} : {onUsage: input.onUsage}),
        config: input.config,
        idFactory: () => input.ids.next('volcengine'),
      }),
    }),
  }),
})

/** Shared desktop host graph: text only; scoped voice graphs are constructed on explicit voice start. */
export function buildTextRealtimeAssembly(
  options:BuildCascadedRealtimeAssemblyOptions,
  registry:CascadedProviderRegistries=options.registries??cascadedProviderRegistries,
):RealtimeAssembly {
  options=filterDisabledCoding(options)
  const localModel=usesLocalToolProfile(options.settings,'text',false)
  validateCodingResource(options)
  // An unconfigured LLM key leaves text unavailable (realtime_credential_missing), never the graph unbuilt.
  const {value:selected,missing:missingCredentials}=resolveToleratingMissingCredentials(()=>requireSelectedCascadedLlmConfig(options.settings))
  const credentialMissing=missingCredentials.length>0
  const clock=options.clock??new RealClock(),ids=options.ids??new MonotonicIdFactory()
  const capabilities=options.capabilities??capabilitiesFromSettings(options.settings)
  const configuredMemory = options.createPersonalMemory || options.memoryComposition ? undefined : personalMemoryFactory(options.settings)
  const createPersonalMemory = options.createPersonalMemory ?? configuredMemory?.factory ?? (options.memoryComposition ? factoryForMemoryComposition(options.memoryComposition, options.settings) : undefined)
  const memoryComposition = options.memoryComposition ?? configuredMemory?.composition
  options = {...options, ...(memoryComposition ? {memoryComposition} : {})}
  const memoryTools=options.memoryTools??plannedMemoryTools({...options,...(createPersonalMemory?{createPersonalMemory}:{})})
  const instructions=frontendInstructions({memoryTools:localModel?localMemoryTools(memoryTools):memoryTools,localModel,search:capabilities.modules.search.enabled,camera:false,coding:capabilities.modules.coding.enabled,gui:!localModel&&options.settings.executors.some(name=>['browser','computer','mobile'].includes(name)),knowledge:capabilities.modules.knowledge.enabled},(options.executorApproval??options.codexResource?.approvalController)!=null)
  const common={clock,ids,instructions,...(options.onUsage===undefined?{}:{onUsage:usageReporterForEndpoint(options.onUsage,selected.config.baseUrl)!})}
  const support=supportComposition(options,selected.provider,selected.config.model,selected.config.apiKey,selected.config.baseUrl,clock,credentialMissing)
  const core=buildAssembly({...options,memoryTools,settings:support.settings,clock,ids,gateway:support.gateway,...((options.executors===undefined&&options.codexResource===undefined)?{}:{executors:[...(options.executors??[]),...(options.codexResource===undefined?[]:[options.codexResource.adapter])]})})
  // Dictation has its own ASR credential, resolved per draft, so it stays available whatever the LLM key.
  // Doubao dictation goes through the flash recording-file model (more accurate on a finished clip)
  // with the same key; if that service fails (not enabled on the account, say) it falls back to streaming.
  const draft=async(pcm:Uint8Array,signal:AbortSignal)=>{
    signal.throwIfAborted()
    const config=requireSelectedCascadedAsrConfig(options.settings)
    const onUsage=options.onUsage===undefined?{}:{onUsage:usageReporterForEndpoint(options.onUsage,config.endpoint)!}
    const streaming=()=>transcribeDraft(selectedAsrFactory(registry,{config,ids,...(options.asrClient===undefined?{}:{clientFactory:options.asrClient}),...onUsage}).openClient(),pcm,signal)
    const flash=(config.provider===undefined||config.provider==='volcengine')&&servesOfficialVolcengine(config.endpoint)&&options.asrClient===undefined
      ?registry.asr['volcengine-flash']?.({config,ids,...onUsage}):undefined
    if(!flash)return streaming()
    try{return await transcribeDraft(flash.openClient(),pcm,signal)}
    catch(error){if(signal.aborted||error instanceof DictationError)throw error;return streaming()}
  }
  const provider=credentialMissing?credentialMissingProvider({textInput:true,transcribeDraft:draft}):(()=>{
    const llmFactory=selected.provider!=='ark'
      ?registry.llm.qwen({...common,config:selected.config,...(options.qwenLlmFactory===undefined?{}:{factory:options.qwenLlmFactory})})
      :registry.llm.ark({...common,config:selected.config,...(options.arkLlmFactory===undefined?{}:{factory:options.arkLlmFactory})})
    return Object.assign(new CascadedRealtimeAdapter({language:options.settings.language,textOnly:true,llm:llmFactory.open(),llmFactory,idFactory:()=>ids.next('text'),
      ...(options.telemetry===undefined?{}:{telemetry:options.telemetry}),
    }),{transcribeDraft:draft})
  })()
  const intake=options.intake??defaultIntake(core,core.gateway,core.settings)
  const composition=composeRealtime(core,provider,{...options,...(localModel?LOCAL_TOOL_SCOPE:{}),memoryReadMode:'text',...(createPersonalMemory===undefined?{}:{createPersonalMemory}),...(intake===undefined?{}:{intake}),idFactory:()=>ids.next('realtime')},{controlledPreemptiveAlertReconnect:false,preemptiveAlertHistoryRecovery:'none',preemptiveAlertHistoryPairs:4})
  return composition
}

export function buildCascadedRealtimeAssembly(
  options: BuildCascadedRealtimeAssemblyOptions,
  registry: CascadedProviderRegistries = options.registries ?? cascadedProviderRegistries,
): RealtimeAssembly {
  options = filterDisabledCoding(options)
  const localModel = usesLocalToolProfile(options.settings, 'voice', false)
  // An unconfigured ASR/LLM/TTS key leaves voice unavailable (realtime_credential_missing); malformed settings still throw.
  const {value: selected, missing: missingCredentials} = resolveToleratingMissingCredentials(() => requireSelectedCascadedRealtimeConfig(options.settings))
  const credentialMissing = missingCredentials.length > 0
  const selection = selected.selection
  validateCodingResource(options)
  const configuredMemory = options.createPersonalMemory || options.memoryComposition ? undefined : personalMemoryFactory(options.settings)
  const createPersonalMemory = options.createPersonalMemory ?? configuredMemory?.factory ?? (options.memoryComposition ? factoryForMemoryComposition(options.memoryComposition, options.settings) : undefined)
  const memoryComposition = options.memoryComposition ?? configuredMemory?.composition
  options = {...options, ...(memoryComposition ? {memoryComposition} : {})}
  const clock = options.clock ?? new RealClock()
  const ids = options.ids ?? new MonotonicIdFactory()
  const capabilities = options.capabilities ?? capabilitiesFromSettings(options.settings)
  const memoryTools = options.memoryTools ?? plannedMemoryTools({...options, ...(createPersonalMemory ? {createPersonalMemory} : {})})
  const currentInstructions = () => frontendInstructions({
    memoryTools: localModel ? localMemoryTools(memoryTools) : memoryTools,
    localModel,
    search: capabilities.modules.search.enabled,
    camera: options.cameraModuleEnabled ?? capabilities.modules.camera.enabled,
    coding: capabilities.modules.coding.enabled,
    gui: !localModel && options.settings.executors.some(name => ['browser', 'computer', 'mobile'].includes(name)),
    knowledge: capabilities.modules.knowledge.enabled,
  }, (options.executorApproval ?? options.codexResource?.approvalController) != null)

  // Speech and LLM clients exist only when every credential they need is configured.
  const speech = credentialMissing ? undefined : (() => {
    const endpointingFactory = registry.endpointing[selection.endpointingProvider]({
      config: selected.endpointing,
      clock,
      ...(options.endpointingCapability === undefined
        ? {}
        : {capability: options.endpointingCapability}),
      ...(options.liveKitExecutor === undefined ? {} : {liveKitExecutor: options.liveKitExecutor}),
    })
    const asrFactory = selectedAsrFactory(registry,{
      ...(options.onUsage === undefined ? {} : {onUsage: usageReporterForEndpoint(options.onUsage, selected.asr.endpoint)!}),
      config: selected.asr,
      ids,
      ...(options.asrClient === undefined ? {} : {clientFactory: options.asrClient}),
    })
    let instructions = currentInstructions()
    const createLlmFactory = () => selected.llm.provider !== 'ark'
      ? registry.llm.qwen({
        ...(options.onUsage === undefined ? {} : {onUsage: usageReporterForEndpoint(options.onUsage, selected.llm.config.baseUrl)!}),
        config: selected.llm.config,
        clock,
        ids,
        instructions,
        ...(options.qwenLlmFactory === undefined ? {} : {factory: options.qwenLlmFactory}),
      })
      : registry.llm.ark({
        ...(options.onUsage === undefined ? {} : {onUsage: usageReporterForEndpoint(options.onUsage, selected.llm.config.baseUrl)!}),
        config: selected.llm.config,
        clock,
        ids,
        instructions,
        ...(options.arkLlmFactory === undefined ? {} : {factory: options.arkLlmFactory}),
    })
    let selectedLlmFactory = createLlmFactory()
    const llmFactory: CascadedLlmFactory = {open: () => {
      const next = currentInstructions()
      if (next !== instructions) { instructions = next; selectedLlmFactory = createLlmFactory() }
      return selectedLlmFactory.open()
    }}
    const ttsFactory = selectedTtsFactory(registry,{
      ...(options.onUsage === undefined ? {} : {onUsage: usageReporterForEndpoint(options.onUsage, selected.tts.endpoint)!}),
      config: selected.tts,
      ids,
      ...(options.ttsClient === undefined ? {} : {clientFactory: options.ttsClient}),
    })
    return {endpointingFactory, asrFactory, llmFactory, ttsFactory}
  })()

  const support = supportComposition(
    options,
    selection.llmProvider,
    selection.llmModel,
    selected.llm.config.apiKey,
    selected.llm.config.baseUrl,
    clock,
    credentialMissing,
  )
  const core = buildAssembly({
    ...options,
    memoryTools,
    settings: support.settings,
    clock,
    ids,
    gateway: support.gateway,
    ...((options.executors === undefined && options.codexResource === undefined)
      ? {}
      : {executors: [...(options.executors ?? []), ...(options.codexResource === undefined ? [] : [options.codexResource.adapter])]}),
  })
  let graphRef: RealtimeAssembly | undefined = undefined
  const consumer = configuredMemoryConsumer(options.settings, 'voice') ?? ''
  const provider: RealtimeProvider = speech === undefined ? credentialMissingProvider() : new CascadedRealtimeProvider({
    ...(options.settings.memory_prerecall_enabled ? {prerecall: retrievalPrerecall(() => graphRef?.retrieval, () => graphRef?.memoryConsumerFingerprint ?? consumer), prerecallMeta: configuredPrerecallMeta(options.settings)} : {}),
    ...(options.prerecallPolicy ? {prerecallPolicy: options.prerecallPolicy} : {}),
    language: options.settings.language,
    ...speech,
    ...(options.telemetry === undefined ? {} : {telemetry: options.telemetry}),
    idFactory: () => ids.next('cascaded'),
  })
  const intake = options.intake ?? defaultIntake(core, core.gateway, core.settings)
  const composition = composeRealtime(core, provider, {
    ...options,
    ...(localModel ? LOCAL_TOOL_SCOPE : {}),
    ...(intake === undefined ? {} : {intake}),
    ...(createPersonalMemory === undefined ? {} : {createPersonalMemory}),
    idFactory: () => ids.next('realtime'),
  }, {
    controlledPreemptiveAlertReconnect: false,
    preemptiveAlertHistoryRecovery: 'none',
    preemptiveAlertHistoryPairs: 4,
  })
  graphRef = composition
  return composition
}

function supportComposition(
  options: BuildCascadedRealtimeAssemblyOptions,
  provider: CascadedLlmProviderName,
  model: string,
  llmApiKey: string,
  selectedBaseUrl: string,
  clock: Clock,
  credentialMissing = false,
): {readonly settings: Settings; readonly gateway: ModelGateway} {
  if (options.supportGateway !== undefined) {
    return {settings: options.settings, gateway: options.supportGateway}
  }
  const connection = {baseUrl: selectedBaseUrl, apiKey: llmApiKey}
  // Without the selected provider's key, support work fails per call; the graph still builds.
  const gateway = credentialMissing && llmApiKey === '' && provider !== 'self-hosted' ? unconfiguredModelGateway
    : provider === 'openai-compatible' && options.settings.openai_compatible_protocol === 'responses'
    ? new ResponsesModelGateway({...connection,...(options.onUsage?{onUsage:options.onUsage}:{})})
    : new OpenAIModelGateway({
    ...(options.onUsage?{onUsage:options.onUsage}:{}),
    baseUrl: connection.baseUrl,
    apiKey: connection.apiKey,
    allowAnonymous: provider === 'self-hosted',
    redirect: ['self-hosted','openai-compatible'].includes(provider) ? 'error' : 'follow',
    ...(provider === 'deepseek'||provider === 'openai'||provider === 'qwen' ? {thinkingControl: provider} : {}),
    clock,
    ...(options.metrics === undefined ? {} : {metrics: options.metrics}),
  })
  // A provider-derived default must never overwrite a lane the desktop routed explicitly.
  // Never enumerate the whole settings object: an unselected provider's credential slot must
  // stay unread even when this override exists.
  const overrides: Record<string, unknown> = cascadedAuxiliaryModels(options.settings, provider, model)
  if (Object.keys(overrides).length === 0) return {settings: options.settings, gateway}
  const settings = Object.create(options.settings) as Settings
  Object.assign(settings, overrides)
  Object.freeze(settings)
  return {settings, gateway}
}

function buildEndpointing(
  prepared: PreparedEndpointingCapability,
  config: AutoEndpointingConfig,
  telemetry?: RealtimeTelemetry,
): LiveKitVolcEndpointing | SilenceVolcEndpointing {
  if (prepared.result.mode !== 'livekit_v1_mini') return new SilenceVolcEndpointing(config)
  if (prepared.surface === undefined || prepared.executor === undefined) {
    throw new CascadedRealtimeError('configuration')
  }
  return new LiveKitVolcEndpointing({
    ...(telemetry === undefined ? {} : {telemetry}),
    surface: prepared.surface,
    executor: prepared.executor,
    config,
  })
}

const defaultAsrClient: CascadedAsrClientFactory = input => new DoubaoAsrClient({
  ...(input.onUsage === undefined ? {} : {onUsage: input.onUsage}),
  endpoint: input.config.endpoint,
  apiKey: input.config.apiKey,
  resourceId: input.config.resourceId,
  chunkMs: input.config.chunkMs,
  ...(input.config.voiceprint ? {voiceprint: input.config.voiceprint} : {}),
  ...(input.config.voiceprintHealthUrl ? {voiceprintHealthUrl: input.config.voiceprintHealthUrl} : {}),
  idFactory: input.idFactory,
})

const defaultTtsClient: CascadedTtsClientFactory = input => new DoubaoTtsClient({
  ...(input.onUsage === undefined ? {} : {onUsage: input.onUsage}),
  endpoint: input.config.endpoint,
  apiKey: input.config.apiKey,
  resourceId: input.config.resourceId,
  voice: input.config.voice,
  outputSampleRate: input.config.outputSampleRate,
  idFactory: input.idFactory,
})

const defaultQwenLlmFactory: QwenCascadedFactory = input => input.config.provider==='openai-compatible' && input.config.protocol==='responses'
  ? createArkCascadedLlmFactory({baseUrl:input.config.baseUrl,apiKey:input.config.apiKey,model:input.config.model,instructions:input.instructions,protocol:'openai-compatible',...input.transport,...(input.onUsage?{onUsage:input.onUsage}:{})})
  : createQwenCascadedLlmFactory({
  ...(input.onUsage === undefined ? {} : {onUsage: input.onUsage}),
  ...input.config,
  ...input.transport,
  instructions: input.instructions,
  clock: input.clock,
  idFactory: input.idFactory,
})

const defaultArkLlmFactory: ArkCascadedFactory = input => createArkCascadedLlmFactory({
  ...(input.onUsage === undefined ? {} : {onUsage: input.onUsage}),
  ...input.config,
  ...input.transport,
  instructions: input.instructions,
})

export interface BuildQwenRealtimeAssemblyOptions
  extends Omit<AssemblyOptions, 'gateway'>, Omit<
    RealtimeAssemblyOptions,
    | 'core'
    | 'provider'
    | 'idFactory'
    | 'controlledPreemptiveAlertReconnect'
    | 'preemptiveAlertHistoryRecovery'
    | 'preemptiveAlertHistoryPairs'
  > {
  /** Deterministic test seam; production uses the bounded WebSocket connector. */
  readonly connector?: QwenConnector
  /** Host-resolved selected-provider config; integrated production never re-resolves settings. */
  readonly qwenConfig?: QwenRealtimeConfig
  /** Host-selected provider; integrated registries never receive host composition options. */
  readonly qwenProvider?: RealtimeProvider
  /** Host-resolved Codex resource; never derived from provider or renderer input. */
  readonly codexResource?: CodingExecutorResource
}

/** Narrow provider-only form used by the integrated provider registry. */
export interface BuildQwenRealtimeProviderOptions {
  readonly history?:readonly CommittedConversationPair[]
  readonly language?: PromptLanguage
  readonly onUsage?: UsageReporter
  readonly telemetry?: RealtimeTelemetry


  readonly config: QwenRealtimeConfig
  readonly connector?: QwenConnector
  readonly idFactory: () => string
  readonly now: () => number
  readonly executorApproval: boolean
  readonly modules?: FrontendModuleSelection
}

function buildIntegratedWireProvider(options: BuildQwenRealtimeProviderOptions, profile?: IntegratedWireProfile): QwenAudioRealtimeAdapter {
  return new QwenAudioRealtimeAdapter({
    ...(options.history===undefined?{}:{history:options.history}),
    ...(options.language === undefined ? {} : {language: options.language}),
    ...(options.onUsage === undefined ? {} : {onUsage: usageReporterForEndpoint(options.onUsage, options.config.url)!}),
    ...(profile === undefined ? {} : {wireProfile: profile}),
    ...(options.telemetry === undefined ? {} : {telemetry: options.telemetry}),
    url: options.config.url,
    apiKey: options.config.apiKey,
    model: options.config.model,
    voice: options.config.voice,
    connector: options.connector ?? webSocketQwenConnector,
    idFactory: options.idFactory,
    now: options.now,
    executorApproval: options.executorApproval,
    ...(options.modules === undefined ? {} : {modules: options.modules}),
  })
}

/**
 * Build the narrow Qwen provider selected by a registry, or one complete ownership graph.
 *
 * The narrow overload cannot see host settings or core resources. Full composition resolves host
 * settings before construction. Connection and rollback remain owned by `RealtimeAssembly.start()`.
 */
export function buildQwenRealtimeAssembly(
  options: BuildQwenRealtimeProviderOptions,
): QwenAudioRealtimeAdapter
export function buildQwenRealtimeAssembly(
  options: BuildQwenRealtimeAssemblyOptions,
): RealtimeAssembly
export function buildQwenRealtimeAssembly(
  options: BuildQwenRealtimeAssemblyOptions | BuildQwenRealtimeProviderOptions,
): RealtimeAssembly | QwenAudioRealtimeAdapter {
  if ('config' in options) {
    return buildIntegratedWireProvider(options)
  }
  options = filterDisabledCoding(options)
  validateCodingResource(options)
  const qwenSettings = options.settings
  const resolved = options.qwenConfig === undefined ? resolveToleratingMissingCredentials(() => requireQwenRealtime(qwenSettings)) : undefined
  const qwen = options.qwenConfig ?? resolved!.value
  const credentialMissing = (resolved?.missing.length ?? 0) > 0
  const integratedProvider = options.settings.integrated_provider
  const nativeProvider = integratedProvider === 'personaplex'
  const supportConnection = nativeProvider ? null : resolveProviderModelConnection(options.settings, integratedProvider)
  const configuredMemory = options.createPersonalMemory || options.memoryComposition ? undefined : personalMemoryFactory(options.settings)
  const createPersonalMemory = options.createPersonalMemory ?? configuredMemory?.factory ?? (options.memoryComposition ? factoryForMemoryComposition(options.memoryComposition, options.settings) : undefined)
  const memoryComposition = options.memoryComposition ?? configuredMemory?.composition
  options = {...options, ...(memoryComposition ? {memoryComposition} : {})}
  const clock = options.clock ?? new RealClock()
  const ids = options.ids ?? new MonotonicIdFactory()
  // The support gateway stays on the selected provider: its own model URL and the credential the
  // host resolved for that same provider. A local serving key never becomes a cloud key.
  const gateway = nativeProvider || supportConnection === null || qwen.apiKey === '' ? unconfiguredModelGateway : new OpenAIModelGateway({
    ...(options.onUsage?{onUsage:options.onUsage}:{}),
    baseUrl: supportConnection.baseUrl,
    apiKey: qwen.apiKey,
    ...(integratedProvider === 'openai' || integratedProvider === 'qwen' ? {thinkingControl: integratedProvider} : {}),
    clock,
    ...(options.metrics === undefined ? {} : {metrics: options.metrics}),
  })
  const core = buildAssembly({
    ...options,
    memoryTools: options.memoryTools ?? plannedMemoryTools({...options, ...(createPersonalMemory ? {createPersonalMemory} : {})}),
    settings: options.settings,
    clock,
    ids,
    gateway: gateway,
    ...((options.executors === undefined && options.codexResource === undefined)
      ? {}
      : {executors: [...(options.executors ?? []), ...(options.codexResource === undefined ? [] : [options.codexResource.adapter])]}),
  })
  const provider = options.qwenProvider ?? (credentialMissing ? credentialMissingProvider() : buildQwenRealtimeAssembly({
    language: options.settings.language,
    ...(options.onUsage === undefined ? {} : {onUsage: options.onUsage}),
    config: qwen,
    ...(options.connector === undefined ? {} : {connector: options.connector}),
    idFactory: () => ids.next('qwen'),
    now: () => clock.now(),
    modules: {
      memoryTools: core.memoryTools,
      search: core.capabilities.modules.search.enabled,
      camera: options.cameraModuleEnabled ?? core.capabilities.modules.camera.enabled,
      coding: core.capabilities.modules.coding.enabled,
      gui: core.settings.executors.some(name => ['browser', 'computer', 'mobile'].includes(name)),
      knowledge: core.capabilities.modules.knowledge.enabled,
    },
    executorApproval: (options.executorApproval ?? options.codexResource?.approvalController) != null,
  }))
  const intake = options.intake ?? defaultIntake(core, core.gateway, core.settings)
  return composeRealtime(core, provider, {
    ...options,
    ...(intake === undefined ? {} : {intake}),
    ...(createPersonalMemory === undefined ? {} : {createPersonalMemory}),
    idFactory: () => ids.next('realtime'),
  }, {
    controlledPreemptiveAlertReconnect: options.settings.integrated_provider === 'qwen'
      && options.settings.qwen_controlled_guard_reconnect,
    preemptiveAlertHistoryRecovery: options.settings.integrated_provider === 'qwen'
      ? options.settings.qwen_guard_history_recovery : 'none',
    preemptiveAlertHistoryPairs: options.settings.qwen_guard_history_pairs,
  })
}

export type BuildIntegratedRealtimeAssemblyOptions = Omit<
  BuildQwenRealtimeAssemblyOptions,
  'qwenConfig' | 'qwenProvider'
>

export type IntegratedQwenFactoryInput = BuildQwenRealtimeProviderOptions

export type IntegratedProviderRegistry = Readonly<Partial<Record<
  IntegratedProviderName,
  (input: IntegratedQwenFactoryInput) => RealtimeProvider
>>>

export const integratedProviderRegistry: Required<IntegratedProviderRegistry> = Object.freeze({
  personaplex: input => new SglangNativeDuplexAdapter({model:'personaplex', url:input.config.url, apiKey:input.config.apiKey, voice:input.config.voice, ...(input.connector ? {connector:input.connector} : {})}),
  qwen: input => buildQwenRealtimeAssembly(input),
  stepfun: input => buildIntegratedWireProvider(input, createStepFunWireProfile()),
  openai: input => buildIntegratedWireProvider(input, createOpenAIWireProfile()),
  gemini: input => new GeminiLiveAdapter({...input.config, ...input, connector:input.connector??webSocketQwenConnector}),
})

export function buildIntegratedRealtimeAssembly(
  options: BuildIntegratedRealtimeAssemblyOptions,
  registry: IntegratedProviderRegistry = integratedProviderRegistry,
): RealtimeAssembly {
  options = filterDisabledCoding(options)
  const provider = options.settings.integrated_provider
  const factory = Object.hasOwn(registry, provider) ? registry[provider] : undefined
  if (factory === undefined) {
    throw new ConfigurationError('INTEGRATED_PROVIDER 无效')
  }
  // An unconfigured provider key leaves voice unavailable (realtime_credential_missing); malformed settings still throw.
  const resolved = resolveToleratingMissingCredentials(() => requireIntegratedRealtime(options.settings))
  const config = Object.freeze({...resolved.value})
  const clock = options.clock ?? new RealClock()
  const ids = options.ids ?? new MonotonicIdFactory()
  const capabilities = options.capabilities ?? capabilitiesFromSettings(options.settings)
  const configuredMemory = options.createPersonalMemory || options.memoryComposition ? undefined : personalMemoryFactory(options.settings)
  const createPersonalMemory = options.createPersonalMemory ?? configuredMemory?.factory ?? (options.memoryComposition ? factoryForMemoryComposition(options.memoryComposition, options.settings) : undefined)
  const memoryComposition = options.memoryComposition ?? configuredMemory?.composition
  options = {...options, ...(memoryComposition ? {memoryComposition} : {})}
  const memoryTools = options.memoryTools ?? plannedMemoryTools({...options, ...(createPersonalMemory ? {createPersonalMemory} : {})})
  const qwenProvider = resolved.missing.length > 0 ? credentialMissingProvider() : factory({
    language: options.settings.language,
    ...(options.onUsage === undefined ? {} : {onUsage: options.onUsage}),
    config,
    ...(options.connector === undefined ? {} : {connector: options.connector}),
    idFactory: () => ids.next(provider),
    now: () => clock.now(),
    modules: {
      memoryTools,
      search: capabilities.modules.search.enabled,
      camera: options.cameraModuleEnabled ?? capabilities.modules.camera.enabled,
      coding: capabilities.modules.coding.enabled,
    gui: options.settings.executors.some(name => ['browser', 'computer', 'mobile'].includes(name)),
      knowledge: capabilities.modules.knowledge.enabled,
    },
    executorApproval: (options.executorApproval ?? options.codexResource?.approvalController) != null,
  })
  return buildQwenRealtimeAssembly({
    ...options,
    clock,
    ids,
    qwenConfig: config,
    qwenProvider,
    memoryTools,
    ...(createPersonalMemory ? {createPersonalMemory} : {}),
  })
}

export type BuildProductionRealtimeAssemblyOptions =
  BuildIntegratedRealtimeAssemblyOptions & BuildCascadedRealtimeAssemblyOptions & {readonly textOnly?: boolean}

export interface ProductionRealtimeAssemblyBuilders {
  readonly text?: (options: BuildCascadedRealtimeAssemblyOptions) => RealtimeAssembly
  readonly integrated?: (
    options: BuildIntegratedRealtimeAssemblyOptions,
  ) => RealtimeAssembly
  readonly cascaded?: (
    options: BuildCascadedRealtimeAssemblyOptions,
  ) => RealtimeAssembly
}

export function buildProductionRealtimeAssembly(
  options: BuildProductionRealtimeAssemblyOptions,
  builders: ProductionRealtimeAssemblyBuilders = {},
): RealtimeAssembly {
  const composition = productionCodingComposition(filterDisabledCoding(options))
  if(options.textOnly)return (builders.text??buildTextRealtimeAssembly)(composition)
  if (options.settings.pipeline_mode === 'integrated') {
    return (builders.integrated ?? buildIntegratedRealtimeAssembly)(composition)
  }
  if (options.settings.pipeline_mode === 'cascaded') {
    return (builders.cascaded ?? buildCascadedRealtimeAssembly)(composition)
  }
  throw new ConfigurationError('PIPELINE_MODE 无效')
}

function productionCodingComposition(
  options: BuildProductionRealtimeAssemblyOptions,
): BuildProductionRealtimeAssemblyOptions {
  const resource = options.codexResource
  if (resource === undefined) return options
  const descriptor = resource.agentDescriptor
  if (descriptor === undefined) throw new ConfigurationError('coding resource must supply its agent descriptor')
  const descriptors = options.agentDescriptors ?? []
  if (descriptors.some(value => value.name === descriptor.name
    || value.ownedChannels.includes(resource.adapter.manifest.name))) {
    throw new ConfigurationError('production coding descriptor cannot be overridden')
  }
  const factory = options.codingAgentControllerFactory ?? resource.agentControllerFactory
  if (factory === undefined) throw new ConfigurationError('coding resource must supply its agent controller factory')
  return {
    ...options,
    codingAgentControllerFactory: factory,
    agentDescriptors: [...descriptors, descriptor],
  }
}

interface CompatibleSpeechFactoryInput {readonly config:CompatibleSpeechConfig;readonly onUsage?:UsageReporter}
interface GeminiSpeechFactoryInput {readonly config:GeminiSpeechConfig;readonly onUsage?:UsageReporter}
export function selectedAsrFactory(registry:CascadedProviderRegistries,input:Omit<VolcengineAsrFactoryInput,'config'>&{config:VolcengineAsrConfig|GeminiSpeechConfig|SelfHostedSpeechConfig|CompatibleSpeechConfig}):AsrFactory {
  if(input.config.provider==='openai-compatible') {
    const factory=registry.asr['openai-compatible'];if(!factory)throw new ConfigurationError('CASCADE_ASR_PROVIDER 无效');return factory({...input,config:input.config})
  }
  return input.config.provider==='self-hosted'?registry.asr['self-hosted']({config:input.config}):input.config.provider==='gemini'?registry.asr.gemini({...input,config:input.config}):registry.asr.volcengine({...input,config:input.config})
}
export function selectedTtsFactory(registry:CascadedProviderRegistries,input:Omit<VolcengineTtsFactoryInput,'config'>&{config:VolcengineTtsConfig|GeminiSpeechConfig|SelfHostedSpeechConfig|CompatibleSpeechConfig}):TtsFactory {
  if(input.config.provider==='openai-compatible') {
    const factory=registry.tts['openai-compatible'];if(!factory)throw new ConfigurationError('CASCADE_TTS_PROVIDER 无效');return factory({...input,config:input.config})
  }
  return input.config.provider==='self-hosted'?registry.tts['self-hosted']({config:input.config}):input.config.provider==='gemini'?registry.tts.gemini({...input,config:input.config}):registry.tts.volcengine({...input,config:input.config})
}
