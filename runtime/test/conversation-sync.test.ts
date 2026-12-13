import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp, readFile, readdir, realpath, stat} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {OpLog, opBudget, type LogModel, type LoggedOp, type Obj, type OpLogFile} from '../src/ledger-v2/op-log.js'
import {ConversationSyncModel, validConversationOp, type DesktopConversations} from '../src/personal-agent/conversation-sync.js'
import {SettingsSyncModel, applyPersonalSettings, personalSettingsView, type SettingsBinding} from '../src/personal-agent/settings-sync.js'
import {createConversation, initialConversations, type ConversationsState} from '../src/personal-agent/conversations.js'
import {PersonalStore, initialState} from '../src/personal-agent/store.js'
import {proactiveEnvelopeSchema} from '../src/personal-agent/proactive-envelope.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'

// 14-conversation-sync-spec.md on the desktop, against the in-process hub.

class MemoryConversations implements DesktopConversations {
  current: ConversationsState = initialConversations()
  state(): Readonly<ConversationsState> { return this.current }
  async edit(change: (state: ConversationsState) => void): Promise<void> {
    const next = structuredClone(this.current)
    change(next)
    this.current = next
  }
}

class MemorySettings implements SettingsBinding {
  values: Record<string, unknown> = {}
  read(): Record<string, unknown> { return {...this.values} }
  async write(next: Record<string, unknown>): Promise<void> { Object.assign(this.values, next) }
}

/** A phone-like peer that writes raw ops (tool calls) the desktop cannot show. */
class RawModel implements LogModel {
  state: Obj = {}
  queued: Obj[] = []
  seen: Obj[] = []
  async changes(): Promise<Obj[]> { const out = this.queued; this.queued = []; return out }
  async apply(ops: LoggedOp[]): Promise<void> { this.seen.push(...ops.map(o => o.op)) }
  snapshot(): Obj { return {} }
  async restore(): Promise<void> { /* not used */ }
  erases(): boolean { return false }
  valid(): boolean { return true }
}

let clock = 0
const at = (): string => new Date(Date.UTC(2026, 11, 3, 8, 0, 0) + (clock += 1000)).toISOString()
let ids = 0
const say = (store: MemoryConversations, conversation: string, role: 'user' | 'assistant', text: string): Promise<void> =>
  store.edit(state => { state.items.find(i => i.id === conversation)!.messages.push({id: `m-${++ids}`, conversation_id: conversation, role, text, created_at: at()}) })

interface Device {conversations: MemoryConversations, settings: MemorySettings, log: OpLog, settingsLog: OpLog, saved: OpLogFile | null, round(): Promise<void>}

function device(hub: FakeHub, settingsHub: FakeHub, keys: Keyring, name: string, owner = false): Device {
  const identity = new FakeIdentity(name, keys)
  const d = {conversations: new MemoryConversations(), settings: new MemorySettings(), saved: null} as unknown as Device
  const options = {identity, save: (file: OpLogFile) => { d.saved = file }, maxEntryBytes: hub.maxEntryBytes, owner}
  d.log = OpLog.open({name: 'conversations', space: hub.space, model: new ConversationSyncModel(d.conversations, null, opBudget(hub.maxEntryBytes)), options})
  d.settingsLog = OpLog.open({name: 'settings', space: settingsHub.space, model: new SettingsSyncModel(d.settings, null, name, {name: `${name} mac`, model: 'MacBook Pro'}), options})
  d.round = async () => { await d.log.sync(hub.as(name)); await d.settingsLog.sync(settingsHub.as(name)) }
  return d
}

function pair(maxEntryBytes = 64 * 1024): {hub: FakeHub, keys: Keyring, a: Device, b: Device, settingsHub: FakeHub} {
  const hub = new FakeHub('space-1', {maxEntryBytes}), settingsHub = new FakeHub('space-1'), keys = new Keyring()
  return {hub, keys, settingsHub, a: device(hub, settingsHub, keys, 'a', true), b: device(hub, settingsHub, keys, 'b')}
}

const texts = (d: Device, id = 'chat:main'): string[] => d.conversations.current.items.find(i => i.id === id)!.messages.map(m => `${m.role}:${m.text}`)

test('talked on one desktop, the other remembers, and back', async () => {
  const {a, b} = pair()
  const topic = createConversation('chat', 'Trip')
  await a.conversations.edit(state => { state.items.push(topic) })
  await say(a.conversations, topic.id, 'user', 'book Kyoto')
  await say(a.conversations, 'chat:main', 'user', 'my cat is Mochi')
  await a.round()
  await b.round()
  assert.deepEqual(texts(b, topic.id), ['user:book Kyoto'])
  assert.equal(b.conversations.current.items.find(i => i.id === topic.id)!.title, 'Trip')
  await say(b.conversations, 'chat:main', 'assistant', 'nice name')
  await b.round()
  await a.round()
  assert.deepEqual(texts(a), ['user:my cat is Mochi', 'assistant:nice name'])
  await a.round()
  await b.round()
  assert.deepEqual(texts(b), texts(a))
  assert.equal(a.log.hasUnsent || b.log.hasUnsent, false)
})

