import {spawn} from 'node:child_process'
import {randomBytes} from 'node:crypto'
import {EventEmitter} from 'node:events'
import {existsSync, mkdirSync, rmSync, writeFileSync} from 'node:fs'
import {createServer} from 'node:net'
import {tmpdir} from 'node:os'
import {resolve} from 'node:path'
import {setTimeout as delay} from 'node:timers/promises'

/** Pinned llama.cpp build; scripts/fetch-llama-server.mjs verifies the archive against this digest. */
export const LLAMA_CPP_RELEASE = Object.freeze({
  tag: 'b12400',
  asset: 'llama-b12400-bin-macos-arm64.tar.gz',
  bytes: 16925352,
  sha256: 'e159aeb1384686b037dd2992eef6c11989e362ccfa0b7dfbe7cbc21b8fcbb4e8',
})

const LOAD_TIMEOUT_MS = 180_000
const STOP_GRACE_MS = 5_000
const LOG_LINES = 60

export function resolveLlamaServerBinary({isPackaged, resourcesPath, packageRoot, env = process.env}) {
  const candidates = [
    env.NOVA_LLAMA_SERVER_BIN,
    // Packaged under native/ so the native resource manifest and the signing hook cover it and its dylibs.
    isPackaged ? resolve(resourcesPath, 'native', 'llama.cpp', 'llama-server') : resolve(packageRoot, 'build', 'llama.cpp', 'llama-server'),
  ].filter(Boolean)
  return candidates.find(path => existsSync(path)) ?? null
}

export async function freeLoopbackPort() {
  const server = createServer()
  await new Promise((resolveListen, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolveListen) })
  const {port} = server.address()
  await new Promise(resolveClose => server.close(resolveClose))
  return port
}

/** The bearer key travels in a private file so it never appears in the process list. */
export function llamaServerArguments({port, apiKeyFile, modelId, files, contextTokens}) {
  const args = [
    '--model', files.model,
    '--host', '127.0.0.1',
    '--port', String(port),
    '--api-key-file', apiKeyFile,
    '--alias', modelId,
    // Jinja templates enable the model's native tool-call format and llama.cpp's grammar-constrained parsing.
    '--jinja',
    '--ctx-size', String(contextTokens),
    '--n-gpu-layers', '999',
    '--parallel', '1',
    '--no-webui',
  ]
  if (files.mmproj) args.push('--mmproj', files.mmproj)
  return args
}

/**
 * Runs at most one llama-server process, bound to a random loopback port and protected by a per-launch
 * bearer key. The runtime reaches it through the existing self-hosted OpenAI-compatible LLM path.
 */
export class LlamaServerSupervisor extends EventEmitter {
  constructor({binary, keyDirectory = tmpdir(), spawnImpl = spawn, fetchImpl = fetch, portImpl = freeLoopbackPort, loadTimeoutMs = LOAD_TIMEOUT_MS}) {
    super()
    this.binary = binary
    this.keyDirectory = keyDirectory
    this.generation = 0
    this.spawnImpl = spawnImpl
    this.fetchImpl = fetchImpl
    this.portImpl = portImpl
    this.loadTimeoutMs = loadTimeoutMs
    this.current = null
    this.pending = null
    this.log = []
  }

  get endpoint() {
    return this.current?.ready ? this.current.endpoint : null
  }

  recentLog() { return this.log.slice() }

  /** Starts the model, or returns the running endpoint when the same model and files are already loaded. */
  async ensure({modelId, files, contextTokens = 16384}) {
    if (!this.binary) throw Object.assign(new Error('本地推理引擎缺失，请重新安装应用'), {code: 'engine_missing'})
    const key = JSON.stringify([modelId, files.model, files.mmproj ?? null, contextTokens])
    if (this.current?.key === key && this.current.ready) return this.current.endpoint
    if (this.pending?.key === key) return this.pending.promise
    // Each new request or stop() supersedes older starts; they give up at their next checkpoint.
    const generation = ++this.generation
    const promise = (async () => {
      await this.#teardown()
      return this.#start({key, modelId, files, contextTokens, generation})
    })()
    this.pending = {key, promise}
    try { return await promise } finally { if (this.pending?.promise === promise) this.pending = null }
  }

