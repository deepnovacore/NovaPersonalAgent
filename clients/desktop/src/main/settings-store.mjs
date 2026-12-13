import {NATIVE_VOICE_PROVIDERS, validNativeRealtimeUrl} from '../renderer/native-voice.mjs'
import {isClearableSecret, COMPATIBLE_STAGES, COMPATIBLE_FIELDS, validCompatibleUrl} from '../renderer/compatible-providers.mjs'
import {normalizeSkinSettings} from '../renderer/orb-skins.mjs'
import {SELF_HOSTED_STAGES, validSelfHostedUrl, endpointOrigin} from '../renderer/voice-preset.mjs'
import {validUploadUrl} from './voiceprint.mjs'
import {CONTROL_CHARACTERS, RUNTIME_DEFAULTS} from './settings-defaults.mjs'
import {DEFAULT_LOCAL_MODELS, normalizeLocalModels, normalizeModelService} from './local-models/settings.mjs'
import {preferredLanguage} from '../renderer/locale.mjs'
import { randomBytes } from 'node:crypto'
import { readFile, rename, unlink, writeFile } from 'node:fs/promises'
import {isAbsolute, resolve} from 'node:path'
import {CODING_BACKENDS, normalizeCodingPaths, normalizeCodingProfiles, codingProfileRegistry} from './coding-settings.mjs'
export {CODING_BACKENDS} from './coding-settings.mjs'

// `normalizeSettings` always rebuilds and stamps the latest shape, so an older file
// keeps its provider choices while gaining packaged-desktop configuration.
export const SETTINGS_VERSION = 5

/** Lanes the runtime can route independently; null means "keep the legacy derivation". */
export const MODEL_ROUTE_LANES = Object.freeze(['conversationText', 'support', 'fast', 'compressor', 'watch', 'embedding', 'voice'])
const TEXT_ROUTE_PROVIDERS = Object.freeze(['qwen', 'deepseek', 'openai', 'gemini', 'stepfun', 'ark', 'openai-compatible', 'self-hosted'])
// StepFun is realtime-only and has no cascaded text factory, so it cannot route conversationText.
const CONVERSATION_ROUTE_PROVIDERS = Object.freeze(['qwen', 'ark', 'deepseek', 'openai', 'gemini', 'self-hosted', 'openai-compatible'])
const WATCH_ROUTE_PROVIDERS = Object.freeze(['qwen', 'deepseek', 'stepfun', 'ark', 'openai-compatible'])
const EMBEDDING_ROUTE_PROVIDERS = Object.freeze(['dashscope'])
const EMPTY_MODEL_ROUTES = Object.freeze(Object.fromEntries(MODEL_ROUTE_LANES.map(lane => [lane, null])))
const ROUTE_PROVIDERS = Object.freeze({
  conversationText: CONVERSATION_ROUTE_PROVIDERS,
  support: TEXT_ROUTE_PROVIDERS,
  fast: TEXT_ROUTE_PROVIDERS,
  compressor: TEXT_ROUTE_PROVIDERS,
  watch: WATCH_ROUTE_PROVIDERS,
  embedding: EMBEDDING_ROUTE_PROVIDERS,
  voice: TEXT_ROUTE_PROVIDERS,
})

export const SECRET_KEYS = Object.freeze([
  'personaplexRealtimeApiKey',
  'openaiCompatibleApiKey',
  'compatibleAsrApiKey',
  'compatibleTtsApiKey',
  'selfHostedAsrApiKey',
  'selfHostedLlmApiKey',
  'selfHostedTtsApiKey',
  'composioApiKey',
  'githubToken',
  'dashscopeApiKey',
  'stepfunApiKey',
  'openaiApiKey',
  'geminiApiKey',
  'tavilyApiKey',
  'openrouterApiKey',
  'codexApiKey',
  'arkApiKey',
  'deepseekApiKey',
  'doubaoBigmodelApiKey',
])

export const PALETTES = Object.freeze(['ember', 'graphite'])
export const PROACTIVITY_LEVELS = Object.freeze(['conservative', 'balanced', 'eager'])
export const PIPELINE_MODES = Object.freeze(['integrated', 'cascaded'])
export const INTEGRATED_PROVIDERS = Object.freeze(['qwen', 'stepfun', 'openai', 'gemini', 'personaplex'])
export const CASCADED_ENDPOINTING_PROVIDERS = Object.freeze(['auto'])
export const CASCADED_ASR_PROVIDERS = Object.freeze(['volcengine','gemini','self-hosted','openai-compatible'])
export const CASCADED_LLM_PROVIDERS = Object.freeze(['qwen', 'ark', 'deepseek', 'openai', 'gemini', 'self-hosted', 'openai-compatible'])
export const CASCADED_TTS_PROVIDERS = Object.freeze(['volcengine','gemini','self-hosted','openai-compatible'])
export const HEARTBEAT_MIN_SECONDS = 15
export const HEARTBEAT_MAX_SECONDS = 120
export const MAX_MODEL_OR_VOICE_LENGTH = 64
// TTS voice IDs follow the compatible-service bound (cloned or service-prefixed IDs run long) in every TTS field.
export const MAX_TTS_VOICE_LENGTH = 256
export const MAX_DESKTOP_SETTING_LENGTH = 32_768
// A key is a token, not a document: anything longer is a paste accident or an
// attempt to grow the settings file, and is refused rather than stored.
export const MAX_SECRET_LENGTH = 4096
const MAX_CIPHERTEXT_BASE64 = 8192