test('two desktops speaking in one session are ordered by the hub', async () => {
  const {a, b} = pair()
  await say(a.conversations, 'chat:main', 'user', 'a1')
  await say(b.conversations, 'chat:main', 'user', 'b1')
  await say(a.conversations, 'chat:main', 'user', 'a2')
  await b.round()
  await a.round()
  await b.round()
  assert.deepEqual(texts(a), ['user:b1', 'user:a1', 'user:a2'])
  assert.deepEqual(texts(b), texts(a))
})

test('phone tool messages stay out of sight but keep their place in the formal state', async () => {
  const {hub, keys, a} = pair()
  const phoneModel = new RawModel()
  const phone = OpLog.open({name: 'conversations', space: hub.space, model: phoneModel, options: {identity: new FakeIdentity('phone', keys), save: () => {}}})
  const message = (id: string, role: string, text: string, extra: Obj = {}): Obj => ({type: 'message.append', session: 'chat:main', message: {id, role, text, at: at(), ...extra}})
  phoneModel.queued = [
    {type: 'session.create', session: 'chat:main', title: null},
    message('p:1', 'user', 'weather?'),
    message('p:2', 'assistant', '', {tool_calls: [{id: 'c1', name: 'weather', arguments: '{}'}]}),
    message('p:3', 'tool', 'sunny', {tool_call_id: 'c1'}),
    message('p:4', 'assistant', 'It is sunny. '.repeat(2000)),
  ]
  await phone.sync(hub.as('phone'))
  await a.round()
  const shown = a.conversations.current.items.find(i => i.id === 'chat:main')!.messages
  assert.deepEqual(shown.map(m => m.id), ['p:1', 'p:4'])
  assert.equal(shown[1]!.text.length, 16000)
  const formal = (a.log.model.snapshot().sessions as Obj[]).find(s => s.id === 'chat:main')!.messages as Obj[]
  assert.deepEqual(formal.map(m => m.id), ['p:1', 'p:2', 'p:3', 'p:4'])
  assert.equal(formal[3]!.text, 'It is sunny. '.repeat(2000))
  // Nothing the desktop could not show is sent back as removed.
  await a.round()
  assert.equal(a.log.hasUnsent, false)
  await phone.sync(hub.as('phone'))
  assert.equal(phoneModel.seen.filter(op => op.type === 'message.mark').length, 0)
})

test('a long message crosses several records', async () => {
  const {a, b} = pair(4096)
  const text = Array.from({length: 2000}, (_, i) => `字${i}`).join('').slice(0, 15000)
  await say(a.conversations, 'chat:main', 'user', text)
  await a.round()
  await b.round()
  assert.deepEqual(texts(b), [`user:${text}`])
})

test('deletes reach the other desktop, leave the hub, and a new desktop starts from the snapshot', async () => {
  const {hub, settingsHub, keys, a, b} = pair()
  const topic = createConversation('chat', 'Secret')
  await a.conversations.edit(state => { state.items.push(topic) })
  await say(a.conversations, topic.id, 'user', 'secret plan')
  await say(a.conversations, 'chat:main', 'user', 'keep me')
  await a.round()
  await b.round()
  await a.conversations.edit(state => { state.items = state.items.filter(i => i.id !== topic.id) })
  await a.round()
  await b.round()
  assert.equal(b.conversations.current.items.some(i => i.id === topic.id), false)
  assert.ok(hub.snapshot)
  assert.equal(hub.plaintext().includes('secret plan'), false)
  const c = device(hub, settingsHub, keys, 'c')
  await c.round()
  assert.deepEqual(texts(c), ['user:keep me'])
  assert.equal(c.conversations.current.items.some(i => i.id === topic.id), false)
})

test('settings: the later write in hub order wins, mapped onto personal settings', async () => {
  const {a, b} = pair()
  a.settings.values = personalSettingsView({...initialState().settings, user_name: '小雨', quiet_start: '22:00', quiet_end: '07:00'})
  await a.round()
  await b.round()
  assert.equal(b.settings.values.user_name, '小雨')
  const applied = applyPersonalSettings(initialState().settings, b.settings.values)
  assert.equal(applied.quiet_start, '22:00')
  assert.equal(applied.user_name, '小雨')
  b.settings.values.user_name = '雨'
  a.settings.values.user_name = 'Yu'
  await b.round()
  await a.round()
  await b.round()
  assert.equal(a.settings.values.user_name, 'Yu')
  assert.equal(b.settings.values.user_name, 'Yu')
})

test('settings: persona strength and scopes travel both ways, and a value without them keeps this device\'s', () => {
  const base = initialState().settings
  const view = personalSettingsView({...base, persona: {style: '温柔', preset: 'sprig', strength: 'light', scopes: ['chat', 'tasks'], version: 3}})
  assert.deepEqual(view.persona, {style: '温柔', preset: 'sprig', strength: 'light', scopes: ['chat', 'tasks']})
  const fromPhone = applyPersonalSettings(base, {persona: {style: '活泼', preset: 'mallow', summary: 'x', strength: 'off', scopes: ['diary']}})
  assert.equal(fromPhone.persona?.strength, 'off')
  assert.deepEqual(fromPhone.persona?.scopes, ['diary'])
  const kept = applyPersonalSettings({...base, persona: {style: 'a', strength: 'light', scopes: ['chat'], version: 1}}, {persona: {style: 'b', strength: 'loud', scopes: 'chat'}})
  assert.equal(kept.persona?.strength, 'light')
  assert.deepEqual(kept.persona?.scopes, ['chat'])
})

