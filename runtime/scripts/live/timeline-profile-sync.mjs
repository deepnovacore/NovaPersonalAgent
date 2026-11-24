/**
 * Opt-in incremental pull of Feishu IM and macOS Mail into a COPY of a user data root, through the product's own
 * connectors (FeishuConnector, ComposioConnector + MacMailClient) and SubstrateMemoryResource ingestion, so the copy
 * ends up exactly as a desktop sync would leave it: same normalization, consent records and memory_evidence rows.
 *
 *   node runtime/scripts/live/timeline-profile-sync.mjs --data-root <copy> [--days 30] [--only feishu|mail]
 *     [--dist <isolated runtime/dist>] [--grant-processing [--consent-only]] [--lark-cli <path>] [--mail-resources <dir>] [--report <file>]
 *
 * Scope is never widened: Feishu reads only the chats the copy's ledger already holds for one account, and Mail only
 * the mailboxes and window of the copy's existing macOS Mail connection. Feishu runs read-only lark-cli commands
 * against the user's global lark-cli login (never the product credential root, which is neither copied nor touched).
 * --grant-processing applies the product consent action ("feishu.consent" / "connector.consent") inside the copy for
 * the configured extraction provider; without it the copy keeps whatever consent it already had.
 * Output is counts, dates and failure codes only: never message text, names, chat or mailbox identifiers.
 * Not registered in catalog.json: it needs a private data copy and the network.
 */