export const DEFAULT_SETTINGS = Object.freeze({
  ...RUNTIME_DEFAULTS,
  ...Object.fromEntries(Object.values(NATIVE_VOICE_PROVIDERS).map(profile=>[profile.endpoint,profile.defaultUrl])),
  version: SETTINGS_VERSION,
  modelRoutes: EMPTY_MODEL_ROUTES,
  modelService: 'cloud',
  localModels: DEFAULT_LOCAL_MODELS,
  language: 'zh-CN',
  // 'gh' reads the local GitHub CLI login at launch; its token is never stored.
  githubAuth: 'token',
  startupView: 'workbench',
  // Off by default: on, each launch writes the runtime environment (with secrets) to nearside-server's handoff.env.
  backgroundHandoff: false,
  lastPresentation: 'workbench',
  // Written by main when the user maximizes or restores the workbench; true means expanding fills the work area.
  workbenchMaximized: true,
  palette: 'ember',
  skinId: 'nova',
  companionForm: 'pet',
  importedSkins: Object.freeze([]),
  codingProgressNarration: 'smart',
  codingBackend: 'codex',
  codingBackendPaths: Object.freeze(normalizeCodingPaths()),
  codingBackendProfiles: Object.freeze({}),
  codexBinaryMode: 'auto',
  codexBinaryPath: '',
  codexWorkspace: '',
  codexManagedRoot: '',
  startListeningOnLaunch: false,
  wakeWordEnabled: false,
  autoHideSeconds: 60,
  voiceprintEnabled: false,
  voiceprintId: '',
  voiceprintName: '',
  voiceprintUploadUrl: '',
  monitorCameraDeviceId: '',
  watchModel: '',
  memoryPrerecallEnabled: false,
  secrets: Object.freeze({}),
})

