/**
 * Opt-in: replay a private experiment dataset into a FRESH data root, as it would have looked at one moment, through the
 * product's own paths, so timeline-profile.mjs and the review tools can run on it.
 *
 *   node runtime/scripts/live/experiment-dataset-load.mjs --dataset <dir outside repo> --as-of 2026-10-15
 *     [--root <dataset>/roots/<as-of>] [--feishu-days 30] [--skip feishu,mail,conversations] [--dist <isolated runtime/dist>]
 *
 * - Feishu IM goes through FeishuConnector with a replay CLI that serves the dataset's saved `im +chat-messages-list`
 *   rows (filtered to the requested window), so normalization, sources and consent are the connector's own.
 * - Mail goes through SubstrateMemoryResource.ingestEvidenceBatch as kind "mail".
 * - Synthetic conversations go in as conversation turns through SubstrateMemoryResource.remember, one per user turn.
 * - Processing consent is granted for the configured extraction provider (settings from NOVA_LIVE_ENV_FILE, default
 *   <dataset>/deepseek.env). No model is called: extraction is not queued here.
 *
 * The whole process runs under the replay clock (as-of-clock.mjs): retention and windows are those of that day.
 * PRIVATE: the dataset and the root hold other people's messages. Both must stay outside the repository.
 * Output is counts only. Not registered in catalog.json.
 */
import {createHash} from 'node:crypto'
import {existsSync, readFileSync, readdirSync, realpathSync} from 'node:fs'
import {mkdir, writeFile} from 'node:fs/promises'
import {homedir} from 'node:os'
import {dirname, join, resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {parseArgs} from 'node:util'
import {fail, inside, repo, canonical, checkedDataRoot, feishuStatePath, assertReadOnlyFeishu, feishuEvidenceInput, safeReason, underAsOf} from './timeline-profile-common.mjs'

const {values} = parseArgs({options: {
  dataset: {type: 'string', default: join(homedir(), 'nova-experiments/timeline-profile-dataset')}, 'as-of': {type: 'string'}, root: {type: 'string'},
  'feishu-days': {type: 'string', default: '30'}, skip: {type: 'string', default: ''}, dist: {type: 'string'},
}})
if (!values['as-of']) fail('--as-of <YYYY-MM-DD> is required')
const asOf = await underAsOf(values['as-of'])
const sha = value => createHash('sha256').update(value).digest('hex')
const DAY = 86_400_000
const dataset = realpathSync(resolve(values.dataset))
if (inside(dataset, repo)) fail('--dataset must be outside the repository')
const skip = new Set(values.skip.split(',').filter(Boolean))
const feishuDays = Number(values['feishu-days'])
if (!Number.isInteger(feishuDays) || feishuDays < 1 || feishuDays > 90) fail('--feishu-days must be 1..90')
const now = Date.now(), nowIso = new Date(now).toISOString(), label = values['as-of'].replace(/[^0-9A-Za-z-]/gu, '-')

process.loadEnvFile(process.env.NOVA_LIVE_ENV_FILE ?? join(dataset, 'deepseek.env'))
const dist = realpathSync(resolve(values.dist ?? join(import.meta.dirname, '../../dist')))
const load = name => import(pathToFileURL(join(dist, 'src', name + '.js')).href)
const [{loadSettings, resolveMemoryExtractionConnection}, {configuredMemoryConsumers}, {MemoryLedgerClient}, {SubstrateMemoryResource}, {FeishuConnector, FEISHU_SCOPES}] =
  await Promise.all(['config/config', 'memory/consumer', 'memory-ledger/store-client', 'memory-substrate/resource', 'connectors/feishu/index'].map(load))
let settings
try { settings = loadSettings(process.env, true) } catch (error) { fail('settings could not be loaded (' + (error?.name ?? 'Error') + ')') }
const extraction = resolveMemoryExtractionConnection(settings)

const rootPath = canonical(values.root ?? join(dataset, 'roots', label))
if (!inside(rootPath, dataset)) fail('--root must be inside --dataset: it holds the same private data')
if (existsSync(rootPath) && readdirSync(rootPath).length) fail('--root already exists and is not empty; pick another --root or remove it yourself')
await mkdir(rootPath, {recursive: true, mode: 0o700})
const root = checkedDataRoot(rootPath, settings), ledger = join(root, 'workspace-graph.sqlite')

const jsonl = path => existsSync(path) ? readFileSync(path, 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line)) : []
const manifest = JSON.parse(readFileSync(join(dataset, 'manifest.json'), 'utf8'))
const self = manifest.self?.feishu_open_id
if (typeof self !== 'string' || !self.startsWith('ou_')) fail('manifest.self.feishu_open_id missing')

const report = {version: 1, kind: 'experiment-dataset-load', as_of: asOf, clock_now: nowIso, root, model: {extraction: extraction.model},
  feishu: null, mail: null, conversations: null, model_calls: 0}
