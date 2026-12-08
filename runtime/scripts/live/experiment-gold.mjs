/**
 * Opt-in: the configured support model drafts a gold reference for one moment of a private experiment dataset, for the
 * owner to confirm: which Timeline cards should exist (with importance and "must report" items such as approvals and
 * incidents) and what the profile should say. Every item cites original message ids, so the review page can match the
 * PC and phone cards against it by shared sources.
 *
 *   node runtime/scripts/live/experiment-gold.mjs --dataset <dir outside repo> --as-of 2026-10-15
 *
 * Reads the dataset directly (not a product root): Timeline from the last 14 days of IM and mail, profile from the last
 * 30 days. Writes <dataset>/gold/<as-of>.draft.json (0600). PRIVATE. Not registered in catalog.json.
 */
import {existsSync, readFileSync, readdirSync, realpathSync} from 'node:fs'
import {mkdir, writeFile} from 'node:fs/promises'
import {homedir} from 'node:os'
import {dirname, join, resolve} from 'node:path'
import {createHash} from 'node:crypto'
import {pathToFileURL} from 'node:url'
import {parseArgs} from 'node:util'
import {fail, inside, repo, errorCode, appendUsage} from './timeline-profile-common.mjs'

const {values} = parseArgs({options: {dataset: {type: 'string', default: join(homedir(), 'nova-experiments/timeline-profile-dataset')}, 'as-of': {type: 'string'}, dist: {type: 'string'},
  // --only cards redrafts the cards and keeps the profile of the existing draft (no request spent on it); --only profile
  // the other way round.
  only: {type: 'string'}}})
if (values.only && !['cards', 'profile'].includes(values.only)) fail('--only takes cards or profile')
const asOfText = values['as-of'] ?? fail('--as-of <YYYY-MM-DD> is required')
const asOf = Date.parse(/^\d{4}-\d{2}-\d{2}$/u.test(asOfText) ? asOfText + 'T18:00:00' : asOfText)
if (!Number.isFinite(asOf)) fail('--as-of must be a date')
const dataset = realpathSync(resolve(values.dataset))
if (inside(dataset, repo)) fail('--dataset must be outside the repository')
process.loadEnvFile(process.env.NOVA_LIVE_ENV_FILE ?? join(dataset, 'deepseek.env'))
const dist = realpathSync(resolve(values.dist ?? join(import.meta.dirname, '../../dist')))
const load = name => import(pathToFileURL(join(dist, 'src', name + '.js')).href)
const [{loadSettings, resolveModelRoute}, {RealClock}, {buildModelRouteGateway}] = await Promise.all(['config/config', 'core/clock', 'composition/assembly'].map(load))
const route = resolveModelRoute(loadSettings(process.env, true), 'support')
if (!route || route.missing) fail('missing support model route')
const usage = []
const gateway = buildModelRouteGateway(route, {clock: new RealClock(), onUsage: value => usage.push({input_tokens: value.inputTokens, cached_tokens: value.cachedTokens, output_tokens: value.outputTokens})})

