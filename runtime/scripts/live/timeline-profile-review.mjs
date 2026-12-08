/**
 * PRIVATE owner review of one experiment moment: the real PC page and the real phone page side by side, rendered from
 * the run's own cards under the replay clock, with the gold reference in a rail beside them. Picking a gold item
 * highlights the cards that share its sources on both sides; the owner confirms, rewrites or drops items, marks cards
 * outside the gold, and the page saves the confirmed gold to <dataset>/gold/<date>.json.
 *
 *   node runtime/scripts/live/timeline-profile-review.mjs build --as-of 2026-10-15 --run baseline-2026-10-15 [--mobile-run <label>] [--call 小雨]
 *     [--dataset <dir>] [--facts <facts.json>] [--rebuild-pc] [--skip-mobile]
 *   node runtime/scripts/live/timeline-profile-review.mjs serve [--port 4202]
 *
 * build reads <dataset>/runs/<run>/report.json (timeline-profile.mjs) and mobile.json (offline_profile_run_live_test.dart),
 * <dataset>/gold/<date>.json or <date>.draft.json, and writes <dataset>/review/<date>/: the page, the PC data file and
 * clock wrapper for the desktop card preview (built once into review/_pc), and the phone renders with their card
 * positions (clients/flutter/tool/card_preview.dart in review mode). serve serves <dataset>/review on 127.0.0.1 and
 * accepts the page's saves. Everything holds message text: it stays outside the repository and is never shared.
 */
import {existsSync, readFileSync, readdirSync, realpathSync, statSync} from 'node:fs'
import {mkdir, readFile, writeFile} from 'node:fs/promises'
import {createServer} from 'node:http'
import {homedir} from 'node:os'
import {dirname, extname, join, resolve, sep} from 'node:path'
import {parseArgs} from 'node:util'
import {execFileSync, spawnSync} from 'node:child_process'
import {pathToFileURL} from 'node:url'
import {DatabaseSync} from 'node:sqlite'
import {fail, inside, repo} from './timeline-profile-common.mjs'

const {values, positionals} = parseArgs({allowPositionals: true, options: {
  dataset: {type: 'string', default: join(homedir(), 'nova-experiments/timeline-profile-dataset')}, 'as-of': {type: 'string'}, run: {type: 'string'},
  facts: {type: 'string'}, 'rebuild-pc': {type: 'boolean', default: false}, 'skip-mobile': {type: 'boolean', default: false}, port: {type: 'string', default: '4202'}, call: {type: 'string', default: ''}, 'mobile-run': {type: 'string'}}})
const dataset = realpathSync(resolve(values.dataset))
if (inside(dataset, repo)) fail('--dataset must be outside the repository')
const reviewRoot = join(dataset, 'review')
const read = path => existsSync(path) ? JSON.parse(readFileSync(path, 'utf8')) : null
const save = async (path, text) => { await mkdir(dirname(path), {recursive: true, mode: 0o700}); await writeFile(path, text, {mode: 0o600}) }
const DATE = /^\d{4}-\d{2}-\d{2}$/u
/** Cards and profiles name their owner by {user}; the products swap in the form of address (--call), else 你, and so does the review. */
const address = value => typeof value === 'string' ? value.replaceAll('{user}', values.call.trim() || '你')
  : Array.isArray(value) ? value.map(address) : value && typeof value === 'object' ? Object.fromEntries(Object.entries(value).map(([key, item]) => [key, address(item)])) : value

if (positionals[0] === 'serve') await serve()
else if (positionals[0] === 'build') await build()
else fail('usage: timeline-profile-review.mjs build --as-of <date> --run <label> | serve')

