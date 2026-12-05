import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtempSync, mkdirSync, readFileSync, realpathSync, rmSync, existsSync, writeFileSync} from 'node:fs'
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
    const seeded = node([stub, data, dist], {HOME: home, USERPROFILE: home}); assert.equal(seeded.status, 0, seeded.stderr)
    const run = (label, extra = [], env = {}) => node([script, '--data-root', data, '--out', out, '--label', label, '--dist', dist, '--test-models', stub, '--timezone', 'UTC', ...extra], {HOME: home, USERPROFILE: home, ...env})

    // Guards: the default data root, an --out inside the repository, and a missing label are refused before any work.
    const realRoot = node([script, '--data-root', join(home, '.nova-personal-agent'), '--out', out, '--label', 'x', '--dist', dist, '--test-models', stub], {HOME: home, USERPROFILE: home})
    assert.equal(realRoot.status, 2); assert.match(realRoot.stderr, /real data root/)
    const inRepo = run('x', ['--out', join(import.meta.dirname, 'never-written')])
    assert.equal(inRepo.status, 2); assert.match(inRepo.stderr, /outside the repository/); assert.equal(existsSync(join(import.meta.dirname, 'never-written')), false)
    assert.equal(node([script, '--data-root', data, '--out', out, '--dist', dist], {HOME: home, USERPROFILE: home}).status, 2)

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

    // This build: companion fields and grounding counters on the timeline, append + one compaction on the profile.
    assert.equal(report.timeline.companion.opening, true); assert.equal(typeof report.timeline.opening, 'string')
    assert.equal(report.timeline.companion.cards_with_question, 1); assert.equal(report.timeline.companion.cards_with_closing, 0)
    for (const key of ['quotes_dropped', 'date_claims_dropped', 'reconcile_degraded', 'cards_retired', 'failed_batches']) assert.equal(typeof report.timeline.grounding[key], 'number', key)
    const p = report.profile
    assert.equal(p.interface, 'append-compact')
    assert.ok(p.batches.length >= 1 && p.batches.every(row => row.calls === 1 && row.append), 'one observe call per batch, each followed by an append')
    assert.ok(p.batches[0].append.appended >= 3, 'the first batch appends work, interest and keyword')
    for (const row of p.batches.slice(1)) assert.equal(row.append.appended, 0, 'later batches repeat existing names and append nothing')
    assert.equal(p.calls.final, 1); assert.equal(p.compaction.calls, 1)
    assert.equal(p.compaction.entries_before, p.appended.entries); assert.equal(p.compaction.entries_after, p.counts.work + p.counts.interests + p.counts.keywords)
    for (const item of [...p.draft.work, ...p.draft.interests, ...p.draft.keywords]) { assert.match(item.id, /^[wik]_[0-9a-f]{12}/u); assert.ok(item.added_at) }
    assert.ok(p.draft.about && p.draft.interests[0].label)

    const compared = node([script, '--compare', join(out, 'baseline'), join(out, 'after'), '--out', out], {HOME: home, USERPROFILE: home})
    assert.equal(compared.status, 0, compared.stderr); assert.match(compared.stdout, /timeline cards: 1 -> 1/)
    const comparison = JSON.parse(readFileSync(join(out, 'compare-baseline-vs-after.json'), 'utf8'))
    assert.equal(comparison.timeline.cards.delta, 0); assert.deepEqual(comparison.profile.interface, ['append-compact', 'append-compact'])

    // A baseline whose timeline failed with no cards (and an older report shape) still compares.
    const failed = {...report, label: 'failed', timeline: {status: 'failed', error: null, failure: {code: 'synthetic_failure'}, card_count: 0, cards: [], diagnostics: null, drops: null},
      profile: {...report.profile, interface: undefined, calls: undefined, appended: undefined}}
    mkdirSync(join(out, 'failed'), {mode: 0o700}); writeFileSync(join(out, 'failed', 'report.json'), JSON.stringify(failed))
    const fromFailed = node([script, '--compare', join(out, 'failed'), join(out, 'after'), '--out', out], {HOME: home, USERPROFILE: home})
    assert.equal(fromFailed.status, 0, fromFailed.stderr); assert.match(fromFailed.stdout, /timeline cards: 0 -> 1; status failed -> completed; failure synthetic_failure -> -/)
  } finally { rmSync(root, {recursive: true, force: true}) }
})

// Optional: the same script against a build from before the append/compaction change (legacy interfaces).
const legacyDist = process.env.NOVA_TP_LIVE_LEGACY_DIST
test('the script still runs against a legacy build and compares it with this one', {skip: legacyDist ? false : 'set NOVA_TP_LIVE_LEGACY_DIST to a pre-change runtime/dist'}, () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'nova-tp-live-legacy-')))
  try {
    const home = join(root, 'home'), data = join(root, 'data'), out = join(root, 'out')
    mkdirSync(home, {mode: 0o700}); mkdirSync(data, {mode: 0o700})
    assert.equal(node([stub, data, resolve(legacyDist)], {HOME: home, USERPROFILE: home}).status, 0)
    for (const [label, build] of [['legacy', resolve(legacyDist)], ['current', dist]]) {
      const result = node([script, '--data-root', data, '--out', out, '--label', label, '--dist', build, '--test-models', stub, '--timezone', 'UTC'], {HOME: home, USERPROFILE: home})
      assert.equal(result.status, 0, result.stderr)
    }
    const legacy = JSON.parse(readFileSync(join(out, 'legacy', 'report.json'), 'utf8'))
    assert.equal(legacy.profile.interface, 'legacy-generate'); assert.equal(legacy.profile.status, 'completed'); assert.equal(legacy.timeline.companion.opening, false)
    assert.equal(legacy.timeline.grounding.quotes_dropped, null)
    const compared = node([script, '--compare', join(out, 'legacy'), join(out, 'current'), '--out', out], {HOME: home, USERPROFILE: home})
    assert.equal(compared.status, 0, compared.stderr); assert.match(compared.stdout, /interface legacy-generate -> append-compact/)
  } finally { rmSync(root, {recursive: true, force: true}) }
})

test('without model credentials the run is blocked with a structured report and no model call', () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'nova-tp-live-blocked-')))
  try {
    const home = join(root, 'home'), data = join(root, 'data'), out = join(root, 'out')
    mkdirSync(home, {mode: 0o700}); mkdirSync(data, {mode: 0o700})
    assert.equal(node([stub, data, dist], {HOME: home, USERPROFILE: home}).status, 0)
    const result = node([script, '--data-root', data, '--out', out, '--label', 'blocked', '--dist', dist], {HOME: home, USERPROFILE: home})
    assert.equal(result.status, 2, result.stderr)
    const report = JSON.parse(readFileSync(join(out, 'blocked', 'report.json'), 'utf8'))
    assert.equal(report.status, 'blocked'); assert.match(report.failure, /^missing_/); assert.deepEqual(report.model.calls, [])
  } finally { rmSync(root, {recursive: true, force: true}) }
})