const PALETTE_SET = new Set(PALETTES)
const PROACTIVITY_SET = new Set(PROACTIVITY_LEVELS)
const PIPELINE_MODE_SET = new Set(PIPELINE_MODES)
const INTEGRATED_PROVIDER_SET = new Set(INTEGRATED_PROVIDERS)
const CASCADED_ENDPOINTING_PROVIDER_SET = new Set(CASCADED_ENDPOINTING_PROVIDERS)
const CASCADED_ASR_PROVIDER_SET = new Set(CASCADED_ASR_PROVIDERS)
const CASCADED_LLM_PROVIDER_SET = new Set(CASCADED_LLM_PROVIDERS)
const CASCADED_TTS_PROVIDER_SET = new Set(CASCADED_TTS_PROVIDERS)
const SECRET_KEY_SET = new Set(SECRET_KEYS)
const CODEX_BINARY_MODES = new Set(['auto', 'manual'])
const CODEX_APPROVAL_MODES = new Set(['ask', 'yolo'])
const CLARIFICATION_DEPTHS = new Set(['minimal', 'balanced', 'thorough'])
const PLAN_READBACK_MODES = new Set(['summary', 'confirm', 'silent'])
const PROGRESS_BUBBLE_MODES = new Set(['off', 'milestones', 'all'])
const BASE64 = /^[A-Za-z0-9+/]+={0,2}$/
// Control characters would survive into an env value handed to a child process.
// Files are JSON and Electron IPC structured-clones settings patches.
function isRecord(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

// Each validator answers the value it accepts, or null. `pick` then walks
// candidate → caller's base → schema default, so one bad field never drags a
// whole file back to defaults and a corrupt base cannot outvote the schema.
function pick(candidate, base, defaultValue, validate) {
  const chosen = validate(candidate)
  if (chosen !== null) return chosen
  const kept = validate(base)
  return kept === null ? defaultValue : kept
}

function validPalette(value) {
  return PALETTE_SET.has(value) ? value : null
}

function validCompanionForm(value) {
  return value === 'orb' || value === 'pet' ? value : null
}

function validProactivity(value) {
  return PROACTIVITY_SET.has(value) ? value : null
}

function validHeartbeat(value) {
  if (!Number.isInteger(value)) return null
  if (value < HEARTBEAT_MIN_SECONDS || value > HEARTBEAT_MAX_SECONDS) return null
  return value
}

function enumValidator(values) {
  return value => values.has(value) ? value : null
}

const validPipelineMode = enumValidator(PIPELINE_MODE_SET)
const validIntegratedProvider = enumValidator(INTEGRATED_PROVIDER_SET)
const validCascadedEndpointingProvider = enumValidator(CASCADED_ENDPOINTING_PROVIDER_SET)
const validCascadedAsrProvider = enumValidator(CASCADED_ASR_PROVIDER_SET)
const validCascadedLlmProvider = enumValidator(CASCADED_LLM_PROVIDER_SET)
const validCascadedTtsProvider = enumValidator(CASCADED_TTS_PROVIDER_SET)
const validCodexApprovalMode = enumValidator(CODEX_APPROVAL_MODES)
const validClarificationDepth = enumValidator(CLARIFICATION_DEPTHS)
const validPlanReadback = enumValidator(PLAN_READBACK_MODES)
const validProgressBubbles = enumValidator(PROGRESS_BUBBLE_MODES)
function validEmbeddingProvider(value) {
  if (typeof value !== 'string') return null
  if (value !== 'dashscope') throw Object.assign(new Error('embeddingProvider: allowed value is dashscope'), {code: 'embedding_provider_invalid'})
  return value
}

function validCompatibleModel(value) {
  return typeof value === 'string' && value.trim() && value.trim().length <= 256 && !CONTROL_CHARACTERS.test(value) ? value.trim() : null
}

function validModelOrVoice(value, limit = MAX_MODEL_OR_VOICE_LENGTH) {
  if (typeof value !== 'string') return null
  if (CONTROL_CHARACTERS.test(value)) return null
  const trimmed = value.trim()
  if (trimmed === '' || [...trimmed].length > limit) return null
  return trimmed
}

function validTtsVoice(value) {
  return validModelOrVoice(value, MAX_TTS_VOICE_LENGTH)
}

function validBoolean(value) {
  return typeof value === 'boolean' ? value : null
}

function validCodexBinaryMode(value) {
  return CODEX_BINARY_MODES.has(value) ? value : null
}

function validDesktopString(value) {
  if (typeof value !== 'string' || CONTROL_CHARACTERS.test(value)) return null
  const trimmed = value.trim()
  return [...trimmed].length <= MAX_DESKTOP_SETTING_LENGTH ? trimmed : null
}

function normalizeModelRoute(lane, raw) {
  if (!isRecord(raw)) return null
  const provider = raw.provider
  const model = typeof raw.model === 'string' ? raw.model.trim() : ''
  if (!ROUTE_PROVIDERS[lane].includes(provider)) return null
  if (model === '' || CONTROL_CHARACTERS.test(model) || [...model].length > 256) return null
  return Object.freeze({provider, model})
}

function normalizeModelRoutes(raw, base) {
  const source = isRecord(raw) ? raw : {}
  const fallback = isRecord(base) ? base : EMPTY_MODEL_ROUTES
  const routes = {}
  for (const lane of MODEL_ROUTE_LANES) {
    // An explicit null clears the override ("follow the conversation model"); an absent lane
    // keeps the caller-supplied base so unrelated saves never erase a route.
    routes[lane] = Object.hasOwn(source, lane)
      ? (source[lane] === null ? null : normalizeModelRoute(lane, source[lane]))
      : normalizeModelRoute(lane, fallback[lane])
  }
  return Object.freeze(routes)
}

function normalizeCascadedLlmModels(raw, base) {
  const source = isRecord(raw) ? raw : {}
  const fallback = isRecord(base) ? base : DEFAULT_SETTINGS.cascadedLlmModels
  return {
    'openai-compatible': pick(source['openai-compatible'], fallback['openai-compatible'], '', value => value === '' ? '' : validCompatibleModel(value)),
    'self-hosted': pick(source['self-hosted'], fallback['self-hosted'], '', validModelOrVoice),
    qwen: pick(source.qwen, fallback.qwen, DEFAULT_SETTINGS.cascadedLlmModels.qwen, validModelOrVoice),
    deepseek: pick(source.deepseek, fallback.deepseek, DEFAULT_SETTINGS.cascadedLlmModels.deepseek, validModelOrVoice),
    openai: pick(source.openai, fallback.openai, DEFAULT_SETTINGS.cascadedLlmModels.openai, validModelOrVoice),
    gemini: pick(source.gemini, fallback.gemini, DEFAULT_SETTINGS.cascadedLlmModels.gemini, validModelOrVoice),
    ark: pick(source.ark, fallback.ark, DEFAULT_SETTINGS.cascadedLlmModels.ark, validModelOrVoice),
  }
}

// Stored form only: `{enc, data}` where data is base64 ciphertext. Plaintext
// never has this shape, so a plaintext value that somehow reached the file is
// dropped rather than round-tripped.
function validSecretEntry(entry) {
  if (!isRecord(entry)) return null
  const enc = entry.enc
  const data = entry.data
  if (enc !== 'safeStorage' && enc !== 'none') return null
  if (typeof data !== 'string' || data === '' || data.length > MAX_CIPHERTEXT_BASE64) return null
  if (data.length % 4 !== 0 || !BASE64.test(data)) return null
  return { enc, data }
}

function normalizeSecrets(raw) {
  const secrets = {}
  if (!isRecord(raw)) return secrets
  for (const key of SECRET_KEYS) {
    if (isClearableSecret(key) && raw[key]?.enc === 'cleared') { secrets[key] = {enc:'cleared',data:''}; continue }
    const entry = validSecretEntry(raw[key])
    if (entry) secrets[key] = entry
  }
  return secrets
}

// Rebuilds the object rather than editing it: unknown keys have no path
// into the result, whatever the file on disk happens to contain.
export function normalizeSettings(raw, base = DEFAULT_SETTINGS) {
  const source = isRecord(raw) ? raw : {}
  const fallback = isRecord(base) ? base : DEFAULT_SETTINGS
  const selectedProvider = pick(source.integratedProvider, fallback.integratedProvider, DEFAULT_SETTINGS.integratedProvider, validIntegratedProvider)
  const selectedDefaults = {personaplex:['personaplex','NATF2'], openai: ['gpt-realtime-2.1-mini', 'marin'], gemini: ['gemini-3.8-live', 'Kore']}[selectedProvider]
  const sameProvider = selectedProvider === fallback.integratedProvider
  // Model and voice belong to the provider they were saved with: when that
  // provider was refused (e.g. one since removed), they go with it.
  const sourceVoiceKept = source.integratedProvider === undefined || source.integratedProvider === selectedProvider
  const rawVersion = source.version
  const baseVersion = fallback.version
  const V4_FIELDS_VERSION = 4
  const acceptsV4Fields = !Object.hasOwn(source, 'version')
    ? !Object.hasOwn(fallback, 'version')
      || (typeof baseVersion === 'number' && baseVersion >= V4_FIELDS_VERSION)
    : typeof rawVersion === 'number' && rawVersion >= V4_FIELDS_VERSION
  return {
    version: SETTINGS_VERSION,
    modelRoutes: normalizeModelRoutes(source.modelRoutes, fallback.modelRoutes),
    modelService: normalizeModelService(source.modelService, fallback.modelService),
    localModels: normalizeLocalModels(source.localModels, fallback.localModels),
    ...normalizeSkinSettings(source, fallback),
    language: pick(source.language, fallback.language, DEFAULT_SETTINGS.language, value => ['zh-CN', 'en'].includes(value) ? value : null),
    githubAuth: pick(source.githubAuth, fallback.githubAuth, DEFAULT_SETTINGS.githubAuth, value => value === 'token' || value === 'gh' ? value : null),
    startupView: pick(source.startupView, fallback.startupView, DEFAULT_SETTINGS.startupView, value => ['orb', 'workbench', 'last'].includes(value) ? value : null),
    lastPresentation: pick(source.lastPresentation, fallback.lastPresentation, DEFAULT_SETTINGS.lastPresentation, value => ['orb', 'workbench'].includes(value) ? value : null),
    workbenchMaximized: pick(source.workbenchMaximized, fallback.workbenchMaximized, DEFAULT_SETTINGS.workbenchMaximized, value => typeof value === 'boolean' ? value : null),
    palette: pick(source.palette, fallback.palette, DEFAULT_SETTINGS.palette, validPalette),
    companionForm: pick(source.companionForm, fallback.companionForm, DEFAULT_SETTINGS.companionForm, validCompanionForm),
    codingProgressNarration: pick(source.codingProgressNarration, fallback.codingProgressNarration, DEFAULT_SETTINGS.codingProgressNarration, value => value === 'smart' || value === 'continuous' ? value : null),
    codingBackend: pick(source.codingBackend, fallback.codingBackend, DEFAULT_SETTINGS.codingBackend, value => CODING_BACKENDS.includes(value) ? value : null),
    codingBackendPaths: normalizeCodingPaths(source.codingBackendPaths, fallback.codingBackendPaths),
    codingBackendProfiles: normalizeCodingProfiles(source.codingBackendProfiles ?? fallback.codingBackendProfiles),
    proactivity: pick(source.proactivity, fallback.proactivity, DEFAULT_SETTINGS.proactivity, validProactivity),
    codexHeartbeatSeconds: pick(source.codexHeartbeatSeconds, fallback.codexHeartbeatSeconds, DEFAULT_SETTINGS.codexHeartbeatSeconds, validHeartbeat),
    codexBinaryMode: pick(source.codexBinaryMode, fallback.codexBinaryMode, DEFAULT_SETTINGS.codexBinaryMode, validCodexBinaryMode),
    codexBinaryPath: pick(source.codexBinaryPath, fallback.codexBinaryPath, DEFAULT_SETTINGS.codexBinaryPath, validDesktopString),
    codexWorkspace: pick(source.codexWorkspace, fallback.codexWorkspace, DEFAULT_SETTINGS.codexWorkspace, validDesktopString),
    codexManagedRoot: pick(source.codexManagedRoot, fallback.codexManagedRoot, DEFAULT_SETTINGS.codexManagedRoot, validDesktopString),
    wakeWordEnabled: pick(
      source.wakeWordEnabled,
      fallback.wakeWordEnabled, false, validBoolean,
    ),
    autoHideSeconds: pick(
      source.autoHideSeconds,
      fallback.autoHideSeconds, 60,
      value => Number.isInteger(value) && (value === 0 || value >= 30 && value <= 3600) ? value : null,
    ),
    startListeningOnLaunch: pick(source.startListeningOnLaunch, fallback.startListeningOnLaunch, DEFAULT_SETTINGS.startListeningOnLaunch, validBoolean),
    pipelineMode: pick(source.pipelineMode, fallback.pipelineMode, DEFAULT_SETTINGS.pipelineMode, validPipelineMode),
    ...Object.fromEntries(Object.values(NATIVE_VOICE_PROVIDERS).map(({endpoint,defaultUrl})=>[endpoint,pick(source[endpoint],fallback[endpoint],defaultUrl,validNativeRealtimeUrl)])),
    integratedProvider: pick(source.integratedProvider, fallback.integratedProvider, DEFAULT_SETTINGS.integratedProvider, validIntegratedProvider),
    integratedModel: pick(sourceVoiceKept ? source.integratedModel : undefined, sameProvider ? fallback.integratedModel : undefined, selectedDefaults?.[0] ?? DEFAULT_SETTINGS.integratedModel, validModelOrVoice),
    integratedVoice: pick(sourceVoiceKept ? source.integratedVoice : undefined, sameProvider ? fallback.integratedVoice : undefined, selectedDefaults?.[1] ?? DEFAULT_SETTINGS.integratedVoice, validModelOrVoice),
    cascadedEndpointingProvider: pick(source.cascadedEndpointingProvider, fallback.cascadedEndpointingProvider, DEFAULT_SETTINGS.cascadedEndpointingProvider, validCascadedEndpointingProvider),
    geminiAsrModel: pick(source.geminiAsrModel, fallback.geminiAsrModel, DEFAULT_SETTINGS.geminiAsrModel, validModelOrVoice),
    geminiTtsModel: pick(source.geminiTtsModel, fallback.geminiTtsModel, DEFAULT_SETTINGS.geminiTtsModel, validModelOrVoice),
    geminiTtsVoice: pick(source.geminiTtsVoice, fallback.geminiTtsVoice, DEFAULT_SETTINGS.geminiTtsVoice, validTtsVoice),
    openaiCompatibleBaseUrl: pick(source.openaiCompatibleBaseUrl, fallback.openaiCompatibleBaseUrl, DEFAULT_SETTINGS.openaiCompatibleBaseUrl, validCompatibleUrl),
    openaiCompatibleProtocol: pick(source.openaiCompatibleProtocol, fallback.openaiCompatibleProtocol, DEFAULT_SETTINGS.openaiCompatibleProtocol, value => ['chat-completions','responses'].includes(value) ? value : null),
    compatibleAsrBaseUrl: pick(source.compatibleAsrBaseUrl, fallback.compatibleAsrBaseUrl, DEFAULT_SETTINGS.compatibleAsrBaseUrl, validCompatibleUrl),
    compatibleAsrModel: pick(source.compatibleAsrModel, fallback.compatibleAsrModel, DEFAULT_SETTINGS.compatibleAsrModel, validCompatibleModel),
    compatibleTtsBaseUrl: pick(source.compatibleTtsBaseUrl, fallback.compatibleTtsBaseUrl, DEFAULT_SETTINGS.compatibleTtsBaseUrl, validCompatibleUrl),
    compatibleTtsModel: pick(source.compatibleTtsModel, fallback.compatibleTtsModel, DEFAULT_SETTINGS.compatibleTtsModel, validCompatibleModel),
    compatibleTtsVoice: pick(source.compatibleTtsVoice, fallback.compatibleTtsVoice, DEFAULT_SETTINGS.compatibleTtsVoice, validTtsVoice),
    compatibleAsrOmitResponseFormat: pick(source.compatibleAsrOmitResponseFormat, fallback.compatibleAsrOmitResponseFormat, false, value => typeof value === 'boolean' ? value : null),
    compatibleTtsSendSampleRate: pick(source.compatibleTtsSendSampleRate, fallback.compatibleTtsSendSampleRate, DEFAULT_SETTINGS.compatibleTtsSendSampleRate, value => typeof value === 'boolean' ? value : null),
    selfHostedAsrUrl: pick(source.selfHostedAsrUrl, fallback.selfHostedAsrUrl, '', value => validSelfHostedUrl(value, 'asr')),
    selfHostedLlmBaseUrl: pick(source.selfHostedLlmBaseUrl, fallback.selfHostedLlmBaseUrl, '', value => validSelfHostedUrl(value, 'llm')),
    selfHostedTtsUrl: pick(source.selfHostedTtsUrl, fallback.selfHostedTtsUrl, '', value => validSelfHostedUrl(value, 'tts')),
    cascadedAsrProvider: pick(source.cascadedAsrProvider, fallback.cascadedAsrProvider, DEFAULT_SETTINGS.cascadedAsrProvider, validCascadedAsrProvider),
    voiceprintEnabled: pick(source.voiceprintEnabled, fallback.voiceprintEnabled, false, validBoolean),
    voiceprintId: pick(source.voiceprintId, fallback.voiceprintId, '', value => typeof value === 'string' && (value === '' || /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value)) ? value : null),
    voiceprintName: pick(source.voiceprintName, fallback.voiceprintName, '', value => typeof value === 'string' && value.length <= 128 && !CONTROL_CHARACTERS.test(value) && !/^\d+$/.test(value) ? value : null),
    voiceprintUploadUrl: pick(source.voiceprintUploadUrl, fallback.voiceprintUploadUrl, '', validUploadUrl),
    cascadedLlmProvider: pick(source.cascadedLlmProvider, fallback.cascadedLlmProvider, DEFAULT_SETTINGS.cascadedLlmProvider, validCascadedLlmProvider),
    cascadedLlmModels: normalizeCascadedLlmModels(
      source.cascadedLlmModels,
      fallback.cascadedLlmModels,
    ),
    cascadedTtsProvider: pick(source.cascadedTtsProvider, fallback.cascadedTtsProvider, DEFAULT_SETTINGS.cascadedTtsProvider, validCascadedTtsProvider),
    cascadedTtsVoice: pick(source.cascadedTtsVoice, fallback.cascadedTtsVoice, DEFAULT_SETTINGS.cascadedTtsVoice, validTtsVoice),
    codexApprovalMode: pick(acceptsV4Fields ? source.codexApprovalMode : undefined, acceptsV4Fields ? fallback.codexApprovalMode : undefined, DEFAULT_SETTINGS.codexApprovalMode, validCodexApprovalMode),
    localToolApproval: pick(source.localToolApproval,fallback.localToolApproval,DEFAULT_SETTINGS.localToolApproval,enumValidator(new Set(['ask','never']))),
    systemNotifications: pick(source.systemNotifications, fallback.systemNotifications, DEFAULT_SETTINGS.systemNotifications, validBoolean),
    backgroundHandoff: pick(source.backgroundHandoff, fallback.backgroundHandoff, DEFAULT_SETTINGS.backgroundHandoff, validBoolean),
    clarificationDepth: pick(acceptsV4Fields ? source.clarificationDepth : undefined, acceptsV4Fields ? fallback.clarificationDepth : undefined, DEFAULT_SETTINGS.clarificationDepth, validClarificationDepth),
    generatePlan: pick(source.generatePlan, fallback.generatePlan, DEFAULT_SETTINGS.generatePlan, validBoolean),
    buildReasoning: pick(source.buildReasoning, fallback.buildReasoning, DEFAULT_SETTINGS.buildReasoning, validBoolean),
    profileParticipantMessages: pick(source.profileParticipantMessages, fallback.profileParticipantMessages, DEFAULT_SETTINGS.profileParticipantMessages, validBoolean),
    planReadback: pick(acceptsV4Fields ? source.planReadback : undefined, acceptsV4Fields ? fallback.planReadback : undefined, DEFAULT_SETTINGS.planReadback, validPlanReadback),
    progressBubbles: pick(acceptsV4Fields ? source.progressBubbles : undefined, acceptsV4Fields ? fallback.progressBubbles : undefined, DEFAULT_SETTINGS.progressBubbles, validProgressBubbles),
    monitorCameraDeviceId: pick(source.monitorCameraDeviceId, fallback.monitorCameraDeviceId, DEFAULT_SETTINGS.monitorCameraDeviceId, value => typeof value === 'string' && value.length <= 256 && !/[\x00-\x1f]/u.test(value) ? value : null),
    watchModel: pick(source.watchModel, fallback.watchModel, DEFAULT_SETTINGS.watchModel, validModelOrVoice),
    embeddingProvider: pick(acceptsV4Fields ? source.embeddingProvider : undefined, acceptsV4Fields ? fallback.embeddingProvider : undefined, DEFAULT_SETTINGS.embeddingProvider, validEmbeddingProvider),
    embeddingModel: pick(acceptsV4Fields ? source.embeddingModel : undefined, acceptsV4Fields ? fallback.embeddingModel : undefined, DEFAULT_SETTINGS.embeddingModel, validDesktopString),
    capabilitiesConfigPath: pick(acceptsV4Fields ? source.capabilitiesConfigPath : undefined, acceptsV4Fields ? fallback.capabilitiesConfigPath : undefined, DEFAULT_SETTINGS.capabilitiesConfigPath, validDesktopString),
    memoryPrerecallEnabled: pick(source.memoryPrerecallEnabled, fallback.memoryPrerecallEnabled, DEFAULT_SETTINGS.memoryPrerecallEnabled, validBoolean),
    knowledgePath: pick(acceptsV4Fields ? source.knowledgePath : undefined, acceptsV4Fields ? fallback.knowledgePath : undefined, DEFAULT_SETTINGS.knowledgePath, validDesktopString),
    secrets: normalizeSecrets(source.secrets),
  }
}

