// Decide whether the heavy CI jobs must run again for this checkout.
//
// The key hashes every tracked file, except for the text of Markdown that only the light `docs-contract` job reads, so
// the same code always has the same key, whichever commit carries it. Documentation paths and modes still count: a
// new name may not check out on every platform. A CI run in which every heavy job really ran and passed
// uploads an artifact named after the key. The name alone proves nothing, because a branch can run a different ci.yml:
// the commit GitHub records for that run must also have the same key, so it ran this very workflow on this very code.
// (A pull request tested on top of a newer base fails that check and only costs a full run.) Anything short of that
// proof, a fork's artifact, a run that is not a finished success or any API error means the jobs run in full.
import {createHash} from 'node:crypto'
import {execFileSync} from 'node:child_process'
import {appendFileSync} from 'node:fs'
import {pathToFileURL} from 'node:url'

// cli/README.md and server-cli/README.md ship inside npm packages, so they are deliberately not documentation here.
export const isDocumentation = path => /^docs\/.+\.md$/u.test(path) || /^README(?:\.[A-Za-z-]+)?\.md$/u.test(path)

/** Files as {mode, type, sha, path}. */
export function codeKey(files) {
  if (files.length === 0) throw new Error('empty git tree')
  const code = files.map(file => `${file.mode} ${file.type} ${isDocumentation(file.path) ? 'documentation' : file.sha}\t${file.path}`)
  return createHash('sha256').update(code.sort().join('\0')).digest('hex')
}

/** Parses `git ls-tree -r -z` output. Throws on a path that is not valid UTF-8, which would not hash faithfully. */
export function parseListing(buffer) {
  return new TextDecoder('utf-8', {fatal: true, ignoreBOM: true}).decode(buffer).split('\0').filter(Boolean).map(record => {
    const [, mode, type, sha, path] = record.match(/^(\d{6}) (\w+) ([0-9a-f]+)\t(.+)$/su)
    return {mode, type, sha, path}
  })
}

export const artifactName = key => `ci-evidence-${key}`

/** Returns the run that proves `key`, or undefined. `get` resolves an API path to JSON and throws on any failure. */
export async function findEvidence({get, repository, repositoryId, key}) {
  const name = artifactName(key)
  const {artifacts} = await get(`/repos/${repository}/actions/artifacts?per_page=100&name=${name}`)
  for (const artifact of artifacts) {
    if (artifact.name !== name || artifact.expired !== false) continue
    // A fork's pull request can upload any name it likes; only runs of this repository's own branches count.
    const source = artifact.workflow_run
    if (source?.repository_id !== repositoryId || source.head_repository_id !== repositoryId) continue
    const run = await get(`/repos/${repository}/actions/runs/${source.id}`)
    if (run.path !== '.github/workflows/ci.yml' || run.head_repository?.id !== repositoryId) continue
    if (run.status !== 'completed' || run.conclusion !== 'success') continue
    const {tree, truncated} = await get(`/repos/${repository}/git/trees/${run.head_sha}?recursive=1`)
    if (truncated !== false || codeKey(tree.filter(entry => entry.type !== 'tree')) !== key) continue
    return {id: run.id, url: run.html_url}
  }
  return undefined
}

/** `full` stays 'true' unless a run proves otherwise. Never throws for a lookup problem. */
export async function decide({get, repository, repositoryId, key, force}) {
  if (force) return {full: 'true', reason: 'a full run was required for this event'}
  try {
    const run = await findEvidence({get, repository, repositoryId, key})
    if (run) return {full: 'false', reason: `the same code already passed every job: ${run.url}`}
    return {full: 'true', reason: 'no successful CI run covers this code'}
  } catch (error) {
    return {full: 'true', reason: `evidence lookup failed: ${error.message}`}
  }
}

async function main() {
  const key = codeKey(parseListing(execFileSync('git', ['ls-tree', '-r', '-z', 'HEAD'], {maxBuffer: 64 * 1024 * 1024})))
  const get = async path => {
    const response = await fetch(`${process.env.GITHUB_API_URL}${path}`, {
      headers: {accept: 'application/vnd.github+json', authorization: `Bearer ${process.env.GH_TOKEN}`},
      signal: AbortSignal.timeout(20_000),
    })
    if (!response.ok) throw new Error(`HTTP ${response.status}`)
    return response.json()
  }
  const decision = await decide({
    get, key, force: process.env.FORCE_FULL === 'true',
    repository: process.env.GITHUB_REPOSITORY, repositoryId: Number(process.env.GITHUB_REPOSITORY_ID),
  })
  console.log(`key ${key}\nfull=${decision.full}: ${decision.reason}`)
  if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `Heavy CI jobs ${decision.full === 'true' ? 'run' : 'skipped'}: ${decision.reason}\n`)
  // Last, so that a failure above can never leave `full=false` behind.
  if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, `key=${key}\nfull=${decision.full}\n`)
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main()
