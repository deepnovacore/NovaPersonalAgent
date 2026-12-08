/**
 * PRIVATE owner review of the profile alone, item by item: the gold profile in a rail, the PC and phone profiles of
 * one or more runs beside it. Every output item is matched to the gold twice: by shared sources (the rule of the card
 * review, kept for continuity) and by meaning (the configured support model judges which gold items an output item
 * says the same thing as, and labels the ones it matches none of). The owner confirms, edits, re-tiers, drops or adds
 * gold items and overrides any judged match; the page saves the confirmed profile gold to <dataset>/gold/<date>.profile.json,
 * separate from the card gold so confirming the profile never marks a moment's cards confirmed.
 *
 *   node runtime/scripts/live/profile-review.mjs build --as-of 2026-11-15 --pc pf1-2026-11-15,v4-2026-11-15 --mobile v2-2026-11-15
 *     [--dataset <dir>] [--dist <runtime dist>] [--no-judge] [--call 小雨]
 *   node runtime/scripts/live/profile-review.mjs serve [--port 4206]
 *
 * Gold: gold/<date>.profile.json (confirmed here), else the draft's profile, else the confirmed card gold's profile.
 * The v1 profile gold (before the 12-06 profile redraft) is scored too when gold/backup-1206-profile holds it.
 * Judgements are cached by request digest under review-profile/<date>/judge, so a rebuild never pays twice.
 * Everything holds message text: it stays outside the repository and is never shared. Not registered in catalog.json.
 */
import {existsSync, readFileSync, readdirSync, realpathSync, statSync} from 'node:fs'
import {mkdir, readFile, writeFile} from 'node:fs/promises'
import {createHash} from 'node:crypto'
import {createServer} from 'node:http'
import {homedir} from 'node:os'
import {dirname, extname, join, resolve, sep} from 'node:path'
import {parseArgs} from 'node:util'
import {pathToFileURL} from 'node:url'
import {DatabaseSync} from 'node:sqlite'
import {fail, inside, repo, appendUsage} from './timeline-profile-common.mjs'

const {values, positionals} = parseArgs({allowPositionals: true, options: {
  dataset: {type: 'string', default: join(homedir(), 'nova-experiments/timeline-profile-dataset')}, 'as-of': {type: 'string'},
  pc: {type: 'string', default: ''}, mobile: {type: 'string', default: ''}, dist: {type: 'string'}, 'no-judge': {type: 'boolean', default: false},
  port: {type: 'string', default: '4206'}, call: {type: 'string', default: ''}}})
const dataset = realpathSync(resolve(values.dataset))
if (inside(dataset, repo)) fail('--dataset must be outside the repository')
const reviewRoot = join(dataset, 'review-profile')
const read = path => existsSync(path) ? JSON.parse(readFileSync(path, 'utf8')) : null
const save = async (path, text) => { await mkdir(dirname(path), {recursive: true, mode: 0o700}); await writeFile(path, text, {mode: 0o600}) }
const DATE = /^\d{4}-\d{2}-\d{2}$/u
const address = value => typeof value === 'string' ? value.replaceAll('{user}', values.call.trim() || '你')
  : Array.isArray(value) ? value.map(address) : value && typeof value === 'object' ? Object.fromEntries(Object.entries(value).map(([key, item]) => [key, address(item)])) : value
const labels = text => text.split(',').map(label => label.trim()).filter(Boolean)