const DAY = 86_400_000
const jsonl = path => existsSync(path) ? readFileSync(path, 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line)) : []
const chats = new Map(jsonl(join(dataset, 'feishu/chats.jsonl')).map(chat => [chat.chat_id, chat.name || (chat.mode === 'p2p' ? '单聊' : '群聊')]))
const rows = []
for (const file of readdirSync(join(dataset, 'feishu/messages'))) for (const row of jsonl(join(dataset, 'feishu/messages', file))) {
  const at = Date.parse(row.created_at), text = (row.text ?? '').trim()
  if (!Number.isFinite(at) || at > asOf || at < asOf - 30 * DAY || text.length < 2 || /^\[(Image|Sticker|Video call)/u.test(text)) continue
  rows.push({key: row.message_id, at, chat: chats.get(row.chat_id) ?? '会话', who: row.is_self ? '我' : row.sender?.name || (row.sender?.type === 'app' ? '应用' : '某人'), self: row.is_self === true, text,
    chatId: row.chat_id, app: row.sender?.type === 'app'})
}
for (const row of jsonl(join(dataset, 'mail/feishu/messages.jsonl'))) {
  const at = Number(row.internal_date) || Date.parse(row.created_at)
  if (row.folder === 'DRAFT' || !Number.isFinite(at) || at > asOf || at < asOf - 30 * DAY) continue
  rows.push({key: 'mail:' + row.message_id, at, chat: '邮件', who: row.from?.name || row.from?.mail_address || '', self: row.folder === 'SENT', text: `【${row.subject ?? ''}】${row.text ?? ''}`, mail: true})
}
rows.sort((a, b) => a.at - b.at)
const stamp = at => new Date(at).toLocaleString('sv-SE').slice(0, 16)
const lines = list => list.map(row => `[${row.n}] ${stamp(row.at)} #${row.chat} ${row.who}: ${row.text.replace(/\s+/gu, ' ')}`).join('\n')
rows.forEach((row, i) => { row.n = i + 1 })
const recent = rows.filter(row => row.at >= asOf - 14 * DAY)
// Profile gold v2 reads what can speak about me (the profile rules below): people's messages in single chats and in chats
// where I wrote in the window, and the mail I sent. Bot and system notices and chats I never wrote in are left out.
const spoke = new Set(rows.filter(row => row.self && row.chatId).map(row => row.chatId))
const direct = new Set(readFileSync(join(dataset, 'feishu/chats.jsonl'), 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line)).filter(chat => chat.mode === 'p2p').map(chat => chat.chat_id))
const profileRows = rows.filter(row => row.mail ? row.self : !row.app && (spoke.has(row.chatId) || direct.has(row.chatId)))
const today = stamp(asOf).slice(0, 10)

// Every answer is kept under <dataset>/gold/.cache by request digest: a run that fails late (a merge after paid chunks)
// resumes from the chunks it already paid for.
async function ask(system, body, schema) {
  const prompt = JSON.stringify({output_schema: schema}) + '\n\n' + body
  const cache = join(dataset, 'gold', '.cache', createHash('sha256').update(route.model + '\n' + system + '\n' + prompt).digest('hex') + '.json')
  if (existsSync(cache)) return JSON.parse(readFileSync(cache, 'utf8'))
  const response = await gateway.complete({model: route.model, system, prompt, jsonSchema: schema, timeoutSeconds: 600,
    usage: {feature: 'experiment', operation: 'gold'}})
  const value = JSON.parse(response.text)
  await mkdir(dirname(cache), {recursive: true, mode: 0o700})
  await writeFile(cache, JSON.stringify(value), {mode: 0o600})
  return value
}
const refs = {type: 'array', items: {type: 'integer'}}
const cardSchema = {type: 'object', additionalProperties: false, required: ['cards'], properties: {cards: {type: 'array', items: {type: 'object', additionalProperties: false,
  required: ['title', 'why', 'kind', 'importance', 'must_report', 'refs'], properties: {title: {type: 'string'}, why: {type: 'string'}, kind: {type: 'string', enum: ['attention', 'progress', 'insight']},
    importance: {type: 'integer', enum: [1, 2, 3]}, must_report: {type: 'boolean'}, must_report_reason: {type: 'string'}, refs}}}}}
const profileSchema = {type: 'object', additionalProperties: false, required: ['profile'], properties: {profile: {type: 'array', items: {type: 'object', additionalProperties: false,
  required: ['section', 'text', 'tier', 'refs'], properties: {section: {type: 'string', enum: ['关于', '工作', '兴趣', '风格', '关键词']}, text: {type: 'string'}, tier: {type: 'integer', enum: [1, 2]}, refs}}}}}

