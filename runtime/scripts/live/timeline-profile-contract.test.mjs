import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtempSync, mkdirSync, readFileSync, realpathSync, rmSync, existsSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {spawnSync} from 'node:child_process'

// Synthetic only: a stub model and a fictional ledger in a temporary directory. Never a real data root or model.
const script = join(import.meta.dirname, 'timeline-profile.mjs'), stub = join(import.meta.dirname, 'timeline-profile-stub.mjs')
const dist = resolve(process.env.NOVA_TP_LIVE_DIST ?? join(import.meta.dirname, '../../dist'))
const node = (args, env = {}) => spawnSync(process.execPath, ['--no-warnings', ...args], {encoding: 'utf8', timeout: 120000, env: {PATH: process.env.PATH, ...env}})

test('timeline/profile live script refuses unsafe locations and runs end to end on synthetic data', () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'nova-tp-live-contract-')))
  try {
    const home = join(root, 'home'), data = join(root, 'data'), out = join(root, 'out')
    mkdirSync(join(home, '.nova-personal-agent'), {recursive: true, mode: 0o700}); mkdirSync(data, {mode: 0o700})
    const seeded = node([stub, data, dist], {HOME: home}); assert.equal(seeded.status, 0, seeded.stderr)
    const run = (label, extra = [], env = {}) => node([script, '--data-root', data, '--out', out, '--label', label, '--dist', dist, '--test-models', stub, '--timezone', 'UTC', ...extra], {HOME: home, ...env})

    // Guards: the default data root, an --out inside the repository, and a missing label are refused before any work.
    const realRoot = node([script, '--data-root', join(home, '.nova-personal-agent'), '--out', out, '--label', 'x', '--dist', dist, '--test-models', stub], {HOME: home})
    assert.equal(realRoot.status, 2); assert.match(realRoot.stderr, /real data root/)
    const inRepo = run('x', ['--out', join(import.meta.dirname, 'never-written')])
    assert.equal(inRepo.status, 2); assert.match(inRepo.stderr, /outside the repository/); assert.equal(existsSync(join(import.meta.dirname, 'never-written')), false)
    assert.equal(node([script, '--data-root', data, '--out', out, '--dist', dist], {HOME: home}).status, 2)

    for (const label of ['baseline', 'after']) { const result = run(label); assert.equal(result.status, 0, result.stderr) }
    const report = JSON.parse(readFileSync(join(out, 'baseline', 'report.json'), 'utf8'))
    assert.equal(report.status, 'completed'); assert.equal(report.private_data, true); assert.equal(report.config.gateway, 'test-stub')
    assert.deepEqual(report.inputs.raw_evidence.this_user, {im: 3, mail: 1})
    assert.equal(report.inputs.timeline.by_kind.im, 3); assert.equal(report.inputs.timeline.by_kind.mail, 1)
    assert.equal(report.timeline.status, 'completed'); assert.equal(report.timeline.card_count, 1)
    assert.ok(report.timeline.cards[0].anchor_basis && report.timeline.cards[0].facts_count === 1)
    assert.ok(report.timeline.drops && 'host_dropped' in report.timeline.drops)
    assert.equal(report.profile.status, 'completed'); assert.equal(report.profile.path, 'direct-writer'); assert.ok(report.profile.counts.work >= 1)
    assert.ok(Object.keys(report.model.by_stage).some(key => key.includes('timeline/compose')))
    assert.ok(report.model.totals.calls > 0 && report.model.totals.input_tokens > 0 && report.model.totals.calls_without_token_usage === 0)
    assert.ok(readFileSync(join(out, 'baseline', 'report.md'), 'utf8').includes('PRIVATE'))

    const compared = node([script, '--compare', join(out, 'baseline'), join(out, 'after'), '--out', out], {HOME: home})
    assert.equal(compared.status, 0, compared.stderr); assert.match(compared.stdout, /timeline cards: 1 -> 1/)
    assert.equal(JSON.parse(readFileSync(join(out, 'compare-baseline-vs-after.json'), 'utf8')).timeline.cards.delta, 0)
  } finally { rmSync(root, {recursive: true, force: true}) }
})

test('without model credentials the run is blocked with a structured report and no model call', () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'nova-tp-live-blocked-')))
  try {
    const home = join(root, 'home'), data = join(root, 'data'), out = join(root, 'out')
    mkdirSync(home, {mode: 0o700}); mkdirSync(data, {mode: 0o700})
    assert.equal(node([stub, data, dist], {HOME: home}).status, 0)
    const result = node([script, '--data-root', data, '--out', out, '--label', 'blocked', '--dist', dist], {HOME: home})
    assert.equal(result.status, 2, result.stderr)
    const report = JSON.parse(readFileSync(join(out, 'blocked', 'report.json'), 'utf8'))
    assert.equal(report.status, 'blocked'); assert.match(report.failure, /^missing_/); assert.deepEqual(report.model.calls, [])
  } finally { rmSync(root, {recursive: true, force: true}) }
})