  async #start({key, modelId, files, contextTokens, generation}) {
    const superseded = () => Object.assign(new Error('本地模型启动已取消'), {code: 'engine_stopped'})
    const port = await this.portImpl()
    if (generation !== this.generation) throw superseded()
    const apiKey = randomBytes(24).toString('hex')
    mkdirSync(this.keyDirectory, {recursive: true, mode: 0o700})
    const apiKeyFile = resolve(this.keyDirectory, `llama-server-${randomBytes(8).toString('hex')}.key`)
    writeFileSync(apiKeyFile, `${apiKey}\n`, {flag: 'wx', mode: 0o600})
    const removeKeyFile = () => rmSync(apiKeyFile, {force: true})
    let child
    try {
      child = this.spawnImpl(this.binary, llamaServerArguments({port, apiKeyFile, modelId, files, contextTokens}), {
        stdio: ['ignore', 'pipe', 'pipe'],
        env: {PATH: process.env.PATH ?? '/usr/bin:/bin', HOME: process.env.HOME ?? ''},
      })
    } catch (error) { removeKeyFile(); throw error }
    const endpoint = Object.freeze({baseUrl: `http://127.0.0.1:${port}/v1`, apiKey, model: modelId})
    const entry = {key, child, endpoint, ready: false, stopping: false}
    this.current = entry
    const record = chunk => {
      for (const line of String(chunk).split(/\r?\n/)) if (line.trim()) this.log.push(line.slice(0, 500))
      if (this.log.length > LOG_LINES) this.log.splice(0, this.log.length - LOG_LINES)
    }
    child.stdout?.on('data', record)
    child.stderr?.on('data', record)
    let exited = null
    child.once('exit', (code, signal) => {
      exited = {code, signal}
      removeKeyFile()
      if (this.current === entry) this.current = null
      if (!entry.stopping) this.emit('exit', {modelId, code, signal, unexpected: entry.ready})
    })
    child.once('error', error => { exited ??= {code: null, signal: null, error}; removeKeyFile() })
    const deadline = Date.now() + this.loadTimeoutMs
    while (Date.now() < deadline) {
      if (entry.stopping || generation !== this.generation) {
        if (this.current === entry) await this.#teardown()
        throw superseded()
      }
      if (exited) throw Object.assign(new Error('本地模型启动失败'), {code: 'engine_exited', log: this.recentLog()})
      try {
        const response = await this.fetchImpl(`http://127.0.0.1:${port}/health`, {signal: AbortSignal.timeout(2_000)})
        if (response.ok && !entry.stopping && generation === this.generation) {
          // llama-server read the key at startup; the file is no longer needed.
          removeKeyFile()
          entry.ready = true
          this.emit('ready', endpoint)
          return endpoint
        }
      } catch { /* The server is still loading weights. */ }
      await delay(250)
    }
    if (this.current === entry) await this.#teardown()
    throw Object.assign(new Error('本地模型加载超时'), {code: 'engine_timeout', log: this.recentLog()})
  }

  /** Stops the running server and abandons any start that is still loading. */
  async stop() {
    this.generation++
    this.pending = null
    await this.#teardown()
  }

  async #teardown() {
    const entry = this.current
    if (!entry) return
    entry.stopping = true
    this.current = null
    const {child} = entry
    if (child.exitCode !== null || child.signalCode !== null) return
    const exited = new Promise(resolveExit => child.once('exit', resolveExit))
    child.kill('SIGTERM')
    const timer = setTimeout(() => child.kill('SIGKILL'), STOP_GRACE_MS)
    await exited
    clearTimeout(timer)
  }
}
