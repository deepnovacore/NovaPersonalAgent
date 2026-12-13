import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp, readFile, readdir, realpath, rm, writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {SpaceLogs, OWNER_PREFERENCE_FILE, useThisDeviceSettings, type SpaceLogsLink} from '../src/personal-agent/space-logs.js'
import {scheduleKey} from '../src/ledger-v2/work-log.js'
import {CredentialsModel, apiKeyId} from '../src/ledger-v2/credentials-log.js'
import {DesktopCredentialBridge, composeCredentials} from '../src/desktop/space-credentials.js'
import {FEISHU_CREDENTIAL_ID, FeishuSyncedChatsSetting, FeishuSyncedCredential} from '../src/connectors/feishu/synced-credential.js'
import {randomBytes} from 'node:crypto'
import {FileBindingStore, SpaceSync} from '../src/ledger-v2/space-sync.js'
import {extractionOff, type DeviceInfo, type SettingsSyncModel} from '../src/personal-agent/settings-sync.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'
import {OpLog} from '../src/ledger-v2/op-log.js'
import {HubFailure} from '../src/ledger-v2/hub-client.js'
import type {Hub} from '../src/ledger-v2/sync.js'

// 14 on the desktop host: two personal hosts kept in step through SpaceLogs over the in-process hub.

