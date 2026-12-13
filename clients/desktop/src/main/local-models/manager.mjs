import {createHash} from 'node:crypto'
import {EventEmitter} from 'node:events'
import {createReadStream, createWriteStream, existsSync, promises as fs, readFileSync} from 'node:fs'
import {dirname, posix, resolve, sep} from 'node:path'
import {pipeline} from 'node:stream/promises'
import {setTimeout as delay} from 'node:timers/promises'
import tar from 'tar-stream'
import unbzip2 from 'unbzip2-stream'
import {findModel, modelDownloadBytes} from './catalog.mjs'

const MARKER = '.nova-installed.json'
const PARTIAL = '.partial'
const IDLE_TIMEOUT_MS = 60_000
const PROGRESS_INTERVAL_MS = 200
const DISK_MARGIN_BYTES = 512 * 1024 ** 2
const REMOVE = {recursive: true, force: true, maxRetries: 10, retryDelay: 100}

export class LocalModelError extends Error {
  constructor(code, message) { super(message); this.code = code }
}

async function hashFile(path, hash = createHash('sha256')) {
  for await (const chunk of createReadStream(path)) hash.update(chunk)
  return hash
}

async function sizeOf(path) {
  try { return (await fs.stat(path)).size } catch (error) { if (error.code === 'ENOENT') return 0; throw error }
}

async function directoryBytes(path) {
  let total = 0
  let entries
  try { entries = await fs.readdir(path, {withFileTypes: true}) } catch { return 0 }
  for (const entry of entries) {
    const child = resolve(path, entry.name)
    if (entry.isDirectory()) total += await directoryBytes(child)
    else if (entry.isFile()) total += await sizeOf(child)
  }
  return total
}

/** An id names one directory directly under the root: no separators, no `.`/`..`, nothing hidden. */
function safeModelId(id) {
  return typeof id === 'string' && id.length > 0 && !id.startsWith('.') && !id.includes('/') && !id.includes('\\') && !id.includes('\0')
}

/** A partial file is named for the bytes it holds, so a catalog swap to other weights never appends to it. */
export function partFileName(file) {
  return `${file.name}.${file.sha256.slice(0, 12)}.part`
}

