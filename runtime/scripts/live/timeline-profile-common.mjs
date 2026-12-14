/** Shared safety checks for the timeline/profile live scripts. They only ever touch a COPY of a data root. */
import {existsSync, realpathSync, statSync} from 'node:fs'
import {homedir} from 'node:os'
import {basename, dirname, isAbsolute, join, relative, resolve, sep} from 'node:path'

export const repo = realpathSync(resolve(import.meta.dirname, '../../..'))
export const fail = message => { console.error('ERROR', message); process.exit(2) }
export const inside = (child, parent) => { const path = relative(parent, child); return path === '' || (!!path && path !== '..' && !path.startsWith('..' + sep) && !isAbsolute(path)) }

/** Canonical path of a possibly not-yet-existing location: realpath of its nearest existing ancestor plus the rest. */
export function canonical(path) {
  let current = resolve(path); const rest = []
  while (!existsSync(current)) { rest.unshift(basename(current)); const parent = dirname(current); if (parent === current) break; current = parent }
  return join(realpathSync(current), ...rest)
}

export function checkedOut(path) {
  if (!path) fail('--out <directory outside the repository> is required')
  const out = canonical(path)
  if (inside(out, repo)) fail('--out must be outside the repository: reports contain private data')
  return out
}

/** The real data roots: the default and legacy roots plus whatever the loaded settings point at. */
export function realDataRoots(settings) {
  const home = homedir(), tilde = path => path.startsWith('~/') ? join(home, path.slice(2)) : path
  return [join(home, '.nova-personal-agent'), join(home, '.nova-audio-agent'),
    ...(settings ? [dirname(resolve(tilde(settings.blackboard_path))), dirname(resolve(tilde(settings.workspace_graph_path)))] : [])]
    .filter(path => existsSync(path)).map(path => realpathSync(path))
}

/** Data root: a copy only. Refuses the default roots, any configured data directory and anything inside the repository. */
export function checkedDataRoot(path, settings) {
  if (!path) fail('--data-root <copy of a data root> is required')
  const dataRoot = realpathSync(resolve(path))
  if (!statSync(dataRoot).isDirectory()) fail('--data-root must be a directory')
  // The ledger refuses a parent that is not owner-only, exactly like the product data root.
  if (process.platform !== 'win32' && (statSync(dataRoot).mode & 0o077)) fail('--data-root must be owner-only (chmod 700); copy with `cp -a`/`ditto` to keep permissions')
  if (realDataRoots(settings).some(real => inside(dataRoot, real) || inside(real, dataRoot))) fail('--data-root looks like (or contains) the real data root; copy it elsewhere first')
  if (inside(dataRoot, repo)) fail('--data-root must not be inside the repository')
  return dataRoot
}

/** Feishu host state lives next to the personal blackboard, exactly where the desktop composition keeps it. */
export const feishuStatePath = dataRoot => join(dataRoot, 'blackboard.sqlite.personal.json.feishu', 'state.json')

/**
 * The only lark-cli commands the live scripts may run: version, login status, and reading messages of an already
 * selected chat. Sending, login/logout, app setup, keychain migration and event subscriptions are refused.
 */
export function assertReadOnlyFeishu(args) {
  const list = Array.isArray(args) ? args : []
  if (list.length === 1 && list[0] === '--version') return 'version'
  if (list.length === 4 && list[0] === 'auth' && list[1] === 'status' && list.includes('--json') && list.includes('--verify')) return 'auth_status'
  if (list[0] === 'im' && list[1] === '+chat-messages-list') {
    const valued = new Set(['--as', '--chat-id', '--start', '--end', '--order', '--page-size', '--page-token', '--format']), seen = new Set()
    let ok = true
    for (let i = 2; i < list.length && ok; i++) {
      const flag = list[i]
      if (seen.has(flag)) ok = false
      else if (flag === '--no-reactions') seen.add(flag)
      else if (valued.has(flag) && typeof list[i + 1] === 'string' && !list[i + 1].startsWith('--')) { seen.add(flag); i++ }
      else ok = false
    }
    if (ok && list[list.indexOf('--as') + 1] === 'user' && seen.has('--chat-id')) return 'messages_list'
  }
  if (list.length === 7 && list[0] === 'api' && list[1] === 'GET' && /^\/open-apis\/im\/v1\/messages\/om_[A-Za-z0-9_-]+$/u.test(list[2]) && list.slice(3).join(' ') === '--as user --format json') return 'message_get'
  throw Object.assign(Error('read_only_feishu_command_refused'), {code: 'read_only_feishu_command_refused'})
}

