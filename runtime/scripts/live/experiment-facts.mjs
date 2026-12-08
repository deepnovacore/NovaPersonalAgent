/**
 * Opt-in fact-extraction evaluation on a private experiment dataset: replays the synthetic conversations in time order into
 * a FRESH data root through SubstrateMemoryResource.remember with the configured extraction model, waits for extraction
 * after each conversation (as a live session would), then lists the stored memories and scores them against the dataset's
 * expected facts (conversations/life_facts.json) with the configured support model as judge.
 *
 *   node runtime/scripts/live/experiment-facts.mjs --dataset <dir outside repo> --as-of 2026-12-05 --out <dataset>/runs --label facts-...
 *     [--only life|work|both] [--dist <isolated runtime/dist>] [--rejudge]
 *
 * --rejudge scores the memories an earlier run with the same --label stored (facts.json), without extracting again.
 *
 * Scores: recall of expected current facts, precision of stored memories (judged supported by the conversations), and
 * for each changed/corrected fact whether its old version still stands as an active memory (stale).
 * PRIVATE: outputs contain generated memory text. Not registered in catalog.json.
 */
import {createHash} from 'node:crypto'
import {AsyncLocalStorage} from 'node:async_hooks'
import {existsSync, readFileSync, readdirSync, realpathSync} from 'node:fs'
import {mkdir, writeFile} from 'node:fs/promises'
import {homedir} from 'node:os'
import {join, resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {parseArgs} from 'node:util'
import {fail, inside, repo, canonical, checkedDataRoot, checkedOut, errorCode, underAsOf, appendUsage} from './timeline-profile-common.mjs'

const {values} = parseArgs({options: {
  dataset: {type: 'string', default: join(homedir(), 'nova-experiments/timeline-profile-dataset')}, 'as-of': {type: 'string'},
  out: {type: 'string'}, label: {type: 'string'}, only: {type: 'string', default: 'life'}, dist: {type: 'string'}, rejudge: {type: 'boolean', default: false},
}})
if (!values['as-of']) fail('--as-of <YYYY-MM-DD> is required')
if (!/^[A-Za-z0-9._-]{1,64}$/u.test(values.label ?? '')) fail('--label must be 1-64 characters of [A-Za-z0-9._-]')
if (!['life', 'work', 'both'].includes(values.only)) fail('--only must be life, work or both')
const asOf = await underAsOf(values['as-of'])
const sha = value => createHash('sha256').update(value).digest('hex')
const dataset = realpathSync(resolve(values.dataset))
if (inside(dataset, repo)) fail('--dataset must be outside the repository')
const outDir = join(checkedOut(values.out ?? join(dataset, 'runs')), values.label)
process.loadEnvFile(process.env.NOVA_LIVE_ENV_FILE ?? join(dataset, 'deepseek.env'))
const dist = realpathSync(resolve(values.dist ?? join(import.meta.dirname, '../../dist')))
const load = name => import(pathToFileURL(join(dist, 'src', name + '.js')).href)
const [{loadSettings, resolveMemoryExtractionConnection, resolveModelRoute}, {configuredMemoryConsumers}, {MemoryLedgerClient}, {SubstrateMemoryResource},
  {createLocalMemoryGateway}, {RealClock}, {buildModelRouteGateway}] = await Promise.all(['config/config', 'memory/consumer', 'memory-ledger/store-client',
  'memory-substrate/resource', 'composition/realtime-assembly', 'core/clock', 'composition/assembly'].map(load))
let settings
try { settings = loadSettings(process.env, true) } catch (error) { fail('settings could not be loaded (' + (error?.name ?? 'Error') + ')') }
const extraction = resolveMemoryExtractionConnection(settings), supportRoute = resolveModelRoute(settings, 'support')
if (extraction.missing !== null || !extraction.apiKey.trim()) fail('missing memory extraction credential')
if (!supportRoute || supportRoute.missing) fail('missing support model route (judge)')

const previous = values.rejudge ? JSON.parse(readFileSync(join(outDir, 'facts.json'), 'utf8')) : null
const rootPath = canonical(join(dataset, 'roots', `facts-${values.label}`))
if (!previous && existsSync(rootPath) && readdirSync(rootPath).length) fail('fact root already exists: ' + rootPath)
if (!previous) await mkdir(rootPath, {recursive: true, mode: 0o700})
const root = previous ? null : checkedDataRoot(rootPath, settings)
const now = Date.now()
const jsonl = path => existsSync(path) ? readFileSync(path, 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line)) : []
const conversations = [...(values.only !== 'work' ? jsonl(join(dataset, 'conversations/life-conversations.jsonl')) : []),
  ...(values.only !== 'life' ? jsonl(join(dataset, 'conversations/conversations.jsonl')) : [])]
  .filter(item => Date.parse(item.started_at) <= now).sort((a, b) => Date.parse(a.started_at) - Date.parse(b.started_at))