const refuse = {async *stream() { report.model_calls++; throw Error('model_disabled_in_load') }, complete() { report.model_calls++; return Promise.reject(Error('model_disabled_in_load')) }}
const memory = new SubstrateMemoryResource({client: new MemoryLedgerClient(ledger), userId: settings.memory_user_id, gateway: refuse, model: 'load-only',
  extractionFingerprint: sha(extraction.baseUrl + '|' + extraction.model), conversationProviders: configuredMemoryConsumers(settings),
  // Evidence is stored with its consent; extraction stays unqueued (backgroundAllowed false) so loading never calls a model.
  personalMemoryEnabled: true, inputConsent: true, backgroundAllowed: () => false, includeWorkspaceGraph: false, consolidation: {enabled: false}})
let code = 0
try {
  await memory.open({deferBackground: true})
  if (!skip.has('feishu')) report.feishu = await feishu()
  if (!skip.has('mail')) report.mail = await mail()
  if (!skip.has('conversations')) report.conversations = await conversations()
} catch (error) { report.failure = safeReason(error); code = 1 } finally { await memory.close().catch(() => undefined) }
report.status = code ? 'failed' : [report.feishu, report.mail, report.conversations].every(part => !part || part.status === 'completed') ? 'completed' : 'partial'
const text = JSON.stringify(report, null, 2) + '\n'
await writeFile(join(dirname(root), `load-${label}.json`), text, {mode: 0o600})
process.stdout.write(text)
process.exit(code || (report.status === 'completed' ? 0 : 3))

// ---------------------------------------------------------------- Feishu
async function feishu() {
  const t = Date.now(), from = now - feishuDays * DAY, commands = {}
  const chats = new Map()
  for (const chat of jsonl(join(dataset, 'feishu/chats.jsonl'))) {
    const rows = jsonl(join(dataset, 'feishu/messages', chat.chat_id + '.jsonl')).map(row => row.raw).filter(raw => raw && typeof raw === 'object')
      .map(raw => ({raw, at: timeOf(raw.create_time)})).filter(row => Number.isFinite(row.at) && row.at >= from && row.at <= now)
    if (rows.length) chats.set(chat.chat_id, rows.sort((a, b) => a.at - b.at))
  }
  const result = {status: 'running', chats: chats.size, window: {from: new Date(from).toISOString(), to: nowIso}, served: 0, delivered: 0, deleted: 0, commands}
  if (!chats.size) return {...result, status: 'completed', note: 'no Feishu messages in the window'}
  const app = 'cli_experiment_replay', account = sha(JSON.stringify([app, null, self])), generation = 0, selected = [...chats.keys()]
  const statePath = feishuStatePath(root)
  // The state the connector itself saves after the user selected these chats; each window is backfilled descending.
  const state = {paused: false, connected: true, bot: false, selected, deliveries: {}, actions: [], generation, account, openId: self, scopeConfigured: true, allHistory: false,
    sources: selected.map(chat => `feishu:${account}:${generation}:${chat}`), mentionCaptureSince: new Date(from).toISOString(),
    cursors: Object.fromEntries(selected.map(chat => [chat, {start: new Date(from).toISOString(), end: nowIso, order: 'desc'}]))}
  await mkdir(dirname(statePath), {recursive: true, mode: 0o700}); await writeFile(statePath, JSON.stringify(state), {mode: 0o600})

  const page = (args, name) => args[args.indexOf(name) + 1]
  const run = async args => {
    const kind = assertReadOnlyFeishu(args); commands[kind] = (commands[kind] ?? 0) + 1
    if (kind === 'version') return 'lark-cli version 1.0.99\n'
    if (kind === 'auth_status') return JSON.stringify({appId: app, identities: {user: {openId: self, status: 'authenticated', verified: true, scopes: FEISHU_SCOPES, name: '实验回放'}}})
    if (kind === 'message_get') {
      const id = args[2].split('/').at(-1)
      for (const rows of chats.values()) { const row = rows.find(item => item.raw.message_id === id); if (row) return JSON.stringify({code: 0, data: {items: [row.raw]}}) }
      return JSON.stringify({code: 0, data: {items: []}})
    }
    const rows = chats.get(page(args, '--chat-id')) ?? [], start = Date.parse(page(args, '--start')), end = Date.parse(page(args, '--end'))
    const inWindow = rows.filter(row => row.at >= start && row.at <= end)
    if (page(args, '--order') === 'desc') inWindow.reverse()
    const offset = args.includes('--page-token') ? Number(page(args, '--page-token')) : 0, size = Number(page(args, '--page-size'))
    const items = inWindow.slice(offset, offset + size).map(row => row.raw), more = offset + size < inWindow.length
    result.served += items.length
    return JSON.stringify({code: 0, data: {messages: items, has_more: more, ...(more ? {page_token: String(offset + size)} : {})}})
  }
  const connector = new FeishuConnector({executable: 'lark-cli', credentialRoot: '/nonexistent', statePath, run,
    processingGrant: (...args) => memory.processingGrant(...args), processingConsentTransition: (...args) => memory.feishuProcessingConsent(...args),
    ingestBatch: async (messages, signal) => { signal.throwIfAborted(); result.delivered += messages.length; await memory.ingestEvidenceBatch(messages.map(feishuEvidenceInput)) },
    deleteMessage: async (sourceId, locator) => { result.deleted++; await memory.invalidateMessage(sourceId, locator) },
    deleteSource: async () => { throw Error('delete_source_refused_in_load') }, onAction: async () => { throw Error('actions_refused_in_load') }})
  try {
    await connector.open()
    let view = connector.snapshot()
    if (view.state !== 'ready') return {...result, status: 'blocked', failure: 'feishu_' + view.state + (view.auth_issue ? ':' + view.auth_issue : '')}
    if (view.processing_consent_required) { await connector.command('feishu.consent', {consent: true}); result.consent_applied = true }
    const pending = () => { const saved = JSON.parse(readFileSync(statePath, 'utf8')); return saved.selected.filter(chat => saved.cursors[chat]?.end || saved.backfills?.[chat]).length }
    const failures = {}
    for (let round = 0; round < 400 && pending(); round++) {
      result.rounds = round + 1
      try { await connector.sync() } catch (error) { if (!/后续页/u.test(error?.message ?? '')) { const reason = safeReason(error); failures[reason] = (failures[reason] ?? 0) + 1; if (failures[reason] > 5) break } }
    }
    if (Object.keys(failures).length) result.failures = failures
    view = connector.snapshot()
    result.pending_chats = pending(); result.unsupported_messages = view.unsupported_messages ?? {}
    result.consent = view.processing_consent_required ? 'missing' : 'granted'
    result.status = result.pending_chats || result.consent !== 'granted' ? 'incomplete' : 'completed'
  } catch (error) { result.status = 'failed'; result.failure = safeReason(error) } finally { await connector.close().catch(() => undefined) }
  result.elapsed_ms = Date.now() - t
  return result
}

