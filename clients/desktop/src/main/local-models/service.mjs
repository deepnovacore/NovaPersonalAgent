import {totalmem} from 'node:os'
import {resolve} from 'node:path'
import {assessModel, defaultLocalSelection, findModel, loadCatalog, modelDownloadBytes} from './catalog.mjs'
import {LlamaServerSupervisor, resolveLlamaServerBinary} from './llama-server.mjs'
import {LocalModelManager, localModelRoot} from './manager.mjs'
import {localLlmRequired} from './settings.mjs'

/** Main-process facade over the catalog, the download manager and the LLM sidecar. */
export function createLocalModelService({userData, isPackaged, resourcesPath, packageRoot, fetchImpl, notify = () => {}, log = () => {}}) {
  const catalog = loadCatalog()
  const device = {platform: 'macos', ramBytes: totalmem(), arch: process.arch}
  const root = localModelRoot(userData)
  const manager = new LocalModelManager({root, catalog, fetchImpl})
  const binary = resolveLlamaServerBinary({isPackaged, resourcesPath, packageRoot})
  const supervisor = new LlamaServerSupervisor({binary, keyDirectory: resolve(root, '.engine')})
  let lastEngineError = null
  manager.on('progress', event => notify({type: 'progress', ...event}))
  manager.on('state', event => notify({type: 'state', ...event}))
  supervisor.on('exit', event => {
    if (!event.unexpected) return
    lastEngineError = 'engine_exited'
    log('local_llm_exited', {code: event.code, signal: event.signal})
    notify({type: 'engine', state: 'exited'})
  })

  async function view() {
    const statuses = new Map((await manager.statuses()).map(status => [status.id, status]))
    return {
      device: {ramGB: Math.round(device.ramBytes / 1024 ** 3), arch: device.arch, engineAvailable: Boolean(binary)},
      usage: await manager.usage(),
      defaults: defaultLocalSelection(catalog, device),
      engine: {running: Boolean(supervisor.endpoint), model: supervisor.endpoint?.model ?? null, error: lastEngineError},
      models: catalog.models.map(model => ({
        id: model.id,
        stage: model.stage,
        name: model.name,
        tier: model.tier,
        languages: model.languages,
        license: model.license,
        capabilities: model.capabilities,
        requirements: model.requirements.macos,
        downloadBytes: modelDownloadBytes(model),
        fit: assessModel(model, device),
        status: statuses.get(model.id),
      })),
    }
  }

  function requireDownloadable(id) {
    const model = findModel(catalog, id)
    if (!model) throw Object.assign(new Error('未知的本地模型'), {code: 'unknown_model'})
    if (assessModel(model, device) === 'unsupported') throw Object.assign(new Error('这台设备的内存不足以运行该模型'), {code: 'device_unsupported'})
  }

  /**
   * Loads the configured LLM for a backend launch; null when local LLM work is off or unavailable.
   * `blocked` names a configuration problem found by the caller, such as a self-hosted lane conflict.
   */
  async function llmEndpoint(settings, {blocked} = {}) {
    if (!localLlmRequired(settings) || blocked) {
      lastEngineError = blocked ?? null
      await supervisor.stop()
      return null
    }
    const id = settings.localModels.llm
    const files = manager.installed(id) ? manager.installedFiles(id) : null
    if (!files) {
      lastEngineError = 'model_missing'
      await supervisor.stop()
      return null
    }
    try {
      const endpoint = await supervisor.ensure({modelId: id, files, contextTokens: findModel(catalog, id).runtime?.contextTokens})
      lastEngineError = null
      return endpoint
    } catch (error) {
      // A start abandoned by quit or a newer launch is not an engine failure.
      if (error.code === 'engine_stopped') return null
      lastEngineError = error.code ?? 'engine_failed'
      log('local_llm_start_failed', {code: lastEngineError, log: error.log?.slice(-8)})
      return null
    }
  }

  return {
    view,
    download(id) {
      requireDownloadable(id)
      // Progress and completion reach the panel through `notify`; the caller only needs the start.
      manager.download(id).catch(() => {})
      return {started: true}
    },
    cancel(id) { manager.cancel(id) },
    async remove(id, settings) {
      if (supervisor.endpoint?.model === id || (settings?.localModels?.llm === id && settings?.modelService === 'local')) await supervisor.stop()
      await manager.remove(id)
    },
    llmEndpoint,
    stop: () => supervisor.stop(),
  }
}
