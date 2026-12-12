import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp, realpath, rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {buildDeviceUsage, deviceUsage, DEVICE_USAGE_MAX_BYTES, usageBytes, usageFeature, usageToPublish, usageVendor, USAGE_PUBLISH_INTERVAL_MS, USAGE_REFRESH_MS, type DeviceUsage} from '../src/usage/device-usage.js'
import {accumulate, parseUsageSnapshot, type UsageRow} from '../src/usage/summary.js'
import {UsageLedger} from '../src/usage/ledger.js'
import {deviceKey, deviceUsageKey, keyOwner, SettingsSyncModel} from '../src/personal-agent/settings-sync.js'
import type {UsageReport} from '../src/realtime/usage.js'

// docs/specs/usage-cross-device.md: `device.<id>.usage`, the monthly summary each device publishes for the others.

const totals = {cny: 1.5, usd: 0, calls: 3, unpriced: 1}
const valid = (): DeviceUsage => ({v: 1, updatedAt: '2026-12-12T10:00:00.000Z', priceDate: '2026-12-11', months: [
  {month: '2026-12', ...totals, vendors: [{id: 'deepseek', ...totals, models: [{id: 'deepseek-flash', ...totals}]}], features: [{id: 'chat', ...totals}]},
  {month: '2026-11', ...totals, vendors: [], features: [{id: 'something-new', ...totals}]},
]})

test('the usage validator takes the contract shape and drops any value that breaks one rule', () => {
  assert.ok(deviceUsage(valid()))
  assert.ok(deviceUsage({...valid(), months: []}))
  const noModels = valid(); delete noModels.months[0]!.vendors[0]!.models
  assert.ok(deviceUsage(noModels), 'a trimmed vendor may come without models')
  const emptyModels = valid(); emptyModels.months[0]!.vendors[0]!.models = []
  assert.ok(deviceUsage(emptyModels), 'or with none left')
  const constructorId = valid(); constructorId.months[0]!.vendors[0]!.id = 'constructor'; constructorId.months[0]!.features[0]!.id = '__proto__'
  assert.ok(deviceUsage(constructorId), 'any 1–128 character id is an id')
  const bad: [string, (v: DeviceUsage) => void][] = [
    ['version', v => { v.v = 2 as 1 }],
    ['updatedAt type', v => { v.updatedAt = 1 as unknown as string }],
    ['updatedAt length', v => { v.updatedAt = 'x'.repeat(41) }],
    ['priceDate missing', v => { delete (v as Partial<DeviceUsage>).priceDate }],
    ['four months', v => { v.months.push({...v.months[1]!, month: '2026-10'}, {...v.months[1]!, month: '2026-09'}) }],
    ['oldest first', v => { v.months.reverse() }],
    ['repeated month', v => { v.months[1]!.month = '2026-12' }],
    ['month 13', v => { v.months[0]!.month = '2026-13' }],
    ['month format', v => { v.months[0]!.month = '2026-1' }],
    ['negative money', v => { v.months[0]!.cny = -1 }],
    ['infinite money', v => { v.months[0]!.usd = Infinity }],
    ['string money', v => { v.months[0]!.vendors[0]!.cny = '1' as unknown as number }],
    ['fractional calls', v => { v.months[0]!.calls = 1.5 }],
    ['negative unpriced', v => { v.months[0]!.features[0]!.unpriced = -1 }],
    ['empty id', v => { v.months[0]!.vendors[0]!.id = '' }],
    ['long id', v => { v.months[0]!.features[0]!.id = 'x'.repeat(129) }],
    ['41 vendors', v => { v.months[0]!.vendors = Array.from({length: 41}, (_, i) => ({id: 'v' + i, ...totals})) }],
    ['21 models', v => { v.months[0]!.vendors[0]!.models = Array.from({length: 21}, (_, i) => ({id: 'm' + i, ...totals})) }],
    ['13 features', v => { v.months[0]!.features = Array.from({length: 13}, (_, i) => ({id: 'f' + i, ...totals})) }],
    ['features missing', v => { delete (v.months[0] as Partial<DeviceUsage['months'][0]>).features }],
    ['updatedAt not a date', v => { v.updatedAt = 'yesterday' }],
    ['unsafe calls', v => { v.months[0]!.calls = 2 ** 53 }],
    ['null model', v => { v.months[0]!.vendors[0]!.models = [null as unknown as DeviceUsage['months'][0]['vendors'][0]] }],
    ['string model', v => { v.months[0]!.vendors[0]!.models = ['m' as unknown as DeviceUsage['months'][0]['vendors'][0]] }],
    ['models on a model', v => { (v.months[0]!.vendors[0]!.models![0] as unknown as Record<string, unknown>).models = [] }],
    ['models on a feature', v => { (v.months[0]!.features[0] as unknown as Record<string, unknown>).models = [] }],
    ['over 8 KB', v => { v.months[0]!.vendors = Array.from({length: 40}, (_, i) => ({id: 'v'.repeat(120) + i, ...totals, models: [{id: 'm'.repeat(100), ...totals}]})) }],
  ]
  for (const [name, change] of bad) {
    const value = valid()
    change(value)
    assert.equal(deviceUsage(value), null, name)
  }
  for (const v of [null, [], 'x', {v: 1}]) assert.equal(deviceUsage(v), null)
})