/** Maps an archive entry to its installed relative path, or null when it is not selected or unsafe. */
export function selectArchiveEntry(entryName, extract) {
  const parts = entryName.replace(/^\.\//, '').split('/').filter(Boolean)
  // sherpa-onnx archives wrap everything in one top-level directory named after the model.
  const relative = parts.slice(1).join('/')
  if (!relative || parts.some(part => part === '..' || part === '.') || posix.isAbsolute(entryName)) return null
  for (const rule of extract) {
    if (rule === '*') return relative
    if (rule.endsWith('/') ? relative.startsWith(rule) : relative === rule) return relative
  }
  return null
}

async function extractArchive(archivePath, targetDirectory, extract) {
  const extractor = tar.extract()
  const written = new Set()
  extractor.on('entry', (header, stream, next) => {
    const relative = header.type === 'file' ? selectArchiveEntry(header.name, extract) : null
    if (!relative) {
      stream.on('end', next)
      stream.resume()
      return
    }
    const destination = resolve(targetDirectory, relative)
    if (!destination.startsWith(targetDirectory + sep)) {
      extractor.destroy(new LocalModelError('archive_invalid', '模型压缩包包含不安全的路径'))
      return
    }
    written.add(relative)
    fs.mkdir(dirname(destination), {recursive: true, mode: 0o700})
      .then(() => pipeline(stream, createWriteStream(destination, {flags: 'wx', mode: 0o600})))
      .then(() => next(), error => extractor.destroy(error))
  })
  await pipeline(createReadStream(archivePath), unbzip2(), extractor)
  for (const rule of extract.filter(rule => rule !== '*' && !rule.endsWith('/'))) {
    if (!written.has(rule)) throw new LocalModelError('archive_invalid', `模型压缩包缺少 ${rule}`)
  }
  if (written.size === 0) throw new LocalModelError('archive_invalid', '模型压缩包为空')
}

const PREFERRED_HOSTS = Object.freeze({'zh-CN': 'modelscope.cn', en: 'huggingface.co'})

/**
 * Orders a file's mirrors for the interface language: Chinese users start at ModelScope, which is
 * reachable from mainland China, and English users at Hugging Face. The others stay as fallbacks in
 * catalog order.
 */
export function orderSources(sources, language) {
  const host = PREFERRED_HOSTS[language === 'en' ? 'en' : 'zh-CN']
  const preferred = source => new URL(source).hostname === host || new URL(source).hostname.endsWith(`.${host}`)
  return [...sources.filter(preferred), ...sources.filter(source => !preferred(source))]
}

/**
 * Downloads catalog models into `root/<id>/`. Partial files survive cancellation and restarts so a later
 * download resumes with an HTTP Range request; nothing is visible under `root/<id>/` until every file has
 * matched its pinned sha256 and the staging directory has been renamed into place.
 */
export class LocalModelManager extends EventEmitter {
  constructor({root, catalog, fetchImpl = fetch, statfs = fs.statfs, language = () => 'zh-CN'}) {
    super()
    this.language = language
    this.root = resolve(root)
    this.catalog = catalog
    this.fetchImpl = fetchImpl
    this.statfs = statfs
    this.active = new Map()
    this.errors = new Map()
    this.removals = new Map()
  }

  modelDirectory(id) { return resolve(this.root, id) }
  partialDirectory(id) { return resolve(this.root, PARTIAL, id) }

  model(id) {
    const model = findModel(this.catalog, id)
    if (!model) throw new LocalModelError('unknown_model', '未知的本地模型')
    return model
  }

  #marker(id) {
    try {
      const marker = JSON.parse(readFileSync(resolve(this.modelDirectory(id), MARKER), 'utf8'))
      return marker?.id === id && marker.files && typeof marker.files === 'object' ? marker : null
    } catch { return null }
  }

  installed(id) {
    const model = this.model(id)
    const marker = this.#marker(id)
    return Boolean(marker) && model.files.every(file => marker.files[file.name] === file.sha256)
  }

  /**
   * An earlier complete download of `id` whose files the catalog has since re-pinned (a model swapped under
   * the same id). It no longer counts as installed but stays usable until a download replaces it in place.
   */
  outdated(id) {
    const model = this.model(id)
    const marker = this.#marker(id)
    return Boolean(marker) && !this.installed(id) && model.files.every(file => typeof marker.files[file.name] === 'string')
  }

  /** On disk and usable: installed, or an earlier version not yet replaced by its update. */
  runnable(id) { return this.installed(id) || this.outdated(id) }

  /** Absolute paths of a runnable model's files, keyed by role; archives resolve to the model directory. */
  installedFiles(id) {
    const model = this.model(id)
    if (!this.runnable(id)) return null
    const directory = this.modelDirectory(id)
    return Object.fromEntries(model.files.map(file => [file.role, file.role === 'archive' ? directory : resolve(directory, file.name)]))
  }

  /** The sha256s of a runnable model's files as installed; changes when an update replaces them in place. */
  installedRevision(id) {
    const marker = this.runnable(id) ? this.#marker(id) : null
    return marker ? this.model(id).files.map(file => marker.files[file.name]).join(',') : null
  }

  async status(id) {
    const model = this.model(id)
    const totalBytes = modelDownloadBytes(model)
    if (this.installed(id)) return {id, state: 'installed', receivedBytes: totalBytes, totalBytes}
    // An earlier version keeps working; the states below describe its update.
    const outdated = this.outdated(id) ? {outdated: true} : {}
    const active = this.active.get(id)
    if (active) return {id, state: 'downloading', receivedBytes: active.receivedBytes, totalBytes, ...outdated}
    let receivedBytes = 0
    for (const file of model.files) receivedBytes += Math.min(file.bytes, await sizeOf(resolve(this.partialDirectory(id), partFileName(file))))
    const error = this.errors.get(id)
    if (error) return {id, state: 'error', receivedBytes, totalBytes, error, ...outdated}
    return {id, state: receivedBytes > 0 ? 'paused' : 'absent', receivedBytes, totalBytes, ...outdated}
  }

  async statuses() {
    return Promise.all(this.catalog.models.map(model => this.status(model.id)))
  }

  /** Ids with files under the root that the catalog no longer lists (a model dropped in an update). */
  async #orphanIds() {
    const ids = new Set()
    for (const directory of [this.root, resolve(this.root, PARTIAL)]) {
      let entries = []
      try { entries = await fs.readdir(directory, {withFileTypes: true}) } catch { /* Nothing there yet. */ }
      for (const entry of entries) {
        if (!entry.isDirectory() || !safeModelId(entry.name) || findModel(this.catalog, entry.name)) continue
        // A model directory counts only with the marker this manager writes; partial directories are all ours.
        if (directory === this.root && !existsSync(resolve(directory, entry.name, MARKER))) continue
        ids.add(entry.name)
      }
    }
    return [...ids].sort()
  }

  async usage() {
    let installedBytes = 0
    for (const model of this.catalog.models) if (this.runnable(model.id)) installedBytes += modelDownloadBytes(model)
    const orphans = []
    for (const id of await this.#orphanIds()) {
      const modelBytes = this.#ownsModelDirectory(id) ? await directoryBytes(this.modelDirectory(id)) : 0
      const bytes = modelBytes + await directoryBytes(this.partialDirectory(id))
      orphans.push({id, bytes})
      installedBytes += bytes
    }
    let freeBytes = null
    try {
      await fs.mkdir(this.root, {recursive: true, mode: 0o700})
      const stats = await this.statfs(this.root)
      freeBytes = Number(stats.bavail) * Number(stats.bsize)
    } catch { /* Free space is advisory in the panel. */ }
    return {installedBytes, freeBytes, orphans}
  }

  /** Starts or resumes a download; concurrent calls for the same model share one transfer. */
  download(id) {
    const model = this.model(id)
    if (this.installed(id)) return Promise.resolve(this.installedFiles(id))
    const existing = this.active.get(id)
    if (existing) return existing.promise
    if (this.removals.has(id)) return Promise.reject(new LocalModelError('busy', '模型正在删除，请稍后再试'))
    const controller = new AbortController()
    const state = {controller, receivedBytes: 0, committing: false, promise: null}
    this.errors.delete(id)
    state.promise = this.#run(model, state).then(
      files => { this.active.delete(id); this.emit('state', {id, state: 'installed'}); return files },
      error => {
        this.active.delete(id)
        const cancelled = controller.signal.aborted
        if (!cancelled) this.errors.set(id, error instanceof LocalModelError ? error.code : 'download_failed')
        this.emit('state', {id, state: cancelled ? 'paused' : 'error', error: cancelled ? undefined : error.message})
        throw cancelled ? new LocalModelError('cancelled', '下载已暂停') : error
      })
    this.active.set(id, state)
    this.emit('state', {id, state: 'downloading'})
    return state.promise
  }

  /**
   * Pauses a transfer; its partial files are kept for a later resume. Once every file is verified the
   * install commits (unpack and rename) without interruption, since the partial files move into staging.
   */
  cancel(id) {
    const active = this.active.get(id)
    if (active && !active.committing) active.controller.abort()
  }

  /** A model directory under the root is ours when the catalog lists it or it carries this manager's marker. */
  #ownsModelDirectory(id) {
    return Boolean(findModel(this.catalog, id)) || existsSync(resolve(this.modelDirectory(id), MARKER))
  }

  /**
   * Deletes a model and its partial files, including one the catalog no longer lists; downloads of the
   * same model are refused until it finishes. An unlisted id with only a partial download leaves a
   * same-named directory under the root alone unless that directory carries the install marker.
   */
  remove(id) {
    const pending = this.removals.get(id)
    if (pending) return pending
    const removal = (async () => {
      if (!safeModelId(id) || (!findModel(this.catalog, id) && !(await this.#orphanIds()).includes(id))) throw new LocalModelError('unknown_model', '未知的本地模型')
      const active = this.active.get(id)
      if (active) {
        active.controller.abort()
        await active.promise.catch(() => {})
      }
      this.errors.delete(id)
      const ownsModelDirectory = this.#ownsModelDirectory(id)
      await fs.rm(this.partialDirectory(id), REMOVE)
      if (ownsModelDirectory) await fs.rm(this.modelDirectory(id), REMOVE)
      this.emit('state', {id, state: 'absent'})
    })().finally(() => this.removals.delete(id))
    this.removals.set(id, removal)
    return removal
  }

  async #ensureSpace(model, partial) {
    let needed = DISK_MARGIN_BYTES
    for (const file of model.files) {
      const remaining = file.bytes - Math.min(file.bytes, await sizeOf(resolve(partial, partFileName(file))))
      // An archive needs room for itself and its unpacked contents at the same time.
      needed += file.role === 'archive' ? remaining + file.bytes * 2 : remaining
    }
    let free
    try {
      const stats = await this.statfs(this.root)
      free = Number(stats.bavail) * Number(stats.bsize)
    } catch { return }
    if (free < needed) throw new LocalModelError('insufficient_space', `磁盘空间不足：还需要约 ${Math.ceil(needed / 1024 ** 3)} GB`)
  }

  async #run(model, state) {
    const partial = this.partialDirectory(model.id)
    await fs.mkdir(partial, {recursive: true, mode: 0o700})
    // Parts of other weights (an earlier catalog pin) can never complete this download.
    const current = new Set(model.files.map(partFileName))
    for (const name of await fs.readdir(partial)) if (name !== 'staging' && !current.has(name)) await fs.rm(resolve(partial, name), REMOVE)
    await this.#ensureSpace(model, partial)
    const done = new Map()
    for (const file of model.files) done.set(file.name, Math.min(file.bytes, await sizeOf(resolve(partial, partFileName(file)))))
    let reportedAt = -Infinity
    // A chunk arrives every few KB; each report crosses IPC and renders the panel.
    const report = complete => {
      state.receivedBytes = [...done.values()].reduce((sum, value) => sum + value, 0)
      const now = performance.now()
      if (!complete && now - reportedAt < PROGRESS_INTERVAL_MS) return
      reportedAt = now
      this.emit('progress', {id: model.id, receivedBytes: state.receivedBytes, totalBytes: modelDownloadBytes(model)})
    }
    for (const file of model.files) {
      await this.#fetchFile(file, resolve(partial, partFileName(file)), state.controller.signal, bytes => { done.set(file.name, bytes); report(bytes === file.bytes) })
    }
    state.controller.signal.throwIfAborted()
    state.committing = true
    const staging = resolve(partial, 'staging')
    await fs.rm(staging, REMOVE)
    await fs.mkdir(staging, {recursive: true, mode: 0o700})
    for (const file of model.files) {
      const source = resolve(partial, partFileName(file))
      if (file.role === 'archive') await extractArchive(source, staging, file.extract)
      // A rename keeps peak disk use at one copy of a multi-gigabyte model.
      else await fs.rename(source, resolve(staging, file.name))
    }
    await fs.writeFile(resolve(staging, MARKER), JSON.stringify({
      id: model.id,
      files: Object.fromEntries(model.files.map(file => [file.name, file.sha256])),
      installedAt: new Date().toISOString(),
    }), {mode: 0o600})
    const target = this.modelDirectory(model.id)
    await fs.rm(target, REMOVE)
    for (let attempt = 0; ; attempt++) {
      try { await fs.rename(staging, target); break } catch (error) {
        if (attempt === 10 || !['EPERM', 'EACCES', 'EBUSY', 'ENOTEMPTY'].includes(error.code)) throw error
        await delay(100)
      }
    }
    await fs.rm(partial, REMOVE)
    return this.installedFiles(model.id)
  }

  async #fetchFile(file, partPath, signal, onBytes) {
    let lastError
    for (const source of orderSources(file.sources, this.language())) {
      try {
        await this.#fetchFrom(source, file, partPath, signal, onBytes)
        return
      } catch (error) {
        // A mirror serving different bytes has already had its partial file discarded; the next source
        // starts from zero.
        if (signal.aborted) throw error
        lastError = error
      }
    }
    throw lastError instanceof LocalModelError ? lastError : new LocalModelError('download_failed', `模型下载失败：${lastError?.message ?? '网络错误'}`)
  }

  async #fetchFrom(source, file, partPath, signal, onBytes) {
    let offset = Math.min(file.bytes, await sizeOf(partPath))
    if (offset > 0 && await sizeOf(partPath) > file.bytes) {
      await fs.rm(partPath, {force: true})
      offset = 0
    }
    if (offset < file.bytes) {
      const idle = new AbortController()
      let timer
      const arm = () => { clearTimeout(timer); timer = setTimeout(() => idle.abort(), IDLE_TIMEOUT_MS) }
      arm()
      try {
        const response = await this.fetchImpl(source, {
          headers: offset > 0 ? {Range: `bytes=${offset}-`} : {},
          signal: AbortSignal.any([signal, idle.signal]),
          redirect: 'follow',
        })
        // ModelScope answers a Range request for a small (non-LFS) file with 200 plus Content-Range and
        // only the requested bytes, so a 200 that carries Content-Range on a resume is partial content.
        const range = /^bytes (\d+)-/.exec(response.headers.get('content-range') ?? '')
        if (response.status === 206 || (response.status === 200 && offset > 0 && range)) {
          // Appending bytes from any other offset would corrupt the partial file.
          const start = Number(range?.[1])
          if (start !== offset) {
            await response.body?.cancel()
            await fs.rm(partPath, {force: true})
            throw new LocalModelError('download_failed', '下载源返回了错误的续传位置')
          }
        } else if (response.status === 200) offset = 0
        else throw new LocalModelError('download_failed', `HTTP ${response.status}`)
        if (!response.body) throw new LocalModelError('download_failed', '响应为空')
        let written = offset
        onBytes(written)
        const body = response.body
        // pipeline() rejects on a write failure such as ENOSPC and cancels the response body.
        await pipeline(async function* () {
          for await (const chunk of body) {
            arm()
            written += chunk.byteLength
            if (written > file.bytes) throw new LocalModelError('checksum_mismatch', '模型文件大小与目录不符')
            yield chunk
            onBytes(written)
          }
        }, createWriteStream(partPath, {flags: offset > 0 ? 'a' : 'w', mode: 0o600})).catch(async error => {
          if (error.code === 'checksum_mismatch') await fs.rm(partPath, {force: true})
          if (idle.signal.aborted && !signal.aborted) throw new LocalModelError('download_failed', '下载超时')
          throw error
        })
      } finally { clearTimeout(timer) }
    }
    if (await sizeOf(partPath) !== file.bytes) throw new LocalModelError('download_failed', '模型文件下载不完整')
    const digest = (await hashFile(partPath)).digest('hex')
    signal.throwIfAborted()
    if (digest !== file.sha256) {
      await fs.rm(partPath, {force: true})
      throw new LocalModelError('checksum_mismatch', '模型文件校验失败，已删除，请重新下载')
    }
    onBytes(file.bytes)
  }
}

export function localModelRoot(userData) {
  return resolve(userData, 'local-models')
}

export function hasPartialDownloads(root) {
  return existsSync(resolve(root, PARTIAL))
}
