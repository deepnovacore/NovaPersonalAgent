/**
 * Opt-in Timeline + Profile acceptance run on a COPY of a user data root, with the configured real models.
 *
 * PRIVATE OUTPUT: report.json / report.md and the work/ directory contain real message text, card prose and
 * profile prose. They may only be written outside this repository; never commit, paste or upload them.
 *
 *   node runtime/scripts/live/timeline-profile.mjs --data-root <copy> --out <dir outside repo> --label baseline
 *     [--only timeline|profile] [--timezone Asia/Shanghai] [--profile-batches 3] [--ledger workspace-graph.sqlite]
 *     [--dist <isolated runtime/dist>]
 *   node runtime/scripts/live/timeline-profile.mjs --compare <out>/baseline <out>/after [--out <dir outside repo>]
 *
 * Model settings and keys come from the process environment exactly as other live scripts read them
 * (optionally loaded from NOVA_LIVE_ENV_FILE); data paths from settings are never used, only --data-root.
 * Not registered in catalog.json: it needs a private data copy and is never part of the default `test:live`.
 */
import {AsyncLocalStorage} from 'node:async_hooks'
import {createHash} from 'node:crypto'
import {existsSync, realpathSync, statSync} from 'node:fs'
import {mkdir, readFile, readdir, writeFile} from 'node:fs/promises'
import {homedir} from 'node:os'
import {basename, dirname, isAbsolute, join, relative, resolve, sep} from 'node:path'
import {pathToFileURL} from 'node:url'
import {parseArgs} from 'node:util'
import {execFileSync} from 'node:child_process'
import {DatabaseSync} from 'node:sqlite'

const repo = realpathSync(resolve(import.meta.dirname, '../../..'))
const {values, positionals} = parseArgs({options: {
  'data-root': {type: 'string'}, out: {type: 'string'}, label: {type: 'string'}, only: {type: 'string'},
  timezone: {type: 'string'}, 'profile-batches': {type: 'string', default: '3'}, ledger: {type: 'string', default: 'workspace-graph.sqlite'},
  dist: {type: 'string'}, compare: {type: 'boolean'}, 'test-models': {type: 'string'},
}, allowPositionals: true})

const fail = message => { console.error('ERROR', message); process.exit(2) }
const inside = (child, parent) => { const path = relative(parent, child); return path === '' || (!!path && path !== '..' && !path.startsWith('..' + sep) && !isAbsolute(path)) }
/** Canonical path of a possibly not-yet-existing location: realpath of its nearest existing ancestor plus the rest. */
function canonical(path) {
  let current = resolve(path); const rest = []
  while (!existsSync(current)) { rest.unshift(basename(current)); const parent = dirname(current); if (parent === current) break; current = parent }
  return join(realpathSync(current), ...rest)
}
function checkedOut(path) {
  if (!path) fail('--out <directory outside the repository> is required')
  const out = canonical(path)
  if (inside(out, repo)) fail('--out must be outside the repository: reports contain private data')
  return out
}
const write = async (path, text) => { await mkdir(dirname(path), {recursive: true, mode: 0o700}); await writeFile(path, text, {mode: 0o600}) }