test('the settings log keeps device.<id>.usage per device, written only by its owner', async () => {
  assert.equal(deviceKey('device.mac.usage'), null, 'not a device-info key')
  assert.equal(deviceUsageKey('device.mac.usage'), 'mac')
  assert.equal(deviceUsageKey('device..usage'), null)
  assert.equal(keyOwner('device.mac.usage'), 'mac')
  const model = new SettingsSyncModel({read: () => ({}), write: () => Promise.resolve()}, null, 'mac')
  const set = (value: unknown, key = 'device.phone.usage') => model.valid({type: 'setting.set', key, value})
  assert.equal(set(valid()), true)
  assert.equal(set(null), true)
  assert.equal(set({...valid(), v: 2}), false)
  assert.equal(set(valid(), 'device.a.b.usage'), false)
  await model.apply([{op: {type: 'setting.set', key: 'device.phone.usage', value: valid()}, from: 'phone', own: false},
    {op: {type: 'setting.set', key: 'device.other.usage', value: valid()}, from: 'phone', own: false}])
  assert.deepEqual(Object.keys(model.deviceUsage), ['phone'], 'a device cannot write another one\'s usage')
  // This device's own value goes out once it is set, and only it.
  assert.deepEqual(await model.changes(), [])
  model.usage = valid()
  const ops = await model.changes()
  assert.deepEqual(ops, [{type: 'setting.set', key: 'device.mac.usage', value: valid()}])
  assert.deepEqual(await model.changes(), [])
})

const at = (iso: string): UsageReport => ({id: iso, service: 'llm', provider: 'deepseek', host: 'api.deepseek.com', model: 'deepseek-flash', status: 'complete',
  inputTokens: 1e6, outputTokens: 0, timestamp: iso, feature: 'conversation'})
const monthOf = (y: number, m: number, d = 15): string => new Date(y, m - 1, d, 12).toISOString()

