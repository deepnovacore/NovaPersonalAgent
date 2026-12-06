import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import vm from 'node:vm'
import test from 'node:test'
import {createSpaceActions} from '../src/main/space-actions.mjs'

function actions() {
  const sent = []
  return {sent, run: createSpaceActions({request: async params => {sent.push(params); return {ok: true}}}).run}
}

test('the Devices page actions pass with exactly their own fields, trimmed', async () => {
  const {sent, run} = actions()
  for (const action of ['status', 'invite', 'requests', 'join_poll', 'join_peek', 'join_cancel', 'sync', 'leave', 'erase', 'recovery_saved']) await run({action})
  await run({action: 'admit', device: ' phone1 '})
  await run({action: 'remove', device: 'phone1'})
  await run({action: 'join', invitation: '  nova-invite  '})
  await run({action: 'owner', preference: 'auto'})
  await run({action: 'create', hubUrl: ' https://hub.example/ '})
  await run({action: 'create', hubUrl: 'http://192.168.1.20:8787'})
  // A hub behind a shared reverse proxy keeps its path prefix.
  await run({action: 'create', hubUrl: 'https://example.org/space/hub/'})
  await run({action: 'probe', hubUrl: ' https://sync.example.org/ '})
  await run({action: 'join_resolve', choices: {'diary:2026-12-01': 'mine', 'setting:user_name': 'space'}})
  assert.deepEqual(sent.slice(10), [
    {action: 'admit', device: 'phone1'}, {action: 'remove', device: 'phone1'}, {action: 'join', invitation: 'nova-invite'},
    {action: 'owner', preference: 'auto'}, {action: 'create', hubUrl: 'https://hub.example'}, {action: 'create', hubUrl: 'http://192.168.1.20:8787'},
    {action: 'create', hubUrl: 'https://example.org/space/hub'}, {action: 'probe', hubUrl: 'https://sync.example.org'},
    {action: 'join_resolve', choices: {'diary:2026-12-01': 'mine', 'setting:user_name': 'space'}},
  ])
})

test('anything else is refused before it reaches the runtime', async () => {
  const {sent, run} = actions()
  const refused = [
    null, [], 'status', {}, {action: 'recover', hubUrl: 'https://h', hubSpace: 's', code: 'c'}, {action: 'status', extra: 1},
    {action: 'join_resolve'}, {action: 'join_resolve', choices: {a: 'theirs'}}, {action: 'join_resolve', choices: []}, {action: 'join_resolve', choices: {'': 'mine'}},
    {action: 'admit'}, {action: 'admit', device: ''}, {action: 'admit', device: 'x'.repeat(201)}, {action: 'join', invitation: 7},
    {action: 'create'}, {action: 'create', hubUrl: 'file:///etc/passwd'}, {action: 'create', hubUrl: 'https://user:pw@hub.example'},
    {action: 'create', hubUrl: 'https://hub.example/?token=t'}, {action: 'create', hubUrl: 'https://hub.example/#t'},
    {action: 'create', hubUrl: 'not a url'}, {action: 'create', hubUrl: 'https://hub.example', bootstrapToken: 't'},
    Object.assign(Object.create({action: 'status'})),
  ]
  for (const input of refused) await assert.rejects(run(input), /space action rejected/, JSON.stringify(input))
  assert.equal(sent.length, 0)
})

const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')
const handler = source.slice(source.indexOf("  ipcMain.handle('nova:space:action'"), source.indexOf("  ipcMain.handle('nova:local-models:command'"))

test('Main admits Space actions only from the settings window and forwards them as space.action', async () => {
  let receive
  const sender = {}, calls = []
  const context = vm.createContext({
    ipcMain: {handle: (channel, fn) => { assert.equal(channel, 'nova:space:action'); receive = fn }},
    settingsWindow: {webContents: sender}, createSpaceActions,
    backendControl: {request: async (method, params, options) => { calls.push({method, params, options}); return {mode: 'local'} }},
  })
  vm.runInContext(handler, context)
  await assert.rejects(receive({sender: {}}, {action: 'status'}), /rejected/)
  assert.deepEqual({...await receive({sender}, {action: 'status'})}, {mode: 'local'})
  assert.deepEqual(JSON.parse(JSON.stringify(calls)), [{method: 'space.action', params: {action: 'status'}, options: {timeoutMs: 60000}}])
  assert.deepEqual({...await receive({sender}, {action: 'recover'})}, {error: 'invalid_action'})
  context.backendControl = null
  assert.deepEqual({...await receive({sender}, {action: 'status'})}, {error: 'space_unavailable'})
  assert.equal(calls.length, 1)
})