/** lark-cli prints "YYYY-MM-DD HH:MM" in the machine's zone, or epoch seconds/milliseconds. */
function timeOf(value) {
  const numeric = Number(value)
  return Number.isFinite(numeric) && String(value).trim() !== '' ? (numeric < 1e12 ? numeric * 1000 : numeric) : Date.parse(String(value))
}

// ---------------------------------------------------------------- Mail
async function mail() {
  const rows = jsonl(join(dataset, 'mail/feishu/messages.jsonl')).filter(row => row.folder !== 'DRAFT')
    .map(row => ({row, at: Number(row.internal_date) || timeOf(row.created_at)})).filter(item => Number.isFinite(item.at) && item.at <= now)
  const accountId = 'mail:' + sha(self).slice(0, 16), sourceId = 'mail:experiment:' + sha(self).slice(0, 16), grant = memory.processingGrant(true)
  const address = person => person?.mail_address ?? ''
  const person = value => value ? (value.name ? `${value.name} <${address(value)}>` : address(value)) : ''
  const inputs = rows.map(({row, at}) => {
    const mine = row.is_self === true || row.folder === 'SENT'
    const text = [`主题：${row.subject ?? ''}`, `发件人：${person(row.from)}`, `收件人：${(row.to ?? []).map(person).join('，')}`, '', row.text ?? ''].join('\n').slice(0, 99_000)
    return {sourceId, locator: 'mail://' + encodeURIComponent(row.message_id), text, observedAt: new Date(at).toISOString(), kind: 'mail', provider: 'mail',
      senderId: mine ? accountId : 'mail:' + sha(address(row.from)).slice(0, 16), accountId, retentionUntil: new Date(now + 180 * DAY).toISOString(), processingConsent: grant}
  })
  for (let i = 0; i < inputs.length; i += 200) await memory.ingestEvidenceBatch(inputs.slice(i, i + 200))
  return {status: 'completed', messages: inputs.length, sent: inputs.filter(input => input.senderId === accountId).length,
    window: inputs.length ? {from: inputs.reduce((a, b) => a.observedAt < b.observedAt ? a : b).observedAt.slice(0, 10), to: inputs.reduce((a, b) => a.observedAt > b.observedAt ? a : b).observedAt.slice(0, 10)} : null}
}

// ---------------------------------------------------------------- Conversations
async function conversations() {
  const all = [...jsonl(join(dataset, 'conversations/conversations.jsonl')), ...jsonl(join(dataset, 'conversations/life-conversations.jsonl'))]
  let sessions = 0, turns = 0
  for (const conversation of all) {
    let reply, admitted = 0
    for (const [index, turn] of (conversation.turns ?? []).entries()) {
      if (Date.parse(turn.at) > now) break
      if (turn.role === 'assistant') { reply = turn.text; continue }
      if (turn.role !== 'user' || !turn.text?.trim()) continue
      // Like a typed turn in the product: one source per user turn, keyed by session and sequence.
      await memory.remember({sourceId: `experiment-${conversation.id}:${index}`, sessionId: `experiment-${conversation.id}`, sequence: index, text: turn.text,
        confirmed: true, occurredAt: new Date(Date.parse(turn.at)).toISOString(), ...(reply ? {previousAssistantReply: reply} : {})})
      reply = undefined; admitted++
    }
    if (admitted) { sessions++; turns += admitted }
  }
  return {status: 'completed', sessions, user_turns: turns, available_sessions: all.length}
}
