import assert from 'node:assert/strict'
import {test} from 'node:test'
import {existsSync, mkdtempSync, mkdirSync, readFileSync, realpathSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {spawnSync} from 'node:child_process'
import {DatabaseSync} from 'node:sqlite'
import {assertReadOnlyFeishu} from './timeline-profile-common.mjs'
import {SYNC_SYNTHETIC} from './timeline-profile-sync-stub.mjs'

// Synthetic only: a fictional lark-cli, a Mail reader without permission and a temporary copy. No network, no real data.
const script = join(import.meta.dirname, 'timeline-profile-sync.mjs'), stub = join(import.meta.dirname, 'timeline-profile-sync-stub.mjs')
const timeline = join(import.meta.dirname, 'timeline-profile.mjs'), models = join(import.meta.dirname, 'timeline-profile-stub.mjs')
const dist = resolve(process.env.NOVA_TP_LIVE_DIST ?? join(import.meta.dirname, '../../dist'))
const node = (args, env = {}) => spawnSync(process.execPath, ['--no-warnings', ...args], {encoding: 'utf8', timeout: 120000, env: {PATH: process.env.PATH, ...env}})

test('only read-only lark-cli commands pass the sync guard', () => {
  assert.equal(assertReadOnlyFeishu(['--version']), 'version')
  assert.equal(assertReadOnlyFeishu(['auth', 'status', '--json', '--verify']), 'auth_status')
  assert.equal(assertReadOnlyFeishu(['im', '+chat-messages-list', '--as', 'user', '--chat-id', 'oc_x', '--start', 'a', '--end', 'b', '--order', 'desc', '--page-size', '50', '--format', 'json', '--no-reactions', '--page-token', 't']), 'messages_list')
  assert.equal(assertReadOnlyFeishu(['api', 'GET', '/open-apis/im/v1/messages/om_x', '--as', 'user', '--format', 'json']), 'message_get')
  for (const args of [['im', '+messages-send', '--as', 'bot', '--user-id', 'ou_x', '--content', '{}'], ['im', '+chat-messages-list', '--as', 'bot', '--chat-id', 'oc_x'],
    ['im', '+chat-messages-list', '--as', 'user', '--chat-id', 'oc_x', '--content', 'x'], ['auth', 'login', '--scope', 'x', '--no-wait', '--json'], ['auth', 'logout', '--json'],
    ['config', 'init', '--new', '--lang', 'zh'], ['config', 'keychain-downgrade'], ['event', 'consume', 'card.action.trigger', '--as', 'bot'], ['event', 'stop', '--json', '--app-id', 'x'],
    ['api', 'POST', '/open-apis/im/v1/messages/om_x', '--as', 'user', '--format', 'json'], ['im', '+chat-list', '--as', 'user']])
    assert.throws(() => assertReadOnlyFeishu(args), /read_only_feishu_command_refused/, args.join(' '))
})

test('sync pulls the selected chat through the product connector, dedupes, records consent and reports counts only', () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'nova-tp-sync-contract-')))
  try {
    const home = join(root, 'home'), data = join(root, 'data'), log = join(root, 'commands.log')
    mkdirSync(join(home, '.nova-audio-agent'), {recursive: true, mode: 0o700}); mkdirSync(data, {mode: 0o700})
    assert.equal(node([stub, data, dist], {HOME: home, USERPROFILE: home}).status, 0)
    const sync = (extra = []) => node([script, '--data-root', data, '--dist', dist, '--test-connectors', stub, ...extra], {HOME: home, USERPROFILE: home, NOVA_TP_SYNC_COMMAND_LOG: log})

    // Guards shared with timeline-profile.mjs: the real data root is refused before any command runs.
    const refused = node([script, '--data-root', join(home, '.nova-audio-agent'), '--dist', dist, '--test-connectors', stub], {HOME: home, USERPROFILE: home, NOVA_TP_SYNC_COMMAND_LOG: log})
    assert.equal(refused.status, 2); assert.match(refused.stderr, /real data root/); assert.equal(existsSync(log), false)
    assert.equal(sync(['--only', 'imap']).status, 2)

    // Mail has no automation permission: Feishu still completes and the run is partial with the user's one step.
    const first = sync(['--grant-processing']); assert.equal(first.status, 3, first.stderr)
    const report = JSON.parse(first.stdout)
    assert.equal(report.status, 'partial'); assert.equal(report.model_calls, 0)
    assert.equal(report.feishu.status, 'completed'); assert.equal(report.feishu.chats, 1); assert.equal(report.feishu.state, 'created_from_ledger')
    assert.deepEqual(report.feishu.evidence, {new: 1, updated: 0, removed: 0, total_before: 1, total_after: 2, skipped_unchanged: 1})
    assert.equal(report.feishu.consent_before, 'not_granted_for_this_extraction_provider'); assert.equal(report.feishu.consent_after, 'granted')
    assert.equal(report.mail.status, 'blocked'); assert.equal(report.mail.failure, 'mail_permission_not_determined'); assert.match(report.mail.user_step, /Automation/)
    for (const secret of ['合成', SYNC_SYNTHETIC.chat, SYNC_SYNTHETIC.self, 'om_synthetic']) assert.equal(first.stdout.includes(secret), false, 'report leaks ' + secret)

    // The product's consent record for the chat now names the configured extraction provider.
    const db = new DatabaseSync(join(data, 'workspace-graph.sqlite'), {readOnly: true})
    try {
      const grants = db.prepare("SELECT json_extract(payload_json,'$.extraction_provider') provider FROM source_grants WHERE source_id LIKE '%:feishu:%'").all()
      assert.ok(grants.length >= 1 && grants.every(row => row.provider === SYNC_SYNTHETIC.fingerprint))
    } finally { db.close() }

    // A rerun resumes from the saved cursors and stores nothing twice.
    const second = sync(['--only', 'feishu']); assert.equal(second.status, 0, second.stderr)
    const again = JSON.parse(second.stdout).feishu
    assert.equal(again.state, 'resumed'); assert.equal(again.evidence.new, 0); assert.equal(again.evidence.total_after, 2)
    const consentOnly = sync(['--only', 'feishu', '--grant-processing', '--consent-only']); assert.equal(consentOnly.status, 0, consentOnly.stderr)
    const regranted = JSON.parse(consentOnly.stdout).feishu
    assert.equal(regranted.sync_rounds, 0); assert.equal(regranted.delivered, 0); assert.equal(regranted.consent_after, 'granted')
    const kinds = readFileSync(log, 'utf8').trim().split('\n').map(line => JSON.parse(line)).map(args => assertReadOnlyFeishu(args))
    assert.ok(kinds.includes('messages_list'))

    // The acceptance run admits the synced chat exactly as host startup would.
    const accepted = node([timeline, '--data-root', data, '--out', join(root, 'out'), '--label', 'synced', '--dist', dist, '--test-models', models, '--timezone', 'UTC', '--only', 'timeline'], {HOME: home, USERPROFILE: home})
    assert.equal(accepted.status, 0, accepted.stderr)
    const run = JSON.parse(readFileSync(join(root, 'out', 'synced', 'report.json'), 'utf8'))
    assert.deepEqual(run.inputs.feishu_consent, {state_present: true, active: true}); assert.equal(run.inputs.timeline.by_kind.im, 2)
  } finally { rmSync(root, {recursive: true, force: true}) }
})
