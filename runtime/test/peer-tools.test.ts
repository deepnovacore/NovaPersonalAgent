import {test} from 'node:test'
import assert from 'node:assert/strict'
import {OpLog, type OpLogFile} from '../src/ledger-v2/op-log.js'
import {SettingsSyncModel, deviceKey, extractionOff, type DeviceTools, type SettingsBinding} from '../src/personal-agent/settings-sync.js'
import {callPeerTool, peerToolEntries, peerToolName, type DeviceCaller} from '../src/personal-agent/peer-tools.js'
import type {JsonValue} from '../src/core/events.js'
import {desktopPeerTools} from '../src/personal-agent/source-read-peer.js'
import {FakeHub, FakeIdentity, Keyring} from './support/sync-fake-hub.js'

// 15 §P3 on the desktop: published tools in the settings log and the model-facing peer tools.

class MemorySettings implements SettingsBinding {
  values: Record<string, unknown> = {}
  read(): Record<string, unknown> { return {...this.values} }
  async write(next: Record<string, unknown>): Promise<void> { Object.assign(this.values, next) }
}

/** Another computer's catalogue. */
const desktopTools: DeviceTools = {kind: 'desktop', tools: [
  {name: 'run_command', title: '运行命令', description: 'Run a command.', parameters: {type: 'object', properties: {}}, readonly: false},
  {name: 'read_file', title: '读文件', description: 'Read a file.', parameters: {type: 'object', properties: {}}, readonly: true},
]}
const phoneTools: DeviceTools = {kind: 'phone', tools: [{name: 'calendar_read', title: '读日历', description: 'Read events.', parameters: {type: 'object', properties: {}}, readonly: true}]}

function member(hub: FakeHub, keys: Keyring, name: string, tools?: DeviceTools) {
  const settings = new MemorySettings()
  const model = new SettingsSyncModel(settings, null, name, {name: `${name} device`, model: 'x'})
  if (tools) model.tools = tools
  const log = OpLog.open({name: 'settings', space: hub.space, model, options: {identity: new FakeIdentity(name, keys), save: (_: OpLogFile) => {}, maxEntryBytes: hub.maxEntryBytes}})
  return {settings, model, round: () => log.sync(hub.as(name))}
}

test('each device publishes its own tools; another device cannot write them', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const a = member(hub, keys, 'a', desktopTools)
  const b = member(hub, keys, 'b', phoneTools)
  // a tries to speak for b: dropped on apply.
  a.settings.values['device.b.tools'] = {kind: 'desktop', tools: []}
  await a.round()
  await b.round()
  await a.round()
  assert.deepEqual(b.model.deviceTools.a?.tools.map(t => t.name), ['run_command', 'read_file'])
  assert.deepEqual(a.model.deviceTools.b, phoneTools)
  // The tools entry never shows up as a device name.
  assert.deepEqual(Object.keys(b.model.deviceNames).sort(), ['a', 'b'])
})

test('a device that learns no memories says so in its entry, and the others read it from the saved state', async () => {
  const hub = new FakeHub('space-1'), keys = new Keyring()
  const desktop = member(hub, keys, 'd')
  desktop.model.self = {name: 'd device', model: 'x', extraction: false}
  const phone = member(hub, keys, 'p')
  await desktop.round()
  await phone.round()
  assert.equal(phone.model.deviceNames.d?.extraction, false)
  // The desktop's worker reads the same set from the log's saved model (settings-sync.json).
  assert.deepEqual([...extractionOff(phone.model.state)], ['d'])
  // Models set up: the entry drops the flag and the device is a candidate again.
  desktop.model.self = {name: 'd device', model: 'x'}
  await desktop.round()
  await phone.round()
  assert.deepEqual([...extractionOff(phone.model.state)], [])
  const model = new SettingsSyncModel(new MemorySettings())
  assert.equal(model.valid({type: 'setting.set', key: 'device.d', value: {name: 'x', model: 'y', extraction: true}} as never), false)
})

