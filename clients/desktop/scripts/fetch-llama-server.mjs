#!/usr/bin/env node
// Fetches the pinned llama.cpp macOS arm64 build into build/llama.cpp (or --output <dir>), verifying its
// sha256 before unpacking. Only llama-server and the dylibs it links (followed through @rpath) are kept,
// copied as regular files: the packaged app signs every one and forbids symbolic links.
import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {chmodSync, copyFileSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, writeFileSync} from 'node:fs'
import {dirname, join, resolve} from 'node:path'
import {fileURLToPath} from 'node:url'
import {LLAMA_CPP_RELEASE} from '../src/main/local-models/llama-server.mjs'

const packageRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const outputFlag = process.argv.indexOf('--output')
const output = resolve(outputFlag > 0 ? process.argv[outputFlag + 1] : resolve(packageRoot, 'build', 'llama.cpp'))

if (process.platform !== 'darwin' || process.arch !== 'arm64') {
  console.log('llama.cpp fetch skipped: only Apple silicon macOS is supported in this release')
  process.exit(0)
}
const marker = resolve(output, '.release')
if (existsSync(resolve(output, 'llama-server')) && existsSync(marker) && readFileSync(marker, 'utf8') === LLAMA_CPP_RELEASE.sha256) {
  console.log(`llama.cpp ${LLAMA_CPP_RELEASE.tag} already present at ${output}`)
  process.exit(0)
}
// Only an empty directory or an earlier install by this script (it carries the marker) may be replaced.
if (existsSync(output) && !existsSync(marker) && readdirSync(output).length > 0) {
  console.error(`refusing to replace ${output}: it is not empty and was not created by this script`)
  process.exit(1)
}

const url = `https://github.com/ggml-org/llama.cpp/releases/download/${LLAMA_CPP_RELEASE.tag}/${LLAMA_CPP_RELEASE.asset}`
const response = await fetch(url, {redirect: 'follow', signal: AbortSignal.timeout(300_000)})
if (!response.ok) throw new Error(`llama.cpp download failed: HTTP ${response.status}`)
const bytes = Buffer.from(await response.arrayBuffer())
const digest = createHash('sha256').update(bytes).digest('hex')
if (bytes.length !== LLAMA_CPP_RELEASE.bytes || digest !== LLAMA_CPP_RELEASE.sha256) {
  throw new Error(`llama.cpp archive digest mismatch: ${digest}`)
}

// Staged next to the output so the final rename stays on one filesystem.
mkdirSync(dirname(output), {recursive: true})
const work = mkdtempSync(join(dirname(output), '.llama-cpp-'))
try {
  const archive = join(work, 'llama.tar.gz')
  writeFileSync(archive, bytes)
  const unpacked = join(work, 'unpacked')
  mkdirSync(unpacked)
  const untar = spawnSync('tar', ['-xzf', archive, '-C', unpacked], {stdio: 'inherit'})
  if (untar.status !== 0) throw new Error('llama.cpp archive could not be unpacked')
  const find = directory => {
    for (const name of readdirSync(directory)) {
      const path = join(directory, name), entry = lstatSync(path)
      if (name === 'llama-server' && entry.isFile()) return directory
      if (entry.isDirectory()) { const found = find(path); if (found) return found }
    }
    return null
  }
  // Dependencies are compared by real path, so an output under a symbolic link (macOS /tmp) must be resolved too.
  const binaries = find(realpathSync(unpacked))
  if (!binaries) throw new Error('llama-server is missing from the release archive')
  const selected = join(work, 'selected')
  mkdirSync(selected)
  const pending = ['llama-server'], copied = new Set()
  while (pending.length > 0) {
    const name = pending.pop()
    if (copied.has(name)) continue
    const source = realpathSync(resolve(binaries, name))
    if (!source.startsWith(binaries + '/')) throw new Error(`llama.cpp dependency outside the archive: ${name}`)
    copyFileSync(source, resolve(selected, name))
    copied.add(name)
    const links = spawnSync('otool', ['-L', source], {encoding: 'utf8'})
    if (links.status !== 0) throw new Error(`otool failed for ${name}`)
    for (const match of links.stdout.matchAll(/^\s+@rpath\/([^\s/]+\.dylib)\s/gmu)) pending.push(match[1])
  }
  if (existsSync(resolve(binaries, 'LICENSE'))) copyFileSync(resolve(binaries, 'LICENSE'), resolve(selected, 'LICENSE'))
  chmodSync(resolve(selected, 'llama-server'), 0o755)
  writeFileSync(resolve(selected, '.release'), LLAMA_CPP_RELEASE.sha256)
  rmSync(output, {recursive: true, force: true})
  renameSync(selected, output)
  console.log(`kept ${[...copied].sort().join(', ')}`)
  console.log(`llama.cpp ${LLAMA_CPP_RELEASE.tag} installed at ${output}`)
} finally {
  rmSync(work, {recursive: true, force: true})
}
