import {execFile, spawn} from 'node:child_process'
import {randomBytes} from 'node:crypto'
import {EventEmitter} from 'node:events'
import {existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync} from 'node:fs'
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

export function resolveLlamaServerBinary({isPackaged, resourcesPath, packageRoot}) {
  // Packaged under native/ so the native resource manifest and the signing hook cover it and its dylibs;
  // source runs use scripts/fetch-llama-server.mjs output.
  const binary = isPackaged ? resolve(resourcesPath, 'native', 'llama.cpp', 'llama-server') : resolve(packageRoot, 'build', 'llama.cpp', 'llama-server')
  return existsSync(binary) ? binary : null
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

const OWNED_FILE = /^llama-server-(\d+)-([0-9a-f]{16})\.(key|pid)$/

function processAlive(pid) {
  try { process.kill(pid, 0); return true } catch (error) { return error.code === 'EPERM' }
}

/** The parent pid and command line of a process, or null when it cannot be read. */
async function describeProcess(pid) {
  return new Promise(done => execFile('/bin/ps', ['-ww', '-o', 'ppid=,command=', '-p', String(pid)], {timeout: 5_000}, (error, stdout) => {
    const match = error ? null : /^\s*(\d+)\s+(.*)$/s.exec(stdout)
    done(match ? {parent: Number(match[1]), command: match[2]} : null)
  }))
}

function startedWithKeyFile(command, keyFile) {
  return command.split(' --model ')[0].endsWith('/llama-server') && command.includes(` --api-key-file ${keyFile} `)
}

/**
 * Clears what a crashed app left in the key directory: a server whose app is gone keeps gigabytes of model
 * memory, and a key file outlives a crash during loading. A process is killed only when it is a llama-server
 * started with exactly the key file recorded here and has been reparented to launchd, so a reused pid or
 * another running app is never touched. A record stays until its process is known to be gone or not ours.
 */
export async function sweepStaleServers(keyDirectory, {describe = describeProcess, alive = processAlive, kill = process.kill.bind(process)} = {}) {
  let names
  try { names = readdirSync(keyDirectory) } catch { return }
  for (const name of names.filter(name => name.endsWith('.pid'))) {
    if (!OWNED_FILE.test(name)) continue
    const path = resolve(keyDirectory, name), key = `${name.slice(0, -4)}.key`
    let pid
    try { pid = Number(readFileSync(path, 'utf8')) } catch { continue }
    if (Number.isInteger(pid) && pid > 1) {
      const running = await describe(pid)
      if (!running && alive(pid)) continue
      if (running && startedWithKeyFile(running.command, resolve(keyDirectory, key))) {
        if (running.parent !== 1) continue
        try { kill(pid, 'SIGKILL') } catch { continue }
      }
    }
    rmSync(path, {force: true})
    rmSync(resolve(keyDirectory, key), {force: true})
  }
  for (const name of readdirSync(keyDirectory)) {
    const match = OWNED_FILE.exec(name)
    if (match?.[3] === 'key' && !existsSync(resolve(keyDirectory, name.replace(/key$/, 'pid'))) && !alive(Number(match[1]))) rmSync(resolve(keyDirectory, name), {force: true})
  }
}

/** Why a server failed, from its log; the log itself names local paths and stays in memory. */
export function engineFailureReason(lines = []) {
  const text = lines.join('\n')
  if (/out of memory|insufficient memory|failed to allocate|unable to allocate/iu.test(text)) return 'out_of_memory'
  if (/couldn't bind|failed to bind|address already in use/iu.test(text)) return 'port_in_use'
  if (/failed to load model|error loading model/iu.test(text)) return 'model_load_failed'
  if (/library not loaded|dyld/iu.test(text)) return 'engine_damaged'
  return 'unknown'
}

/**
 * Runs at most one llama-server process, bound to a random loopback port and protected by a per-launch
 * bearer key. The runtime reaches it through the existing self-hosted OpenAI-compatible LLM path.
 */
export class LlamaServerSupervisor extends EventEmitter {
  constructor({binary, keyDirectory = tmpdir(), spawnImpl = spawn, fetchImpl = fetch, portImpl = freeLoopbackPort, sweepImpl = sweepStaleServers, loadTimeoutMs = LOAD_TIMEOUT_MS, stopGraceMs = STOP_GRACE_MS}) {
    super()
    this.binary = binary
    this.keyDirectory = keyDirectory
    this.generation = 0
    this.spawnImpl = spawnImpl
    this.fetchImpl = fetchImpl
    this.portImpl = portImpl
    this.sweepImpl = sweepImpl
    this.loadTimeoutMs = loadTimeoutMs
    this.stopGraceMs = stopGraceMs
    this.current = null
    this.pending = null
    this.last = null
    this.live = new Set()
    this.teardown = Promise.resolve()
    this.swept = null
    this.log = []
  }

  get endpoint() {
    return this.current?.ready ? this.current.endpoint : null
  }

  recentLog() { return this.log.slice() }

  /** Whether a running, stopping or starting server uses this model's files. */
  usesModel(id) {
    return this.pending?.modelId === id || [...this.live].some(entry => entry.modelId === id)
  }

  /**
   * Starts the model, or returns the running endpoint when the same model and files are already loaded.
   * `revision` identifies the bytes behind the paths (the installed sha256s), so a model updated in place
   * under the same id and paths restarts the server instead of serving the old weights.
   */
  async ensure({modelId, files, contextTokens = 16384, revision = null}, reuse = null) {
    if (!this.binary) throw Object.assign(new Error('本地推理引擎缺失，请重新安装应用'), {code: 'engine_missing'})
    const key = JSON.stringify([modelId, files.model, files.mmproj ?? null, contextTokens, revision])
    if (this.current?.key === key && this.current.ready) return this.current.endpoint
    if (this.pending?.key === key) return this.pending.promise
    // Each new request or stop() supersedes older starts; they give up at their next checkpoint.
    const generation = ++this.generation
    const promise = (async () => {
      await this.#teardown()
      this.swept ??= Promise.resolve(this.sweepImpl(this.keyDirectory)).catch(() => {})
      await this.swept
      this.last = {modelId, files, contextTokens, revision}
      return this.#start({key, modelId, files, contextTokens, generation, reuse})
    })()
    this.pending = {key, modelId, promise}
    try { return await promise } finally { if (this.pending?.promise === promise) this.pending = null }
  }

  /**
   * Brings a crashed server back on the same port and key, so a runtime that was launched with that
   * endpoint keeps working without a restart.
   */
  async restart(endpoint) {
    if (!this.last) throw Object.assign(new Error('本地模型启动已取消'), {code: 'engine_stopped'})
    return this.ensure(this.last, {port: Number(new URL(endpoint.baseUrl).port), apiKey: endpoint.apiKey})
  }

  async #start({key, modelId, files, contextTokens, generation, reuse}) {
    const superseded = () => Object.assign(new Error('本地模型启动已取消'), {code: 'engine_stopped'})
    const port = reuse?.port ?? await this.portImpl()
    if (generation !== this.generation) throw superseded()
    const apiKey = reuse?.apiKey ?? randomBytes(24).toString('hex')
    mkdirSync(this.keyDirectory, {recursive: true, mode: 0o700})
    const base = resolve(this.keyDirectory, `llama-server-${process.pid}-${randomBytes(8).toString('hex')}`)
    const apiKeyFile = `${base}.key`, pidFile = `${base}.pid`
    writeFileSync(apiKeyFile, `${apiKey}\n`, {flag: 'wx', mode: 0o600})
    const removeKeyFile = () => rmSync(apiKeyFile, {force: true})
    this.log = []
    let child
    try {
      child = this.spawnImpl(this.binary, llamaServerArguments({port, apiKeyFile, modelId, files, contextTokens}), {
        stdio: ['ignore', 'pipe', 'pipe'],
        env: {PATH: process.env.PATH ?? '/usr/bin:/bin', HOME: process.env.HOME ?? ''},
      })
    } catch (error) { removeKeyFile(); throw Object.assign(new Error('本地模型启动失败'), {code: 'engine_exited', cause: error, log: []}) }
    const endpoint = Object.freeze({baseUrl: `http://127.0.0.1:${port}/v1`, apiKey, model: modelId})
    const entry = {key, modelId, child, endpoint, removeKeyFile, removeFiles: () => { removeKeyFile(); rmSync(pidFile, {force: true}) }, listening: false, ready: false, stopping: false, exited: null, gone: null}
    this.current = entry
    this.live.add(entry)
    const record = chunk => {
      for (const line of String(chunk).split(/\r?\n/)) if (line.trim()) this.log.push(line.slice(0, 500))
      if (this.log.length > LOG_LINES) this.log.splice(0, this.log.length - LOG_LINES)
    }
    for (const stream of [child.stdout, child.stderr]) {
      let tail = ''
      stream?.on('data', chunk => {
        record(chunk)
        if (entry.listening) return
        tail = (tail + chunk).slice(-4096)
        // Only our own child can say this; another program that took the port could answer the health probe.
        entry.listening = tail.includes(`listening on http://127.0.0.1:${port}`)
      })
    }
    entry.gone = new Promise(resolveGone => {
      const leave = result => {
        if (entry.exited) return
        entry.exited = result
        entry.removeFiles()
        this.live.delete(entry)
        if (this.current === entry) this.current = null
        resolveGone()
        if (!entry.stopping && !result.error) this.emit('exit', {modelId, endpoint, code: result.code, signal: result.signal, unexpected: entry.ready})
      }
      child.once('exit', (code, signal) => leave({code, signal}))
      // A child that never spawned reports only 'error'; on a running child the event is a failed signal.
      child.on('error', error => { if (child.pid === undefined) leave({code: null, signal: null, error}) })
    })
    if (child.pid !== undefined) try { writeFileSync(pidFile, String(child.pid), {mode: 0o600}) } catch { /* Only a later crash sweep needs it. */ }
    const deadline = Date.now() + this.loadTimeoutMs
    while (Date.now() < deadline) {
      if (entry.stopping || generation !== this.generation) {
        if (this.current === entry) await this.#teardown()
        throw superseded()
      }
      if (entry.exited) throw Object.assign(new Error('本地模型启动失败'), {code: 'engine_exited', log: this.recentLog()})
      try {
        const response = await this.fetchImpl(`http://127.0.0.1:${port}/health`, {signal: AbortSignal.timeout(2_000)})
        if (response.ok && entry.listening && !entry.exited && !entry.stopping && generation === this.generation) {
          // llama-server read the key at startup; the file is no longer needed.
          removeKeyFile()
          entry.ready = true
          this.emit('ready', endpoint)
          return endpoint
        }
      } catch { /* The server is still loading weights. */ }
      await Promise.race([delay(250), entry.gone])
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

  /** Synchronous last resort for process exit: nothing may outlive the app with the model in memory. */
  killNow() {
    this.generation++
    for (const entry of this.live) {
      entry.stopping = true
      if (entry.child.pid !== undefined) try { entry.child.kill('SIGKILL') } catch { /* Already gone. */ }
      // The pid record stays until the process is seen to exit; otherwise the next launch sweeps it.
      entry.removeKeyFile()
    }
  }

  /** Every caller waits for all servers that are still going down, not only for the one it stopped. */
  #teardown() {
    const entry = this.current
    if (!entry) return this.teardown
    entry.stopping = true
    this.current = null
    this.teardown = Promise.all([this.teardown, this.#terminate(entry)]).then(() => {})
    return this.teardown
  }

  async #terminate(entry) {
    const signal = name => {
      // Without a pid the spawn already failed and 'error' is on its way; kill() would signal our own process group.
      if (entry.exited || entry.child.pid === undefined) return
      try { entry.child.kill(name) } catch { /* Already gone. */ }
    }
    signal('SIGTERM')
    for (const name of ['SIGKILL', null]) {
      const timer = new AbortController()
      await Promise.race([entry.gone, delay(this.stopGraceMs, undefined, {signal: timer.signal, ref: false}).catch(() => {})])
      timer.abort()
      if (entry.exited) return
      if (name) signal(name)
    }
    // Even SIGKILL did not end it (stuck in the kernel); never hold a quit or a new start for it.
  }
}