// ---------------------------------------------------------------- build
async function build() {
  const date = values['as-of'] ?? fail('--as-of <YYYY-MM-DD> is required')
  if (!DATE.test(date)) fail('--as-of must be YYYY-MM-DD')
  const out = join(reviewRoot, date)
  await mkdir(out, {recursive: true, mode: 0o700})

  const jsonl = path => existsSync(path) ? readFileSync(path, 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line)) : []
  const chats = new Map(jsonl(join(dataset, 'feishu/chats.jsonl')).map(chat => [chat.chat_id, chat.name || (chat.mode === 'p2p' ? '单聊' : '群聊')]))
  const messages = new Map()
  for (const file of readdirSync(join(dataset, 'feishu/messages'))) for (const row of jsonl(join(dataset, 'feishu/messages', file)))
    messages.set(row.message_id, {chat: chats.get(row.chat_id) ?? '会话', who: row.is_self ? '我' : row.sender?.name || (row.sender?.type === 'app' ? '应用' : '某人'),
      self: row.is_self === true, bot: row.sender?.type === 'app', at: row.created_at, text: (row.text ?? '').slice(0, 400)})
  for (const row of jsonl(join(dataset, 'mail/feishu/messages.jsonl')))
    messages.set('mail:' + row.message_id, {chat: '邮件', who: row.from?.name || row.from?.mail_address || '', self: row.folder === 'SENT', bot: row.folder !== 'SENT',
      at: row.created_at, text: `【${row.subject ?? ''}】${(row.text ?? '').slice(0, 300)}`})

  // Gold: confirmed here, else the redrafted draft, else the card gold's profile; v1 for comparison.
  const confirmed = read(join(dataset, 'gold', `${date}.profile.json`)), draft = read(join(dataset, 'gold', `${date}.draft.json`))
  const cardGold = read(join(dataset, 'gold', `${date}.json`))
  const goldSource = confirmed ? 'confirmed' : draft?.profile_version >= 2 ? `draft-v${draft.profile_version}` : cardGold ? 'card-gold-v1' : 'draft-v1'
  const gold = (confirmed?.profile ?? (draft?.profile_version >= 2 ? draft.profile : cardGold?.profile ?? draft?.profile ?? [])).map(item => ({tier: 2, ...item}))
  const backup = join(dataset, 'gold', 'backup-1206-profile')
  const v1 = (read(join(backup, `${date}.json`)) ?? read(join(backup, `${date}.draft.json`)))?.profile ?? null

  const runs = []
  for (const label of labels(values.pc)) {
    const report = address(read(join(dataset, 'runs', label, 'report.json')))
    // --only profile runs keep the direct writer's draft; --only pipeline runs keep the product pipeline's.
    if (!report?.profile?.draft && !report?.pipeline?.draft) { console.error(`skip pc ${label}: no profile draft`); continue }
    runs.push({side: 'pc', label, status: report.profile?.status ?? report.pipeline?.status, items: pcItems(report), sources_total: report.inputs?.profile?.sources_total ?? null,
      calls: report.profile?.calls ? (report.profile.calls.observe ?? 0) + (report.profile.calls.final ?? 0) : report.pipeline ? pipelineCalls(label) : null})
  }
  for (const label of labels(values.mobile)) {
    const report = address(read(join(dataset, 'runs', label, 'mobile.json')))
    if (!report?.repository) { console.error(`skip mobile ${label}: no mobile.json`); continue }
    const usage = (report.usage ?? []).filter(row => ['observations', 'profile_compact'].includes(row.stage))
    runs.push({side: 'mobile', label, status: report.failure ?? 'completed', items: mobileItems(report), sources_total: report.coverage?.eligible_records ?? null, calls: usage.length})
  }

  // Meaning: one judgement per run, cached by digest.
  const judge = values['no-judge'] ? null : await judgeWith(join(out, 'judge'))
  for (const run of runs) {
    run.judged = judge ? await judge(run, gold, messages) : null
    run.score = {refs: refScore(gold, run.items), meaning: run.judged ? meaningScore(gold, run.items, run.judged) : null, refs_v1: v1 ? refScore(v1, run.items) : null}
  }

  const shown = new Set(gold.flatMap(item => item.refs))
  for (const run of runs) for (const item of run.items) for (const ref of pick(item.refs, messages)) shown.add(ref)
  const data = {date, generated_at: new Date().toISOString(), dates: readdirSync(reviewRoot).filter(name => DATE.test(name)).sort(),
    gold: {source: goldSource, model: draft?.model ?? null, items: gold}, v1_count: v1?.length ?? null,
    runs: runs.map(run => ({...run, items: run.items.map(item => ({...item, shown: pick(item.refs, messages), refs_total: item.refs.length}))})),
    sources: Object.fromEntries([...shown].filter(key => messages.has(key)).map(key => [key, messages.get(key)]))}
  const page = readFileSync(join(import.meta.dirname, 'profile-review.html'), 'utf8').replace('/*__DATA__*/null', JSON.stringify(data).replace(/</gu, '\\u003c'))
  await save(join(out, 'index.html'), page)
  const metrics = {date, gold: goldSource, gold_items: gold.length, gold_tier1: gold.filter(item => item.tier === 1).length, v1_items: v1?.length ?? null,
    runs: runs.map(run => ({side: run.side, label: run.label, status: run.status, items: run.items.length, sources_total: run.sources_total, calls: run.calls, ...run.score}))}
  await save(join(out, 'metrics.json'), JSON.stringify(metrics, null, 2) + '\n')
  console.log(`Profile review (PRIVATE): ${join(out, 'index.html')}`)
  console.log(JSON.stringify(metrics))

  function pcItems(report) {
    const pcKey = new Map(), root = report.config?.data_root, ledger = root ? join(root, report.config.ledger ?? 'workspace-graph.sqlite') : null
    if (ledger && existsSync(ledger)) {
      const db = new DatabaseSync(ledger, {readOnly: true})
      try {
        for (const row of db.prepare("SELECT id, json_extract(payload_json,'$.locator') locator FROM memory_evidence").all()) {
          const locator = String(row.locator ?? '')
          if (locator.startsWith('feishu://message/')) pcKey.set(row.id, decodeURIComponent(locator.slice(17)))
          else if (locator.startsWith('mail://')) pcKey.set(row.id, 'mail:' + decodeURIComponent(locator.slice(7)))
        }
      } finally { db.close() }
    }
    const keys = ids => [...new Set((Array.isArray(ids) ? ids : []).map(id => pcKey.get(id) ?? id))]
    // The pipeline draft cites {entry_id, version}; the direct writer's report flattens them to ref ids.
    const d = report.profile?.draft ?? report.pipeline.draft, ids = item => item.ref_ids ?? (item.refs ?? []).map(ref => ref.entry_id ?? ref)
    const aboutText = typeof d.about === 'string' ? d.about : d.about?.text ?? ''
    return [...(aboutText ? [{id: 'about', section: '关于', text: aboutText, refs: keys(d.about_ref_ids ?? ids(d.about ?? {}))}] : []),
      ...(d.work ?? []).map(item => ({id: item.id, section: '工作', text: `${item.title}：${item.text}`, refs: keys(ids(item))})),
      ...(d.interests ?? []).map(item => ({id: item.id, section: '兴趣', text: item.text ?? `${item.label}：${item.detail}`, refs: keys(ids(item))})),
      ...(d.keywords ?? []).map(item => ({id: item.id, section: '关键词', text: item.text, refs: keys(ids(item))}))]
  }
  function mobileItems(report) {
    const mobileKey = new Map((report.evidence ?? []).map(row => [row.evidence_id, row.message_id]))
    const keys = ids => [...new Set((Array.isArray(ids) ? ids : []).map(id => mobileKey.get(id) ?? id))]
    const entries = report.repository.entries ?? [], section = key => entries.find(entry => entry.kind === 'profile' && entry.key === key)
    const items = key => Array.isArray(section(key)?.items) ? section(key).items : []
    const about = section('about')
    return [...(about?.text ? [{id: 'about', section: '关于', text: about.text, refs: keys(about.evidence_ids)}] : []),
      ...items('work').map(item => ({id: item.id, section: '工作', text: `${item.title}：${item.text}`, refs: keys(item.refs ?? section('work').evidence_ids)})),
      ...items('interests').map(item => ({id: item.id, section: '兴趣', text: item.detail ? `${item.label}：${item.detail}` : item.label, refs: keys(item.refs ?? section('interests').evidence_ids)})),
      ...items('keywords').map(item => ({id: item.id, section: '关键词', text: item.text, refs: keys(item.refs ?? section('keywords').evidence_ids)}))]
  }
}