// ---------------------------------------------------------------- run mode
async function run() {
  if (!values['data-root']) fail('--data-root <copy of a data root> is required')
  if (!/^[A-Za-z0-9._-]{1,64}$/u.test(values.label ?? '')) fail('--label must be 1-64 characters of [A-Za-z0-9._-]')
  if (values.only && !['timeline', 'profile'].includes(values.only)) fail('--only must be timeline or profile')
  const batchesWanted = Number(values['profile-batches'])
  if (!Number.isInteger(batchesWanted) || batchesWanted < 1 || batchesWanted > 50) fail('--profile-batches must be 1..50')
  if (process.env.NOVA_LIVE_ENV_FILE && !values['test-models']) process.loadEnvFile(process.env.NOVA_LIVE_ENV_FILE)
  const timezone = values.timezone ?? Intl.DateTimeFormat().resolvedOptions().timeZone
  try { new Intl.DateTimeFormat('en-CA', {timeZone: timezone}) } catch { fail('--timezone is not a valid IANA time zone') }

  const dist = realpathSync(resolve(values.dist ?? join(import.meta.dirname, '../../dist')))
  const load = name => import(pathToFileURL(join(dist, 'src', name + '.js')).href)
  const [{loadSettings, resolveModelRoute, resolveSelectedModelConnection, resolveMemoryExtractionConnection}, {MemoryLedgerClient}, {SubstrateMemoryResource},
    {GatewayPersonalWriter}, {TimelineBrief}, {TimelineCache}, {timelineContextInputs, selectTimelineInputs}, {memoryEligibleForDiscovery},
    {SensitiveContentPolicy}, {observeOperation, currentUsageContext}, {configuredMemoryConsumers}] = await Promise.all([
    'config/config', 'memory-ledger/store-client', 'memory-substrate/resource', 'model/personal-writer', 'personal-agent/timeline-brief',
    'personal-agent/timeline-cache', 'personal-agent/timeline-inputs', 'memory/entry', 'memory/sensitivity', 'usage/context', 'memory/consumer'].map(load))

  // Data root: a copy only. Refuse the default roots, any configured data directory and anything inside the repository.
  const dataRoot = realpathSync(resolve(values['data-root']))
  if (!statSync(dataRoot).isDirectory()) fail('--data-root must be a directory')
  // The ledger refuses a parent that is not owner-only, exactly like the product data root.
  if (process.platform !== 'win32' && (statSync(dataRoot).mode & 0o077)) fail('--data-root must be owner-only (chmod 700); copy with `cp -a`/`ditto` to keep permissions')
  const home = homedir(), tilde = path => path.startsWith('~/') ? join(home, path.slice(2)) : path
  let settings
  if (!values['test-models']) { try { settings = loadSettings(process.env, true) } catch (error) { fail('settings could not be loaded (' + (error?.name ?? 'Error') + ')') } }
  const forbidden = [join(home, '.nova-personal-agent'), join(home, '.nova-audio-agent'),
    ...(settings ? [dirname(resolve(tilde(settings.blackboard_path))), dirname(resolve(tilde(settings.workspace_graph_path)))] : [])]
    .filter(path => existsSync(path)).map(path => realpathSync(path))
  if (forbidden.some(path => inside(dataRoot, path) || inside(path, dataRoot))) fail('--data-root looks like (or contains) the real data root; copy it elsewhere first')
  if (inside(dataRoot, repo)) fail('--data-root must not be inside the repository')
  const ledger = resolve(dataRoot, values.ledger)
  if (!inside(ledger, dataRoot) || !existsSync(ledger)) fail('ledger file not found inside --data-root: ' + values.ledger)
  const outRoot = checkedOut(values.out), outDir = join(outRoot, values.label), work = join(outDir, 'work')
  if (inside(outDir, dataRoot)) fail('--out must not be inside --data-root')

  const started = Date.now(), secrets = []
  const report = {version: 1, kind: 'timeline-profile-live', label: values.label, private_data: true,
    warning: 'Contains real message text and generated prose. Keep outside the repository; never commit or share.',
    status: 'running', started_at: new Date(started).toISOString(), provenance: await provenance(dist),
    config: {only: values.only ?? 'both', timezone, local_date: new Date().toLocaleDateString('en-CA', {timeZone: timezone}), data_root: dataRoot,
      ledger: relative(dataRoot, ledger), profile_batches: batchesWanted, gateway: values['test-models'] ? 'test-stub' : 'configured'},
    inputs: {}, timeline: null, profile: null, model: {calls: []}, unavailable: [], limitations: [
      'Timeline runs on a fresh state and an empty stage cache (equivalent to a first full synthesis); the copy\'s timeline files are not used or changed.',
      'Desktop file sources (directory scanner) are not assembled headless: timeline file inputs are always 0.',
      'Profile uses the direct writer path (see profile.path), not the scheduled SourceProcessingAgent task.',
      'Memory background extraction, consolidation and diaries are not started; no connector sync runs.',
    ]}
  const persist = () => write(join(outDir, 'report.json'), redact(JSON.stringify(report, null, 2), secrets) + '\n')

  // Model gateways, wrapped so every completion is recorded with its usage context, timing and tokens.
  const calls = report.model.calls, current = new AsyncLocalStorage(), phase = new AsyncLocalStorage()
  const onUsage = usage => { const call = current.getStore(); if (!call) return
    for (const [key, field] of [['input_tokens', 'inputTokens'], ['output_tokens', 'outputTokens'], ['reasoning_tokens', 'reasoningTokens'], ['cached_tokens', 'cachedTokens']]) if (typeof usage[field] === 'number') call[key] = usage[field] }
  const recorded = (inner, lane) => ({stream: request => inner.stream(request), async complete(request) {
    const context = {...currentUsageContext(), ...request.usage}
    const call = {seq: calls.length + 1, lane, phase: phase.getStore() ?? null, feature: context.feature ?? null, operation: context.operation ?? null,
      schema_keys: Object.keys(request.jsonSchema?.properties ?? {}).sort(), model: request.model, reasoning: request.reasoning ?? null,
      started_at: new Date().toISOString(), elapsed_ms: null, input_tokens: null, output_tokens: null, ok: true, error: null}
    calls.push(call); const t = performance.now()
    try { const response = await current.run(call, () => inner.complete(request)); call.finish_reason = response.finish_reason ?? null; return response }
    catch (error) { call.ok = false; call.error = errorCode(error); throw error }
    finally { call.elapsed_ms = Math.round(performance.now() - t) }
  }})
  let models
  if (values['test-models']) {
    const stub = await import(pathToFileURL(resolve(values['test-models'])).href)
    models = await stub.createTestModels({onUsage, dist})
    report.limitations.push('Self-test: deterministic local stub gateway, not a real model. Results say nothing about quality.')
  } else models = await configuredModels(settings, onUsage, load, {resolveModelRoute, resolveSelectedModelConnection, resolveMemoryExtractionConnection, configuredMemoryConsumers})
  secrets.push(...models.secrets ?? [])
  report.config.models = {support: models.support.label, extraction: models.extraction.label}
  if (models.blocked) { report.status = 'blocked'; report.failure = models.blocked; await persist(); console.error('BLOCKED', models.blocked); process.exitCode = 2; return }

  report.inputs.raw_evidence = rawEvidenceCensus(ledger, models.userPrefix)
  let memory
  try {
    memory = new SubstrateMemoryResource({client: new MemoryLedgerClient(ledger), userId: models.userId, gateway: recorded(models.extraction.gateway, 'extraction'),
      model: models.extraction.model, extractionFingerprint: models.extraction.fingerprint, sourceProcessingLlm: models.extraction.llm,
      personalMemoryEnabled: true, inputConsent: true, includeWorkspaceGraph: false, profileParticipantMessages: models.profileParticipantMessages === true,
      conversationProviders: models.conversationProviders ?? [], consolidation: {enabled: false}})
    if (memory.prefix !== models.userPrefix) throw Error('user_prefix_mismatch')
    await memory.open({deferBackground: true})
    await persist()
    if (values.only !== 'profile') await phase.run('timeline', () => timeline())
    if (values.only !== 'timeline') await phase.run('profile', () => profile())
    report.status = report.timeline?.status === 'failed' || report.profile?.status === 'failed' ? 'failed' : 'completed'
  } catch (error) {
    report.status = 'failed'; report.failure = errorCode(error); console.error('FAIL', report.failure)
  } finally {
    try { await memory?.close() } catch (error) { report.cleanup_error = errorCode(error) }
    report.model.by_stage = stageSummary(calls); report.model.totals = totals(calls)
    report.finished_at = new Date().toISOString(); report.elapsed_ms = Date.now() - started
    await persist(); await write(join(outDir, 'report.md'), redact(markdown(report), secrets))
    console.log(`Report (PRIVATE, keep outside the repository): ${join(outDir, 'report.json')}`)
    process.exitCode = report.status === 'completed' ? 0 : 1
  }

  async function timelineInputs() {
    // Same composition as PersonalAgentHost#timelineInputs on a fresh host: messages, profile sources and stated memories.
    const messages = await memory.timelineEvidence([])
    const external = await memory.profileSources()
    const retained = await memory.profileSources(external.map(input => input.id))
    const stated = []; let cursor
    for (let page = 0; page < 100; page++) {
      const result = await memory.list({...(cursor ? {cursor} : {}), limit: 100})
      const authorized = new Set(await memory.canProcessEvidenceMany([...new Set(result.entries.flatMap(entry => entry.evidence_refs ?? []))], 'extraction'))
      stated.push(...result.entries.filter(entry => memoryEligibleForDiscovery(entry) && entry.origin === 'stated' && entry.evidence_refs?.length && entry.evidence_refs.length <= 256 && entry.evidence_refs.every(id => authorized.has(id))))
      cursor = result.cursor; if (!cursor) break
    }
    const context = timelineContextInputs([], stated.slice(-16), [])
    return [...messages, ...retained.filter(entry => !messages.some(message => message.id === entry.id)).map(entry => ({id: entry.id, version: String(entry.version), kind: entry.source?.kind ?? 'memory', text: entry.content, observed_at: entry.observed_at ?? '', ...(entry.source?.relation ? {relation: entry.source.relation} : {})})), ...context]
  }

  async function timeline() {
    const t = Date.now(), inputs = await timelineInputs(), scrubber = new SensitiveContentPolicy()
    const count = rows => Object.fromEntries(['im', 'mail', 'calendar', 'file', 'memory'].map(kind => [kind, rows.filter(row => row.kind === kind).length]).concat([['other', rows.filter(row => !['im', 'mail', 'calendar', 'file', 'memory'].includes(row.kind)).length]]))
    const empty = inputs.filter(input => !input.text.trim()), sensitive = inputs.filter(input => input.text.trim() && scrubber.scrub('timeline', input.text).kind !== 'clean')
    const eligible = inputs.filter(input => input.text.trim() && scrubber.scrub('timeline', input.text).kind === 'clean'), live = eligible.filter(input => !input.history_only)
    const selected = selectTimelineInputs(live)
    report.inputs.timeline = {total: inputs.length, by_kind: count(inputs), live_by_kind: count(live), history_only: inputs.filter(input => input.history_only).length,
      dropped_before_model: {empty_text: empty.length, sensitive: sensitive.length, selection_cap: live.length - selected.length},
      truncated_to_4000_chars: live.filter(input => input.text.length > 4000).length, to_generator: selected.length, file_inputs_note: 'files require the desktop source scanner; always 0 here'}
    const workDir = join(work, 'timeline'); await mkdir(workDir, {recursive: true, mode: 0o700})
    const cache = new TimelineCache(join(workDir, 'timeline-cache.json')); await cache.open()
    const statePath = join(workDir, 'timeline.json')
    const writer = new GatewayPersonalWriter({gateway: recorded(models.support.gateway, 'support'), model: models.support.model})
    const brief = new TimelineBrief(statePath, observeOperation('timeline', writer.generateTimeline), () => {}, {cache})
    await brief.open()
    brief.update(inputs, report.config.local_date, timezone, {scope: 'local', allowed: true, legacy_refs: []})
    await brief.refresh({force: true})
    const snapshot = brief.snapshot()
    await brief.close(); await cache.flush()
    let state = null; try { state = JSON.parse(await readFile(statePath, 'utf8')) } catch { /* no generation was attempted */ }
    const diagnostics = state?.diagnostics ?? null
    report.timeline = {status: state?.failure ? 'failed' : snapshot.status === 'ready' ? 'completed' : snapshot.status, error: snapshot.error, failure: state?.failure ?? null,
      elapsed_ms: Date.now() - t, card_count: snapshot.cards.length,
      cards: snapshot.cards.map(card => ({id: card.id, kind: card.kind, category: card.category, status_label: card.status_label, title: card.title, why_now: card.why_now,
        anchor_basis: card.time?.anchor_basis ?? null, anchor_date: card.time?.anchor_date ?? null, temporal_kind: card.temporal?.kind ?? null,
        facts_count: card.facts.length, people_count: card.people.length, people: card.people.map(person => person.name),
        facts: card.facts.map(fact => ({label: fact.label, tone: fact.tone, text: fact.text})), refs_count: card.refs.length,
        sources: [...new Set((card.sources ?? []).map(source => source.type))]})),
      diagnostics, drops: dropSummary(diagnostics, snapshot.cards.length, report.inputs.timeline)}
    report.unavailable.push(...timelineUnavailable)
    console.log(`timeline: ${report.timeline.status}, ${snapshot.cards.length} cards from ${selected.length} inputs`)
    await persist()
  }

  async function profile() {
    const t = Date.now(), sources = await memory.profileSources()
    // Product batches are <=8 slices / <=16000 chars; the same bound is applied to the sampled profile sources.
    const batches = []; let batch = [], chars = 0
    for (const entry of sources) {
      if (batches.length >= batchesWanted) break
      if (batch.length && (batch.length >= 8 || chars + entry.content.length > 16000)) { batches.push(batch); batch = []; chars = 0; if (batches.length >= batchesWanted) break }
      batch.push(entry); chars += entry.content.length
    }
    if (batch.length && batches.length < batchesWanted) batches.push(batch)
    report.inputs.profile = {sources_total: sources.length, by_kind: Object.fromEntries([...new Set(sources.map(entry => entry.source?.kind ?? entry.origin))].map(kind => [kind, sources.filter(entry => (entry.source?.kind ?? entry.origin) === kind).length])),
      by_relation: Object.fromEntries([...new Set(sources.map(entry => entry.source?.relation ?? 'none'))].map(relation => [relation, sources.filter(entry => (entry.source?.relation ?? 'none') === relation).length])),
      batches: batches.length, batch_sizes: batches.map(rows => rows.length), entries_used: batches.flat().length}
    report.profile = {path: 'direct-writer', path_note: 'SourceProcessingAgent needs the scheduled task loop and a conversation agent driving source__process tool calls, which cannot be assembled headless. This run calls the same memory-bound writer methods the agent\'s compose step uses (sourceProcessingObserve per batch, then sourceProcessingProfile with all observations, no continuity, no understanding products, no publish).',
      status: 'running', batches: []}
    const signal = AbortSignal.timeout(1_200_000), authorize = async () => {}, observations = []
    for (const [index, rows] of batches.entries()) {
      const b = Date.now()
      try { const observed = await phase.run('profile.observe', () => memory.sourceProcessingObserve(rows, signal, authorize)); observations.push(...observed)
        report.profile.batches.push({index, entries: rows.length, observations: observed.length, elapsed_ms: Date.now() - b}) }
      catch (error) { report.profile.batches.push({index, entries: rows.length, error: errorCode(error), elapsed_ms: Date.now() - b}) }
      await persist()
    }
    report.profile.observations = {count: observations.length, by_kind: Object.fromEntries(['people', 'work', 'style'].map(kind => [kind, observations.filter(item => item.kind === kind).length])), items: observations.map(item => ({kind: item.kind, text: item.text, refs: item.refs.length}))}
    try {
      const entries = batches.flat()
      const draft = entries.length ? await phase.run('profile.generate', () => memory.sourceProcessingProfile(entries, signal, authorize, undefined, observations, undefined)) : {about: null, work: [], interests: []}
      report.profile.draft = {about_length: draft.about?.text.length ?? 0, about: draft.about?.text ?? null, about_refs: draft.about?.refs.length ?? 0,
        work: draft.work.map(item => ({title: item.title, text: item.text, refs: item.refs.length})), interests: draft.interests.map(item => ({text: item.text, refs: item.refs.length})),
        keywords: (draft.keywords ?? []).map(item => ({text: item.text, refs: item.refs.length}))}
      report.profile.counts = {about_length: report.profile.draft.about_length, work: draft.work.length, interests: draft.interests.length, keywords: (draft.keywords ?? []).length}
      report.profile.status = 'completed'
    } catch (error) { report.profile.status = 'failed'; report.profile.failure = errorCode(error) }
    report.profile.elapsed_ms = Date.now() - t
    report.unavailable.push({metric: 'profile drop reasons (observations rejected as one_off_task/reference_material/uncertain, sources classified out, claims rejected by the verifier)',
      reason: 'GatewayPersonalWriter filters these internally and returns only the kept items; the product would need to return per-stage counts (e.g. a diagnostics object from observeProfile/generateProfile) to report them.'})
    console.log(`profile: ${report.profile.status}, ${observations.length} observations from ${batches.length} batches`)
    await persist()
  }
}