export function startupPresentation(settings, argv = []) {
  const normalized = normalizeSettings(settings)
  if (argv.includes('--workbench')) return 'workbench'
  return normalized.startupView === 'last' ? normalized.lastPresentation : normalized.startupView
}

export function backendSettings(settings) {
  const {skinId, importedSkins, companionForm, startupView, lastPresentation, workbenchMaximized, palette, wakeWordEnabled, autoHideSeconds, codingProgressNarration, codingBackend, localToolApproval, systemNotifications, backgroundHandoff, ...backend} = normalizeSettings(settings)
  return backend
}

// The renderer's whole view of the settings: no secrets object, not even an
// empty one, so no future edit can widen it by accident.
export function publicSettings(settings) {
  const normalized = normalizeSettings(settings)
  return {
    version: normalized.version,
    modelRoutes: {...normalized.modelRoutes},
    modelService: normalized.modelService,
    localModels: {...normalized.localModels, stages: {...normalized.localModels.stages}},
    language: normalized.language,
    startupView: normalized.startupView,
    palette: normalized.palette,
    skinId: normalized.skinId,
    importedSkins: normalized.importedSkins,
    companionForm: normalized.companionForm,
    proactivity: normalized.proactivity,
    codingProgressNarration: normalized.codingProgressNarration,
    codingBackend: normalized.codingBackend,
    codingBackendPaths: normalized.codingBackendPaths,
    codexHeartbeatSeconds: normalized.codexHeartbeatSeconds,
    codexBinaryMode: normalized.codexBinaryMode,
    codexBinaryPath: normalized.codexBinaryPath,
    codexWorkspace: normalized.codexWorkspace,
    codexManagedRoot: normalized.codexManagedRoot,
    startListeningOnLaunch: normalized.startListeningOnLaunch,
    wakeWordEnabled: normalized.wakeWordEnabled,
    autoHideSeconds: normalized.autoHideSeconds,
    pipelineMode: normalized.pipelineMode,
    integratedProvider: normalized.integratedProvider,
    ...Object.fromEntries(Object.values(NATIVE_VOICE_PROVIDERS).map(({endpoint})=>[endpoint,normalized[endpoint]])),
    integratedModel: normalized.integratedModel,
    integratedVoice: normalized.integratedVoice,
    cascadedEndpointingProvider: normalized.cascadedEndpointingProvider,
    geminiAsrModel: normalized.geminiAsrModel,
    geminiTtsModel: normalized.geminiTtsModel,
    geminiTtsVoice: normalized.geminiTtsVoice,
    ...Object.fromEntries(COMPATIBLE_FIELDS.map(key => [key, normalized[key]])),
    selfHostedAsrUrl: normalized.selfHostedAsrUrl,
    selfHostedLlmBaseUrl: normalized.selfHostedLlmBaseUrl,
    selfHostedTtsUrl: normalized.selfHostedTtsUrl,
    cascadedAsrProvider: normalized.cascadedAsrProvider,
    voiceprintEnabled: normalized.voiceprintEnabled,
    voiceprintId: normalized.voiceprintId,
    voiceprintName: normalized.voiceprintName,
    voiceprintUploadUrl: normalized.voiceprintUploadUrl,
    cascadedLlmProvider: normalized.cascadedLlmProvider,
    cascadedLlmModels: { ...normalized.cascadedLlmModels },
    cascadedTtsProvider: normalized.cascadedTtsProvider,
    cascadedTtsVoice: normalized.cascadedTtsVoice,
    codexApprovalMode: normalized.codexApprovalMode,
    localToolApproval: normalized.localToolApproval,
    systemNotifications: normalized.systemNotifications,
    backgroundHandoff: normalized.backgroundHandoff,
    clarificationDepth: normalized.clarificationDepth,
    planReadback: normalized.planReadback,
    githubAuth: normalized.githubAuth,
    generatePlan: normalized.generatePlan,
    buildReasoning: normalized.buildReasoning,
    profileParticipantMessages: normalized.profileParticipantMessages,
    progressBubbles: normalized.progressBubbles,
    monitorCameraDeviceId: normalized.monitorCameraDeviceId,
    watchModel: normalized.watchModel,
    embeddingProvider: normalized.embeddingProvider,
    embeddingModel: normalized.embeddingModel,
    capabilitiesConfigPath: normalized.capabilitiesConfigPath,
    knowledgePath: normalized.knowledgePath,
    memoryPrerecallEnabled: normalized.memoryPrerecallEnabled,
  }
}