test('the summary folds vendors and features, rounds money and leaves external agents out', () => {
  const rows = new Map<string, UsageRow>()
  const now = new Date(2026, 11, 20, 12)
  const reports: UsageReport[] = [
    // Weekday 12:00 local may be peak or not in UTC+8: the amounts below do not depend on it.
    {...at(monthOf(2026, 12)), id: 'a', model: 'deepseek-unknown'},
    {id: 'b', service: 'llm', provider: 'ark', model: 'doubao-seed-2-0-pro-260215', status: 'complete', pricingRegion: 'cn-beijing', inputTokens: 1, outputTokens: 1, timestamp: monthOf(2026, 12), feature: 'scheduled'},
    {id: 'c', service: 'tts', provider: 'volcengine', model: 'seed-tts-2.0', status: 'complete', pricingRegion: 'cn-beijing', characters: 1, timestamp: monthOf(2026, 12), feature: 'voice'},
    {id: 'd', service: 'llm', provider: 'custom', host: 'gateway.example', model: 'any', status: 'complete', inputTokens: 1, outputTokens: 1, timestamp: monthOf(2026, 11), feature: 'profile'},
    {id: 'e', service: 'llm', provider: 'openrouter', model: 'x/y', status: 'complete', inputTokens: 1, outputTokens: 1, reportedCostUsd: 0.1234567891, timestamp: monthOf(2026, 11), feature: 'agent'},
    {id: 'f', service: 'agent', provider: 'codex', model: 'codex', status: 'complete', inputTokens: 1, outputTokens: 1, timestamp: monthOf(2026, 12), feature: 'agent'},
    // Four months back: outside the summary.
    {...at(monthOf(2026, 8)), id: 'g'},
  ]
  for (const report of reports) accumulate(rows, report)
  const usage = buildDeviceUsage(rows, now)
  assert.ok(deviceUsage(usage))
  assert.equal(usage.priceDate, '2026-12-11')
  assert.deepEqual(usage.months.map(m => m.month), ['2026-12', '2026-11', '2026-10'], 'a quiet month is sent as zeros')
  const [dec, nov] = usage.months
  assert.equal(dec!.calls, 3, 'codex is not counted')
  assert.equal(dec!.unpriced, 1)
  assert.deepEqual(dec!.vendors.map(v => v.id).sort(), ['deepseek', 'volcengine'])
  assert.deepEqual(dec!.vendors.find(v => v.id === 'volcengine')!.models!.map(m => m.id).sort(), ['doubao-seed-2-0-pro-260215', 'seed-tts-2.0'])
  assert.equal(dec!.vendors.find(v => v.id === 'volcengine')!.cny, Math.round(((1 * 3.2 + 1 * 16) / 1e6 + 3 / 10000) * 1e6) / 1e6)
  assert.deepEqual(dec!.features.map(f => f.id).sort(), ['background', 'call', 'chat'])
  assert.deepEqual(nov!.vendors.map(v => v.id).sort(), ['custom:gateway.example', 'openrouter'])
  assert.equal(nov!.usd, 0.123457)
  assert.deepEqual(nov!.features.map(f => f.id).sort(), ['chat', 'memory'])
  assert.equal(usageVendor({provider: 'custom'}), 'custom')
  assert.equal(usageVendor({provider: 'acp'}), null)
  assert.equal(usageFeature('source_processing'), 'background')
  assert.equal(usageFeature('legacy'), 'other')
})

test('long model ids are cut to 128 characters, and models on this machine or the LAN stay out', () => {
  const rows = new Map<string, UsageRow>(), now = new Date(2026, 11, 20, 12)
  accumulate(rows, {...at(monthOf(2026, 12)), id: 'long', model: 'm'.repeat(300)})
  accumulate(rows, {...at(monthOf(2026, 12)), id: 'long-2', model: 'm'.repeat(200)})
  for (const host of ['127.0.0.1', 'localhost', '[::1]', '192.168.1.20', '10.0.0.5', '172.20.1.1', 'llm.local'])
    accumulate(rows, {...at(monthOf(2026, 12)), id: host, provider: 'custom', host, model: 'qwen3-8b'})
  accumulate(rows, {...at(monthOf(2026, 12)), id: 'remote', provider: 'custom', host: '172.32.0.1', model: 'qwen3-8b'})
  const usage = buildDeviceUsage(rows, now)
  assert.ok(deviceUsage(usage), 'a long model name never invalidates the summary')
  const month = usage.months[0]!
  assert.equal(month.calls, 3)
  assert.deepEqual(month.vendors.find(v => v.id === 'deepseek')!.models!.map(m => [m.id.length, m.calls]), [[128, 2]])
  assert.deepEqual(month.vendors.map(v => v.id).sort(), ['custom:172.32.0.1', 'deepseek'])
  assert.equal(month.vendors.find(v => v.id === 'custom:172.32.0.1')!.unpriced, 1, 'a remote custom gateway stays unpriced (§4 fixture)')
  assert.equal(usageVendor({provider: 'custom', host: '127.0.0.1'}), null)
  assert.equal(usageVendor({provider: 'custom', host: 'fd12::1'}), null)
  assert.equal(usageVendor({provider: 'custom', host: 'gateway.example'}), 'custom:gateway.example')
})

test('a ledger whose storage failed publishes nothing rather than this session alone', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-usage-broken-')))
  // A directory where the database file should be: the worker cannot open it.
  const ledger = new UsageLedger(root)
  try {
    ledger.add(at(new Date().toISOString()))
    assert.equal((await ledger.snapshot()).persistenceError, 'storage_failed')
    assert.equal(await ledger.deviceUsage(), null)
  } finally { await ledger.close(); await rm(root, {recursive: true, force: true}) }
})

