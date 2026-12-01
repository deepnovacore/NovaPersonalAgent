import {readFileSync} from 'node:fs'
import {totalmem} from 'node:os'

export const LOCAL_MODEL_STAGES = Object.freeze(['llm', 'asr', 'tts'])
// `mlx` entries serve the iOS app only; the desktop runs llama.cpp and sherpa-onnx (see desktopCatalog).
const ENGINES = Object.freeze({llm: ['llama.cpp', 'mlx'], asr: ['sherpa-onnx'], tts: ['sherpa-onnx']})
const DESKTOP_ENGINES = Object.freeze({llm: 'llama.cpp', asr: 'sherpa-onnx', tts: 'sherpa-onnx'})
const SUITABILITY = Object.freeze(['recommended', 'experimental', 'unsupported'])
const ID = /^[a-z0-9][a-z0-9.-]{0,63}$/
const FILE_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/
const SHA256 = /^[0-9a-f]{64}$/
const EXTRACT_ENTRY = /^(?:\*|[A-Za-z0-9][A-Za-z0-9._-]{0,127}\/?)$/
const GIB = 1024 ** 3

function fail(message) { throw new Error(`本地模型目录无效：${message}`) }

function validSource(value) {
  let url
  try { url = new URL(value) } catch { return false }
  return url.protocol === 'https:' && !url.username && !url.password && !url.search && !url.hash
}

function validRequirement(value) {
  return value && Number.isInteger(value.minRamGB) && Number.isInteger(value.recommendedRamGB)
    && value.minRamGB > 0 && value.recommendedRamGB >= value.minRamGB
}

function validateFile(id, file, names) {
  if (!FILE_NAME.test(file?.name ?? '') || names.has(file.name)) fail(`${id} file name`)
  names.add(file.name)
  if (!Number.isSafeInteger(file.bytes) || file.bytes <= 0 || !SHA256.test(file.sha256 ?? '')) fail(`${id} ${file.name} digest`)
  if (!Array.isArray(file.sources) || file.sources.length === 0 || !file.sources.every(validSource)) fail(`${id} ${file.name} sources`)
  if (file.role === 'archive') {
    if (!file.name.endsWith('.tar.bz2') || !Array.isArray(file.extract) || !file.extract.every(entry => EXTRACT_ENTRY.test(entry))) fail(`${id} ${file.name} extract`)
  } else if (file.extract !== undefined) fail(`${id} ${file.name} extract`)
}

/**
 * The Android app's additions to an llama.cpp entry; the desktop never reads them. `requirements.android` is the
 * phone memory gate and `android.imageMaxTokens` caps the tokens one picture is encoded into. Android downloads the
 * entry's own `files`.
 */
function validateAndroid(model) {
  if (model.stage !== 'llm' || model.engine !== 'llama.cpp') fail(`${model.id} android`)
  if (!validRequirement(model.requirements.android)) fail(`${model.id} requirements`)
  const android = model.android
  if (android === undefined) return
  if (!android || typeof android !== 'object' || Array.isArray(android)) fail(`${model.id} android`)
  if (Object.keys(android).some(key => key !== 'imageMaxTokens')) fail(`${model.id} android`)
  if (android.imageMaxTokens !== undefined
    && (!Number.isInteger(android.imageMaxTokens) || android.imageMaxTokens < 64 || android.imageMaxTokens > 4096)) {
    fail(`${model.id} android imageMaxTokens`)
  }
}