test('the personal store keeps one file per conversation without the old caps', async () => {
  const path = join(await realpath(await mkdtemp(join(tmpdir(), 'nova-store-'))), 'personal.json')
  const store = new PersonalStore(path)
  const state = initialState()
  for (let i = 0; i < 200; i++) state.conversations.items.push(createConversation('chat', `c${i}`))
  const main = state.conversations.items[0]!
  for (let i = 0; i < 600; i++) main.messages.push({id: `m${i}`, conversation_id: main.id, role: 'user', text: `t${i}`, created_at: at()})
  await store.write(state)
  const saved = JSON.parse(await readFile(path, 'utf8')) as {conversations: {item_files: string[], items?: unknown}}
  assert.equal(saved.conversations.items, undefined)
  assert.equal(saved.conversations.item_files.length, 201)
  assert.equal((await readdir(store.conversationDirectory)).length, 201)
  const reread = await new PersonalStore(path).read()
  assert.equal(reread.conversations.items.length, 201)
  assert.equal(reread.conversations.items[0]!.messages.length, 600)

  // Only the conversation that changed is written again; a deleted one loses its file.
  const other = join(store.conversationDirectory, `${Buffer.from(state.conversations.items[5]!.id).toString('base64url')}.json`)
  const before = (await stat(other)).mtimeMs
  await new Promise(resolve => setTimeout(resolve, 20))
  main.messages.push({id: 'late', conversation_id: main.id, role: 'user', text: 'late', created_at: at()})
  state.conversations.items.splice(10, 1)
  await store.write(state)
  assert.equal((await stat(other)).mtimeMs, before)
  assert.equal((await readdir(store.conversationDirectory)).length, 200)
  assert.equal((await new PersonalStore(path).read()).conversations.items[0]!.messages.at(-1)!.id, 'late')
})

test('device names and the background owner travel in settings', async () => {
  const {a, b} = pair()
  a.settings.values['background.owner'] = 'b'
  a.settings.values['device.b'] = {name: 'fake', model: 'x'}
  await a.round()
  await b.round()
  await a.round()
  const model = b.settingsLog.model as SettingsSyncModel
  assert.equal(model.backgroundOwner, 'b')
  assert.equal(model.deviceNames.a?.name, 'a mac')
  assert.equal(model.deviceNames.b?.name, 'b mac')
  assert.equal((a.settingsLog.model as SettingsSyncModel).deviceNames.b?.name, 'b mac')
})

test('a failed apply is read again on the next round', async () => {
  const {a, b} = pair()
  a.settings.values.user_name = 'Yu'
  await a.round()
  const write = b.settings.write.bind(b.settings)
  let fail = true
  b.settings.write = async next => { if (fail) { fail = false; throw Error('disk full') } await write(next) }
  await assert.rejects(b.round(), /disk full/)
  assert.equal(b.settings.values.user_name, undefined)
  await b.round()
  assert.equal(b.settings.values.user_name, 'Yu')
})

test('a joining desktop takes the Space settings over its defaults', async () => {
  const {hub, settingsHub, keys, a} = pair()
  a.settings.values = {user_name: 'Yu', quiet_hours: {start: '22:00', end: '07:00'}}
  await a.round()
  const c = device(hub, settingsHub, keys, 'c')
  c.settings.values = personalSettingsView(initialState().settings)
  await c.round()
  await a.round()
  assert.equal(c.settings.values.user_name, 'Yu')
  assert.equal(a.settings.values.user_name, 'Yu')
  assert.deepEqual(a.settings.values.quiet_hours, {start: '22:00', end: '07:00'})
  // A key the Space did not have yet comes from the new desktop; key order does not make a change.
  assert.equal(a.settings.values.proactive_daily_cap, 5)
  c.settings.values.quiet_hours = {end: '07:00', start: '22:00'}
  await c.round()
  assert.equal(c.settingsLog.hasUnsent, false)
})

test('orphan marks neither create nor delete a conversation', async () => {
  const {b} = pair()
  await b.round()
  await b.log.model.apply([{op: {type: 'message.mark', session: 'ghost', message: 'x:1', set: {removed: true}, n: 1, at: at()}, from: 'a', own: false},
    {op: {type: 'message.more', session: 'ghost2', message: 'x:2', text: 'tail', n: 2, at: at()}, from: 'a', own: false}])
  assert.equal(b.conversations.current.items.some(i => i.id.startsWith('ghost')), false)
  assert.equal((await b.log.model.changes()).some(op => op.type === 'session.delete'), false)
})

test('a rename that loses to a local one still converges', async () => {
  const {a, b} = pair()
  const topic = createConversation('chat', 'Trip')
  await a.conversations.edit(state => { state.items.push(topic) })
  await a.round()
  await b.round()
  await a.conversations.edit(state => { state.items.find(i => i.id === topic.id)!.title = 'A' })
  await b.conversations.edit(state => { state.items.find(i => i.id === topic.id)!.title = 'B' })
  await a.round()
  await b.round()
  await a.round()
  const title = (d: Device): string => d.conversations.current.items.find(i => i.id === topic.id)!.title
  assert.equal(title(a), 'B')
  assert.equal(title(b), 'B')
})