test('over 8 KB the summary drops models first, then the oldest months', () => {
  const rows = new Map<string, UsageRow>(), now = new Date(2026, 11, 20, 12)
  for (const [m, count] of [[12, 38], [11, 38], [10, 38]] as const)
    for (let i = 0; i < count; i++) accumulate(rows, {...at(monthOf(2026, m)), id: `${m}-${i}`, provider: 'custom', host: `host-${i}-${'h'.repeat(50)}.example`, model: 'model-' + 'x'.repeat(60) + i})
  const usage = buildDeviceUsage(rows, now)
  assert.ok(usageBytes(usage) <= DEVICE_USAGE_MAX_BYTES)
  assert.ok(deviceUsage(usage))
  assert.ok(usage.months.every(m => m.vendors.every(v => v.models?.length === 0)))
  assert.ok(usage.months.length < 3 && usage.months[0]!.month === '2026-12')
  assert.equal(usage.months[0]!.calls, 38)
})

test('the monthly summary survives a ledger restart', async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'nova-usage-month-'))), path = join(root, 'usage.sqlite')
  let ledger = new UsageLedger(path)
  try {
    ledger.add(at(monthOf(2026, 12)))
    ledger.add({...at(monthOf(2026, 11)), id: 'nov'})
    ledger.add({...at(monthOf(2026, 12)), id: 'dec-2', feature: 'scheduled'})
    await ledger.snapshot()
    await ledger.close(); ledger = new UsageLedger(path)
    const usage = await ledger.deviceUsage(new Date(2026, 11, 20, 12))
    assert.deepEqual(usage?.months.map(m => [m.month, m.calls]), [['2026-12', 2], ['2026-11', 1], ['2026-10', 0]])
    assert.deepEqual(usage?.months[0]!.features.map(f => f.id).sort(), ['background', 'chat'])
    // Month rows never leak into the run/feature views.
    const snapshot = await ledger.snapshot()
    assert.equal(snapshot.history.requests, 3)
    assert.ok(snapshot.history.features.every(row => row.feature !== undefined))
    assert.equal(snapshot.history.rows.length, 1)
    // The desktop's snapshot carries every device; a member's bad summary reads as none and never hides this device's view.
    const parsed = parseUsageSnapshot({...snapshot, devices: [{device: 'mac', name: 'Mac', kind: 'desktop', self: true, usage},
      {device: 'ip', name: 'iPhone', kind: 'phone', self: false, usage: {v: 2}}, {device: 'x', kind: 'tv'}]})
    assert.deepEqual(parsed?.devices?.map(d => [d.device, d.usage === null]), [['mac', false], ['ip', true]])
  } finally { await ledger.close(); await rm(root, {recursive: true, force: true}) }
})

test('a summary is written when it changed, at most every 30 minutes', () => {
  const now = Date.parse('2026-12-12T10:00:00.000Z')
  const published = valid(), same = {...valid(), updatedAt: '2026-12-12T11:00:00.000Z'}
  const changed = {...same, months: same.months.slice(0, 1)}
  assert.equal(usageToPublish(null, same, now), same, 'nothing published yet')
  assert.equal(usageToPublish(published, same, now + USAGE_PUBLISH_INTERVAL_MS), null, 'only updatedAt differs')
  assert.equal(usageToPublish(published, changed, now + USAGE_PUBLISH_INTERVAL_MS - 1), null, 'too soon')
  assert.equal(usageToPublish(published, changed, now + USAGE_PUBLISH_INTERVAL_MS), changed)
  assert.equal(usageToPublish(published, same, now + USAGE_REFRESH_MS), same, 'unchanged totals go out again twice a day')
  assert.equal(usageToPublish({broken: true}, changed, now), changed, 'an invalid old value is replaced')
  assert.equal(usageToPublish(published, null, now + USAGE_PUBLISH_INTERVAL_MS), null)
  assert.equal(usageToPublish(published, {...changed, v: 2} as unknown as DeviceUsage, now + USAGE_PUBLISH_INTERVAL_MS), null, 'never publishes an invalid value')
})
