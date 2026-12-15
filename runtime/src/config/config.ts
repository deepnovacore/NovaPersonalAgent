import {homedir} from 'node:os'
import {environmentHome, legacyDataRootActive, mapLegacyDataPath, rebaseDataRootDefault} from './data-root.js'
import {resolve} from 'node:path'
import {parseCapabilityRegistry, type CapabilityRegistry} from './capability-registry.js'
import {CODING_BACKEND_IDS} from './coding-backends.js'
import {CASCADED_ASR_PROVIDERS, CASCADED_LLM_PROVIDERS, CASCADED_TTS_PROVIDERS, INTEGRATED_PROVIDERS, requiredVoiceCredentials} from './voice-credentials.js'
import {isIP} from 'node:net'
import {
  DASHSCOPE_COMPATIBLE_BASE_URL,
  DEEPSEEK_BASE_URL,
  GEMINI_BASE_URL,
  MODEL_ROUTE_LANE_PROVIDERS,
  MODEL_ROUTE_PROVIDER_METADATA,
  OPENAI_BASE_URL,
  STEPFUN_COMPATIBLE_BASE_URL,
  ModelRoutesParseError,
  modelRoutesSchema,
  modelRouteProviders,
  parseModelRoutes,
  type ModelRouteLane,
  type ModelRouteProvider,
  type ModelRoutes,
} from './model-routes.js'
import { z } from 'zod'
import { stripLikePython } from '../text/python-text.js'
import {supportsVision} from '../model/vision-capability.js'
import { volcengineTtsResourceForVoice } from './volcengine-tts-resource.js'

export {
  DASHSCOPE_COMPATIBLE_BASE_URL,
  DEEPSEEK_BASE_URL,
  GEMINI_BASE_URL,
  MODEL_ROUTE_LANE_IDS,
  MODEL_ROUTE_PROVIDER_METADATA,
  OPENAI_BASE_URL,
  STEPFUN_COMPATIBLE_BASE_URL,
  parseModelRoutes,
  type ModelRouteLane,
  type ModelRouteProvider,
  type ModelRoutes,
} from './model-routes.js'

export const proactivityPresetSchema = z.enum(['conservative', 'balanced', 'eager'])
const pipelineModeSchema = z.enum(['integrated', 'cascaded'])
const promptLanguageSchema = z.enum(['zh-CN', 'en'])
const integratedProviderNameSchema = z.enum(INTEGRATED_PROVIDERS)
const cascadedEndpointingProviderNameSchema = z.enum(['auto'])
const cascadedAsrProviderNameSchema = z.enum(CASCADED_ASR_PROVIDERS)
const cascadedLlmProviderNameSchema = z.enum(CASCADED_LLM_PROVIDERS)
const cascadedTtsProviderNameSchema = z.enum(CASCADED_TTS_PROVIDERS)
const qwenGuardHistoryRecoverySchema = z.enum(['none', 'packed'])
const qwenGuardHistoryPairsSchema = z.union([z.literal(1), z.literal(2), z.literal(4)])
/** Validity of a name is decided by assembly (`resolveExecutors`), which knows the registered adapters. */
const executorNameSchema = z.string().min(1)
const executorApprovalModeSchema = z.enum(['ask', 'yolo'])
const clarificationDepthSchema = z.enum(['minimal', 'balanced', 'thorough'])
const planReadbackSchema = z.enum(['summary', 'confirm', 'silent'])
const progressBubblesSchema = z.enum(['off', 'milestones', 'all'])
const conversationToolProfileSchema = z.enum(['full', 'local'])
const embeddingProviderSchema = z.enum(['dashscope'])
const memoryConnectionSchema = z.enum(['disabled', 'local', 'remote'])
const searchProviderSchema = z.enum(['mcp', 'tavily'])
const volcFloatSchema = z.custom<number>(value => typeof value === 'number')
const STEPFUN_SUPPORT_MODEL = 'step-3.7-flash'
/** One default for the schema, the environment parser and the documentation. */
export const DEFAULT_CASCADED_LLM_PROVIDER = 'deepseek' as const

interface AuxiliaryModelProfile {
  readonly support: string
  readonly fast: string
  readonly compressor: string
  readonly watch: string
}

/**
 * Auxiliary models are a property of the provider, not of the schema: the support gateway talks to
 * the selected provider's endpoint, so the model name must come from the same profile.
 */
const AUXILIARY_MODEL_PROFILES: Readonly<Record<'qwen' | 'stepfun' | 'openai' | 'gemini' | 'deepseek', AuxiliaryModelProfile>> = Object.freeze({
  qwen: Object.freeze({support: 'qwen-flash', fast: 'qwen-flash', compressor: 'qwen-flash', watch: 'qwen3-vl-plus'}),
  stepfun: Object.freeze({support: STEPFUN_SUPPORT_MODEL, fast: STEPFUN_SUPPORT_MODEL, compressor: STEPFUN_SUPPORT_MODEL, watch: STEPFUN_SUPPORT_MODEL}),
  openai: Object.freeze({support: 'gpt-6-luna', fast: 'gpt-6-luna', compressor: 'gpt-6-luna', watch: 'gpt-6-luna'}),
  gemini: Object.freeze({support: 'gemini-3.5-flash-lite', fast: 'gemini-3.5-flash-lite', compressor: 'gemini-3.5-flash-lite', watch: 'gemini-3.5-flash-lite'}),
  deepseek: Object.freeze({support: 'deepseek-flash', fast: 'deepseek-flash', compressor: 'deepseek-flash', watch: 'deepseek-flash'}),
})

/** The model a cascaded provider uses when CASCADE_LLM_MODEL is not set. */
export function defaultCascadedLlmModel(provider: string): string {
  return provider === 'qwen' ? 'qwen-plus'
    : provider === 'openai' ? 'gpt-6-luna'
      : provider === 'gemini' ? 'gemini-3.5-flash-lite'
        : provider === 'deepseek' ? 'deepseek-flash' : 'doubao-seed-2-0-pro-260215'
}

/** Compressor defaults that mean "follow the selected text model" in a cascaded assembly. */
export function isProviderDefaultCompressor(model: string): boolean {
  return model === 'deepseek-flash' || model === 'qwen-flash' || model === 'step-3.7-flash'
    || model === 'gpt-6-luna' || model === 'gemini-3.5-flash-lite' || model === 'doubao-seed-2-0-pro-260215'
}

function auxiliaryModelProfile(
  provider: string | undefined,
  cascadeModel: string | null,
): AuxiliaryModelProfile | undefined {
  if (provider === undefined) return undefined
  if (provider === 'self-hosted' || provider === 'openai-compatible') {
    return cascadeModel === null ? undefined : {
      support: cascadeModel, fast: cascadeModel, compressor: cascadeModel, watch: cascadeModel,
    }
  }
  if (provider === 'ark') {
    // The schema default pairs the Ark endpoint; an explicit SUPPORT_MODEL still wins.
    const model = 'doubao-seed-2-0-pro-260215'
    return {support: model, fast: model, compressor: model, watch: model}
  }
  if (provider === 'personaplex') return undefined
  return AUXILIARY_MODEL_PROFILES[provider as keyof typeof AUXILIARY_MODEL_PROFILES]
}