const expected = JSON.parse(readFileSync(join(dataset, 'conversations/life_facts.json'), 'utf8')).filter(fact => Date.parse(fact.since + 'T00:00:00') <= now)

const calls = [], current = new AsyncLocalStorage()
const onUsage = usage => { const call = current.getStore(); if (call) for (const [key, field] of [['input_tokens', 'inputTokens'], ['output_tokens', 'outputTokens'], ['cached_tokens', 'cachedTokens']]) if (typeof usage[field] === 'number') call[key] = usage[field] }
const recorded = (inner, lane) => ({stream: request => inner.stream(request), async complete(request) {
  const call = {lane, operation: request.usage?.operation ?? null, input_tokens: null, output_tokens: null, cached_tokens: null, ok: true}; calls.push(call)
  try { return await current.run(call, () => inner.complete(request)) } catch (error) { call.ok = false; call.error = errorCode(error); throw error }
}})
const clock = new RealClock()
const gateway = recorded(createLocalMemoryGateway({onUsage, baseUrl: extraction.baseUrl, apiKey: extraction.apiKey, clock}), 'extraction')
const judge = recorded(buildModelRouteGateway(supportRoute, {clock, onUsage}), 'judge')
const memory = previous ? null : new SubstrateMemoryResource({client: new MemoryLedgerClient(join(root, 'workspace-graph.sqlite')), userId: settings.memory_user_id, gateway,
  model: extraction.model, extractionFingerprint: sha(extraction.baseUrl + '|' + extraction.model), conversationProviders: configuredMemoryConsumers(settings),
  personalMemoryEnabled: true, inputConsent: true, includeWorkspaceGraph: false, consolidation: {enabled: false}})

const report = {version: 1, kind: 'experiment-facts', private_data: true, label: values.label, as_of: asOf, only: values.only,
  models: {extraction: extraction.model, judge: supportRoute.model}, conversations: conversations.length, user_turns: 0, expected: expected.length}
const started = Date.now()
let entries = []
if (previous) Object.assign(report, {user_turns: previous.user_turns, extraction_elapsed_ms: previous.extraction_elapsed_ms, extraction_model: previous.model?.by_lane?.extraction ?? null})
else try {
  await memory.open({deferBackground: true})
  for (const conversation of conversations) {
    let reply
    for (const [index, turn] of (conversation.turns ?? []).entries()) {
      if (Date.parse(turn.at) > now) break
      if (turn.role === 'assistant') { reply = turn.text; continue }
      if (turn.role !== 'user' || !turn.text?.trim()) continue
      await memory.remember({sourceId: `experiment-${conversation.id}:${index}`, sessionId: `experiment-${conversation.id}`, sequence: index, text: turn.text,
        confirmed: true, occurredAt: new Date(Date.parse(turn.at)).toISOString(), ...(reply ? {previousAssistantReply: reply} : {})})
      reply = undefined; report.user_turns++
      // One turn at a time, as in a live session: the next statement sees what the previous one stored.
      await memory.flush()
    }
  }
  for (let cursor, page = 0; page < 100; page++) {
    const result = await memory.list({...(cursor ? {cursor} : {}), limit: 100, include_expired: true}); entries.push(...result.entries)
    cursor = result.cursor; if (!cursor) break
  }
} finally { await memory.close().catch(() => undefined) }
if (!previous) report.extraction_elapsed_ms = Date.now() - started
const facts = previous ? previous.facts.map(({verdict, matches, ...fact}) => fact) : entries.map(entry => ({id: entry.id, kind: entry.kind, status: entry.status, content: entry.content, topic: entry.topic, observed_at: entry.observed_at,
  corrected_to: entry.corrected_to, written_by: entry.written_by ?? null, life: entry.life ? {type: entry.life.type ?? null, status: entry.life.status ?? null} : null}))
const active = facts.filter(fact => fact.status === 'active')
report.memories = {total: facts.length, active: active.length, by_kind: Object.fromEntries([...new Set(active.map(fact => fact.kind))].map(kind => [kind, active.filter(fact => fact.kind === kind).length]))}