const cardSystem = [
  `你在为「我」（消息里标为「我」的人）整理一份时间线的标准答案。今天是 ${today}。下面是我近 14 天的飞书消息与邮件，每条以 [编号] 开头。`,
  '列出今天打开时间线时应该看到的卡片：每张卡是一件值得我知道的事（进展、需要我处理或决定的事、值得留意的变化），不是一条消息。',
  '- title：一句话说清这件事现在的状态；why：为什么现在值得我看（一句）。',
  '- kind：attention＝需要我行动或决定；progress＝事情有了进展或结果；insight＝值得知道的变化或信息。',
  '- importance：3＝今天必须看到，2＝应该看到，1＝有也行。',
  '- must_report：只给真正不能漏的事——有人在等我审批或回复、事故或告警正在影响业务、我的截止日期临近、直接点名要我做的事；给出 must_report_reason。大多数卡不是必报。',
  '- refs：支撑这张卡的消息编号，尽量完整，至少 1 条。',
  '不要为纯闲聊、重复的机器人通知、与我无关且无后续的群消息出卡。宁可把同一件事的多条消息合成一张卡。',
  // The owner's judgements of this dataset (12-05). They apply to the reference answer only, never to the product.
  '- 集群调度通知：作业开始运行、排队、正常结束（COMPLETED、退出码 0）、清理完成都是噪音，不出卡；运行失败、超时、被取消、被抢占、内存不足的作业，每个作业一张卡。',
  '- 归属：卡片写的事必须是我自己在做、被要求做，或直接影响到我的。来源全是别人之间的讨论（我既没发言也没被直接 @）时不出卡，即使话题和我的项目相关。',
  '- 我答复别人：我回答别人的问题、提供信息或表示确认，本身重要性很低，不单独出卡；只有我在答复里作了决定或承诺时才出卡，并按决定或承诺来写。',
  '只输出 JSON。',
].join('\n')
const profileSystem = [
  `你在为「我」（消息里标为「我」的人）写一份画像的标准答案，截至 ${today}，依据是近 30 天的飞书消息与邮件，每条以 [编号] 开头。`,
  '画像描述「我」本人，写给本人看：用第二人称「你」或省略主语，任何条目里都不要出现第一人称「我」。',
  '- 关于：分 2–3 段，段与段之间用换行（\\n）分开：第一段是身份和主要职责；第二段是性格和做事方式；第三段（可选）是近期的重心。每段 1–3 句。',
  '- 工作：负责或参与的事，每条一件，写职责和做法。',
  '- 兴趣：关注的话题和偏好，不只是技术方向，也包括产品观、审美、工具习惯；消息里有工作以外的兴趣也写。',
  '- 风格：性格和做事方式，每条一个特点，例如决策方式、推进事情的节奏、对质量或细节的要求、给反馈和分派工作的方式。不写口头禅、说话长短、语气这类表达习惯。只能从本人自己发的消息里看出，写具体表现，不写空泛的形容词。',
  '- 关键词：若干短词，每条一个。',
  '画像不要全是工作：风格和兴趣要和工作一样认真写。',
  '只写有消息依据的内容，别人的工作不要写成我的；refs 给出依据的消息编号。',
  // The owner's judgements of this dataset (12-06), the profile reading of the three card rules. Reference answer only, never the product.
  '- 本人参与：工作条目写的是我自己在推进、负责、被指派或做决定的事，依据里要有我自己发的消息，或直接 @ 我、发给我的要求。',
  '- 不归属他人讨论：来源全是别人之间的讨论（我既没发言也没被直接 @）时不写，即使话题和我的项目相关；机器人通知（集群作业、告警等）本身不构成画像，除非我在处理。',
  '- 我答复别人低权重：我只是回答别人的问题、提供信息或表示确认，不足以说明那是我的工作；要有我主动推进、决定、承诺或多天反复参与才写成工作条目。只靠答复支撑的内容最多作为兴趣或关键词的弱依据。',
  '- 持续性：画像写持续的职责、方向和偏好；一次性事务（办一次手续、处理一次报销）不写成工作条目，除非它在多天里反复出现。',
  '- tier：1＝核心，别人读我的画像必须知道；2＝次要，有也行。工作最多 10 条（tier 1 不超过 5 条），兴趣最多 8 条，风格 4–6 条（tier 1 不超过 3 条），关键词最多 12 个（每个是短词），关于 1 条（tier 1）。',
  '- refs：每条给 3–10 个最能支撑它的消息编号，优先我自己发的消息；风格只引用我自己发的消息。',
  '只输出 JSON。',
].join('\n')