export function orbSettings(settings) {
  const normalized = normalizeSettings(settings)
  return Object.freeze({
    progressBubbles: normalized.progressBubbles,
    codingProgressNarration: normalized.codingProgressNarration,
    language: normalized.language,
    palette: normalized.palette,
    skinId: normalized.skinId,
    importedSkins: normalized.importedSkins,
    companionForm: normalized.companionForm,
    startListeningOnLaunch: normalized.startListeningOnLaunch,
    wakeWordEnabled: normalized.wakeWordEnabled,
    autoHideSeconds: normalized.autoHideSeconds,
  })
}

export function secretsPresent(settings) {
  const { secrets } = normalizeSettings(settings)
  const present = {}
  for (const key of SECRET_KEYS) present[key] = Boolean(secrets[key]) && secrets[key].enc !== 'cleared'
  return present
}

// The only Electron-aware factory in the module, and it is never called by the
// tests with a real safeStorage: everything below takes the codec as an
// argument, and `platform` is a parameter so the linux branch is exercised from
// any host.
export function createSafeStorageCodec(safeStorage, platform = process.platform) {
  return {
    available: () => {
      try {
        if (safeStorage.isEncryptionAvailable() !== true) return false
        if (platform !== 'linux') return true
        // Linux only: with no keyring on the session bus Electron falls back to
        // the `basic_text` backend, which "encrypts" with a hardcoded password
        // — anyone with the file can read the key, so it is not protection and
        // must not silence the panel's plaintext warning. An Electron too old
        // to name its backend cannot prove otherwise, so it counts the same
        // way: unprotected.
        if (typeof safeStorage.getSelectedStorageBackend !== 'function') return false
        return safeStorage.getSelectedStorageBackend() !== 'basic_text'
      } catch {
        return false
      }
    },
    encrypt: plaintext => safeStorage.encryptString(plaintext),
    decrypt: ciphertext => safeStorage.decryptString(Buffer.from(ciphertext)),
  }
}

