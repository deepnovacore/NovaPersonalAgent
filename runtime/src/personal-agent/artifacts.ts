import {createHash} from 'node:crypto'
import {spawn} from 'node:child_process'
import {open, realpath, stat} from 'node:fs/promises'
import {basename, dirname, extname, isAbsolute, relative, sep} from 'node:path'
import {SensitivePathPolicy} from '../memory/sensitivity.js'

/** Where a finished file came from. `root` bounds it; a file the user approved outside its Build project has no root. */
export interface ArtifactCandidate {
  readonly path: string
  readonly root: string | null
  readonly source: ArtifactSource
}
export interface ArtifactSource {
  readonly kind: 'build' | 'task'
  readonly conversation_id: string
  readonly task_id?: string
  /** The public `workspace-file:` ref the task already shows. */
  readonly ref?: string
  readonly title: string
}
/** Never carries a path: the renderer names an artifact by id only. */
export interface Artifact {
  readonly id: string
  readonly title: string
  readonly name: string
  readonly type: ArtifactType
  readonly size: number
  readonly updated_at: string
  readonly source: ArtifactSource
}
export type ArtifactType = 'web' | 'document' | 'sheet' | 'slides' | 'image' | 'audio' | 'video'
export interface ArtifactPreview {readonly kind: 'html' | 'image'; readonly media_type: string; readonly data_base64: string}

