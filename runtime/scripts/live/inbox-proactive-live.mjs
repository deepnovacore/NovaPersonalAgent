/**
 * Inbox / proactive end-to-end acceptance on a real, fully isolated NearSide host.
 *
 * Runs the headless server entry in this process (gateway, Space admin and the production composition) with every data
 * path and the lark-cli config inside --root (HOME stays real only for the user's own `gh` login), then drives it as the
 * local desktop would:
 *   GitHub   bind a private fixture repo, open an issue and a PR, comment on the PR, see the cards land in the inbox.
 *   Feishu   read one confirmed test group as the user; a test bot @-mentions the user there; the card lands and waits
 *            for confirmation (no auto run).
 *   Proactive  bind the Feishu bot private chat as the notification channel and force one proactive message
 *            (NEARSIDE_DEV_PROACTIVE); the phone joined to this root's test Space receives it through the Space.
 *
 * Every step is checkpointed in <root>/run/inbox-proactive.checkpoint.json and is skipped on a rerun once done; every
 * external write carries the run id (issue title, branch, comment marker, Feishu idempotency key), so a rerun after a
 * crash finds what it already made instead of making it twice. `--fresh` starts a new run id (new issue, PR, message).
 *
 * Preconditions (once per root, by the user): `nearside-server space create/invite` with HOME=<root> and a phone joined;
 * the test bot's app bound in <credentials>/config/lark-cli (`lark-cli config init --app-secret-stdin` there).
 * The Feishu user authorization runs here: the script prints the verification URL and waits.
 *
 * node scripts/live/inbox-proactive-live.mjs --root ~/.nearside-live/inbox-proactive --repo OWNER/NAME \
 *   --chat-id oc_xxx [--fresh] [--phone-confirmed] [--retry-interrupted] [--only github|feishu|proactive]
 *
 * Refuses a public repo, a chat that is not a group named as a test group, and a checkpoint made for another
 * destination. Fixtures (issues, PRs, branches, the isolated root) are left for the user to remove.
 */
import {execFile} from 'node:child_process'
import {existsSync, lstatSync, mkdirSync, readFileSync, realpathSync, writeFileSync} from 'node:fs'
import {createRequire} from 'node:module'
import {homedir} from 'node:os'
import {dirname, join, relative, resolve, isAbsolute} from 'node:path'
import {fileURLToPath} from 'node:url'
import {parseArgs, promisify} from 'node:util'
import {randomUUID} from 'node:crypto'
import {createConnection} from 'node:net'

const exec = promisify(execFile)
const here = dirname(fileURLToPath(import.meta.url)), runtime = resolve(here, '../..')
// Strict parsing: an unknown flag, `--only=x` spelling or a missing value is caught here, before any external write.
const {values: args} = parseArgs({options: {root: {type: 'string'}, repo: {type: 'string'}, 'chat-id': {type: 'string'}, only: {type: 'string', multiple: true},
  fresh: {type: 'boolean'}, 'phone-confirmed': {type: 'boolean'}, 'retry-interrupted': {type: 'boolean'}, diagnose: {type: 'boolean'}, 'push-test': {type: 'boolean'}}})
