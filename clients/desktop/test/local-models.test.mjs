import assert from 'node:assert/strict'
import {spawn, spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {once} from 'node:events'
import {existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync} from 'node:fs'
import {createServer} from 'node:http'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import test from 'node:test'
import tar from 'tar-stream'

import {assessModel, defaultLocalSelection, loadCatalog, loadDesktopCatalog, modelDownloadBytes, validateCatalog} from '../src/main/local-models/catalog.mjs'
import {LocalModelManager, orderSources, partFileName, selectArchiveEntry} from '../src/main/local-models/manager.mjs'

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
      // ModelScope answers Range requests for small files with 200 plus Content-Range.
      response.writeHead(route.rangeStatus ?? 206, {'content-length': body.length - start, 'content-range': `bytes ${start}-${body.length - 1}/${body.length}`})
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

test('the shipped catalog validates and every llama.cpp LLM carries a vision projector', () => {
  const catalog = loadCatalog()
  assert.ok(catalog.models.length >= 9)
  for (const model of catalog.models.filter(model => model.engine === 'llama.cpp')) {
    assert.ok(model.files.some(file => file.role === 'mmproj'), model.id)
    assert.ok(model.files.every(file => file.sources.some(source => source.startsWith('https://modelscope.cn/'))), `${model.id} has a ModelScope mirror`)
    assert.ok(model.files.every(file => file.sources.some(source => source.startsWith('https://huggingface.co/'))), `${model.id} has a Hugging Face mirror`)
  }
  for (const stage of ['llm', 'asr', 'tts']) assert.ok(catalog.models.some(model => model.stage === stage), stage)
})

test('the MLX entry is for iOS only: mirrored per file and invisible to the desktop', () => {
  const mlx = loadCatalog().models.find(model => model.id === 'qwen3.5-2b-mlx')
  assert.equal(mlx.engine, 'mlx')
  assert.equal(mlx.runtime.contextTokens, 4096)
  assert.deepEqual(mlx.files.map(file => file.role), ['model', 'config', 'template', 'tokenizer', 'tokenizer-config'])
  for (const file of mlx.files) {
    assert.deepEqual(file.sources, [
      `https://modelscope.cn/models/mlx-community/Qwen3.5-2B-6bit/resolve/master/${file.name}`,
      `https://huggingface.co/mlx-community/Qwen3.5-2B-6bit/resolve/ba2bcf03dd5b502646de7e32b003cf538f2ca4d6/${file.name}`,
    ])
  }
  const desktop = loadDesktopCatalog()
  assert.ok(desktop.models.every(model => model.engine !== 'mlx'))
  assert.equal(desktop.models.length, loadCatalog().models.filter(model => model.engine !== 'mlx').length)
  for (const ramGB of [8, 16, 64]) {
    assert.notEqual(defaultLocalSelection(desktop, {platform: 'macos', ramBytes: ramGB * GIB, arch: 'arm64'}).llm, 'qwen3.5-2b-mlx')
  }
  const manager = new LocalModelManager({root: '/nonexistent', catalog: desktop})
  assert.throws(() => manager.model('qwen3.5-2b-mlx'), {code: 'unknown_model'})
  assert.equal(normalizeLocalModels({llm: 'qwen3.5-2b-mlx'}).llm, '')
})

test('catalog validation refuses unsafe sources and archive rules', () => {
  const file = {role: 'model', name: 'model.gguf', bytes: 1, sha256: 'a'.repeat(64), sources: ['http://example.com/model.gguf']}
  assert.throws(() => catalogWith([file]), /sources/)
  assert.throws(() => catalogWith([{...file, sources: ['https://example.com/m?token=1']}]), /sources/)
  assert.throws(() => catalogWith([{...file, role: 'archive', name: 'm.tar.bz2', sources: ['https://example.com/m'], extract: ['../x']}]), /extract/)
})

test('Android additions are validated but never change what the desktop downloads', () => {
  const file = role => ({role, name: `${role}.gguf`, bytes: 10, sha256: 'a'.repeat(64), sources: ['https://example.com/m']})
  const files = [file('model'), file('mmproj')]
  const requirements = {macos: {minRamGB: 8, recommendedRamGB: 16}, ios: {minRamGB: 6, recommendedRamGB: 8}, android: {minRamGB: 4, recommendedRamGB: 6}}
  const catalog = catalogWith(files, {requirements, android: {imageMaxTokens: 256}})
  assert.deepEqual(catalog.models[0].files, files)
  assert.throws(() => catalogWith(files, {android: {imageMaxTokens: 256}}), /requirements/)
  assert.throws(() => catalogWith(files, {requirements: {...requirements, android: {minRamGB: 6, recommendedRamGB: 4}}}), /requirements/)
  assert.throws(() => catalogWith(files, {requirements, android: {imageMaxTokens: 8}}), /imageMaxTokens/)
  assert.throws(() => catalogWith(files, {requirements, android: {files: []}}), /android/)

  // The shipped entries: the desktop still downloads the same projector as before.
  const shipped = loadCatalog().models.find(model => model.id === 'qwen3.5-0.8b')
  assert.equal(shipped.files.find(entry => entry.role === 'mmproj').bytes, 204987232)
  assert.equal(shipped.android.imageMaxTokens, 256)
  assert.equal(modelDownloadBytes(shipped), 532517120 + 204987232)
})

test('device assessment follows physical memory and refuses Intel Macs', () => {
  const [model] = catalogWith([{role: 'model', name: 'model.gguf', bytes: 1, sha256: 'a'.repeat(64), sources: ['https://example.com/m']}]).models
  assert.equal(assessModel(model, {platform: 'macos', ramBytes: 8 * GIB, arch: 'arm64'}), 'supported')
  assert.equal(assessModel(model, {platform: 'macos', ramBytes: 16 * GIB, arch: 'arm64'}), 'recommended')
  assert.equal(assessModel(model, {platform: 'macos', ramBytes: 4 * GIB, arch: 'arm64'}), 'unsupported')
  assert.equal(assessModel(model, {platform: 'macos', ramBytes: 64 * GIB, arch: 'x64'}), 'unsupported')
  assert.equal(assessModel(model, {platform: 'ios', ramBytes: 6 * GIB}), 'supported')
  // A "6 GB" iPhone reports about 5.5 GiB.
  assert.equal(assessModel(model, {platform: 'ios', ramBytes: 5905580032}), 'supported')
})

test('default selection prefers the largest recommended Chinese-first LLM and the standard speech models', () => {
  const catalog = loadDesktopCatalog()
  assert.deepEqual(defaultLocalSelection(catalog, {platform: 'macos', ramBytes: 32 * GIB, arch: 'arm64'}),
    {llm: 'qwen3.5-4b', asr: 'sensevoice-small-int8', tts: 'kokoro-zh-en-v1.1-int8'})
  assert.equal(defaultLocalSelection(catalog, {platform: 'macos', ramBytes: 8 * GIB, arch: 'arm64'}).llm, 'qwen3.5-2b')
  const failed = catalog.models.filter(model => model.capabilities?.taskExecution === 'unsupported').map(model => model.id)
  assert.deepEqual(failed.sort(), ['qwen3.5-0.8b'])
  // The largest tier that fits is skipped once it fails the task evaluation.
  const demoted = {...catalog, models: catalog.models.map(model => model.id === 'qwen3.5-4b' ? {...model, capabilities: {...model.capabilities, taskExecution: 'unsupported'}} : model)}
  const fallback = defaultLocalSelection(demoted, {platform: 'macos', ramBytes: 32 * GIB, arch: 'arm64'}).llm
  assert.ok(fallback, 'a smaller tier is chosen instead')
  assert.notEqual(fallback, 'qwen3.5-4b', 'a tier that failed the task evaluation is never the default')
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
  writeFileSync(resolve(partial, partFileName(catalog.models[0].files[0])), model.subarray(0, 100_000))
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
  writeFileSync(resolve(root, '.partial', 'test-llm', partFileName(catalog.models[0].files[0])), model.subarray(0, 20_000))
  const files = await manager.download('test-llm')
  assert.equal(statSync(files.model).size, model.length)
})

test('a 200 response that carries Content-Range resumes instead of overwriting the partial file', async t => {
  const model = Buffer.from(Array.from({length: 50_000}, (_, index) => index % 251))
  const server = await serve({'/model.gguf': {body: model, rangeStatus: 200}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model), sources: ['https://models.test/model.gguf']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  const {mkdirSync} = await import('node:fs')
  mkdirSync(resolve(root, '.partial', 'test-llm'), {recursive: true})
  writeFileSync(resolve(root, '.partial', 'test-llm', partFileName(catalog.models[0].files[0])), model.subarray(0, 20_000))
  const files = await manager.download('test-llm')
  assert.deepEqual(readFileSync(files.model), model)
  assert.equal(server.requests.length, 1)
})

test('every sherpa-onnx file has a mirror reachable from mainland China', () => {
  for (const model of loadCatalog().models.filter(model => model.engine === 'sherpa-onnx')) {
    // No byte-identical ModelScope copy of the Matcha or SenseVoice archives exists yet; neither is a default model.
    for (const file of model.files.filter(file => !(['matcha-zh-en', 'sensevoice-small-int8'].includes(model.id) && file.role === 'archive'))) {
      assert.ok(file.sources.some(source => source.startsWith('https://modelscope.cn/')), `${model.id} ${file.name}`)
    }
  }
})

test('mirrors are ordered by interface language and keep the others as fallbacks', () => {
  const sources = ['https://modelscope.cn/m', 'https://huggingface.co/m', 'https://github.com/m']
  assert.deepEqual(orderSources(sources, 'zh-CN'), sources)
  assert.deepEqual(orderSources(sources, 'en'), ['https://huggingface.co/m', 'https://modelscope.cn/m', 'https://github.com/m'])
  assert.deepEqual(orderSources(['https://github.com/a.tar.bz2'], 'en'), ['https://github.com/a.tar.bz2'])
})

test('an English interface downloads from Hugging Face first', async t => {
  const model = Buffer.from('weights')
  const server = await serve({'/ms/model.gguf': {body: model}, '/hf/model.gguf': {body: model}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model),
    sources: ['https://modelscope.cn/ms/model.gguf', 'https://huggingface.co/hf/model.gguf']}])
  const fetchImpl = (url, init) => fetch(url.replace(/^https:\/\/(modelscope\.cn|huggingface\.co)/, server.base), init)
  await new LocalModelManager({root, catalog, fetchImpl, language: () => 'en'}).download('test-llm')
  assert.deepEqual(server.requests.map(request => request.url), ['/hf/model.gguf'])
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
  writeFileSync(resolve(root, '.partial', 'test-llm', partFileName(catalog.models[0].files[0])), model.subarray(0, 10_000))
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
  mkdirSync(resolve(root, '.partial', 'test-llm', partFileName(catalog.models[0].files[0])), {recursive: true})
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

test('a part kept for other weights is discarded instead of resumed', async t => {
  const model = Buffer.alloc(30_000, 5)
  const server = await serve({'/model.gguf': {body: model}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model), sources: ['https://models.test/model.gguf']}])
  const partial = resolve(root, '.partial', 'test-llm')
  const {mkdirSync} = await import('node:fs')
  mkdirSync(partial, {recursive: true})
  // Bytes of an earlier quant: a legacy unpinned part and one pinned to another digest.
  writeFileSync(resolve(partial, 'model.gguf.part'), Buffer.alloc(10_000, 1))
  writeFileSync(resolve(partial, partFileName({name: 'model.gguf', sha256: 'd'.repeat(64)})), Buffer.alloc(10_000, 1))
  const manager = new LocalModelManager({root, catalog, fetchImpl: rewritingFetch(server.base)})
  assert.equal((await manager.status('test-llm')).state, 'absent')
  const files = await manager.download('test-llm')
  assert.equal(server.requests[0].range, undefined)
  assert.deepEqual(readFileSync(files.model), model)
})

