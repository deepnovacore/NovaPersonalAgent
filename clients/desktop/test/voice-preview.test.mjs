import assert from 'node:assert/strict'
import test from 'node:test'
import {readFile} from 'node:fs/promises'
import {createContext, runInContext} from 'node:vm'
import {SPEECH_ERROR_CODES} from '@nova-personal-agent/runtime/desktop'
import {backendLaunchSpec, capabilityEnvironment, resolveSecretConfiguration, withoutForeignTtsKeys, ttsEnvironment, ttsSecretKey} from '../src/main/backend.mjs'
import {PREVIEW_ERROR_CODES, PREVIEW_MAX_CHARACTERS, createVoicePreviewService, previewEnvironment} from '../src/main/voice-preview.mjs'
import {TTS_DRAFT_FIELDS} from '../src/renderer/voice-preset.mjs'
import {requiredVoiceCredentials} from '../../../cli/src/voice-credentials.mjs'

const TOKEN = 'a'.repeat(32)
const launch = (settings, decryptedSecrets = {}, parentEnv = {}) => backendLaunchSpec({workspace: '/workspace', token: TOKEN, readyEndpoint: '127.0.0.1:49152', nodeEntry: '/repo/runtime/dist/src/desktop-entry.js', nodeResourcesPath: '/repo/build', settings, decryptedSecrets, parentEnv}).env
const SAVED = {cascadedTtsProvider: 'openai-compatible', compatibleTtsBaseUrl: 'https://tts.example/v1', compatibleTtsModel: 'tts-1', compatibleTtsVoice: 'alloy', selfHostedTtsUrl: 'https://self.example/tts'}
const TTS_NAMES = ['CASCADE_TTS_PROVIDER', 'DOUBAO_TTS_VOICE', 'COMPATIBLE_TTS_BASE_URL', 'COMPATIBLE_TTS_MODEL', 'COMPATIBLE_TTS_VOICE', 'COMPATIBLE_TTS_SEND_SAMPLE_RATE', 'SELF_HOSTED_TTS_URL', 'GEMINI_TTS_MODEL', 'GEMINI_TTS_VOICE']
const ASR_NAMES = ['CASCADE_ASR_PROVIDER', 'COMPATIBLE_ASR_BASE_URL', 'COMPATIBLE_ASR_MODEL', 'SELF_HOSTED_ASR_URL', 'GEMINI_ASR_MODEL', 'COMPATIBLE_ASR_OMIT_RESPONSE_FORMAT', 'CASCADE_ENDPOINTING_PROVIDER']

test('both pipeline modes receive the same TTS environment; integrated never receives ASR settings', () => {
  const settings = {...SAVED, cascadedTtsVoice: 'zh_male_m191_uranus_bigtts', geminiTtsVoice: 'Puck', compatibleTtsSendSampleRate: true}
  const expected = ttsEnvironment(settings)
  assert.deepEqual(Object.keys(expected).sort(), [...TTS_NAMES].sort())
  for (const pipelineMode of ['integrated', 'cascaded']) {
    const env = launch({...settings, pipelineMode})
    for (const name of TTS_NAMES) assert.equal(env[name], expected[name], `${pipelineMode}: ${name}`)
    for (const name of ASR_NAMES) assert.equal(name in env, pipelineMode === 'cascaded', `${pipelineMode}: ${name}`)
  }
  assert.equal(expected.COMPATIBLE_TTS_SEND_SAMPLE_RATE, 'true')
})