const option = name => args[name.slice(2)]
const flag = name => args[name.slice(2)] === true
const env = process.env
const root = resolve(option('--root') ?? env.NEARSIDE_LIVE_INBOX_ROOT ?? join(homedir(), '.nearside-live/inbox-proactive'))
const repo = option('--repo') ?? env.NEARSIDE_LIVE_INBOX_REPO, chatId = option('--chat-id') ?? env.NEARSIDE_LIVE_INBOX_CHAT_ID, only = option('--only')?.[0]
// Given twice, the later value would win silently: one flow, named once, or none.
if (args.only !== undefined && (args.only.length !== 1 || !['github', 'feishu', 'proactive'].includes(args.only[0]))) { console.error(`--only takes one of github, feishu or proactive, once; got ${JSON.stringify(args.only)}`); process.exit(2) }const phoneConfirmed = flag('--phone-confirmed') || env.NEARSIDE_LIVE_PHONE_CONFIRMED === '1'
if (!repo || !/^[\w.-]+\/[\w.-]+$/u.test(repo) || !chatId?.startsWith('oc_')) {
  console.error('usage: --root DIR --repo OWNER/NAME --chat-id oc_xxx [--fresh] [--phone-confirmed] [--only github|feishu|proactive]\n(or NEARSIDE_LIVE_INBOX_ROOT / _REPO / _CHAT_ID, NEARSIDE_LIVE_PHONE_CONFIRMED=1)'); process.exit(2)
}
// The catalogue runner hands in its own report path (outside --root, by design); everything else stays inside.
const runDir = join(root, 'run'), checkpointFile = join(runDir, 'inbox-proactive.checkpoint.json'), reportFile = env.NOVA_LIVE_MODULE_REPORT ?? join(runDir, 'inbox-proactive.report.json')
// The in-process host also reads process.env: nothing inherited may point it at a real store, Space or credential.
const realHome = homedir()
for (const key of Object.keys(process.env)) if (/^(NOVA_|NEARSIDE_|BLACKBOARD|MEMORY_|LARKSUITE_|FEISHU_|SERVER_PORT$)/u.test(key)) delete process.env[key]
// HOME stays real: the host's GitHub source uses the user's own `gh` login, by design.
const saved = existsSync(checkpointFile) && !flag('--fresh') ? JSON.parse(readFileSync(checkpointFile, 'utf8')) : null
// A checkpoint belongs to one repo and one chat: its issue/PR numbers must never be reused on another destination.
if (saved && (saved.repo !== repo || saved.chat_id !== chatId)) { console.error(`REFUSE: checkpoint is for ${saved.repo} / ${saved.chat_id}; use --fresh for a new destination`); process.exit(2) }
const state = {...(saved ?? {version: 1, run_id: new Date().toISOString().slice(0, 10).replaceAll('-', '') + '-' + randomUUID().slice(0, 6), steps: {}}), repo, chat_id: chatId}
const persist = () => writeFileSync(checkpointFile, JSON.stringify(state, null, 2) + '\n', {mode: 0o600})
const marker = `nearside-live:${state.run_id}`
const report = {version: 1, module: 'inbox-proactive', synthetic: true, layer: 'end-to-end',
  coverage: ['headless server entry in-process', 'GitHub issue/PR/comment polling into the inbox', 'Feishu user read of one group, bot @-mention admission without auto run', 'Feishu bot private-chat notification', 'NearSide route to a phone in the test Space'],
  run_id: state.run_id, started_at: new Date().toISOString(), root, repo, chat_id: chatId, checks: [], status: 'running'}
const log = (...args) => console.log(`[${new Date().toISOString().slice(11, 19)}]`, ...args)
const wait = async (label, check, timeoutMs = 180_000, everyMs = 3000) => {
  const until = Date.now() + timeoutMs
  for (let next = 0; Date.now() < until; await new Promise(r => setTimeout(r, everyMs))) {
    const value = await check(); if (value) return value
    if (Date.now() > next) { log('WAIT', label); next = Date.now() + 20_000 }
  }
  throw Error('timeout_' + label)
}
/** Runs once per run id; a rerun returns the recorded result. */
async function step(name, body, {sends = false} = {}) {
  if (state.steps[name]?.done) { log('SKIP', name, '(checkpoint)'); report.checks.push(name); return state.steps[name].data }
  // A step that sends without its own idempotency key may already have sent before an interruption.
  if (sends && state.steps[name]?.started_at && !flag('--retry-interrupted')) throw Error(`pending_interrupted_${name}: 上次在发送途中中断，先确认飞书/手机是否已收到；要再发一次，带 --retry-interrupted 重跑`)
  log('STEP', name)
  if (sends) { state.steps[name] = {started_at: new Date().toISOString()}; persist() }
  const data = await body()
  state.steps[name] = {done: true, at: new Date().toISOString(), data: data ?? null}; persist()
  report.checks.push(name); log('PASS', name)
  return data
}

