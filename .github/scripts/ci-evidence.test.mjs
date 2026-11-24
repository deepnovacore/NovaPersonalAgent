import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import test from 'node:test'
import {artifactName, codeKey, decide, isDocumentation, parseListing} from './ci-evidence.mjs'

const repository = 'deepnovacore/NovaPersonalAgent', repositoryId = 1
const file = (path, sha = 'a', mode = '100644') => ({mode, type: 'blob', sha: sha.repeat(40), path})
const tree = [file('docs/a.md'), file('src/a.ts')]
const key = codeKey(tree)
const source = {id: 7, repository_id: 1, head_repository_id: 1}
const artifact = overrides => ({name: artifactName(key), expired: false, workflow_run: source, ...overrides})
const run = overrides => ({id: 7, html_url: 'https://example/7', path: '.github/workflows/ci.yml', status: 'completed', conclusion: 'success', head_sha: 'c7', head_repository: {id: 1}, ...overrides})
const listed = {truncated: false, tree: [{path: 'src', mode: '040000', type: 'tree', sha: 'd'.repeat(40)}, file('src/a.ts'), file('docs/a.md', 'b')]}
const api = (artifacts, runs = {7: run()}, trees = {c7: listed}) => async path => {
  if (path.includes('/actions/artifacts?')) return {artifacts}
  const found = path.includes('/git/trees/') ? trees[path.split('/').at(-1).replace('?recursive=1', '')] : runs[path.split('/').at(-1)]
  if (!found) throw new Error('HTTP 404')
  return found
}
const full = async options => (await decide({repository, repositoryId, key, get: api([artifact()]), ...options})).full

test('only Markdown in docs/ and root READMEs counts as documentation', () => {
  for (const path of ['docs/en/a.md', 'docs/releases/v1.0.2.md', 'README.md', 'README.zh-CN.md']) assert.ok(isDocumentation(path), path)
  for (const path of ['cli/README.md', 'server-cli/README.md', 'relay/README.md', 'AGENTS.md', 'SECURITY.md', 'docs/assets/a.png',
    'docs/zh-CN/deployment/mac-local-voice-preset.json', 'clients/flutter/docs/a.md', 'docs.md']) assert.ok(!isDocumentation(path), path)
})

test('the key follows code, not documentation or order', () => {
  assert.equal(codeKey([file('src/a.ts'), file('docs/a.md', 'c')]), key)
  assert.notEqual(codeKey([...tree, file('docs/AUX.md')]), key)
  assert.notEqual(codeKey([file('src/a.ts')]), key)
  assert.notEqual(codeKey([file('src/a.ts'), file('docs/a.md', 'a', '120000')]), key)
  assert.notEqual(codeKey([file('src/a.ts', 'b')]), key)
  assert.notEqual(codeKey([file('src/b.ts')]), key)
  assert.notEqual(codeKey([file('src/a.ts', 'a', '100755')]), key)
  assert.notEqual(codeKey([...tree, file('.github/workflows/ci.yml')]), key)
  assert.throws(() => codeKey([]))
})

test('git listings parse faithfully or not at all', () => {
  const record = path => Buffer.concat([Buffer.from(`100644 blob ${'a'.repeat(40)}\t`), path, Buffer.from([0])])
  assert.deepEqual(parseListing(Buffer.concat([record(Buffer.from('docs/a.md')), record(Buffer.from('src/中 文\n.ts'))])), [file('docs/a.md'), file('src/中 文\n.ts')])
  assert.throws(() => parseListing(record(Buffer.from([0xff]))))
  assert.throws(() => parseListing(Buffer.from('garbage\0')))
})

test('a finished, successful CI run of this repository is proof', async () => {
  assert.equal(await full(), 'false')
  assert.equal(await full({force: true}), 'true')
})

test('anything short of proof runs everything', async () => {
  for (const change of [{expired: true}, {expired: undefined}, {name: artifactName('0')}, {workflow_run: null}, {workflow_run: {id: 7}},
    {workflow_run: {...source, head_repository_id: 2}}, {workflow_run: {...source, repository_id: 2}}]) {
    assert.equal(await full({get: api([artifact(change)])}), 'true', JSON.stringify(change))
  }
  for (const change of [{conclusion: 'failure'}, {conclusion: 'cancelled'}, {status: 'in_progress', conclusion: null}, {path: '.github/workflows/ios.yml'},
    {path: '.github/workflows/ci.yml@helper.yml'}, {head_repository: {id: 2}}, {head_repository: null}, {head_sha: 'other'}]) {
    assert.equal(await full({get: api([artifact()], {7: run(change)})}), 'true', JSON.stringify(change))
  }
  // The run must have tested this very code (and this very ci.yml), whatever its artifact claims.
  for (const change of [{tree: [file('src/a.ts'), file('.github/workflows/ci.yml')]}, {tree: []}, {truncated: true}, {truncated: undefined}]) {
    assert.equal(await full({get: api([artifact()], {7: run()}, {c7: {...listed, ...change}})}), 'true', JSON.stringify(change))
  }
  assert.equal(await full({get: api([])}), 'true')
  assert.equal(await full({get: api([artifact()], {})}), 'true')
  assert.equal(await full({get: async () => ({})}), 'true')
  assert.equal(await full({get: async () => { throw new Error('HTTP 500') }}), 'true')
  assert.equal(await full({repositoryId: NaN}), 'true')
})

