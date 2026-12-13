import {totalmem} from 'node:os'
import {resolve} from 'node:path'
import {assessModel, defaultLocalSelection, findModel, loadDesktopCatalog, modelDownloadBytes} from './catalog.mjs'
import {LlamaServerSupervisor, engineFailureReason, resolveLlamaServerBinary} from './llama-server.mjs'
import {LocalModelManager, localModelRoot} from './manager.mjs'
import {localLlmRequired} from './settings.mjs'

const MAX_CRASH_RESTARTS = 2
const CRASH_WINDOW_MS = 10 * 60_000

/** Main-process facade over the catalog, the download manager and the LLM sidecar. */
export function createLocalModelService({userData, isPackaged, resourcesPath, packageRoot, fetchImpl, language, platform = process.platform, arch = process.arch, notify = () => {}, onEngineFailure = () => {}, log = () => {}, supervisor: suppliedSupervisor}) {
  const catalog = loadDesktopCatalog()
  const device = {platform: platform === 'darwin' ? 'macos' : platform, ramBytes: totalmem(), arch}
  // This release ships the engine for Apple silicon Macs only.
  const supported = platform === 'darwin' && arch === 'arm64'
  const root = localModelRoot(userData)
  const manager = new LocalModelManager({root, catalog, fetchImpl, language})
  const binary = supported ? resolveLlamaServerBinary({isPackaged, resourcesPath, packageRoot}) : null
  const supervisor = suppliedSupervisor ?? new LlamaServerSupervisor({binary, keyDirectory: resolve(root, '.engine')})
  const removing = new Set()
  let lastEngineError = null, crashes = []
  const engineState = error => { lastEngineError = error; notify({type: 'engine', error}) }
  manager.on('progress', event => notify({type: 'progress', ...event}))
  manager.on('state', event => notify({type: 'state', ...event}))
  supervisor.on('exit', event => { if (event.unexpected) void recover(event) })

  async function recover(event) {
    log('local_llm_exited', {code: event.code, signal: event.signal, reason: engineFailureReason(supervisor.recentLog())})
    const now = Date.now()
    crashes = [...crashes.filter(at => now - at < CRASH_WINDOW_MS), now]
    if (crashes.length <= MAX_CRASH_RESTARTS) {
      engineState('engine_restarting')
      try {
        await supervisor.restart(event.endpoint)
        engineState(null)
        return
      } catch (error) {
        // Quit, a removal or a newer launch took over; it reports its own outcome.
        if (error.code === 'engine_stopped') return
        log('local_llm_restart_failed', {code: error.code ?? 'engine_failed', reason: engineFailureReason(error.log)})
      }
    }
    engineState('engine_exited')
    onEngineFailure()
  }

  async function view() {
    const statuses = new Map((await manager.statuses()).map(status => [status.id, status]))
    return {
      device: {ramGB: Math.round(device.ramBytes / 1024 ** 3), arch: device.arch, supported, engineAvailable: Boolean(binary)},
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
    if (!supported) throw Object.assign(new Error('本地模型仅支持 Apple 芯片的 Mac'), {code: 'platform_unsupported'})
    if (removing.has(id)) throw Object.assign(new Error('模型正在删除，请稍后再试'), {code: 'busy'})
    if (assessModel(model, device) === 'unsupported') throw Object.assign(new Error('这台设备的内存不足以运行该模型'), {code: 'device_unsupported'})
  }

  /**
   * Loads the configured LLM for a backend launch; null when local LLM work is off or unavailable.
   * `blocked` names a configuration problem found by the caller, such as a self-hosted lane conflict.
   */
  async function llmEndpoint(settings, {blocked} = {}) {
    if (!localLlmRequired(settings) || blocked) {
      engineState(blocked ?? null)
      await supervisor.stop()
      return null
    }
    const id = settings.localModels.llm
    // An earlier version of the model keeps serving until its update replaces it.
    const files = manager.runnable(id) && !removing.has(id) ? manager.installedFiles(id) : null
    if (!files) {
      engineState('model_missing')
      await supervisor.stop()
      return null
    }
    try {
      const endpoint = await supervisor.ensure({modelId: id, files, contextTokens: findModel(catalog, id).runtime?.contextTokens, revision: manager.installedRevision(id)})
      engineState(null)
      return endpoint
    } catch (error) {
      // A start abandoned by quit or a newer launch is not an engine failure.
      if (error.code === 'engine_stopped') return null
      engineState(error.code ?? 'engine_failed')
      log('local_llm_start_failed', {code: lastEngineError, reason: engineFailureReason(error.log)})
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
    async remove(id) {
      // Held until the files are gone, so neither a download nor a launch starts on files being deleted.
      removing.add(id)
      try {
        if (supervisor.usesModel(id)) await supervisor.stop()
        await manager.remove(id)
      } finally { removing.delete(id) }
    },
    /** The endpoint of the engine already running the configured model; never loads or switches a model. */
    runningEndpoint(settings) {
      const endpoint = localLlmRequired(settings) ? supervisor.endpoint : null
      return endpoint?.model === settings?.localModels?.llm ? endpoint : null
    },
    llmEndpoint,
    stop: () => supervisor.stop(),
    killNow: () => supervisor.killNow(),
  }
}