test('a long edit is split, arrives whole and survives the snapshot', async () => {
  const {hub, settingsHub, keys, a, b} = pair(4096)
  await say(a.conversations, 'chat:main', 'assistant', 'short')
  await a.round()
  await b.round()
  const text = Array.from({length: 9000}, (_, i) => `字${i % 10}`).join('')
  await a.conversations.edit(state => { state.items[0]!.messages[0]!.text = text })
  await a.round()
  await b.round()
  assert.equal(b.conversations.current.items[0]!.messages[0]!.text, [...text].slice(0, 16000).join(''))
  const formal = (b.log.model.snapshot().sessions as Obj[]).find(s => s.id === 'chat:main')!.messages as Obj[]
  assert.equal(formal[0]!.text, text)
  void hub; void settingsHub; void keys
})

test('a snapshot does not overwrite an edit not sent yet', async () => {
  const {a, b} = pair()
  await say(a.conversations, 'chat:main', 'user', 'first')
  await a.round()
  await b.round()
  await b.conversations.edit(state => { state.items[0]!.messages[0]!.text = 'edited' })
  await b.log.model.restore(a.log.model.snapshot())
  assert.equal(b.conversations.current.items[0]!.messages[0]!.text, 'edited')
  await b.round()
  await a.round()
  assert.deepEqual(texts(a), ['user:edited'])
})

test('the schedule backup holds conversations inline and stays readable after a delete', async () => {
  const path = join(await realpath(await mkdtemp(join(tmpdir(), 'nova-store-'))), 'personal.json')
  const store = new PersonalStore(path)
  const state = initialState()
  state.conversations.items.push(createConversation('chat', 'gone soon'))
  await store.write(state)
  await store.ensureScheduleBackup()
  state.conversations.items.splice(1, 1)
  await store.write(state)
  await store.ensureScheduleBackup()
  const backup = JSON.parse(await readFile(path + '.before-schedules.json', 'utf8')) as {conversations: {items: {title: string}[]}}
  assert.equal(backup.conversations.items[1]!.title, 'gone soon')
})

test('keeping this device\'s value for one setting pushes only that key; the rest follow the Space', async () => {
  const {hub, settingsHub, keys, a} = pair()
  a.settings.values = {user_name: 'Yu', assistant_name: 'NearSide', diary_enabled: true}
  await a.round()
  const c = device(hub, settingsHub, keys, 'c')
  c.settings.values = {user_name: 'Mine', assistant_name: 'NearSide', diary_enabled: false}
  const model = c.settingsLog.model as SettingsSyncModel
  model.pushLocal(['user_name'])
  await c.round()
  await a.round()
  assert.equal(a.settings.values.user_name, 'Mine')
  assert.equal(a.settings.values.assistant_name, 'NearSide')
  assert.equal(a.settings.values.diary_enabled, true)
  assert.equal(c.settings.values.assistant_name, 'NearSide')
  assert.equal(c.settings.values.diary_enabled, true)
})

test('"use this device\'s settings" writes the desktop\'s values over the Space\'s, not the owner choice', async () => {
  const {hub, settingsHub, keys, a} = pair()
  a.settings.values = {user_name: 'Yu', 'background.owner': 'a', diary_enabled: true, quiet_hours: {start: '22:00', end: '07:00'}}
  await a.round()
  const c = device(hub, settingsHub, keys, 'c')
  // Unset here: pushing it would clear the Space's.
  c.settings.values = {user_name: 'Mine', 'background.owner': 'auto', diary_enabled: true, quiet_hours: null}
  const model = c.settingsLog.model as SettingsSyncModel
  model.pushLocal()
  await c.round()
  assert.equal(model.pushPending, false)
  assert.equal(c.settings.values.user_name, 'Mine')
  await a.round()
  assert.equal(a.settings.values.user_name, 'Mine')
  assert.equal(a.settings.values['background.owner'], 'a')
  assert.equal(model.backgroundOwner, 'a')
  assert.ok(settingsHub.plaintext().includes('diary_enabled'))
  assert.deepEqual(a.settings.values.quiet_hours, {start: '22:00', end: '07:00'})
  assert.deepEqual(c.settings.values.quiet_hours, {start: '22:00', end: '07:00'})
})

test('"use this device\'s settings" from a desktop without a briefing keeps the Space\'s', async () => {
  const {hub, settingsHub, keys, a} = pair()
  const briefing = {outlook_enabled: true, review_enabled: false, outlook_time: '08:00', review_time: null, weekdays: [1, 2, 3]}
  a.settings.values = {briefing}
  await a.round()
  const c = device(hub, settingsHub, keys, 'c')
  c.settings.values = personalSettingsView(initialState().settings)
  assert.equal(c.settings.values.briefing, null)
  ;(c.settingsLog.model as SettingsSyncModel).pushLocal()
  await c.round()
  await a.round()
  assert.deepEqual(a.settings.values.briefing, briefing)
  assert.deepEqual(c.settings.values.briefing, briefing)
  assert.deepEqual(personalSettingsView({...initialState().settings, briefing_review_time: '21:00'}).briefing,
    {outlook_enabled: null, review_enabled: null, outlook_time: null, review_time: '21:00', weekdays: null})
})