/** Rejects anything the download manager or the sidecars could not safely act on. */
export function validateCatalog(document) {
  if (document?.schema !== 'nova.local-models' || document.version !== 1 || !Array.isArray(document.models)) fail('schema')
  const ids = new Set()
  for (const model of document.models) {
    if (!ID.test(model?.id ?? '') || ids.has(model.id)) fail(`id ${model?.id}`)
    ids.add(model.id)
    if (!LOCAL_MODEL_STAGES.includes(model.stage) || !ENGINES[model.stage].includes(model.engine)) fail(`${model.id} stage`)
    if (typeof model.name !== 'string' || !model.name || typeof model.tier !== 'string') fail(`${model.id} name`)
    if (!validRequirement(model.requirements?.macos) || !validRequirement(model.requirements?.ios)) fail(`${model.id} requirements`)
    if (typeof model.license?.name !== 'string' || !validSource(model.license?.url)) fail(`${model.id} license`)
    for (const key of ['taskExecution', 'mobileUse']) {
      if (model.capabilities?.[key] !== undefined && !SUITABILITY.includes(model.capabilities[key])) fail(`${model.id} ${key}`)
    }
    if (!Array.isArray(model.files) || model.files.length === 0) fail(`${model.id} files`)
    const names = new Set()
    for (const file of model.files) validateFile(model.id, file, names)
    if (model.stage === 'llm' && !model.files.some(file => file.role === 'model')) fail(`${model.id} model file`)
    if (model.requirements.android !== undefined || model.android !== undefined) validateAndroid(model)
  }
  return document
}

let cached
export function loadCatalog() {
  cached ??= Object.freeze(validateCatalog(JSON.parse(readFileSync(new URL('./catalog.json', import.meta.url), 'utf8'))))
  return cached
}

/** True when the desktop app can download and run this model. */
export function runsOnDesktop(model) {
  return DESKTOP_ENGINES[model.stage] === model.engine
}

/** The catalog as the desktop sees it: every listing, default, request and engine start goes through this. */
let desktopCached
export function loadDesktopCatalog() {
  const catalog = loadCatalog()
  desktopCached ??= Object.freeze({...catalog, models: Object.freeze(catalog.models.filter(runsOnDesktop))})
  return desktopCached
}

export function findModel(catalog, id) {
  return catalog.models.find(model => model.id === id) ?? null
}

export function modelDownloadBytes(model) {
  return model.files.reduce((sum, file) => sum + file.bytes, 0)
}

/**
 * Device fit from physical memory alone: below the minimum the download is refused, between minimum and
 * recommended it is allowed with a warning. Only Apple silicon Macs are supported in this release.
 */
export function assessModel(model, {platform = 'macos', ramBytes = totalmem(), arch = process.arch} = {}) {
  if (platform === 'macos' && arch !== 'arm64') return 'unsupported'
  const requirement = model.requirements[platform]
  if (!requirement) return 'unsupported'
  // Marketing "8 GB" Macs report slightly less than 8 GiB of usable physical memory; iPhones report
  // far less than their marketed size (a "6 GB" phone about 5.5 GiB), so iOS compares nominal decimal GB,
  // as the Flutter client does.
  const ramGB = platform === 'ios' ? Math.round(ramBytes / 1e9) : ramBytes / GIB + 0.25
  if (ramGB < requirement.minRamGB) return 'unsupported'
  return ramGB < requirement.recommendedRamGB ? 'supported' : 'recommended'
}

/** The largest recommended model per stage, used to prefill a first local selection. */
export function defaultLocalSelection(catalog, device) {
  const selection = {}
  for (const stage of LOCAL_MODEL_STAGES) {
    // An LLM that failed the task-execution evaluation is never the default, since tasks run on it.
    const candidates = catalog.models.filter(model => model.stage === stage && assessModel(model, device) === 'recommended'
      && (stage !== 'llm' || model.capabilities?.taskExecution !== 'unsupported'))
    const preferred = {asr: 'sensevoice-small-int8', tts: 'kokoro-zh-en-v1.1-int8'}[stage]
    const pick = candidates.find(model => model.id === preferred)
      ?? candidates.filter(model => model.languages[0] === 'zh').sort((a, b) => modelDownloadBytes(b) - modelDownloadBytes(a))[0]
      ?? candidates[0]
    selection[stage] = pick?.id ?? ''
  }
  return selection
}
