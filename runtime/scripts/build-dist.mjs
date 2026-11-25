import {existsSync, readFileSync, readdirSync, rmSync, rmdirSync, statSync} from 'node:fs'
import {spawnSync} from 'node:child_process'
import {createRequire} from 'node:module'
import {isAbsolute, join, relative, resolve, sep} from 'node:path'
import {fileURLToPath} from 'node:url'

// Incremental runtime build. tsc reuses dist/.tsbuildinfo, so repeated builds in one
// test flow only recompile what changed. Incremental tsc never deletes outputs, so this
// script also removes compiled files whose source is gone; otherwise
// `node --test dist/test/*.test.js` could keep running a deleted test. `npm run clean`
// still wipes dist for a from-scratch build.
export const SOURCE_ROOTS = Object.freeze(['src', 'eval', 'test'])
// Copied by postbuild (prepare-voicemem-sdk), not emitted by tsc.
const FOREIGN_OUTPUTS = Object.freeze([join('src', 'memory', 'voicemem-sdk')])
const EMITTED = /(?:\.d\.ts\.map|\.d\.ts|\.js\.map|\.js)$/u

function walk(root, prefix = '') {
  const directory = join(root, prefix)
  if (!existsSync(directory)) return []
  return readdirSync(directory, {withFileTypes: true}).flatMap(entry => {
    const path = prefix ? join(prefix, entry.name) : entry.name
    if (FOREIGN_OUTPUTS.includes(path)) return []
    return entry.isDirectory() ? walk(root, path) : [path]
  })
}

/** Maps a dist-relative output path to the source path tsc emits it from. */
export function sourceFor(output) {
  if (EMITTED.test(output)) return output.replace(EMITTED, '.ts')
  // resolveJsonModule copies imported JSON verbatim.
  return output
}

/** JSON sources tsc copied last time, read from its build info (paths there are relative to distRoot). */
function copiedJson(packageRoot, distRoot) {
  let info
  try { info = JSON.parse(readFileSync(join(distRoot, '.tsbuildinfo'), 'utf8')) } catch { return [] }
  return (Array.isArray(info?.fileNames) ? info.fileNames : [])
    .filter(name => typeof name === 'string' && name.endsWith('.json'))
    .map(name => relative(packageRoot, resolve(distRoot, name)))
    .filter(file => !file.startsWith('..') && !isAbsolute(file) && SOURCE_ROOTS.includes(file.split(/[\\/]/u)[0]))
}

/** Sources whose output (.js, or a copied .json) is missing, which incremental tsc would not re-emit. */
export function missingOutputs(packageRoot, distRoot = join(packageRoot, 'dist')) {
  const scripts = SOURCE_ROOTS.flatMap(root => walk(packageRoot, root))
    .filter(file => file.endsWith('.ts') && !file.endsWith('.d.ts'))
    .filter(file => !existsSync(join(distRoot, file.replace(/\.ts$/u, '.js'))))
  const json = copiedJson(packageRoot, distRoot).filter(file => existsSync(join(packageRoot, file)) && !existsSync(join(distRoot, file)))
  return [...scripts, ...json]
}

/** The dist root tsc writes to: a passed --outDir (resolved against cwd, as tsc does) or the tsconfig default. */
export function distRootFromArgs(packageRoot, args, cwd = process.cwd()) {
  let outDir
  for (let index = 0; index < args.length; index++) {
    const arg = args[index]
    if (arg === '--outDir' && args[index + 1] !== undefined) outDir = args[++index]
    else if (arg.startsWith('--outDir=')) outDir = arg.slice('--outDir='.length)
  }
  return outDir === undefined ? join(packageRoot, 'dist') : resolve(cwd, outDir)
}

/** Compiles, then prunes stale outputs even after a failed compile; returns the compiler's exit status. */
export function buildDist({packageRoot, args = [], compile, log = console.log}) {
  const distRoot = distRootFromArgs(packageRoot, args)
  const buildInfo = join(distRoot, '.tsbuildinfo')
  // tsc trusts its build info even when outputs were deleted by hand; force a full emit then.
  if (existsSync(buildInfo) && missingOutputs(packageRoot, distRoot).length > 0) rmSync(buildInfo, {force: true})
  const status = compile(args)
  const removed = pruneStaleOutputs(packageRoot, distRoot)
  if (removed.length > 0) log(`Removed ${removed.length} stale runtime output(s): ${removed.map(file => file.split(sep).join('/')).join(', ')}`)
  return status
}

/** Deletes compiled outputs whose source file no longer exists; returns them dist-relative. */
export function pruneStaleOutputs(packageRoot, distRoot = join(packageRoot, 'dist')) {
  const removed = []
  for (const root of SOURCE_ROOTS) {
    for (const output of walk(distRoot, root)) {
      if (existsSync(join(packageRoot, sourceFor(output)))) continue
      rmSync(join(distRoot, output), {force: true})
      removed.push(output)
    }
    removeEmptyDirectories(join(distRoot, root))
  }
  return removed
}

function removeEmptyDirectories(directory) {
  if (!existsSync(directory) || !statSync(directory).isDirectory()) return
  for (const entry of readdirSync(directory, {withFileTypes: true})) {
    if (entry.isDirectory()) removeEmptyDirectories(join(directory, entry.name))
  }
  if (readdirSync(directory).length === 0) rmdirSync(directory)
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const packageRoot = resolve(import.meta.dirname, '..')
  const tsc = createRequire(import.meta.url).resolve('typescript/bin/tsc')
  const status = buildDist({packageRoot, args: process.argv.slice(2),
    compile: args => spawnSync(process.execPath, [tsc, '-p', join(packageRoot, 'tsconfig.json'), ...args], {stdio: 'inherit'}).status ?? 1})
  if (status !== 0) process.exit(status)
}