test('a failed run does not hide a later successful one', async () => {
  const artifacts = [artifact(), artifact({workflow_run: {...source, id: 8}})]
  assert.equal(await full({get: api(artifacts, {7: run({conclusion: 'failure'}), 8: run({id: 8})})}), 'false')
})

const workflow = async name => (await readFile(new URL(`../workflows/${name}`, import.meta.url), 'utf8')).replaceAll('\r\n', '\n')
const job = (text, name) => {
  const start = text.indexOf(`\n  ${name}:\n`)
  assert.ok(start >= 0, name)
  const rest = text.slice(start + 1)
  const end = rest.slice(1).search(/\n {2}[a-z][a-z-]*:\n/u)
  return end < 0 ? rest : rest.slice(0, end + 2)
}

test('CI proves code on exactly the images and commands the release candidate would repeat', async () => {
  const electron = job(await workflow('ci.yml'), 'electron')
  const candidate = job(await workflow('release-candidate.yml'), 'platform-candidate')
  const images = JSON.parse(candidate.match(/fromJSON\('(\{"darwin-arm64":"[^']+\})'\)\[matrix\.target\] \}\}\n    steps/u)[1])
  assert.deepEqual(electron.match(/os: \[([^\]]+)\]/u)[1].split(', ').toSorted(), Object.values(images).toSorted())
  const skippable = [...candidate.matchAll(/- run: (npm run [^\n]+)\n {8}if: ([^\n]+)/gu)].filter(match => match[2].includes('steps.evidence.outputs.full'))
  assert.deepEqual(skippable.map(match => match[1]).toSorted(), ['npm run check', 'npm run test:cli', 'npm run test:desktop',
    'npm run test:runtime', 'npm run test:runtime:win:platform', 'npm run test:server-cli'])
  const ciSteps = electron.split('\n      - ')
  for (const [, command, condition] of skippable) {
    const step = ciSteps.find(value => value.startsWith(`run: ${command}\n`) || value === `run: ${command}` || value.includes(`\n          ${command} 2>&1`))
    assert.ok(step, command)
    // CI runs the command on every platform on which the candidate would.
    assert.equal(step.match(/\n        if: (.+)/u)?.[1], condition.match(/runner\.os [!=]= '\w+'/u)?.[0], command)
  }
  // Packaging, installation, launch, checksum and upload steps all exist and never depend on earlier evidence.
  const steps = candidate.slice(candidate.indexOf('\n    steps:\n')).split('\n      - ').slice(1)
  const independent = steps.filter(step => !step.includes('steps.evidence'))
  for (const title of ['Build unsigned candidate bytes', 'Verify installed application and backend', 'Archive macOS application with native tools',
    'Archive Windows application with native tools', 'Verify Windows installer', 'Archive Linux desktop and headless packages', 'Write CLI download checksums',
    'Verify npm CLI installation and candidate launch']) assert.equal(independent.filter(step => step.startsWith(`name: ${title}\n`)).length, 1, title)
  assert.ok(independent.some(step => step.startsWith('uses: actions/upload-artifact@v4') && step.includes('name: candidate-${{ matrix.target }}') && !step.includes('if:')))
  assert.equal(steps.length - independent.length, 7)
  const docs = steps.find(step => step.startsWith('name: Documentation contracts\n'))
  assert.match(docs, /\n        if: steps\.evidence\.outputs\.full == 'false' && \(runner\.os == 'Linux' \|\| inputs\.candidate_scope == 'windows'\)\n        shell: bash\n/u)
  // A failed lookup leaves no output, which runs the suites.
  assert.match(steps.find(step => step.includes('ci-evidence.mjs')), /\n        continue-on-error: true\n/u)
})

test('evidence is recorded only after every CI job really ran', async () => {
  const ci = await workflow('ci.yml')
  const names = [...ci.slice(ci.indexOf('\njobs:\n')).matchAll(/\n {2}([a-z][a-z-]*):\n/gu)].map(match => match[1])
  const evidence = job(ci, 'evidence')
  const needs = evidence.match(/needs: \[([^\]]+)\]/u)[1].split(', ')
  assert.deepEqual(needs.toSorted(), names.filter(name => !['evidence', 'package', 'docs-contract'].includes(name)).toSorted())
  // No status function: GitHub then also requires every needed job to have succeeded, not been skipped.
  assert.match(evidence, /\n    if: needs\.plan\.outputs\.full == 'true'\n/u)
  for (const name of ['space-stack', 'flutter-space', 'android-jvm', 'electron']) {
    const text = job(ci, name)
    assert.match(text, /\n    needs: \[plan\]\n/u, name)
    assert.match(text, /\n    if: \$\{\{ !cancelled\(\) && needs\.plan\.outputs\.full != 'false' \}\}\n/u, name)
  }
  // Tags always test in full, so packaging is never skipped with the tests it needs.
  assert.match(job(ci, 'plan'), /FORCE_FULL: \$\{\{ startsWith\(github\.ref, 'refs\/tags\/'\) \}\}/u)
  assert.match(job(ci, 'package'), /\n    if: startsWith\(github\.ref, 'refs\/tags\/v'\)\n[^]*\n    needs: \[electron\]\n/u)
  assert.match(job(ci, 'docs-contract'), /\n    if: needs\.plan\.outputs\.full == 'false'\n/u)
})