test('a download the catalog has re-pinned stays usable and reads as updatable', async t => {
  const model = Buffer.from('old weights')
  const server = await serve({'/model.gguf': {body: model}})
  t.after(server.close)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const entry = {role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model), sources: ['https://models.test/model.gguf']}
  await new LocalModelManager({root, catalog: catalogWith([entry]), fetchImpl: rewritingFetch(server.base)}).download('test-llm')
  const manager = new LocalModelManager({root, catalog: catalogWith([{...entry, sha256: 'e'.repeat(64)}]), fetchImpl: () => assert.fail('no request')})
  assert.equal(manager.installed('test-llm'), false)
  assert.equal(manager.outdated('test-llm'), true)
  assert.equal(manager.runnable('test-llm'), true)
  assert.deepEqual(readFileSync(manager.installedFiles('test-llm').model), model)
  assert.deepEqual(await manager.status('test-llm'), {id: 'test-llm', state: 'absent', receivedBytes: 0, totalBytes: model.length, outdated: true})
  assert.ok((await manager.usage()).installedBytes > 0)
})

test('a model dropped from the catalog is counted and can be deleted', async t => {
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const {mkdirSync} = await import('node:fs')
  mkdirSync(resolve(root, 'gone-llm'), {recursive: true})
  writeFileSync(resolve(root, 'gone-llm', '.nova-installed.json'), JSON.stringify({id: 'gone-llm', files: {'model.gguf': 'a'.repeat(64)}}))
  writeFileSync(resolve(root, 'gone-llm', 'model.gguf'), Buffer.alloc(1000))
  mkdirSync(resolve(root, '.partial', 'gone-llm'), {recursive: true})
  writeFileSync(resolve(root, '.partial', 'gone-llm', 'mmproj.gguf.part'), Buffer.alloc(24))
  // A directory this manager did not write is never offered for deletion.
  mkdirSync(resolve(root, 'unrelated'), {recursive: true})
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: 1, sha256: 'c'.repeat(64), sources: ['https://models.test/m']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: () => assert.fail('no request')})
  const usage = await manager.usage()
  assert.deepEqual(usage.orphans, [{id: 'gone-llm', bytes: 1024 + JSON.stringify({id: 'gone-llm', files: {'model.gguf': 'a'.repeat(64)}}).length}])
  assert.equal(usage.installedBytes, usage.orphans[0].bytes)
  await assert.rejects(manager.remove('unrelated'), {code: 'unknown_model'})
  await manager.remove('gone-llm')
  assert.equal(existsSync(resolve(root, 'gone-llm')), false)
  assert.equal(existsSync(resolve(root, '.partial', 'gone-llm')), false)
  assert.deepEqual((await manager.usage()).orphans, [])
})