test('the desktop persona travels as style, template, strength and scopes, keeping its avatar and version', () => {
  const settings = {...initialState().settings, persona: {style: 'warm', preset: 'calm', avatar: {sha256: 'a'.repeat(64), mime: 'image/png' as const}, version: 4}}
  assert.deepEqual(personalSettingsView(settings).persona, {style: 'warm', preset: 'calm'})
  const next = applyPersonalSettings(settings, {persona: {style: 'plain', strength: 'standard', scopes: ['chat']}})
  assert.deepEqual(next.persona, {avatar: settings.persona.avatar, strength: 'standard', scopes: ['chat'], style: 'plain', version: 5})
  // Unset elsewhere: the portable part goes, the local avatar stays, and that reads as unset again (no echo).
  const unset = applyPersonalSettings(settings, {persona: null})
  assert.deepEqual(unset.persona, {avatar: settings.persona.avatar, style: '', version: 5})
  assert.equal(personalSettingsView(unset).persona, null)
  assert.equal(applyPersonalSettings({...settings, persona: {style: 'x', version: 1}}, {persona: null}).persona, undefined)
})

test('a malformed snapshot is refused before anything is restored', async () => {
  const {hub, settingsHub, keys, a} = pair()
  a.log.options.snapshotEvery = 1
  for (const text of ['one', 'two']) {
    await say(a.conversations, 'chat:main', 'user', text)
    await a.round()
  }
  const seq = hub.snapshot!.snapshotSeq
  const forger = new FakeIdentity('a', keys)
  const forged = (text: string): NonNullable<typeof hub.snapshot> => {
    const ad = `${hub.space}|a|${keys.epoch}|snapshot-${seq}|1`
    const unsigned = {v: 1 as const, space: hub.space, snapshotSeq: seq, from: 'a', epoch: keys.epoch, parts: [forger.seal(keys.epoch, ad, text)]}
    return {...unsigned, sig: forger.signSnapshot(unsigned)}
  }
  const state = a.log.model.snapshot()
  for (const text of [
    '{not json',
    JSON.stringify({v: 1, log: 'conversations', seq, applied: ['a'], state}),
    JSON.stringify({v: 1, log: 'conversations', seq, applied: {a: 'two'}, state}),
  ]) {
    hub.snapshot = forged(text)
    const c = device(hub, settingsHub, keys, 'c')
    await assert.rejects(c.log.sync(hub.as('c')), {reason: 'bad_snapshot'})
    assert.deepEqual(texts(c), [])
    assert.equal(c.log.cursor, 0)
  }
})

test('cursor_expired answered with a snapshot not past the cursor is a reset, not a loop or a rollback', async () => {
  const {hub, a, b} = pair()
  a.log.options.snapshotEvery = 1
  await say(a.conversations, 'chat:main', 'user', 'one')
  await a.round()
  await say(a.conversations, 'chat:main', 'user', 'two')
  await a.round()
  await b.round()
  const old = structuredClone(hub.snapshot)
  assert.ok(old !== null && old.snapshotSeq === b.log.cursor)
  for (const text of ['three', 'four', 'five']) {
    await say(a.conversations, 'chat:main', 'user', text)
    await a.round()
  }
  assert.ok(hub.floorSeq > b.log.cursor)
  hub.snapshot = old
  await assert.rejects(b.log.sync(hub.as('b')), {reason: 'hub_reset'})
  assert.equal(b.log.cursor, old.snapshotSeq)
})

test('a session the phone created untitled keeps the desktop placeholder local, and takes the phone\'s title', async () => {
  const {hub, keys, b} = pair()
  const raw = new RawModel()
  const phone = OpLog.open({name: 'conversations', space: hub.space, model: raw, options: {identity: new FakeIdentity('p', keys), save: () => {}}})
  raw.queued.push({type: 'session.create', session: 'chat:trip', title: null})
  await phone.sync(hub.as('p'))
  await b.round()
  const placeholder = b.conversations.current.items.find(i => i.id === 'chat:trip')!.title
  assert.ok(placeholder.length > 0)
  await b.round()
  await phone.sync(hub.as('p'))
  assert.equal(raw.seen.some(op => op.type === 'session.rename'), false)
  raw.queued.push({type: 'session.rename', session: 'chat:trip', title: 'Trip'})
  await phone.sync(hub.as('p'))
  await b.round()
  assert.equal(b.conversations.current.items.find(i => i.id === 'chat:trip')!.title, 'Trip')
})