// Shared with the spawn-time injection guard in main.mjs: Node refuses a C0
// control character (NUL above all) in a child process's environment value, so
// a secret carrying one would fail the very launch that needs it — and the app
// would quit before the panel could clear the offending key. Such a value is
// refused at the door instead of stored.
export function secretValueIsSafe(value) {
  return typeof value === 'string' && !CONTROL_CHARACTERS.test(value)
}

// Whether the file is plaintext-equivalent *as stored*, which is not the same
// question as whether a keyring is available right now: an entry written before
// the keyring appeared stays readable by anyone until some later save re-seals
// it, and the panel must keep saying so until then.
export function hasPlaintextSecret(settings) {
  const { secrets } = normalizeSettings(settings)
  return SECRET_KEYS.some(key => secrets[key]?.enc === 'none')
}

function sealSecret(plaintext, codec) {
  if (codec && codec.available()) {
    return { enc: 'safeStorage', data: Buffer.from(codec.encrypt(plaintext)).toString('base64') }
  }
  // No keyring (Linux without one): the value is still stored, but the panel is
  // told so it can say out loud that this file is now plaintext-equivalent.
  return { enc: 'none', data: Buffer.from(plaintext, 'utf8').toString('base64') }
}

// Plaintext lives only inside this call: `updates` values are consumed into the
// sealed form and never retained. `rejected` collects the key *names* (never
// values) of any field this call refused, so the caller — and eventually the
// panel — can say which paste failed instead of the save looking silently
// successful while that one field quietly kept its old value.
function updatedSecrets(stored, updates, codec) {
  const secrets = { ...stored }
  const rejected = []
  if (!isRecord(updates)) return { secrets, rejected }
  for (const key of SECRET_KEYS) {
    const value = updates[key]
    if (!Object.hasOwn(updates, key)) continue
    if (typeof value !== 'string' || [...value].length > MAX_SECRET_LENGTH) {
      rejected.push(key)
      continue
    }
    if (value === '') {
      if (isClearableSecret(key)) secrets[key] = {enc:'cleared',data:''}
      else delete secrets[key]
      continue
    }
    // Per field, like every other validator here: an unusable key is refused on
    // its own and the rest of the patch still lands.
    if (!secretValueIsSafe(value)) {
      rejected.push(key)
      continue
    }
    const sealed = validSecretEntry(sealSecret(value, codec))
    if (sealed === null) {
      rejected.push(key)
      continue
    }
    secrets[key] = sealed
  }
  return { secrets, rejected }
}

