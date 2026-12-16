import assert from 'node:assert/strict'
import {chmod, cp, mkdir, mkdtemp, readFile, readdir, realpath, rm, stat, writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {basename, resolve, join} from 'node:path'
import {spawnSync} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {buildProjectNativeAddon} from '../clients/desktop/scripts/build-project-native.mjs'
import {buildCodexSandboxProbe} from '../clients/desktop/scripts/build-codex-sandbox-probe.mjs'
import {stageEndpointingProbeAssets} from '../clients/desktop/scripts/stage-endpointing-probe-assets.mjs'
import {generateSourceHostResourceManifest} from '../clients/desktop/scripts/native-resource-contract.mjs'
import {buildMacosHelpers} from '../clients/desktop/scripts/build-macos-helpers.mjs'

// Ship private workspace code as a standard npm bundled dependency. A file:
// dependency inside an outer tarball is resolved before that tarball is unpacked.
export async function bundleServerRelay({root, stage, dependencies}) {
  const relay = JSON.parse(await readFile(join(root, 'relay/package.json'), 'utf8'))
  assert.equal(relay.name, '@nova-personal-agent/relay')
  assert.equal(dependencies[relay.name], relay.version, 'server relay dependency version mismatch')
  for (const [name, version] of Object.entries(relay.dependencies)) {
    assert.equal(dependencies[name], version, `server relay dependency mismatch: ${name}`)
  }
  const destination = join(stage, 'node_modules', relay.name)
  await mkdir(destination, {recursive: true})
  // npm treats a bundled package's dependencies as bundled too and leaves them as
  // empty directories; the asserted top-level copies resolve from here instead.
  const {name, version, type, exports, engines, license} = relay
  await writeFile(join(destination, 'package.json'), JSON.stringify({name, version, type, exports, engines, license}) + '\n')
  await cp(join(root, 'relay/dist/src'), join(destination, 'dist/src'), {
    recursive: true,
    filter: async source => (await stat(source)).isDirectory() || source.endsWith('.js'),
  })
  return [relay.name]
}

/** The native targets one server package can carry; the CLI picks `resources/<target>` by platform and arch. */
export const SERVER_TARGETS = {'linux-x64': 'linux-x64-gnu', 'darwin-arm64': 'darwin-arm64'}

export function hostServerTarget(platform = process.platform, arch = process.arch) {
  const target = SERVER_TARGETS[`${platform}-${arch}`]
  if (target === undefined) throw new Error('The server package supports Linux x64 and macOS arm64')
  return target
}

const TARGET_FILES = {
  'linux-x64-gnu': [],
  'darwin-arm64': ['native/macos_gui', 'native/macos_calendar', 'native/macos_mail'],
}
const SHARED_FILES = ['native-resources-v1.json', 'native/project-native/nova_project_native.node', 'native/codex-sandbox-probe',
  ...['MANIFEST.json', 'LICENSE.silero-vad.txt', 'speech-16k-s16le.pcm', 'silence-16k-s16le.pcm'].map(name => `endpointing/volcengine-v1/${name}`)]
const EXECUTABLES = new Set(['native/codex-sandbox-probe', 'native/macos_gui', 'native/macos_calendar', 'native/macos_mail'])

/** Build this host's native resources into `<output>/<target>/`; release builds stage each target on its own runner. */
export async function stageServerNative({root = resolve(import.meta.dirname, '..'), output}) {
  const targetId = hostServerTarget()
  const resourcesRoot = resolve(output, targetId)
  await rm(resourcesRoot, {recursive: true, force: true})
  const packageRoot = join(root, 'clients/desktop')
  const nativeOptions = {packageRoot, outputRoot: resourcesRoot, platform: process.platform, arch: process.arch}
  await buildProjectNativeAddon(nativeOptions)
  await buildCodexSandboxProbe(nativeOptions)
  if (process.platform === 'darwin') {
    await buildMacosHelpers({packageRoot, outputRoot: resourcesRoot, cacheRoot: join(resolve(output), '.swift-cache')})
  }
  await stageEndpointingProbeAssets({repositoryRoot: root, outputRoot: resourcesRoot})
  const nativeManifest = await generateSourceHostResourceManifest({resourcesRoot, targetId})
  // The server loads the project addon through Node-API, not Electron's ABI.
  const resources = nativeManifest.resources.map(record => record.logical_id === 'project_native_addon'
    ? {...record, electron_abi: null, node_api_version: 10} : record)
  await writeFile(join(resourcesRoot, 'native-resources-v1.json'), JSON.stringify({...nativeManifest, resources}) + '\n')
  return resourcesRoot
}

// Keep one runtime dependency authority; npm resolves native addons for the host.
// `natives` are directories from stageServerNative, one per target; without them only this host's is staged.
export async function packServer({root = resolve(import.meta.dirname, '..'), destination, natives}) {
  const output = resolve(destination ?? join(root, 'server-cli/dist'))
  await mkdir(output, {recursive: true})
  // The resolved temp path: through macOS's /var -> /private/var link, npm 11 leaves the bundled relay out.
  const temp = await realpath(tmpdir())
  const stage = await mkdtemp(join(temp, 'nova-server-package-'))
  const scratch = await mkdtemp(join(temp, 'nova-server-native-'))
  try {
    const staged = natives?.length ? natives.map(path => resolve(path)) : [await stageServerNative({root, output: scratch})]
    const targets = staged.map(path => basename(path))
    assert.ok(targets.every(target => Object.hasOwn(TARGET_FILES, target)) && new Set(targets).size === targets.length,
      `server native targets: ${targets.join(', ')}`)
    const runtime = JSON.parse(await readFile(join(root, 'runtime/package.json'), 'utf8'))
    const cli = JSON.parse(await readFile(join(root, 'cli/package.json'), 'utf8'))
    const platforms = Object.keys(SERVER_TARGETS).filter(key => targets.includes(SERVER_TARGETS[key])).map(key => key.split('-'))
    const manifest = {
      name: 'nova-personal-agent-server', version: cli.version,
      description: 'Headless NearSide service and terminal Space management.',
      type: 'module', bin: {'nearside-server': 'bin/nearside-server.mjs'},
      engines: {node: '>=22.14.0'}, os: [...new Set(platforms.map(([os]) => os))], cpu: [...new Set(platforms.map(([, cpu]) => cpu))],
      files: ['bin/', 'src/', 'runtime/dist/src/', 'runtime/dist/eval/', 'runtime/scripts/pair-device.mjs', 'runtime/scripts/space-device.mjs', 'resources/', 'README.md', 'LICENSE'],
      dependencies: runtime.dependencies, bundleDependencies: await bundleServerRelay({root, stage, dependencies: runtime.dependencies}), license: cli.license,
      repository: cli.repository, homepage: cli.homepage, publishConfig: cli.publishConfig,
    }
    await writeFile(join(stage, 'package.json'), JSON.stringify(manifest, null, 2) + '\n')
    for (const path of ['bin', 'src', 'README.md']) await cp(join(root, 'server-cli', path), join(stage, path), {recursive: true})
    await cp(join(root, 'LICENSE'), join(stage, 'LICENSE'))
    for (const path of ['dist/src', 'dist/eval', 'scripts/pair-device.mjs', 'scripts/space-device.mjs']) {
      await mkdir(resolve(stage, 'runtime', path, '..'), {recursive: true})
      await cp(join(root, 'runtime', path), join(stage, 'runtime', path), {recursive: true, filter: source => !source.endsWith('.map') && !source.endsWith('.d.ts')})
    }
    const expected = new Set()
    const executables = new Set(['bin/nearside-server.mjs'])
    for (const [index, target] of targets.entries()) {
      for (const file of [...SHARED_FILES, ...TARGET_FILES[target]]) {
        const path = `resources/${target}/${file}`
        await mkdir(resolve(stage, path, '..'), {recursive: true})
        await cp(join(staged[index], file), join(stage, path))
        expected.add(path)
        if (EXECUTABLES.has(file)) executables.add(path)
      }
    }
    for (const name of ['', ...await readdir(stage, {recursive: true})]) {
      const path = join(stage, name)
      await chmod(path, (await stat(path)).isDirectory() || executables.has(name) ? 0o755 : 0o644)
    }
    const result = spawnSync(process.platform === 'win32' ? 'npm.cmd' : 'npm', ['pack', stage, '--ignore-scripts', '--pack-destination', output, '--json'], {encoding: 'utf8'})
    if (result.status !== 0) throw new Error(result.stderr || 'server npm pack failed')
    const [{filename, files}] = JSON.parse(result.stdout)
    const allowed = new Set(['package.json', 'README.md', 'LICENSE', 'bin/nearside-server.mjs', ...['command', 'home', 'i18n', 'service', 'doctor', 'onboard'].map(name => `src/${name}.mjs`),
      'runtime/scripts/pair-device.mjs', 'runtime/scripts/space-device.mjs', 'runtime/dist/src/news/sources.json', ...expected,
      ...['LICENSE', 'NOTICE.md', 'PATCH-NOTICE.md'].map(name => `runtime/dist/src/memory/voicemem-sdk/${name}`),
      'node_modules/@nova-personal-agent/relay/package.json'])
    for (const {path, mode} of files) {
      assert.ok(!path.split('/').includes('..') && (allowed.has(path) || (/^runtime\/dist\/(src|eval)\/.+\.js$/u.test(path) || /^node_modules\/@nova-personal-agent\/relay\/dist\/src\/.+\.js$/u.test(path))), `unexpected server package file: ${path}`)
      assert.equal(mode & 0o777, executables.has(path) ? 0o755 : 0o644, `server package mode: ${path}`)
    }
    for (const path of expected) assert.ok(files.some(file => file.path === path), `server package missing: ${path}`)
    // npm leaves this bundled workspace package out when the stage sits behind a symlink.
    assert.ok(files.some(file => file.path === 'node_modules/@nova-personal-agent/relay/dist/src/server.js'), 'server package lost the bundled relay; stage it on a path without symlinks')
    return join(output, filename)
  } finally {
    await rm(stage, {recursive: true, force: true})
    await rm(scratch, {recursive: true, force: true})
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === resolve(process.argv[1])) {
  // pack-server.mjs --stage-native OUTPUT        (once per target, on that target)
  // pack-server.mjs DESTINATION [--native DIR]... (DIR = OUTPUT/<target> from the step above)
  const [first, ...rest] = process.argv.slice(2)
  if (first === '--stage-native') console.log(await stageServerNative({output: rest[0]}))
  else {
    const natives = []
    for (let index = 0; index < rest.length; index += 2) {
      if (rest[index] !== '--native' || !rest[index + 1]) throw new Error('Usage: pack-server.mjs DESTINATION [--native DIR]...')
      natives.push(rest[index + 1])
    }
    console.log(await packServer({destination: first, natives}))
  }
}