test('the selected TTS secret is active in both modes and an unselected one never is', () => {
  const secrets = {doubaoBigmodelApiKey: 'v', geminiApiKey: 'g', compatibleTtsApiKey: 'c', selfHostedTtsApiKey: 's', compatibleAsrApiKey: 'ca'}
  const cases = [['volcengine', 'DOUBAO_BIGMODEL_API_KEY', 'v'], ['gemini', 'GEMINI_API_KEY', 'g'], ['openai-compatible', 'COMPATIBLE_TTS_API_KEY', 'c'], ['self-hosted', 'SELF_HOSTED_TTS_API_KEY', 's']]
  for (const pipelineMode of ['integrated', 'cascaded']) for (const [provider, name, value] of cases) {
    const settings = {pipelineMode, cascadedTtsProvider: provider, cascadedAsrProvider: 'self-hosted', cascadedLlmProvider: 'deepseek', integratedProvider: 'qwen'}
    const env = capabilityEnvironment(settings, secrets, {})
    assert.equal(env[name], value, `${pipelineMode}/${provider}`)
    for (const [, other] of cases.filter(([id]) => id !== provider)) assert.equal(env[other] === undefined || env[other] === '', true, `${pipelineMode}/${provider}: ${other} stays out`)
    assert.equal(env.COMPATIBLE_ASR_API_KEY === undefined || env.COMPATIBLE_ASR_API_KEY === '', true)
  }
  assert.equal(ttsSecretKey({cascadedTtsProvider: 'gemini'}), 'geminiApiKey')
  assert.equal(ttsSecretKey({}), 'doubaoBigmodelApiKey')
})

test('a key shared with another purpose is delivered once and a cleared compatible key masks inherited values', () => {
  const both = capabilityEnvironment({pipelineMode: 'integrated', integratedProvider: 'gemini', cascadedTtsProvider: 'gemini'}, {geminiApiKey: 'one'}, {})
  assert.equal(both.GEMINI_API_KEY, 'one')
  // An explicitly cleared endpoint key blanks what the parent environment would otherwise supply, even in integrated mode.
  const cleared = capabilityEnvironment({pipelineMode: 'integrated', cascadedTtsProvider: 'openai-compatible'}, {compatibleTtsApiKey: ''}, {COMPATIBLE_TTS_API_KEY: 'inherited', COMPATIBLE_ASR_API_KEY: 'asr-inherited'})
  assert.equal(cleared.COMPATIBLE_TTS_API_KEY, '')
  assert.equal(cleared.COMPATIBLE_ASR_API_KEY, '', 'inactive ASR key stays masked')
  const unselected = capabilityEnvironment({pipelineMode: 'integrated', cascadedTtsProvider: 'volcengine'}, {compatibleTtsApiKey: 'c'}, {COMPATIBLE_TTS_API_KEY: 'inherited'})
  assert.equal(unselected.COMPATIBLE_TTS_API_KEY, '', 'a compatible key is masked while another service is selected')
})

test('required voice credentials are unchanged: integrated never needs the TTS key', () => {
  assert.deepEqual(requiredVoiceCredentials({pipeline: 'integrated', integratedProvider: 'qwen', ttsProvider: 'openai-compatible'}), {pipeline: 'integrated', credentials: ['DASHSCOPE_API_KEY']})
  const cascaded = requiredVoiceCredentials({pipeline: 'cascaded', asrProvider: 'volcengine', llmProvider: 'deepseek', ttsProvider: 'openai-compatible'})
  assert.ok(cascaded.credentials.includes('COMPATIBLE_TTS_API_KEY'))
})

test('PREVIEW codes mirror the runtime and the draft fields are exactly the TTS settings', () => {
  assert.deepEqual([...PREVIEW_ERROR_CODES], [...SPEECH_ERROR_CODES])
  assert.deepEqual([...TTS_DRAFT_FIELDS].sort(), ['cascadedTtsProvider', 'cascadedTtsVoice', 'compatibleTtsBaseUrl', 'compatibleTtsModel', 'compatibleTtsSendSampleRate', 'compatibleTtsVoice', 'geminiTtsModel', 'geminiTtsVoice', 'selfHostedTtsUrl'])
})