test('two desktop hosts share conversations, settings, names and the owner choice', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  const keys = new Keyring()
  const desktop = async (name: string) => {
    const directory = join(root, name)
    const host = new PersonalAgentHost({path: join(directory, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    const identity = new FakeIdentity(name, keys)
    const link: SpaceLogsLink = {hubSpace: 'space-1', device: name, identity, isOwner: name === 'a', log: log => hubs[log as keyof typeof hubs].as(name)}
    const logs = new SpaceLogs({directory, host, link: () => link, self: {name: `${name} mac`, model: 'Mac'}})
    return {directory, host, logs}
  }
  const a = await desktop('a'), b = await desktop('b')
  try {
    const main = () => a.host.syncConversations().state().items.find(i => i.id === 'chat:main')!
    await a.host.syncConversations().edit(state => {
      state.items.find(i => i.id === 'chat:main')!.messages.push({id: 'a:1', conversation_id: 'chat:main', role: 'user', text: 'my cat is Mochi', created_at: new Date().toISOString()})
    })
    await a.host.syncSettings().write({user_name: '小雨'})
    await writeFile(join(a.directory, OWNER_PREFERENCE_FILE), JSON.stringify({preference: 'b', extraction: 'a'}))
    await a.logs.round()
    assert.equal(a.logs.lastError, null)
    await b.logs.round()
    assert.equal(b.logs.lastError, null)
    const seen = b.host.syncConversations().state().items.find(i => i.id === 'chat:main')!.messages
    assert.deepEqual(seen.map(m => m.text), ['my cat is Mochi'])
    assert.equal(b.host.syncSettings().read().user_name, '小雨')
    // The owner choice lands where the memory worker reads it.
    assert.deepEqual(JSON.parse(await readFile(join(b.directory, OWNER_PREFERENCE_FILE), 'utf8')), {preference: 'b', extraction: 'a'})
    assert.equal(b.logs.settings?.backgroundOwner, 'b')
    assert.equal(b.logs.settings?.extractionOwner, 'a')
    assert.equal(b.logs.settings?.deviceNames.a?.name, 'a mac')

    await b.host.syncConversations().edit(state => {
      state.items.find(i => i.id === 'chat:main')!.messages.push({id: 'b:1', conversation_id: 'chat:main', role: 'assistant', text: 'nice name', created_at: new Date().toISOString()})
    })
    await b.logs.round()
    await a.logs.round()
    assert.deepEqual(main().messages.map(m => m.text), ['my cat is Mochi', 'nice name'])
    assert.equal(a.logs.settings?.deviceNames.b?.model, 'Mac')

    // The work log rides the same rounds (16).
    const slot = '2026-12-03T08:00:00.000Z'
    assert.ok(a.logs.work?.write({type: 'schedule.claim', schedule: 'briefing', slot}))
    await a.logs.round()
    await b.logs.round()
    assert.equal(b.logs.work?.claim(scheduleKey('briefing', slot)).winner, 'a')

    // A restarted host picks up where its engine files left off.
    a.logs.stop()
    await a.host.close()
    const again = new PersonalAgentHost({path: join(a.directory, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await again.open()
    const link: SpaceLogsLink = {hubSpace: 'space-1', device: 'a', identity: new FakeIdentity('a', keys), isOwner: true, log: log => hubs[log as keyof typeof hubs].as('a')}
    const logs = new SpaceLogs({directory: a.directory, host: again, link: () => link})
    await logs.round()
    assert.equal(logs.lastError, null)
    assert.equal(again.syncConversations().state().items.find(i => i.id === 'chat:main')!.messages.length, 2)
    // Nothing was sent again: one record from each desktop.
    assert.equal(hubs.conversations.entries.length, 2)
    await again.close()
  } finally {
    await b.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('a round asked for while one runs runs once more after it, shared by every such call', async () => {
  // The owner choice is saved during a round that already read the old one: it must not wait for the minute timer.
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  try {
    const host = new PersonalAgentHost({path: join(root, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    let runs = 0
    const logs = new SpaceLogs({directory: join(root, 'space'), host, link: () => { runs++; return null }})
    const first = logs.round(), second = logs.round(), third = logs.round()
    assert.equal(second, third)
    await first
    await second
    assert.equal(runs, 2)
    await logs.round()
    assert.equal(runs, 3, 'an idle call runs at once, nothing queued')
    await host.close()
  } finally {
    await rm(root, {recursive: true, force: true})
  }
})

test('a round that fails still runs the one queued behind it, and stop() drops a queued round', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  try {
    const host = new PersonalAgentHost({path: join(root, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    let runs = 0
    // The first round fails outside the per-log guard (reading the link's members throws).
    const broken = {get members(): never { throw new Error('members_unreadable') }} as unknown as SpaceLogsLink
    const logs = new SpaceLogs({directory: join(root, 'space'), host, link: () => ++runs === 1 ? broken : null})
    const first = logs.round(), second = logs.round()
    await assert.rejects(first, /members_unreadable/)
    await second
    assert.equal(runs, 2, 'the queued round ran')
    const third = logs.round(), fourth = logs.round()
    assert.notEqual(fourth, second, 'no stale promise is handed out')
    await third
    await fourth
    assert.equal(runs, 4)

    const fifth = logs.round(), sixth = logs.round()
    logs.stop()
    await fifth
    await sixth
    assert.equal(runs, 5, 'nothing queued runs after stop()')

    // stop() then start(): a round asked for while the old one still runs is queued afresh, not the dropped one.
    const seventh = logs.round(), eighth = logs.round()
    logs.stop()
    const ninth = logs.round()
    assert.notEqual(ninth, eighth, 'the round dropped by stop() is not handed out again')
    await seventh
    await eighth
    await ninth
    assert.equal(runs, 7, 'the round asked for after stop() ran')
    await host.close()
  } finally {
    await rm(root, {recursive: true, force: true})
  }
})

test('without a binding the logs stay idle', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  try {
    const host = new PersonalAgentHost({path: join(root, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    const logs = new SpaceLogs({directory: join(root, 'space'), host})
    await logs.round()
    assert.equal(logs.lastError, null)
    assert.equal(logs.settings, null)
    await host.close()
  } finally {
    await rm(root, {recursive: true, force: true})
  }
})

test('the join flow can choose this desktop\'s settings before the logs first run', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  const keys = new Keyring()
  const desktop = async (name: string) => {
    const directory = join(root, name)
    const host = new PersonalAgentHost({path: join(directory, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    const link: SpaceLogsLink = {hubSpace: 'space-1', device: name, identity: new FakeIdentity(name, keys), isOwner: name === 'a', log: log => hubs[log as keyof typeof hubs].as(name)}
    return {directory, host, logs: new SpaceLogs({directory, host, link: () => link})}
  }
  const a = await desktop('a'), b = await desktop('b')
  try {
    await a.host.syncSettings().write({user_name: 'Space'})
    await a.logs.round()
    await b.host.syncSettings().write({user_name: 'Mine'})
    useThisDeviceSettings(b.directory, ['user_name'])
    await b.logs.round()
    assert.equal(b.logs.lastError, null)
    assert.equal(b.host.syncSettings().read().user_name, 'Mine')
    await assert.rejects(readFile(join(b.directory, 'settings-push')))
    await a.logs.round()
    assert.equal(a.host.syncSettings().read().user_name, 'Mine')
  } finally {
    await a.host.close()
    await b.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('the logs take the binding\'s identity each round, so a rekey or add is not stuck until restart', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  const keys = new Keyring(), stale = new Keyring()
  const desktop = async (name: string) => {
    const directory = join(root, name)
    const host = new PersonalAgentHost({path: join(directory, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    return {directory, host}
  }
  const a = await desktop('a'), b = await desktop('b')
  try {
    keys.epoch = 2
    const aLink: SpaceLogsLink = {hubSpace: 'space-1', device: 'a', identity: new FakeIdentity('a', keys), isOwner: true, log: log => hubs[log as keyof typeof hubs].as('a')}
    keys.grant('a', 2)
    const aLogs = new SpaceLogs({directory: a.directory, host: a.host, link: () => aLink})
    await a.host.syncSettings().write({user_name: 'Yu'})
    await aLogs.round()
    assert.equal(aLogs.lastError, null)
    // b's binding first holds only the old key, then the new one.
    let identity = new FakeIdentity('b', stale)
    const bLogs = new SpaceLogs({directory: b.directory, host: b.host, link: () => ({hubSpace: 'space-1', device: 'b', identity, isOwner: false, log: log => hubs[log as keyof typeof hubs].as('b')})})
    await bLogs.round()
    assert.equal(bLogs.lastError, 'missing_key')
    keys.grant('b', 2)
    identity = new FakeIdentity('b', keys)
    await bLogs.round()
    assert.equal(bLogs.lastError, null)
    assert.equal(b.host.syncSettings().read().user_name, 'Yu')
  } finally {
    await a.host.close()
    await b.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('a settings value this desktop cannot hold stays out, and the rest applies', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  try {
    const host = new PersonalAgentHost({path: join(root, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    await host.syncSettings().write({assistant_name: 'Mo'})
    await host.syncSettings().write({assistant_name: '', user_name: 'Yu', persona: {style: 'plain', preset: 'Not A Slug!'}})
    const view = host.syncSettings().read()
    assert.equal(view.assistant_name, 'Mo')
    assert.equal(view.user_name, 'Yu')
    await host.close()
  } finally {
    await rm(root, {recursive: true, force: true})
  }
})

test('17: a write main could not finish is answered with what it stored, and fails', async () => {
  const id = apiKeyId('https://api.deepseek.com'), stored = {[id]: {kind: 'api_key', value: {endpoint: 'https://api.deepseek.com', key: 'sk-1'}}}
  const bridge: DesktopCredentialBridge = new DesktopCredentialBridge(randomBytes(32), message => {
    queueMicrotask(() => bridge.receive({values: stored, failed: (message as {id: string}).id}))
  })
  bridge.receive({values: {}})
  await assert.rejects(bridge.binding.write({[id]: stored[id]!, 'chatgpt.x': null}), /credentials_write_failed/u)
  assert.deepEqual(await bridge.binding.read(), stored)
})

test('17: credentials ride the rounds once the binding is ready, and their engine file is sealed', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1'), credentials: new FakeHub('space-1')}
  const keys = new Keyring()
  const desktop = async (name: string) => {
    const directory = join(root, name)
    const host = new PersonalAgentHost({path: join(directory, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    const posted: Array<{id: string, values: Record<string, unknown>}> = []
    const bridge: DesktopCredentialBridge = new DesktopCredentialBridge(randomBytes(32), message => {
      const m = message as {id: string, values: Record<string, {kind: string, value: Record<string, unknown>} | null>}
      posted.push(m)
      // Main stores the values and answers with what it now holds.
      const current = Object.fromEntries(Object.entries(local).filter(([id]) => !(id in m.values)))
      for (const [id, v] of Object.entries(m.values)) if (v !== null) current[id] = v
      local = current
      queueMicrotask(() => bridge.receive({values: local, ack: m.id}))
    })
    let local: Record<string, {kind: string, value: Record<string, unknown>}> = {}
    const link: SpaceLogsLink = {hubSpace: 'space-1', device: name, identity: new FakeIdentity(name, keys), isOwner: name === 'a', members: new Set(['a', 'b']), log: log => hubs[log as keyof typeof hubs].as(name)}
    const logs = new SpaceLogs({directory, host, link: () => link, credentials: bridge})
    return {directory, host, logs, bridge, posted, set: (values: typeof local) => { local = values; bridge.receive({values}) }, local: () => local}
  }
  const a = await desktop('a'), b = await desktop('b')
  try {
    const id = apiKeyId('https://api.deepseek.com')
    await b.logs.round()
    // Not ready: no credentials log yet, nothing posted.
    assert.equal(b.logs.credentials?.entries[id], undefined)
    a.set({[id]: {kind: 'api_key', value: {endpoint: 'https://api.deepseek.com', key: 'sk-secret-1'}}})
    await a.logs.round()
    assert.equal(a.logs.lastError, null)
    b.set({})
    await b.logs.round()
    assert.equal(b.logs.lastError, null)
    assert.deepEqual(b.local()[id]?.value, {endpoint: 'https://api.deepseek.com', key: 'sk-secret-1'})
    const file = await readFile(join(b.directory, 'credentials-sync.json'), 'utf8')
    assert.ok(!file.includes('sk-secret-1'))
    assert.ok(file.includes('"tag"'))
  } finally {
    a.logs.stop()
    b.logs.stop()
    await a.host.close()
    await b.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('17: a restart keeps this device\'s baselines; a rejoin under a new device id never reads them as removals', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1'), credentials: new FakeHub('space-1')}
  const keys = new Keyring(), sealing = randomBytes(32)
  const desktop = async (directory: string, device: () => string) => {
    const host = new PersonalAgentHost({path: join(directory, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    let local: Record<string, {kind: string, value: Record<string, unknown>}> = {}
    const bridge: DesktopCredentialBridge = new DesktopCredentialBridge(sealing, message => {
      const m = message as {id: string, values: Record<string, {kind: string, value: Record<string, unknown>} | null>}
      const current = Object.fromEntries(Object.entries(local).filter(([id]) => !(id in m.values)))
      for (const [id, v] of Object.entries(m.values)) if (v !== null) current[id] = v
      local = current
      queueMicrotask(() => bridge.receive({values: local, ack: m.id}))
    })
    const link = (): SpaceLogsLink => ({hubSpace: 'space-1', device: device(), identity: new FakeIdentity(device(), keys), isOwner: device() === 'a',
      members: new Set(['a', 'b-old', 'b-new']), log: log => hubs[log as keyof typeof hubs].as(device())})
    const logs = new SpaceLogs({directory, host, link, credentials: bridge})
    return {host, logs, set: (values: typeof local) => { local = values; bridge.receive({values}) }, local: () => local}
  }
  const a = await desktop(join(root, 'a'), () => 'a')
  let bDevice = 'b-old'
  const bDir = join(root, 'b')
  let b = await desktop(bDir, () => bDevice)
  try {
    const id = apiKeyId('https://api.deepseek.com'), value = {endpoint: 'https://api.deepseek.com', key: 'sk-secret-1'}
    a.set({[id]: {kind: 'api_key', value}})
    await a.logs.round()
    // The first join adopts the key: its baseline lands in the engine file.
    b.set({})
    await b.logs.round()
    assert.deepEqual(b.local()[id]?.value, value)
    b.logs.stop()
    await b.host.close()
    // The same device again: its file is its own, so a key changed while it was stopped goes out.
    const changed = {endpoint: 'https://api.deepseek.com', key: 'sk-secret-2'}
    b = await desktop(bDir, () => bDevice)
    b.set({[id]: {kind: 'api_key', value: changed}})
    await b.logs.round()
    assert.equal(b.logs.lastError, null)
    assert.deepEqual(b.local()[id]?.value, changed, 'its own change is kept')
    await a.logs.round()
    assert.deepEqual(a.local()[id]?.value, changed)
    b.logs.stop()
    await b.host.close()
    // Joined again under a new device id, with the earlier file still on disk and no key here yet.
    bDevice = 'b-new'
    b = await desktop(bDir, () => bDevice)
    b.set({})
    await b.logs.round()
    assert.equal(b.logs.lastError, null)
    assert.deepEqual(b.local()[id]?.value, changed, 'the Space\'s value is adopted, not removed')
    await a.logs.round()
    assert.deepEqual(a.local()[id]?.value, changed, 'the other device keeps its key')
  } finally {
    a.logs.stop()
    b.logs.stop()
    await a.host.close()
    await b.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('after a recover gives this desktop a new device id, its device entry is written under the new id', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  const keys = new Keyring()
  try {
    const host = new PersonalAgentHost({path: join(root, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    let device = 'old'
    const link = (): SpaceLogsLink => ({hubSpace: 'space-1', device, identity: new FakeIdentity(device, keys), isOwner: true, log: log => hubs[log as keyof typeof hubs].as(device)})
    const logs = new SpaceLogs({directory: join(root, 'space'), host, link, self: {name: 'mac', model: 'Mac'}})
    await logs.round()
    device = 'new'
    await logs.round()
    assert.equal(logs.lastError, null)
    assert.deepEqual(Object.keys((logs.settings as SettingsSyncModel).deviceNames).sort(), ['new', 'old'])
    await host.close()
  } finally {
    await rm(root, {recursive: true, force: true})
  }
})

test('a desktop that starts without memory and then opens it clears extraction: false from its entry', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  const keys = new Keyring()
  const desktop = async (name: string, self: DeviceInfo) => {
    const host = new PersonalAgentHost({path: join(root, name, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    const link: SpaceLogsLink = {hubSpace: 'space-1', device: name, identity: new FakeIdentity(name, keys), isOwner: name === 'a', log: log => hubs[log as keyof typeof hubs].as(name)}
    return {host, logs: new SpaceLogs({directory: join(root, name), host, link: () => link, self})}
  }
  const a = await desktop('a', {name: 'a mac', model: 'Mac', extraction: false, extractionReason: 'no_memory_key'})
  const b = await desktop('b', {name: 'b mac', model: 'Mac'})
  try {
    await a.logs.round()
    await b.logs.round()
    assert.deepEqual(b.logs.settings?.deviceNames.a, {name: 'a mac', model: 'Mac', extraction: false, extractionReason: 'no_memory_key'})
    assert.deepEqual(extractionOff((JSON.parse(await readFile(join(root, 'b', 'settings-sync.json'), 'utf8')) as {model?: unknown}).model), new Set(['a']))
    // Its memory opened with models: the entry follows.
    a.logs.setSelf({name: 'a mac', model: 'Mac'})
    await a.logs.round()
    await b.logs.round()
    assert.deepEqual(b.logs.settings?.deviceNames.a, {name: 'a mac', model: 'Mac'})
    assert.deepEqual(extractionOff((JSON.parse(await readFile(join(root, 'b', 'settings-sync.json'), 'utf8')) as {model?: unknown}).model), new Set())
  } finally {
    await a.host.close(); await b.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('an entry another process sent under this device id is put right even though this device sent its own before', async () => {
  // The desktop and its background turn share one device id: an entry the turn sent must not stick because the
  // desktop's own last send already matches what it says now.
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  const keys = new Keyring()
  const open = async (directory: string, self: DeviceInfo) => {
    const host = new PersonalAgentHost({path: join(root, directory, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    const link: SpaceLogsLink = {hubSpace: 'space-1', device: 'mac', identity: new FakeIdentity('mac', keys), isOwner: true, log: log => hubs[log as keyof typeof hubs].as('mac')}
    return {host, logs: new SpaceLogs({directory: join(root, directory), host, link: () => link, self})}
  }
  const desktop = await open('desktop', {name: 'mac', model: 'Mac'})
  const turn = await open('turn', {name: 'mac', model: 'Mac', extraction: false, extractionReason: 'no_memory_key'})
  const phoneHost = new PersonalAgentHost({path: join(root, 'phone', 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
  await phoneHost.open()
  const phoneLink: SpaceLogsLink = {hubSpace: 'space-1', device: 'phone', identity: new FakeIdentity('phone', keys), isOwner: false, log: log => hubs[log as keyof typeof hubs].as('phone')}
  const phone = new SpaceLogs({directory: join(root, 'phone'), host: phoneHost, link: () => phoneLink, self: {name: 'phone', model: 'iPhone'}})
  try {
    await desktop.logs.round()
    await turn.logs.round()
    await desktop.logs.round()
    assert.deepEqual(desktop.logs.settings?.deviceNames.mac, {name: 'mac', model: 'Mac'}, 'the desktop said again what it is now')
    // Another member reads the corrected entry from the hub, not just the writer's own model.
    await phone.round()
    assert.deepEqual(phone.settings?.deviceNames.mac, {name: 'mac', model: 'Mac'})
    await phoneHost.close()
  } finally {
    await desktop.host.close(); await turn.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('unbinding with the Space directory removes the log files and markers too', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  try {
    const files = ['sync-owner.json', 'conversation-sync.json', 'settings-sync.json', 'settings-push', OWNER_PREFERENCE_FILE,
      'work-sync.json', 'credentials-sync.json', 'schedule-sync.json', 'space-tasks-delivered.json']
    for (const file of files) await writeFile(join(root, file), '{}')
    await writeFile(join(root, 'keep.json'), '{}')
    SpaceSync.unbind('desktop', new FileBindingStore(join(root, 'bindings')), root)
    assert.deepEqual((await readdir(root)).filter(f => f !== 'bindings'), ['keep.json'])
  } finally {
    await rm(root, {recursive: true, force: true})
  }
})

test('a synced Space\'s refresher waits while this desktop\'s credential values have not arrived', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  try {
    const host = new PersonalAgentHost({path: join(root, 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
    await host.open()
    const directory = join(root, 'space')
    const {mkdir} = await import('node:fs/promises')
    await mkdir(directory, {recursive: true})
    const credentials = {binding: {} as never, ready: () => false, subscribe: () => () => {}, key: randomBytes(32)}
    const decided = () => {
      const logs = new SpaceLogs({directory, host, credentials})
      return Promise.race([logs.refresher.decide('chatgpt').then(() => 'decided', () => 'unavailable'), new Promise(resolve => setTimeout(() => resolve('waiting'), 400))])
    }
    // Shared, or an owner file that does not read: wait.
    await writeFile(join(directory, 'sync-owner.json'), JSON.stringify({sole: false}))
    assert.equal(await decided(), 'waiting')
    await writeFile(join(directory, 'sync-owner.json'), '{not json')
    assert.equal(await decided(), 'waiting')
    // Never shared: decide alone.
    await rm(join(directory, 'sync-owner.json'))
    assert.equal(await decided(), 'decided')
    await host.close()
  } finally {
    await rm(root, {recursive: true, force: true})
  }
})

// docs/specs/space-source-sync.md: the `sources` log a phone writes and this desktop only reads.
async function sourcesDesktop(root: string, log: (name: string) => Hub, members: () => Set<string>, diagnostic?: (line: string) => void) {
  const keys = new Keyring()
  const host = new PersonalAgentHost({path: join(root, 'mac', 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
  await host.open()
  const received: {sender: string, ops: string[]}[] = [], forgotten: string[] = []
  host.receiveSourceInputs = async (scope, items) => { received.push({sender: scope.sender, ops: items.map(item => item.opId)}) }
  host.forgetSourceSender = async scope => { forgotten.push(`${scope.space}/${scope.sender}`) }
  const identity = new FakeIdentity('mac', keys), phone = new FakeIdentity('phone', keys)
  const logs = new SpaceLogs({directory: join(root, 'mac'), host, link: () => ({hubSpace: 'space-1', device: 'mac', identity, isOwner: true, members: members(), log}), ...(diagnostic ? {diagnostic} : {})})
  return {host, logs, received, forgotten, phone}
}

/** Writes [ops] to the `sources` hub as [identity], the way the phone's log does. */
async function phoneWrites(hub: FakeHub, identity: FakeIdentity, ops: Record<string, unknown>[]): Promise<void> {
  let pending = ops
  const model = {state: {}, changes: async () => { const out = pending; pending = []; return out }, apply: async () => {}, snapshot: () => ({}), restore: async () => {}, erases: () => false, valid: () => true}
  await OpLog.open({name: 'sources', space: 'space-1', model, options: {identity, save: () => {}}}).sync(hub.as(identity.device))
}

test('sources: a phone\'s inputs reach the host; a removed member is forgotten once', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  let members = new Set(['mac', 'phone'])
  const d = await sourcesDesktop(root, log => hubs[log as keyof typeof hubs].as('mac'), () => members)
  try {
    await phoneWrites(hubs.sources, d.phone, [{id: 'g1', type: 'source.grant', source_id: 'chat-1', revision: 1},
      {id: 'f1', type: 'source.fact', source_id: 'chat-1', grant_revision: 1, resource_id: 'm1', source_version: 'v1', source_kind: 'im', text: 'hi', relation: 'self', occurred_at: new Date().toISOString()}])
    await d.logs.round()
    assert.equal(d.logs.lastError, null)
    assert.deepEqual(d.received, [{sender: 'phone', ops: ['g1', 'f1']}])
    assert.ok(JSON.parse(await readFile(join(root, 'mac', 'sources-sync.json'), 'utf8')).model.senders.phone, 'the engine file keeps what was taken')
    await d.logs.round()
    assert.equal(d.received.length, 1)
    assert.deepEqual(d.forgotten, [])
    members = new Set(['mac'])
    await d.logs.round()
    assert.deepEqual(d.forgotten, ['space-1/phone'])
    await d.logs.round()
    assert.deepEqual(d.forgotten, ['space-1/phone'])
    assert.equal(JSON.parse(await readFile(join(root, 'mac', 'sources-sync.json'), 'utf8')).model.senders.phone, undefined)
  } finally {
    await d.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('sources: a hub that does not keep the log yet is not a failure, and a failing sources log holds back no other', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  let refusal: Error = new HubFailure('invalid_log', 400)
  const fail = async (): Promise<never> => { throw refusal }
  const refusing = {append: fail, read: fail, status: fail, getSnapshot: fail, putSnapshot: fail} as unknown as Hub
  const d = await sourcesDesktop(root, log => log === 'sources' ? refusing : hubs[log as keyof typeof hubs].as('mac'), () => new Set(['mac']))
  const say = (id: string) => d.host.syncConversations().edit(state => {
    state.items.find(i => i.id === 'chat:main')!.messages.push({id, conversation_id: 'chat:main', role: 'user', text: id, created_at: new Date().toISOString()})
  })
  try {
    await say('mac:1')
    await d.logs.round()
    assert.equal(d.logs.lastError, null)
    const sent = hubs.conversations.entries.length
    assert.ok(sent > 0 && hubs.settings.entries.length > 0, 'the other logs synced')
    refusal = new HubFailure('unreachable')
    await say('mac:2')
    await d.logs.round()
    assert.equal(d.logs.lastError, 'unreachable')
    assert.ok(hubs.conversations.entries.length > sent, 'conversations still went out')
  } finally {
    await d.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('a hub too old for sources and derived: the round succeeds, the logs it refused are named once, and clear once they sync', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  let old = true
  const fail = async (): Promise<never> => { throw new HubFailure('invalid_log', 400) }
  const refusing = {append: fail, read: fail, status: fail, getSnapshot: fail, putSnapshot: fail} as unknown as Hub
  const lines: string[] = []
  const d = await sourcesDesktop(root, log => old && (log === 'sources' || log === 'derived') ? refusing : hubs[log as keyof typeof hubs].as('mac'), () => new Set(['mac']), line => lines.push(line))
  try {
    assert.deepEqual(d.logs.hubMissingLogs, [])
    await d.logs.round()
    assert.equal(d.logs.lastError, null)
    assert.deepEqual(d.logs.hubMissingLogs, ['derived', 'sources'])
    assert.ok(hubs.settings.entries.length > 0, 'the other logs synced')
    await d.logs.round()
    assert.deepEqual(lines, ['[space-logs] hub_outdated logs=derived,sources'], 'said once, not every round')
    old = false
    await d.logs.round()
    assert.equal(d.logs.lastError, null)
    assert.deepEqual(d.logs.hubMissingLogs, [])
    assert.deepEqual(lines, ['[space-logs] hub_outdated logs=derived,sources', '[space-logs] hub_outdated cleared'])
  } finally {
    await d.host.close()
    await rm(root, {recursive: true, force: true})
  }
})

/** Writes [ops] to log [name] as [identity], the way the phone's logs do. */
async function writesAs(name: string, hub: FakeHub, identity: FakeIdentity, ops: Record<string, unknown>[]): Promise<void> {
  let pending = ops
  const model = {state: {}, changes: async () => { const out = pending; pending = []; return out }, apply: async () => {}, snapshot: () => ({}), restore: async () => {}, erases: () => false, valid: () => true}
  await OpLog.open({name, space: 'space-1', model, options: {identity, save: () => {}}}).sync(hub.as(identity.device))
}
const until = async (check: () => boolean, what: string): Promise<void> => {
  for (let n = 0; n < 400 && !check(); n++) await new Promise(resolve => setTimeout(resolve, 5))
  assert.ok(check(), what)
}

test('Phase 2: the phone\'s Feishu login and chats reach the desktop; a refresh here goes out at once, a rejection never as a removal', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1'), credentials: new FakeHub('space-1')}
  const keys = new Keyring(), mac = new FakeIdentity('mac', keys), phone = new FakeIdentity('phone', keys)
  const host = new PersonalAgentHost({path: join(root, 'mac', 'personal.json'), userScope: 'test', memory: () => undefined, pool: new SuggestionPool(), evidence: () => null})
  await host.open()
  const main: Record<string, unknown>[] = []
  const bridge = {key: randomBytes(32), ready: () => true, subscribe: () => () => {},
    binding: {read: async () => ({}), write: async (values: Record<string, unknown>) => { main.push(values) }}}
  const slot = new FeishuSyncedCredential(join(root, 'mac', 'feishu'), bridge.key), chats = new FeishuSyncedChatsSetting(join(root, 'mac', 'feishu'))
  host.setExtraSettings(chats)
  const logs = new SpaceLogs({directory: join(root, 'mac'), host, intervalMs: 3_600_000,
    link: () => ({hubSpace: 'space-1', device: 'mac', identity: mac, isOwner: true, members: new Set(['mac', 'phone']), log: name => hubs[name as keyof typeof hubs].as('mac')}),
    credentials: composeCredentials(bridge, new Map([[FEISHU_CREDENTIAL_ID, slot]]))})
  const login = (token: string) => ({brand: 'feishu', app_id: 'cli_a1', app_secret: 's', open_id: 'ou_me', access_token: token, expires_at: Date.now() + 7_200_000,
    refresh_token: 'r-' + token, refresh_expires_at: Date.now() + 86_400_000, scopes: ['offline_access', 'im:chat:read', 'im:message:readonly']})
  // What a phone that reads the log now holds for the login.
  const phoneReads = async () => {
    const model = new CredentialsModel({read: async () => ({}), write: async () => {}})
    await OpLog.open({name: 'credentials', space: 'space-1', model, options: {identity: phone, save: () => {}}}).pull(hubs.credentials.as('phone'))
    const entry = model.entry(FEISHU_CREDENTIAL_ID)
    return entry?.deleted ? 'deleted' : {generation: entry?.generation, token: entry?.value?.access_token}
  }
  try {
    await writesAs('credentials', hubs.credentials, phone, [{type: 'credential.set', credential: FEISHU_CREDENTIAL_ID, kind: 'connector', generation: 1, value: login('u-1')}])
    await writesAs('settings', hubs.settings, phone, [{type: 'setting.set', key: 'feishu.chats', value: {chats: ['oc_a'], all_history: false}}])
    await logs.round()
    assert.equal(logs.lastError, null)
    assert.equal(slot.value()?.access_token, 'u-1')
    assert.deepEqual(chats.value(), {chats: ['oc_a'], all_history: false, all_accessible: false, excluded: []})
    assert.ok(main.every(values => !(FEISHU_CREDENTIAL_ID in values)), 'main never sees the phone\'s Feishu login')
    // The device entry says it pulls; the settings log accepts it.
    logs.setSelf({name: 'Mac', model: 'Mac', feishu: true})
    await logs.round()
    assert.equal(logs.settings!.deviceNames.mac?.feishu, true)

    logs.start()
    await logs.settle()
    // A refresh here: out at once, not at the next interval.
    slot.write(login('u-2'))
    await until(() => logs.credentials?.entry(FEISHU_CREDENTIAL_ID)?.generation === 2, 'the refreshed login went out without waiting for the interval')
    await logs.settle()
    assert.deepEqual(await phoneReads(), {generation: 2, token: 'u-2'})
    // Feishu refused it: no removal goes out, the phone keeps its login.
    slot.reject(slot.value()!)
    await logs.round()
    assert.equal(slot.value(), null)
    assert.deepEqual(await phoneReads(), {generation: 2, token: 'u-2'})
    // The file no longer opens: the Space's value comes back instead of a removal.
    await writeFile(slot.path, 'garbage')
    await logs.round()
    assert.equal(slot.value()?.access_token, 'u-2')
    assert.deepEqual(await phoneReads(), {generation: 2, token: 'u-2'})
  } finally {
    logs.stop()
    await logs.settle()
    await host.close()
    await rm(root, {recursive: true, force: true})
  }
})

test('derived: this desktop publishes its Timeline and profile only while it updates them, and a failing read holds back nothing', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1'), work: new FakeHub('space-1'), sources: new FakeHub('space-1'), derived: new FakeHub('space-1')}
  const d = await sourcesDesktop(root, log => hubs[log as keyof typeof hubs].as('mac'), () => new Set(['mac', 'phone']))
  const fixture = JSON.parse(await readFile(new URL('../../../clients/flutter/test/sync/fixtures/derived-ops.json', import.meta.url), 'utf8')) as {ops: Record<string, unknown>[]}
  const card = fixture.ops.find(op => op.type === 'derived.card.set')!
  let reads = 0
  let results: () => Promise<unknown> = async () => {
    reads++
    return {cards: [{card_id: 'c1', card: card.card, refs: card.refs, feishu_refs: card.feishu_refs, foreign_refs: 0}], timeline: {local_date: '2026-12-10', card_ids: ['c1']}, profile: null}
  }
  d.host.derivedResults = (() => results()) as typeof d.host.derivedResults
  try {
    // Another device owns the Timeline (an unreadable decision errs on not doing the work).
    await writeFile(join(root, 'mac', 'sync-owner.json'), '{not json')
    await d.logs.round()
    assert.equal(d.logs.lastError, null)
    assert.equal(reads, 0)
    assert.equal(hubs.derived.entries.length, 0)
    await rm(join(root, 'mac', 'sync-owner.json'))
    await d.logs.round()
    assert.equal(d.logs.lastError, null)
    assert.equal(reads, 1)
    assert.equal(hubs.derived.entries.length, 1, 'the card and the timeline in one entry')
    results = async () => { throw Error('boom') }
    await d.logs.round()
    assert.equal(d.logs.lastError, null, 'a failed read is no change, not a failed round')
    assert.equal(hubs.derived.entries.length, 1)
  } finally {
    await d.host.close()
    await rm(root, {recursive: true, force: true})
  }
})