import {createHash} from 'node:crypto'
import {spawn} from 'node:child_process'
import {existsSync, readFileSync, realpathSync} from 'node:fs'
import {mkdir, writeFile} from 'node:fs/promises'
import {homedir} from 'node:os'
import {dirname, join, resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {parseArgs} from 'node:util'
import {DatabaseSync} from 'node:sqlite'
import {fail, checkedOut, checkedDataRoot, feishuStatePath, assertReadOnlyFeishu, feishuEvidenceInput, safeReason, inside} from './timeline-profile-common.mjs'

const {values} = parseArgs({options: {
  'data-root': {type: 'string'}, days: {type: 'string', default: '30'}, only: {type: 'string'}, dist: {type: 'string'},
  'grant-processing': {type: 'boolean', default: false}, 'consent-only': {type: 'boolean', default: false}, 'lark-cli': {type: 'string'}, 'mail-resources': {type: 'string'},
  report: {type: 'string'}, ledger: {type: 'string', default: 'workspace-graph.sqlite'}, 'test-connectors': {type: 'string'},
}})
const sha = value => createHash('sha256').update(value).digest('hex')
const DAY = 86_400_000

const days = Number(values.days)
if (!Number.isInteger(days) || days < 1 || days > 180) fail('--days must be 1..180')
if (values.only && !['feishu', 'mail'].includes(values.only)) fail('--only must be feishu or mail')
if (process.env.NOVA_LIVE_ENV_FILE && !values['test-connectors']) process.loadEnvFile(process.env.NOVA_LIVE_ENV_FILE)
const dist = realpathSync(resolve(values.dist ?? join(import.meta.dirname, '../../dist')))
const load = name => import(pathToFileURL(join(dist, 'src', name + '.js')).href)
const test = values['test-connectors'] ? await (await import(pathToFileURL(resolve(values['test-connectors'])).href)).createTestConnectors({dist}) : null

// Identity and consent targets come from settings exactly as the desktop memory resource derives them; no key is needed.
let settings, identity
if (test) identity = test.identity
else {
  const [{loadSettings, resolveMemoryExtractionConnection}, {configuredMemoryConsumers}] = await Promise.all(['config/config', 'memory/consumer'].map(load))
  try { settings = loadSettings(process.env, true) } catch (error) { fail('settings could not be loaded (' + (error?.name ?? 'Error') + ')') }
  const extraction = resolveMemoryExtractionConnection(settings)
  identity = {userId: settings.memory_user_id, fingerprint: sha(extraction.baseUrl + '|' + extraction.model), conversationProviders: configuredMemoryConsumers(settings)}
}
const dataRoot = checkedDataRoot(values['data-root'], settings)
const ledger = resolve(dataRoot, values.ledger)
if (!inside(ledger, dataRoot) || !existsSync(ledger)) fail('ledger file not found inside --data-root: ' + values.ledger)
const reportPath = values.report ? checkedOut(values.report) : null
if (reportPath && inside(reportPath, dataRoot)) fail('--report must not be inside --data-root')
const prefix = 'personal:' + sha(identity.userId) + ':'

const started = Date.now(), now = new Date(started)
const report = {version: 1, kind: 'timeline-profile-sync', data_root: dataRoot, days, only: values.only ?? 'both', grant_processing: values['grant-processing'],
  started_at: now.toISOString(), status: 'running', ledger_user_prefix_present: false, feishu: null, mail: null, model_calls: 0}

/** Ids and (source, locator) keys per kind for this user; read-only, outside the ledger worker. */
function census() {
  const db = new DatabaseSync(ledger, {readOnly: true})
  try {
    const rows = db.prepare("SELECT id, source_id, json_extract(payload_json,'$.source_kind') kind, json_extract(payload_json,'$.locator') locator FROM memory_evidence WHERE substr(source_id,1,?)=?").all(prefix.length, prefix)
    const result = {}
    for (const row of rows) { const kind = result[row.kind ?? 'unknown'] ??= {ids: new Set(), keys: new Set()}; kind.ids.add(row.id); kind.keys.add(row.source_id + '\0' + row.locator) }
    return result
  } finally { db.close() }
}
function delta(before, after, kind) {
  const was = before[kind] ?? {ids: new Set(), keys: new Set()}, now_ = after[kind] ?? {ids: new Set(), keys: new Set()}
  let added = 0, updated = 0
  for (const id of now_.ids) if (!was.ids.has(id)) { added++ }
  // A row whose (source, locator) existed before is a changed body (an edit), not a new message.
  const newKeys = [...now_.keys].filter(key => !was.keys.has(key)).length
  updated = Math.max(0, added - newKeys)
  return {new: added - updated, updated, removed: [...was.ids].filter(id => !now_.ids.has(id)).length, total_before: was.ids.size, total_after: now_.ids.size}
}
const dateRange = values_ => values_.length ? {from: values_.reduce((a, b) => a < b ? a : b).slice(0, 10), to: values_.reduce((a, b) => a > b ? a : b).slice(0, 10)} : null

const before = census()
report.ledger_user_prefix_present = Object.keys(before).length > 0
if (!report.ledger_user_prefix_present) { report.status = 'blocked'; report.failure = 'memory_user_id_does_not_match_ledger'; await finish(2) }

const [{MemoryLedgerClient}, {SubstrateMemoryResource}] = await Promise.all(['memory-ledger/store-client', 'memory-substrate/resource'].map(load))
const refuse = {async *stream() { report.model_calls++; throw Error('model_disabled_in_sync') }, complete() { report.model_calls++; return Promise.reject(Error('model_disabled_in_sync')) }}
const memory = new SubstrateMemoryResource({client: new MemoryLedgerClient(ledger), userId: identity.userId, gateway: refuse, model: 'sync-only',
  // personalMemoryEnabled:false keeps ingestion from queueing per-message extraction; consent and evidence writes are unchanged.
  extractionFingerprint: identity.fingerprint, conversationProviders: identity.conversationProviders ?? [], personalMemoryEnabled: false, inputConsent: true,
  includeWorkspaceGraph: false, consolidation: {enabled: false}})
if (memory.prefix !== prefix) fail('user prefix mismatch')
let exitCode = 0
try {
  await memory.open({deferBackground: true})
  if (values.only !== 'mail') report.feishu = await feishu()
  if (values.only !== 'feishu') report.mail = await mail()
} catch (error) { report.failure = safeReason(error); exitCode = 1 } finally { await memory.close().catch(() => undefined) }
const after = census()
for (const [part, kind] of [[report.feishu, 'im'], [report.mail, 'mail']]) if (part && ['completed', 'incomplete', 'failed'].includes(part.status)) {
  part.evidence = delta(before, after, kind)
  // Delivered by the provider but already stored with the same body: deduplicated by the ledger.
  part.evidence.skipped_unchanged = Math.max(0, part.delivered - part.evidence.new - part.evidence.updated)
}
const parts = [report.feishu, report.mail].filter(Boolean)
report.status = exitCode ? 'failed' : parts.every(part => part.status === 'completed') ? 'completed' : parts.some(part => ['completed', 'incomplete'].includes(part.status)) ? 'partial' : 'blocked'
await finish(exitCode || (report.status === 'completed' ? 0 : 3))

async function finish(code) {
  report.finished_at = new Date().toISOString(); report.elapsed_ms = Date.now() - started
  const text = JSON.stringify(report, null, 2) + '\n'
  if (reportPath) { await mkdir(dirname(reportPath), {recursive: true, mode: 0o700}); await writeFile(reportPath, text, {mode: 0o600}) }
  process.stdout.write(text); process.exit(code)
}

// ---------------------------------------------------------------- Feishu
/** Global lark-cli login (the user's own HOME), read-only commands only. The product credential root is never used. */
function readOnlyRunner(executable, commands) {
  const env = {...process.env}
  for (const key of ['LARKSUITE_CLI_CONFIG_DIR', 'LARKSUITE_CLI_LOG_DIR', 'XDG_CONFIG_HOME']) delete env[key]
  return (args, options = {}) => {
    const kind = assertReadOnlyFeishu(args); commands[kind] = (commands[kind] ?? 0) + 1
    if (test) return test.run(args, options)
    return new Promise((resolve_, reject) => {
      const child = spawn(executable, args, {env, cwd: homedir(), stdio: ['ignore', 'pipe', 'pipe'], signal: AbortSignal.any([AbortSignal.timeout(90_000), ...(options.signal ? [options.signal] : [])])})
      let stdout = '', stderr = ''
      child.stdout.setEncoding('utf8'); child.stdout.on('data', chunk => { stdout += chunk; if (stdout.length > 4_000_000) child.kill() })
      child.stderr.setEncoding('utf8'); child.stderr.on('data', chunk => { stderr = (stderr + chunk).slice(-65536) })
      child.on('error', () => reject(Error('Feishu CLI unavailable')))
      child.on('close', code => {
        if (code === 0) return resolve_(stdout)
        // Never echo provider stderr (tokens, bodies): keep only short machine codes from its JSON error envelope.
        let detail = ''
        for (const text of [stdout, stderr]) try { const error = JSON.parse(text.slice(text.indexOf('{'))).error ?? {}; detail = ['type', 'subtype', 'code'].map(key => String(error[key] ?? '')).filter(value => /^[\w.-]{1,40}$/u.test(value)).join('/'); if (detail) break } catch { /* not JSON */ }
        reject(Error(`Feishu CLI failed (${code}${detail ? ' ' + detail : ''})`))
      })
    })
  }
}

/** The chats this copy already holds for exactly one Feishu account and generation, with their current grant. */
function ledgerSelection() {
  const db = new DatabaseSync(ledger, {readOnly: true})
  try {
    const pattern = new RegExp('^' + prefix.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&') + 'feishu:([0-9a-f]{64}):(\\d+):(oc_[A-Za-z0-9_-]+)$', 'u')
    const rows = db.prepare("SELECT source_id, max(json_extract(payload_json,'$.observed_at')) last FROM memory_evidence WHERE json_extract(payload_json,'$.source_kind')='im' AND substr(source_id,1,?)=? GROUP BY source_id").all(prefix.length + 7, prefix + 'feishu:')
    const chats = new Map(), accounts = new Set(), grants = new Set()
    for (const row of rows) {
      const match = pattern.exec(row.source_id); if (!match) continue
      accounts.add(match[1] + ':' + match[2]); chats.set(match[3], row.last)
      grants.add(db.prepare('SELECT payload_json FROM source_grants WHERE source_id=?').get(row.source_id)?.payload_json ?? 'null')
    }
    if (!chats.size) return {error: 'no_feishu_chats_in_copy'}
    if (accounts.size !== 1) return {error: 'multiple_feishu_accounts_in_copy'}
    if (grants.size !== 1) return {error: 'inconsistent_feishu_grants_in_copy'}
    const [account, generation] = [...accounts][0].split(':')
    return {account, generation: Number(generation), chats, grant: JSON.parse([...grants][0])}
  } finally { db.close() }
}

async function feishu() {
  const t = Date.now(), commands = {}, result = {status: 'running', commands, chats: 0, delivered: 0, deleted: 0, sync_rounds: 0}
  const statePath = feishuStatePath(dataRoot), selection = ledgerSelection()
  if (selection.error) return {...result, status: 'blocked', failure: selection.error}
  result.chats = selection.chats.size
  const earliest = new Date(started - days * DAY).toISOString()
  if (!existsSync(statePath)) {
    // First run on this copy: the product state the connector itself would have saved for this selection. Each chat
    // resumes one minute before its newest stored message, never earlier than --days ago; descending like the product.
    const chats = [...selection.chats.keys()]
    const state = {paused: false, connected: true, bot: false, selected: chats, deliveries: {}, actions: [], generation: selection.generation,
      sources: chats.map(chat => `feishu:${selection.account}:${selection.generation}:${chat}`), account: selection.account, scopeConfigured: true, allHistory: false,
      ...(selection.grant ? {processingConsent: selection.grant} : {}), mentionCaptureSince: now.toISOString(),
      cursors: Object.fromEntries(chats.map(chat => { const last = Date.parse(selection.chats.get(chat)) - 60_000; return [chat, {start: new Date(Math.max(last || 0, Date.parse(earliest))).toISOString(), end: now.toISOString(), order: 'desc'}] }))}
    await mkdir(dirname(statePath), {recursive: true, mode: 0o700}); await writeFile(statePath, JSON.stringify(state), {mode: 0o600})
    result.state = 'created_from_ledger'
  } else result.state = 'resumed'
  const window = Object.values(JSON.parse(readFileSync(statePath, 'utf8')).cursors).map(cursor => cursor.start)
  result.window = {from: window.reduce((a, b) => a < b ? a : b, now.toISOString()).slice(0, 10), to: now.toISOString().slice(0, 10)}

  const {FeishuConnector} = await load('connectors/feishu/index')
  const observed = []
  const connector = new FeishuConnector({executable: 'lark-cli', credentialRoot: '/nonexistent', statePath, run: readOnlyRunner(values['lark-cli'] ?? process.env.FEISHU_CLI_PATH ?? 'lark-cli', commands),
    processingGrant: (...args) => memory.processingGrant(...args), processingConsentTransition: (...args) => memory.feishuProcessingConsent(...args),
    ingestBatch: async (messages, signal) => {
      signal.throwIfAborted(); result.delivered += messages.length; for (const message of messages) observed.push(message.observed_at)
      await memory.ingestEvidenceBatch(messages.map(feishuEvidenceInput)); signal.throwIfAborted()
    },
    deleteMessage: async (sourceId, locator) => { result.deleted++; await memory.invalidateMessage(sourceId, locator) },
    deleteSource: async () => { throw Error('delete_source_refused_in_sync') },
    onAction: async () => { throw Error('actions_refused_in_sync') }})
  try {
    await connector.open()
    let view = connector.snapshot()
    if (view.state !== 'ready') return {...result, status: 'blocked', failure: 'feishu_' + view.state + (view.auth_issue ? ':' + view.auth_issue : ''), ...(view.error ? {error: safeReason(Error(view.error))} : {})}
    result.consent_before = view.processing_consent_required ? 'not_granted_for_this_extraction_provider' : 'granted'
    if (values['grant-processing'] && view.processing_consent_required) { await connector.command('feishu.consent', {consent: true}); result.consent_applied = true }
    // The connector reads two pages per chat per round and resumes from its saved cursors; loop until every window closes.
    const pending = () => { const state = JSON.parse(readFileSync(statePath, 'utf8')); return state.selected.filter(chat => state.cursors[chat]?.end || state.backfills?.[chat]).length }
    // A failing chat does not stop the others (the product retries it on its next tick); stop after three rounds without progress.
    const failures = {}; let stalls = 0
    // --consent-only: re-grant an already synced copy (e.g. after the extraction provider changed) without reading messages.
    for (let round = 0; round < (values['consent-only'] ? 0 : 400); round++) {
      const waiting = pending(), delivered = result.delivered + result.deleted
      result.sync_rounds++
      try { await connector.sync() } catch (error) { if (!/后续页/u.test(error?.message ?? '')) { const reason = safeReason(error); failures[reason] = (failures[reason] ?? 0) + 1 } }
      const left = pending()
      if (!left) break
      stalls = left < waiting || result.delivered + result.deleted > delivered ? 0 : stalls + 1
      if (stalls >= 3) break
      await new Promise(done => setTimeout(done, 200))
    }
    if (Object.keys(failures).length) result.failures = failures
    view = connector.snapshot()
    result.pending_chats = pending()
    result.unsupported_messages = view.unsupported_messages ?? {}
    result.consent_after = view.processing_consent_required ? 'not_granted_for_this_extraction_provider' : 'granted'
    result.status = result.pending_chats ? 'incomplete' : 'completed'
  } catch (error) { result.status = 'failed'; result.failure = safeReason(error) } finally { await connector.close().catch(() => undefined) }
  result.observed = dateRange(observed); result.elapsed_ms = Date.now() - t
  return result
}

// ---------------------------------------------------------------- Mail
async function mail() {
  const t = Date.now(), result = {status: 'running', pages: 0, delivered: 0}
  const db = new DatabaseSync(ledger, {readOnly: true})
  let connection
  try { connection = db.prepare("SELECT id, payload_json FROM source_connections WHERE substr(id,1,?)=? AND json_extract(payload_json,'$.scope.provider')='macos_mail'").all(prefix.length, prefix) } finally { db.close() }
  if (connection.length !== 1) return {...result, status: 'blocked', failure: connection.length ? 'multiple_mail_connections_in_copy' : 'no_mail_connection_in_copy'}
  const id = connection[0].id, saved = JSON.parse(connection[0].payload_json)
  result.selection = {mailboxes: saved.scope?.selection?.mailboxes?.length ?? 0, past_days: saved.scope?.selection?.pastDays ?? null, state_before: saved.state}
  if (result.selection.past_days !== days) result.window_note = `uses the connection's own ${result.selection.past_days}-day window; --days does not widen a mail selection`

  let client = test?.mail
  if (!client) {
    const resources = values['mail-resources'] ?? process.env.CODEX_RESOURCES_PATH
    if (!resources || !existsSync(join(resources, 'native-resources-v1.json'))) return {...result, status: 'blocked', failure: 'native_mail_reader_missing',
      user_step: 'build the desktop native resources (clients/desktop) and pass --mail-resources <dir containing native-resources-v1.json>'}
    const {MacMailClient} = await load('connectors/macos/mail')
    client = new MacMailClient(realpathSync(resources))
  }
  let permission
  try { permission = (await client.request({command: 'status'})).status } catch (error) { return {...result, status: 'blocked', failure: 'mail_status_' + safeReason(error)} }
  result.permission = permission
  // Only request_access raises the macOS Automation prompt; a status query never does.
  if (permission === 'not_determined') {
    try { permission = (await client.request({command: 'request_access'}, AbortSignal.timeout(120000))).status ?? permission } catch (error) { result.request_access = safeReason(error) }
    try { permission = (await client.request({command: 'status'})).status } catch { /* keep the last known status */ }
  }
  if (permission !== 'granted') return {...result, status: 'blocked', failure: 'mail_permission_' + permission,
    user_step: permission === 'mail_not_running' ? 'open Mail.app, then rerun with --only mail'
      : 'allow this terminal app to control Mail: run the same command with --only mail from a terminal and accept the macOS Automation prompt (System Settings > Privacy & Security > Automation), or grant it there, then rerun'}

  const page = client.page.bind(client), observed = []
  client.page = async (...args) => { const value = await page(...args); result.pages++; result.delivered += value.objects.length; for (const object of value.objects) observed.push(object.observedAt); return value }
  const [{ComposioConnector}] = await Promise.all([load('connectors/composio/index')])
  const connector = new ComposioConnector({memory: () => memory, client: null, mail: client, onChange() {}, automatic: false})
  const get = async () => memory.options.client.memory('source_connection', {action: 'get', id})
  try {
    await connector.open()
    if ((await get()).state !== 'connected') { await connector.command('connector.resume', {id}); result.resumed_in_copy = true }
    if (values['grant-processing']) { await connector.command('connector.consent', {id, processingConsent: true}); result.consent_applied = true }
    // A stale connection (continuation older than a day) is reset first and keeps its last sync_status untouched, so
    // only an error recorded by this round's own attempt counts; the next round then runs the fresh window.
    // A slow Mail page (reader timeout) is retried from the saved cursor like the product's next tick, at most 3 times in a row.
    let completedRounds = 0, retries = 0
    for (let round = 0; round < 500; round++) {
      const attempt = Date.now()
      await connector.syncOnce(id)
      const current = await get()
      const fresh = (current.sync_status?.attempt_at ?? 0) >= attempt, error = fresh ? current.sync_status?.error : null
      if (error && ['timeout', 'snapshot_expired'].includes(error) && retries < 3) { retries++; result.retried = (result.retried ?? 0) + 1; continue }
      if (error) throw Object.assign(Error(error), {code: error})
      retries = 0
      if (fresh) completedRounds++
      if (current.continuation === null && completedRounds > 0) break
    }
    result.rounds = completedRounds
    result.status = 'completed'
  } catch (error) { result.status = 'failed'; result.failure = safeReason(error) } finally { await connector.close().catch(() => undefined) }
  result.observed = dateRange(observed); result.elapsed_ms = Date.now() - t
  return result
}