// Opportunistic migration, run on every update so it costs nothing extra and
// lands atomically with that save: a machine that has since grown a keyring
// stops carrying entries the old one wrote in the clear. Each key stands alone
// — a re-seal that throws leaves that entry exactly as it was, because a lost
// key is worse than a plaintext one.
function resealPlaintext(secrets, codec) {
  if (!codec || !codec.available()) return secrets
  const migrated = { ...secrets }
  for (const key of SECRET_KEYS) {
    const entry = migrated[key]
    if (!entry || entry.enc !== 'none') continue
    try {
      const sealed = validSecretEntry(
        sealSecret(Buffer.from(entry.data, 'base64').toString('utf8'), codec),
      )
      if (sealed !== null) migrated[key] = sealed
    } catch {
      // Keep what is stored: the next save tries again.
    }
  }
  return migrated
}

// `patch` is renderer-shaped: non-secret fields plus optional *plaintext*
// secrets. Anything it fails to justify keeps the stored value. `rejectedSecrets`
// rides on the returned object as an extra, additive field — never persisted,
// since `saveSettings` normalizes before writing and the schema doesn't carry
// it — naming (by key only) which secret fields in *this* patch were refused,
// so a caller can tell "silently kept the old value" apart from "saved".
export function applySettingsUpdate(current, patch, codec) {
  const stored = normalizeSettings(current)
  const source = isRecord(patch) ? patch : {}
  const next = normalizeSettings({...source, version: stored.version}, stored)
  // Profiles are main-owned history: a renderer patch can add the current paths but never rewrite old ones.
  next.codingBackendProfiles = codingProfileRegistry({...next, codingBackendProfiles: stored.codingBackendProfiles}).profiles
  const previousSecrets = {...stored.secrets}
  for (const {endpoint, secret, stage} of SELF_HOSTED_STAGES) {
    if (Object.hasOwn(source, endpoint) && validSelfHostedUrl(source[endpoint], stage) === null) throw Object.assign(new Error('invalid_self_hosted_url'), {code: 'invalid_settings_commit', problems: ['invalid_self_hosted_url']})
    if (endpointOrigin(stored[endpoint]) !== endpointOrigin(next[endpoint])) previousSecrets[secret] = {enc: 'cleared', data: ''}
  }
  for (const {endpoint, secret} of COMPATIBLE_STAGES) {
    if (Object.hasOwn(source, endpoint) && validCompatibleUrl(source[endpoint]) === null) throw Object.assign(new Error('invalid_compatible_url'), {code: 'invalid_settings_commit', problems: ['invalid_compatible_url']})
    if (stored[endpoint] !== next[endpoint]) previousSecrets[secret] = {enc:'cleared', data:''}
  }
  for (const {endpoint,secret} of Object.values(NATIVE_VOICE_PROVIDERS)) {
    if (Object.hasOwn(source,endpoint) && validNativeRealtimeUrl(source[endpoint]) === null) throw Object.assign(new Error('invalid_native_realtime_url'),{code:'invalid_settings_commit',problems:['invalid_native_realtime_url']})
    if(stored[endpoint] !== next[endpoint]) previousSecrets[secret]={enc:'cleared',data:''}
  }
  // Bind explicit new credentials to the new origin; never retain the old token.
  const {secrets, rejected} = updatedSecrets(previousSecrets, source.secrets, codec)
  next.secrets = resealPlaintext(secrets, codec)
  next.rejectedSecrets = rejected
  return next
}

