import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp, realpath, rm, writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {buildProductionComposition} from '../src/composition/production-composition.js'

/**
 * A key or CLI that is simply not configured makes only its feature unavailable and names what is missing; startup
 * proceeds. Malformed configuration still fails startup.
 */

type Composition = Awaited<ReturnType<typeof buildProductionComposition>>

async function compose(t: {after(fn: () => Promise<void>): void}, environment: NodeJS.ProcessEnv, options: {
  readonly remote?: boolean
  readonly coding?: boolean
  readonly integratedProviders?: Parameters<typeof buildProductionComposition>[0]['integratedProviders']
} = {}): Promise<{readonly composition: Composition; readonly diagnostics: string[]}> {
  const dir = await mkdtemp(join(await realpath(tmpdir()), 'nova-credential-missing-'))
  const stop = new AbortController()
  const cleanups = new Set<() => void | Promise<void>>()
  const diagnostics: string[] = []
  const built: {composition?: Composition} = {}
  t.after(async () => {
    stop.abort()
    await built.composition?.realtime.stop()
    for (const cleanup of [...cleanups].reverse()) await cleanup()
    await rm(dir, {recursive: true, force: true})
  })
  const capabilities = join(dir, 'capabilities.json')
  await writeFile(capabilities, JSON.stringify({version: 1, modules: {search: {enabled: false}, camera: {enabled: false},
    coding: {enabled: options.coding === true}, knowledge: {enabled: false}}}))
  const composition = built.composition = await buildProductionComposition({
    token: '0'.repeat(32), stop, remote: options.remote === true,
    ...(options.integratedProviders === undefined ? {} : {integratedProviders: options.integratedProviders}),
    ownership: {own: cleanup => { cleanups.add(cleanup); return () => { cleanups.delete(cleanup) } }},
    onDiagnostic: line => { diagnostics.push(line) },
    environment: {CAPABILITIES_CONFIG: capabilities, REALTIME_TELEMETRY: join(dir, 'telemetry.jsonl'),
      BLACKBOARD_PATH: join(dir, 'blackboard.sqlite'), MEMORY_PATH: join(dir, 'memory.sqlite'),
      MEMORY_LEDGER_PATH: join(dir, 'workspace.sqlite'), CODEX_WORKSPACE: dir, CODEX_MANAGED_ROOT: join(dir, 'managed'),
      CODEX_PROJECT_STATE_ROOT: join(dir, 'state'), ...environment},
  })
  return {composition, diagnostics}
}

const connectFails = (composition: Composition) => assert.rejects(
  composition.realtime.provider.connect({tools: [], signal: new AbortController().signal}), /^Error: realtime_credential_missing$/u)

test('desktop starts without its text key and reports voice unavailable with the missing variable', {timeout: 15000}, async t => {
  const {composition, diagnostics} = await compose(t, {CASCADE_LLM_PROVIDER: 'qwen', PIPELINE_MODE: 'integrated'})
  assert.ok(diagnostics.includes('[runtime-diagnostic] credential_missing variable=DASHSCOPE_API_KEY'))
  await composition.realtime.start()
  assert.equal(composition.realtime.service.voiceUnavailable, 'realtime_credential_missing')
  assert.ok(diagnostics.includes('[realtime-diagnostic] voice_unavailable code=realtime_credential_missing'), diagnostics.join('\n'))
  // The rest of the runtime is up: the personal agent answers.
  assert.equal(composition.realtime.personalAgent.conversationSnapshot().voice_id, null)
  assert.equal(diagnostics.some(line => line.includes('secret')), false)
})

for (const pipeline of ['integrated', 'cascaded'] as const) {
  test(`remote ${pipeline} voice builds without its keys and its provider answers realtime_credential_missing`, async t => {
    const {composition, diagnostics} = await compose(t, {PIPELINE_MODE: pipeline, CASCADE_LLM_PROVIDER: 'qwen'}, {remote: true})
    assert.ok(diagnostics.includes('[runtime-diagnostic] credential_missing variable=DASHSCOPE_API_KEY'), diagnostics.join('\n'))
    if (pipeline === 'cascaded') assert.ok(diagnostics.includes('[runtime-diagnostic] credential_missing variable=DOUBAO_BIGMODEL_API_KEY'))
    await connectFails(composition)
    await assert.rejects(composition.realtime.core.gateway.complete({model: 'm', system: 's', prompt: 'p'}), /support_model_unconfigured/u)
  })
}

test('AoQ runtime (integrated Qwen, credential issued per client) builds without DASHSCOPE_API_KEY', async t => {
  const {composition} = await compose(t, {PIPELINE_MODE: 'integrated', INTEGRATED_PROVIDER: 'qwen',
    QWEN_REALTIME_MODEL: 'qwen-audio-3.0-realtime-plus', QWEN_REALTIME_VOICE: 'longanqian'}, {remote: true,
    integratedProviders: {qwen: () => { throw new Error('a provider without its credential must not be constructed') }}})
  await connectFails(composition)
})

test('a GUI executor without its model connection is left out with a diagnostic', async t => {
  const {composition, diagnostics} = await compose(t, {DASHSCOPE_API_KEY: 'synthetic', CASCADE_LLM_PROVIDER: 'qwen',
    EXECUTOR: 'browser', BROWSER_URL: 'https://example.com', EXECUTOR_BASE_URL: 'https://model.example/v1',
    EXECUTOR_MODEL: 'gui-model', EXECUTOR_MODEL_FAMILY: 'qwen3-vl'})
  assert.ok(diagnostics.includes('[runtime-diagnostic] credential_missing variable=EXECUTOR_API_KEY'), diagnostics.join('\n'))
  assert.ok(diagnostics.includes('[runtime-diagnostic] executor_unavailable name=browser code=credential_missing'))
  assert.equal(composition.realtime.core.runtime.executors.has('browser'), false)
  assert.equal(composition.realtime.core.settings.executors.includes('browser'), false)
})