// ---------------------------------------------------------------- build
async function build() {
  const date = values['as-of'] ?? fail('--as-of <YYYY-MM-DD> is required')
  if (!DATE.test(date)) fail('--as-of must be YYYY-MM-DD')
  const label = values.run ?? fail('--run <label under runs/> is required')
  const run = join(dataset, 'runs', label), out = join(reviewRoot, date)
  // --mobile-run <label> takes the phone side from another run (a phone label is kept across reruns so its checkpoints resume).
  const pc = address(read(join(run, 'report.json'))), mobile = address(read(join(dataset, 'runs', values['mobile-run'] ?? label, 'mobile.json')))
  if (!pc && !mobile) fail('no report.json or mobile.json in ' + run)
  const confirmed = read(join(dataset, 'gold', `${date}.json`)), gold = confirmed ?? read(join(dataset, 'gold', `${date}.draft.json`))
  const asOf = pc?.config?.as_of ?? mobile?.as_of ?? `${date}T18:00:00`
  await mkdir(out, {recursive: true, mode: 0o700})

  // Original messages, so both sides cite the same keys as the gold (feishu message id, or mail:<id>).
  const jsonl = path => existsSync(path) ? readFileSync(path, 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line)) : []
  const chats = new Map(jsonl(join(dataset, 'feishu/chats.jsonl')).map(chat => [chat.chat_id, chat.name || (chat.mode === 'p2p' ? '单聊' : '群聊')]))
  const messages = new Map()
  for (const file of readdirSync(join(dataset, 'feishu/messages'))) for (const row of jsonl(join(dataset, 'feishu/messages', file)))
    messages.set(row.message_id, {chat: chats.get(row.chat_id) ?? '会话', who: row.is_self ? '我' : row.sender?.name || (row.sender?.type === 'app' ? '应用' : '某人'), at: row.created_at, text: (row.text ?? '').slice(0, 600)})
  for (const row of jsonl(join(dataset, 'mail/feishu/messages.jsonl')))
    messages.set('mail:' + row.message_id, {chat: '邮件', who: row.from?.name || row.from?.mail_address || '', at: row.created_at, text: `【${row.subject ?? ''}】${(row.text ?? '').slice(0, 500)}`})
  const pcKey = new Map()
  const ledger = pc?.config?.data_root ? join(pc.config.data_root, pc.config.ledger ?? 'workspace-graph.sqlite') : null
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
  const mobileKey = new Map((mobile?.evidence ?? []).map(row => [row.evidence_id, row.message_id]))
  const keys = (ids, map) => [...new Set((Array.isArray(ids) ? ids : []).map(id => map.get(id) ?? id))]

  // PC: the report's cards and draft, drawn by the desktop card preview under the replay clock.
  const pcCards = (pc?.timeline?.cards ?? []).map(card => ({id: card.id, title: card.title, refs: keys(card.refs, pcKey)}))
  const draft = pc?.profile?.draft
  const pcProfile = draft ? [
    ...(draft.about ? [{id: 'about', section: '关于', text: draft.about, find: null, refs: keys(draft.about_ref_ids, pcKey)}] : []),
    ...(draft.work ?? []).map(item => ({id: item.id, section: '工作', text: `${item.title}：${item.text}`, find: item.title, refs: keys(item.ref_ids, pcKey)})),
    ...(draft.interests ?? []).map(item => ({id: item.id, section: '兴趣', text: item.text ?? `${item.label}：${item.detail}`, find: item.label, refs: keys(item.ref_ids, pcKey)})),
    ...(draft.keywords ?? []).map(item => ({id: item.id, section: '关键词', text: item.text, find: item.text, refs: keys(item.ref_ids, pcKey)}))] : []
  if (pc) {
    const strip = list => (list ?? []).map(({ref_ids, refs, ...item}) => item)
    await save(join(out, 'pc-data.json'), JSON.stringify({timeline: {cards: pc.timeline?.cards ?? [], opening: pc.timeline?.opening ?? ''},
      profile: draft ? {draft: {about: draft.about ?? '', work: strip(draft.work), interests: strip(draft.interests), keywords: strip(draft.keywords)}} : undefined}))
    await buildPc()
    // The desktop page reads `new Date()`: the wrapper moves the clock to the run's moment before the bundle loads.
    await save(join(out, 'pc.html'), `<!doctype html><html><head><meta charset="utf-8"><link rel="stylesheet" href="../_pc/entry.css">
<style>html,body{color-scheme:light!important;background:#F4F6F9!important}html,body{overflow:auto!important;height:auto!important}main.workbench{height:auto!important;overflow:visible!important}</style>
<script>(()=>{const R=Date,off=R.parse(${JSON.stringify(asOf)})-R.now(),now=()=>R.now()+off;class D extends R{constructor(...a){super(...(a.length?a:[now()]))}static now(){return now()}}window.Date=D})()</script>
</head><body><div id="root"></div><script type="module" src="../_pc/entry.js"></script></body></html>\n`)
  }

  // Phone: published repository entries, drawn by the real Flutter widgets with each card's position recorded.
  const entries = mobile?.repository?.entries ?? []
  const mobileCards = entries.filter(entry => entry.kind === 'timeline').map(entry => ({id: entry.key, title: entry.brief?.title ?? entry.text ?? '', refs: keys(entry.evidence_ids, mobileKey)}))
  const section = key => entries.find(entry => entry.kind === 'profile' && entry.key === key)
  const lines = key => String(section(key)?.text ?? '').split('\n').map(line => line.trim()).filter(Boolean)
  const split = line => { const at = line.search(/[：:]/u); return at > 0 && at <= 24 ? [line.slice(0, at), line.slice(at + 1)] : [line, ''] }
  const itemsOf = key => Array.isArray(section(key)?.items) ? section(key).items : null
  const mobileDraft = {about: section('about')?.text ?? '',
    work: itemsOf('work') ?? lines('work').map((line, i) => { const [title, text] = split(line); return {id: 'w' + i, title, text} }),
    interests: itemsOf('interests') ?? lines('interests').map((line, i) => { const [label, detail] = split(line); return {id: 'i' + i, label, detail} }),
    keywords: itemsOf('keywords') ?? String(section('keywords')?.text ?? '').split(/[、,，\n]/u).map(text => text.trim()).filter(Boolean).map((text, i) => ({id: 'k' + i, text}))}
  // Items carry their own sources; only a section published without items falls back to the whole section's.
  const sectionRefs = key => keys(section(key)?.evidence_ids, mobileKey)
  const mobileProfile = [
    ...(mobileDraft.about ? [{id: 'about', section: '关于', text: mobileDraft.about, find: null, refs: sectionRefs('about')}] : []),
    ...mobileDraft.work.map(item => ({id: item.id, section: '工作', text: `${item.title}：${item.text}`, find: item.title, refs: item.refs ? keys(item.refs, mobileKey) : sectionRefs('work')})),
    ...mobileDraft.interests.map(item => ({id: item.id, section: '兴趣', text: item.detail ? `${item.label}：${item.detail}` : item.label, find: item.label, refs: item.refs ? keys(item.refs, mobileKey) : sectionRefs('interests')})),
    ...mobileDraft.keywords.map(item => ({id: item.id, section: '关键词', text: item.text, find: item.text, refs: item.refs ? keys(item.refs, mobileKey) : sectionRefs('keywords')}))]
  let manifest = read(join(out, 'mobile', 'manifest.json'))
  if (mobile && !values['skip-mobile']) {
    const data = join(out, 'mobile-data.json')
    await save(data, JSON.stringify({timeline: {entries: entries.filter(entry => entry.kind === 'timeline'), opening: mobile.repository?.opening ?? null}, profile: {draft: mobileDraft}}))
    const result = spawnSync('flutter', ['test', '--no-pub', 'tool/card_preview.dart'], {cwd: join(repo, 'clients/flutter'), encoding: 'utf8',
      env: {...process.env, NOVA_PREVIEW_OUT: join(out, 'mobile'), NOVA_PREVIEW_DATA: data, NOVA_PREVIEW_AS_OF: asOf, NOVA_PREVIEW_REVIEW: '1'}})
    if (result.status !== 0) fail('phone render failed:\n' + (result.stdout + result.stderr).split('\n').slice(-30).join('\n'))
    manifest = read(join(out, 'mobile', 'manifest.json'))
  }

  // Facts and tokens for the other tabs.
  const factsPath = values.facts ? resolve(values.facts) : latest('facts.json')
  const facts = factsPath ? read(factsPath) : null
  const usage = spawnSync(process.execPath, [join(import.meta.dirname, 'experiment-usage.mjs'), '--json'], {encoding: 'utf8', env: process.env})
  const costs = usage.status === 0 ? JSON.parse(usage.stdout) : null
  const tokens = {
    pc: Object.entries(pc?.model?.by_stage ?? {}).map(([key, row]) => ({stage: key.split(' · ').at(-1).replace(/ \[.*\]$/u, ''), calls: row.calls, input: row.input_tokens, cached: row.cached_tokens ?? null, output: row.output_tokens})),
    mobile: [...(mobile?.usage ?? []).reduce((map, row) => { const sum = map.get(row.stage) ?? {stage: row.stage, calls: 0, input: 0, cached: 0, output: 0}
      sum.calls++; sum.input += row.input_tokens ?? 0; sum.cached += row.cached_tokens ?? 0; sum.output += row.output_tokens ?? 0; return map.set(row.stage, sum) }, new Map()).values()],
    costs: costs ? Object.fromEntries(Object.entries(costs.by_run).filter(([name]) => name.endsWith(' ' + label) || name.endsWith(' ' + date))) : null,
    total: costs?.total ?? null,
  }

  const cited = new Set([...(gold?.cards ?? []), ...(gold?.profile ?? []), ...pcCards, ...mobileCards, ...pcProfile, ...mobileProfile].flatMap(item => item.refs ?? []))
  const data = {
    date, as_of: asOf, run: label, generated_at: new Date().toISOString(), dates: readdirSync(reviewRoot).filter(name => DATE.test(name)).sort(),
    status: {pc: pc ? {status: pc.status, cards: pcCards.length, failed_batches: pc.timeline?.diagnostics?.failed_batches ?? [], profile_sources: pc.inputs?.profile?.sources_total ?? null} : null,
      mobile: mobile ? {failure: mobile.failure, cards: mobileCards.length, records: mobile.coverage?.eligible_records ?? null} : null},
    gold: gold ? {confirmed: !!confirmed, model: gold.model, cards: gold.cards ?? [], profile: gold.profile ?? []} : null,
    pc: pc ? {cards: pcCards, profile: pcProfile} : null, mobile: mobile ? {cards: mobileCards, profile: mobileProfile, manifest} : null,
    facts: facts ? {label: facts.label, scores: facts.scores, facts: facts.facts ?? [], missed: facts.missed ?? [], expected: read(join(dataset, 'conversations/life_facts.json')) ?? []} : null,
    tokens,
    sources: Object.fromEntries([...cited].filter(key => messages.has(key)).map(key => [key, messages.get(key)])),
  }
  const page = readFileSync(join(import.meta.dirname, 'timeline-profile-review.html'), 'utf8').replace('/*__DATA__*/null', JSON.stringify(data).replace(/</gu, '\\u003c'))
  await save(join(out, 'index.html'), page)
  const metrics = {date, run: label, mobile_run: values['mobile-run'] ?? label, gold: confirmed ? 'confirmed' : gold ? 'draft' : null,
    cards: {pc: pc ? score(gold?.cards, pcCards) : null, mobile: mobile ? score(gold?.cards, mobileCards) : null},
    profile: {pc: pc ? score(gold?.profile, pcProfile) : null, mobile: mobile ? score(gold?.profile, mobileProfile) : null}}
  await save(join(out, 'metrics.json'), JSON.stringify(metrics, null, 2) + '\n')
  console.log(`Review (PRIVATE): ${join(out, 'index.html')}  cards pc/mobile/gold ${pcCards.length}/${mobileCards.length}/${gold?.cards?.length ?? 0}` +
    `, profile ${pcProfile.length}/${mobileProfile.length}/${gold?.profile?.length ?? 0}, sources ${Object.keys(data.sources).length}`)
  console.log(JSON.stringify(metrics))
}