/** A pipeline label resumes across several invocations; its calls are the ledger's total for it. */
function pipelineCalls(label) {
  const path = join(dataset, 'usage-ledger.jsonl')
  if (!existsSync(path)) return null
  return readFileSync(path, 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line)).filter(row => row.label === label && row.side === 'pc').reduce((sum, row) => sum + (row.calls ?? 0), 0)
}

/** Sources shown for an item: its own messages first (they speak for the user), then the rest, at most 8. */
function pick(refs, messages) {
  const known = refs.filter(ref => messages.has(ref))
  return [...known.filter(ref => messages.get(ref).self), ...known.filter(ref => !messages.get(ref).self)].slice(0, 8)
}

/** The card review's rule: a gold item is covered when an output item shares one of its messages. */
function refScore(gold, items) {
  const overlaps = (a, b) => { const set = new Set(a ?? []); return (b ?? []).some(ref => set.has(ref)) }
  const covered = gold.filter(g => items.some(item => overlaps(g.refs, item.refs))), precise = items.filter(item => gold.some(g => overlaps(g.refs, item.refs)))
  return {recall: ratio(covered.length, gold.length), precision: ratio(precise.length, items.length), covered: covered.length, precise: precise.length}
}
const ratio = (n, d) => d ? Math.round(n / d * 1000) / 1000 : null

/** Sections that may stand for each other: 关于 only for 关于, keywords only for keywords; work, interests and style
 * pair with interests; style (the products write it as the about's second paragraph) pairs with the about. */
