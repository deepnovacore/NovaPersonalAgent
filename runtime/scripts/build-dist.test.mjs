import {test} from 'node:test'
import assert from 'node:assert/strict'
import {existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {dirname, join} from 'node:path'
import {buildDist, distRootFromArgs, missingOutputs, pruneStaleOutputs} from './build-dist.mjs'

function fixture(files) {
  const root = mkdtempSync(join(tmpdir(), 'nova-build-dist-'))
  for (const file of files) {
    mkdirSync(dirname(join(root, file)), {recursive: true})
    writeFileSync(join(root, file), '')
  }
  return root
}

test('incremental build removes outputs of deleted sources so a stale compiled test cannot run', () => {
  const root = fixture([
    'src/live.ts', 'src/news/sources.json', 'test/kept.test.ts',
    'dist/src/live.js', 'dist/src/live.js.map', 'dist/src/live.d.ts', 'dist/src/live.d.ts.map',
    'dist/src/news/sources.json',
    'dist/src/gone/old.js', 'dist/src/gone/old.d.ts',
    'dist/test/kept.test.js', 'dist/test/deleted.test.js', 'dist/test/deleted.test.js.map',
    'dist/src/memory/voicemem-sdk/index.js', 'dist/.tsbuildinfo',
  ])
  try {
    assert.deepEqual(pruneStaleOutputs(root).map(file => file.split('\\').join('/')).sort(), [
      'src/gone/old.d.ts', 'src/gone/old.js', 'test/deleted.test.js', 'test/deleted.test.js.map',
    ])
    for (const kept of ['dist/src/live.js', 'dist/src/live.d.ts.map', 'dist/src/news/sources.json', 'dist/test/kept.test.js', 'dist/src/memory/voicemem-sdk/index.js', 'dist/.tsbuildinfo']) {
      assert.ok(existsSync(join(root, kept)), kept)
    }
    assert.equal(existsSync(join(root, 'dist/src/gone')), false, 'emptied directories are removed')
  } finally {
    rmSync(root, {recursive: true, force: true})
  }
})

test('a source without its compiled output is reported so the build can drop stale build info', () => {
  const root = fixture(['src/a.ts', 'src/types.d.ts', 'test/b.test.ts', 'dist/src/a.js'])
  try {
    assert.deepEqual(missingOutputs(root).map(file => file.split('\\').join('/')), ['test/b.test.ts'])
  } finally {
    rmSync(root, {recursive: true, force: true})
  }
})

test('a copied JSON output that went missing is reported from the build info', () => {
  const root = fixture(['src/a.ts', 'dist/src/a.js', 'src/news/sources.json', 'test/fixtures/data.json'])
  writeFileSync(join(root, 'dist/.tsbuildinfo'), JSON.stringify({fileNames: ['../src/a.ts', '../src/news/sources.json', '../../node_modules/x/package.json']}))
  try {
    assert.deepEqual(missingOutputs(root).map(file => file.split('\\').join('/')), ['src/news/sources.json'])
    mkdirSync(join(root, 'dist/src/news'), {recursive: true});writeFileSync(join(root, 'dist/src/news/sources.json'), '')
    assert.deepEqual(missingOutputs(root), [], 'fixtures tsc never copied are not expected')
  } finally {
    rmSync(root, {recursive: true, force: true})
  }
})

test('the dist root follows a passed --outDir and pruning still runs after a failed compile', () => {
  const root = fixture(['src/live.ts', 'out/src/live.js', 'out/src/gone.js', 'out/.tsbuildinfo'])
  try {
    assert.equal(distRootFromArgs(root, []), join(root, 'dist'))
    assert.equal(distRootFromArgs(root, ['--outDir', 'out'], root), join(root, 'out'))
    assert.equal(distRootFromArgs(root, ['--outDir=out'], root), join(root, 'out'))
    let compiled = 0
    const status = buildDist({packageRoot: root, args: ['--outDir', join(root, 'out')], compile: () => { compiled++; return 2 }, log: () => {}})
    assert.equal(status, 2)
    assert.equal(compiled, 1)
    assert.equal(existsSync(join(root, 'out/src/gone.js')), false)
    assert.equal(existsSync(join(root, 'out/src/live.js')), true)
    assert.equal(existsSync(join(root, 'out/.tsbuildinfo')), true, 'complete outputs keep their build info')
  } finally {
    rmSync(root, {recursive: true, force: true})
  }
})
