import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {FEISHU_CHATS_KEY, joinSettingConflicts, SettingsSyncModel, SYNCED_SETTINGS, TASK_MODE_KEY} from '../src/personal-agent/settings-sync.js'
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
  for (const v of [{chats: ['oc_a'], all_history: false}, {chats: [], all_history: true}, null]) assert.equal(set(v), true, JSON.stringify(v))
  for (const v of [['oc_a'], {chats: 'oc_a', all_history: false}, {chats: ['oc_a']}, {chats: [1], all_history: false}]) assert.equal(set(v), false, JSON.stringify(v))
  assert.deepEqual(joinSettingConflicts({[FEISHU_CHATS_KEY]: {chats: ['oc_a'], all_history: false}}, {[FEISHU_CHATS_KEY]: {chats: ['oc_b'], all_history: false}}, {}), [])
  const entry = (value: unknown) => model.valid({type: 'setting.set', key: 'device.mac', value})
  assert.equal(entry({name: 'Mac', model: 'Mac', feishu: true}), true)
  assert.equal(entry({name: 'Mac', model: 'Mac', feishu: false}), false)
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
