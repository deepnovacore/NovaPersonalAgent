import {isAbsolute, relative, resolve, sep} from 'node:path'
import {SensitiveContentPolicy, SensitivePathPolicy} from '../memory/sensitivity.js'

const content = new SensitiveContentPolicy()
const paths = new SensitivePathPolicy()
const PREFIX = 'workspace-file:'
/** A task event keeps at most this many refs. */
const MAX_REFS = 128

/** Public `workspace-file:` refs for changed files: workspace-relative, never sensitive, never outside the workspace.
 *  `redact` is the transport's own sanitizer: a path it would change names a secret and is dropped. */
export function workspaceFileRefs(workspace: string, changed: readonly unknown[], redact: (text: string) => string = text => text): string[] {
  const refs: string[] = []
  for (const value of changed) {
    if (typeof value !== 'string') continue
    const absolute = resolve(workspace, value), path = relative(workspace, absolute)
    if (!path || isAbsolute(path) || path === '..' || path.startsWith('..' + sep) || /[\p{C}]/u.test(path) || path.length > 480) continue
    if (!paths.allows(absolute) || content.scrub('artifact_path', path).kind !== 'clean' || redact(path) !== path) continue
    const ref = PREFIX + path
    if (!refs.includes(ref)) refs.push(ref)
    if (refs.length === MAX_REFS) break
  }
  return refs
}

export function workspaceFilePath(ref: string): string | null {
  return ref.startsWith(PREFIX) && ref.length > PREFIX.length ? ref.slice(PREFIX.length) : null
}