test('deleting an orphaned partial download leaves an unmarked same-named directory alone', async t => {
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const {mkdirSync} = await import('node:fs')
  mkdirSync(resolve(root, '.partial', 'keep-me'), {recursive: true})
  writeFileSync(resolve(root, '.partial', 'keep-me', 'model.gguf.part'), Buffer.alloc(24))
  // Same name, but no install marker: not this manager's directory.
  mkdirSync(resolve(root, 'keep-me'), {recursive: true})
  writeFileSync(resolve(root, 'keep-me', 'notes.txt'), 'user data')
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: 1, sha256: 'c'.repeat(64), sources: ['https://models.test/m']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: () => assert.fail('no request')})
  assert.deepEqual((await manager.usage()).orphans, [{id: 'keep-me', bytes: 24}])
  await manager.remove('keep-me')
  assert.equal(existsSync(resolve(root, '.partial', 'keep-me')), false)
  assert.equal(readFileSync(resolve(root, 'keep-me', 'notes.txt'), 'utf8'), 'user data')
  for (const id of ['..', '.partial', '../x', 'a/b', '']) await assert.rejects(manager.remove(id), {code: 'unknown_model'})
  assert.ok(existsSync(root))
})

import {applyLocalModelEnvironment, configureLocalEnvironment, localLlmRequired, localModelConflict, normalizeLocalModels} from '../src/main/local-models/settings.mjs'
import {normalizeSettings, publicSettings} from '../src/main/settings-store.mjs'
import {LlamaServerSupervisor, engineFailureReason, llamaServerArguments, sweepStaleServers} from '../src/main/local-models/llama-server.mjs'
import {createLocalModelService} from '../src/main/local-models/service.mjs'
import {completeConfiguredExperience} from '../src/main/experience-model.mjs'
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
  assert.equal(env.CONVERSATION_TOOL_PROFILE, 'local', 'a local conversation model gets the local tool set')
})

