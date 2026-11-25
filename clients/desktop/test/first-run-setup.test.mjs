import assert from 'node:assert/strict'
import {test} from 'node:test'
import {probeApiKey} from '../src/main/key-probe.mjs'
import {setupCommit} from '../src/main/setup-choice.mjs'

const response = status => ({ok: status >= 200 && status < 300, status, body: {cancel: () => Promise.resolve()}})

test('key probe classifies a model listing and never returns the key', async () => {
  const requests = []
  const fetch = status => (url, init) => { requests.push({url, init}); return Promise.resolve(response(status)) }
  assert.deepEqual(await probeApiKey('dashscopeApiKey', ' sk-private ', {fetch: fetch(200)}), {status: 'ok'})
  assert.equal(requests[0].url, 'https://dashscope.aliyuncs.com/compatible-mode/v1/models')
  assert.equal(requests[0].init.headers.authorization, 'Bearer sk-private')
  for (const status of [401, 403]) {
    const result = await probeApiKey('deepseekApiKey', 'sk-private', {fetch: fetch(status)})
    assert.deepEqual(result, {status: 'rejected', httpStatus: status})
  }
  assert.equal((await probeApiKey('arkApiKey', 'sk-private', {fetch: fetch(503)})).status, 'network')
  assert.deepEqual(await probeApiKey('arkApiKey', 'sk-private', {fetch: () => Promise.reject(new Error('sk-private'))}), {status: 'network'})
  assert.equal(requests.at(-1).url, 'https://ark.cn-beijing.volces.com/api/v3/models')
})

test('key probe does not call out for empty, deferred or unknown keys', async () => {
  const fetch = () => assert.fail('no request expected')
  assert.equal((await probeApiKey('dashscopeApiKey', '  ', {fetch})).status, 'missing')
  assert.equal((await probeApiKey('dashscopeApiKey', 'sk\nx', {fetch})).status, 'missing')
  assert.equal((await probeApiKey('doubaoBigmodelApiKey', 'voice', {fetch})).status, 'deferred')
  assert.equal((await probeApiKey('tavilyApiKey', 'tvly', {fetch})).status, 'unsupported')
})

test('setup accepts only the chosen pipeline and its own keys', () => {
  assert.deepEqual(setupCommit({pipelineMode: 'integrated', secrets: {dashscopeApiKey: ' sk-1 '}}),
    {settingsPatch: {pipelineMode: 'integrated', cascadedLlmProvider: 'qwen', secrets: {dashscopeApiKey: 'sk-1'}}})
  // Keeping a saved key: an empty field sends no secret.
  assert.deepEqual(setupCommit({pipelineMode: 'integrated', secrets: {dashscopeApiKey: ''}}), {settingsPatch: {pipelineMode: 'integrated', cascadedLlmProvider: 'qwen'}})
  assert.deepEqual(setupCommit({pipelineMode: 'integrated'}, 'ark'), {settingsPatch: {pipelineMode: 'integrated', cascadedLlmProvider: 'ark'}})
  assert.deepEqual(setupCommit({pipelineMode: 'cascaded', cascadedLlmProvider: 'deepseek', secrets: {deepseekApiKey: 'd', doubaoBigmodelApiKey: 'v'}}),
    {settingsPatch: {pipelineMode: 'cascaded', cascadedLlmProvider: 'deepseek', secrets: {deepseekApiKey: 'd', doubaoBigmodelApiKey: 'v'}}})
  for (const choice of [
    null,
    {pipelineMode: 'other'},
    {pipelineMode: 'cascaded', cascadedLlmProvider: 'openai'},
    {pipelineMode: 'integrated', secrets: {deepseekApiKey: 'd'}},
    {pipelineMode: 'cascaded', cascadedLlmProvider: 'ark', secrets: {deepseekApiKey: 'd'}},
    {pipelineMode: 'integrated', secrets: {tavilyApiKey: 't'}},
  ]) assert.throws(() => setupCommit(choice), /invalid setup choice/u)
})

test('the conversation model key is accepted with every voice path, and voice keys stay optional', () => {
  assert.deepEqual(setupCommit({pipelineMode: 'integrated', cascadedLlmProvider: 'deepseek', secrets: {deepseekApiKey: 'd'}}),
    {settingsPatch: {pipelineMode: 'integrated', cascadedLlmProvider: 'deepseek', secrets: {deepseekApiKey: 'd'}}})
  assert.deepEqual(setupCommit({pipelineMode: 'integrated', cascadedLlmProvider: 'deepseek', secrets: {deepseekApiKey: 'd', dashscopeApiKey: 'q'}}),
    {settingsPatch: {pipelineMode: 'integrated', cascadedLlmProvider: 'deepseek', secrets: {deepseekApiKey: 'd', dashscopeApiKey: 'q'}}})
  assert.throws(() => setupCommit({pipelineMode: 'integrated', cascadedLlmProvider: 'openai'}), /invalid setup choice/u)
  assert.throws(() => setupCommit({pipelineMode: 'integrated', cascadedLlmProvider: 'ark', secrets: {deepseekApiKey: 'd'}}), /invalid setup choice/u)
})

