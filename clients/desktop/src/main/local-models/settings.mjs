// Pure: shared by settings-store normalization, the backend launch and the settings panel tests.
import {findModel, loadDesktopCatalog} from './catalog.mjs'

export const MODEL_SERVICES = Object.freeze(['cloud', 'local'])
/**
 * Work that can run on the local LLM, in delivery order. `task` is the conversation agent that plans and
 * calls tools; `support` covers intake, verification, summaries and compression. Mobile-use and the
 * cascaded voice stages join this list as their local engines land.
 */
export const LOCAL_LLM_STAGES = Object.freeze(['task', 'support'])
const STAGE_SOURCES = Object.freeze(['local', 'cloud'])

export const DEFAULT_LOCAL_MODELS = Object.freeze({
  llm: '',
  asr: '',
  tts: '',
  stages: Object.freeze({task: 'local', support: 'local'}),
})

function record(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

function modelFor(stage, value, fallback, catalog) {
  for (const candidate of [value, fallback]) {
    if (candidate === '') return ''
    if (typeof candidate === 'string' && findModel(catalog, candidate)?.stage === stage) return candidate
  }
  return ''
}

export function normalizeModelService(value, fallback) {
  return MODEL_SERVICES.includes(value) ? value : MODEL_SERVICES.includes(fallback) ? fallback : 'cloud'
}

export function normalizeLocalModels(raw, base = DEFAULT_LOCAL_MODELS, catalog = loadDesktopCatalog()) {
  const source = record(raw) ? raw : {}
  const fallback = record(base) ? base : DEFAULT_LOCAL_MODELS
  const stages = {}
  for (const stage of LOCAL_LLM_STAGES) {
    const value = source.stages?.[stage]
    stages[stage] = STAGE_SOURCES.includes(value) ? value
      : STAGE_SOURCES.includes(fallback.stages?.[stage]) ? fallback.stages[stage] : DEFAULT_LOCAL_MODELS.stages[stage]
  }
  return Object.freeze({
    llm: modelFor('llm', source.llm, fallback.llm, catalog),
    asr: modelFor('asr', source.asr, fallback.asr, catalog),
    tts: modelFor('tts', source.tts, fallback.tts, catalog),
    stages: Object.freeze(stages),
  })
}

/** Whether the local LLM sidecar is needed for this configuration. */
export function localLlmRequired(settings) {
  return settings?.modelService === 'local' && Boolean(settings.localModels?.llm)
    && LOCAL_LLM_STAGES.some(stage => settings.localModels.stages?.[stage] === 'local')
}

function localStages(settings) {
  if (settings?.modelService !== 'local') return []
  const local = settings.localModels ?? DEFAULT_LOCAL_MODELS
  return LOCAL_LLM_STAGES.filter(stage => local.stages?.[stage] === 'local')
}

const STAGE_LANES = Object.freeze({task: ['conversationText'], support: ['support', 'fast', 'compressor', 'voice']})

/**
 * The routes the runtime will read. A Host Space normally owns them in its own document (`hostRoutes`,
 * read by the caller); null means they could not be read, which the runtime reports itself.
 */
function baseRoutes(env, hostRoutes) {
  if (env.NOVA_SPACE_HOST_CONFIG && !env.MODEL_ROUTES?.trim()) return hostRoutes === null ? null : {...hostRoutes ?? {}}
  if (!env.MODEL_ROUTES?.trim()) return {}
  try { const routes = JSON.parse(env.MODEL_ROUTES); return record(routes) ? routes : null } catch { return null }
}

/**
 * Lanes without an explicit route follow the conversation provider. Before the conversation moves to the
 * local engine, this reads from the runtime what they use now (`implicitModelRoutes`), so the cloud stages
 * stay where the user configured them. Undefined when the conversation stays in the cloud, or when the
 * configuration does not load, which the runtime then reports itself.
 */
export async function implicitRoutes(env, settings, {hostRoutes, loadRuntime}) {
  if (!localStages(settings).includes('task')) return undefined
  const routes = baseRoutes(env, hostRoutes)
  if (routes === null) return undefined
  try {
    const runtime = await loadRuntime()
    return runtime.implicitModelRoutes(runtime.loadSettings({...env, MODEL_ROUTES: JSON.stringify(routes)}, true))
  } catch { return undefined }
}

const explicitRoutes = routes => Object.fromEntries(Object.entries(routes ?? {}).filter(([, route]) => route))

/**
 * Lanes that stay on a remote self-hosted deployment while others move to the local engine. Both would
 * share the single SELF_HOSTED_LLM_* connection, so the configuration cannot be honoured. A lane whose
 * remote address is not filled in counts too: it would otherwise start using the local engine.
 */
export function localModelConflict(env, settings, {hostRoutes, implicit} = {}) {
  const stages = localStages(settings)
  if (stages.length === 0) return null
  const routes = {...implicit, ...explicitRoutes(baseRoutes(env, hostRoutes))}
  const localLanes = new Set(stages.flatMap(stage => STAGE_LANES[stage]))
  const lanes = Object.entries(routes)
    .filter(([lane, route]) => !localLanes.has(lane) && route?.provider === 'self-hosted').map(([lane]) => lane)
  if (!localLanes.has('conversationText') && !lanes.includes('conversationText')
    && (routes.conversationText?.provider ?? env.CASCADE_LLM_PROVIDER) === 'self-hosted') lanes.push('conversationText')
  return lanes.length > 0 ? {code: 'self_hosted_conflict', lanes} : null
}

/**
 * Points the selected lanes at the local llama-server through the runtime's existing self-hosted
 * provider. A missing endpoint (model not installed, engine failed, conflicting self-hosted lanes) still
 * selects self-hosted with an empty address, so the runtime reports a configuration error instead of
 * silently using a provider the user switched away from. In a Host Space the merged routes are passed
 * explicitly, which keeps the Space's route editor read-only while local models are on.
 */
export function applyLocalModelEnvironment(env, settings, endpoint, {hostRoutes, implicit} = {}) {
  const stages = localStages(settings)
  // The local tool set follows the conversation model, whatever the support lanes use.
  if (stages.includes('task')) env.CONVERSATION_TOOL_PROFILE = 'local'
  else delete env.CONVERSATION_TOOL_PROFILE
  delete env.LOCAL_ENGINE_BASE_URL
  if (stages.length === 0) return env
  const model = settings.localModels?.llm || 'local-model-missing'
  const routes = baseRoutes(env, hostRoutes)
  env.SELF_HOSTED_LLM_BASE_URL = endpoint?.baseUrl ?? ''
  env.SELF_HOSTED_LLM_API_KEY = endpoint?.apiKey ?? ''
  if (!endpoint?.apiKey) delete env.SELF_HOSTED_LLM_API_KEY
  if (endpoint) env.LOCAL_ENGINE_BASE_URL = endpoint.baseUrl
  const route = {provider: 'self-hosted', model}
  if (stages.includes('task')) {
    env.CASCADE_LLM_PROVIDER = 'self-hosted'
    env.CASCADE_LLM_MODEL = model
  }
  if (routes === null) return env
  const pinned = {...routes}
  for (const [lane, implicitRoute] of Object.entries(implicit ?? {})) pinned[lane] ||= implicitRoute
  // A watch lane that could not be pinned follows the conversation, so it must not keep a cloud model's name.
  if (implicit && !pinned.watch) delete env.WATCH_MODEL
  for (const stage of stages) for (const lane of STAGE_LANES[stage]) pinned[lane] = route
  env.MODEL_ROUTES = JSON.stringify(pinned)
  return env
}

/**
 * Applies the local-model settings to a launch environment. `engine({blocked})` returns the endpoint to
 * use, or null when there is none.
 */
export async function configureLocalEnvironment(env, settings, {hostRoutes, loadRuntime, engine}) {
  const implicit = await implicitRoutes(env, settings, {hostRoutes, loadRuntime})
  const conflict = localModelConflict(env, settings, {hostRoutes, implicit})
  const endpoint = await engine({blocked: conflict?.code})
  return applyLocalModelEnvironment(env, settings, endpoint, {hostRoutes, implicit})
}

/** Whether conversations are meant to run on the local engine. */
export function conversationIsLocal(settings) {
  return localStages(settings).includes('task')
}