test('a saved key is used only while the address is unchanged; a changed address never receives a stored or inherited key', () => {
  const secrets = {compatibleTtsApiKey: 'saved-key', selfHostedTtsApiKey: 'self-key', doubaoBigmodelApiKey: 'volc-key', geminiApiKey: 'gem-key'}
  const run = (draft, saved = SAVED) => previewEnvironment({draft, saved, secrets})
  assert.equal(run({}).environment.COMPATIBLE_TTS_API_KEY, 'saved-key')
  assert.equal(run({compatibleTtsBaseUrl: 'https://tts.example/v1/'}).environment.COMPATIBLE_TTS_API_KEY, 'saved-key', 'a trailing slash is the same address')
  for (const url of ['https://evil.example/v1', 'https://tts.example/v2', 'http://127.0.0.1:9000/v1', 'https://tts.example:8443/v1']) {
    const result = run({compatibleTtsBaseUrl: url})
    assert.equal(result.ok, true)
    assert.equal('COMPATIBLE_TTS_API_KEY' in result.environment, false, url)
    assert.equal(JSON.stringify(result).includes('saved-key'), false)
  }
  for (const url of ['https://tts.example/v1//', 'https://tts.example/v1///']) assert.equal('COMPATIBLE_TTS_API_KEY' in run({compatibleTtsBaseUrl: url}).environment, false, 'another route: ' + url)
  assert.equal(run({cascadedTtsProvider: 'self-hosted'}).environment.SELF_HOSTED_TTS_API_KEY, 'self-key')
  assert.equal('SELF_HOSTED_TTS_API_KEY' in run({cascadedTtsProvider: 'self-hosted', selfHostedTtsUrl: 'https://other.example/tts'}).environment, false)
  // Services with a fixed address keep using their saved key; switching service never borrows another service's.
  assert.equal(run({cascadedTtsProvider: 'volcengine'}).environment.DOUBAO_BIGMODEL_API_KEY, 'volc-key')
  assert.equal(run({cascadedTtsProvider: 'gemini'}).environment.GEMINI_API_KEY, 'gem-key')
  assert.equal('COMPATIBLE_TTS_API_KEY' in run({cascadedTtsProvider: 'gemini'}).environment, false)
})

test('a typed key wins, an empty one means cleared, and none is used for an address that was never saved', () => {
  const secrets = {compatibleTtsApiKey: 'saved-key'}
  const changed = {compatibleTtsBaseUrl: 'https://new.example/v1'}
  assert.equal(previewEnvironment({draft: {...changed, key: ' typed '}, saved: SAVED, secrets}).environment.COMPATIBLE_TTS_API_KEY, 'typed')
  assert.equal(previewEnvironment({draft: {key: 'typed'}, saved: SAVED, secrets}).environment.COMPATIBLE_TTS_API_KEY, 'typed')
  assert.equal('COMPATIBLE_TTS_API_KEY' in previewEnvironment({draft: {key: ''}, saved: SAVED, secrets}).environment, false, 'cleared in the form')
  for (const key of [42, 'bad\nkey', 'x'.repeat(5000)]) assert.deepEqual(previewEnvironment({draft: {key}, saved: SAVED, secrets}), {ok: false, code: 'speech_not_configured'})
})

test('the environment is built from the draft alone: no process-level keys, no unrelated settings', () => {
  const {environment} = previewEnvironment({draft: {cascadedTtsProvider: 'openai-compatible'}, saved: SAVED, secrets: {}, operatorEnvironment: {COMPATIBLE_TTS_API_KEY: 'inherited', DASHSCOPE_API_KEY: 'x', DOUBAO_TTS_ENDPOINT: 'wss://operator.example'}})
  assert.equal('COMPATIBLE_TTS_API_KEY' in environment, false)
  assert.equal('DASHSCOPE_API_KEY' in environment, false)
  assert.equal(environment.DOUBAO_TTS_ENDPOINT, 'wss://operator.example', 'operator endpoint overrides apply as in the real launch')
  for (const name of Object.keys(environment)) assert.ok(TTS_NAMES.includes(name) || name.startsWith('DOUBAO_TTS_'), name)
})

test('invalid drafts are refused rather than silently replaced by saved values', () => {
  for (const draft of [null, 'x', [], {cascadedTtsProvider: 'nope'}, {compatibleTtsBaseUrl: 'ftp://x'}, {cascadedTtsVoice: 'x'.repeat(257)}, {cascadedTtsVoice: 'bad\nvoice'}, {compatibleTtsSendSampleRate: 'yes'}, {compatibleTtsBaseUrl: ''}]) {
    assert.deepEqual(previewEnvironment({draft, saved: SAVED, secrets: {}}), {ok: false, code: 'speech_not_configured'}, JSON.stringify(draft))
  }
  assert.equal(previewEnvironment({draft: {cascadedTtsVoice: 'x'.repeat(256)}, saved: SAVED, secrets: {}}).ok, true)
  assert.equal(previewEnvironment({draft: {unknownField: 1, integratedVoice: 'x'}, saved: SAVED, secrets: {}}).ok, true, 'fields outside the speech settings are ignored')
})