export const settingsSchema = z.object({
  /** Per-provider model endpoints: one provider never borrows another provider's URL or key. */
  dashscope_model_base_url: z.url().default(DASHSCOPE_COMPATIBLE_BASE_URL),
  deepseek_model_base_url: z.url().default(DEEPSEEK_BASE_URL),
  openai_model_base_url: z.url().default(OPENAI_BASE_URL),
  gemini_model_base_url: z.url().default(GEMINI_BASE_URL),
  stepfun_model_base_url: z.url().default(STEPFUN_COMPATIBLE_BASE_URL),
  openrouter_api_key: z.string().nullable().default(null),
  tavily_api_key: z.string().nullable().default(null),
  fast_model: z.string().default('deepseek-flash'),
  watch_model: z.string().nullable().default(null),
  monitor_camera_device_id: z.string().max(256).refine(value => !/[\x00-\x1f]/u.test(value)).default(''),
  support_model: z.string().default('deepseek-flash'),
  compressor_model: z.string().default('deepseek-flash'),
  /** Host-private per-lane routing; an absent lane keeps the historical default. */
  model_routes: modelRoutesSchema,
  language: promptLanguageSchema.default('zh-CN'),
  news_language: promptLanguageSchema.default('en'),
  pipeline_mode: pipelineModeSchema.default('integrated'),
  integrated_provider: integratedProviderNameSchema.default('qwen'),
  native_realtime_url: z.string().default('ws://127.0.0.1:8000/v1/realtime'),
  native_realtime_api_key: z.string().nullable().default(null),
  native_realtime_voice: z.string().default(''),
  cascade_endpointing_provider: cascadedEndpointingProviderNameSchema.default('auto'),
  cascade_asr_provider: cascadedAsrProviderNameSchema.default('volcengine'),
  cascade_llm_provider: cascadedLlmProviderNameSchema.default(DEFAULT_CASCADED_LLM_PROVIDER),
  cascade_llm_model: z.string().nullable().default(null),
  openai_compatible_base_url: z.string().default(OPENAI_BASE_URL),
  openai_compatible_api_key: z.string().nullable().default(null),
  openai_compatible_protocol: z.enum(['chat-completions', 'responses']).default('chat-completions'),
  compatible_asr_base_url: z.string().default(OPENAI_BASE_URL),
  compatible_asr_api_key: z.string().nullable().default(null),
  compatible_asr_model: z.string().default('whisper-1'),
  compatible_tts_base_url: z.string().default(OPENAI_BASE_URL),
  compatible_tts_api_key: z.string().nullable().default(null),
  compatible_tts_model: z.string().default('tts-1'),
  compatible_tts_voice: z.string().default('alloy'),
  compatible_asr_omit_response_format: z.boolean().default(false),
  compatible_tts_send_sample_rate: z.boolean().default(false),
  self_hosted_asr_url: z.string().default(''),
  self_hosted_llm_base_url: z.string().default(''),
  self_hosted_tts_url: z.string().default(''),
  self_hosted_asr_api_key: z.string().nullable().default(null),
  self_hosted_llm_api_key: z.string().nullable().default(null),
  self_hosted_tts_api_key: z.string().nullable().default(null),
  cascade_tts_provider: cascadedTtsProviderNameSchema.default('volcengine'),
  camera_module_enabled: z.boolean().default(true),
  profile_participant_messages: z.boolean().default(false),
  qwen_realtime_url: z.string().default('wss://dashscope.aliyuncs.com/api-ws/v1/realtime'),
  qwen_realtime_model: z.string().default('qwen-audio-3.0-realtime-plus'),
  qwen_realtime_voice: z.string().default('longanqian'),
  stepfun_realtime_url: z.string().default('wss://api.stepfun.com/v1/realtime'),
  stepfun_realtime_model: z.string().default('stepaudio-3-realtime-preview'),
  stepfun_realtime_voice: z.string().default(''),
  openai_api_key: z.string().nullable().default(null),
  gemini_api_key: z.string().nullable().default(null),
  gemini_asr_model: z.string().default('gemini-3.5-flash'),
  gemini_tts_model: z.string().default('gemini-3.8-flash-tts'),
  gemini_tts_voice: z.string().default('Kore'),
  openai_realtime_url: z.string().default('wss://api.openai.com/v1/realtime'),
  openai_realtime_model: z.string().default('gpt-realtime-2.1-mini'),
  openai_realtime_voice: z.string().default('marin'),
  gemini_realtime_url: z.string().default('wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent'),
  gemini_realtime_model: z.string().default('gemini-3.8-live'),
  gemini_realtime_voice: z.string().default('Kore'),
  stepfun_api_key: z.string().nullable().default(null),
  dashscope_api_key: z.string().nullable().default(null),
  ark_api_key: z.string().nullable().default(null),
  deepseek_api_key: z.string().nullable().default(null),
  doubao_bigmodel_api_key: z.string().nullable().default(null),
  volcengine_ark_base_url: z.string().default('https://ark.cn-beijing.volces.com/api/v3'),
  volcengine_ark_model: z.string().default('doubao-seed-2-0-pro-260215'),
  volcengine_ark_support_model: z.string().default('doubao-seed-2-0-pro-260215'),
  doubao_asr_endpoint: z.string().default(
    'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel',
  ),
  doubao_asr_resource_id: z.string().default('volc.seedasr.sauc.duration'),
  doubao_asr_voiceprint_enabled: z.boolean().default(false),
  doubao_asr_voiceprint_id: z.string().default(''),
  doubao_asr_voiceprint_name: z.string().default(''),
  doubao_asr_voiceprint_health_url: z.string().default(''),
  doubao_asr_chunk_ms: z.number().int().default(200),
  doubao_tts_endpoint: z.string().default(
    'wss://openspeech.bytedance.com/api/v3/tts/bidirection',
  ),
  doubao_tts_resource_id: z.string().default('seed-tts-2.0'),
  doubao_tts_voice: z.string().default('zh_female_vv_uranus_bigtts'),
  doubao_tts_output_sample_rate: z.number().int().default(24_000),
  volcengine_vad_threshold: volcFloatSchema.default(0.5),
  volcengine_vad_pre_roll_ms: z.number().int().default(260),
  volcengine_vad_min_speech_ms: z.number().int().default(250),
  volcengine_vad_silence_end_ms: z.number().int().default(300),
  volcengine_vad_speech_pad_ms: z.number().int().default(30),
  volcengine_vad_max_utterance_ms: z.number().int().default(60_000),
  qwen_controlled_guard_reconnect: z.boolean().default(false),
  qwen_guard_history_recovery: qwenGuardHistoryRecoverySchema.default('none'),
  qwen_guard_history_pairs: qwenGuardHistoryPairsSchema.default(4),
  executor: executorNameSchema.nullable().default(null),
  executors: z.array(executorNameSchema),
  /** Backend for new coding sessions; existing sessions keep their bound backend. */
  coding_backend: z.enum(CODING_BACKEND_IDS).default('codex'),
  codex_workspace: z.string().nullable().default(null),
  codex_bin: z.string().default('codex'),
  codex_prefix_args: z.array(z.string().min(1).max(32_768)).max(1).default([]),
  codex_api_key: z.string().nullable().default(null),
  codex_prewarm: z.boolean().default(true),
  codex_managed_root: z.string().default('~/.nova-personal-agent/workspaces'),
  codex_project_state_root: z.string().default('~/.nova-personal-agent'),
  coding_progress_narration: z.enum(['smart', 'continuous']).default('smart'),
  proactivity_preset: proactivityPresetSchema.default('balanced'),
  codex_working_interval: z.number().finite().min(5).max(600).default(30),
  suggestion_cooldown: z.number().finite().nonnegative().nullable().default(null),
  fresh_window: z.number().finite().nonnegative().nullable().default(null),
  codex_approval_mode: executorApprovalModeSchema.default('ask'),
  local_tool_approval: z.enum(['ask','never']).default('ask'),
  clarification_depth: clarificationDepthSchema.default('balanced'),
  plan_readback: planReadbackSchema.default('summary'),
  build_reasoning: z.boolean().default(true),
  conversation_tool_profile: conversationToolProfileSchema.default('full'),
  local_engine_base_url: z.string().default(''),
  generate_plan: z.boolean().default(true),
  progress_bubbles: progressBubblesSchema.default('milestones'),
  search_provider: searchProviderSchema.default('tavily'),
  search_mcp_url: z.string().default(''),
  search_mcp_tool: z.string().default('web_search'),
  knowledge_path: z.string().default('~/.nova-personal-agent/knowledge.sqlite'),
  embedding_provider: embeddingProviderSchema.default('dashscope'),
  embedding_model: z.string().default('text-embedding-v4'),
  embedding_base_url: z.url().default(DASHSCOPE_COMPATIBLE_BASE_URL),
  embedding_api_key: z.string().nullable().default(null),
  blackboard_path: z.string().min(1).default('~/.nova-personal-agent/blackboard.sqlite'),
  blackboard_owner_id: z.string().min(1).max(512).default('local'),
  memory_prerecall_enabled: z.boolean().default(false),
  memory_consolidation_enabled: z.boolean().default(true),
  memory_consolidation_hour: z.number().int().min(0).max(23).default(0),
  memory_consolidation_timezone: z.string().refine(value=>{try{new Intl.DateTimeFormat('en',{timeZone:value});return true}catch{return false}},'invalid timezone').default('UTC'),
  memory_connection: memoryConnectionSchema.default('local'),
  memory_provider: z.enum(['voicemem', 'mem0']).nullable().default(null),
  memory_recall_engine: z.enum(['ledger', 'voicemem', 'mem0']).nullable().default(null),
  memory_extractors: z.array(z.enum(['ledger','voicemem'])).min(1).nullable().default(null),
  memory_url: z.string().default(''),
  memory_token: z.string().nullable().default(null),
  memory_path: z.string().min(1).default('~/.nova-personal-agent/memory.sqlite'),
  memory_user_id: z.string().min(1).default('local'),
  // Existing v0.3 ledger location; the retired workspace graph is not enabled.
  workspace_graph_path: z.string().min(1).default('~/.nova-personal-agent/workspace-graph.sqlite'),
}).strict()

export type Settings = z.infer<typeof settingsSchema>
export type PipelineMode = z.infer<typeof pipelineModeSchema>
export type IntegratedProviderName = z.infer<typeof integratedProviderNameSchema>
export type CascadedEndpointingProviderName = z.infer<typeof cascadedEndpointingProviderNameSchema>
export type CascadedAsrProviderName = z.infer<typeof cascadedAsrProviderNameSchema>
export type CascadedLlmProviderName = z.infer<typeof cascadedLlmProviderNameSchema>
export type CascadedTtsProviderName = z.infer<typeof cascadedTtsProviderNameSchema>

export interface QwenRealtimeConfig {
  readonly url: string
  readonly model: string
  readonly voice: string
  readonly apiKey: string
}

export interface VolcengineRealtimeConfig {
  readonly arkBaseUrl: string
  readonly arkModel: string
  readonly arkSupportModel: string
  readonly arkApiKey: string
  readonly asrEndpoint: string
  readonly asrResourceId: string
  readonly asrApiKey: string
  readonly asrChunkMs: number
  readonly ttsEndpoint: string
  readonly ttsResourceId: string
  readonly ttsVoice: string
  readonly ttsApiKey: string
  readonly ttsOutputSampleRate: 24_000
  readonly vadThreshold: number
  readonly vadPreRollMs: number
  readonly vadMinSpeechMs: number
  readonly vadSilenceEndMs: number
  readonly vadSpeechPadMs: number
  readonly vadMaxUtteranceMs: number
}

export interface CascadedSelection {
  readonly endpointingProvider: 'auto'
  readonly asrProvider: CascadedAsrProviderName
  readonly llmProvider: CascadedLlmProviderName
  readonly llmModel: string
  readonly ttsProvider: CascadedTtsProviderName
}

export interface CascadedCredentials {
  readonly llmApiKey: string
  readonly asrApiKey: string
  readonly ttsApiKey: string
}

export type PersonalMemoryConfig = {readonly connection: 'remote'; readonly url: string; readonly token: string} | LocalPersonalMemoryConfig

export interface LocalPersonalMemoryConfig {
  readonly connection: 'local'
  readonly provider: 'voicemem' | 'mem0'
  readonly extractionModel: string
  readonly extraction: {readonly baseUrl: string; readonly apiKey: string}
  readonly path: string
  readonly userId: string
  readonly embedding: {
    readonly baseUrl: string
    readonly apiKey: string
    readonly model: string
  }
}

export interface ProactivityParams {
  readonly cooldown: number
  readonly fresh_window: number
}

export type ProactivityPreset = z.infer<typeof proactivityPresetSchema>

const proactivityPresets: Readonly<Record<Settings['proactivity_preset'], ProactivityParams>> = {
  conservative: {cooldown: 120, fresh_window: 20},
  balanced: {cooldown: 60, fresh_window: 30},
  eager: {cooldown: 30, fresh_window: 45},
}

export type MemoryConfigurationVariable = 'MEMORY_PROVIDER'|'MEMORY_RECALL_ENGINE'|'MEMORY_EXTRACTORS'|'MEMORY_CONNECTION'|'MEMORY_URL'|'MEMORY_TOKEN'
export interface MemoryStartupConfiguration {readonly code:'memory_provider_conflict'|'memory_configuration_invalid';readonly variables:readonly MemoryConfigurationVariable[]}
const memoryConfigurationVariables:readonly string[]=['MEMORY_PROVIDER','MEMORY_RECALL_ENGINE','MEMORY_EXTRACTORS','MEMORY_CONNECTION','MEMORY_URL','MEMORY_TOKEN']
export class ConfigurationError extends Error {
  constructor(message: string, readonly code: 'invalid_configuration' = 'invalid_configuration', readonly startupConfiguration?: MemoryStartupConfiguration) {
    super(message)
    this.name = 'ConfigurationError'
  }
}

/**
 * A credential that is simply not configured. Unlike malformed configuration this never fails startup: the feature
 * that needs it reports itself unavailable and names the variable (never its value).
 */
export class MissingCredentialError extends ConfigurationError {
  constructor(readonly variables: readonly string[]) {
    super(`缺少 ${variables.join(', ')}`)
    this.name = 'MissingCredentialError'
  }
}

/** Names the credentials the selected voice pipeline cannot start without, so the host can ask for exactly those. */
export class BlockingConfigurationError extends MissingCredentialError {
  constructor(readonly pipeline: PipelineMode, readonly missing: readonly string[]) {
    super(missing)
    this.name = 'BlockingConfigurationError'
  }
}

/** Collects missing credential names while `resolveToleratingMissingCredentials` runs; undefined otherwise. */
let missingCredentialCollector: Set<string> | undefined

/**
 * Run a synchronous resolver with every missing credential read as '' and named in `missing` instead of thrown.
 * Every other check (URLs, schemes, enums, numbers, required models) still throws, so malformed configuration stays
 * fatal while an unconfigured key only makes its feature unavailable.
 */
export function resolveToleratingMissingCredentials<T>(resolve: () => T): {readonly value: T; readonly missing: readonly string[]} {
  const previous = missingCredentialCollector
  const collector = new Set<string>()
  missingCredentialCollector = collector
  try {
    const value = resolve()
    return {value, missing: [...collector]}
  } finally {
    missingCredentialCollector = previous
    for (const name of collector) previous?.add(name)
  }
}

/** Environment names that were renamed without an alias; the old name is ignored, so its presence deserves a startup warning. */
export const RENAMED_ENVIRONMENT: Readonly<Record<string, string>> = {SURROGATE_MODEL: 'SUPPORT_MODEL'}

/**
 * Generic cross-provider model overrides are gone: a model endpoint and credential always belong
 * to one provider. Refuse the retired names instead of quietly sending one provider's request to
 * another provider's URL or key.
 */
const REMOVED_AUTOGLM_VARIABLES: readonly string[] = [
  'AUTOGLM_PYTHON', 'AUTOGLM_SOURCE_PATH', 'AUTOGLM_DEVICE_ID', 'AUTOGLM_DEVICE_TYPE', 'AUTOGLM_WDA_URL',
  'AUTOGLM_BASE_URL', 'AUTOGLM_MODEL', 'AUTOGLM_API_KEY', 'AUTOGLM_MAX_STEPS', 'AUTOGLM_TIMEOUT_SECONDS',
]