test('a record from a sender the chain does not know yet stops the pull and is read once it is known', async () => {
  const {hub, settingsHub, keys, a} = pair()
  class Gated extends FakeIdentity {
    known = new Set(['a', 'b'])
    override knows(device: string): boolean { return this.known.has(device) }
  }
  const identity = new Gated('b', keys)
  const b = device(hub, settingsHub, keys, 'b')
  b.log = OpLog.open({name: 'conversations', space: hub.space, model: new ConversationSyncModel(b.conversations, null, opBudget()), options: {identity, save: () => {}}})
  const c = device(hub, settingsHub, keys, 'c')
  await say(a.conversations, 'chat:main', 'user', 'from a')
  await a.round()
  await say(c.conversations, 'chat:main', 'user', 'from c')
  await c.round()
  await assert.rejects(b.log.sync(hub.as('b')), {reason: 'unverified'})
  // What came before is taken; c's record is not passed over.
  assert.deepEqual(texts(b), ['user:from a'])
  const stopped = b.log.cursor
  await assert.rejects(b.log.sync(hub.as('b')), {reason: 'unverified'})
  assert.equal(b.log.cursor, stopped)
  identity.known.add('c')
  await b.log.sync(hub.as('b'))
  assert.deepEqual(texts(b), ['user:from a', 'user:from c'])
})

test('a known sender\'s record with a bad or missing signature is passed over for good', async () => {
  const {hub, a, b} = pair()
  await say(a.conversations, 'chat:main', 'user', 'forged')
  await a.round()
  hub.entries.at(-1)!.entry.sig = 'a:forged'
  await say(a.conversations, 'chat:main', 'user', 'no sig')
  await a.round()
  ;(hub.entries.at(-1)!.entry as {sig: unknown}).sig = 42
  await say(a.conversations, 'chat:main', 'user', 'good')
  await a.round()
  await b.round()
  assert.deepEqual(texts(b), ['user:good'])
  assert.equal(b.log.cursor, hub.lastSeq)
})

const envelope = {v: 1, kind: 'task_result', source: {type: 'task', id: 't1', title: '整理发票'}, admission: 'gated', urgency: 'normal', why_now: '任务刚完成', actions: [{type: 'open'}]}
const proactiveSay = (store: MemoryConversations, proactive: unknown): Promise<void> =>
  store.edit(state => { state.items[0]!.messages.push({id: `m-${++ids}`, conversation_id: 'chat:main', role: 'assistant', text: '发票整理好了', created_at: at(), origin: 'proactive', proactive} as never) })

test('a proactive envelope travels with its message, over ops and snapshot, without extra ops', async () => {
  const {a, b} = pair()
  await proactiveSay(a.conversations, envelope)
  await a.round()
  await b.round()
  const got = b.conversations.current.items[0]!.messages[0]!
  assert.deepEqual(got.proactive, envelope)
  assert.equal(got.origin, 'proactive')
  await b.round()
  assert.equal(b.log.hasUnsent, false)
  const fresh = new MemoryConversations()
  await new ConversationSyncModel(fresh, null).restore(a.log.model.snapshot())
  assert.deepEqual(fresh.current.items[0]!.messages[0]!.proactive, envelope)
  assert.deepEqual(await new ConversationSyncModel(fresh, null).changes().then(ops => ops.filter(o => o.type !== 'session.create' && o.type !== 'message.append')), [])
})

test('an invalid envelope is dropped, the message stays; a valid one gets origin back', async () => {
  const store = new MemoryConversations(), model = new ConversationSyncModel(store, null)
  const message = (id: string, proactive: unknown): Obj => ({type: 'message.append', session: 'chat:main', message: {id, role: 'assistant', text: id, at: at(), proactive}})
  await model.apply([{op: message('bad', {...envelope, v: 2}), from: 'x', own: false}, {op: message('good', envelope), from: 'x', own: false}])
  const [bad, good] = store.current.items[0]!.messages
  assert.equal(bad!.text, 'bad')
  assert.equal(bad!.proactive, undefined)
  assert.equal(bad!.origin, undefined)
  assert.equal(good!.origin, 'proactive')
  assert.deepEqual(good!.proactive, envelope)
  assert.deepEqual(await model.changes(), [])
})

test('the shared envelope cases validate as written', async () => {
  const cases = JSON.parse(await readFile(join(process.cwd(), '..', 'tests/fixtures/proactive-envelope/v1/cases.json'), 'utf8')) as {valid: unknown[], invalid: {case: string, value: unknown}[]}
  assert.ok(cases.valid.length >= 6 && cases.invalid.length >= 6)
  for (const value of cases.valid) assert.equal(proactiveEnvelopeSchema.safeParse(value).success, true, JSON.stringify(value).slice(0, 120))
  for (const {case: name, value} of cases.invalid) assert.equal(proactiveEnvelopeSchema.safeParse(value).success, false, name)
})

/** The desktop `a` beside a raw phone peer, with one phone message already synced. */
async function withPhone(extra: Obj = {}): Promise<{hub: FakeHub, keys: Keyring, a: Device, phoneModel: RawModel, mark: (set: Obj) => Promise<void>, shown: () => Obj}> {
  const {hub, keys, a} = pair()
  const phoneModel = new RawModel()
  const phone = OpLog.open({name: 'conversations', space: hub.space, model: phoneModel, options: {identity: new FakeIdentity('phone', keys), save: () => undefined}})
  phoneModel.queued = [{type: 'session.create', session: 'chat:main', title: null}, {type: 'message.append', session: 'chat:main', message: {id: 'p:1', role: 'assistant', text: '发票整理好了', at: at(), ...extra}}]
  await phone.sync(hub.as('phone'))
  await a.round()
  const mark = async (set: Obj): Promise<void> => {
    phoneModel.queued = [{type: 'message.mark', session: 'chat:main', message: 'p:1', set}]
    await phone.sync(hub.as('phone'))
    await a.round()
    await a.round()
    await phone.sync(hub.as('phone'))
  }
  const shown = (): Obj => a.conversations.current.items.find(i => i.id === 'chat:main')!.messages.find(m => m.id === 'p:1') as unknown as Obj
  return {hub, keys, a, phoneModel, mark, shown}
}
const formalOf = (model: LogModel): Obj[] => (model.snapshot().sessions as Obj[]).find(s => s.id === 'chat:main')!.messages as Obj[]
const marksSeen = (phone: RawModel): Obj[] => phone.seen.filter(op => op.type === 'message.mark')

