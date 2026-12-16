import assert from 'node:assert/strict'
import {mkdtemp, rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import test from 'node:test'
import {FEISHU_SCOPES, FeishuConnector, type FeishuMessage} from '../src/connectors/feishu/index.js'

// 12-11 on-demand reads: fetchWindow pulls only what the cache lacks for a window, and never throws.
const NOW = new Date('2026-12-11T12:00:00Z')

function fixture(options: {scopes?: string[]; signedIn?: boolean; status?: () => string | undefined; chatList?: () => Promise<string>} = {}) {
  const calls: {chat: string; start: string; end: string}[] = [], messages: FeishuMessage[] = []
  return {calls, messages, make: (directory: string) => new FeishuConnector({
    executable: 'fixture', credentialRoot: directory, statePath: join(directory, 'state.json'), now: () => NOW,
    ingest: message => { messages.push(message); return Promise.resolve() }, deleteSource: () => Promise.resolve(), onAction: () => Promise.resolve(),
    processingGrant: consent => ({revision: 1, scope_revision: 0, extraction_provider: consent ? 'model' : null, embedding_provider: null, conversation_providers: consent ? ['model'] : []}),
    run: async args => {
      await Promise.resolve()
      if (args[0] === '--version') return '1.0.97'
      if (args[1] === 'status') return options.status?.() ?? JSON.stringify({appId: 'cli_fixture', identities: {user: options.signedIn === false ? {status: 'missing'} : {openId: 'ou_self', status: 'authenticated', scopes: options.scopes ?? FEISHU_SCOPES}}})
      if (args[1] === '+chat-list') return options.chatList ? options.chatList() : JSON.stringify({chats: [{chat_id: 'oc_a', name: 'A'}, {chat_id: 'oc_b', name: 'B'}], has_more: false})
      if (args[1] === '+chat-messages-list') {
        const chat = args[args.indexOf('--chat-id') + 1]!, start = args[args.indexOf('--start') + 1]!, end = args[args.indexOf('--end') + 1]!
        calls.push({chat, start, end})
        return JSON.stringify({messages: [{message_id: `om_${chat}_${calls.length}`, msg_type: 'text', content: 'weekly progress', create_time: new Date(Date.parse(end) - 3_600_000).toISOString(), sender: {id: 'ou_self'}, mentions: []}], has_more: false})
      }
      return '{}'
    },
  })}
}

const ASKED = {interactive: true}

test('with no chats chosen, a read the user asked for pulls the window from every chat, then only what is new', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-fetch-'))
  const {calls, messages, make} = fixture()
  const connector = make(directory)
  try {
    await connector.open()
    const since = new Date(NOW.getTime() - 7 * 86_400_000).toISOString(), before = NOW.toISOString()
    assert.deepEqual(await connector.fetchWindow({since, before}, 10_000, ASKED), {status: 'fresh'})
    assert.deepEqual([...new Set(calls.map(call => call.chat))].sort(), ['oc_a', 'oc_b'], 'every chat is in scope')
    assert.ok(calls.some(call => Date.parse(call.start) <= Date.parse(since)), 'the whole window is pulled (a new chat backfills two weeks)')
    assert.ok(messages.length > 0 && messages.every(message => message.processing_consent?.conversation_providers?.includes('model')), 'cached with consent')
    const first = calls.length
    assert.deepEqual(await connector.fetchWindow({since, before}, 10_000), {status: 'fresh'})
    assert.ok(calls.slice(first).every(call => Date.parse(call.start) > Date.parse(since)), 'a second read pulls only new messages')
  } finally { await connector.close(); await rm(directory, {recursive: true, force: true, maxRetries: 5, retryDelay: 50}) }
})