// One queue for every settings write, so two patches that overlap in time merge
// in order instead of racing: each one is computed against the state the one
// before it committed, rather than against the snapshot it started from. Disk
// stays the commit point — a failed write rejects to its own caller, commits
// nothing, and leaves the queue usable for whatever is behind it.
export function createSettingsWriter({ getCurrent, commit, save, codec }) {
  let queue = Promise.resolve()
  return (patch, prepare, {preserveSecrets = false} = {}) => {
    const write = queue.then(async () => {
      // Window-state persistence must not prompt for or migrate credentials.
      const next = applySettingsUpdate(getCurrent(), preserveSecrets ? {...patch, secrets: undefined} : patch, preserveSecrets ? undefined : codec)
      const prepared = await prepare?.(next)
      try {
        await save(next)
      } catch (error) {
        await prepared?.rollback?.()
        throw error
      }
      commit(next)
      return next
    })
    // The chain itself must never carry a rejection forward, or one failed save
    // would poison every write after it.
    queue = write.then(() => {}, () => {})
    return write
  }
}

// Main-process only, and deliberately not wired to any IPC handler: this is
// what a later task hands to the backend spawn, never to a renderer.
export function readSecret(settings, key, codec) {
  if (!SECRET_KEY_SET.has(key)) return null
  const entry = normalizeSettings(settings).secrets[key]
  if (!entry) return null
  if (entry.enc === 'cleared') return ''
  const raw = Buffer.from(entry.data, 'base64')
  if (entry.enc === 'none') return raw.toString('utf8')
  try {
    return codec.decrypt(raw)
  } catch {
    // A key sealed by another OS user, another machine, or a reset keychain:
    // treat it as absent so the caller re-prompts instead of crashing.
    return null
  }
}

/** Speech recognition set up on first launch, and recommended in Settings: Doubao hears Chinese
 *  best, Gemini English. A saved choice always stands. */
export function recommendedAsrProvider(language) {
  return language === 'en' ? 'gemini' : 'volcengine'
}

/** `initialize` pins a first-launch language choice to disk; pass false where the settings file
 *  must stay untouched, such as the recovery-failed path that still offers the previous file. */
export async function loadSettings(file, systemLanguages, {initialize = true} = {}) {
  let raw
  let readable = true
  try {
    raw = JSON.parse(await readFile(file, 'utf8'))
  } catch (error) {
    readable = error?.code === 'ENOENT'
    raw = undefined
  }
  const systemLanguage = systemLanguages ? preferredLanguage(systemLanguages) : DEFAULT_SETTINGS.language
  const language = ['zh-CN', 'en'].includes(raw?.language) ? raw.language : systemLanguage
  const settings = normalizeSettings(raw, {...DEFAULT_SETTINGS, language: systemLanguage, cascadedAsrProvider: recommendedAsrProvider(language)})
  if (initialize && systemLanguages && readable && !['zh-CN', 'en'].includes(raw?.language)) await saveSettings(file, settings)
  return settings
}

export async function saveSettings(file, settings) {
  const normalized = normalizeSettings(settings)
  await saveJson(file, normalized)
  return normalized
}

async function saveJson(file, value) {
  await replaceFile(file, JSON.stringify(value))
}

async function replaceFile(file, bytes) {
  // Same-directory tmp + rename keeps a crash from truncating the live file;
  // the random suffix keeps two writers from colliding on one tmp name.
  const temporary = `${file}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`
  try {
    await writeFile(temporary, bytes, { encoding: 'utf8', mode: 0o600 })
    await rename(temporary, file)
  } finally {
    await unlink(temporary).catch(() => {})
  }
}

// Persist the sealed pre-transaction settings before either live file changes.
// A crash leaves this record pending; startup restores it before spawning.
export async function saveSettingsRecovery(file, settings, capability = null) {
  await saveJson(`${file}.recovery`, {version: 1, settings: normalizeSettings(settings), capability})
}

export async function restoreSettingsRecovery(file) {
  let recovery
  try { recovery = JSON.parse(await readFile(`${file}.recovery`, 'utf8')) }
  catch (error) { if (error.code === 'ENOENT') return null; throw error }
  if (recovery?.version !== 1 || !isRecord(recovery.settings)) throw new Error('invalid settings recovery')
  const settings = normalizeSettings(recovery.settings)
  const capability = recovery.capability
  if (capability !== null) {
    if (!isRecord(capability) || typeof capability.path !== 'string' || !isAbsolute(capability.path)
      || [resolve(file), resolve(`${file}.recovery`)].includes(resolve(capability.path))
      || typeof capability.written !== 'string' || !BASE64.test(capability.written)
      || (capability.previous !== null && (typeof capability.previous !== 'string'
        || (capability.previous !== '' && !BASE64.test(capability.previous))))) throw new Error('invalid capability recovery')
    await restoreCapabilitySnapshot(capability)
  }
  await saveSettings(file, settings)
  // Keep the record until restored settings have activated successfully.
  return settings
}

export async function clearSettingsRecovery(file) {
  await unlink(`${file}.recovery`).catch(error => { if (error.code !== 'ENOENT') throw error })
}

// Accept only the transaction's bytes or the already-restored snapshot. A later
// external edit belongs to its writer, including a file created after rollback.
// ponytail: an external writer can race read/rename; shared CLI locking is needed for cross-process serialization.
export async function restoreCapabilitySnapshot({path, previous, written}) {
  let current = null
  try { current = (await readFile(path)).toString('base64') }
  catch (error) { if (error.code !== 'ENOENT') throw error }
  if (current === previous) return
  if (current !== written) throw Object.assign(new Error('capability changed during settings recovery'), {code: 'settings_recovery_conflict'})
  if (previous === null) await unlink(path)
  else await replaceFile(path, Buffer.from(previous, 'base64'))
}