/**
 * Gold metrics by shared sources (the review page's rule): a gold item is covered when some output item cites at least
 * one of its messages; an output item is precise when it covers some gold item.
 */
function score(goldItems, items) {
  if (!goldItems) return null
  const overlaps = (a, b) => { const set = new Set(a ?? []); return (b ?? []).some(ref => set.has(ref)) }
  const covered = goldItems.filter(g => items.some(item => overlaps(g.refs, item.refs)))
  const must = goldItems.filter(g => g.must_report), matched = items.filter(item => goldItems.some(g => overlaps(g.refs, item.refs)))
  const ratio = (n, d) => d ? Math.round(n / d * 1000) / 1000 : null
  return {gold: goldItems.length, covered: covered.length, recall: ratio(covered.length, goldItems.length), items: items.length, precise: matched.length,
    precision: ratio(matched.length, items.length), must_report: must.length, must_missed: must.filter(g => !covered.includes(g)).map(g => g.id)}
}

function latest(name) {
  const found = readdirSync(join(dataset, 'runs')).map(dir => join(dataset, 'runs', dir, name)).filter(existsSync)
  return found.sort((a, b) => statSync(b).mtimeMs - statSync(a).mtimeMs)[0] ?? null
}

/** The desktop card preview as a static bundle, shared by every reviewed moment. */
async function buildPc() {
  const target = join(reviewRoot, '_pc')
  if (existsSync(join(target, 'entry.js')) && !values['rebuild-pc']) return
  // A worktree has no node_modules of its own; the main checkout's are the same lockfile.
  const common = dirname(execFileSync('git', ['rev-parse', '--path-format=absolute', '--git-common-dir'], {cwd: repo, encoding: 'utf8'}).trim())
  const esbuild = [repo, common].map(root => join(root, 'node_modules/esbuild/lib/main.js')).find(existsSync) ?? fail('esbuild not found; run npm ci in the main checkout')
  const {build: bundle} = await import(pathToFileURL(esbuild).href)
  await bundle({entryPoints: [join(repo, 'clients/desktop/scripts/card-preview/entry.tsx')], bundle: true, format: 'esm', outdir: target, jsx: 'automatic', logLevel: 'warning',
    nodePaths: [join(common, 'node_modules')], loader: {'.png': 'dataurl', '.svg': 'dataurl', '.webp': 'dataurl', '.woff2': 'dataurl'},
    define: {'process.env.NODE_ENV': '"production"', PREVIEW_DEFAULT_DATA: '"file"'}})
}

// ---------------------------------------------------------------- serve
async function serve() {
  const types = {'.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.png': 'image/png'}
  await mkdir(reviewRoot, {recursive: true, mode: 0o700})
  const root = realpathSync(reviewRoot)
  const server = createServer(async (request, response) => {
    const url = new URL(request.url, 'http://localhost'), send = (code, body, type = 'text/plain; charset=utf-8') => { response.writeHead(code, {'content-type': type, 'cache-control': 'no-store'}); response.end(body) }
    try {
      // The page's saves: its working state, and the confirmed gold.
      const api = url.pathname.match(/^\/api\/(state|gold)\/(\d{4}-\d{2}-\d{2})$/u)
      if (api) {
        const [, kind, date] = api, path = kind === 'gold' ? join(dataset, 'gold', `${date}.json`) : join(root, date, 'state.json')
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
  server.listen(Number(values.port), '127.0.0.1', () => console.log(`Review server (PRIVATE, local only): http://127.0.0.1:${values.port}/`))
}