function service(over = {}) {
  const calls = []
  const svc = createVoicePreviewService({
    previewSpeech: over.previewSpeech ?? (async input => { calls.push(input); return {pcm: new Uint8Array(4), sample_rate: 24000} }),
    saved: () => SAVED, savedWithSecrets: over.savedWithSecrets ?? (async () => ({settings: SAVED, secrets: {compatibleTtsApiKey: 'saved-key'}})),
  })
  return {svc, calls}
}

test('the service returns audio, never the key, and bounds the sample text', async () => {
  const {svc, calls} = service()
  const reply = await svc.preview({}, '你好')
  assert.equal(reply.ok, true);assert.equal(reply.sample_rate, 24000);assert.equal(reply.pcm.byteLength, 4)
  assert.equal(calls[0].environment.COMPATIBLE_TTS_API_KEY, 'saved-key');assert.equal(calls[0].text, '你好');assert.ok(calls[0].signal instanceof AbortSignal)
  assert.equal(JSON.stringify(reply).includes('saved-key'), false)
  for (const text of ['', '  ', 42, undefined, 'a'.repeat(PREVIEW_MAX_CHARACTERS + 1), 'line\nbreak']) assert.deepEqual(await svc.preview({}, text), {ok: false, code: 'speech_failed'})
  assert.equal((await svc.preview({}, 'a'.repeat(PREVIEW_MAX_CHARACTERS))).ok, true)
  assert.equal(calls.length, 2)
})

test('a save during the credential read never pairs the old address with the new key', async () => {
  const moved = {...SAVED, compatibleTtsBaseUrl: 'https://new.example/v1'}
  const {svc, calls} = service({savedWithSecrets: async () => ({settings: moved, secrets: {compatibleTtsApiKey: 'new-key'}})})
  assert.equal((await svc.preview({compatibleTtsBaseUrl: SAVED.compatibleTtsBaseUrl}, 'hi')).ok, true)
  assert.equal(JSON.stringify(calls[0].environment).includes('new-key'), false)
})

test('an inherited TTS key is never used with a desktop address other than its own', () => {
  const env = {COMPATIBLE_TTS_API_KEY: 'operator', COMPATIBLE_TTS_BASE_URL: 'https://operator.example/v1'}
  const resolve = (saved, settings, environment = env) => withoutForeignTtsKeys(resolveSecretConfiguration(saved, environment), settings, environment).compatibleTtsApiKey
  assert.equal(resolve({}, SAVED), '', 'another address')
  assert.equal(resolve({}, {}), '', 'the default address')
  assert.equal(resolve({}, {...SAVED, compatibleTtsBaseUrl: 'https://operator.example/v1/'}), 'operator')
  assert.equal(resolve({compatibleTtsApiKey: 'saved'}, SAVED), 'saved', 'a key saved in settings belongs to the settings address')
  assert.equal(resolve({}, SAVED, {COMPATIBLE_TTS_API_KEY: 'operator'}), 'operator', 'no address beside the key')
  assert.equal(resolve({}, {...SAVED, compatibleTtsBaseUrl: 'https://operator.example/v1//'}), 'operator', 'the same request either way')
  const dotenv = {COMPATIBLE_TTS_BASE_URL: SAVED.compatibleTtsBaseUrl}
  assert.equal(withoutForeignTtsKeys(resolveSecretConfiguration({}, env, dotenv), SAVED, env, dotenv).compatibleTtsApiKey, '', 'a shell key is not adopted by the dotenv address')
  const launch = capabilityEnvironment({...SAVED, pipelineMode: 'integrated'}, withoutForeignTtsKeys(resolveSecretConfiguration({}, env), SAVED, env), env)
  assert.equal(launch.COMPATIBLE_TTS_API_KEY, '', 'the launch masks the inherited value too')
})