/** The AutoGLM executor is removed: its variables and its executor name fail closed before any executor is built. */
function rejectRemovedAutoGlm(environment: NodeJS.ProcessEnv): void {
  const removed = REMOVED_AUTOGLM_VARIABLES.filter(name => stripLikePython(environment[name] ?? '') !== '')
  const selected = [environment.EXECUTORS, environment.EXECUTOR]
    .some(raw => (raw ?? '').split(',').some(name => stripLikePython(name).toLowerCase() === 'autoglm'))
  if (removed.length === 0 && !selected) return
  throw new ConfigurationError(
    `${[...removed, ...(selected ? ['EXECUTORS=autoglm'] : [])].join(', ')} 已移除；AutoGLM 执行器已下线，请改用 mobile 执行器（EXECUTORS=mobile）`,
  )
}

function rejectRemovedModelOverrides(environment: NodeJS.ProcessEnv): void {
  rejectRemovedAutoGlm(environment)
  const removed = ['MODEL_BASE_URL', 'MODEL_API_KEY']
    .filter(name => stripLikePython(environment[name] ?? '') !== '')
  if (removed.length === 0) return
  throw new ConfigurationError(
    `${removed.join(', ')} 已移除；模型地址和密钥按供应商分别配置：`
    + 'DASHSCOPE_MODEL_BASE_URL/DASHSCOPE_API_KEY、DEEPSEEK_MODEL_BASE_URL/DEEPSEEK_API_KEY、'
    + 'OPENAI_MODEL_BASE_URL/OPENAI_API_KEY、GEMINI_MODEL_BASE_URL/GEMINI_API_KEY、'
    + 'STEPFUN_MODEL_BASE_URL/STEPFUN_API_KEY、VOLCENGINE_ARK_BASE_URL/ARK_API_KEY；'
    + '兼容网关使用 OPENAI_COMPATIBLE_BASE_URL/API_KEY，自托管使用 SELF_HOSTED_LLM_BASE_URL/API_KEY',
  )
}

/** One `[config-warning]` line per renamed variable still set in the environment. */
export function renamedEnvironmentWarnings(environment: NodeJS.ProcessEnv): readonly string[] {
  return Object.entries(RENAMED_ENVIRONMENT)
    .filter(([removed]) => environment[removed] !== undefined)
    .map(([removed, current]) => `[config-warning] ${removed} is no longer read; rename it to ${current}`)
}

/** Parse the host-private routing document; malformed input is a configuration error, never partial routing. */
function loadModelRoutes(raw: string | undefined): ModelRoutes {
  try {
    return parseModelRoutes(raw)
  } catch (error) {
    if (error instanceof ModelRoutesParseError) throw new ConfigurationError('invalid configuration: MODEL_ROUTES')
    throw error
  }
}

export function loadSettings(environment: NodeJS.ProcessEnv = process.env, textConversations = false): Settings {
  rejectRemovedModelOverrides(environment)
  const pipelineMode = parsePipelineMode(environment.PIPELINE_MODE)
  const integratedProvider = pipelineMode === 'integrated'
    ? parseIntegratedProvider(environment.INTEGRATED_PROVIDER)
    : undefined
  const modelRoutes = loadModelRoutes(environment.MODEL_ROUTES)
  const routedProviders = modelRouteProviders(modelRoutes)
  const routedText = modelRoutes.conversationText
  const cascadedProviders = pipelineMode === 'cascaded'
    ? {
      endpointing: parseCascadedEndpointingProvider(
        environment.CASCADE_ENDPOINTING_PROVIDER,
      ),
      asr: parseCascadedAsrProvider(environment.CASCADE_ASR_PROVIDER),
      llm: routedText === undefined
        ? parseCascadedLlmProvider(environment.CASCADE_LLM_PROVIDER)
        : routedText.provider as CascadedLlmProviderName,
      tts: parseCascadedTtsProvider(environment.CASCADE_TTS_PROVIDER),
    }
    : undefined
  const configuredExecutor = optionalString(environment.EXECUTOR)
  const executor = configuredExecutor === undefined || configuredExecutor === ''
    ? null
    : configuredExecutor
  const executors = parseExecutors(environment.EXECUTORS, configuredExecutor ?? '')
  // Text conversations on the desktop use the cascaded LLM even when the voice pipeline is
  // integrated; auxiliary models must therefore follow whichever provider answers text.
  // Inactive selectors stay unread: integrated runtimes never touch the cascaded slots.
  const cascadeText = textConversations || pipelineMode === 'cascaded'
  const routeConversationText = cascadeText ? routedText : undefined
  const routedTextProvider = routeConversationText === undefined
    ? undefined : routeConversationText.provider as CascadedLlmProviderName
  const effectiveTextProvider = cascadeText
    ? routedTextProvider ?? parseCascadedLlmProvider(environment.CASCADE_LLM_PROVIDER)
    : integratedProvider
  const configuredCascadeModel = cascadeText
    ? routeConversationText?.model ?? optionalString(environment.CASCADE_LLM_MODEL) ?? null
    : null
  const cascadeModel = configuredCascadeModel
    ?? (effectiveTextProvider === undefined || effectiveTextProvider === 'self-hosted' || effectiveTextProvider === 'openai-compatible'
      ? null : defaultCascadedLlmModel(effectiveTextProvider))
  const auxiliary = auxiliaryModelProfile(effectiveTextProvider, cascadeModel)
  const auxiliaryDefault = (value: string | undefined, key: keyof AuxiliaryModelProfile): string | undefined =>
    value ?? auxiliary?.[key]
  // A routed lane overrides its legacy default, and the route's provider credential is read
  // even when no legacy selector would have needed it.
  const routesRequireKey = (provider: ModelRouteProvider): boolean => routedProviders.has(provider)
  const candidate = {
    coding_backend: optionalString(environment.CODING_BACKEND),
    openai_compatible_base_url: optionalString(environment.OPENAI_COMPATIBLE_BASE_URL),
    openai_compatible_api_key: optionalSecret(environment.OPENAI_COMPATIBLE_API_KEY),
    openai_compatible_protocol: parseSelector(z.enum(['chat-completions', 'responses']), environment.OPENAI_COMPATIBLE_PROTOCOL, 'chat-completions', 'OPENAI_COMPATIBLE_PROTOCOL'),
    compatible_asr_base_url: optionalString(environment.COMPATIBLE_ASR_BASE_URL),
    compatible_asr_api_key: optionalSecret(environment.COMPATIBLE_ASR_API_KEY),
    compatible_asr_model: optionalString(environment.COMPATIBLE_ASR_MODEL),
    compatible_tts_base_url: optionalString(environment.COMPATIBLE_TTS_BASE_URL),
    compatible_tts_api_key: optionalSecret(environment.COMPATIBLE_TTS_API_KEY),
    compatible_tts_model: optionalString(environment.COMPATIBLE_TTS_MODEL),
    compatible_tts_voice: optionalString(environment.COMPATIBLE_TTS_VOICE),
    compatible_asr_omit_response_format: optionalBoolean(environment.COMPATIBLE_ASR_OMIT_RESPONSE_FORMAT),
    compatible_tts_send_sample_rate: optionalBoolean(environment.COMPATIBLE_TTS_SEND_SAMPLE_RATE),
    self_hosted_asr_url: optionalString(environment.SELF_HOSTED_ASR_URL),
    self_hosted_llm_base_url: optionalString(environment.SELF_HOSTED_LLM_BASE_URL),
    self_hosted_tts_url: optionalString(environment.SELF_HOSTED_TTS_URL),
    self_hosted_asr_api_key: optionalSecret(environment.SELF_HOSTED_ASR_API_KEY),
    self_hosted_llm_api_key: optionalSecret(environment.SELF_HOSTED_LLM_API_KEY),
    self_hosted_tts_api_key: optionalSecret(environment.SELF_HOSTED_TTS_API_KEY),

    openai_api_key: optionalSecret(environment.OPENAI_API_KEY),
    gemini_api_key: optionalSecret(environment.GEMINI_API_KEY),
    gemini_asr_model: optionalString(environment.GEMINI_ASR_MODEL),
    gemini_tts_model: optionalString(environment.GEMINI_TTS_MODEL),
    gemini_tts_voice: optionalString(environment.GEMINI_TTS_VOICE),
    openai_realtime_url: optionalString(environment.OPENAI_REALTIME_URL),
    openai_realtime_model: optionalString(environment.OPENAI_REALTIME_MODEL),
    openai_realtime_voice: optionalString(environment.OPENAI_REALTIME_VOICE),
    native_realtime_url: optionalString(environment.NATIVE_REALTIME_URL),
    native_realtime_api_key: optionalString(environment.NATIVE_REALTIME_API_KEY),
    native_realtime_voice: optionalString(environment.NATIVE_REALTIME_VOICE),
    gemini_realtime_url: optionalString(environment.GEMINI_REALTIME_URL),
    gemini_realtime_model: optionalString(environment.GEMINI_REALTIME_MODEL),
    gemini_realtime_voice: optionalString(environment.GEMINI_REALTIME_VOICE),
    deepseek_api_key: optionalSecret(environment.DEEPSEEK_API_KEY),
    embedding_base_url: optionalString(environment.EMBEDDING_BASE_URL),
    embedding_api_key: optionalSecret(environment.EMBEDDING_API_KEY),
    dashscope_model_base_url: optionalString(environment.DASHSCOPE_MODEL_BASE_URL),
    deepseek_model_base_url: optionalString(environment.DEEPSEEK_MODEL_BASE_URL),
    openai_model_base_url: optionalString(environment.OPENAI_MODEL_BASE_URL),
    gemini_model_base_url: optionalString(environment.GEMINI_MODEL_BASE_URL),
    stepfun_model_base_url: optionalString(environment.STEPFUN_MODEL_BASE_URL),
    openrouter_api_key: optionalSecret(environment.OPENROUTER_API_KEY),
    tavily_api_key: optionalSecret(environment.TAVILY_API_KEY),
    fast_model: modelRoutes.fast?.model ?? auxiliaryDefault(rawEnvironmentValue(environment.FAST_MODEL), 'fast'),
    watch_model: modelRoutes.watch?.model ?? auxiliaryDefault(emptyAsUnset(rawEnvironmentValue(environment.WATCH_MODEL)), 'watch'),
    ...(supportsVision('qwen', environment.WATCH_MODEL ?? '')
      || routesRequireKey('qwen') || routesRequireKey('dashscope')
      || environment.MEMORY_CONNECTION?.trim() === 'local'
      ? {dashscope_api_key: optionalSecret(environment.DASHSCOPE_API_KEY)} : {}),
    ...(supportsVision('ark', environment.WATCH_MODEL ?? '') || routesRequireKey('ark')
      ? {ark_api_key: optionalSecret(environment.ARK_API_KEY),
          volcengine_ark_base_url: rawEnvironmentValue(environment.VOLCENGINE_ARK_BASE_URL)} : {}),
    ...(routesRequireKey('stepfun')
      ? {stepfun_api_key: optionalSecret(environment.STEPFUN_API_KEY)} : {}),
    monitor_camera_device_id: optionalString(environment.MONITOR_CAMERA_DEVICE_ID),
    support_model: modelRoutes.support?.model ?? auxiliaryDefault(rawEnvironmentValue(environment.SUPPORT_MODEL), 'support'),
    compressor_model: modelRoutes.compressor?.model ?? auxiliaryDefault(undefined, 'compressor'),
    model_routes: modelRoutes,
    language: parsePromptLanguageSetting(environment.PROMPT_LANGUAGE),
    news_language: parseSelector(promptLanguageSchema, environment.NEWS_LANGUAGE, 'en', 'NEWS_LANGUAGE'),
    pipeline_mode: pipelineMode,
    camera_module_enabled: optionalBoolean(
      environment.CAMERA_MODULE_ENABLED,
    ),
    profile_participant_messages: optionalBoolean(environment.PROFILE_PARTICIPANT_MESSAGES),
    ...(pipelineMode === 'integrated' ? {
      ...(textConversations ? {cascade_llm_provider: routedTextProvider ?? parseCascadedLlmProvider(environment.CASCADE_LLM_PROVIDER),
        cascade_llm_model: routedText?.model ?? rawEnvironmentValue(environment.CASCADE_LLM_MODEL) ?? cascadeModel,
        ark_api_key: optionalSecret(environment.ARK_API_KEY), deepseek_api_key: optionalSecret(environment.DEEPSEEK_API_KEY),
        volcengine_ark_base_url: rawEnvironmentValue(environment.VOLCENGINE_ARK_BASE_URL)} : {}),
      integrated_provider: integratedProvider,
      qwen_realtime_url: optionalString(environment.QWEN_REALTIME_URL),
      qwen_realtime_model: optionalString(environment.QWEN_REALTIME_MODEL),
      qwen_realtime_voice: optionalString(environment.QWEN_REALTIME_VOICE)
        ?? (environment.QWEN_REALTIME_MODEL?.startsWith('qwen3.5-omni-') ? 'Ethan'
          : environment.QWEN_REALTIME_MODEL === 'qwen-audio-3.1-realtime-plus' ? 'longanqian_v3.1' : undefined),
      dashscope_api_key: optionalSecret(environment.DASHSCOPE_API_KEY),
      stepfun_realtime_url: optionalString(environment.STEPFUN_REALTIME_URL),
      stepfun_realtime_model: optionalString(environment.STEPFUN_REALTIME_MODEL),
      stepfun_realtime_voice: optionalString(environment.STEPFUN_REALTIME_VOICE),
      stepfun_api_key: optionalSecret(environment.STEPFUN_API_KEY),
      qwen_controlled_guard_reconnect: optionalBoolean(
        environment.QWEN_CONTROLLED_GUARD_RECONNECT,
      ),
      qwen_guard_history_recovery: environment.QWEN_GUARD_HISTORY_RECOVERY,
      qwen_guard_history_pairs: optionalQwenGuardHistoryPairs(
        environment.QWEN_GUARD_HISTORY_PAIRS,
      ),
    } : {
      cascade_endpointing_provider: cascadedProviders!.endpointing,
      cascade_asr_provider: cascadedProviders!.asr,
      cascade_llm_provider: cascadedProviders!.llm,
      cascade_llm_model: routedText?.model ?? rawEnvironmentValue(environment.CASCADE_LLM_MODEL),
      cascade_tts_provider: cascadedProviders!.tts,
      ...(cascadedProviders!.llm === 'qwen'
        ? {dashscope_api_key: optionalSecret(environment.DASHSCOPE_API_KEY)}
        : cascadedProviders!.llm === 'deepseek'
          ? {deepseek_api_key: optionalSecret(environment.DEEPSEEK_API_KEY)}
          : {ark_api_key: optionalSecret(environment.ARK_API_KEY)}),
      ...(cascadedProviders!.llm === 'ark' ? {
        volcengine_ark_base_url: rawEnvironmentValue(
          environment.VOLCENGINE_ARK_BASE_URL,
        ),
      } : {}),
      doubao_bigmodel_api_key: optionalSecret(environment.DOUBAO_BIGMODEL_API_KEY),
      doubao_asr_endpoint: rawEnvironmentValue(environment.DOUBAO_ASR_ENDPOINT),
      doubao_asr_resource_id: rawEnvironmentValue(
        environment.DOUBAO_ASR_RESOURCE_ID,
      ),
      doubao_asr_voiceprint_enabled: optionalBoolean(environment.DOUBAO_ASR_VOICEPRINT_ENABLED),
      doubao_asr_voiceprint_id: rawEnvironmentValue(environment.DOUBAO_ASR_VOICEPRINT_ID),
      doubao_asr_voiceprint_name: rawEnvironmentValue(environment.DOUBAO_ASR_VOICEPRINT_NAME),
      doubao_asr_voiceprint_health_url: rawEnvironmentValue(environment.DOUBAO_ASR_VOICEPRINT_HEALTH_URL),
      doubao_asr_chunk_ms: optionalPydanticInteger(
        environment.DOUBAO_ASR_CHUNK_MS,
      ),
      doubao_tts_endpoint: rawEnvironmentValue(environment.DOUBAO_TTS_ENDPOINT),
      doubao_tts_resource_id: rawEnvironmentValue(
        environment.DOUBAO_TTS_RESOURCE_ID,
      ),
      doubao_tts_voice: rawEnvironmentValue(environment.DOUBAO_TTS_VOICE),
      doubao_tts_output_sample_rate: optionalPydanticInteger(
        environment.DOUBAO_TTS_OUTPUT_SAMPLE_RATE,
      ),
      volcengine_vad_threshold: optionalPydanticFloat(
        environment.VOLCENGINE_VAD_THRESHOLD,
      ),
      volcengine_vad_pre_roll_ms: optionalPydanticInteger(
        environment.VOLCENGINE_VAD_PRE_ROLL_MS,
      ),
      volcengine_vad_min_speech_ms: optionalPydanticInteger(
        environment.VOLCENGINE_VAD_MIN_SPEECH_MS,
      ),
      volcengine_vad_silence_end_ms: optionalPydanticInteger(
        environment.VOLCENGINE_VAD_SILENCE_END_MS,
      ),
      volcengine_vad_speech_pad_ms: optionalPydanticInteger(
        environment.VOLCENGINE_VAD_SPEECH_PAD_MS,
      ),
      volcengine_vad_max_utterance_ms: optionalPydanticInteger(
        environment.VOLCENGINE_VAD_MAX_UTTERANCE_MS,
      ),
    }),
    executor,
    executors,
    ...executorOwnedSettings(environment, executors),
    coding_progress_narration: optionalString(environment.CODING_PROGRESS_NARRATION),
    proactivity_preset: optionalString(environment.PROACTIVITY_PRESET),
    suggestion_cooldown: optionalPydanticFloat(
      environment.SUGGESTION_COOLDOWN,
    ),
    fresh_window: optionalPydanticFloat(environment.FRESH_WINDOW),
    clarification_depth: parseClarificationDepth(
      environment.CLARIFICATION_DEPTH,
    ),
    plan_readback: parsePlanReadback(environment.PLAN_READBACK),
    build_reasoning: optionalBoolean(environment.NOVA_BUILD_REASONING),
    local_engine_base_url: optionalString(environment.LOCAL_ENGINE_BASE_URL),
    conversation_tool_profile: parseSafeSelector(conversationToolProfileSchema, environment.CONVERSATION_TOOL_PROFILE, 'full'),
    generate_plan: optionalBoolean(environment.GENERATE_PLAN),
    progress_bubbles: parseProgressBubbles(environment.PROGRESS_BUBBLES),
    search_provider: parseSearchProvider(environment.SEARCH_PROVIDER),
    search_mcp_url: optionalString(environment.SEARCH_MCP_URL),
    search_mcp_tool: optionalString(environment.SEARCH_MCP_TOOL),
    knowledge_path: optionalString(environment.KNOWLEDGE_PATH),
    embedding_provider: parseEmbeddingProvider(
      environment.EMBEDDING_PROVIDER,
    ),
    embedding_model: modelRoutes.embedding?.model ?? optionalString(environment.EMBEDDING_MODEL),
    blackboard_path: optionalString(environment.BLACKBOARD_PATH),
    blackboard_owner_id: optionalString(environment.BLACKBOARD_OWNER_ID),
    memory_prerecall_enabled: optionalBoolean(environment.MEMORY_PRERECALL_ENABLED),
    memory_consolidation_enabled: optionalBoolean(environment.MEMORY_CONSOLIDATION_ENABLED),
    memory_consolidation_hour: optionalPydanticInteger(environment.MEMORY_CONSOLIDATION_HOUR),
    memory_consolidation_timezone: environment.MEMORY_CONSOLIDATION_TIMEZONE,
    memory_connection: optionalString(environment.MEMORY_CONNECTION),
    ...((optionalString(environment.MEMORY_CONNECTION) ?? 'local') === 'local'
      ? {dashscope_api_key: optionalSecret(environment.DASHSCOPE_API_KEY)} : {}),
    memory_provider: optionalString(environment.MEMORY_PROVIDER),
    memory_recall_engine: optionalNonEmptyString(environment.MEMORY_RECALL_ENGINE),
    memory_extractors: optionalNonEmptyString(environment.MEMORY_EXTRACTORS)?.split(',').map(value => value.trim()),
    memory_url: optionalString(environment.MEMORY_URL),
    memory_token: optionalSecret(environment.MEMORY_TOKEN),
    memory_path: optionalString(environment.MEMORY_PATH),
    memory_user_id: optionalString(environment.MEMORY_USER_ID),
    workspace_graph_path: optionalString(environment.MEMORY_LEDGER_PATH),
  }
  const withoutUndefined = Object.fromEntries(
    Object.entries(candidate).filter(([, value]) => value !== undefined),
  )
  const result = settingsSchema.safeParse(withoutUndefined)
  if (!result.success) {
    const fields = [...new Set(result.error.issues.map(issue => String(issue.path[0] ?? 'settings')))]
      .sort(compareStrings)
      .map(configurationFieldName)
    throw new ConfigurationError(`invalid configuration: ${fields.join(', ')}`, 'invalid_configuration', fields.some(field=>memoryConfigurationVariables.includes(field)) ? {code:'memory_configuration_invalid',variables:fields.filter(field=>memoryConfigurationVariables.includes(field)) as MemoryConfigurationVariable[]} : undefined)
  }
  resolveMemoryConnection(result.data)
  rebaseDataRootDefaults(result.data, environment)
  return result.data
}