test('cloud stages and the cloud service leave the environment untouched', () => {
  const taskCloud = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b', stages: {task: 'cloud'}}})
  const env = applyLocalModelEnvironment({CASCADE_LLM_PROVIDER: 'deepseek'}, taskCloud, ENDPOINT)
  assert.equal(env.CASCADE_LLM_PROVIDER, 'deepseek')
  assert.equal(JSON.parse(env.MODEL_ROUTES).conversationText, undefined)
  assert.deepEqual(JSON.parse(env.MODEL_ROUTES).support, {provider: 'self-hosted', model: 'qwen3.5-4b'})
  assert.equal(env.CONVERSATION_TOOL_PROFILE, undefined, 'a cloud conversation model keeps the full tool set')
  const cloud = applyLocalModelEnvironment({CASCADE_LLM_PROVIDER: 'deepseek', CONVERSATION_TOOL_PROFILE: 'local'}, normalizeSettings({localModels: {llm: 'qwen3.5-4b'}}), ENDPOINT)
  assert.deepEqual(cloud, {CASCADE_LLM_PROVIDER: 'deepseek'}, 'an inherited profile does not outlive local mode')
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
  assert.deepEqual(localModelConflict({CASCADE_LLM_PROVIDER: 'self-hosted'}, supportOnly)?.lanes, ['conversationText'], 'a missing remote address must not become the local engine')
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

function fakeChild(args) {
  const child = new EventEmitter()
  // Like llama-server, it says which address it listens on once the model is loaded.
  if (args) queueMicrotask(() => { child.stderr.emit('data', 'srv  server_on_li: listening on http://127.'); child.stderr.emit('data', `0.0.1:${args[args.indexOf('--port') + 1]}\n`) })
  // No process has this pid; only its presence matters (a failed spawn has none).
  child.pid = 2 ** 30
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
      const child = fakeChild(args)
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
  assert.deepEqual(readdirSync(keyDirectory).filter(name => name.endsWith('.key')), [], 'the key file is removed once the server is ready')
  assert.equal(await supervisor.ensure({modelId: 'a', files}), first)
  assert.equal(spawned.length, 1)
  // Same id and paths, new bytes (an update installed in place): the old weights must not keep serving.
  const updated = await supervisor.ensure({modelId: 'a', files, revision: 'new-sha'})
  assert.equal(spawned.length, 2)
  assert.equal(spawned[0].child.signalCode, 'SIGTERM')
  assert.equal(await supervisor.ensure({modelId: 'a', files, revision: 'new-sha'}), updated)
  assert.equal(spawned.length, 2)
  const second = await supervisor.ensure({modelId: 'b', files: {model: '/b.gguf'}})
  assert.equal(spawned.length, 3)
  assert.equal(spawned[1].child.signalCode, 'SIGTERM')
  assert.notEqual(second.apiKey, updated.apiKey)
  await supervisor.stop()
  assert.equal(supervisor.endpoint, null)
  assert.deepEqual(readdirSync(keyDirectory), [])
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

test('a conversation moved to the local engine leaves unset cloud lanes on their own provider', async () => {
  const settings = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b', stages: {support: 'cloud'}}})
  const implicit = {support: {provider: 'qwen', model: 'qwen-flash'}, fast: {provider: 'qwen', model: 'qwen-flash'}, compressor: {provider: 'qwen', model: 'qwen-flash'}, watch: {provider: 'qwen', model: 'qwen3-vl-plus'}}
  const loaded = []
  const loadRuntime = async () => ({loadSettings: (env, text) => { loaded.push([env, text]); return 'settings' }, implicitModelRoutes: value => { assert.equal(value, 'settings'); return implicit }})
  const explicit = {support: {provider: 'deepseek', model: 'deepseek-flash'}, fast: null}
  const base = {CASCADE_LLM_PROVIDER: 'qwen', CASCADE_LLM_MODEL: 'qwen3.8-flash', MODEL_ROUTES: JSON.stringify(explicit)}
  const env = await configureLocalEnvironment({...base}, settings, {loadRuntime, engine: async ({blocked}) => { assert.equal(blocked, undefined); return ENDPOINT }})
  assert.equal(loaded[0][0].CASCADE_LLM_PROVIDER, 'qwen', 'read before the conversation moves')
  assert.equal(loaded[0][1], true)
  const routes = JSON.parse(env.MODEL_ROUTES)
  assert.deepEqual(routes.conversationText, {provider: 'self-hosted', model: 'qwen3.5-4b'})
  assert.deepEqual(routes.support, explicit.support, 'an explicit route wins')
  for (const lane of ['fast', 'compressor', 'watch']) assert.deepEqual(routes[lane], implicit[lane], lane)
  assert.equal(env.LOCAL_ENGINE_BASE_URL, ENDPOINT.baseUrl)

  const everything = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b'}})
  const all = JSON.parse((await configureLocalEnvironment({...base}, everything, {loadRuntime, engine: async () => ENDPOINT})).MODEL_ROUTES)
  for (const lane of ['support', 'fast', 'compressor']) assert.equal(all[lane].provider, 'self-hosted', lane)

  const unpinnable = await configureLocalEnvironment({...base, WATCH_MODEL: 'custom-vision'}, settings, {loadRuntime: async () => ({loadSettings: () => null, implicitModelRoutes: () => ({support: implicit.support})}), engine: async () => ENDPOINT})
  assert.equal(unpinnable.WATCH_MODEL, undefined, 'a watch lane that follows the conversation does not keep a cloud model name')

  for (const MODEL_ROUTES of ['{"support":', '[]']) {
    const broken = await configureLocalEnvironment({...base, MODEL_ROUTES}, settings, {loadRuntime, engine: async () => ENDPOINT})
    assert.equal(broken.MODEL_ROUTES, MODEL_ROUTES, 'the runtime reports routes it cannot read')
  }

  const taskCloud = normalizeSettings({modelService: 'local', localModels: {llm: 'qwen3.5-4b', stages: {task: 'cloud'}}})
  const cloudTask = await configureLocalEnvironment({...base}, taskCloud, {loadRuntime: () => assert.fail('nothing to pin'), engine: async () => ENDPOINT})
  assert.equal(JSON.parse(cloudTask.MODEL_ROUTES).watch, undefined)
  assert.equal(cloudTask.LOCAL_ENGINE_BASE_URL, ENDPOINT.baseUrl, 'support work reaches the engine too')

  let blockedBy
  const remote = {support: {provider: 'self-hosted', model: 'remote'}}
  const conflicted = await configureLocalEnvironment({CASCADE_LLM_PROVIDER: 'self-hosted', SELF_HOSTED_LLM_BASE_URL: 'https://llm.example.com/v1'}, settings,
    {loadRuntime: async () => ({loadSettings: () => null, implicitModelRoutes: () => remote}), engine: async ({blocked}) => { blockedBy = blocked; return null }})
  assert.equal(blockedBy, 'self_hosted_conflict', 'an unset lane that follows a remote deployment is a conflict too')
  assert.equal(conflicted.SELF_HOSTED_LLM_BASE_URL, '')
})

function slowChild(exitDelayMs, args) {
  const child = fakeChild(args)
  child.kills = []
  child.kill = signal => { child.kills.push(signal); if (exitDelayMs !== null && child.kills.length === 1) setTimeout(() => { child.signalCode = signal; child.emit('exit', null, signal) }, exitDelayMs); return true }
  return child
}

function supervisorWith(t, spawnImpl, extra = {}) {
  const keyDirectory = temporary()
  t.after(() => rmSync(keyDirectory, {recursive: true, force: true}))
  return new LlamaServerSupervisor({binary: '/bin/llama-server', keyDirectory, spawnImpl, fetchImpl: async () => ({ok: true}), portImpl: async () => 40300, ...extra})
}
// A referenced timer keeps the loop alive while the code under test waits on unreferenced ones (Node 22 would otherwise cancel the test).
const within = (promise, ms = 2_000) => {
  let timer
  return Promise.race([promise, new Promise((_, reject) => { timer = setTimeout(() => reject(new Error('timed out')), ms) })]).finally(() => clearTimeout(timer))
}

test('a spawn that fails leaves nothing behind and never blocks stop or the next start', async t => {
  for (const binary of ['/no/such/llama-server', temporary()]) {
    const keyDirectory = temporary()
    t.after(() => rmSync(keyDirectory, {recursive: true, force: true}))
    const supervisor = new LlamaServerSupervisor({binary, keyDirectory})
    for (let attempt = 0; attempt < 2; attempt++) await assert.rejects(within(supervisor.ensure({modelId: 'a', files: {model: '/a.gguf'}})), {code: 'engine_exited'})
    assert.equal(supervisor.current, null)
    assert.deepEqual(readdirSync(keyDirectory), [])
    await within(supervisor.stop())
  }
})

test('stopping between a failed spawn and its error event neither hangs nor signals the process group', async t => {
  let child
  const supervisor = supervisorWith(t, (...args) => { child = spawn('/no/such/llama-server', [], args[2]); child.kill = () => assert.fail('a child without a pid must not be signalled'); return child })
  const starting = supervisor.ensure({modelId: 'a', files: {model: '/a.gguf'}})
  starting.catch(() => {})
  let stopped
  for (let tick = 0; tick < 60 && !stopped; tick++) { await null; if (supervisor.current) stopped = supervisor.stop() }
  assert.ok(stopped, 'the window was reached')
  await within(stopped)
  await assert.rejects(within(starting), {code: 'engine_stopped'})
})

test('stop and a newer start wait for a server that is still going down', async t => {
  const children = []
  const supervisor = supervisorWith(t, (binary, args) => { const child = slowChild(150, args); children.push(child); return child })
  await supervisor.ensure({modelId: 'a', files: {model: '/a.gguf'}})
  const second = supervisor.ensure({modelId: 'b', files: {model: '/b.gguf'}})
  second.catch(() => {})
  await new Promise(done => setTimeout(done, 20))
  const third = supervisor.ensure({modelId: 'c', files: {model: '/c.gguf'}})
  await new Promise(done => setTimeout(done, 20))
  assert.equal(children.length, 1, 'no second model is loaded next to the first')
  assert.equal(supervisor.usesModel('a'), true, 'its files are still in use')
  await assert.rejects(second, {code: 'engine_stopped'})
  await third
  assert.equal(children.length, 2)
  const fourth = supervisor.ensure({modelId: 'd', files: {model: '/d.gguf'}})
  fourth.catch(() => {})
  await new Promise(done => setTimeout(done, 20))
  await supervisor.stop()
  assert.equal(children[1].signalCode, 'SIGTERM', 'stop returns only after the process is gone')
  await assert.rejects(fourth, {code: 'engine_stopped'})
  assert.equal(supervisor.live.size, 0)
})

test('a server that ignores every signal cannot hold a quit, and killNow reaches it', async t => {
  let child
  const supervisor = supervisorWith(t, (binary, args) => child = slowChild(null, args), {stopGraceMs: 30})
  await supervisor.ensure({modelId: 'a', files: {model: '/a.gguf'}})
  await within(supervisor.stop())
  assert.deepEqual(child.kills, ['SIGTERM', 'SIGKILL'])
  supervisor.killNow()
  assert.equal(child.kills.length, 3, 'process exit still signals it')
  assert.deepEqual(readdirSync(supervisor.keyDirectory).map(name => name.slice(-4)), ['.pid'], 'the record stays until the process is seen to exit')
  child.emit('exit', null, 'SIGKILL')
  assert.deepEqual(readdirSync(supervisor.keyDirectory), [])
})

test('a crashed server comes back on the same port and key', async t => {
  const children = [], ports = [], keys = []
  const supervisor = supervisorWith(t, (binary, args) => {
    const child = fakeChild(args)
    children.push(child); ports.push(args[args.indexOf('--port') + 1]); keys.push(readFileSync(args[args.indexOf('--api-key-file') + 1], 'utf8'))
    return child
  }, {portImpl: async () => 40400 + children.length})
  const exits = []
  supervisor.on('exit', event => exits.push(event))
  const endpoint = await supervisor.ensure({modelId: 'a', files: {model: '/a.gguf'}})
  children[0].exitCode = 1; children[0].emit('exit', 1, null)
  assert.equal(exits[0].unexpected, true)
  assert.deepEqual(await supervisor.restart(exits[0].endpoint), endpoint)
  assert.equal(ports[0], ports[1])
  assert.equal(keys[0], keys[1])
})

test('another program answering on the port is never taken for the engine', async t => {
  let child
  const supervisor = supervisorWith(t, () => child = fakeChild())
  const starting = supervisor.ensure({modelId: 'a', files: {model: '/a.gguf'}})
  starting.catch(() => {})
  await new Promise(done => setTimeout(done, 400))
  assert.equal(supervisor.endpoint, null, 'the health probe alone is not enough')
  child.stderr.emit('data', "couldn't bind HTTP server socket"); child.emit('exit', 1, null)
  await assert.rejects(starting, {code: 'engine_exited'})
})

test('a later start clears what a crashed app left, and only that', {skip: process.platform === 'win32' && 'local models run only on Apple silicon Macs; the sweep is POSIX-only'}, async t => {
  const directory = temporary()
  t.after(() => rmSync(directory, {recursive: true, force: true}))
  const owned = (parent, hex, pid) => {
    const base = `llama-server-${parent}-${hex.repeat(16)}`
    writeFileSync(join(directory, `${base}.key`), 'k')
    if (pid !== null) writeFileSync(join(directory, `${base}.pid`), String(pid))
    return base
  }
  const orphan = owned(11, 'a', 101), live = owned(12, 'b', 102), reused = owned(13, 'c', 103), gone = owned(14, 'd', 104), keyOnly = owned(15, 'e', null), keyLive = owned(16, 'f', null)
  const unreadable = owned(17, '1', 107), mentions = owned(18, '2', 108), elsewhere = owned(19, '3', 109)
  writeFileSync(join(directory, 'notes.pid'), '105')
  const server = (base, dir = directory) => `/Apps/NearSide.app/native/llama.cpp/llama-server --model /m.gguf --api-key-file ${dir}/${base}.key --alias a`
  const processes = {101: {parent: 1, command: server(orphan)}, 102: {parent: 12, command: server(live)}, 103: {parent: 1, command: '/usr/bin/vim'}, 105: {parent: 1, command: 'notes.key'},
    108: {parent: 1, command: `/usr/bin/tail -f ${directory}/${mentions}.key`}, 109: {parent: 1, command: server(elsewhere, '/other')}}
  const killed = []
  await sweepStaleServers(directory, {describe: async pid => processes[pid] ?? null, alive: pid => [16, 107].includes(pid), kill: (pid, signal) => killed.push([pid, signal])})
  assert.deepEqual(killed, [[101, 'SIGKILL']], 'only a llama-server started with exactly the recorded key file')
  assert.deepEqual(readdirSync(directory).sort(), [`${live}.key`, `${live}.pid`, `${keyLive}.key`, `${unreadable}.key`, `${unreadable}.pid`, 'notes.pid'].sort())
  assert.ok(reused && gone && keyOnly)
  await sweepStaleServers(join(directory, 'missing'))
})

test('engine failures are logged as a reason, never as the raw log with local paths', () => {
  assert.equal(engineFailureReason(["error: failed to load model '/Users/someone/model.gguf'"]), 'model_load_failed')
  assert.equal(engineFailureReason(['ggml_metal: error: Insufficient Memory (00000008)']), 'out_of_memory')
  assert.equal(engineFailureReason(['couldn\'t bind HTTP server socket']), 'port_in_use')
  assert.equal(engineFailureReason(['something else']), 'unknown')
  assert.equal(engineFailureReason(), 'unknown')
})

test('download progress is reported a few times a second, with the first and last values', async t => {
  const model = Buffer.alloc(4 * 1024 * 1024, 3)
  const root = temporary()
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const catalog = catalogWith([{role: 'model', name: 'model.gguf', bytes: model.length, sha256: sha(model), sources: ['https://models.test/m']}])
  const manager = new LocalModelManager({root, catalog, fetchImpl: async () => new Response(new ReadableStream({start(controller) {
    for (let offset = 0; offset < model.length; offset += 4096) controller.enqueue(new Uint8Array(model.subarray(offset, offset + 4096)))
    controller.close()
  }}))})
  const progress = []
  manager.on('progress', event => progress.push(event.receivedBytes))
  const started = performance.now()
  await manager.download('test-llm')
  assert.equal(progress[0], 0)
  assert.equal(progress.at(-1), model.length)
  assert.ok(progress.length <= 4 + (performance.now() - started) / 200, `${progress.length} events for 1024 chunks`)
})

class FakeSupervisor extends EventEmitter {
  calls = []; endpoint = null; uses = null
  usesModel(id) { return this.uses === id }
  recentLog() { return ['loading /Users/someone/model.gguf'] }
  async stop() { this.calls.push('stop') }
  killNow() {}
  async restart(endpoint) { this.calls.push(['restart', endpoint]); if (this.failRestart) throw Object.assign(new Error('x'), {code: 'engine_exited', log: ['/Users/someone']}) }
}

function serviceWith(t, extra = {}) {
  const userData = temporary()
  t.after(() => rmSync(userData, {recursive: true, force: true}))
  const supervisor = new FakeSupervisor(), events = [], logs = [], failures = []
  supervisor.userData = userData
  const service = createLocalModelService({userData, isPackaged: false, resourcesPath: '/x', packageRoot: '/nonexistent', platform: 'darwin', arch: 'arm64', language: () => 'zh-CN',
    fetchImpl: async () => assert.fail('no download'), notify: event => events.push(event), log: (...entry) => logs.push(entry), onEngineFailure: () => failures.push(1), supervisor, ...extra})
  return {service, supervisor, events, logs, failures}
}
const localSettings = {modelService: 'local', localModels: {llm: 'qwen3.5-4b', stages: {task: 'local', support: 'local'}}}

test('only Apple silicon Macs are offered local models', async t => {
  for (const [platform, arch] of [['win32', 'arm64'], ['linux', 'arm64'], ['win32', 'x64'], ['darwin', 'x64']]) {
    const {service} = serviceWith(t, {platform, arch})
    const view = await service.view()
    assert.equal(view.device.supported, false, `${platform}-${arch}`)
    assert.ok(view.models.every(model => model.fit === 'unsupported'))
    assert.throws(() => service.download('qwen3.5-0.8b'), {code: 'platform_unsupported'})
  }
  assert.equal((await serviceWith(t).service.view()).device.supported, true)
})

test('the desktop service never lists or accepts the MLX entry', async t => {
  const {service} = serviceWith(t)
  const view = await service.view()
  assert.ok(view.models.length > 0 && view.models.every(model => model.id !== 'qwen3.5-2b-mlx'))
  assert.ok(!Object.values(view.defaults).includes('qwen3.5-2b-mlx'))
  assert.throws(() => service.download('qwen3.5-2b-mlx'), {code: 'unknown_model'})
  await assert.rejects(service.remove('qwen3.5-2b-mlx'), {code: 'unknown_model'})
})

test('engine state changes reach an open panel', async t => {
  const {service, events} = serviceWith(t)
  assert.equal(await service.llmEndpoint(localSettings), null)
  assert.deepEqual(events.at(-1), {type: 'engine', error: 'model_missing'})
  assert.equal(await service.llmEndpoint(localSettings, {blocked: 'self_hosted_conflict'}), null)
  assert.deepEqual(events.at(-1), {type: 'engine', error: 'self_hosted_conflict'})
  assert.equal(await service.llmEndpoint({modelService: 'cloud'}), null)
  assert.deepEqual(events.at(-1), {type: 'engine', error: null})
})

test('an outdated download of the configured model keeps the engine running', async t => {
  const {service, supervisor, events} = serviceWith(t)
  const directory = resolve(supervisor.userData, 'local-models', 'qwen3.5-4b')
  const {mkdirSync} = await import('node:fs')
  mkdirSync(directory, {recursive: true})
  writeFileSync(resolve(directory, '.nova-installed.json'), JSON.stringify({id: 'qwen3.5-4b', files: {'model.gguf': 'f'.repeat(64), 'mmproj.gguf': 'f'.repeat(64)}}))
  let started
  supervisor.ensure = async options => { started = options; return ENDPOINT }
  assert.equal(await service.llmEndpoint(localSettings), ENDPOINT)
  assert.deepEqual(started.files, {model: resolve(directory, 'model.gguf'), mmproj: resolve(directory, 'mmproj.gguf')})
  assert.deepEqual(events.at(-1), {type: 'engine', error: null})
  const view = await service.view()
  assert.equal(view.models.find(model => model.id === 'qwen3.5-4b').status.outdated, true)
  // An update that lands in place (same id, same paths) hands the supervisor a new revision.
  const before = started.revision
  assert.ok(before)
  writeFileSync(resolve(directory, '.nova-installed.json'), JSON.stringify({id: 'qwen3.5-4b', files: {'model.gguf': 'e'.repeat(64), 'mmproj.gguf': 'e'.repeat(64)}}))
  await service.llmEndpoint(localSettings)
  assert.deepEqual(started.files, {model: resolve(directory, 'model.gguf'), mmproj: resolve(directory, 'mmproj.gguf')})
  assert.notEqual(started.revision, before)
})

test('a model in use is stopped before its files go, and nothing starts on it meanwhile', async t => {
  const {service, supervisor} = serviceWith(t)
  supervisor.uses = 'qwen3.5-0.8b'
  let release
  supervisor.stop = () => new Promise(done => { supervisor.calls.push('stop'); release = done })
  const removal = service.remove('qwen3.5-0.8b')
  assert.deepEqual(supervisor.calls, ['stop'])
  assert.throws(() => service.download('qwen3.5-0.8b'), {code: 'busy'})
  release()
  await removal
  supervisor.uses = null
  await service.remove('qwen3.5-2b')
  assert.deepEqual(supervisor.calls, ['stop'], 'a model that is not loaded needs no stop')
})

test('a crash restarts the engine twice, then reports it and stops trying', async t => {
  const {service, supervisor, events, logs, failures} = serviceWith(t)
  const endpoint = {baseUrl: 'http://127.0.0.1:1/v1', apiKey: 'k', model: 'qwen3.5-4b'}
  const crash = async () => { supervisor.emit('exit', {unexpected: true, endpoint, code: null, signal: 'SIGABRT'}); await new Promise(done => setTimeout(done, 5)) }
  supervisor.emit('exit', {unexpected: false})
  assert.deepEqual(events, [])
  await crash(); await crash()
  assert.deepEqual(supervisor.calls, [['restart', endpoint], ['restart', endpoint]])
  assert.deepEqual(events.map(event => event.error), ['engine_restarting', null, 'engine_restarting', null])
  assert.equal(failures.length, 0)
  await crash()
  assert.equal(supervisor.calls.length, 2)
  assert.equal(events.at(-1).error, 'engine_exited')
  assert.equal(failures.length, 1)
  assert.equal((await service.view()).engine.error, 'engine_exited')
  assert.doesNotMatch(JSON.stringify(logs), /Users/u)

  const failing = serviceWith(t)
  failing.supervisor.failRestart = true
  failing.supervisor.emit('exit', {unexpected: true, endpoint})
  await new Promise(done => setTimeout(done, 5))
  assert.equal(failing.events.at(-1).error, 'engine_exited')
  assert.equal(failing.failures.length, 1)
  assert.doesNotMatch(JSON.stringify(failing.logs), /Users/u)
})

test('the running endpoint is offered only for the configured model, without loading one', t => {
  const {service, supervisor} = serviceWith(t)
  assert.equal(service.runningEndpoint(localSettings), null)
  supervisor.endpoint = {model: 'qwen3.5-2b'}
  assert.equal(service.runningEndpoint(localSettings), null)
  supervisor.endpoint = {model: 'qwen3.5-4b'}
  assert.equal(service.runningEndpoint(localSettings), supervisor.endpoint)
  assert.equal(service.runningEndpoint({...localSettings, modelService: 'cloud'}), null)
})

test('the trial experience follows local mode instead of a stored cloud key or the hosted model', async () => {
  const used = []
  const loadRuntime = async () => ({
    loadSettings: env => env,
    implicitModelRoutes: () => ({}),
    resolveModelRoute: (env, lane) => { const route = JSON.parse(env.MODEL_ROUTES)[lane]; return route ? {...route, baseUrl: env.SELF_HOSTED_LLM_BASE_URL, missing: env.SELF_HOSTED_LLM_BASE_URL ? null : 'SELF_HOSTED_LLM_BASE_URL'} : null },
    resolveSelectedModelConnection: env => ({provider: env.CASCADE_LLM_PROVIDER, missing: env.DASHSCOPE_API_KEY ? null : 'DASHSCOPE_API_KEY'}),
    buildModelRouteGateway: route => ({complete: async () => { used.push(route.provider); return {text: 'ok'} }}),
    RealClock: class {},
  })
  const run = (settings, engine, secrets = {dashscopeApiKey: 'stored-key'}) => completeConfiguredExperience({settings: normalizeSettings({cascadedLlmProvider: 'qwen', ...settings}), secrets, loadRuntime,
    configureLocal: env => configureLocalEnvironment(env, normalizeSettings({cascadedLlmProvider: 'qwen', ...settings}), {loadRuntime, engine: async () => engine})}, [{role: 'user', content: 'hi'}])
  const local = {modelService: 'local', localModels: {llm: 'qwen3.5-4b'}}
  assert.equal(await run(local, ENDPOINT), 'ok')
  assert.deepEqual(used.splice(0), ['self-hosted'])
  await assert.rejects(run(local, null), /experience_unavailable/u)
  assert.deepEqual(used, [], 'no cloud request')
  assert.equal(await run({...local, localModels: {llm: 'qwen3.5-4b', stages: {task: 'cloud'}}}, ENDPOINT), 'ok')
  assert.deepEqual(used.splice(0), ['qwen'], 'a conversation the user left in the cloud stays there')
  assert.equal(await run({modelService: 'cloud'}, null), 'ok')
  assert.equal(await run({modelService: 'cloud'}, null, {}), null, 'cloud mode without a key still reaches the hosted trial')
})
