import assert from 'node:assert/strict'
import {mkdtemp, realpath, rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {test} from 'node:test'

import {buildAssembly, buildModelRouteGateway} from '../src/composition/assembly.js'
import {buildCascadedRealtimeAssembly, buildTextRealtimeAssembly, cascadedProviderRegistries} from '../src/composition/cascaded-realtime-assembly.js'
import {loadSettings, resolveMemoryExtractionConnection, resolveModelRoute, settingsSchema, type Settings} from '../src/config/config.js'
import {VirtualClock} from '../src/core/clock.js'
import {unconfiguredModelGateway, type ModelGateway} from '../src/model/model-gateway.js'
import {ResponsesModelGateway} from '../src/model/responses-model-gateway.js'

const clock = new VirtualClock()
const metrics = {record: () => undefined}

function settings(overrides: Record<string, unknown> = {}): Settings {
  return settingsSchema.parse({
    executors: [],
    tavily_api_key: 'tavily-key',
    ...overrides,
  })
}

interface FetchedCall {
  readonly url: string
  readonly model: string
}

function captureFetch(): {readonly calls: FetchedCall[]; restore(): void} {
  const previous = globalThis.fetch
  const calls: FetchedCall[] = []
  const fetchStub = (input: string | URL | Request, init?: RequestInit): Promise<Response> => {
    const body = JSON.parse(typeof init?.body === 'string' ? init.body : '{}') as {model?: string}
    calls.push({
      url: typeof input === 'string' ? input : input instanceof URL ? input.href : input.url,
      model: body.model ?? '',
    })
    return Promise.resolve(new Response(JSON.stringify({choices: [{message: {content: '{}'}}]}), {status: 200}))
  }
  globalThis.fetch = fetchStub
  return {calls, restore: () => { globalThis.fetch = previous }}
}

test('explicit routes select the support, compressor and watch gateways per lane', async () => {
  const fetchCalls = captureFetch()
  try {
    const assembly = buildAssembly({
      settings: settings({
        model_routes: {
          conversationText: {provider: 'openai', model: 'gpt-6-luna'},
          support: {provider: 'deepseek', model: 'deepseek-chat'},
          compressor: {provider: 'qwen', model: 'qwen-turbo'},
          watch: {provider: 'stepfun', model: 'step-3.7-flash'},
        },
        openai_api_key: 'openai-key',
        deepseek_api_key: 'deepseek-key',
        dashscope_api_key: 'dashkey',
        stepfun_api_key: 'stepfun-key',
      }),
      clock,
      metrics,
    })
    try {
      assert.equal(assembly.settings.support_model, 'deepseek-chat')
      assert.equal(assembly.settings.compressor_model, 'qwen-turbo')
      assert.equal(assembly.settings.watch_model, 'step-3.7-flash')
      assert.equal(assembly.settings.cascade_llm_provider, 'openai')
      assert.equal(assembly.settings.cascade_llm_model, 'gpt-6-luna')
      assert.equal(assembly.gateway, assembly.supportGateway, 'schedule/intake follow the support lane')
      await assembly.supportGateway.complete({model: 'deepseek-chat', system: '', prompt: 'hi'})
      await assembly.compressorGateway.complete({model: 'qwen-turbo', system: '', prompt: 'hi'})
      await assembly.watchGateway.complete({model: 'step-3.7-flash', system: '', prompt: 'hi'})
      assert.deepEqual(fetchCalls.calls, [
        {url: 'https://api.deepseek.com/chat/completions', model: 'deepseek-chat'},
        {url: 'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions', model: 'qwen-turbo'},
        {url: 'https://api.stepfun.com/v1/chat/completions', model: 'step-3.7-flash'},
      ])
    } finally {
      await assembly.stop()
    }
  } finally {
    fetchCalls.restore()
  }
})

test('unrouted settings keep one legacy gateway for every lane', async () => {
  const injected: ModelGateway = {
    async *stream() { await Promise.resolve() },
    complete() { return Promise.resolve({text: 'ok'}) },
  }
  const assembly = buildAssembly({settings: settings({camera_module_enabled: false}), gateway: injected, clock, metrics})
  try {
    assert.equal(assembly.gateway, injected)
    assert.equal(assembly.supportGateway, injected)
    assert.equal(assembly.compressorGateway, injected)
    assert.equal(assembly.watchGateway, injected)
    assert.deepEqual([assembly.settings.support_model, assembly.settings.compressor_model, assembly.settings.watch_model],
      ['deepseek-flash', 'deepseek-flash', null])
    assert.deepEqual(assembly.settings.model_routes, {})
  } finally {
    await assembly.stop()
  }
})

test('a routed lane without its credential degrades instead of blocking startup', async () => {
  const assembly = buildAssembly({
    settings: settings({
      model_routes: {support: {provider: 'openai', model: 'gpt-6-luna'}},
      camera_module_enabled: false,
    }),
    clock,
    metrics,
  })
  try {
    assert.equal(assembly.gateway, assembly.supportGateway)
    assert.equal(assembly.supportGateway, unconfiguredModelGateway)
    assert.equal(assembly.settings.support_model, 'gpt-6-luna')
    await assert.rejects(assembly.supportGateway.complete({model: 'gpt-6-luna', system: '', prompt: 'x'}),
      /support_model_unconfigured/u)
  } finally {
    await assembly.stop()
  }
})

test('route gateways honor the compatible protocol and keyless self-hosted endpoints', () => {
  const compatible = settings({
    model_routes: {support: {provider: 'openai-compatible', model: 'gpt-6-sol'}},
    openai_compatible_base_url: 'https://compatible.example/v1',
    openai_compatible_api_key: 'compatible-key',
    openai_compatible_protocol: 'responses',
  })
  const compatibleRoute = resolveModelRoute(compatible, 'support')
  assert.ok(compatibleRoute !== null)
  assert.equal(buildModelRouteGateway(compatibleRoute, {clock, protocol: 'responses'}) instanceof ResponsesModelGateway, true)
  assert.equal(buildModelRouteGateway(compatibleRoute, {clock, protocol: 'chat-completions'}) instanceof ResponsesModelGateway, false)
  const selfHostedRoute = resolveModelRoute(settings({
    model_routes: {support: {provider: 'self-hosted', model: 'local-model'}},
    self_hosted_llm_base_url: 'http://127.0.0.1:11434/v1',
  }), 'support')
  assert.ok(selfHostedRoute !== null)
  assert.equal(selfHostedRoute.missing, null, 'a local server may run without a credential')
  assert.notEqual(buildModelRouteGateway(selfHostedRoute, {clock}), unconfiguredModelGateway)
})

test('cascaded support composition never rewrites explicitly routed lane models', async () => {
  const directory = await mkdtemp(join(await realpath(tmpdir()), 'nova-model-routes-'))
  const llm = () => ({open: () => ({
    stream: () => { throw Error('unexpected conversation request') },
    restoreHistory: () => Promise.resolve(), abandonPendingResponse: () => Promise.resolve(), close: () => Promise.resolve(),
  })})
  try {
    const configured = loadSettings({
      PIPELINE_MODE: 'cascaded',
      CASCADE_LLM_PROVIDER: 'qwen',
      CASCADE_LLM_MODEL: 'qwen-plus',
      DASHSCOPE_API_KEY: 'dash-key',
      DEEPSEEK_API_KEY: 'deepseek-key',
      DOUBAO_BIGMODEL_API_KEY: 'speech-key',
      TAVILY_API_KEY: 'search-key',
      MEMORY_CONNECTION: 'disabled',
      CAMERA_MODULE_ENABLED: 'false',
      MODEL_ROUTES: JSON.stringify({
        conversationText: {provider: 'deepseek', model: 'deepseek-chat'},
        support: {provider: 'deepseek', model: 'deepseek-flash'},
        compressor: {provider: 'deepseek', model: 'deepseek-chat'},
        watch: {provider: 'deepseek', model: 'deepseek-flash'},
      }),
    })
    const realtime = buildTextRealtimeAssembly({
      settings: configured,
      clock,
      metrics,
      blackboard: {path: join(directory, 'blackboard.sqlite'), ownerId: 'test'},
    }, {...cascadedProviderRegistries, llm: {qwen: llm, ark: llm}})
    try {
      assert.equal(realtime.core.settings.cascade_llm_provider, 'deepseek')
      assert.equal(realtime.core.settings.cascade_llm_model, 'deepseek-chat')
      assert.equal(realtime.core.settings.support_model, 'deepseek-flash')
      assert.equal(realtime.core.settings.compressor_model, 'deepseek-chat')
      assert.equal(realtime.core.settings.watch_model, 'deepseek-flash')
      assert.equal(realtime.core.gateway, realtime.core.supportGateway)
      assert.deepEqual(realtime.core.settings.model_routes, {
        conversationText: {provider: 'deepseek', model: 'deepseek-chat'},
        support: {provider: 'deepseek', model: 'deepseek-flash'},
        compressor: {provider: 'deepseek', model: 'deepseek-chat'},
        watch: {provider: 'deepseek', model: 'deepseek-flash'},
      })
    } finally {
      await realtime.stop()
    }
  } finally {
    await rm(directory, {recursive: true, force: true})
  }
})

test('a fast route never retargets the unrouted support lane', async () => {
  const calls: {url: string; model: string; authorization: string}[] = []
  const previous = globalThis.fetch
  globalThis.fetch = (input, init) => {
    const body = JSON.parse(typeof init?.body === 'string' ? init.body : '{}') as {model?: string}
    calls.push({
      url: typeof input === 'string' ? input : input instanceof URL ? input.href : input.url,
      model: body.model ?? '',
      authorization: new Headers(init?.headers).get('authorization') ?? '',
    })
    return Promise.resolve(new Response(JSON.stringify({choices: [{message: {content: '{}'}}]}), {status: 200}))
  }
  const configured = (textProvider: 'deepseek' | 'qwen', fastProvider: 'deepseek' | 'qwen') => loadSettings({
    PIPELINE_MODE: 'cascaded',
    CASCADE_LLM_PROVIDER: textProvider,
    MODEL_ROUTES: JSON.stringify({fast: {
      provider: fastProvider,
      model: fastProvider === 'qwen' ? 'qwen-flash' : 'deepseek-flash',
    }}),
    DASHSCOPE_API_KEY: 'dash-key',
    DEEPSEEK_API_KEY: 'deepseek-key',
    TAVILY_API_KEY: 'search-key',
    MEMORY_CONNECTION: 'disabled',
    CAMERA_MODULE_ENABLED: 'false',
  })
  try {
    const deepseekText = buildAssembly({settings: configured('deepseek', 'qwen'), clock, metrics})
    await deepseekText.supportGateway.complete({model: deepseekText.settings.support_model, system: 's', prompt: 'p'})
    assert.deepEqual(calls.pop(), {
      url: 'https://api.deepseek.com/chat/completions',
      model: 'deepseek-flash',
      authorization: 'Bearer deepseek-key',
    })
    const extraction = resolveMemoryExtractionConnection(deepseekText.settings)
    assert.deepEqual([extraction.baseUrl, extraction.apiKey, extraction.model], [
      'https://dashscope.aliyuncs.com/compatible-mode/v1', 'dash-key', 'qwen-flash',
    ])

    const qwenText = buildAssembly({settings: configured('qwen', 'deepseek'), clock, metrics})
    await qwenText.supportGateway.complete({model: qwenText.settings.support_model, system: 's', prompt: 'p'})
    assert.deepEqual(calls.pop(), {
      url: 'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions',
      model: 'qwen-flash',
      authorization: 'Bearer dash-key',
    })
    const reverseExtraction = resolveMemoryExtractionConnection(qwenText.settings)
    assert.deepEqual([reverseExtraction.baseUrl, reverseExtraction.apiKey, reverseExtraction.model], [
      'https://api.deepseek.com', 'deepseek-key', 'deepseek-flash',
    ])
  } finally {
    globalThis.fetch = previous
  }
  // Without the support lane's own key the lane is unconfigured (startup goes on): it never borrows the fast route's key.
  const missing = buildAssembly({settings: loadSettings({
    PIPELINE_MODE: 'cascaded',
    CASCADE_LLM_PROVIDER: 'deepseek',
    MODEL_ROUTES: JSON.stringify({fast: {provider: 'qwen', model: 'qwen-flash'}}),
    DASHSCOPE_API_KEY: 'dash-only',
    TAVILY_API_KEY: 'search-key',
    MEMORY_CONNECTION: 'disabled',
  }), clock, metrics})
  await assert.rejects(missing.supportGateway.complete({model: missing.settings.support_model, system: 's', prompt: 'p'}), /support_model_unconfigured/u)
})

test('the shared text graph, used by clients without a conversation id, keeps a local model to the local tool set', async () => {
  const {LOCAL_MODEL_TOOLS} = await import('../src/personal-agent/conversation-tool-policy.js')
  const {LOCAL_MODEL_INSTRUCTION} = await import('../src/realtime/frontend-instructions.js')
  const until = async (check: () => boolean) => {
    for (let attempt = 0; attempt < 200 && !check(); attempt++) await new Promise(resolve => setTimeout(resolve, 10))
    assert.ok(check(), 'timed out')
  }
  const {SlowSim} = await import('../src/core/sims.js')
  const descriptor = (name: string) => ({name, summary: `${name} agent`, ownedChannels: [name]})
  const accepted = {code: 'accepted' as const, accepted: true as const, detail: {}}
  const controller = (name: string, dispatched: string[]) => ({descriptor: descriptor(name),
    dispatch: () => { dispatched.push(name); return Promise.resolve(accepted) }, cancel: () => Promise.resolve(accepted)})
  const gui = (name: string) => {
    const sim = new SlowSim()
    return {manifest: {...sim.manifest, name, model_visibility: 'hidden' as const}, dispatch: sim.dispatch.bind(sim)}
  }
  const run = async (profile: 'full' | 'local') => {
    const directory = await mkdtemp(join(await realpath(tmpdir()), 'nova-shared-local-'))
    const seen = {tools: [] as string[], instructions: '', inputs: [] as string[], dispatched: [] as string[]}
    const llm = (input: {instructions: string}) => {
      seen.instructions = input.instructions
      return {open: () => ({
        async *stream(turn: {tools: readonly {name: string; parameters: unknown}[]}) {
          await Promise.resolve()
          seen.tools = turn.tools.map(tool => tool.name)
          seen.inputs.push(JSON.stringify(turn))
          const id = `r${seen.inputs.length}`
          yield {kind: 'response_started' as const, response_id: id}
          if (seen.inputs.length === 1) yield {kind: 'tool_call' as const, item_id: 'i1', call_id: 'c1', name: 'confirm', arguments: {id: 'x', accepted: false}}
          else if (seen.inputs.length === 2) yield {kind: 'tool_call' as const, item_id: 'i2', call_id: 'c2', name: 'dispatch', arguments: {executor: 'computer', instruction: '打开设置'}}
          else yield {kind: 'text_delta' as const, text: '好的'}
          yield {kind: 'response_completed' as const, response_id: id}
        },
        restoreHistory: () => Promise.resolve(), abandonPendingResponse: () => Promise.resolve(), close: () => Promise.resolve(),
      })}
    }
    const realtime = buildTextRealtimeAssembly({
      settings: settingsSchema.parse({executors: ['computer', 'notes'], tavily_api_key: 'search', camera_module_enabled: false, cascade_llm_provider: 'qwen', dashscope_api_key: 'test', conversation_tool_profile: profile,
        workspace_graph_path: join(directory, 'ledger.sqlite')}),
      metrics, blackboard: {path: join(directory, 'blackboard.sqlite'), ownerId: 'test'},
      executors: [gui('computer'), gui('notes')],
      agentDescriptors: [descriptor('computer'), descriptor('notes')],
      additionalAgentControllers: () => [controller('computer', seen.dispatched), controller('notes', seen.dispatched)],
    }, {...cascadedProviderRegistries, llm: {qwen: llm, ark: llm}})
    try {
      await realtime.start()
      await realtime.service.submitText('你好')
      await until(() => seen.inputs.length >= 3 || seen.dispatched.length > 0)
      return seen
    } finally {
      await realtime.stop()
      await rm(directory, {recursive: true, force: true})
    }
  }
  const full = await run('full'), local = await run('local')
  assert.ok(full.tools.some(name => !LOCAL_MODEL_TOOLS.has(name)), full.tools.join(','))
  assert.deepEqual(full.dispatched, ['computer'], 'the full profile reaches the controller')
  assert.ok(local.tools.includes('dispatch'), local.tools.join(','))
  assert.deepEqual(local.tools.filter(name => !LOCAL_MODEL_TOOLS.has(name)), [])
  assert.ok(local.inputs[1]!.includes('chat_tool_forbidden'), 'a call outside the set is refused, not only hidden')
  assert.deepEqual(local.dispatched, [])
  assert.ok(local.inputs[2]!.includes('"call_id":"c2","output":{"code":"chat_tool_forbidden"'), 'a dispatch to computer use is refused')
  assert.ok(local.instructions.includes(LOCAL_MODEL_INSTRUCTION))
  assert.equal(full.instructions.includes(LOCAL_MODEL_INSTRUCTION), false)
})

test('the shared cascaded voice graph starts on a local model with computer use enabled, and is told its limits', async () => {
  const {SlowSim} = await import('../src/core/sims.js')
  const {LOCAL_MODEL_INSTRUCTION} = await import('../src/realtime/frontend-instructions.js')
  const descriptor = {name: 'computer', summary: 'computer agent', ownedChannels: ['computer']}
  const accepted = {code: 'accepted' as const, accepted: true as const, detail: {}}
  for (const profile of ['full', 'local'] as const) {
    const directory = await mkdtemp(join(await realpath(tmpdir()), 'nova-shared-voice-'))
    const sim = new SlowSim()
    let instructions = ''
    const llm = (input: {instructions: string | (() => string)}) => {
      instructions = typeof input.instructions === 'function' ? input.instructions() : input.instructions
      return {open: () => { throw Error('unused') }}
    }
    const base = loadSettings({PIPELINE_MODE: 'cascaded', CASCADE_LLM_PROVIDER: 'qwen', CASCADE_LLM_MODEL: 'qwen-turbo', EXECUTORS: 'workspace_coder', CAMERA_MODULE_ENABLED: 'false',
      MEMORY_CONNECTION: 'disabled', DASHSCOPE_API_KEY: 'fixture', DOUBAO_BIGMODEL_API_KEY: 'fixture', TAVILY_API_KEY: 'fixture'})
    const realtime = buildCascadedRealtimeAssembly({
      settings: {...base, executors: ['computer'], conversation_tool_profile: profile, workspace_graph_path: join(directory, 'ledger.sqlite')},
      metrics, blackboard: {path: join(directory, 'blackboard.sqlite'), ownerId: 'test'},
      executors: [{manifest: {...sim.manifest, name: 'computer', model_visibility: 'hidden' as const}, dispatch: sim.dispatch.bind(sim)}], agentDescriptors: [descriptor],
      additionalAgentControllers: () => [{descriptor, dispatch: () => Promise.resolve(accepted), cancel: () => Promise.resolve(accepted)}],
    }, {...cascadedProviderRegistries, llm: {qwen: llm, ark: llm}})
    try { assert.equal(instructions.includes(LOCAL_MODEL_INSTRUCTION), profile === 'local') }
    finally { await realtime.stop(); await rm(directory, {recursive: true, force: true}) }
  }
})