/** Defaulted data paths follow the legacy root until its one-time migration has run; explicit values never move. */
const DATA_ROOT_DEFAULTS = [
  ['codex_managed_root', 'CODEX_MANAGED_ROOT'],
  ['codex_project_state_root', 'CODEX_PROJECT_STATE_ROOT'],
  ['knowledge_path', 'KNOWLEDGE_PATH'],
  ['blackboard_path', 'BLACKBOARD_PATH'],
  ['memory_path', 'MEMORY_PATH'],
  ['workspace_graph_path', 'MEMORY_LEDGER_PATH'],
] as const

function rebaseDataRootDefaults(settings: Settings, environment: NodeJS.ProcessEnv): void {
  const home = environmentHome(environment)
  if (!legacyDataRootActive(home)) {
    // Migrated: explicit paths named under the legacy root open the moved data, never a second copy.
    for (const [key] of DATA_ROOT_DEFAULTS) settings[key] = mapLegacyDataPath(settings[key], home)
    return
  }
  for (const [key, variable] of DATA_ROOT_DEFAULTS) {
    if (optionalString(environment[variable]) === undefined) settings[key] = rebaseDataRootDefault(settings[key], true)
  }
}

export function resolveProactivity(settings: Settings): ProactivityParams {
  const preset = resolveProactivityPreset(settings.proactivity_preset)
  return {
    cooldown: settings.suggestion_cooldown ?? preset.cooldown,
    fresh_window: settings.fresh_window ?? preset.fresh_window,
  }
}

export function resolveProactivityPreset(preset: ProactivityPreset): ProactivityParams {
  return proactivityPresets[preset]
}

export interface ResolvedModelRoute {
  readonly provider: ModelRouteProvider
  readonly model: string
  readonly baseUrl: string
  readonly apiKey: string
  /** Environment variable still needed before the route can run, or null when usable. */
  readonly missing: string | null
}

export interface ProviderModelConnection {
  readonly provider: ModelRouteProvider
  readonly baseUrl: string
  readonly apiKey: string
  /** Environment variable still needed before this connection can run, or null when usable. */
  readonly missing: string | null
}

/** Provider model endpoints allow no credentials, query or fragment in addition to the TLS rule. */
function secureModelEndpoint(value: string, name: string): string {
  const endpoint = secureEndpoint(value, 'https', name)
  if (new URL(endpoint).search !== '') throw new ConfigurationError(`${name} 禁止查询参数`)
  return endpoint
}