// --- Isolation: every path the host resolves must live under --root. Printed before anything starts. ---
const {composeEnvironment, ensureHome, ensureDataDefaults} = await import(resolve(runtime, '../server-cli/src/home.mjs'))
const home = join(root, '.nearside-server')
const environment = composeEnvironment(home, {PATH: process.env.PATH, HOME: root, NEARSIDE_SERVER_HOME: home, NEARSIDE_DEV_PROACTIVE: '1', TERM: process.env.TERM ?? 'dumb'})
const credentialRoot = join(environment.BLACKBOARD_PATH + '.personal.json.feishu', 'credentials')
const paths = Object.fromEntries(Object.entries({...environment, FEISHU_CREDENTIAL_ROOT: credentialRoot})
  .filter(([key, value]) => /PATH$|ROOT$|CONFIG$|TELEMETRY$|FILE$|^HOME$/u.test(key) && key !== 'PATH' && typeof value === 'string' && value))
console.log('Resolved paths:'); for (const [key, value] of Object.entries(paths)) console.log(`  ${key}=${value}`)
console.log(`  (report)=${reportFile}`)
// Lexical and real: a symlink anywhere on the way may not lead out of the root.
const present = path => { try { lstatSync(path); return true } catch { return false } }
const real = path => { let at = path; while (!present(at) && dirname(at) !== at) at = dirname(at); return join(realpathSync(at), relative(at, path)) }
const realRoot = real(root)
const outside = Object.entries({...paths, CHECKPOINT: checkpointFile, WORKSPACES: join(root, 'workspaces', repo.split('/')[1]), SOURCES: join(root, 'sources', 'acceptance-notes'), PHONE_SOURCES: join(root, 'sources', 'phone-leg-x')}).filter(([, value]) => [relative(root, value), relative(realRoot, real(value))].some(rel => rel.startsWith('..') || isAbsolute(rel)))
if (outside.length) { console.error('REFUSE: paths outside --root:', outside.map(([key]) => key).join(', ')); process.exit(2) }
const port = Number(environment.SERVER_PORT)
if (port === 19876) { console.error('REFUSE: the isolated root must use its own SERVER_PORT, not the default 19876'); process.exit(2) }
const busy = await new Promise(done => { const socket = createConnection({host: '127.0.0.1', port}, () => { socket.destroy(); done(true) }); socket.on('error', () => done(false)) })
if (busy) { console.error(`REFUSE: port ${port} is in use; stop the isolated gateway first (it holds the same data root)`); process.exit(2) }
mkdirSync(runDir, {recursive: true, mode: 0o700})
ensureHome(home); ensureDataDefaults(home, environment)
// Proactive needs grounded material; local folder sources exist only with the knowledge module (isolated root's own file).
{ const file = environment.CAPABILITIES_CONFIG, config = JSON.parse(readFileSync(file, 'utf8'))
  if (config.modules?.knowledge?.enabled !== true) { config.modules = {...config.modules, knowledge: {...config.modules?.knowledge, enabled: true}}; writeFileSync(file, JSON.stringify(config, null, 2) + '\n', {mode: 0o600}) } }
report.paths = paths

// --- Isolated lark-cli, exactly as the host runs it (bot identity of the test app). ---
const lark = async args => {
  const {stdout} = await exec('lark-cli', args, {cwd: credentialRoot, maxBuffer: 4 << 20, timeout: 60_000, env: {PATH: process.env.PATH, HOME: credentialRoot, USERPROFILE: credentialRoot,
    XDG_CONFIG_HOME: join(credentialRoot, 'config'), LARKSUITE_CLI_CONFIG_DIR: join(credentialRoot, 'config', 'lark-cli'), LARKSUITE_CLI_LOG_DIR: join(credentialRoot, 'logs')}})
  return JSON.parse(stdout)
}
const gh = async (...args) => (await exec('gh', args, {maxBuffer: 4 << 20, timeout: 60_000, env: {PATH: process.env.PATH, HOME: realHome}})).stdout.trim()
const ghJson = async (...args) => JSON.parse(await gh(...args) || 'null')
const orchDb = () => new (createRequire(import.meta.url)('better-sqlite3'))(environment.BLACKBOARD_PATH + '.personal.json.orchestration.sqlite', {readonly: true, fileMustExist: true})