test('feedback marked on the phone lands on the desktop message, follows changes and clears, with nothing sent back', async () => {
  const {a, phoneModel, mark, shown} = await withPhone()
  assert.equal(shown().feedback, undefined)
  await mark({feedback: 'like'})
  assert.equal(shown().feedback, 'like')
  await mark({feedback: 'dislike'})
  assert.equal(shown().feedback, 'dislike')
  assert.equal(formalOf(a.log.model).find(m => m.id === 'p:1')!.feedback, 'dislike')
  await mark({feedback: null})
  assert.equal('feedback' in shown(), false)
  assert.equal(a.log.hasUnsent, false)
  assert.deepEqual(await a.log.model.changes(), [])
  // The phone reads back only its own marks, none from the desktop.
  assert.equal(marksSeen(phoneModel).length, 3)
})

test('feedback carried by an append reaches the desktop and survives the snapshot and synced form without extra ops', async () => {
  const {a, shown} = await withPhone({feedback: 'like'})
  assert.equal(shown().feedback, 'like')
  assert.deepEqual(await a.log.model.changes(), [])
  const formal = formalOf(a.log.model)
  assert.equal(formal[0]!.feedback, 'like')
  const fresh = new MemoryConversations(), model = new ConversationSyncModel(fresh, null)
  await model.restore(a.log.model.snapshot())
  assert.equal(fresh.current.items[0]!.messages[0]!.feedback, 'like')
  assert.deepEqual(await model.changes(), [])
  assert.deepEqual(formalOf(model), formal)
})

test('a desktop feedback change not sent yet is not overwritten by the phone, and goes out as a mark', async () => {
  const {a, shown} = await withPhone({feedback: 'like'})
  await a.conversations.edit(state => { state.items[0]!.messages[0]!.feedback = 'dislike' })
  await a.log.model.apply([{op: {type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: null}, n: 99, at: at()}, from: 'phone', own: false}])
  assert.equal(shown().feedback, 'dislike')
  assert.deepEqual(await a.log.model.changes(), [{type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: 'dislike'}}])
  assert.deepEqual(await a.log.model.changes(), [])
})

test('a snapshot does not overwrite a feedback clear not sent yet', async () => {
  const {a, shown} = await withPhone({feedback: 'like'})
  const snapshot = a.log.model.snapshot()
  await a.conversations.edit(state => { delete state.items[0]!.messages[0]!.feedback; delete state.items[0]!.messages[0]!.feedback_at })
  await a.log.model.restore(snapshot)
  assert.equal('feedback' in shown(), false)
  assert.deepEqual(await a.log.model.changes(), [{type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: null}}])
  assert.deepEqual(await a.log.model.changes(), [])
  assert.equal('feedback' in shown(), false, 'the clear is not adopted back')
})

test('a snapshot does not overwrite a feedback change not sent yet', async () => {
  const {a, shown} = await withPhone({feedback: 'like'})
  const snapshot = a.log.model.snapshot()
  await a.conversations.edit(state => { state.items[0]!.messages[0]!.feedback = 'dislike' })
  await a.log.model.restore(snapshot)
  assert.equal(shown().feedback, 'dislike')
  assert.deepEqual(await a.log.model.changes(), [{type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: 'dislike'}}])
})

test('state from before the desktop held feedback: a synced like is written onto the message, not sent back as a clear', async () => {
  const {a, phoneModel, mark} = await withPhone({feedback: 'like'})
  // The same model state over a desktop store whose message has no feedback field, as the previous version left it.
  const old = new MemoryConversations()
  old.current = structuredClone(a.conversations.current)
  const message = old.current.items.find(i => i.id === 'chat:main')!.messages.find(m => m.id === 'p:1')!
  delete message.feedback
  delete message.feedback_at
  const prior = structuredClone(a.log.model.state)
  delete prior.feedback_adopted
  const model = new ConversationSyncModel(old, prior)
  assert.deepEqual(await model.changes(), [], 'no mark: in particular no feedback: null')
  const adopted = old.current.items.find(i => i.id === 'chat:main')!.messages.find(m => m.id === 'p:1')!
  assert.equal(adopted.feedback, 'like')
  assert.equal(adopted.feedback_at, adopted.created_at, 'timed by the message, not by the upgrade')
  assert.equal(formalOf(model)[0]!.feedback, 'like')
  assert.deepEqual(await model.changes(), [], 'converged')
  // Adoption runs once: a clear made on the desktop afterwards is a clear, sent as one, not filled back in.
  await old.edit(state => { const m = state.items.find(i => i.id === 'chat:main')!.messages.find(m => m.id === 'p:1')!; delete m.feedback; delete m.feedback_at })
  assert.deepEqual(await model.changes(), [{type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: null}}])
  assert.equal('feedback' in old.current.items.find(i => i.id === 'chat:main')!.messages.find(m => m.id === 'p:1')!, false)
  assert.equal((model.state as {feedback_adopted?: boolean}).feedback_adopted, true)
  // The live pair is untouched by it and the phone saw no mark from the desktop.
  await mark({feedback: 'dislike'})
  assert.equal(marksSeen(phoneModel).length, 1)
})

