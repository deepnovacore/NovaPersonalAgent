import assert from 'node:assert/strict'
import test from 'node:test'
import {mkdtempSync, readFileSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

import {createTelemetry, TelemetryRefused, telemetryPost, telemetryBodyValid, telemetryCrash, telemetryDay, telemetryDimsValid, telemetryOsMajor, telemetryPlatform, TELEMETRY_SCHEMA} from '../src/main/telemetry.mjs'

const packageRoot = resolve(import.meta.dirname, '..')

function harness({url = 'https://example.org/t/'} = {}) {
  const directory = mkdtempSync(join(tmpdir(), 'nova-telemetry-'))
  const h = {directory, posts: [], accept: true, now: new Date(2026, 11, 7, 10)}
  h.open = () => createTelemetry({url, directory, now: () => new Date(h.now),
    envelope: () => ({platform: 'macos', app_version: '1.2.0', os_major: 15, lang: 'zh'}),
    post: async (target, body) => { h.posts.push([target, JSON.parse(body)]); if (h.accept === 'refuse') throw new TelemetryRefused(413); return h.accept }})
  h.later = days => { h.now = new Date(h.now); h.now.setDate(h.now.getDate() + days) }
  test.after(() => rmSync(directory, {recursive: true, force: true}))
  return h
}

test('the desktop schema is docs/telemetry/schema.json', () => {
  assert.deepEqual(TELEMETRY_SCHEMA, JSON.parse(readFileSync(resolve(packageRoot, '../../docs/telemetry/schema.json'), 'utf8')))
})

test('daily active is on by default and sent once a day with exactly the envelope', async () => {
  const h = harness(), t = h.open()
  await t.foreground(); await t.foreground()
  assert.equal(h.posts.length, 1)
  const [target, body] = h.posts[0]
  assert.equal(target, 'https://example.org/t/v1/active')
  assert.deepEqual(Object.keys(body).sort(), ['app_version', 'day', 'form', 'install_id', 'lang', 'os_major', 'platform', 'v'])
  assert.match(body.install_id, /^[0-9a-f]{32}$/)
  assert.deepEqual({...body, install_id: 'x'}, {v: 1, install_id: 'x', platform: 'macos', app_version: '1.2.0', os_major: 15, lang: 'zh', form: 'desktop', day: '2026-12-07'})
  // The ID and the day survive a restart.
  const again = h.open()
  await again.foreground()
  assert.equal(h.posts.length, 1)
  h.later(1)
  await again.foreground()
  assert.equal(h.posts[1][1].install_id, body.install_id)
  assert.equal(h.posts[1][1].day, '2026-12-08')
})

test('a build without an address sends nothing and never asks', async () => {
  const h = harness({url: ''}), t = h.open()
  t.setUsage(true)
  assert.equal(t.count('sync_error', {kind: 'hub'}), false)
  await t.foreground()
  assert.deepEqual(h.posts, [])
  assert.equal(t.shouldAsk(), false)
  assert.deepEqual(t.view(), {configured: false, dailyActive: false, usage: false})
  assert.deepEqual(t.preview(), {pending: null, lastSent: null})
})

test('usage stats are off until asked; nothing is counted', () => {
  const h = harness(), t = h.open()
  assert.equal(t.shouldAsk(), true)
  assert.equal(t.count('sync_error', {kind: 'hub'}), false)
  t.markAsked()
  assert.equal(t.shouldAsk(), false)
  assert.equal(t.view().usage, false)
})

test('counts are sent the next day, oldest first, exactly as previewed', async () => {
  const h = harness(), t = h.open()
  t.setUsage(true)
  assert.equal(t.shouldAsk(), false)
  t.count('usage', {key: 'text', group: 'message'}); t.count('usage', {group: 'message', key: 'text'})
  h.later(1)
  t.count('sync_error', {kind: 'hub'})
  const preview = JSON.parse(t.preview().pending)
  assert.deepEqual(preview.events, [{e: 'sync_error', kind: 'hub', count: 1}])
  h.later(1)
  t.flush()
  const reopened = h.open()
  await reopened.foreground()
  const events = h.posts.filter(([target]) => target.endsWith('/v1/events'))
  assert.deepEqual(events.map(([, body]) => body.day), ['2026-12-07', '2026-12-08'])
  assert.deepEqual(events[0][1].events, [{e: 'usage', group: 'message', key: 'text', count: 2}])
  assert.deepEqual({...events[1][1], install_id: 'x'}, {...preview, install_id: 'x'})
  assert.equal(reopened.preview().lastSent, JSON.stringify(events[1][1], null, 2))
  assert.ok(events.every(([, body]) => telemetryBodyValid(body)))
})

test('text never enters the queue', () => {
  const h = harness(), t = h.open()
  t.setUsage(true)
  for (const dims of [{group: 'tab', key: 'Hello world'}, {group: 'tab', key: '帮我订机票'}, {group: 'tab', key: 'a@b.com'},
    {group: 'chat', key: 'chat'}, {group: 'tab', key: 'chat', text: 'x'}, {group: 'tab'}]) assert.equal(t.count('usage', dims), false)
  assert.equal(t.count('free_text', {text: 'hi'}), false)
  assert.equal(t.count('constructor', {}), false)
  assert.deepEqual(JSON.parse(t.preview().pending).events, [])
  assert.equal(telemetryBodyValid({v: 1, note: 'hi'}), false)
  assert.equal(telemetryBodyValid({v: 1, events: [{e: 'sync_error', kind: 'hub', count: 1, text: 'x'}]}), false)
})

test('turning usage stats off drops what was counted', async () => {
  const h = harness(), t = h.open()
  t.setUsage(true)
  t.count('sync_error', {kind: 'hub'})
  t.setUsage(false)
  h.later(1)
  t.setUsage(true)
  await t.foreground()
  assert.equal(h.posts.filter(([target]) => target.endsWith('/v1/events')).length, 0)
})

test('a failed send is kept for three days, then dropped', async () => {
  const h = harness(), t = h.open()
  t.setDailyActive(false); t.setUsage(true)
  t.count('sync_error', {kind: 'offline'})
  h.accept = false
  h.later(1)
  await t.foreground()
  assert.equal(h.posts.length, 1)
  h.later(5)
  h.accept = true
  await t.foreground()
  assert.equal(h.posts.length, 1)
})

test('a day the server refuses for good is dropped, and the next day still goes', async () => {
  const h = harness(), t = h.open()
  t.setDailyActive(false); t.setUsage(true)
  t.count('sync_error', {kind: 'offline'})
  h.accept = 'refuse'
  h.later(1)
  await t.foreground()
  assert.equal(h.posts.length, 1)
  t.count('sync_error', {kind: 'hub'})
  h.accept = true
  h.later(1)
  await t.foreground()
  // Only the second day: the refused one is not sent again.
  assert.deepEqual(h.posts.slice(1).map(([, body]) => body.events), [[{e: 'sync_error', kind: 'hub', count: 1}]])
})

test('only 413 is refused for good; everything else, a 400 included, is retried', async () => {
  const reply = status => async () => ({status, body: null})
  for (const status of [413]) await assert.rejects(telemetryPost('https://x/v1/events', '{}', reply(status)), TelemetryRefused)
  for (const status of [400, 408, 429, 500, 503]) assert.equal(await telemetryPost('https://x/v1/events', '{}', reply(status)), false)
  assert.equal(await telemetryPost('https://x/v1/events', '{}', reply(204)), true)
})

test('counts are capped per day', () => {
  const h = harness(), t = h.open()
  t.setUsage(true)
  for (let i = 0; i < TELEMETRY_SCHEMA.max_events; i++) assert.equal(t.count('usage', {group: 'tool', key: `k${i}`}), true)
  assert.equal(t.count('usage', {group: 'tool', key: 'one_more'}), false)
  t.count('usage', {group: 'tool', key: 'k0'}, {by: 200_000})
  assert.equal(JSON.parse(t.preview().pending).events[0].count, TELEMETRY_SCHEMA.count.max)
})

test('crashes keep the type and own frames, never the message', () => {
  const error = new TypeError('secret user text')
  error.stack = ['TypeError: secret user text',
    `    at start (${join(packageRoot, 'src/main/main.mjs')}:120:7)`,
    `    at file://${join(packageRoot, 'src/main/telemetry.mjs')}:9:3`,
    `    at load (${join(packageRoot, 'src/main/settings-store.mjs')}:5:1)`,
    `    at x (${join(packageRoot, 'node_modules/electron/index.js')}:1:1)`,
    '    at node:internal/main:2:2'].join('\n')
  const dims = telemetryCrash(error, packageRoot)
  assert.deepEqual(dims, {type: 'TypeError', frames: 'src/main/main.mjs:120;src/main/telemetry.mjs:9;src/main/settings-store.mjs:5'})
  assert.ok(telemetryDimsValid('crash', dims))
  assert.ok(!JSON.stringify(dims).includes('secret'))
  assert.deepEqual(telemetryCrash('thrown string', packageRoot), {type: 'String', frames: ''})
  assert.deepEqual(telemetryCrash(Object.create(null), packageRoot), {type: 'Unknown', frames: ''})
})

test('envelope helpers map onto the schema', () => {
  assert.deepEqual(['darwin', 'win32', 'linux'].map(telemetryPlatform), ['macos', 'windows', 'linux'])
  assert.equal(telemetryOsMajor('15.6.1'), 15)
  assert.equal(telemetryOsMajor('10.0.26100'), 10)
  assert.equal(telemetryOsMajor('6.8.0-45-generic'), 6)
  assert.equal(telemetryOsMajor('12345'), 999)
  assert.equal(telemetryOsMajor(''), 0)
  assert.equal(telemetryDay(new Date(2026, 0, 2, 23, 59)), '2026-01-02')
})