const timelineUnavailable = [
  {metric: 'reason per input not selected by screening (timeline/select)', reason: 'selectTimelineTopics returns only kept topic refs; the model gives no per-input rejection reason. Needs a rejected-input reason in the select schema plus a diagnostics counter.'},
  {metric: 'reason for cards removed in review (review_removed)', reason: 'the review phase returns the revised card list only; per-card removal reasons are not part of the reply schema.'},
  {metric: 'cause of a compose/review attempt-0 validation failure that was repaired', reason: 'the writer retries silently; only the `.retry` call is visible here (model.by_stage). Exposing the first-attempt error class in diagnostics.stages would make it countable.'},
  {metric: 'cards removed by TimelineBrief#dropDuplicates after publish', reason: 'not counted in diagnostics; derived here as published - visible cards (post_publish_dedup_derived).'},
]
function dropSummary(diagnostics, visible, inputs) {
  if (!diagnostics) return null
  const stage = phaseName => { const totalsByReason = {}; for (const row of diagnostics.stages.filter(row => row.phase === phaseName)) for (const [reason, count] of Object.entries(row.dropped)) totalsByReason[reason] = (totalsByReason[reason] ?? 0) + count; return totalsByReason }
  const failed = {}; for (const row of diagnostics.failed_batches) failed[row.reason] = (failed[row.reason] ?? 0) + 1
  return {before_model: inputs.dropped_before_model, screening_not_selected_inputs: Math.max(0, diagnostics.input_count - diagnostics.selected_inputs), screening_reason: '不可得',
    compose: stage('compose'), review: stage('review'), failed_batches: failed, writer_folded_cards: diagnostics.cards_folded, folded_duplicate_inputs: diagnostics.duplicates_folded,
    stale_state_dropped: diagnostics.stale_state_dropped, host_dropped: diagnostics.host_dropped, post_publish_dedup_derived: Math.max(0, diagnostics.published - visible)}
}