test('settings key tests: DashScope also checks the realtime handshake, and unsupported keys have no test', async () => {
  const {probeKeyForSettings, canProbeKey} = await import('../src/main/key-probe.mjs')
  const {EventEmitter} = await import('node:events')
  const fetchOk = async () => ({ok: true, status: 200, body: null})
  const socketFor = outcome => class extends EventEmitter {
    constructor(url, options) { super(); this.url = url; assert.equal(options.headers.Authorization, 'Bearer sk-private'); setImmediate(() => outcome(this)) }
    terminate() {}
  }
  const ok = await probeKeyForSettings('dashscopeApiKey', ' sk-private ', {fetch: fetchOk, WebSocketImpl: socketFor(s => s.emit('open'))})
  assert.deepEqual({...ok}, {status: 'ok', realtime: 'ok'})
  const refused = await probeKeyForSettings('dashscopeApiKey', 'sk-private', {fetch: fetchOk, WebSocketImpl: socketFor(s => s.emit('error', new Error('Unexpected server response: 401')))})
  assert.equal(refused.status, 'ok'); assert.equal(refused.realtime, 'rejected'); assert.equal(refused.realtimeHttpStatus, 401)
  const forbidden = await probeKeyForSettings('dashscopeApiKey', 'sk-private', {fetch: fetchOk, WebSocketImpl: socketFor(s => s.emit('unexpected-response', {}, {statusCode: 403}))})
  assert.equal(forbidden.realtime, 'forbidden')
  // A key the model listing rejects never reaches the realtime check, and other keys skip it.
  const rejected = await probeKeyForSettings('dashscopeApiKey', 'sk-private', {fetch: async () => ({ok: false, status: 401, body: null}), WebSocketImpl: socketFor(() => assert.fail('no handshake'))})
  assert.equal(rejected.status, 'rejected'); assert.equal(rejected.realtime, undefined)
  assert.deepEqual({...(await probeKeyForSettings('deepseekApiKey', 'd', {fetch: fetchOk}))}, {status: 'ok'})
  for (const result of [ok, refused, forbidden, rejected]) assert.ok(!JSON.stringify(result).includes('sk-private'))
  assert.equal(canProbeKey('tavilyApiKey'), false); assert.equal(canProbeKey('arkApiKey'), true)
  assert.equal((await probeKeyForSettings('tavilyApiKey', 'x', {fetch: fetchOk})).status, 'unsupported')
})

test('a replaced key is handed over live only when the backend already uses it and nothing else shares it', async () => {
  const {planSecretChange, rotationPayload, HOT_APPLY_KEYS} = await import('../src/main/credential-hot-apply.mjs')
  const replaced = planSecretChange({dashscopeApiKey: 'old', deepseekApiKey: 'd'}, {dashscopeApiKey: 'new', deepseekApiKey: 'd'})
  assert.deepEqual(replaced, {changed: ['dashscopeApiKey'], rotations: [{name: 'dashscopeApiKey', from: 'old', to: 'new'}], needsRestart: false})
  assert.deepEqual(rotationPayload(replaced), {rotations: [{from: 'old', to: 'new'}]})
  // A lane that had no key was built unconfigured; clearing leaves nothing to send; unknown modules need a restart.
  assert.equal(planSecretChange({}, {dashscopeApiKey: 'new'}).needsRestart, true)
  assert.equal(planSecretChange({dashscopeApiKey: 'old'}, {}).needsRestart, true)
  assert.equal(planSecretChange({tavilyApiKey: 'a'}, {tavilyApiKey: 'b'}).needsRestart, true)
  // Two names holding the same old value must not both receive one provider's new key.
  assert.equal(planSecretChange({dashscopeApiKey: 'same', openaiApiKey: 'same'}, {dashscopeApiKey: 'new', openaiApiKey: 'same'}).needsRestart, true)
  assert.deepEqual(planSecretChange({dashscopeApiKey: 'a'}, {dashscopeApiKey: 'a'}), {changed: [], rotations: [], needsRestart: false})
  assert.ok(HOT_APPLY_KEYS.includes('deepseekApiKey') && !HOT_APPLY_KEYS.includes('tavilyApiKey') && !HOT_APPLY_KEYS.includes('composioApiKey'))
})