const PAIRS = [['兴趣', '工作'], ['兴趣', '风格'], ['关于', '风格']].map(pair => pair.sort().join())
const compatible = (a, b) => a === b || PAIRS.includes([a, b].sort().join())
function meaningScore(gold, items, judged) {
  const byId = new Map(gold.map(g => [g.id, g])), matched = new Map()
  for (const item of items) {
    const verdict = judged[item.id]
    for (const id of verdict?.gold ?? []) if (byId.has(id) && compatible(byId.get(id).section, item.section)) matched.set(id, [...(matched.get(id) ?? []), item.id])
  }
  const hit = items.filter(item => (judged[item.id]?.gold ?? []).some(id => byId.has(id) && compatible(byId.get(id).section, item.section)))
  const tier1 = gold.filter(g => g.tier === 1), sections = ['工作', '兴趣', '风格', '关键词', '关于']
  const verdicts = {}
  for (const item of items) { const v = judged[item.id]?.verdict ?? 'unjudged'; verdicts[v] = (verdicts[v] ?? 0) + 1 }
  return {recall: ratio(matched.size, gold.length), recall_tier1: ratio(tier1.filter(g => matched.has(g.id)).length, tier1.length), precision: ratio(hit.length, items.length),
    by_section: Object.fromEntries(sections.map(s => [s, {gold: gold.filter(g => g.section === s).length, covered: gold.filter(g => g.section === s && matched.has(g.id)).length,
      tier1: gold.filter(g => g.section === s && g.tier === 1).length, tier1_covered: gold.filter(g => g.section === s && g.tier === 1 && matched.has(g.id)).length,
      items: items.filter(item => item.section === s).length}])), verdicts}
}

const VERDICTS = ['match', 'extra', 'others', 'reply', 'one_off', 'bot', 'vague', 'wrong']
async function judgeWith(dir) {
  process.loadEnvFile(process.env.NOVA_LIVE_ENV_FILE ?? join(dataset, 'deepseek.env'))
  const dist = realpathSync(resolve(values.dist ?? join(import.meta.dirname, '../../dist')))
  const load = name => import(pathToFileURL(join(dist, 'src', name + '.js')).href)
  const [{loadSettings, resolveModelRoute}, {RealClock}, {buildModelRouteGateway}] = await Promise.all(['config/config', 'core/clock', 'composition/assembly'].map(load))
  const route = resolveModelRoute(loadSettings(process.env, true), 'support')
  if (!route || route.missing) fail('missing support model route')
  const usage = []
  const gateway = buildModelRouteGateway(route, {clock: new RealClock(), onUsage: value => usage.push({input_tokens: value.inputTokens, cached_tokens: value.cachedTokens, output_tokens: value.outputTokens})})
  const schema = {type: 'object', additionalProperties: false, required: ['items'], properties: {items: {type: 'array', items: {type: 'object', additionalProperties: false,
    required: ['id', 'gold', 'verdict'], properties: {id: {type: 'string'}, gold: {type: 'array', items: {type: 'string'}}, verdict: {type: 'string', enum: VERDICTS}, note: {type: 'string'}}}}}}
  const system = [
    '你在评测一份为「我」（消息里标为「我」的人）生成的画像。给你两份清单：标准答案条目 gold（id、栏目、层级、内容）和待评条目 items（id、栏目、内容、若干条依据消息）。',
    '对每个待评条目，判断它和哪些标准答案条目说的是同一件关于我的事（同一项职责、同一个兴趣方向、同一个关键词或其同义说法），把这些 gold id 放进 gold。',
    '- 只看意思，不看措辞；话题相近但说的不是同一件事不算。一个待评条目可以对应多条，也可以一条都不对应。',
    '- 栏目：关键词只对应关键词；工作和兴趣可以互相对应；风格（性格和做事方式）可以对应兴趣，也可以对应关于——关于里写到的性格和做事方式，命中所有说的是同一特点的风格条目。关于还对应关于。',
    '- verdict：对应到任一 gold 时填 match。一条都不对应时，从依据消息判断原因：extra＝确实是我的、有依据，只是标准答案没收；others＝把别人的工作或别人之间的讨论写成了我的；reply＝只靠我答复别人支撑；one_off＝一次性事务；bot＝来自机器人或系统通知；vague＝空泛，说不出具体是什么；wrong＝和依据不符。',
    '- note：一句话理由，不要抄消息原文。只输出 JSON。',
  ].join('\n')
  return async (run, gold, messages) => {
    const body = JSON.stringify({gold: gold.map(g => ({id: g.id, section: g.section, tier: g.tier, text: g.text})),
      items: run.items.map(item => ({id: item.id, section: item.section, text: item.text.slice(0, 900),
        sources: pick(item.refs, messages).slice(0, 6).map(ref => { const m = messages.get(ref); return `${m.who}${m.bot ? '（通知）' : ''}@${m.chat}: ${m.text.replace(/\s+/gu, ' ').slice(0, 160)}` })}))})
    const digest = createHash('sha256').update(route.model + '\n' + system + '\n' + body).digest('hex').slice(0, 24)
    const cached = read(join(dir, `${run.side}-${run.label}-${digest}.json`))
    if (cached) return cached
    const before = usage.length
    // A reply is read up to its first complete object; one malformed reply is asked again once.
    const first = text => { let depth = 0, quoted = false, escaped = false
      for (let i = text.indexOf('{'); i >= 0 && i < text.length; i++) { const c = text[i]
        if (quoted) { if (escaped) escaped = false; else if (c === '\\') escaped = true; else if (c === '"') quoted = false; continue }
        if (c === '"') quoted = true; else if (c === '{') depth++; else if (c === '}' && --depth === 0) return JSON.parse(text.slice(text.indexOf('{'), i + 1)) }
      return JSON.parse(text) }
    let parsed
    for (let attempt = 0; !parsed; attempt++) {
      const response = await gateway.complete({model: route.model, system, prompt: JSON.stringify({output_schema: schema}) + '\n\n' + body, jsonSchema: schema, timeoutSeconds: 600,
        usage: {feature: 'experiment', operation: 'profile-judge'}})
      try { parsed = first(response.text) } catch (error) { if (attempt) throw error }
    }
    const judged = Object.fromEntries(parsed.items.map(row => [row.id, {gold: row.gold, verdict: row.verdict, note: row.note ?? ''}]))
    const rows = usage.slice(before), sum = key => rows.reduce((total, row) => total + (row[key] ?? 0), 0)
    await appendUsage([{script: 'profile-review', label: run.label, as_of: values['as-of'], side: 'judge', stage: 'profile-judge', model: route.model, calls: rows.length,
      input_tokens: sum('input_tokens'), cached_tokens: sum('cached_tokens'), output_tokens: sum('output_tokens')}])
    await save(join(dir, `${run.side}-${run.label}-${digest}.json`), JSON.stringify(judged, null, 2))
    return judged
  }
}

