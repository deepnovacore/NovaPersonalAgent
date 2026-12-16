import {existsSync} from 'node:fs'
import {join} from 'node:path'
import {fileURLToPath} from 'node:url'

/**
 * A file elsewhere in the repository, such as a fixture shared with the Flutter client. Tests normally run from
 * runtime/dist/test inside the checkout; the Space stack runs them from a packaged copy, with the checkout as the
 * working directory.
 */
export function repoFile(path: string): string {
  const beside = fileURLToPath(new URL(`../../../../${path}`, import.meta.url))
  return existsSync(beside) ? beside : join(process.cwd(), path)
}