async function configuredModels(settings, onUsage, load, config) {
  const [{buildModelRouteGateway}, {OpenAIModelGateway}, {RealClock}, {createLocalMemoryGateway}] = await Promise.all(['composition/assembly', 'model/model-gateway', 'core/clock', 'composition/realtime-assembly'].map(load))
  const clock = new RealClock(), secrets = []
  // Support lane: exactly buildAssembly's supportGateway/support_model selection.
  const route = config.resolveModelRoute(settings, 'support'), selected = config.resolveSelectedModelConnection(settings)
  let support
  if (route) { secrets.push(route.apiKey); support = route.missing ? null : {gateway: buildModelRouteGateway(route, {clock, protocol: settings.openai_compatible_protocol, onUsage}), model: route.model, label: {model: route.model, provider: route.provider}} }
  else if (selected?.apiKey?.trim() || selected?.provider === 'self-hosted') { secrets.push(selected.apiKey); support = {gateway: new OpenAIModelGateway({onUsage, baseUrl: selected.baseUrl, apiKey: selected.apiKey, allowAnonymous: selected.provider === 'self-hosted', clock}), model: settings.support_model, label: {model: settings.support_model, provider: selected.provider}} }
  // Memory/extraction lane: the local ledger composition in composeRealtime (gateway, model and extraction fingerprint).
  const extraction = config.resolveMemoryExtractionConnection(settings); secrets.push(extraction.apiKey)
  const userId = settings.memory_user_id, userPrefix = 'personal:' + createHash('sha256').update(userId).digest('hex') + ':'
  const result = {secrets, userId, userPrefix, profileParticipantMessages: settings.profile_participant_messages, conversationProviders: config.configuredMemoryConsumers(settings),
    support: support ?? {label: null}, extraction: {label: {model: extraction.model}}}
  if (!support) return {...result, blocked: 'missing_support_model_credential'}
  if (extraction.missing !== null || !extraction.apiKey.trim()) return {...result, blocked: 'missing_memory_extraction_credential'}
  result.extraction = {gateway: createLocalMemoryGateway({onUsage, baseUrl: extraction.baseUrl, apiKey: extraction.apiKey, clock}), model: extraction.model,
    fingerprint: createHash('sha256').update(extraction.baseUrl + '|' + extraction.model).digest('hex'), llm: {baseUrl: extraction.baseUrl, apiKey: extraction.apiKey}, label: {model: extraction.model}}
  return result
}