// ---------------------------------------------------------------- serve
async function serve() {
  const types = {'.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json'}
  await mkdir(reviewRoot, {recursive: true, mode: 0o700})
  const root = realpathSync(reviewRoot)
  const server = createServer(async (request, response) => {
    const url = new URL(request.url, 'http://localhost'), send = (code, body, type = 'text/plain; charset=utf-8') => { response.writeHead(code, {'content-type': type, 'cache-control': 'no-store'}); response.end(body) }
    try {
      const api = url.pathname.match(/^\/api\/(state|gold)\/(\d{4}-\d{2}-\d{2})$/u)
      if (api) {
        const [, kind, date] = api, path = kind === 'gold' ? join(dataset, 'gold', `${date}.profile.json`) : join(root, date, 'state.json')
        if (request.method === 'GET') return existsSync(path) ? send(200, await readFile(path), types['.json']) : send(404, 'none')
        if (request.method !== 'PUT') return send(405, 'method')
        let body = ''
        for await (const chunk of request) { body += chunk; if (body.length > 20_000_000) return send(413, 'too large') }
        JSON.parse(body)
        await save(path, body)
        return send(200, 'saved')
      }
      if (request.method !== 'GET') return send(405, 'method')
      let path = join(root, decodeURIComponent(url.pathname))
      if (path !== root && !path.startsWith(root + sep)) return send(403, 'outside')
      if (existsSync(path) && statSync(path).isDirectory()) path = join(path, 'index.html')
      if (!existsSync(path)) {
        if (url.pathname === '/') return send(200, readdirSync(root).filter(name => DATE.test(name)).sort().map(name => `<p><a href="/${name}/">${name}</a></p>`).join(''), types['.html'])
        return send(404, 'not found')
      }
      send(200, await readFile(path), types[extname(path)] ?? 'application/octet-stream')
    } catch (error) { send(500, String(error?.message ?? error)) }
  })
  server.listen(Number(values.port), '127.0.0.1', () => console.log(`Profile review server (PRIVATE, local only): http://127.0.0.1:${values.port}/`))
}

if (positionals[0] === 'serve') await serve()
else if (positionals[0] === 'build') await build()
else fail('usage: profile-review.mjs build --as-of <date> --pc <labels> --mobile <labels> | serve')
