import assert from 'node:assert/strict'
import {test} from 'node:test'

import {requireSelectedCascadedLlmConfig} from '../src/config/cascaded-realtime-config.js'
import {cascadedAuxiliaryModels, implicitModelRoutes, loadSettings, resolveMemoryExtractionConnection, resolveModelRoute, resolveSelectedModelConnection, resolveWatchModelConnection, type Settings} from '../src/config/config.js'

const KEYS = {DASHSCOPE_API_KEY: 'qwen-key', DEEPSEEK_API_KEY: 'deepseek-key', OPENAI_API_KEY: 'openai-key', GEMINI_API_KEY: 'gemini-key', ARK_API_KEY: 'ark-key',
  OPENAI_COMPATIBLE_API_KEY: 'compatible-key', OPENAI_COMPATIBLE_BASE_URL: 'https://gateway.example.com/v1'}
const LOCAL = {provider: 'self-hosted', model: 'qwen3.5-4b'}

/** What each auxiliary lane really reaches, the way assembly resolves it. */
function lanes(settings: Settings) {
  const selected = resolveSelectedModelConnection(settings)
  const models = {support_model: settings.support_model, compressor_model: settings.compressor_model, watch_model: settings.watch_model}
  // The desktop always builds the text graph, whatever the voice pipeline is.
  const llm = requireSelectedCascadedLlmConfig(settings)
  Object.assign(models, cascadedAuxiliaryModels(settings, llm.provider, llm.config.model))
  const reach = (connection: {provider: string; baseUrl: string; apiKey: string} | null, model: string) => ({provider: connection?.provider, baseUrl: connection?.baseUrl, apiKey: connection?.apiKey, model})
  const support = resolveModelRoute(settings, 'support'), compressor = resolveModelRoute(settings, 'compressor')
  const extraction = resolveMemoryExtractionConnection(settings)
  return {
    support: reach(support ?? selected, support?.model ?? models.support_model),
    compressor: reach(compressor ?? support ?? selected, compressor?.model ?? models.compressor_model),
    fast: {baseUrl: extraction.baseUrl, apiKey: extraction.apiKey, model: extraction.model},
    // A model no provider claims by name is sent to the conversation's endpoint.
    watch: {...resolveWatchModelConnection({...settings, watch_model: models.watch_model}) ?? {baseUrl: llm.config.baseUrl, apiKey: llm.config.apiKey}, model: models.watch_model},
  }
}

test('moving only the conversation to the local engine leaves every other lane where it was', () => {
  const pipelines = [{PIPELINE_MODE: 'integrated', INTEGRATED_PROVIDER: 'qwen'}, {PIPELINE_MODE: 'cascaded'}]
  const providers = [['qwen', 'qwen3.8-flash'], ['deepseek', 'deepseek-flash'], ['openai', 'gpt-6-luna'], ['gemini', 'gemini-3.8-flash'], ['ark', 'doubao-seed-2-0-pro-260215'], ['openai-compatible', 'gateway-model']] as const
  const routings = [undefined, {support: {provider: 'deepseek', model: 'deepseek-flash'}}, {conversationText: {provider: 'deepseek', model: 'deepseek-flash'}},
    {fast: {provider: 'qwen', model: 'qwen-flash'}, watch: {provider: 'qwen', model: 'qwen3-vl-plus'}}]
  for (const pipeline of pipelines) for (const [provider, model] of providers) for (const routes of routings) {
    const env = {...KEYS, ...pipeline, CASCADE_LLM_PROVIDER: provider, CASCADE_LLM_MODEL: model, ...(routes ? {MODEL_ROUTES: JSON.stringify(routes)} : {})}
    const before = loadSettings(env, true)
    const implicit = implicitModelRoutes(before)
    const after = loadSettings({...env, CASCADE_LLM_PROVIDER: 'self-hosted', CASCADE_LLM_MODEL: LOCAL.model, SELF_HOSTED_LLM_BASE_URL: 'http://127.0.0.1:9/v1',
      MODEL_ROUTES: JSON.stringify({...implicit, ...routes, conversationText: LOCAL})}, true)
    assert.equal(resolveModelRoute(after, 'conversationText')?.provider, 'self-hosted')
    const expected = lanes(before), actual = lanes(after)
    const conversation = (routes as {conversationText?: {provider: string}} | undefined)?.conversationText?.provider ?? provider
    if (!implicit.watch && !(routes as {watch?: object} | undefined)?.watch) {
      assert.ok(['openai', 'gemini'].includes(conversation), 'only providers without a vision adapter cannot be pinned')
      assert.deepEqual(actual.watch, {baseUrl: 'http://127.0.0.1:9/v1', apiKey: '', model: LOCAL.model}, 'it follows the conversation, model name included')
      expected.watch = actual.watch
    }
    assert.deepEqual(actual, expected, JSON.stringify({pipeline, provider, routes}))
  }
})

test('explicitly routed lanes are not repeated and a native voice provider has nothing to pin', () => {
  const routes = {support: {provider: 'qwen', model: 'qwen-flash'}, fast: {provider: 'qwen', model: 'qwen-flash'}, compressor: {provider: 'qwen', model: 'qwen-flash'}, watch: {provider: 'qwen', model: 'qwen3-vl-plus'}}
  const routed = loadSettings({...KEYS, PIPELINE_MODE: 'cascaded', CASCADE_LLM_PROVIDER: 'qwen', MODEL_ROUTES: JSON.stringify(routes)}, true)
  assert.deepEqual(implicitModelRoutes(routed), {})
  const native = loadSettings({PIPELINE_MODE: 'integrated', INTEGRATED_PROVIDER: 'personaplex'})
  assert.deepEqual(implicitModelRoutes(native), {})
})

test('a watch model set by name keeps its provider, and a custom one the conversation endpoint', () => {
  const base = {...KEYS, PIPELINE_MODE: 'cascaded', CASCADE_LLM_PROVIDER: 'openai-compatible', CASCADE_LLM_MODEL: 'gateway-model'}
  assert.deepEqual(implicitModelRoutes(loadSettings({...base, WATCH_MODEL: 'qwen3-vl-plus'}, true)).watch, {provider: 'qwen', model: 'qwen3-vl-plus'})
  assert.deepEqual(implicitModelRoutes(loadSettings({...base, WATCH_MODEL: 'custom-vision'}, true)).watch, {provider: 'openai-compatible', model: 'custom-vision'})
})

test('only the exact address the desktop names is its engine', () => {
  const engine = (env: Record<string, string>) => {
    const selected = requireSelectedCascadedLlmConfig(loadSettings({CASCADE_LLM_PROVIDER: 'self-hosted', CASCADE_LLM_MODEL: LOCAL.model, SELF_HOSTED_LLM_BASE_URL: 'http://127.0.0.1:9/v1', ...env}, true))
    return selected.provider !== 'ark' && selected.config.localEngine === true
  }
  assert.equal(engine({LOCAL_ENGINE_BASE_URL: 'http://127.0.0.1:9/v1'}), true)
  assert.equal(engine({LOCAL_ENGINE_BASE_URL: 'http://127.0.0.1:10/v1', CONVERSATION_TOOL_PROFILE: 'local'}), false, 'another server on this machine')
  assert.equal(engine({}), false)
})