/** The dedicated model endpoint for one provider; every provider owns its own address. */
function providerModelEndpoint(settings: Settings, provider: ModelRouteProvider): string {
  switch (provider) {
    case 'qwen': return secureModelEndpoint(settings.dashscope_model_base_url, 'DASHSCOPE_MODEL_BASE_URL')
    case 'deepseek': return secureModelEndpoint(settings.deepseek_model_base_url, 'DEEPSEEK_MODEL_BASE_URL')
    case 'openai': return secureModelEndpoint(settings.openai_model_base_url, 'OPENAI_MODEL_BASE_URL')
    case 'gemini': return secureModelEndpoint(settings.gemini_model_base_url, 'GEMINI_MODEL_BASE_URL')
    case 'stepfun': return secureModelEndpoint(settings.stepfun_model_base_url, 'STEPFUN_MODEL_BASE_URL')
    case 'ark': return secureModelEndpoint(settings.volcengine_ark_base_url, 'VOLCENGINE_ARK_BASE_URL')
    default: throw new ConfigurationError('invalid configuration: MODEL_ROUTES')
  }
}

/**
 * Resolve one provider's own model endpoint and credential.
 *
 * There is deliberately no cross-provider fallback: an unselected provider's URL and key stay
 * unread, and a missing key names that provider's variable instead of borrowing another key.
 * `dashscope` is the embedding-only provider lane; it keeps EMBEDDING_BASE_URL's DashScope default,
 * because the model URL does not own embeddings.
 */
export function resolveProviderModelConnection(
  settings: Settings,
  provider: string,
): ProviderModelConnection | null {
  if (!Object.hasOwn(MODEL_ROUTE_PROVIDER_METADATA, provider)) return null
  const typed = provider as ModelRouteProvider
  const metadata = MODEL_ROUTE_PROVIDER_METADATA[typed]
  const apiKey = stripLikePython(settings[metadata.keyField] ?? '')
  const keyMissing = apiKey === '' && !metadata.keyOptional ? metadata.keyName : null
  if (typed === 'self-hosted' || typed === 'openai-compatible') {
    const name = typed === 'self-hosted' ? 'SELF_HOSTED_LLM_BASE_URL' : 'OPENAI_COMPATIBLE_BASE_URL'
    const raw = stripLikePython(typed === 'self-hosted'
      ? settings.self_hosted_llm_base_url : settings.openai_compatible_base_url)
    return {
      provider: typed,
      baseUrl: raw === '' ? '' : routeCompatibleEndpoint(raw, name),
      apiKey,
      missing: raw === '' ? name : keyMissing,
    }
  }
  if (typed === 'dashscope') {
    return {provider: typed, baseUrl: DASHSCOPE_COMPATIBLE_BASE_URL, apiKey, missing: keyMissing}
  }
  return {provider: typed, baseUrl: providerModelEndpoint(settings, typed), apiKey, missing: keyMissing}
}

/**
 * Mirrors `selfHostedEndpoint`; importing it here would create a config <-> self-hosted cycle.
 * TLS is required except for a literal loopback address, and URLs may not carry credentials,
 * queries or fragments.
 */