// --- Start the real headless host in this process. ---
const {runServerEntry} = await import(resolve(runtime, 'dist/src/server-entry.js'))
const stop = new AbortController()
let composition
const exited = runServerEntry({environment, stop, onDiagnostic: line => { if (/server-ready|startup-error|diagnostic\]/u.test(line)) log(line) }, onComposition: value => { composition = value }})
const host = await wait('host_started', () => composition?.realtime?.personalAgent, 120_000, 500)
await wait('host_open', async () => { try { host.snapshot(); return true } catch { return false } }, 60_000, 500)
const command = async (method, params = {}) => {
  const result = await host.command({type: 'personal.command', request_id: randomUUID(), method, params}, {client_id: 'desktop:local', can_takeover: true})
  if (!result.ok) throw Error(`command_${method}_${JSON.stringify(result.error)}`)
  return result.data
}
const cards = () => host.snapshot().orchestration.cards
await wait('orchestration_ready', () => command('orch.workspace.list').then(() => true, () => false), 120_000, 1000)
// One test push straight through the host's phone route; prints how many phones the hub took it for.
if (flag('--push-test')) {
  const {SpaceLogs} = await import(resolve(runtime, 'dist/src/personal-agent/space-logs.js'))
  const original = SpaceLogs.prototype.notifyPhones
  SpaceLogs.prototype.notifyPhones = async function (notice, tag) {
    const keys = this.settings?.devicePush ?? {}
    console.log('push-test: phone keys published =', JSON.stringify(Object.fromEntries(Object.entries(keys).map(([device, value]) => [device, {epoch: value.epoch ?? null, key: !!value.key}]))))
    const {bindingLink} = await import(resolve(runtime, 'dist/src/personal-agent/space-logs.js'))
    const link = bindingLink(this.options.directory)
    console.log('push-test: link =', link ? {device: link.device, members: [...link.members], notify: typeof link.notify} : null)
    const {sealNotice} = await import(resolve(runtime, 'dist/src/ledger-v2/push-notice.js'))
    for (const [device, value] of Object.entries(keys)) {
      if (!link || device === link.device) continue
      try { console.log('push-test: hub status for', device, '=', await link.notify(device, sealNotice(Buffer.from(value.key, 'base64url'), {...notice, tag}), tag)) }
      catch (error) { console.log('push-test: hub error for', device, '=', error?.code ?? '', error?.message ?? error) }
    }
    return 0
  }
  await wait('space_push_route', () => host.proactivePush, 120_000, 1000).catch(() => null)
  if (!host.proactivePush) console.log('push-test: no proactivePush (no Space bound)')
  else console.log('push-test: phones sent =', await host.proactivePush({kind: 'message', title: 'NearSide 验收', body: `推送通道测试（${marker}）`}, `nsl-${state.run_id}`.slice(0, 64)))
  console.log('space devices:', JSON.stringify(host.snapshot().space_devices ?? null).slice(0, 600))
  stop.abort(); await Promise.race([exited, new Promise(r => setTimeout(r, 20_000))]); process.exit(0)
}
// Read-only: what discovery would see now. Sends nothing.
if (flag('--diagnose')) {
  const snap = await host.discoverySnapshot()
  console.log(JSON.stringify({evidence_refs: snap.evidence_refs, memory: snap.memory.map(m => ({id: m.id, text: String(m.text ?? m.content ?? '').slice(0, 80)})), budget: snap.daily_budget_remaining, recent_delivery: snap.recent_delivery, retrieval: JSON.stringify(snap.retrieval)?.slice(0, 1500), sources: host.snapshot().sources.map(r => [r.id, r.path]),
    feed: host.snapshot().feed?.items?.map?.(f => [f.lifecycle, f.subject_key, f.title]) ?? null, primary: host.notifications.snapshot().primary_binding_id}, null, 1))
  stop.abort(); await Promise.race([exited, new Promise(r => setTimeout(r, 20_000))]); process.exit(0)
}