test('a missing Codex CLI leaves coding unavailable instead of failing startup', async t => {
  const {composition, diagnostics} = await compose(t, {DASHSCOPE_API_KEY: 'synthetic', CASCADE_LLM_PROVIDER: 'qwen',
    EXECUTOR: 'codex', CODING_BACKEND: 'codex', CODEX_BIN: 'codex', CODEX_PREWARM: 'false'}, {coding: true})
  assert.ok(diagnostics.includes('[runtime-diagnostic] coding_unavailable code=codex_host_unavailable'), diagnostics.join('\n'))
  assert.equal(composition.realtime.core.runtime.executors.has('codex'), false)
})

test('an explicit Codex CLI that cannot be used, or a present CLI without its sandbox probe, still fails startup', async t => {
  const coding = {DASHSCOPE_API_KEY: 'synthetic', CASCADE_LLM_PROVIDER: 'qwen', EXECUTOR: 'codex', CODING_BACKEND: 'codex', CODEX_PREWARM: 'false'}
  const empty = await mkdtemp(join(await realpath(tmpdir()), 'nova-codex-resources-'))
  t.after(() => rm(empty, {recursive: true, force: true}))
  // A configured CODEX_BIN that is not an executable is a configuration error, not an absent CLI.
  const diagnostics: string[] = []
  await assert.rejects(compose(t, {...coding, CODEX_BIN: join(empty, 'not-codex')}, {coding: true})
    .then(result => { diagnostics.push(...result.diagnostics) }), /codex_host_unavailable/u)
  // A usable CLI whose packaged sandbox probe is missing is a packaging error.
  await assert.rejects(compose(t, {...coding, CODEX_BIN: await realpath(process.execPath), CODEX_RESOURCES_PATH: empty}, {coding: true}),
    /codex_host_unavailable/u)
  assert.equal(diagnostics.some(line => line.includes('coding_unavailable')), false)
})

test('a GUI executor without its model connection still fails startup on a malformed value', async t => {
  await assert.rejects(compose(t, {DASHSCOPE_API_KEY: 'synthetic', CASCADE_LLM_PROVIDER: 'qwen', EXECUTOR: 'browser',
    BROWSER_URL: 'not a url', EXECUTOR_BASE_URL: 'https://model.example/v1', EXECUTOR_MODEL: 'gui-model',
    EXECUTOR_MODEL_FAMILY: 'qwen3-vl'}), /invalid_browser_configuration/u)
  await assert.rejects(compose(t, {DASHSCOPE_API_KEY: 'synthetic', CASCADE_LLM_PROVIDER: 'qwen', EXECUTOR: 'computer',
    EXECUTOR_MAX_STEPS: '0'}), /invalid_computer_configuration/u)
  await assert.rejects(compose(t, {DASHSCOPE_API_KEY: 'synthetic', CASCADE_LLM_PROVIDER: 'qwen', EXECUTOR: 'mobile',
    MOBILE_DEVICE_ID: 'device', MOBILE_WDA_URL: 'http://remote.example:8100'}), /invalid_mobile_/u)
})

test('a GUI executor with no key and no target yet only leaves that executor out', async t => {
  for (const executor of ['browser', 'mobile']) {
    const {composition, diagnostics} = await compose(t, {DASHSCOPE_API_KEY: 'synthetic', CASCADE_LLM_PROVIDER: 'qwen', EXECUTOR: executor})
    assert.ok(composition)
    assert.ok(diagnostics.includes(`[runtime-diagnostic] executor_unavailable name=${executor} code=credential_missing`), diagnostics.join('\n'))
  }
})

test('malformed configuration still fails startup', async t => {
  await assert.rejects(compose(t, {CASCADE_LLM_PROVIDER: 'openai-compatible', OPENAI_COMPATIBLE_BASE_URL: 'https://model.example/v1',
    OPENAI_COMPATIBLE_API_KEY: 'synthetic'}), /CASCADE_LLM_MODEL/u)
  await assert.rejects(compose(t, {DASHSCOPE_API_KEY: 'synthetic', PIPELINE_MODE: 'integrated',
    QWEN_REALTIME_URL: 'http://insecure.example'}, {remote: true}), /QWEN_REALTIME_URL/u)
  // A configured GUI connection with an invalid value is malformed, not missing.
  await assert.rejects(compose(t, {DASHSCOPE_API_KEY: 'synthetic', CASCADE_LLM_PROVIDER: 'qwen', EXECUTOR: 'browser',
    BROWSER_URL: 'not a url', EXECUTOR_BASE_URL: 'https://model.example/v1', EXECUTOR_MODEL: 'gui-model',
    EXECUTOR_MODEL_FAMILY: 'qwen3-vl', EXECUTOR_API_KEY: 'synthetic'}), /invalid_browser_configuration/u)
})

test('the stand-in provider can sit under a Codex project graph: it offers workspace context, and refuses it like any call', async () => {
  const {credentialMissingProvider, REALTIME_CREDENTIAL_MISSING} = await import('../src/realtime/credential-missing-provider.js')
  const provider = credentialMissingProvider()
  // RealtimeAssembly refuses to start a project graph on a provider without this method.
  assert.equal(typeof provider.injectWorkspaceContext, 'function')
  await assert.rejects(Promise.resolve().then(() => (provider.injectWorkspaceContext as (...args: unknown[]) => Promise<unknown>)()), new RegExp(REALTIME_CREDENTIAL_MISSING, 'u'))
})