test('feedback adoption reaches the engine file even in a round with no ops: after a restart a local clear stays a clear', async () => {
  const {hub, keys, a} = await withPhone({feedback: 'like'})
  const old = new MemoryConversations()
  old.current = structuredClone(a.conversations.current)
  const message = (): Obj => old.current.items.find(i => i.id === 'chat:main')!.messages.find(m => m.id === 'p:1') as unknown as Obj
  delete message().feedback
  delete message().feedback_at
  const prior = structuredClone(a.log.model.state)
  delete prior.feedback_adopted
  // The engine file as the previous version left it; only `save` writes it.
  let saved: OpLogFile = {...structuredClone(a.log.file), model: prior}
  const options = {identity: new FakeIdentity('a', keys), save: (file: OpLogFile) => { saved = file }}
  const log = OpLog.open({name: 'conversations', space: hub.space, model: new ConversationSyncModel(old, structuredClone(prior)), options, file: structuredClone(saved)})
  await log.sync(hub.as('a'))
  assert.equal(message().feedback, 'like', 'adopted')
  assert.equal(log.hasUnsent, false, 'a round with nothing to send or read')
  assert.equal((saved.model as {feedback_adopted?: boolean}).feedback_adopted, true, 'the flag is on disk')
  // Cleared on the desktop, then a restart before the next round: the model comes back from the engine file.
  await old.edit(state => { const m = state.items.find(i => i.id === 'chat:main')!.messages.find(m => m.id === 'p:1')!; delete m.feedback; delete m.feedback_at })
  const restarted = new ConversationSyncModel(old, structuredClone(saved.model!))
  assert.deepEqual(await restarted.changes(), [{type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: null}}], 'the clear goes out')
  assert.equal('feedback' in message(), false, 'the old like is not adopted again')
})

test('a feedback mark that is neither null nor a string is refused whole and leaves both sides as they were', async () => {
  assert.equal(validConversationOp({type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: 42}}), false)
  assert.equal(validConversationOp({type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: {v: 'like'}}}), false)
  assert.equal(validConversationOp({type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: 'meh'}}), true, 'an unknown string is kept as before')
  assert.equal(validConversationOp({type: 'message.mark', session: 'chat:main', message: 'p:1', set: {feedback: null}}), true)
  const {a, mark, shown} = await withPhone({feedback: 'like'})
  await mark({feedback: 42, text: 'changed'})
  assert.equal(shown().feedback, 'like', 'the visible feedback stays')
  assert.equal(shown().text, '发票整理好了', 'nothing else of the mark applies either')
  assert.equal(formalOf(a.log.model)[0]!.feedback, 'like', 'the model keeps the value it had')
  assert.deepEqual(await a.log.model.changes(), [])
})

test('a feedback value the desktop cannot hold stays in the model only and is never sent back', async () => {
  const {a, phoneModel, mark, shown} = await withPhone({feedback: 'love'})
  assert.equal('feedback' in shown(), false)
  assert.deepEqual(await a.log.model.changes(), [])
  assert.equal(formalOf(a.log.model)[0]!.feedback, 'love')
  await mark({feedback: 'like'})
  assert.equal(shown().feedback, 'like')
  await mark({feedback: 'meh'})
  assert.equal('feedback' in shown(), false)
  assert.equal(a.log.hasUnsent, false)
  assert.deepEqual(await a.log.model.changes(), [])
  assert.equal(marksSeen(phoneModel).length, 2)
  assert.equal(formalOf(a.log.model)[0]!.feedback, 'meh')
  // Restored elsewhere, the unknown value is kept for the snapshot, not written onto the message.
  const fresh = new MemoryConversations(), model = new ConversationSyncModel(fresh, null)
  await model.restore(a.log.model.snapshot())
  assert.equal('feedback' in fresh.current.items[0]!.messages[0]!, false)
  assert.deepEqual(await model.changes(), [])
  assert.equal(formalOf(model)[0]!.feedback, 'meh')
})

test('a voiced bubble carries its report through sync, clipped and type-checked', async () => {
  const {syncedMessage: synced, validConversationOp: valid} = await import('../src/personal-agent/conversation-sync.js')
  const message = {id: 'feed:x', conversation_id: 'chat:main', role: 'assistant' as const, text: '收盘小结好啦。', report: '原报告', created_at: '2026-12-13T08:00:00.000Z'}
  const out = synced(message as any)
  assert.equal(out.report, '原报告')
  assert.equal(valid({session: 'chat:main', type: 'message.append', message: {...out, report: 1}}), false)
  assert.equal(valid({session: 'chat:main', type: 'message.append', message: out}), true)
})