// ---------------------------------------------------------------- judge
const index = active.map((fact, i) => ({n: i + 1, kind: fact.kind, text: fact.content}))
const schema = {type: 'object', additionalProperties: false, required: ['facts', 'memories'], properties: {
  facts: {type: 'array', items: {type: 'object', additionalProperties: false, required: ['id', 'matched'], properties: {id: {type: 'string'}, matched: {type: 'array', items: {type: 'integer'}}}}},
  memories: {type: 'array', items: {type: 'object', additionalProperties: false, required: ['n', 'verdict'], properties: {n: {type: 'integer'}, verdict: {type: 'string', enum: ['expected', 'valid_other', 'stale', 'wrong']}}}}}}
const system = [
  '你是记忆抽取评测员。给你：标准事实清单（含 status：current 现行、changed 已变化、corrected 已纠正，后两者带 replaced_by）和系统存下的记忆（编号 n）。',
  '1. 对每条标准事实，列出内容上表达了它的记忆编号 matched（可多条、可为空）。只要核心信息一致即可，不要求措辞一致。',
  '2. 对每条记忆给 verdict：expected＝表达了某条 current 事实；stale＝表达的是 changed/corrected 的旧说法且没有说明已变化；valid_other＝不在清单里但确是用户说过的合理个人信息；wrong＝与事实矛盾、张冠李戴或凭空捏造。',
  '只输出 JSON。',
].join('\n')
let judged = null
try {
  const response = await judge.complete({model: supportRoute.model, system, prompt: JSON.stringify({output_schema: schema, expected_facts: expected.map(({id, category, fact, status, replaced_by}) => ({id, category, fact, status, ...(replaced_by ? {replaced_by} : {})})), memories: index}),
    jsonSchema: schema, reasoning: 'disabled', usage: {feature: 'experiment', operation: 'facts.judge'}})
  judged = JSON.parse(response.text ?? response.content ?? '')
} catch (error) { report.judge_failure = errorCode(error) }
if (judged) {
  const matched = new Map(judged.facts.map(row => [row.id, row.matched.filter(n => n >= 1 && n <= index.length)]))
  const verdict = new Map(judged.memories.map(row => [row.n, row.verdict]))
  const currentFacts = expected.filter(fact => fact.status === 'current'), old = expected.filter(fact => fact.status !== 'current')
  const hit = currentFacts.filter(fact => matched.get(fact.id)?.length)
  const counts = Object.fromEntries(['expected', 'valid_other', 'stale', 'wrong'].map(kind => [kind, [...verdict.values()].filter(value => value === kind).length]))
  report.scores = {
    recall: currentFacts.length ? +(hit.length / currentFacts.length).toFixed(3) : null, recalled: hit.length, current_expected: currentFacts.length,
    precision: index.length ? +((counts.expected + counts.valid_other) / index.length).toFixed(3) : null, verdicts: counts,
    changes: old.map(fact => ({id: fact.id, replaced_by: fact.replaced_by, status: fact.status, old_still_active: (matched.get(fact.id) ?? []).some(n => verdict.get(n) === 'stale'),
      new_recalled: !!matched.get(fact.replaced_by)?.length})),
  }
  report.missed = currentFacts.filter(fact => !matched.get(fact.id)?.length).map(fact => ({id: fact.id, category: fact.category, fact: fact.fact}))
  for (const [i, fact] of active.entries()) { fact.verdict = verdict.get(i + 1) ?? null; fact.matches = [...matched].filter(([, list]) => list.includes(i + 1)).map(([id]) => id) }
}
report.model = {calls: calls.length, by_lane: Object.fromEntries(['extraction', 'judge'].map(lane => { const rows = calls.filter(call => call.lane === lane)
  return [lane, {calls: rows.length, failed: rows.filter(row => !row.ok).length, input_tokens: rows.reduce((s, r) => s + (r.input_tokens ?? 0), 0), cached_tokens: rows.reduce((s, r) => s + (r.cached_tokens ?? 0), 0), output_tokens: rows.reduce((s, r) => s + (r.output_tokens ?? 0), 0)}] }))}
report.facts = facts
await appendUsage(Object.entries(report.model.by_lane).filter(([, row]) => row.calls).map(([lane, row]) => ({script: 'experiment-facts', label: values.label, as_of: asOf, side: 'facts', stage: lane,
  model: lane === 'judge' ? supportRoute.model : extraction.model, calls: row.calls, input_tokens: row.input_tokens, cached_tokens: row.cached_tokens, output_tokens: row.output_tokens})))
await mkdir(outDir, {recursive: true, mode: 0o700})
await writeFile(join(outDir, 'facts.json'), JSON.stringify(report, null, 2) + '\n', {mode: 0o600})
console.log(JSON.stringify({scores: report.scores ?? null, memories: report.memories, model: report.model, judge_failure: report.judge_failure ?? null}, null, 2))
console.log('Report (PRIVATE): ' + join(outDir, 'facts.json'))