test('runtime error codes pass through; anything else, including provider text, becomes speech_failed', async () => {
  for (const code of SPEECH_ERROR_CODES) {
    const {svc} = service({previewSpeech: async () => { throw Object.assign(new Error('provider said sk-secret'), {code}) }})
    assert.deepEqual(await svc.preview({}, 'hi'), {ok: false, code})
  }
  for (const error of [new Error('sk-secret'), Object.assign(new Error('x'), {code: 'ECONNRESET'}), 'string', null]) {
    const {svc} = service({previewSpeech: async () => { throw error }})
    assert.deepEqual(await svc.preview({}, 'hi'), {ok: false, code: 'speech_failed'})
  }
  const {svc} = service({savedWithSecrets: async () => { throw new Error('keychain locked') }})
  assert.deepEqual(await svc.preview({}, 'hi'), {ok: false, code: 'speech_failed'})
  assert.deepEqual(await service().svc.preview({cascadedTtsProvider: 'nope'}, 'hi'), {ok: false, code: 'speech_not_configured'})
})

test('one preview at a time: a new request or cancel aborts the old one, which answers cancelled', async () => {
  const pending = []
  const {svc} = service({previewSpeech: input => new Promise((resolve, reject) => {
    input.signal.addEventListener('abort', () => reject(Object.assign(new Error('aborted'), {name: 'AbortError'})))
    pending.push({input, resolve})
  })})
  const first = svc.preview({}, 'one')
  await new Promise(resolve => setImmediate(resolve))
  const second = svc.preview({}, 'two')
  assert.deepEqual(await first, {ok: false, code: 'cancelled'})
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(pending[0].input.signal.aborted, true);assert.equal(pending[1].input.signal.aborted, false)
  svc.cancel()
  assert.deepEqual(await second, {ok: false, code: 'cancelled'})
  // A late success from an aborted request is dropped.
  const third = svc.preview({}, 'three')
  await new Promise(resolve => setImmediate(resolve))
  svc.dispose()
  pending[2].resolve({pcm: new Uint8Array(2), sample_rate: 24000})
  assert.deepEqual(await third, {ok: false, code: 'cancelled'})
  svc.cancel()
})

test('main accepts previews only from the settings window and tears the preview down with it', async () => {
  const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')
  const start = source.indexOf("  ipcMain.handle('nova:settings:preview-voice'")
  const block = source.slice(start, source.indexOf("  ipcMain.handle('nova:settings:set'", start))
  const handlers = {}, calls = []
  const settingsWebContents = {}, settingsWindow = {webContents: settingsWebContents}
  const context = {voicePreview: {preview: async (...args) => { calls.push(['preview', ...args]); return {ok: true} }, cancel: () => calls.push(['cancel'])}, settingsWindow, ipcMain: {on: () => {}, handle: (channel, handler) => { handlers[channel] = handler }}}
  runInContext(block, createContext(context))
  const previewVoice = handlers['nova:settings:preview-voice'], cancel = handlers['nova:settings:cancel-preview-voice']
  assert.deepEqual(await previewVoice({sender: settingsWebContents}, {a: 1}, 'hi'), {ok: true})
  cancel({sender: settingsWebContents})
  assert.deepEqual(calls, [['preview', {a: 1}, 'hi'], ['cancel']])
  assert.throws(() => cancel({sender: {}}), /rejected/)
  await assert.rejects(async () => previewVoice({sender: {}}, {}, 'hi'), /rejected/)
  context.settingsWindow = null
  const closed = createContext({...context, settingsWindow: null})
  runInContext(block, closed)
  assert.throws(() => handlers['nova:settings:cancel-preview-voice']({sender: settingsWebContents}), /rejected/)
  assert.match(source, /window\.on\('closed', \(\) => \{\s*endVoiceprintRecording\(\)\s*voicePreview\.dispose\(\)/, 'closing the settings window cancels the preview')
  assert.match(source, /previewSpeech: input => import\('@nova-personal-agent\/runtime\/desktop'\)/)
  assert.doesNotMatch(block, /console\./, 'the preview never logs')
})
