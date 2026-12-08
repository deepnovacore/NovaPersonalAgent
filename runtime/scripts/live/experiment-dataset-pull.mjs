/**
 * Pull the user's own Feishu IM and Feishu Mail into a fixed experiment directory, for offline quality and token
 * experiments on timeline/profile. Read-only lark-cli commands against the user's global lark-cli login.
 *
 *   node runtime/scripts/live/experiment-dataset-pull.mjs --out <dir outside the repo> [--days 90] [--only feishu|mail]
 *     [--lark-cli <path>] [--concurrency 4]
 *
 * Layout (all JSONL, one record per line, raw API objects kept under "raw"):
 *   manifest.json                      window, counts, failures, tool version
 *   feishu/chats.jsonl                 every chat the user is in (p2p, group, topic)
 *   feishu/messages/<chat_id>.jsonl    messages inside the window, oldest first
 *   mail/feishu/messages.jsonl         mail inside the window, with plain-text body
 *
 * The output contains private message text: it must stay outside the repository and is created owner-only (0700).
 * Re-running replaces the files of the sources it pulls. Console output is counts only.
 */
import {spawn} from 'node:child_process'
import {mkdir, writeFile, readFile, chmod, rm} from 'node:fs/promises'
import {join} from 'node:path'
import {parseArgs} from 'node:util'
import {fail, checkedOut} from './timeline-profile-common.mjs'

const {values} = parseArgs({options: {
  out: {type: 'string'}, days: {type: 'string', default: '90'}, only: {type: 'string'},
  'lark-cli': {type: 'string', default: 'lark-cli'}, concurrency: {type: 'string', default: '4'},
}})
const days = Number(values.days), concurrency = Number(values.concurrency)
if (!Number.isInteger(days) || days < 1 || days > 365) fail('--days must be 1..365')
if (!Number.isInteger(concurrency) || concurrency < 1 || concurrency > 8) fail('--concurrency must be 1..8')
if (values.only && !['feishu', 'mail'].includes(values.only)) fail('--only must be feishu or mail')
const out = checkedOut(values.out)
const end = new Date(), start = new Date(end.getTime() - days * 86_400_000)
const iso = date => date.toISOString().replace(/\.\d{3}Z$/, 'Z')

/** Runs one read-only lark-cli command and returns its parsed JSON body. */
function lark(args, {asUser = true} = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(values['lark-cli'], asUser ? [...args, '--as', 'user'] : args, {stdio: ['ignore', 'pipe', 'pipe']})
    const chunks = [], errors = []
    child.stdout.on('data', chunk => chunks.push(chunk))
    child.stderr.on('data', chunk => errors.push(chunk))
    child.on('error', reject)
    child.on('close', code => {
      const text = Buffer.concat(chunks).toString('utf8')
      let body
      try { body = JSON.parse(text) } catch { return reject(Error(`lark_cli_unparsable_exit_${code}`)) }
      if (body?.ok === false) return reject(Error('lark_cli_' + (body.error?.subtype ?? body.error?.type ?? 'error')))
      resolve(body)
    })
  })
}
const jsonl = rows => rows.map(row => JSON.stringify(row)).join('\n') + (rows.length ? '\n' : '')
const pool = async (items, worker) => {
  let next = 0
  await Promise.all(Array.from({length: Math.min(concurrency, items.length)}, async () => {
    while (next < items.length) { const item = items[next++]; await worker(item) }
  }))
}

await mkdir(out, {recursive: true, mode: 0o700})
await chmod(out, 0o700)
const status = await lark(['auth', 'status'], {asUser: false}).catch(() => null)
const selfId = status?.identities?.user?.openId ?? null
if (!selfId) fail('could not read the Feishu user open_id from `lark-cli auth status`')
// A partial re-run (--only) keeps the other sources' entries from the previous manifest.
const previous = values.only ? await readFile(join(out, 'manifest.json'), 'utf8').then(JSON.parse).catch(() => null) : null
const manifest = {
  version: 1, pulled_at: iso(end), window: {start: iso(start), end: iso(end), days},
  self: {feishu_open_id: selfId}, sources: {...previous?.sources},
  failures: (previous?.failures ?? []).filter(f => !f.source.startsWith(values.only === 'mail' ? 'mail' : 'feishu')),
}