function routeCompatibleEndpoint(value: string, name: string): string {
  const normalized = stripLikePython(value)
  let url: URL
  try { url = new URL(normalized) } catch { throw new ConfigurationError(`${name} 地址无效`) }
  const host = url.hostname.replace(/^\[|\]$/g, '')
  const loopback = host === '::1' || (isIP(host) === 4 && host.startsWith('127.'))
  const authority = normalized.split('://')[1]?.split(/[/?#]/)[0] ?? ''
  const literal = authority.replace(/:\d+$/, '').replace(/^\[|\]$/g, '')
  if (!(url.protocol === 'https:' || (url.protocol === 'http:' && loopback && isIP(literal)))
    || url.username || url.password || normalized.includes('@') || normalized.includes('?') || normalized.includes('#')) {
    throw new ConfigurationError(`${name} 必须使用 TLS；仅字面量回环地址可使用明文，且禁止 URL 凭据、查询和片段`)
  }
  return url.toString().replace(/\/$/, '')
}

/**
 * Resolve one explicitly routed lane into a provider connection.
 *
 * Returns null when the lane is not routed, so every caller keeps its historical default.
 * A routed model uses exactly its provider's endpoint and credential; no generic override and no
 * other provider's configuration can retarget the lane.
 */
export function resolveModelRoute(settings: Settings, lane: ModelRouteLane): ResolvedModelRoute | null {
  const route = settings.model_routes[lane]
  if (route === undefined || route === null) return null
  const connection = resolveProviderModelConnection(settings, route.provider)
  if (connection === null) throw new ConfigurationError('invalid configuration: MODEL_ROUTES')
  return Object.freeze({
    provider: connection.provider,
    model: route.model,
    baseUrl: connection.baseUrl,
    apiKey: connection.apiKey,
    missing: connection.missing,
  })
}

/** The model the voice lane uses when the user did not route it and a Gemini key is configured. */
export const RECOMMENDED_VOICE_MODEL = Object.freeze({provider: 'gemini' as const, model: 'gemini-4-hydrogen'})

/**
 * The voice lane: the model that writes what the assistant says to the user outside a live turn
 * (scheduled results and proactive messages in the main chat, diary, profile remark, briefs).
 * An explicit route wins; otherwise a configured Gemini key selects the recommended model. Null
 * means the caller falls back to the support lane. No other provider's key is ever borrowed.
 * While the support lane runs on a self-hosted or on-device model the user kept their background
 * text off the cloud, so the voice lane follows it instead of picking Gemini.
 */
export function resolveVoiceRoute(settings: Settings): ResolvedModelRoute | null {
  const routed = resolveModelRoute(settings, 'voice')
  if (routed !== null) return routed
  const support = settings.model_routes.support?.provider ?? effectiveTextProvider(settings)
  if (support === 'self-hosted') return null
  const connection = resolveProviderModelConnection(settings, RECOMMENDED_VOICE_MODEL.provider)
  if (connection === null || connection.missing !== null) return null
  return Object.freeze({
    provider: connection.provider,
    model: RECOMMENDED_VOICE_MODEL.model,
    baseUrl: connection.baseUrl,
    apiKey: connection.apiKey,
    missing: null,
  })
}

interface MemoryExtractionConnection {
  readonly baseUrl: string
  readonly apiKey: string
  readonly model: string
  /** The environment variable a local memory install still needs, or null when it can extract. */
  readonly missing: string | null
}

function extractionCandidate(
  settings: Settings,
  provider: string,
): {readonly baseUrl: string; readonly apiKey: string; readonly model: string; readonly missing: string | null} | null {
  const connection = resolveProviderModelConnection(settings, provider)
  if (connection === null) return null
  const model = provider === 'ark' ? settings.volcengine_ark_support_model
    : provider === 'self-hosted' || provider === 'openai-compatible' ? settings.cascade_llm_model ?? settings.fast_model
      : AUXILIARY_MODEL_PROFILES[provider as keyof typeof AUXILIARY_MODEL_PROFILES]?.fast
  if (model === undefined) return null
  return {...connection, model}
}

/**
 * The provider that answers text and support. An explicit fast route is a separate lane and must
 * not retarget support; model names never guess a provider. Text mode is the cascaded graph, or an
 * integrated runtime with a configured cascaded text model (desktop text conversations set it).
 */
function effectiveTextProvider(settings: Settings): string {
  if (settings.pipeline_mode !== 'cascaded' && settings.cascade_llm_model === null) {
    return settings.integrated_provider
  }
  const routed = settings.model_routes.conversationText
  if (routed !== undefined && routed !== null) return routed.provider
  return settings.cascade_llm_provider
}

/** Auxiliary models a cascaded assembly uses for the lanes without an explicit route. */
export function cascadedAuxiliaryModels(settings: Settings, provider: string, model: string): Partial<Pick<Settings, 'watch_model' | 'support_model' | 'compressor_model'>> {
  const routed = settings.model_routes
  return {
    ...(routed.watch !== undefined ? {} : {watch_model: stripLikePython(settings.watch_model ?? '') || (provider === 'qwen' ? 'qwen3-vl-plus' : model)}),
    ...(routed.support !== undefined ? {} : {support_model: model}),
    ...(routed.compressor !== undefined ? {} : {compressor_model: isProviderDefaultCompressor(settings.compressor_model) ? model : settings.compressor_model}),
  }
}

/**
 * What the lanes without an explicit route use today in the desktop's text graph, spelled out. Unset lanes
 * follow the conversation provider, so a launcher that moves only the conversation elsewhere passes these
 * back to leave the others where the user configured them. OpenAI and Gemini have no verified vision
 * adapter, so an unset watch lane of theirs cannot be spelled out and keeps following the conversation.
 */
export function implicitModelRoutes(settings: Settings): ModelRoutes {
  const provider = effectiveTextProvider(settings)
  const routed = settings.model_routes
  if (!MODEL_ROUTE_LANE_PROVIDERS.support.includes(provider as ModelRouteProvider)) return {}
  const typed = provider as ModelRouteProvider
  const model = routed.conversationText?.model ?? settings.cascade_llm_model ?? defaultCascadedLlmModel(provider)
  const auxiliary = cascadedAuxiliaryModels(settings, provider, model)
  const pick = (name: 'support_model' | 'compressor_model' | 'watch_model') => stripLikePython(auxiliary[name] ?? settings[name] ?? '')
  const watchModel = pick('watch_model')
  const watchProvider = visionModelProvider(watchModel) ?? typed
  const lanes = {
    support: {provider: typed, model: pick('support_model')},
    fast: {provider: typed, model: stripLikePython(settings.fast_model)},
    // An unset compressor shares the support lane's connection.
    compressor: {provider: routed.support?.provider ?? typed, model: pick('compressor_model')},
    ...(MODEL_ROUTE_LANE_PROVIDERS.watch.includes(watchProvider) ? {watch: {provider: watchProvider, model: watchModel}} : {}),
  }
  return Object.fromEntries(Object.entries(lanes).filter(([lane, route]) => !routed[lane as keyof typeof lanes] && route.model !== ''))
}

/** The provider whose endpoint a preset vision model uses, in the order `resolveWatchModelConnection` tries them. */
function visionModelProvider(model: string): ModelRouteProvider | undefined {
  return (['deepseek', 'stepfun', 'qwen', 'ark'] as const).find(provider => supportsVision(provider, model))
}

/** The selected text provider's own model endpoint and credential; null for native realtime only. */
export function resolveSelectedModelConnection(settings: Settings): ProviderModelConnection | null {
  return resolveProviderModelConnection(settings, effectiveTextProvider(settings))
}

/**
 * Extraction must reach the same provider that answers text. A local gateway is never replaced by
 * a cloud provider with a matching model name; a missing local key stays local (self-hosted may be
 * keyless) instead of silently sending content elsewhere, and no other provider's key is borrowed.
 */
export function resolveMemoryExtractionConnection(settings: Settings): MemoryExtractionConnection {
  // The fast lane is the memory-extraction lane: an explicit route wins over the provider default.
  const fastRoute = resolveModelRoute(settings, 'fast')
  if (fastRoute !== null) {
    return {
      baseUrl: fastRoute.baseUrl,
      apiKey: fastRoute.apiKey,
      model: fastRoute.model,
      missing: fastRoute.missing,
    }
  }
  const primary = extractionCandidate(settings, effectiveTextProvider(settings))
  if (primary === null) {
    // Native realtime providers have no model channel of their own; extraction needs an explicit lane.
    return {baseUrl: '', apiKey: '', model: settings.fast_model, missing: 'MODEL_ROUTES'}
  }
  return {...primary, model: settings.fast_model}
}

/**
 * The wire protocol the extraction connection speaks: the one the conversation provider speaks, unless an explicit
 * fast route names another provider. Only an OpenAI-compatible endpoint can be Responses-only (the ChatGPT account's
 * local proxy serves nothing else), so every other provider stays on chat completions.
 */
export function resolveMemoryExtractionProtocol(settings: Settings): 'chat-completions' | 'responses' {
  const provider = settings.model_routes.fast?.provider ?? effectiveTextProvider(settings)
  return provider === 'openai-compatible' && settings.openai_compatible_protocol === 'responses' ? 'responses' : 'chat-completions'
}

export function requirePersonalMemory(settings: Settings): PersonalMemoryConfig | null {
  const connection = resolveMemoryConnection(settings)
  if (connection === 'disabled') return null
  if (connection === 'remote') return remoteMemoryConfig(settings)
  // Local memory is optional: without its embedding and extraction credentials it stays off
  // instead of blocking the voice pipeline or silently failing every extraction request.
  if (!resolveEmbeddingConnection(settings).apiKey) return null
  const extraction = resolveMemoryExtractionConnection(settings)
  if (extraction.missing !== null) return null
  return Object.freeze({
    connection: 'local',
    provider: settings.memory_provider ?? 'voicemem',
    path: requiredSetting(settings.memory_path, 'MEMORY_PATH'),
    userId: requiredSetting(settings.memory_user_id, 'MEMORY_USER_ID'),
    extractionModel: extraction.model,
    extraction: {baseUrl: extraction.baseUrl, apiKey: extraction.apiKey},
    embedding: Object.freeze({
      ...resolveEmbeddingConnection(settings),
      model: requiredSetting(settings.embedding_model, 'EMBEDDING_MODEL'),
    }),
  })
}

export type MemoryComposition =
  | {readonly kind: 'disabled'}
  | {readonly kind: 'remote'; readonly config: Extract<PersonalMemoryConfig, {connection: 'remote'}>}
  | {readonly kind: 'ledger'; readonly engine: 'ledger' | 'voicemem' | 'mem0'; readonly extractors: readonly ('ledger'|'voicemem')[]; readonly migrateLegacy?: {readonly path: string; readonly userId: string}; readonly local: LocalPersonalMemoryConfig}
  | {readonly kind: 'standalone-mem0'; readonly config: LocalPersonalMemoryConfig}

/** Pure plan: no stores, warnings, migrations or model calls happen during resolution. */
export function resolveMemoryComposition(settings: Settings): MemoryComposition {
  const configured = requirePersonalMemory(settings)
  if (!configured) return {kind: 'disabled'}
  if (configured.connection === 'remote') return {kind: 'remote', config: configured}
  const path = resolve(configured.path.startsWith('~/') ? resolve(homedir(), configured.path.slice(2)) : configured.path)
  const local = {...configured, path}
  if (settings.memory_provider === 'mem0') return {kind: 'standalone-mem0', config: local}
  const legacy = settings.memory_recall_engine === null && settings.memory_extractors === null
  return {kind: 'ledger', engine: settings.memory_recall_engine ?? 'ledger', extractors: settings.memory_extractors ?? ['ledger'], local,
    ...(legacy ? {migrateLegacy: {path, userId: local.userId}} : {})}
}

/** Module status in the shape of `modules.search`; local memory is off without both credentials. */
export function memoryStatus(settings: Settings): {enabled: boolean; reason: string | null; fallback: null} {
  try {
    const connection = resolveMemoryConnection(settings)
    if (connection === 'disabled') return {enabled: false, reason: 'disabled', fallback: null}
    if (connection === 'local') {
      const embeddingRoute = resolveModelRoute(settings, 'embedding')
      if (!resolveEmbeddingConnection(settings).apiKey) return {enabled: false,
        reason: `missing_environment:${embeddingRoute?.missing ?? (settings.embedding_base_url === DASHSCOPE_COMPATIBLE_BASE_URL ? 'DASHSCOPE_API_KEY' : 'EMBEDDING_API_KEY')}`, fallback: null}
      const extraction = resolveMemoryExtractionConnection(settings)
      if (extraction.missing !== null) return {enabled: false, reason: `missing_environment:${extraction.missing}`, fallback: null}
    }
    return {enabled: true, reason: null, fallback: null}
  } catch {
    // Memory is optional: an invalid endpoint must not make the whole composition (and Settings) fail.
    return {enabled: false, reason: 'invalid_configuration', fallback: null}
  }
}

function remoteMemoryConfig(settings:Settings):Extract<PersonalMemoryConfig,{connection:'remote'}> {
  const invalid=(variables:readonly MemoryConfigurationVariable[])=>new ConfigurationError('invalid remote memory configuration','invalid_configuration',{code:'memory_configuration_invalid',variables})
  const url=settings.memory_url.trim()
  try {
    const parsed=new URL(url)
    if((parsed.protocol!=='https:'&&!(parsed.protocol==='http:'&&['127.0.0.1','[::1]'].includes(parsed.hostname)))||parsed.username||parsed.password||parsed.search||parsed.hash||(parsed.pathname!=='/'&&parsed.pathname!==''))throw Error()
  }catch{throw invalid(['MEMORY_CONNECTION','MEMORY_URL'])}
  const token=(settings.memory_token??'').trim()
  if(!token||token.length>8192||/\s/u.test(token))throw invalid(['MEMORY_CONNECTION','MEMORY_TOKEN'])
  return Object.freeze({connection:'remote',url,token})
}

function resolveMemoryConnection(settings: Settings): z.infer<typeof memoryConnectionSchema> {
  const connection = settings.memory_connection
  const newSettings = settings.memory_recall_engine !== null || settings.memory_extractors !== null
  if (newSettings && settings.memory_provider !== null) throw new ConfigurationError('MEMORY_PROVIDER conflicts with MEMORY_RECALL_ENGINE/MEMORY_EXTRACTORS','invalid_configuration',{code:'memory_provider_conflict',variables:['MEMORY_PROVIDER',...(settings.memory_recall_engine!==null?['MEMORY_RECALL_ENGINE' as const]:[]),...(settings.memory_extractors!==null?['MEMORY_EXTRACTORS' as const]:[])]})
  if (newSettings && connection === 'remote') throw new ConfigurationError('MEMORY_RECALL_ENGINE/MEMORY_EXTRACTORS are only valid for a local memory connection','invalid_configuration',{code:'memory_configuration_invalid',variables:['MEMORY_CONNECTION',...(settings.memory_recall_engine!==null?['MEMORY_RECALL_ENGINE' as const]:[]),...(settings.memory_extractors!==null?['MEMORY_EXTRACTORS' as const]:[])]})
  if (settings.memory_extractors !== null && (!settings.memory_extractors.includes('ledger') || new Set(settings.memory_extractors).size !== settings.memory_extractors.length)) throw new ConfigurationError('MEMORY_EXTRACTORS requires ledger and at most one voicemem','invalid_configuration',{code:'memory_configuration_invalid',variables:['MEMORY_EXTRACTORS']})
  if (settings.memory_provider !== null && connection !== 'local') {
    throw new ConfigurationError('MEMORY_PROVIDER is only valid for a local memory connection; remote engines are selected by the service','invalid_configuration',{code:'memory_configuration_invalid',variables:['MEMORY_PROVIDER','MEMORY_CONNECTION']})
  }
  if(connection==='remote')remoteMemoryConfig(settings)
  return connection
}

export function requireQwenRealtime(settings: Settings): QwenRealtimeConfig {
  const url = stripLikePython(settings.qwen_realtime_url)
  const model = stripLikePython(settings.qwen_realtime_model)
  const voice = stripLikePython(settings.qwen_realtime_voice)
  if (!url.startsWith('wss://')) {
    throw new ConfigurationError('QWEN_REALTIME_URL 必须使用 wss://')
  }
  if (model === '') {
    throw new ConfigurationError('QWEN_REALTIME_MODEL 不能为空')
  }
  if (voice === '') {
    throw new ConfigurationError('QWEN_REALTIME_VOICE 不能为空')
  }
  const apiKey = requiredCredential(settings.dashscope_api_key, 'DASHSCOPE_API_KEY')
  return {url, model, voice, apiKey}
}

export function requireIntegratedRealtime(settings: Settings): QwenRealtimeConfig {
  const provider = settings.integrated_provider
  if (provider === 'personaplex') {
    let url: URL
    try { url = new URL(settings.native_realtime_url) } catch { throw new ConfigurationError('NATIVE_REALTIME_URL 无效') }
    if ((url.protocol !== 'wss:' && !(url.protocol === 'ws:' && ['localhost','127.0.0.1','[::1]'].includes(url.hostname))) || url.username || url.password || url.hash || url.search) throw new ConfigurationError('NATIVE_REALTIME_URL 需要 wss 或本机 ws 隧道，不能包含凭据')
    return Object.freeze({url:url.toString(), model:provider, voice:settings.native_realtime_voice, apiKey:settings.native_realtime_api_key ?? ''})
  }
  if (provider === 'openai' || provider === 'gemini') return Object.freeze({
    url: secureEndpoint(settings[`${provider}_realtime_url`], 'wss', `${provider.toUpperCase()}_REALTIME_URL`),
    model: requiredSetting(settings[`${provider}_realtime_model`], `${provider.toUpperCase()}_REALTIME_MODEL`),
    voice: requiredSetting(settings[`${provider}_realtime_voice`], `${provider.toUpperCase()}_REALTIME_VOICE`),
    apiKey: requiredCredential(settings[`${provider}_api_key`], `${provider.toUpperCase()}_API_KEY`),
  })
  if (settings.integrated_provider === 'stepfun') {
    const url = secureEndpoint(settings.stepfun_realtime_url, 'wss', 'STEPFUN_REALTIME_URL')
    const model = stripLikePython(settings.stepfun_realtime_model)
    const voice = stripLikePython(settings.stepfun_realtime_voice)
    if (model === '') throw new ConfigurationError('STEPFUN_REALTIME_MODEL 不能为空')
    const apiKey = requiredCredential(settings.stepfun_api_key, 'STEPFUN_API_KEY')
    return Object.freeze({url, model, voice, apiKey})
  }
  const url = secureEndpoint(
    settings.qwen_realtime_url,
    'wss',
    'QWEN_REALTIME_URL',
  )
  const model = stripLikePython(settings.qwen_realtime_model)
  const voice = stripLikePython(settings.qwen_realtime_voice)
  if (model === '') {
    throw new ConfigurationError('QWEN_REALTIME_MODEL 不能为空')
  }
  if (voice === '') {
    throw new ConfigurationError('QWEN_REALTIME_VOICE 不能为空')
  }
  const apiKey = requiredCredential(settings.dashscope_api_key, 'DASHSCOPE_API_KEY')
  return Object.freeze({url, model, voice, apiKey})
}

export function resolveEmbeddingConnection(settings: Settings): {readonly baseUrl: string; readonly apiKey: string} {
  // Knowledge and local memory share one embedding lane; a routed lane pins its provider.
  const embeddingRoute = resolveModelRoute(settings, 'embedding')
  if (embeddingRoute !== null) return {baseUrl: embeddingRoute.baseUrl, apiKey: embeddingRoute.apiKey}
  return {baseUrl: secureEndpoint(settings.embedding_base_url, 'https', 'EMBEDDING_BASE_URL'),
    apiKey: stripLikePython(settings.embedding_api_key ?? '')
      || (settings.embedding_base_url === DASHSCOPE_COMPATIBLE_BASE_URL ? stripLikePython(settings.dashscope_api_key ?? '') : '')}
}

/** Preset monitor models keep their credential on their own provider endpoint. */
export function resolveWatchModelConnection(settings: Settings): {readonly baseUrl: string; readonly apiKey: string} | null {
  const watchRoute = resolveModelRoute(settings, 'watch')
  if (watchRoute !== null) {
    // Same path as the presets below, so resolveToleratingMissingCredentials can tolerate it.
    if (watchRoute.missing !== null) return {baseUrl: watchRoute.baseUrl, apiKey: requiredCredential('', watchRoute.missing)}
    return {baseUrl: watchRoute.baseUrl, apiKey: watchRoute.apiKey}
  }
  const model = stripLikePython(settings.watch_model ?? '')
  if (supportsVision('deepseek', model)) return {
    baseUrl: secureModelEndpoint(settings.deepseek_model_base_url, 'DEEPSEEK_MODEL_BASE_URL'),
    apiKey: requiredCredential(settings.deepseek_api_key, 'DEEPSEEK_API_KEY'),
  }
  if (supportsVision('stepfun', model)) return {
    baseUrl: secureModelEndpoint(settings.stepfun_model_base_url, 'STEPFUN_MODEL_BASE_URL'),
    apiKey: requiredCredential(settings.stepfun_api_key, 'STEPFUN_API_KEY'),
  }
  if (supportsVision('qwen', model)) return {
    baseUrl: secureModelEndpoint(settings.dashscope_model_base_url, 'DASHSCOPE_MODEL_BASE_URL'),
    apiKey: requiredCredential(settings.dashscope_api_key, 'DASHSCOPE_API_KEY'),
  }
  if (supportsVision('ark', model)) return {
    baseUrl: secureModelEndpoint(settings.volcengine_ark_base_url, 'VOLCENGINE_ARK_BASE_URL'),
    apiKey: requiredCredential(settings.ark_api_key, 'ARK_API_KEY'),
  }
  return null
}

/** The credential a vision watch model still needs, or null when it has one (or needs none). */
export function missingWatchModelCredential(settings: Settings): string | null {
  const watchRoute = resolveModelRoute(settings, 'watch')
  if (watchRoute !== null) return watchRoute.missing
  const model = stripLikePython(settings.watch_model ?? '')
  // The same providers, in the same order, as resolveWatchModelConnection.
  if (supportsVision('deepseek', model)) return stripLikePython(settings.deepseek_api_key ?? '') === '' ? 'DEEPSEEK_API_KEY' : null
  if (supportsVision('stepfun', model)) return stripLikePython(settings.stepfun_api_key ?? '') === '' ? 'STEPFUN_API_KEY' : null
  if (supportsVision('qwen', model)) {
    return stripLikePython(settings.dashscope_api_key ?? '') === '' ? 'DASHSCOPE_API_KEY' : null
  }
  if (supportsVision('ark', model)) return stripLikePython(settings.ark_api_key ?? '') === '' ? 'ARK_API_KEY' : null
  return null
}

/** Embedding credentials are independent of text and vision models. */
export function missingKnowledgeCredential(settings: Settings): string | null {
  const embeddingRoute = resolveModelRoute(settings, 'embedding')
  if (embeddingRoute !== null) return embeddingRoute.missing
  if (resolveEmbeddingConnection(settings).apiKey) return null
  return settings.embedding_base_url === DASHSCOPE_COMPATIBLE_BASE_URL ? 'DASHSCOPE_API_KEY' : 'EMBEDDING_API_KEY'
}

/** Camera watch and knowledge are optional: without their credential they are reported off rather than failing startup. */
export function withoutUncredentialedModules(registry: CapabilityRegistry, settings: Settings): CapabilityRegistry {
  const camera = registry.modules.camera.enabled ? missingWatchModelCredential(settings) : null
  const knowledge = registry.modules.knowledge.enabled ? missingKnowledgeCredential(settings) : null
  if (camera === null && knowledge === null) return registry
  return {...registry, modules: {
    ...registry.modules,
    ...(camera === null ? {} : {camera: {enabled: false, reason: `missing_environment:${camera}`}}),
    ...(knowledge === null ? {} : {knowledge: {enabled: false, exposeToCodex: false, reason: `missing_environment:${knowledge}`}}),
  }}
}

/** Settings field holding each credential named by the shared voice-credential table. */
const VOICE_CREDENTIAL_FIELDS: Readonly<Record<string, keyof Settings>> = Object.freeze({
  DASHSCOPE_API_KEY: 'dashscope_api_key',
  STEPFUN_API_KEY: 'stepfun_api_key',
  OPENAI_API_KEY: 'openai_api_key',
  GEMINI_API_KEY: 'gemini_api_key',
  ARK_API_KEY: 'ark_api_key',
  DEEPSEEK_API_KEY: 'deepseek_api_key',
  OPENAI_COMPATIBLE_API_KEY: 'openai_compatible_api_key',
  DOUBAO_BIGMODEL_API_KEY: 'doubao_bigmodel_api_key',
  COMPATIBLE_ASR_API_KEY: 'compatible_asr_api_key',
  COMPATIBLE_TTS_API_KEY: 'compatible_tts_api_key',
})

/** Mirrors requireIntegratedRealtime and requireCascadedCredentials without throwing, for first-run guidance. */
export function describeMissingBlockingCredentials(settings: Settings, textConversations = false): {readonly pipeline: PipelineMode; readonly missing: readonly string[]} {
  const present = (name: string) => {
    const field = VOICE_CREDENTIAL_FIELDS[name]
    const value = field === undefined ? null : settings[field]
    return typeof value === 'string' && stripLikePython(value) !== ''
  }
  const {pipeline, credentials} = requiredVoiceCredentials({
    pipeline: settings.pipeline_mode,
    integratedProvider: settings.integrated_provider,
    asrProvider: settings.cascade_asr_provider,
    llmProvider: settings.cascade_llm_provider,
    ttsProvider: settings.cascade_tts_provider,
  }, textConversations)
  return {pipeline, missing: credentials.filter(name => !present(name))}
}

/** Host preflight over a launch environment; other configuration errors stay the runtime's to report. */
export function describeMissingBlockingEnvironment(environment: NodeJS.ProcessEnv, textConversations = false): ReturnType<typeof describeMissingBlockingCredentials> | null {
  try {
    return describeMissingBlockingCredentials(loadSettings(environment, textConversations), textConversations)
  } catch (error) {
    if (error instanceof ConfigurationError) return null
    throw error
  }
}

export function requireBlockingCredentials(settings: Settings): void {
  const {pipeline, missing} = describeMissingBlockingCredentials(settings)
  if (missing.length > 0) throw new BlockingConfigurationError(pipeline, missing)
}

export function resolveCascadedSelection(settings: Settings): CascadedSelection {
  if (['self-hosted','openai-compatible'].includes(settings.cascade_llm_provider) && !settings.cascade_llm_model?.trim()) throw new ConfigurationError('缺少 CASCADE_LLM_MODEL')
  const llmModel = settings.cascade_llm_model === null
    ? defaultCascadedLlmModel(settings.cascade_llm_provider)
    : requiredSetting(settings.cascade_llm_model, 'CASCADE_LLM_MODEL')
  return Object.freeze({
    endpointingProvider: settings.cascade_endpointing_provider,
    asrProvider: settings.cascade_asr_provider,
    llmProvider: settings.cascade_llm_provider,
    llmModel,
    ttsProvider: settings.cascade_tts_provider,
  })
}

export function requireCascadedCredentials(
  settings: Settings,
  selection: CascadedSelection,
): CascadedCredentials {
  const field = cascadedCredentialField(selection.llmProvider)
  const llmApiKey = selection.llmProvider === 'self-hosted' ? stripLikePython(settings.self_hosted_llm_api_key ?? '') : requiredCredential(settings[field], field.toUpperCase())
  const ttsApiKey = selection.ttsProvider === 'self-hosted' ? stripLikePython(settings.self_hosted_tts_api_key ?? '') : selection.ttsProvider === 'openai-compatible' ? requiredCredential(settings.compatible_tts_api_key, 'COMPATIBLE_TTS_API_KEY') : selection.ttsProvider === 'gemini' ? requiredCredential(settings.gemini_api_key, 'GEMINI_API_KEY') : requiredCredential(settings.doubao_bigmodel_api_key, 'DOUBAO_BIGMODEL_API_KEY')
  const asrApiKey = selection.asrProvider === 'self-hosted' ? stripLikePython(settings.self_hosted_asr_api_key ?? '') : selection.asrProvider === 'openai-compatible' ? requiredCredential(settings.compatible_asr_api_key, 'COMPATIBLE_ASR_API_KEY') : selection.asrProvider === 'gemini' ? requiredCredential(settings.gemini_api_key, 'GEMINI_API_KEY') : requiredCredential(settings.doubao_bigmodel_api_key, 'DOUBAO_BIGMODEL_API_KEY')
  return Object.freeze({llmApiKey, asrApiKey, ttsApiKey})
}

export function requireVolcengineRealtime(settings: Settings): VolcengineRealtimeConfig {
  const arkApiKey = requiredCredential(settings.ark_api_key, 'ARK_API_KEY')
  const ttsApiKey = requiredCredential(settings.doubao_bigmodel_api_key, 'DOUBAO_BIGMODEL_API_KEY')
  const asrApiKey = ttsApiKey
  if (settings.doubao_asr_chunk_ms <= 0) {
    throw new ConfigurationError('DOUBAO_ASR_CHUNK_MS 必须为正整数')
  }
  if (settings.doubao_tts_output_sample_rate !== 24_000) {
    throw new ConfigurationError('DOUBAO_TTS_OUTPUT_SAMPLE_RATE 必须为 24000')
  }
  if (!(settings.volcengine_vad_threshold > 0 && settings.volcengine_vad_threshold <= 1)) {
    throw new ConfigurationError('VOLCENGINE_VAD_THRESHOLD 必须在 (0, 1] 内')
  }
  if (settings.volcengine_vad_pre_roll_ms < 0 || settings.volcengine_vad_speech_pad_ms < 0) {
    throw new ConfigurationError('火山 VAD pre-roll 与 speech pad 不能为负数')
  }
  if (settings.volcengine_vad_min_speech_ms <= 0 || settings.volcengine_vad_silence_end_ms <= 0) {
    throw new ConfigurationError('火山 VAD min speech 与 silence end 必须为正整数')
  }
  if (settings.volcengine_vad_max_utterance_ms < settings.volcengine_vad_min_speech_ms) {
    throw new ConfigurationError('火山 VAD max utterance 不能短于 min speech')
  }
  return Object.freeze({
    arkBaseUrl: secureEndpoint(settings.volcengine_ark_base_url, 'https',
      'VOLCENGINE_ARK_BASE_URL'),
    arkModel: requiredSetting(settings.volcengine_ark_model,
      'CASCADE_LLM_MODEL'),
    arkSupportModel: requiredSetting(settings.volcengine_ark_support_model,
      'SUPPORT_MODEL'),
    arkApiKey,
    asrEndpoint: secureEndpoint(settings.doubao_asr_endpoint, 'wss',
      'DOUBAO_ASR_ENDPOINT'),
    asrResourceId: requiredSetting(settings.doubao_asr_resource_id,
      'DOUBAO_ASR_RESOURCE_ID'),
    asrApiKey,
    asrChunkMs: settings.doubao_asr_chunk_ms,
    ttsEndpoint: secureEndpoint(settings.doubao_tts_endpoint, 'wss',
      'DOUBAO_TTS_ENDPOINT'),
    ttsResourceId: requiredSetting(
      volcengineTtsResourceForVoice(settings.doubao_tts_resource_id, settings.doubao_tts_voice),
      'DOUBAO_TTS_RESOURCE_ID'),
    ttsVoice: requiredSetting(settings.doubao_tts_voice,
      'DOUBAO_TTS_VOICE'),
    ttsApiKey,
    ttsOutputSampleRate: 24_000,
    vadThreshold: settings.volcengine_vad_threshold,
    vadPreRollMs: settings.volcengine_vad_pre_roll_ms,
    vadMinSpeechMs: settings.volcengine_vad_min_speech_ms,
    vadSilenceEndMs: settings.volcengine_vad_silence_end_ms,
    vadSpeechPadMs: settings.volcengine_vad_speech_pad_ms,
    vadMaxUtteranceMs: settings.volcengine_vad_max_utterance_ms,
  })
}

/**
 * Settings an executor owns are read only when that executor is selected, so its secrets stay
 * lazy. Keyed by executor name as data (like `owner` in the environment contract), not branched on.
 */
const EXECUTOR_OWNED_SETTINGS: Readonly<Record<string, (environment: NodeJS.ProcessEnv) => Record<string, unknown>>> = {
  codex: environment => ({
    codex_workspace: optionalSecret(environment.CODEX_WORKSPACE),
    codex_bin: optionalString(environment.CODEX_BIN),
    codex_prefix_args: optionalJsonStringArray(environment.CODEX_PREFIX_ARGS),
    codex_api_key: optionalSecret(environment.CODEX_API_KEY),
    codex_prewarm: optionalBoolean(environment.CODEX_PREWARM),
    codex_managed_root: optionalString(environment.CODEX_MANAGED_ROOT),
    codex_project_state_root: optionalString(environment.CODEX_PROJECT_STATE_ROOT),
    codex_working_interval: optionalPydanticFloat(
      environment.CODEX_WORKING_INTERVAL,
    ),
    codex_approval_mode: parseExecutorApprovalMode(
      environment.CODEX_APPROVAL_MODE,
    ),
    local_tool_approval: environment.NOVA_LOCAL_TOOL_APPROVAL,
  }),
}

function executorOwnedSettings(environment: NodeJS.ProcessEnv, executors: readonly string[]): Record<string, unknown> {
  const result: Record<string, unknown> = {}
  for (const name of executors) {
    const read = Object.hasOwn(EXECUTOR_OWNED_SETTINGS, name) ? EXECUTOR_OWNED_SETTINGS[name] : undefined
    if (read !== undefined) Object.assign(result, read(environment))
  }
  return result
}

function parseExecutors(raw: string | undefined, fallback: string): string[] {
  if (raw === undefined || raw === '') return fallback === '' ? [] : [fallback]
  const names = raw.split(',').map(stripLikePython)
  if (names.some(name => name === '')) {
    throw new ConfigurationError('EXECUTORS contains an empty name')
  }
  if (new Set(names).size !== names.length) {
    throw new ConfigurationError('EXECUTORS contains duplicate names')
  }
  return names
}

function parsePipelineMode(value: string | undefined): PipelineMode {
  return parseSelector(pipelineModeSchema, value, 'integrated', 'PIPELINE_MODE')
}

function parsePromptLanguageSetting(value: string | undefined): z.infer<typeof promptLanguageSchema> {
  return parseSelector(promptLanguageSchema, value, 'zh-CN', 'PROMPT_LANGUAGE')
}

function parseIntegratedProvider(value: string | undefined): IntegratedProviderName {
  return parseSelector(
    integratedProviderNameSchema,
    value,
    'qwen',
    'INTEGRATED_PROVIDER',
  )
}

function parseCascadedEndpointingProvider(value: string | undefined): CascadedEndpointingProviderName {
  return parseSelector(
    cascadedEndpointingProviderNameSchema,
    value,
    'auto',
    'CASCADE_ENDPOINTING_PROVIDER',
  )
}

function parseCascadedAsrProvider(value: string | undefined): CascadedAsrProviderName {
  return parseSelector(
    cascadedAsrProviderNameSchema,
    value,
    'volcengine',
    'CASCADE_ASR_PROVIDER',
  )
}

function parseCascadedLlmProvider(value: string | undefined): CascadedLlmProviderName {
  return parseSelector(
    cascadedLlmProviderNameSchema,
    value,
    DEFAULT_CASCADED_LLM_PROVIDER,
    'CASCADE_LLM_PROVIDER',
  )
}

function parseCascadedTtsProvider(value: string | undefined): CascadedTtsProviderName {
  return parseSelector(
    cascadedTtsProviderNameSchema,
    value,
    'volcengine',
    'CASCADE_TTS_PROVIDER',
  )
}

function parseExecutorApprovalMode(value: string | undefined): z.infer<typeof executorApprovalModeSchema> {
  return parseSafeSelector(executorApprovalModeSchema, value, 'ask')
}

function parseClarificationDepth(value: string | undefined): z.infer<typeof clarificationDepthSchema> {
  return parseSafeSelector(clarificationDepthSchema, value, 'balanced')
}

function parsePlanReadback(value: string | undefined): z.infer<typeof planReadbackSchema> {
  return parseSafeSelector(planReadbackSchema, value, 'summary')
}

function parseProgressBubbles(value: string | undefined): z.infer<typeof progressBubblesSchema> {
  return parseSafeSelector(progressBubblesSchema, value, 'milestones')
}

function parseEmbeddingProvider(value: string | undefined): z.infer<typeof embeddingProviderSchema> {
  return parseSelector(embeddingProviderSchema, value, 'dashscope',
    'EMBEDDING_PROVIDER (allowed: dashscope)')
}

function parseSearchProvider(value: string | undefined): z.infer<typeof searchProviderSchema> {
  return parseSafeSelector(searchProviderSchema, value, 'tavily')
}

function parseSafeSelector<T extends string>(schema: z.ZodType<T>, value: string | undefined, fallback: T): T {
  const result = schema.safeParse(optionalString(value) ?? fallback)
  return result.success ? result.data : fallback
}

function parseSelector<T extends string>(
  schema: z.ZodType<T>,
  value: string | undefined,
  fallback: T,
  field: string,
): T {
  const result = schema.safeParse(optionalString(value) ?? fallback)
  if (result.success) return result.data
  throw new ConfigurationError(`invalid configuration: ${field}`)
}

function optionalString(value: string | undefined): string | undefined {
  if (value === undefined) return undefined
  return stripLikePython(value)
}

function optionalNonEmptyString(value: string | undefined): string | undefined {
  const parsed = optionalString(value)
  return parsed === '' ? undefined : parsed
}

function optionalJsonStringArray(value: string | undefined): unknown {
  if (value === undefined) return undefined
  try {
    return JSON.parse(value) as unknown
  } catch {
    return value
  }
}

function optionalSecret(value: string | undefined): string | null | undefined {
  if (value === undefined) return undefined
  return stripLikePython(value) || null
}

function optionalBoolean(value: string | undefined): boolean | string | undefined {
  if (value === undefined) return undefined
  const normalized = value.toLowerCase()
  if (['true', 't', '1', 'on', 'yes', 'y'].includes(normalized)) return true
  if (['false', 'f', '0', 'off', 'no', 'n'].includes(normalized)) return false
  return normalized
}

function optionalQwenGuardHistoryPairs(value: string | undefined): 1 | 2 | 4 | string | undefined {
  if (value === undefined) return undefined
  if (value === '1') return 1
  if (value === '2') return 2
  if (value === '4') return 4
  return value
}

const pydanticNumericSpace = '[\\u0009-\\u000d\\u0020\\u0085\\u00a0\\u1680'
  + '\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000]'
const underscoredDigits = '[0-9](?:_?[0-9])*'
const pydanticIntegerPattern = new RegExp(
  `^${pydanticNumericSpace}*[+-]?${underscoredDigits}(?:\\.0+)?${pydanticNumericSpace}*$`,
  'u',
)
const pydanticFloatPattern = new RegExp(
  `^${pydanticNumericSpace}*[+-]?(?:(?:${underscoredDigits}(?:\\.(?:${underscoredDigits})?)?`
    + `|\\.${underscoredDigits})(?:[eE][+-]?${underscoredDigits})?`
    + `|inf(?:inity)?|nan)${pydanticNumericSpace}*$`,
  'iu',
)
const pydanticNumericEdges = new RegExp(`^${pydanticNumericSpace}+|${pydanticNumericSpace}+$`, 'gu')

function optionalPydanticInteger(value: string | undefined): number | string | undefined {
  if (value === undefined) return undefined
  if (!pydanticIntegerPattern.test(value)) return value
  const parsed = Number(value.replace(pydanticNumericEdges, '').replaceAll('_', ''))
  return Number.isSafeInteger(parsed) ? parsed : value
}

function optionalPydanticFloat(value: string | undefined): number | string | undefined {
  if (value === undefined) return undefined
  if (!pydanticFloatPattern.test(value)) return value
  const normalized = value.replace(pydanticNumericEdges, '').replaceAll('_', '')
  const parsed = Number(normalized.toLowerCase().replace('infinity', 'Infinity').replace('inf', 'Infinity'))
  return Number.isNaN(parsed) && !/^[+-]?nan$/iu.test(normalized) ? value : parsed
}

function emptyAsUnset(value: string | undefined): string | undefined {
  return value === '' ? undefined : value
}

function rawEnvironmentValue(value: string | undefined): string | undefined {
  return value
}

export function requiredSetting(value: string, name: string): string {
  const normalized = stripLikePython(value)
  if (normalized === '') throw new ConfigurationError(`${name} 不能为空`)
  return normalized
}

/** A configured credential, or MissingCredentialError naming it (read as '' under resolveToleratingMissingCredentials). */
export function requiredCredential(value: string | null | undefined, name: string): string {
  const normalized = stripLikePython(value ?? '')
  if (normalized !== '') return normalized
  if (missingCredentialCollector === undefined) throw new MissingCredentialError([name])
  missingCredentialCollector.add(name)
  return ''
}

function secureEndpoint(value: string, scheme: 'https' | 'wss', name: string): string {
  let normalized = stripLikePython(value)
  while (normalized.endsWith('/')) normalized = normalized.slice(0, -1)
  const schemeSeparator = normalized.indexOf('://')
  const authorityTail = schemeSeparator < 0 ? '' : normalized.slice(schemeSeparator + 3)
  const authorityEnd = authorityTail.search(/[/?#]/u)
  const authority = authorityEnd < 0 ? authorityTail : authorityTail.slice(0, authorityEnd)
  let parsed: URL | null = null
  try {
    parsed = new URL(normalized)
  } catch {
    // The fixed error below deliberately does not retain the submitted URL.
  }
  const valid = parsed?.protocol === `${scheme}:` && parsed.hostname !== ''
    && !authority.includes('@') && parsed.username === '' && parsed.password === ''
    && parsed.hash === ''
  if (!valid) {
    throw new ConfigurationError(`${name} 必须是安全的 ${scheme}:// 地址`)
  }
  return normalized
}

function compareStrings(left: string, right: string): number {
  return left < right ? -1 : left > right ? 1 : 0
}

function configurationFieldName(field: string): string {
  const aliases: Readonly<Record<string, string>> = {
    ark_api_key: 'ARK_API_KEY',
    deepseek_api_key: 'DEEPSEEK_API_KEY',
    dashscope_api_key: 'DASHSCOPE_API_KEY',
    doubao_bigmodel_api_key: 'DOUBAO_BIGMODEL_API_KEY',
    tavily_api_key: 'TAVILY_API_KEY',
    openrouter_api_key: 'OPENROUTER_API_KEY',
  }
  return aliases[field] ?? field.toUpperCase()
}

/** Injected settings never trigger ambient filesystem reads. Production passes its loaded registry explicitly. */
export function capabilitiesFromSettings(settings: Settings): CapabilityRegistry {
  const needsDashscopeSearch = settings.search_mcp_url === ''
    && (settings.search_provider === 'mcp' || !settings.tavily_api_key?.trim())
  return withoutUncredentialedModules(parseCapabilityRegistry({version: 1, modules: {
    camera: {enabled: settings.camera_module_enabled},
    search: {provider: settings.search_provider, ...(settings.search_mcp_url === '' ? {} : {mcp: {
      url: settings.search_mcp_url, tool: settings.search_mcp_tool,
    }})},
  }}, {
    ...(!needsDashscopeSearch || settings.dashscope_api_key === null ? {} : {DASHSCOPE_API_KEY: settings.dashscope_api_key}),
    ...(settings.search_provider !== 'tavily' || settings.tavily_api_key === null ? {} : {TAVILY_API_KEY: settings.tavily_api_key}),
    ...(settings.search_mcp_tool === 'web_search' ? {} : {SEARCH_MCP_TOOL: settings.search_mcp_tool}),
  }), settings)
}

export function cascadedCredentialField(provider: CascadedLlmProviderName): 'dashscope_api_key' | 'ark_api_key' | 'deepseek_api_key' | 'openai_api_key' | 'gemini_api_key' | 'self_hosted_llm_api_key' | 'openai_compatible_api_key' {
  return provider === 'openai-compatible' ? 'openai_compatible_api_key' : provider === 'self-hosted' ? 'self_hosted_llm_api_key' : provider === 'qwen' ? 'dashscope_api_key' : `${provider}_api_key`
}