test('an earlier window backfills only the stretch before what is cached', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-fetch-'))
  const {calls, make} = fixture()
  const connector = make(directory)
  try {
    await connector.open()
    const week = new Date(NOW.getTime() - 7 * 86_400_000).toISOString(), month = new Date(NOW.getTime() - 30 * 86_400_000).toISOString()
    await connector.fetchWindow({since: week, before: NOW.toISOString()}, 10_000, ASKED)
    const first = calls.length, cached = calls.map(call => call.start).sort()[0]
    assert.deepEqual(await connector.fetchWindow({since: month, before: NOW.toISOString()}, 10_000), {status: 'fresh'})
    const history = calls.slice(first).filter(call => call.start === month)
    assert.equal(history.length, 2, 'one backfill per chat')
    assert.ok(history.every(call => call.end === cached), 'ending where the cache begins')
  } finally { await connector.close(); await rm(directory, {recursive: true, force: true, maxRetries: 5, retryDelay: 50}) }
})

test('a missing login or scope names its reason instead of throwing', async () => {
  for (const [options, code] of [[{signedIn: false}, 'login_required'], [{scopes: ['offline_access', 'im:chat:read', 'im:message:readonly']}, 'missing_scopes']] as [{scopes?: string[]; signedIn?: boolean}, string][]) {
    const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-fetch-'))
    const {calls, make} = fixture(options)
    const connector = make(directory)
    try {
      await connector.open()
      assert.deepEqual(await connector.fetchWindow({since: new Date(NOW.getTime() - 86_400_000).toISOString(), before: NOW.toISOString()}, 5_000), {status: 'unavailable', code})
      assert.equal(calls.length, 0)
    } finally { await connector.close(); await rm(directory, {recursive: true, force: true, maxRetries: 5, retryDelay: 50}) }
  }
})

test('with no chats chosen only the most recently active are read, and the rest are counted', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-fetch-'))
  const chats = Array.from({length: 53}, (_, i) => ({chat_id: `oc_${i}`, name: `C${i}`}))
  const read = new Set<string>()
  const connector = new FeishuConnector({
    executable: 'fixture', credentialRoot: directory, statePath: join(directory, 'state.json'), now: () => NOW,
    ingest: () => Promise.resolve(), deleteSource: () => Promise.resolve(), onAction: () => Promise.resolve(),
    processingGrant: consent => ({revision: 1, scope_revision: 0, extraction_provider: consent ? 'model' : null, embedding_provider: null, conversation_providers: consent ? ['model'] : []}),
    run: async args => {
      if (args[0] === '--version') return '1.0.97'
      if (args[1] === 'status') return JSON.stringify({appId: 'cli_fixture', identities: {user: {openId: 'ou_self', status: 'authenticated', scopes: FEISHU_SCOPES}}})
      if (args[1] === '+chat-list') return JSON.stringify({chats, has_more: false})
      if (args[1] === '+chat-messages-list') { read.add(args[args.indexOf('--chat-id') + 1]!); return JSON.stringify({messages: [], has_more: false}) }
      return '{}'
    },
  })
  try {
    await connector.open()
    const outcome = await connector.fetchWindow({since: new Date(NOW.getTime() - 86_400_000).toISOString(), before: NOW.toISOString()}, 10_000, ASKED)
    assert.deepEqual(outcome, {status: 'fresh', chats_left_out: 3})
    assert.equal(read.size, 50)
    assert.ok(!read.has('oc_50'), 'the list order (most recently active first) decides')
  } finally { await connector.close(); await rm(directory, {recursive: true, force: true, maxRetries: 5, retryDelay: 50}) }
})

test('a scheduled (not asked-for) read never takes chats on its own', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-fetch-'))
  const {calls, make} = fixture()
  const connector = make(directory)
  try {
    await connector.open()
    assert.deepEqual(await connector.fetchWindow({since: new Date(NOW.getTime() - 86_400_000).toISOString(), before: NOW.toISOString()}, 5_000), {status: 'unavailable', code: 'no_chats_chosen'})
    assert.equal(calls.length, 0)
    assert.equal(connector.snapshot().scope_configured, false, 'nothing was chosen for the user')
    // A user who chose "selected" and then unticked everything gets the same answer, not an empty "fresh" window.
    await connector.configure([], true)
    assert.deepEqual(await connector.fetchWindow({since: new Date(NOW.getTime() - 86_400_000).toISOString(), before: NOW.toISOString()}, 5_000, ASKED), {status: 'unavailable', code: 'no_chats_chosen'})
  } finally { await connector.close(); await rm(directory, {recursive: true, force: true, maxRetries: 5, retryDelay: 50}) }
})

