import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp, readFile, readdir, realpath, rm, writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {SpaceLogs, OWNER_PREFERENCE_FILE, useThisDeviceSettings, type SpaceLogsLink} from '../src/personal-agent/space-logs.js'
import {FileBindingStore, SpaceSync} from '../src/ledger-v2/space-sync.js'
import type {SettingsSyncModel} from '../src/personal-agent/settings-sync.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'

// 14 on the desktop host: two personal hosts kept in step through SpaceLogs over the in-process hub.

test('two desktop hosts share conversations, settings, names and the owner choice', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1')}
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
    await writeFile(join(a.directory, OWNER_PREFERENCE_FILE), JSON.stringify({preference: 'b'}))
    await a.logs.round()
    assert.equal(a.logs.lastError, null)
    await b.logs.round()
    assert.equal(b.logs.lastError, null)
    const seen = b.host.syncConversations().state().items.find(i => i.id === 'chat:main')!.messages
    assert.deepEqual(seen.map(m => m.text), ['my cat is Mochi'])
    assert.equal(b.host.syncSettings().read().user_name, '小雨')
    // The owner choice lands where the memory worker reads it.
    assert.deepEqual(JSON.parse(await readFile(join(b.directory, OWNER_PREFERENCE_FILE), 'utf8')), {preference: 'b'})
    assert.equal(b.logs.settings?.backgroundOwner, 'b')
    assert.equal(b.logs.settings?.deviceNames.a?.name, 'a mac')

    await b.host.syncConversations().edit(state => {
      state.items.find(i => i.id === 'chat:main')!.messages.push({id: 'b:1', conversation_id: 'chat:main', role: 'assistant', text: 'nice name', created_at: new Date().toISOString()})
    })
    await b.logs.round()
    await a.logs.round()
    assert.deepEqual(main().messages.map(m => m.text), ['my cat is Mochi', 'nice name'])
    assert.equal(a.logs.settings?.deviceNames.b?.model, 'Mac')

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
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1')}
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
    useThisDeviceSettings(b.directory)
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
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1')}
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

test('after a recover gives this desktop a new device id, its device entry is written under the new id', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  const hubs = {conversations: new FakeHub('space-1'), settings: new FakeHub('space-1')}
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

test('unbinding with the Space directory removes the log files and markers too', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-space-logs-')))
  try {
    const files = ['sync-owner.json', 'conversation-sync.json', 'settings-sync.json', 'settings-push', OWNER_PREFERENCE_FILE]
    for (const file of files) await writeFile(join(root, file), '{}')
    await writeFile(join(root, 'keep.json'), '{}')
    SpaceSync.unbind('desktop', new FileBindingStore(join(root, 'bindings')), root)
    assert.deepEqual((await readdir(root)).filter(f => f !== 'bindings'), ['keep.json'])
  } finally {
    await rm(root, {recursive: true, force: true})
  }
})
