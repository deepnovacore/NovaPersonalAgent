import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {once} from 'node:events'
import {existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs'
import {createServer} from 'node:http'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import test from 'node:test'
import tar from 'tar-stream'

import {assessModel, defaultLocalSelection, loadCatalog, validateCatalog} from '../src/main/local-models/catalog.mjs'
import {LocalModelManager, selectArchiveEntry} from '../src/main/local-models/manager.mjs'

const GIB = 1024 ** 3
const sha = bytes => createHash('sha256').update(bytes).digest('hex')
const temporary = () => mkdtempSync(join(tmpdir(), 'nova-local-models-'))

function catalogWith(files, extra = {}) {
  return validateCatalog({
    schema: 'nova.local-models',
    version: 1,
    models: [{
      id: 'test-llm', stage: 'llm', engine: 'llama.cpp', name: 'Test', tier: '1B', languages: ['zh'],
      license: {name: 'MIT', url: 'https://example.com/license'},
      capabilities: {taskExecution: 'experimental'},
      requirements: {macos: {minRamGB: 8, recommendedRamGB: 16}, ios: {minRamGB: 6, recommendedRamGB: 8}},
      files,
      ...extra,
    }],
  })
}

async function serve(routes) {
  const requests = []
  const server = createServer((request, response) => {
    requests.push({url: request.url, range: request.headers.range})
    const route = routes[request.url]
    if (!route) { response.writeHead(404); response.end(); return }
    if (route.fail) { response.destroy(); return }
    const body = route.body
    const match = /^bytes=(\d+)-$/.exec(request.headers.range ?? '')
    if (match && route.wrongRange) {
      // A broken mirror that answers a resume with the file's beginning.
      response.writeHead(206, {'content-length': body.length, 'content-range': `bytes 0-${body.length - 1}/${body.length}`})
      response.end(body)
    } else if (match && !route.ignoreRange) {
      const start = Number(match[1])
      response.writeHead(206, {'content-length': body.length - start, 'content-range': `bytes ${start}-${body.length - 1}/${body.length}`})
      response.end(body.subarray(start))
    } else {
      response.writeHead(200, {'content-length': body.length})
      response.end(body)
    }
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  const base = `http://127.0.0.1:${server.address().port}`
  return {base, requests, close: () => new Promise(done => server.close(done))}
}

// The manager accepts only https sources from the catalog; tests rewrite them to the local server.
const rewritingFetch = base => (url, init) => fetch(url.replace('https://models.test', base), init)

test('the shipped catalog validates and every LLM carries a vision projector', () => {
  const catalog = loadCatalog()
  assert.ok(catalog.models.length >= 9)
  for (const model of catalog.models.filter(model => model.stage === 'llm')) {
    assert.ok(model.files.some(file => file.role === 'mmproj'), model.id)
    assert.ok(model.files.every(file => file.sources.some(source => source.startsWith('https://modelscope.cn/'))), `${model.id} has a ModelScope mirror`)
  }
  for (const stage of ['llm', 'asr', 'tts']) assert.ok(catalog.models.some(model => model.stage === stage), stage)
})

test('catalog validation refuses unsafe sources and archive rules', () => {
  const file = {role: 'model', name: 'model.gguf', bytes: 1, sha256: 'a'.repeat(64), sources: ['http://example.com/model.gguf']}
  assert.throws(() => catalogWith([file]), /sources/)
  assert.throws(() => catalogWith([{...file, sources: ['https://example.com/m?token=1']}]), /sources/)
  assert.throws(() => catalogWith([{...file, role: 'archive', name: 'm.tar.bz2', sources: ['https://example.com/m'], extract: ['../x']}]), /extract/)
})

test('device assessment follows physical memory and refuses Intel Macs', () => {
  const [model] = catalogWith([{role: 'model', name: 'model.gguf', bytes: 1, sha256: 'a'.repeat(64), sources: ['https://example.com/m']}]).models
  assert.equal(assessModel(model, {platform: 'macos', ramBytes: 8 * GIB, arch: 'arm64'}), 'supported')
  assert.equal(assessModel(model, {platform: 'macos', ramBytes: 16 * GIB, arch: 'arm64'}), 'recommended')
  assert.equal(assessModel(model, {platform: 'macos', ramBytes: 4 * GIB, arch: 'arm64'}), 'unsupported')
  assert.equal(assessModel(model, {platform: 'macos', ramBytes: 64 * GIB, arch: 'x64'}), 'unsupported')
  assert.equal(assessModel(model, {platform: 'ios', ramBytes: 6 * GIB}), 'supported')
})

test('default selection prefers the largest recommended Chinese-first LLM and the standard speech models', () => {
  const catalog = loadCatalog()
  assert.deepEqual(defaultLocalSelection(catalog, {platform: 'macos', ramBytes: 32 * GIB, arch: 'arm64'}),
    {llm: 'qwen3.5-4b', asr: 'sensevoice-small-int8', tts: 'kokoro-zh-en-v1.1-int8'})
  assert.equal(defaultLocalSelection(catalog, {platform: 'macos', ramBytes: 8 * GIB, arch: 'arm64'}).llm, 'qwen3.5-2b')
})

test('archive entries drop the wrapper directory and never escape it', () => {
  assert.equal(selectArchiveEntry('pkg/model.int8.onnx', ['model.int8.onnx']), 'model.int8.onnx')
  assert.equal(selectArchiveEntry('pkg/tokenizer/vocab.json', ['tokenizer/']), 'tokenizer/vocab.json')
  assert.equal(selectArchiveEntry('pkg/test_wavs/a.wav', ['model.int8.onnx']), null)
  assert.equal(selectArchiveEntry('pkg/../etc/passwd', ['*']), null)
  assert.equal(selectArchiveEntry('pkg/espeak-ng-data/cmn_dict', ['*']), 'espeak-ng-data/cmn_dict')
})

test('a download resumes from its partial file and installs only after the checksum matches', async t => {
  const model = Buffer.alloc(300_000, 7)
  const mmproj = Buffer.from('projector')
  const server = await serve({'/model.gguf': {body: model}, '/mmproj.gguf': {body: mmproj}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([
    {role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model), sources: ['https://models.test/model.gguf']},
    {role: 'mmproj', name: 'mmproj.gguf', bytes: mmproj.length, sha256: sha(mmproj), sources: ['https://models.test/mmproj.gguf']},
  ])
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  const partial = resolve(root, '.partial', 'test-llm')
  const {mkdirSync} = await import('node:fs')
  mkdirSync(partial, {recursive: true})
  writeFileSync(resolve(partial, 'model.gguf.part'), model.subarray(0, 100_000))
  assert.equal((await manager.status('test-llm')).state, 'paused')

  const progress = []
  manager.on('progress', event => progress.push(event.receivedBytes))
  const files = await manager.download('test-llm')
  assert.equal(server.requests[0].range, 'bytes=100000-')
  assert.deepEqual(readFileSync(files.model), model)
  assert.deepEqual(readFileSync(files.mmproj), mmproj)
  assert.equal((await manager.status('test-llm')).state, 'installed')
  assert.equal(progress.at(-1), model.length + mmproj.length)
  assert.equal(existsSync(partial), false)
})

test('a server that ignores Range restarts the file instead of appending a duplicate prefix', async t => {
  const model = Buffer.alloc(50_000, 3)
  const server = await serve({'/model.gguf': {body: model, ignoreRange: true}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model), sources: ['https://models.test/model.gguf']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  const {mkdirSync} = await import('node:fs')
  mkdirSync(resolve(root, '.partial', 'test-llm'), {recursive: true})
  writeFileSync(resolve(root, '.partial', 'test-llm', 'model.gguf.part'), model.subarray(0, 20_000))
  const files = await manager.download('test-llm')
  assert.equal(statSync(files.model).size, model.length)
})

test('a failing mirror falls back to the next source', async t => {
  const model = Buffer.from('weights')
  const server = await serve({'/broken': {fail: true}, '/model.gguf': {body: model}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model),
    sources: ['https://models.test/broken', 'https://models.test/model.gguf']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  await manager.download('test-llm')
  assert.equal(manager.installed('test-llm'), true)
})

test('a mirror serving different bytes is discarded and the next source downloads from zero', async t => {
  const model = Buffer.alloc(40_000, 5)
  const server = await serve({'/stale': {body: Buffer.alloc(model.length, 6)}, '/model.gguf': {body: model}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model),
    sources: ['https://models.test/stale', 'https://models.test/model.gguf']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  const files = await manager.download('test-llm')
  assert.deepEqual(readFileSync(files.model), model)
  assert.equal(server.requests[1].range, undefined, 'the fallback source starts from byte zero')
})

test('a resume answered from the wrong offset never appends to the partial file', async t => {
  const model = Buffer.alloc(40_000, 9)
  const server = await serve({'/bad': {body: model, wrongRange: true}, '/model.gguf': {body: model}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model),
    sources: ['https://models.test/bad', 'https://models.test/model.gguf']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  const {mkdirSync} = await import('node:fs')
  mkdirSync(resolve(root, '.partial', 'test-llm'), {recursive: true})
  writeFileSync(resolve(root, '.partial', 'test-llm', 'model.gguf.part'), model.subarray(0, 10_000))
  const files = await manager.download('test-llm')
  assert.deepEqual(readFileSync(files.model), model)
})

test('a write failure rejects the download instead of escaping as an uncaught stream error', async t => {
  const model = Buffer.alloc(40_000, 1)
  const server = await serve({'/model.gguf': {body: model}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model), sources: ['https://models.test/model.gguf']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  const {mkdirSync} = await import('node:fs')
  // A directory where the partial file belongs makes every write fail.
  mkdirSync(resolve(root, '.partial', 'test-llm', 'model.gguf.part'), {recursive: true})
  await assert.rejects(manager.download('test-llm'), {code: 'download_failed'})
  assert.equal((await manager.status('test-llm')).state, 'error')
})

test('a download is refused while the same model is being removed', async t => {
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: 1, sha256: 'c'.repeat(64), sources: ['https://models.test/m']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: () => assert.fail('no request')})
  const removal = manager.remove('test-llm')
  await assert.rejects(manager.download('test-llm'), {code: 'busy'})
  await removal
})

test('a checksum mismatch deletes the partial file and reports an error state', async t => {
  const model = Buffer.from('tampered')
  const server = await serve({'/model.gguf': {body: model}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: 'b'.repeat(64), sources: ['https://models.test/model.gguf']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  await assert.rejects(manager.download('test-llm'), {code: 'checksum_mismatch'})
  const status = await manager.status('test-llm')
  assert.equal(status.state, 'error')
  assert.equal(status.receivedBytes, 0)
  assert.equal(existsSync(resolve(root, 'test-llm')), false)
})

test('downloads refuse to start without enough free disk space', async t => {
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: 4 * GIB, sha256: 'c'.repeat(64), sources: ['https://models.test/m']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: () => assert.fail('no request'), statfs: async () => ({bavail: 1024, bsize: 4096})})
  await assert.rejects(manager.download('test-llm'), {code: 'insufficient_space'})
})

test('archives extract selected entries and remove deletes everything', async t => {
  const pack = tar.pack()
  pack.entry({name: 'pkg/model.int8.onnx'}, 'onnx')
  pack.entry({name: 'pkg/tokens.txt'}, 'tokens')
  pack.entry({name: 'pkg/test_wavs/zh.wav'}, 'wav')
  pack.finalize()
  const chunks = []
  for await (const chunk of pack) chunks.push(chunk)
  const compressed = spawnSync('bzip2', ['-c'], {input: Buffer.concat(chunks)})
  assert.equal(compressed.status, 0)
  const archive = compressed.stdout
  const server = await serve({'/asr.tar.bz2': {body: archive}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = validateCatalog({schema: 'nova.local-models', version: 1, models: [{
    id: 'test-asr', stage: 'asr', engine: 'sherpa-onnx', name: 'ASR', tier: '标准', languages: ['zh'],
    license: {name: 'MIT', url: 'https://example.com/l'}, capabilities: {},
    requirements: {macos: {minRamGB: 8, recommendedRamGB: 8}, ios: {minRamGB: 4, recommendedRamGB: 4}},
    files: [{role: 'archive', name: 'asr.tar.bz2', bytes: archive.length, sha256: sha(archive), sources: ['https://models.test/asr.tar.bz2'], extract: ['model.int8.onnx', 'tokens.txt']}],
  }]})
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  const files = await manager.download('test-asr')
  assert.equal(readFileSync(resolve(files.archive, 'tokens.txt'), 'utf8'), 'tokens')
  assert.equal(existsSync(resolve(files.archive, 'test_wavs')), false)
  await manager.remove('test-asr')
  assert.equal((await manager.status('test-asr')).state, 'absent')
})

import {applyLocalModelEnvironment, localLlmRequired, localModelConflict, normalizeLocalModels} from '../src/main/local-models/settings.mjs'
import {normalizeSettings, publicSettings} from '../src/main/settings-store.mjs'
import {LlamaServerSupervisor, llamaServerArguments} from '../src/main/local-models/llama-server.mjs'
import {EventEmitter} from 'node:events'

const ENDPOINT = Object.freeze({baseUrl: 'http://127.0.0.1:41234/v1', apiKey: 'k'.repeat(48), model: 'qwen3.5-4b'})

test('local model settings normalize against the catalog and default to the cloud', () => {
  const settings = normalizeSettings({})
  assert.equal(settings.modelService, 'cloud')
  assert.deepEqual(settings.localModels.stages, {task: 'local', support: 'local'})
  const local = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b', asr: 'qwen3.5-4b', stages: {task: 'cloud', support: 'bogus'}}})
  assert.equal(local.localModels.llm, 'qwen3.5-4b')
  assert.equal(local.localModels.asr, '', 'an LLM id cannot fill the ASR slot')
  assert.deepEqual(local.localModels.stages, {task: 'cloud', support: 'local'})
  assert.equal(normalizeSettings({modelService: 'gpu'}, local).modelService, 'local')
  assert.equal(normalizeLocalModels({llm: 'missing-model'}, {llm: 'qwen3.5-2b'}).llm, 'qwen3.5-2b')
  assert.equal(publicSettings(local).localModels.llm, 'qwen3.5-4b')
  assert.equal(localLlmRequired(local), true)
  assert.equal(localLlmRequired({...local, modelService: 'cloud'}), false)
})

test('the local environment routes selected lanes to the loopback llama-server', () => {
  const settings = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b'}})
  const env = applyLocalModelEnvironment({CASCADE_LLM_PROVIDER: 'deepseek', MODEL_ROUTES: JSON.stringify({watch: {provider: 'qwen', model: 'qwen-vl'}})}, settings, ENDPOINT)
  assert.equal(env.CASCADE_LLM_PROVIDER, 'self-hosted')
  assert.equal(env.CASCADE_LLM_MODEL, 'qwen3.5-4b')
  assert.equal(env.SELF_HOSTED_LLM_BASE_URL, ENDPOINT.baseUrl)
  assert.equal(env.SELF_HOSTED_LLM_API_KEY, ENDPOINT.apiKey)
  const routes = JSON.parse(env.MODEL_ROUTES)
  assert.deepEqual(routes.conversationText, {provider: 'self-hosted', model: 'qwen3.5-4b'})
  assert.deepEqual(routes.compressor, {provider: 'self-hosted', model: 'qwen3.5-4b'})
  assert.deepEqual(routes.watch, {provider: 'qwen', model: 'qwen-vl'}, 'lanes without a local engine keep their cloud route')
})

test('cloud stages and the cloud service leave the environment untouched', () => {
  const taskCloud = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b', stages: {task: 'cloud'}}})
  const env = applyLocalModelEnvironment({CASCADE_LLM_PROVIDER: 'deepseek'}, taskCloud, ENDPOINT)
  assert.equal(env.CASCADE_LLM_PROVIDER, 'deepseek')
  assert.equal(JSON.parse(env.MODEL_ROUTES).conversationText, undefined)
  assert.deepEqual(JSON.parse(env.MODEL_ROUTES).support, {provider: 'self-hosted', model: 'qwen3.5-4b'})
  const cloud = applyLocalModelEnvironment({CASCADE_LLM_PROVIDER: 'deepseek'}, normalizeSettings({localModels: {llm: 'qwen3.5-4b'}}), ENDPOINT)
  assert.deepEqual(cloud, {CASCADE_LLM_PROVIDER: 'deepseek'})
})

test('an unavailable local engine fails visibly instead of falling back to a paid provider', () => {
  const settings = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b'}})
  const env = applyLocalModelEnvironment({CASCADE_LLM_PROVIDER: 'deepseek', SELF_HOSTED_LLM_API_KEY: 'stored'}, settings, null)
  assert.equal(env.CASCADE_LLM_PROVIDER, 'self-hosted')
  assert.equal(env.SELF_HOSTED_LLM_BASE_URL, '')
  assert.equal(Object.hasOwn(env, 'SELF_HOSTED_LLM_API_KEY'), false)
})

test('in a Host Space the local lanes are merged over the Space routes', () => {
  const settings = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b', stages: {support: 'cloud'}}})
  const hostRoutes = {conversationText: {provider: 'deepseek', model: 'deepseek-chat'}, support: {provider: 'qwen', model: 'qwen-plus'}}
  const env = applyLocalModelEnvironment({NOVA_SPACE_HOST_CONFIG: '/x/config.json'}, settings, ENDPOINT, {hostRoutes})
  const routes = JSON.parse(env.MODEL_ROUTES)
  assert.deepEqual(routes.conversationText, {provider: 'self-hosted', model: 'qwen3.5-4b'}, 'the Space route no longer outranks the local choice')
  assert.deepEqual(routes.support, hostRoutes.support)
  const unreadable = applyLocalModelEnvironment({NOVA_SPACE_HOST_CONFIG: '/x/config.json'}, settings, ENDPOINT, {hostRoutes: null})
  assert.equal(unreadable.MODEL_ROUTES, undefined, 'a damaged Space document is left for the runtime to report')
})

test('a lane left on a remote self-hosted deployment conflicts with local lanes', () => {
  const supportOnly = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b', stages: {task: 'cloud'}}})
  const remote = {SELF_HOSTED_LLM_BASE_URL: 'https://llm.example.com/v1', CASCADE_LLM_PROVIDER: 'self-hosted'}
  assert.deepEqual(localModelConflict(remote, supportOnly), {code: 'self_hosted_conflict', lanes: ['conversationText']})
  const routed = {SELF_HOSTED_LLM_BASE_URL: 'https://llm.example.com/v1', MODEL_ROUTES: JSON.stringify({watch: {provider: 'self-hosted', model: 'vl'}})}
  assert.deepEqual(localModelConflict(routed, normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b'}})).lanes, ['watch'])
  assert.equal(localModelConflict({CASCADE_LLM_PROVIDER: 'self-hosted'}, supportOnly), null, 'no remote deployment is configured')
  assert.equal(localModelConflict({...remote, CASCADE_LLM_PROVIDER: 'deepseek'}, supportOnly), null)
  assert.equal(localModelConflict(remote, normalizeSettings({localModels: {llm: 'qwen3.5-4b'}})), null, 'the cloud service never conflicts')
})

test('llama-server runs on loopback with a bearer key, Jinja tool templates and the vision projector', () => {
  const args = llamaServerArguments({port: 4000, apiKeyFile: '/keys/a.key', modelId: 'm', files: {model: '/m.gguf', mmproj: '/p.gguf'}, contextTokens: 8192})
  const value = flag => args[args.indexOf(flag) + 1]
  assert.equal(value('--host'), '127.0.0.1')
  assert.equal(value('--api-key-file'), '/keys/a.key')
  assert.equal(args.includes('--api-key'), false, 'the key never appears in the process list')
  assert.equal(value('--mmproj'), '/p.gguf')
  assert.ok(args.includes('--jinja'))
})

function fakeChild() {
  const child = new EventEmitter()
  child.stdout = new EventEmitter(); child.stderr = new EventEmitter()
  child.exitCode = null; child.signalCode = null
  child.kill = signal => { child.signalCode = signal; queueMicrotask(() => child.emit('exit', null, signal)) }
  return child
}

test('the supervisor reuses a ready server and restarts it for a different model', async t => {
  const spawned = []
  const keyDirectory = temporary()
  t.after(() => rmSync(keyDirectory, {recursive: true, force: true}))
  const supervisor = new LlamaServerSupervisor({
    binary: '/bin/llama-server',
    keyDirectory,
    spawnImpl: (binary, args) => {
      const child = fakeChild()
      spawned.push({args, child, key: readFileSync(args[args.indexOf('--api-key-file') + 1], 'utf8').trim()})
      return child
    },
    fetchImpl: async () => ({ok: true}),
    portImpl: async () => 40000 + spawned.length,
  })
  const files = {model: '/a.gguf', mmproj: '/a-mm.gguf'}
  const first = await supervisor.ensure({modelId: 'a', files})
  assert.equal(first.baseUrl, 'http://127.0.0.1:40000/v1')
  assert.equal(spawned[0].key, first.apiKey)
  const {readdirSync} = await import('node:fs')
  assert.deepEqual(readdirSync(keyDirectory), [], 'the key file is removed once the server is ready')
  assert.equal(await supervisor.ensure({modelId: 'a', files}), first)
  assert.equal(spawned.length, 1)
  const second = await supervisor.ensure({modelId: 'b', files: {model: '/b.gguf'}})
  assert.equal(spawned.length, 2)
  assert.equal(spawned[0].child.signalCode, 'SIGTERM')
  assert.notEqual(second.apiKey, first.apiKey)
  await supervisor.stop()
  assert.equal(supervisor.endpoint, null)
})

test('stop() abandons a start that has not spawned yet', async t => {
  const keyDirectory = temporary()
  t.after(() => rmSync(keyDirectory, {recursive: true, force: true}))
  let releasePort, spawned = 0
  const supervisor = new LlamaServerSupervisor({
    binary: '/bin/llama-server',
    keyDirectory,
    spawnImpl: () => { spawned++; return fakeChild() },
    fetchImpl: async () => ({ok: true}),
    portImpl: () => new Promise(done => { releasePort = () => done(40200) }),
  })
  const starting = supervisor.ensure({modelId: 'a', files: {model: '/a.gguf'}})
  await new Promise(done => setImmediate(done))
  await supervisor.stop()
  releasePort()
  await assert.rejects(starting, {code: 'engine_stopped'})
  assert.equal(spawned, 0)
  assert.equal(supervisor.endpoint, null)
})

test('a server that exits while loading reports engine_exited with its recent log', async t => {
  const keyDirectory = temporary()
  t.after(() => rmSync(keyDirectory, {recursive: true, force: true}))
  const supervisor = new LlamaServerSupervisor({
    binary: '/bin/llama-server',
    keyDirectory,
    spawnImpl: () => { const child = fakeChild(); setTimeout(() => { child.stderr.emit('data', 'failed to load model'); child.emit('exit', 1, null) }, 5); return child },
    fetchImpl: async () => { throw new Error('connection refused') },
    portImpl: async () => 40100,
  })
  await assert.rejects(supervisor.ensure({modelId: 'a', files: {model: '/a.gguf'}}), error => error.code === 'engine_exited' && error.log.includes('failed to load model'))
})