try {
  // ============================== GitHub ==============================
  if (!only || only === 'github') {
    const [owner, name] = repo.split('/')
    // Only a private repo can be a fixture: the script opens issues, PRs and comments there.
    const meta = await ghJson('api', `repos/${repo}`)
    if (meta.private !== true || meta.visibility !== 'private' || meta.archived) { console.error(`REFUSE: ${repo} is not a private, writable fixture repo`); throw Error('refused_public_repo') }
    const workspace = await step('github_bind', async () => {
      const github = await command('orch.github.connect')
      if (github.state !== 'ready') throw Error('github_not_ready_' + github.error)
      const directory = join(root, 'workspaces', name)
      if (!existsSync(directory)) { mkdirSync(dirname(directory), {recursive: true}); await gh('repo', 'clone', repo, directory) }
      const existing = (await command('orch.workspace.list')).workspaces.find(w => w.repo?.url.toLowerCase() === `https://github.com/${repo}`.toLowerCase())
      if (!existing) await command('orch.workspace.bind', {directory, repo_url: repo, backend: 'opencode'})
      const bound = (await command('orch.workspace.list')).workspaces.find(w => w.repo?.url.toLowerCase() === `https://github.com/${repo}`.toLowerCase())
      if (!bound) throw Error('workspace_not_bound')
      await command('orch.github.bind_repo', {repo, workspace_id: bound.workspace_id})
      return {login: github.login, workspace_id: bound.workspace_id, directory}
    })
    const issue = await step('github_issue', async () => {
      const title = `[${marker}] inbox acceptance issue`
      const found = (await ghJson('issue', 'list', '-R', repo, '--state', 'all', '--search', `"${marker}" in:title`, '--json', 'number,url,title')).find(row => row.title === title)
      if (found) return found
      const url = await gh('issue', 'create', '-R', repo, '--title', title, '--body', `Synthetic NearSide inbox acceptance (${marker}). Safe to close.`)
      return {number: Number(url.split('/').pop()), url, title}
    })
    const pr = await step('github_pr', async () => {
      const branch = `nearside-live/${state.run_id}`
      const open = await ghJson('pr', 'list', '-R', repo, '--state', 'all', '--head', branch, '--json', 'number,url')
      if (open.length) return {...open[0], branch}
      const base = await ghJson('api', `repos/${repo}`)
      const sha = (await ghJson('api', `repos/${repo}/git/ref/heads/${base.default_branch}`)).object.sha
      try { await gh('api', '-X', 'POST', `repos/${repo}/git/refs`, '-f', `ref=refs/heads/${branch}`, '-f', `sha=${sha}`) }
      catch (error) { if (!String(error.stderr ?? error).includes('Reference already exists')) throw error }
      const path = `live/${state.run_id}.md`
      const exists = await gh('api', `repos/${repo}/contents/${path}?ref=${encodeURIComponent(branch)}`).then(() => true, () => false)
      if (!exists) await gh('api', '-X', 'PUT', `repos/${repo}/contents/${path}`, '-f', `message=live: ${marker}`, '-f', `branch=${branch}`, '-f', `content=${Buffer.from(`# ${marker}\n`).toString('base64')}`)
      const url = await gh('pr', 'create', '-R', repo, '--head', branch, '--base', base.default_branch, '--title', `[${marker}] inbox acceptance PR`, '--body', `Synthetic NearSide inbox acceptance (${marker}). Safe to close.`)
      return {number: Number(url.split('/').pop()), url, branch}
    })
    const view = card => ({id: card.id, title: card.title, source_ref: card.source.source_ref, revision: card.source.revision, disposition: card.source.disposition, workspace_id: card.source.workspace_id, updated_at: card.updated_at})
    const prEvents = () => { const db = orchDb(); try { return db.prepare("SELECT count(*) AS n FROM inbox WHERE provider='github' AND payload LIKE ?").get(`%${marker}] inbox acceptance PR%`).n } finally { db.close() } }
    const before = await step('github_cards', async () => {
      const found = await wait('github_cards', async () => {
        await command('orch.github.poll_now').catch(error => log('poll', error.message))
        const all = cards(), issueCard = all.find(card => card.source.source_ref === issue.url), prCard = all.find(card => card.source.source_ref === pr.url)
        return issueCard && prCard ? {issueCard, prCard} : null
      }, 420_000, 15_000)
      if (found.issueCard.source.workspace_id !== workspace.workspace_id || found.prCard.source.workspace_id !== workspace.workspace_id) throw Error('card_workspace')
      return {issue: view(found.issueCard), pr: view(found.prCard), pr_events: prEvents()}
    })
    await step('github_pr_comment', async () => {
      const body = `Review requested by the live acceptance. <!-- ${marker}:pr-comment -->`
      const comments = (await gh('api', '--paginate', '--jq', '.[] | {id, body, created_at}', `repos/${repo}/issues/${pr.number}/comments`)).split('\n').filter(Boolean).map(line => JSON.parse(line))
      const found = comments.find(row => row.body.includes(`${marker}:pr-comment`)) ?? await ghJson('api', '-X', 'POST', `repos/${repo}/issues/${pr.number}/comments`, '-f', `body=${body}`)
      return {id: found.id, created_at: found.created_at}
    })
    await step('github_comment_card', async () => {
      // A PR comment moves the PR's updated_at, so the poll admits a new event and the card takes a new revision.
      const card = await wait('github_comment_card', async () => {
        await command('orch.github.poll_now').catch(error => log('poll', error.message))
        const prCard = cards().find(row => row.source.source_ref === pr.url)
        return prCard && prCard.source.revision !== before.pr.revision && prEvents() > before.pr_events ? prCard : null
      }, 420_000, 15_000)
      if (card.id !== before.pr.id) throw Error('comment_made_second_card')
      return {pr: view(card), pr_events: prEvents(), previous_revision: before.pr.revision}
    })
  }

  // ============================== Feishu ==============================
  if (!only || only === 'feishu' || only === 'proactive') {
    await wait('feishu_cli_available', () => host.snapshot().feishu?.available === true, 60_000, 1000)
    const identity = await step('feishu_login', async () => {
      let status = await command('feishu.status')
      if (!status.signed_in) {
        status = await command('feishu.login')
        console.log(`\n>>> 用测试账号打开这个链接完成飞书授权（隔离实例专用）：\n    ${status.verification_url}\n`)
        status = await wait('feishu_authorization', async () => { try { const s = await command('feishu.complete'); return s.signed_in ? s : null } catch { return null } }, 900_000, 5000)
      }
      const snapshot = host.snapshot().feishu
      return {account: snapshot?.account_id ?? null, open_id: (await lark(['auth', 'status'])).identities?.user?.openId ?? null}
    })
    if (!identity.open_id?.startsWith('ou_')) throw Error('feishu_user_identity_missing')
    if (!only || only === 'feishu') {
      // Only a group named as a test group: never a private chat or a working group. Checked again right before sending.
      const testChat = async () => {
        const chats = await command('orch.feishu.chats')
        const choice = (chats.chats ?? chats).find?.(chat => chat.chat_id === chatId)
        if (!choice) throw Error('feishu_chat_not_visible')
        if (choice.kind !== 'group' || !/测试|test/iu.test(choice.name ?? '')) throw Error(`refused_chat_not_a_test_group_${choice.kind}_${choice.name}`)
        return choice
      }
      await step('feishu_follow_chat', async () => {
        const choice = await testChat()
        await command('orch.feishu.configure', {chat_ids: [chatId]})
        const status = await command('orch.feishu.resume')
        // Bind the chat to the fixture workspace in observe mode: a person's mention would be marked would_auto_run, so
        // the bot card staying at suggest proves the confirmation rule without starting any worker.
        const bound = (await command('orch.workspace.list')).workspaces.find(w => w.repo?.url.toLowerCase() === `https://github.com/${repo}`.toLowerCase())
        if (!bound) throw Error('feishu_needs_github_workspace_bound_first')
        await command('orch.workspace.bind', {workspace_id: bound.workspace_id, feishu_chat_ids: [chatId]})
        await command('orch.policy.set', {source: 'feishu', mode: 'observe', daily_budget: 5, allowed_actions: ['analyze']})
        return {chat_name: choice.name, state: status.state, workspace_id: bound.workspace_id, policy: 'observe'}
      })
      const sent = await step('feishu_bot_mention', async () => {
        await testChat()
        const text = `<at user_id="${identity.open_id}"></at> [${marker}] 这是 NearSide 收件箱验收的测试消息，无需处理。`
        const result = await lark(['im', '+messages-send', '--as', 'bot', '--chat-id', chatId, '--msg-type', 'text', '--content', JSON.stringify({text}), '--idempotency-key', `nsl-${state.run_id}-mention`.slice(0, 50), '--format', 'json'])
        const id = result.data?.message_id ?? result.message_id
        if (!id?.startsWith('om_')) throw Error('feishu_send_failed')
        return {message_id: id, sender: result.data?.sender ?? null}
      })
      await step('feishu_card', async () => {
        const card = await wait('feishu_card', () => cards().find(row => row.source.source_ref === `feishu://message/${sent.message_id}`), 240_000, 5000)
        const db = orchDb()
        try {
          const autoRun = db.prepare("SELECT 1 FROM records WHERE kind='auto_run' AND id=?").get(card.id)
          if (autoRun) throw Error('bot_card_scheduled_auto_run')
        } finally { db.close() }
        if (card.worker_id) throw Error('bot_card_started_worker')
        if (card.source.disposition !== 'suggest') throw Error('bot_card_disposition_' + card.source.disposition)
        return {id: card.id, title: card.title, disposition: card.source.disposition, chat_name: card.source.chat_name, sender_name: card.source.sender_name ?? null, auto_run: false}
      })
    }
  }

  // ============================== Proactive ==============================
  if (!only || only === 'proactive') {
    await step('notification_channel', async () => {
      let feishu = await command('feishu.status')
      if (!feishu.notification_enabled) feishu = await command('feishu.notification.configure', {enabled: true})
      const binding = await wait('feishu_binding', () => host.notifications.snapshot().bindings.find(row => row.provider === 'feishu' && row.status === 'ready'), 60_000, 2000)
      if (host.notifications.snapshot().primary_binding_id !== binding.id) await command('notifications.configure', {binding_id: binding.id})
      return {binding_id: binding.id}
    })
    await step('proactive_material', async () => {
      // Synthetic notes only: a fresh root has nothing to discover, and the brief writer refuses ungrounded text.
      const folder = join(root, 'sources', 'acceptance-notes')
      mkdirSync(folder, {recursive: true, mode: 0o700})
      const today = new Date().toISOString().slice(0, 10)
      writeFileSync(join(folder, 'project-celadon.md'), `# 青瓷项目（合成验收资料 ${marker}）\n\n- ${today} 更新：验收清单还缺一份签字的测试报告，负责人是小林。\n- 截止：本周五前把报告交给客户；如果周四还没拿到签字，就需要提醒小林并改约评审时间。\n- 风险：客户的评审会议只剩一个可用时段。\n`)
      writeFileSync(join(folder, 'weekly-notes.md'), `# 本周记录（合成）\n\n- 周三：和客户确认了评审议程，等待测试报告。\n- 待办：周四上午追问小林测试报告进度。\n`)
      const existing = host.snapshot().sources.find(row => row.path === folder || row.path?.endsWith('/acceptance-notes'))
      const id = existing?.id ?? (await command('sources.add', {path: folder, consent: true})).id
      const source = await wait('source_indexed', () => host.snapshot().sources.find(row => row.id === id && row.read > 0), 300_000, 5000)
      return {id, path: source.path, read: source.read}
    })
    await step('proactive_message', async () => {
      if (!host.snapshot().settings.discovery_enabled) await command('discovery.configure', {enabled: true})
      const before = new Set(host.notifications.snapshot().deliveries.map(row => row.id))
      const force = async action => { const {run} = host.devProactive(action); return wait('proactive_' + action, () => { const s = host.devProactiveStatus(run); return s && s.state !== 'running' ? s : null }, 600_000, 5000) }
      // A fresh isolated root has little to discover; the outlook brief is the always-on slot.
      let status = await force('message')
      if (status.state === 'done' && !status.sent) { log('message:', status.note, '-> brief:outlook'); status = await force('brief:outlook') }
      if (status.state !== 'done' || !status.sent) throw Error('proactive_not_sent_' + (status.note ?? status.state))
      const feishuBinding = state.steps.notification_channel.data.binding_id
      // Feishu is a mirror: the same message is accepted on the Feishu binding and presented in NearSide (and so the phone).
      // Both copies belong to this forced run: its digest group (every forced run has its own). A message said directly
      // (`said_directly`) has no group: then the two copies must at least be the same new message.
      const accepted = binding => () => host.notifications.snapshot().deliveries.find(row => !before.has(row.id) && row.status === 'accepted' && row.binding_id === binding && (status.group ? row.group === status.group : true))
      const delivery = await wait('feishu_delivery', accepted(feishuBinding), 300_000, 5000)
      const local = await wait('nearside_delivery', accepted('nova'), 300_000, 5000)
      if (local.title !== delivery.title) throw Error('mirror_copy_differs')
      return {run: status, delivery: {id: delivery.id, title: delivery.title, status: delivery.status, binding_id: delivery.binding_id}, local: {id: local.id, title: local.title}}
    }, {sends: true})
    // The phone leg turns the Feishu mirror off (NearSide only) and brings a second, new message.
    await step('proactive_phone_message', async () => {
      if (host.notifications.snapshot().primary_binding_id !== 'nova') await command('notifications.configure', {binding_id: 'nova'})
      // A separate matter in its own source: discovery says each matter once a day, and the Feishu leg already said the first.
      const folder = join(root, 'sources', `phone-leg-${state.run_id}`)
      mkdirSync(folder, {recursive: true, mode: 0o700})
      writeFileSync(join(folder, 'dentist.md'), `# 牙医复诊（合成验收资料 ${marker}）\n\n- 诊所来电：明天上午 9:30 的复诊需要今天 18 点前回电确认，否则名额会让给候补。\n- 诊所电话已存通讯录「城东口腔」。\n`)
      const existing = host.snapshot().sources.find(row => row.path === folder)
      const id = existing?.id ?? (await command('sources.add', {path: folder, consent: true})).id
      await wait('phone_note_indexed', () => host.snapshot().sources.find(row => row.id === id && row.indexed >= 1), 300_000, 5000)
      const force = async action => { const {run} = host.devProactive(action); return wait('proactive_phone_' + action, () => { const s = host.devProactiveStatus(run); return s && s.state !== 'running' ? s : null }, 600_000, 5000) }
      // A just-added source is still being observed; discovery picks the matter up on a later round.
      // What reaches the phone is the route, not the kind: a new matter, else the evening brief, else the evening digest.
      let status
      for (const action of ['message', 'brief:recap', 'digest:evening']) {
        status = await force(action)
        if (status.state === 'done' && status.sent) break
        log(`${action}:`, status.note ?? status.state, status.brief ?? '')
      }
      if (status.state !== 'done' || !status.sent) throw Error('phone_proactive_not_sent_' + JSON.stringify(status))
      const message = host.snapshot().conversations.items?.flatMap?.(row => row.messages ?? []).find(row => row.origin === 'proactive' && row.proactive?.group === status.group)
        ?? host.conversationSnapshot().messages.find(row => row.origin === 'proactive' && row.proactive?.group === status.group)
      log('HOLD 90s so the Space sync and the phone push leave this host:', message?.text?.slice(0, 80))
      await new Promise(r => setTimeout(r, 90_000))
      return {run: status, message: message ? {id: message.id, text: message.text, conversation_id: message.conversation_id} : null}
    }, {sends: true})
    await step('phone_received', async () => {
      if (!phoneConfirmed) throw Error('phone_confirmation_pending: 确认手机收到后带 --phone-confirmed 重跑（已完成的步骤会跳过）')
      return {confirmed_by: 'user', devices: host.snapshot().space_devices}
    })
  }
  report.status = 'passed'
} catch (error) {
  report.status = /pending/u.test(error.message) ? 'blocked' : 'failed'; report.failure = error.message; console.error('FAIL', error.message)
} finally {
  report.steps = state.steps; report.finished_at = new Date().toISOString()
  writeFileSync(reportFile, JSON.stringify(report, null, 2) + '\n', {mode: 0o600}); log('Report:', reportFile)
  stop.abort(); await Promise.race([exited, new Promise(r => setTimeout(r, 20_000))])
  process.exit(report.status === 'passed' ? 0 : report.status === 'blocked' ? 2 : 1)
}