if (values.only !== 'mail') {
  const chatsBody = await lark(['im', '+chat-list', '--types', 'p2p,group', '--page-size', '100', '--page-all', '--page-limit', '100', '--sort', 'active_time'])
  const chats = chatsBody.data?.chats ?? []
  const dir = join(out, 'feishu', 'messages')
  await rm(join(out, 'feishu'), {recursive: true, force: true})
  await mkdir(dir, {recursive: true, mode: 0o700})
  const counts = {}
  await pool(chats, async chat => {
    try {
      const body = await lark(['im', '+chat-messages-list', '--chat-id', chat.chat_id, '--start', iso(start), '--end', iso(end),
        '--order', 'asc', '--page-size', '50', '--page-all', '--page-limit', '1000', '--page-delay', '100', '--no-reactions'])
      const messages = (body.data?.messages ?? []).filter(m => !m.deleted)
      counts[chat.chat_id] = messages.length
      if (!messages.length) return
      await writeFile(join(dir, chat.chat_id + '.jsonl'), jsonl(messages.map(m => ({
        message_id: m.message_id, chat_id: chat.chat_id, created_at: m.create_time, updated_at: m.update_time,
        msg_type: m.msg_type, sender: {id: m.sender?.id ?? null, type: m.sender?.sender_type ?? null, name: m.sender?.name ?? null},
        is_self: !!selfId && m.sender?.id === selfId, text: m.content, raw: m,
      }))), {mode: 0o600})
    } catch (error) {
      manifest.failures.push({source: 'feishu', chat_id: chat.chat_id, reason: String(error.message).slice(0, 120)})
    }
  })
  await writeFile(join(out, 'feishu', 'chats.jsonl'), jsonl(chats.map(c => ({
    chat_id: c.chat_id, name: c.name, mode: c.chat_mode, external: c.external, messages: counts[c.chat_id] ?? 0, raw: c,
  }))), {mode: 0o600})
  const total = Object.values(counts).reduce((a, b) => a + b, 0)
  manifest.sources.feishu = {chats: chats.length, chats_with_messages: Object.values(counts).filter(Boolean).length, messages: total}
  console.log('feishu', JSON.stringify(manifest.sources.feishu))
}

if (values.only !== 'feishu') {
  const summaries = []
  let pageToken
  const filter = JSON.stringify({time_range: {start_time: iso(start), end_time: iso(end)}})
  do {
    const body = await lark(['mail', '+triage', '--max', '400', '--format', 'data', '--filter', filter, ...(pageToken ? ['--page-token', pageToken] : [])])
    summaries.push(...(body.messages ?? []))
    pageToken = body.has_more ? body.page_token : undefined
  } while (pageToken)
  const ids = [...new Set(summaries.map(s => s.message_id))]
  const bodies = []
  for (let i = 0; i < ids.length; i += 100) {
    try {
      const body = await lark(['mail', '+messages', '--html=false', '--message-ids', ids.slice(i, i + 100).join(',')])
      bodies.push(...(body.data?.messages ?? []))
    } catch (error) {
      manifest.failures.push({source: 'mail_feishu', batch: i / 100, reason: String(error.message).slice(0, 120)})
    }
  }
  const byId = new Map(summaries.map(s => [s.message_id, s]))
  const dir = join(out, 'mail', 'feishu')
  await rm(dir, {recursive: true, force: true})
  await mkdir(dir, {recursive: true, mode: 0o700})
  await writeFile(join(dir, 'messages.jsonl'), jsonl(bodies.sort((a, b) => Number(a.internal_date) - Number(b.internal_date)).map(m => ({
    message_id: m.message_id, thread_id: m.thread_id, created_at: m.date_formatted, internal_date: m.internal_date,
    folder: byId.get(m.message_id)?.folder ?? m.folder_id, from: m.head_from, to: m.to, subject: m.subject,
    is_self: byId.get(m.message_id)?.folder === 'SENT', text: m.body_plain_text, raw: m,
  }))), {mode: 0o600})
  manifest.sources.mail_feishu = {listed: ids.length, fetched: bodies.length}
  console.log('mail_feishu', JSON.stringify(manifest.sources.mail_feishu))
}

await writeFile(join(out, 'manifest.json'), JSON.stringify(manifest, null, 2) + '\n', {mode: 0o600})
console.log('failures', manifest.failures.length)