const draft = {version: 1, kind: 'timeline-profile-gold-draft', private_data: true, as_of: new Date(asOf).toISOString(), local_date: today, model: route.model,
  inputs: {timeline_messages: recent.length, profile_messages: profileRows.length}, cards: [], profile: [], usage}
const byN = new Map(rows.map(row => [row.n, row.key]))
const keys = list => [...new Set((list ?? []).map(n => byN.get(n)).filter(Boolean))]
/** Windows larger than one request are read in time-ordered chunks; a final request merges the chunk candidates. */
const CHUNK_CHARS = 240_000
function chunks(list) {
  const out = []; let part = [], size = 0
  for (const row of list) { const length = row.text.length + 40; if (part.length && size + length > CHUNK_CHARS) { out.push(part); part = []; size = 0 } part.push(row); size += length }
  if (part.length) out.push(part)
  return out
}
const mergeNote = '下面不是原始消息，而是分段整理出的候选条目（JSON），refs 为原始消息编号。把重复或同一件事的候选合并为一条，refs 取并集，保持同样的输出格式；不要新增候选里没有依据的内容。只输出 JSON。'
async function drafted(system, list, schema, field) {
  const parts = chunks(list)
  draft.inputs[field + '_chunks'] = parts.length
  if (parts.length === 1) return (await ask(system, lines(parts[0]), schema))[field]
  const candidates = (await Promise.all(parts.map(part => ask(system, lines(part), schema)))).flatMap(value => value[field])
  return (await ask(system + '\n' + mergeNote, JSON.stringify({candidates}), schema))[field]
}
const previousDraft = values.only ? JSON.parse(readFileSync(join(dataset, 'gold', `${today}.draft.json`), 'utf8')) : null
const [cards, profile] = await Promise.allSettled([values.only === 'profile' ? Promise.resolve(null) : drafted(cardSystem, recent, cardSchema, 'cards'),
  values.only === 'cards' ? Promise.resolve(null) : drafted(profileSystem, profileRows, profileSchema, 'profile')])
if (values.only === 'profile') { draft.cards = previousDraft.cards; draft.profile_version = 4 }
else if (cards.status === 'fulfilled') draft.cards = cards.value.map((card, i) => ({id: `g${i + 1}`, ...card, refs: keys(card.refs)}))
else draft.cards_failure = errorCode(cards.reason)
if (values.only === 'cards') draft.profile = previousDraft.profile
else if (profile.status === 'fulfilled') draft.profile = profile.value.map((item, i) => ({id: `p${i + 1}`, ...item, refs: keys(item.refs)}))
else draft.profile_failure = errorCode(profile.reason)
const sum = key => usage.reduce((total, row) => total + (row[key] ?? 0), 0)
await appendUsage([{script: 'experiment-gold', label: today, as_of: draft.as_of, side: 'gold', stage: 'draft', model: route.model, calls: usage.length,
  input_tokens: sum('input_tokens'), cached_tokens: sum('cached_tokens'), output_tokens: sum('output_tokens')}])
await mkdir(join(dataset, 'gold'), {recursive: true, mode: 0o700})
const out = join(dataset, 'gold', `${today}.draft.json`)
await writeFile(out, JSON.stringify(draft, null, 2) + '\n', {mode: 0o600})
console.log(JSON.stringify({as_of: today, inputs: draft.inputs, cards: draft.cards.length, must_report: draft.cards.filter(card => card.must_report).length, profile: draft.profile.length,
  failures: [draft.cards_failure, draft.profile_failure].filter(Boolean), usage}))
console.log('Gold draft (PRIVATE): ' + out)