test('tool entries are validated', () => {
  const model = new SettingsSyncModel(new MemorySettings())
  const set = (key: string, value: unknown) => model.valid({type: 'setting.set', key, value} as never)
  assert.equal(set('device.a.tools', phoneTools), true)
  assert.equal(set('device.a.tools', null), true)
  assert.equal(set('device.a.tools', {kind: 'tv', tools: []}), false)
  assert.equal(set('device.a.tools', {kind: 'phone', tools: [{...phoneTools.tools[0], name: 'Bad Name'}]}), false)
  assert.equal(set('device.a.tools', {kind: 'phone', tools: [phoneTools.tools[0], phoneTools.tools[0]]}), false)
  assert.equal(set('device.a.tools', {kind: 'phone', tools: [{...phoneTools.tools[0], parameters: {type: 'string'}}]}), false)
  assert.equal(set('device.a.other', {name: 'x', model: 'y'}), false)
  assert.equal(set('device.a', phoneTools), false)
  assert.deepEqual(deviceKey('device.a-1.tools'), {device: 'a-1', tools: true})
  assert.equal(deviceKey('device.'), null)
})

test('peer tools carry the device prefix and skip this device', () => {
  const tools = {me: desktopTools, p: phoneTools}
  const entries = peerToolEntries(tools, {}, 'me', 'zh-CN')
  assert.deepEqual(entries.map(e => e.name), [peerToolName('p', 'calendar_read')])
  assert.match(entries[0]!.description, /^手机：读日历/u)
  assert.match(entries[0]!.name, /^peer_[0-9a-f]{8}_calendar_read$/u)
  // Same wire name the phone gives (clients/flutter/test/sync/peer_tools_test.dart).
  assert.equal(peerToolName('phone-1', 'run_command'), 'peer_aba4c53b_run_command')
  // Two of a kind: the device name tells them apart.
  const two = peerToolEntries({d1: desktopTools, d2: desktopTools}, {d1: {name: 'Studio', model: 'Mac'}, d2: {name: 'Air', model: 'Mac'}}, 'p', 'zh-CN')
  assert.ok(two.some(e => e.description.startsWith('电脑（Studio）：运行命令')))
  assert.ok(two.some(e => e.description.startsWith('电脑（Air）：读文件')))
  assert.equal(new Set(two.map(e => e.name)).size, 4)
  // A removed device keeps its entry in the log but is no longer offered.
  assert.deepEqual(peerToolEntries(tools, {}, 'me', 'zh-CN', new Set(['me'])), [])
  assert.equal(peerToolEntries(tools, {}, 'me', 'zh-CN', new Set(['me', 'p'])).length, 1)
  // A desktop's source_read is read through the reader's own messages tool, never as a raw peer tool.
  assert.deepEqual(peerToolEntries({d: desktopPeerTools()}, {}, 'me', 'zh-CN'), [])
})

test('a call reports offline at once and maps the callee codes', async () => {
  const [entry] = peerToolEntries({p: phoneTools}, {}, 'me', 'zh-CN')
  const calls: unknown[] = []
  const reply = (outcome: {value?: JsonValue, error?: string}): DeviceCaller => async (...args) => { calls.push(args); return outcome }
  assert.deepEqual(await callPeerTool(reply({error: 'offline'}), entry!, {}, 'zh-CN'), {status: 'failed', device: '手机', code: 'device_offline', message: '设备不在线'})
  assert.deepEqual(calls[0], ['p', 'tool.calendar_read', {}, 120_000])
  assert.deepEqual(await callPeerTool(reply({value: {events: []}}), entry!, {}, 'zh-CN'), {status: 'completed', device: '手机', result: {events: []}})
  const approval = await callPeerTool(reply({error: 'approval_required'}), entry!, {}, 'zh-CN') as Record<string, unknown>
  assert.equal(approval.code, 'approval_required')
  assert.equal((await callPeerTool(reply({error: 'timeout'}), entry!, {}, 'zh-CN') as Record<string, unknown>).verified, false)
  assert.equal((await callPeerTool(reply({error: 'stale'}), entry!, {}, 'zh-CN') as Record<string, unknown>).verified, false)
  const dropped = await callPeerTool(reply({error: 'disconnected'}), entry!, {}, 'zh-CN') as Record<string, unknown>
  assert.deepEqual([dropped.code, dropped.verified], ['disconnected', false])
  const thrown = await callPeerTool(async () => { throw Error('gone') }, entry!, {}, 'zh-CN') as Record<string, unknown>
  assert.equal(thrown.code, 'disconnected')
  assert.equal(thrown.verified, false)
})