/** Same mapping as the desktop composition's Feishu ingestBatch (production-composition.ts). */
export const feishuEvidenceInput = message => ({sourceId: message.source_id, locator: message.locator, text: message.raw_text, observedAt: message.observed_at, kind: 'im',
  ...(message.sender_id ? {im: {sender_type: message.sender_type, sender_id: message.sender_id, account_id: message.account_id, provider: 'feishu', message_id: message.message_id,
    chat_id: message.chat_id, recipient_id: message.recipient_id, sender_name: message.sender_name, ...(message.chat_type ? {chat_type: message.chat_type} : {}), ...(message.recipient_name ? {recipient_name: message.recipient_name} : {}), mention_ids: message.mention_ids, thread_id: message.thread_id,
    parent_id: message.parent_id, root_id: message.root_id, upper_message_id: message.upper_message_id, source_url: message.source_url, mention: message.mention,
    auto_capture: message.auto_capture}} : {}),
  ...(message.processing_consent ? {processingConsent: message.processing_consent} : {}), retentionUntil: message.retention_until, senderId: message.sender_id, accountId: message.account_id})

export function errorCode(error) {
  const code = typeof error?.classification === 'string' ? error.classification : typeof error?.code === 'string' ? error.code : error?.message
  return {name: error?.name ?? 'Error', code: typeof code === 'string' && /^[\w.:-]{1,80}$/u.test(code) ? code : 'unclassified'}
}

/** Connector failures are fixed product strings; anything that could carry an identifier or a body is withheld. */
export function safeReason(error) {
  const message = typeof error?.code === 'string' ? error.code : typeof error?.message === 'string' ? error.message : String(error)
  return message.length <= 120 && !/\n|o[cmu]_|@|https?:|\/Users\//u.test(message) ? message : errorCode(error).code
}

/**
 * `--as-of <date>`: run this same script again under the replay clock (as-of-clock.mjs), so the process and its ledger
 * worker see that moment as "now". A bare date means 18:00 local time that day. Returns the parsed moment when
 * already running under the clock; otherwise it re-executes and never returns.
 */
export async function underAsOf(value) {
  if (!value) return null
  const moment = /^\d{4}-\d{2}-\d{2}$/u.test(value) ? value + 'T18:00:00' : value
  if (!Number.isFinite(Date.parse(moment))) fail('--as-of must be a date (YYYY-MM-DD or ISO time)')
  if (process.env.NOVA_AS_OF === moment && process.env.NOVA_AS_OF_ACTIVE === '1') return moment
  const {spawnSync} = await import('node:child_process')
  const clock = join(import.meta.dirname, 'as-of-clock.mjs')
  const result = spawnSync(process.execPath, ['--import', clock, ...process.execArgv, process.argv[1], ...process.argv.slice(2)],
    {stdio: 'inherit', env: {...process.env, NOVA_AS_OF: moment, NOVA_AS_OF_ACTIVE: '1'}})
  process.exit(result.status ?? 1)
}

/**
 * Experiment cost ledger: when NOVA_USAGE_LEDGER names a file (outside the repository), every live script appends one
 * JSON line per stage it ran: {at, script, label, side, stage, model, calls, input_tokens, cached_tokens, output_tokens}.
 * experiment-usage.mjs prices the ledger. Appending never fails a run.
 */
export async function appendUsage(rows) {
  const path = process.env.NOVA_USAGE_LEDGER
  if (!path || !rows.length || inside(canonical(path), repo)) return
  const {appendFile} = await import('node:fs/promises')
  try { await appendFile(path, rows.map(row => JSON.stringify({at: new Date().toISOString(), ...row}) + '\n').join(''), {mode: 0o600}) } catch { /* the run itself stays valid */ }
}
