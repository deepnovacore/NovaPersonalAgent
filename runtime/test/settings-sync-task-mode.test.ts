import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {FEISHU_CHATS_KEY, FEISHU_ESTIMATE_KEY, FEISHU_SYNC_KEY, joinSettingConflicts, SettingsSyncModel, SYNCED_SETTINGS, TASK_MODE_KEY} from '../src/personal-agent/settings-sync.js'
import {readTaskMode, TASK_MODE_FILE} from '../src/personal-agent/space-logs.js'

// Board task-permission-1209: the Space's task mode travels in the settings log; only the three modes (or null) pass.

test('task.mode is synced and only its three values or null are valid', () => {
  assert.equal(SYNCED_SETTINGS.has(TASK_MODE_KEY), true)
  const model = new SettingsSyncModel({read: () => ({}), write: () => Promise.resolve()})
  const set = (value: unknown) => model.valid({type: 'setting.set', key: TASK_MODE_KEY, value})
  for (const v of ['auto', 'confirm', 'read_only', null]) assert.equal(set(v), true, String(v))
  for (const v of ['ask', 'READ_ONLY', 1, true, {mode: 'auto'}]) assert.equal(set(v), false, JSON.stringify(v))
})

test('feishu.chats is synced with its shape, never pushed on join, and a device may say it pulls Feishu', () => {
  assert.equal(SYNCED_SETTINGS.has(FEISHU_CHATS_KEY), true)
  const model = new SettingsSyncModel({read: () => ({}), write: () => Promise.resolve()})
  const set = (value: unknown) => model.valid({type: 'setting.set', key: FEISHU_CHATS_KEY, value})
  for (const v of [{chats: ['oc_a']}, {chats: [], all_history: true}, null]) assert.equal(set(v), true, JSON.stringify(v))
  for (const v of [['oc_a'], {chats: 'oc_a'}, {chats: [1]}]) assert.equal(set(v), false, JSON.stringify(v))
  assert.deepEqual(joinSettingConflicts({[FEISHU_CHATS_KEY]: {chats: ['oc_a']}}, {[FEISHU_CHATS_KEY]: {chats: ['oc_b']}}, {}), [])
  const entry = (value: unknown) => model.valid({type: 'setting.set', key: 'device.mac', value})
  assert.equal(entry({name: 'Mac', model: 'Mac', feishu: true}), true)
  assert.equal(entry({name: 'Mac', model: 'Mac', feishu: false}), false)
})

test('feishu.sync and feishu.estimate are synced with their shapes and never pushed on join', () => {
  assert.equal(SYNCED_SETTINGS.has(FEISHU_SYNC_KEY), true)
  assert.equal(SYNCED_SETTINGS.has(FEISHU_ESTIMATE_KEY), true)
  const model = new SettingsSyncModel({read: () => ({}), write: () => Promise.resolve()})
  const set = (key: string, value: unknown) => model.valid({type: 'setting.set', key, value})
  for (const v of [{enabled: true, history_days: 14, organize: false}, {enabled: false, history_days: 0, organize: true}, null]) assert.equal(set(FEISHU_SYNC_KEY, v), true, JSON.stringify(v))
  for (const v of [{enabled: true, history_days: 7, organize: false}, {enabled: 'yes', history_days: 14, organize: false}, {enabled: true, history_days: 14}]) assert.equal(set(FEISHU_SYNC_KEY, v), false, JSON.stringify(v))
  const estimate = {messages: 3214, chats: 41, low: 4.1, high: 6.9, daily_low: 0.3, daily_high: 0.8, model: 'deepseek-flash', at: '2026-12-13T12:00:00.000Z'}
  assert.equal(set(FEISHU_ESTIMATE_KEY, estimate), true)
  assert.equal(set(FEISHU_ESTIMATE_KEY, {...estimate, low: null, high: null}), true, 'a model without a known price')
  assert.equal(set(FEISHU_ESTIMATE_KEY, {...estimate, messages: -1}), false)
  assert.deepEqual(joinSettingConflicts({[FEISHU_SYNC_KEY]: {enabled: true, history_days: 14, organize: true}}, {[FEISHU_SYNC_KEY]: {enabled: false, history_days: 14, organize: false}}, {}), [])
})

test('a desktop reads its task mode from the Space directory; anything else is auto', () => {
  const dir = mkdtempSync(join(tmpdir(), 'task-mode-'))
  try {
    assert.equal(readTaskMode(dir), 'auto')
    writeFileSync(join(dir, TASK_MODE_FILE), JSON.stringify({mode: 'read_only'}))
    assert.equal(readTaskMode(dir), 'read_only')
    writeFileSync(join(dir, TASK_MODE_FILE), JSON.stringify({mode: 'sometimes'}))
    assert.equal(readTaskMode(dir), 'auto')
  } finally { rmSync(dir, {recursive: true, force: true}) }
})