const TYPES = new Map<string, ArtifactType>(Object.entries({
  html: 'web', htm: 'web', pdf: 'document', docx: 'document', doc: 'document', md: 'document', txt: 'document', rtf: 'document',
  xlsx: 'sheet', csv: 'sheet', pptx: 'slides', png: 'image', jpg: 'image', jpeg: 'image', webp: 'image', gif: 'image', svg: 'image',
  mp3: 'audio', wav: 'audio', m4a: 'audio', mp4: 'video', mov: 'video',
} as const))
const IMAGE_MEDIA = new Map(Object.entries({png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', webp: 'image/webp', gif: 'image/gif', svg: 'image/svg+xml'}))
/** Repository plumbing that happens to be prose; a user looks for results, not for these. */
const PLUMBING = /^(?:readme|changelog|contributing|license|licence|notice|security|code_of_conduct|agents|claude|requirements[^.]*|cmakelists|robots|llms|humans)(?:[.-][^.]+)*\.(?:md|txt|rtf)$/iu
const MAX_ITEMS = 200, MAX_CANDIDATES = 4000, STAT_BATCH = 32
export const ARTIFACT_HTML_BYTES = 1024 * 1024, ARTIFACT_IMAGE_BYTES = 4 * 1024 * 1024
const sensitive = new SensitivePathPolicy()

const extension = (path: string): string => extname(path).slice(1).toLowerCase()
/** Finished documents only. The list is also the open allowlist, so nothing executable can reach the OS opener. */
export function artifactType(path: string, root: string | null): ArtifactType | null {
  const type = TYPES.get(extension(path)), name = basename(path)
  if (!type || PLUMBING.test(name) || !sensitive.allows(path)) return null
  const segments = (root === null ? name : relative(root, path)).split(/[\\/]/u)
  return segments.some(part => part.startsWith('.') || part === 'node_modules') ? null : type
}
const inside = (root: string, path: string): boolean => {
  const value = relative(root, path)
  return value !== '' && value !== '..' && !value.startsWith('..' + sep) && !isAbsolute(value)
}
function artifactTitle(path: string, root: string | null): string {
  const name = basename(path), stem = name.slice(0, -extname(name).length) || name
  if (!/^index\.html?$/iu.test(name)) return stem
  const parent = dirname(path)
  return basename(parent) || basename(root ?? '') || stem
}

type Launch = (file: string, args: readonly string[]) => Promise<void>
const launchDetached: Launch = (file, args) => new Promise((resolve, reject) => {
  const child = spawn(file, [...args], {detached: true, stdio: 'ignore'})
  child.once('error', error => reject(new Error('artifact opener failed', {cause: error})))
  child.once('spawn', () => { child.unref(); resolve() })
})

interface Inspected {path: string; root: string | null; type: ArtifactType; size: number; mtime: number; dev: number; ino: number}
interface Known {path: string; root: string | null; real: string}
/** A view over records that already exist (Build calls, task refs); it stores nothing of its own. */
export class ArtifactIndex {
  #known = new Map<string, Known>()
  constructor(readonly candidates: () => Promise<readonly ArtifactCandidate[]>, readonly launch: Launch = launchDetached, readonly platform: string = process.platform) {}

  async list(): Promise<Artifact[]> {
    const seen = new Set<string>(), rows: Artifact[] = [], known = new Map<string, Known>()
    const candidates = (await this.candidates()).slice(0, MAX_CANDIDATES)
    for (let start = 0; start < candidates.length; start += STAT_BATCH) {
      const batch = await Promise.all(candidates.slice(start, start + STAT_BATCH).map(async candidate => ({candidate, file: await this.#inspect(candidate.path, candidate.root)})))
      // First candidate wins: the caller orders them newest source first.
      for (const {candidate, file} of batch) {
        if (!file || seen.has(file.path)) continue
        seen.add(file.path)
        const id = createHash('sha256').update(file.path).digest('hex')
        known.set(id, {path: candidate.path, root: candidate.root, real: file.path})
        rows.push({id, title: artifactTitle(file.path, file.root), name: basename(file.path), type: file.type, size: file.size, updated_at: new Date(file.mtime).toISOString(), source: candidate.source})
      }
    }
    this.#known = known
    return rows.sort((a, b) => b.updated_at.localeCompare(a.updated_at)).slice(0, MAX_ITEMS)
  }

  async preview(id: string): Promise<ArtifactPreview> {
    const {path, dev, ino} = await this.#resolve(id), ext = extension(path), media = IMAGE_MEDIA.get(ext), html = ext === 'html' || ext === 'htm'
    if (!html && !media) throw Error('artifact_preview_unsupported')
    // The bytes must be the file that was just checked, whatever its path names by now; errors never carry a path.
    const limit = html ? ARTIFACT_HTML_BYTES : ARTIFACT_IMAGE_BYTES
    const file = await open(path, 'r').catch(() => { throw Error('artifact_unavailable') })
    let bytes: Buffer
    try {
      const info = await file.stat()
      if (!info.isFile() || info.dev !== dev || info.ino !== ino) throw Error('artifact_unavailable')
      if (info.size > limit) throw Error('artifact_preview_too_large')
      bytes = await file.readFile().catch(() => { throw Error('artifact_unavailable') })
    } finally { await file.close() }
    if (bytes.length > limit) throw Error('artifact_preview_too_large')
    return {kind: html ? 'html' : 'image', media_type: media ?? 'text/html', data_base64: bytes.toString('base64')}
  }

  /** Only a path this host listed and re-checked reaches the OS; never a renderer value. */
  async open(id: string, reveal = false): Promise<void> {
    const {path} = await this.#resolve(id)
    if (this.platform === 'darwin') await this.launch('/usr/bin/open', reveal ? ['-R', path] : [path])
    else await this.launch(this.platform === 'win32' ? 'explorer.exe' : 'xdg-open', [reveal ? dirname(path) : path])
  }

  async #resolve(id: string): Promise<Inspected> {
    if (!this.#known.has(id)) await this.list()
    const known = this.#known.get(id)
    // The record that granted this file may be gone (deleted conversation, replaced workspace): ask again before every use.
    if (!known || !(await this.candidates()).some(item => item.path === known.path && item.root === known.root)) throw Error('artifact_unavailable')
    const file = await this.#inspect(known.path, known.root)
    if (file?.path !== known.real) throw Error('artifact_unavailable')
    return file
  }

  async #inspect(path: string, root: string | null): Promise<Inspected | null> {
    try {
      if (!isAbsolute(path) || path.includes('\0')) return null
      const real = await realpath(path), realRoot = root === null ? null : await realpath(root)
      // Without a root the recorded path was already resolved when it was written; a link there now is a replacement.
      if (realRoot === null ? real !== path : !inside(realRoot, real)) return null
      const type = artifactType(real, realRoot)
      if (!type) return null
      const info = await stat(real)
      return info.isFile() ? {path: real, root: realRoot, type, size: info.size, mtime: info.mtimeMs, dev: info.dev, ino: info.ino} : null
    } catch { return null }
  }
}

export const withinProject = (project: string, path: string): boolean => inside(project, path)