test('chats taken for a read are not collected in the background, keep their names, and deleting history re-pulls the window', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-fetch-'))
  const {calls, make} = fixture()
  const connector = make(directory)
  try {
    await connector.open()
    const since = new Date(NOW.getTime() - 7 * 86_400_000).toISOString(), before = NOW.toISOString()
    await connector.fetchWindow({since, before}, 10_000, ASKED)
    assert.equal(connector.pullingSynced, false)
    const pulled = calls.length
    await connector.sync()
    assert.equal(calls.length, pulled, 'the background tick pulls nothing for chats nobody chose')
    await connector.close()
    const reopened = make(directory)
    await reopened.restore()
    assert.deepEqual(reopened.chatNames(), {oc_a: 'A', oc_b: 'B'}, 'names survive a restart')
    await reopened.open()
    await reopened.deleteHistory()
    assert.equal((await reopened.fetchWindow({since, before}, 10_000)).status, 'unavailable', 'deleting history pauses collection')
    await reopened.listChats()
    await reopened.configure(['oc_a', 'oc_b'], true)
    const deleted = calls.length
    assert.equal((await reopened.fetchWindow({since, before}, 10_000)).status, 'fresh')
    assert.deepEqual(calls.slice(deleted).filter(call => call.start === since).map(call => call.chat).sort(), ['oc_a', 'oc_b'], 'nothing is cached any more: the window is pulled again')
    await reopened.close()
  } finally { await connector.close(); await rm(directory, {recursive: true, force: true, maxRetries: 5, retryDelay: 50}) }
})

test('a read answers within its budget even while listing chats hangs, and a verification failure mid-read is named, not retried', async t => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-fetch-'))
  let release: (value: string) => void = () => undefined
  const {make} = fixture({chatList: () => new Promise<string>(resolve => { release = resolve })})
  const connector = make(directory)
  // The read budget timer is unref'd and the listing never settles: nothing else keeps this process alive.
  const keepAlive = setInterval(() => undefined, 10)
  t.after(() => clearInterval(keepAlive))
  try {
    await connector.open()
    const started = Date.now()
    assert.deepEqual(await connector.fetchWindow({since: new Date(NOW.getTime() - 86_400_000).toISOString(), before: NOW.toISOString()}, 200, ASKED), {status: 'partial'})
    assert.ok(Date.now() - started < 2_000)
    // The user chooses meanwhile (here: no chats); the listing finishing late must not take chats over that choice.
    await connector.configure([], true)
    release(JSON.stringify({chats: [{chat_id: 'oc_late', name: 'late'}], has_more: false}))
    await new Promise(resolve => setTimeout(resolve, 50))
    assert.ok(connector.snapshot().chats.every(chat => !chat.selected), 'the user\'s empty choice stands')
  } finally { await connector.close(); await rm(directory, {recursive: true, force: true, maxRetries: 5, retryDelay: 50}) }
  const second = await mkdtemp(join(tmpdir(), 'nova-feishu-fetch-'))
  let statuses = 0
  const ok = JSON.stringify({appId: 'cli_fixture', identities: {user: {openId: 'ou_self', status: 'authenticated', scopes: FEISHU_SCOPES}}})
  const failing = JSON.stringify({appId: 'cli_fixture', identities: {user: {openId: 'ou_self', status: 'verify_failed', tokenStatus: 'valid', message: 'network unreachable'}}})
  // Verification passes until the read's own round, then the network goes.
  const flaky = fixture({status: () => ++statuses <= 3 ? ok : failing})
  const reader = flaky.make(second)
  try {
    await reader.open()
    const started = Date.now()
    assert.deepEqual(await reader.fetchWindow({since: new Date(NOW.getTime() - 86_400_000).toISOString(), before: NOW.toISOString()}, 10_000, ASKED), {status: 'unavailable', code: 'unverified'})
    assert.ok(Date.now() - started < 2_000, 'no spinning until the budget runs out')
  } finally { await reader.close(); await rm(second, {recursive: true, force: true}) }
})