/** Raw rows by kind straight from the copy, to tell "no data" from "data not authorized for this extraction provider/user". */
function rawEvidenceCensus(path, prefix) {
  try {
    const db = new DatabaseSync(path, {readOnly: true})
    try {
      const rows = db.prepare("SELECT json_extract(payload_json,'$.source_kind') kind, substr(source_id,1,?)=? mine, count(*) n FROM memory_evidence GROUP BY kind, mine").all(prefix.length, prefix)
      const result = {this_user: {}, other_users: 0}
      for (const row of rows) { if (row.mine) result.this_user[row.kind ?? 'unknown'] = Number(row.n); else result.other_users += Number(row.n) }
      return result
    } finally { db.close() }
  } catch (error) { return {unavailable: errorCode(error)} }
}

async function provenance(dist) {
  const hash = createHash('sha256'), directory = join(dist, 'src')
  for (const file of (await readdir(directory, {recursive: true})).filter(file => file.endsWith('.js')).sort()) { hash.update(file); hash.update(await readFile(join(directory, file))) }
  const git = (...args) => { try { return execFileSync('git', args, {cwd: repo, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore']}).trim() } catch { return null } }
  return {script_sha256: createHash('sha256').update(await readFile(import.meta.filename)).digest('hex'), dist, dist_sha256: hash.digest('hex'),
    script_repo_revision: git('rev-parse', 'HEAD'), script_repo_dirty: (git('status', '--porcelain') ?? '').length > 0, node: process.version}
}

function errorCode(error) {
  const code = typeof error?.classification === 'string' ? error.classification : typeof error?.code === 'string' ? error.code : error?.message
  return {name: error?.name ?? 'Error', code: typeof code === 'string' && /^[\w.:-]{1,80}$/u.test(code) ? code : 'unclassified'}
}
const redact = (text, secrets) => secrets.filter(secret => typeof secret === 'string' && secret.length >= 8).reduce((value, secret) => value.replaceAll(secret, '[redacted]'), text)
function stageKey(call) { return `${call.phase ?? '-'} · ${call.feature ?? '-'}/${call.operation ?? '-'}${call.schema_keys.length ? ' [' + call.schema_keys.join(',') + ']' : ''}` }
function totals(calls) {
  const sum = key => calls.reduce((value, call) => value + (call[key] ?? 0), 0)
  return {calls: calls.length, failed: calls.filter(call => !call.ok).length, input_tokens: sum('input_tokens'), output_tokens: sum('output_tokens'), reasoning_tokens: sum('reasoning_tokens'),
    elapsed_ms: sum('elapsed_ms'), calls_without_token_usage: calls.filter(call => call.input_tokens === null).length}
}
function stageSummary(calls) {
  const groups = {}
  for (const call of calls) (groups[stageKey(call)] ??= []).push(call)
  return Object.fromEntries(Object.entries(groups).map(([key, rows]) => [key, {...totals(rows), errors: [...new Set(rows.filter(row => !row.ok).map(row => row.error.code))]}]))
}

// ---------------------------------------------------------------- human-readable report
function markdown(report) {
  const lines = [`# Timeline / Profile live report: ${report.label}`, '', '> PRIVATE: contains real message-derived text. Keep outside the repository.', '',
    `- status: ${report.status}${report.failure ? ' (' + report.failure.code + ')' : ''}`, `- local date: ${report.config.local_date} (${report.config.timezone})`,
    `- elapsed: ${Math.round((report.elapsed_ms ?? 0) / 1000)} s; model calls: ${report.model.totals?.calls ?? 0}, tokens in/out: ${report.model.totals?.input_tokens ?? 0}/${report.model.totals?.output_tokens ?? 0}`,
    `- models: support=${report.config.models?.support?.model ?? '-'}, extraction=${report.config.models?.extraction?.model ?? '-'}`, `- dist: ${report.provenance.dist_sha256.slice(0, 12)} (${report.provenance.dist})`, '']
  if (report.inputs.raw_evidence) lines.push(`Raw ledger evidence for this user: ${JSON.stringify(report.inputs.raw_evidence)}`, '')
  const t = report.timeline
  if (t) {
    lines.push('## Timeline', '', `Status ${t.status}; ${t.card_count} cards; inputs ${JSON.stringify(report.inputs.timeline.by_kind)}, to generator ${report.inputs.timeline.to_generator}.`, '')
    if (t.drops) lines.push('Drops: ' + '`' + JSON.stringify(t.drops) + '`', '')
    for (const [index, card] of t.cards.entries()) {
      lines.push(`### ${index + 1}. ${card.title}`, '', `${card.kind} · ${card.category}${card.status_label ? ' · ' + card.status_label : ''} · ${card.anchor_basis} ${card.anchor_date ?? '-'} · facts ${card.facts_count} · people ${card.people_count}${card.people.length ? ' (' + card.people.join(', ') + ')' : ''}`, '', `> ${card.why_now}`, '')
      for (const fact of card.facts) lines.push(`- **${fact.label || '-'}** [${fact.tone}] ${fact.text}`)
      lines.push('')
    }
  }
  const p = report.profile
  if (p) {
    lines.push('## Profile', '', `Status ${p.status} via ${p.path}; sources ${report.inputs.profile?.sources_total ?? 0}, batches ${report.inputs.profile?.batches ?? 0}, observations ${p.observations?.count ?? 0} ${JSON.stringify(p.observations?.by_kind ?? {})}.`, '')
    if (p.draft) {
      lines.push(`### About (${p.draft.about_length} chars)`, '', p.draft.about ?? '(none)', '', '### Work', '')
      for (const item of p.draft.work) lines.push(`- **${item.title}**: ${item.text}`)
      lines.push('', '### Interests', '', ...p.draft.interests.map(item => `- ${item.text}`), '', '### Keywords', '', ...p.draft.keywords.map(item => `- ${item.text}`), '')
    }
  }
  lines.push('## Model calls by stage', '', '| stage | calls | failed | in | out | ms |', '|---|---|---|---|---|---|')
  for (const [key, value] of Object.entries(report.model.by_stage ?? {})) lines.push(`| ${key} | ${value.calls} | ${value.failed} | ${value.input_tokens} | ${value.output_tokens} | ${value.elapsed_ms} |`)
  lines.push('', '## Not available', '', ...report.unavailable.map(item => `- ${item.metric}: ${item.reason}`), '', '## Limitations', '', ...report.limitations.map(item => `- ${item}`), '')
  return lines.join('\n')
}

// ---------------------------------------------------------------- compare mode
async function compare() {
  if (positionals.length !== 2) fail('usage: --compare <dirA|reportA.json> <dirB|reportB.json> [--out <dir outside repo>]')
  const read = async path => { const file = path.endsWith('.json') ? path : join(path, 'report.json'); return JSON.parse(await readFile(file, 'utf8')) }
  const [a, b] = await Promise.all(positionals.map(read))
  const delta = (x, y) => ({a: x ?? 0, b: y ?? 0, delta: (y ?? 0) - (x ?? 0)})
  const keyed = (x = {}, y = {}) => Object.fromEntries([...new Set([...Object.keys(x), ...Object.keys(y)])].sort().map(key => [key, delta(x[key], y[key])]))
  const flat = drops => { const result = {}; if (!drops) return result
    for (const [group, value] of Object.entries(drops)) if (value && typeof value === 'object') for (const [reason, count] of Object.entries(value)) result[group + '.' + reason] = count; else if (typeof value === 'number') result[group] = value
    return result }
  const texts = (report, field) => (report.profile?.draft?.[field] ?? []).map(item => field === 'work' ? item.title : item.text)
  const setDiff = (x, y) => ({added: y.filter(item => !x.includes(item)), removed: x.filter(item => !y.includes(item)), kept: y.filter(item => x.includes(item)).length})
  const distribution = (report, key) => { const result = {}; for (const card of report.timeline?.cards ?? []) result[card[key] || '-'] = (result[card[key] || '-'] ?? 0) + 1; return result }
  const result = {a: {label: a.label, status: a.status, local_date: a.config.local_date, dist: a.provenance.dist_sha256}, b: {label: b.label, status: b.status, local_date: b.config.local_date, dist: b.provenance.dist_sha256},
    warnings: [...(a.config.local_date !== b.config.local_date ? ['local_date differs: the 14-day window moved, inputs are not identical'] : []),
      ...(a.config.data_root !== b.config.data_root ? ['data_root differs'] : []), ...(a.config.gateway !== b.config.gateway ? ['gateway mode differs'] : [])],
    inputs: {timeline: keyed(a.inputs.timeline?.by_kind, b.inputs.timeline?.by_kind), to_generator: delta(a.inputs.timeline?.to_generator, b.inputs.timeline?.to_generator), profile_sources: delta(a.inputs.profile?.sources_total, b.inputs.profile?.sources_total)},
    timeline: {status: [a.timeline?.status ?? null, b.timeline?.status ?? null], cards: delta(a.timeline?.card_count, b.timeline?.card_count), by_kind: keyed(distribution(a, 'kind'), distribution(b, 'kind')),
      by_anchor_basis: keyed(distribution(a, 'anchor_basis'), distribution(b, 'anchor_basis')), drops: keyed(flat(a.timeline?.drops), flat(b.timeline?.drops)),
      titles: setDiff((a.timeline?.cards ?? []).map(card => card.title), (b.timeline?.cards ?? []).map(card => card.title))},
    model: {totals: keyed(a.model.totals, b.model.totals), by_stage: Object.fromEntries([...new Set([...Object.keys(a.model.by_stage ?? {}), ...Object.keys(b.model.by_stage ?? {})])].sort().map(key => [key, {calls: delta(a.model.by_stage?.[key]?.calls, b.model.by_stage?.[key]?.calls), input_tokens: delta(a.model.by_stage?.[key]?.input_tokens, b.model.by_stage?.[key]?.input_tokens), output_tokens: delta(a.model.by_stage?.[key]?.output_tokens, b.model.by_stage?.[key]?.output_tokens)}]))},
    profile: {status: [a.profile?.status ?? null, b.profile?.status ?? null], about_length: delta(a.profile?.draft?.about_length, b.profile?.draft?.about_length),
      observations: delta(a.profile?.observations?.count, b.profile?.observations?.count), work: setDiff(texts(a, 'work'), texts(b, 'work')), interests: setDiff(texts(a, 'interests'), texts(b, 'interests')), keywords: setDiff(texts(a, 'keywords'), texts(b, 'keywords'))},
    elapsed_ms: delta(a.elapsed_ms, b.elapsed_ms)}
  const changed = rows => Object.entries(rows).filter(([, value]) => value.delta !== 0).map(([key, value]) => `  - ${key}: ${value.a} -> ${value.b} (${value.delta > 0 ? '+' : ''}${value.delta})`)
  const lines = [`# Compare ${a.label} -> ${b.label}`, '', '> PRIVATE when card titles or profile text are present.', '', ...result.warnings.map(item => `- WARNING: ${item}`),
    `- timeline cards: ${result.timeline.cards.a} -> ${result.timeline.cards.b}; status ${result.timeline.status.join(' -> ')}`, ...changed(result.timeline.by_kind).map(line => line.replace('  - ', '  - kind ')),
    '- timeline drops (changed only):', ...changed(result.timeline.drops), `- card titles: +${result.timeline.titles.added.length} / -${result.timeline.titles.removed.length} / kept ${result.timeline.titles.kept}`,
    `- model totals: calls ${result.model.totals.calls?.a} -> ${result.model.totals.calls?.b}, input tokens ${result.model.totals.input_tokens?.a} -> ${result.model.totals.input_tokens?.b}, output tokens ${result.model.totals.output_tokens?.a} -> ${result.model.totals.output_tokens?.b}`,
    '- model calls by stage (changed only):', ...Object.entries(result.model.by_stage).filter(([, value]) => value.calls.delta || value.input_tokens.delta || value.output_tokens.delta).map(([key, value]) => `  - ${key}: calls ${value.calls.a} -> ${value.calls.b}, in ${value.input_tokens.a} -> ${value.input_tokens.b}, out ${value.output_tokens.a} -> ${value.output_tokens.b}`),
    `- profile: status ${result.profile.status.join(' -> ')}, about ${result.profile.about_length.a} -> ${result.profile.about_length.b} chars, observations ${result.profile.observations.a} -> ${result.profile.observations.b}`,
    ...['work', 'interests', 'keywords'].flatMap(field => [`  - ${field}: +${result.profile[field].added.length} / -${result.profile[field].removed.length} / kept ${result.profile[field].kept}`,
      ...result.profile[field].added.map(item => `    + ${item}`), ...result.profile[field].removed.map(item => `    - ${item}`)]),
    `- elapsed: ${result.elapsed_ms.a} -> ${result.elapsed_ms.b} ms`, '']
  console.log(lines.join('\n'))
  if (values.out) { const out = checkedOut(values.out), name = `compare-${a.label}-vs-${b.label}`; await write(join(out, name + '.json'), JSON.stringify(result, null, 2) + '\n'); await write(join(out, name + '.md'), lines.join('\n')); console.log('Compare written (PRIVATE):', join(out, name + '.md')) }
}

// Dispatch last, after every module-level constant above is initialized.
if (values.compare) await compare()
else await run()
