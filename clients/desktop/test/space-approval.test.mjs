import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import vm from 'node:vm'
import test from 'node:test'
import {createSpaceApproval} from '../src/main/space-approval.mjs'

function approval() {
  const sent = []
  const answer = createSpaceApproval({request: async params => { sent.push(params); return {ok: true} }}).answer
  return {sent, answer}
}

test('every answer goes straight through, critical ones included: no Touch ID', async () => {
  const {sent, answer} = approval()
  assert.deepEqual(await answer({approval: 'a1', decision: 'approve', forTask: true}), {ok: true})
  assert.deepEqual(await answer({approval: 'a1', decision: 'deny'}), {ok: true})
  assert.deepEqual(sent, [{approval: 'a1', decision: 'approve', for_task: true}, {approval: 'a1', decision: 'deny'}])
})

test('malformed input never reaches the runtime; extra fields are dropped', async () => {
  const {sent, answer} = approval()
  for (const input of [null, [], {}, {approval: 'a1'}, {approval: 'bad id', decision: 'approve'}, {approval: 'a1', decision: 'maybe'},
    {approval: 'a1', decision: 'approve', forTask: 'yes'}, Object.assign(Object.create({approval: 'a1', decision: 'approve'}))]) {
    assert.deepEqual(await answer(input), {error: 'invalid'}, JSON.stringify(input))
  }
  assert.equal(sent.length, 0)
  await answer({approval: 'a1', decision: 'approve', verified: true})
  assert.deepEqual(sent, [{approval: 'a1', decision: 'approve'}])
})

const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')
const handlers = source.slice(source.indexOf("  ipcMain.handle('nova:space:task'"), source.indexOf("  ipcMain.handle('nova:space:action'"))

test('Main answers approval cards only for the chat window, through space.approval.answer', async () => {
  const receive = {}, sender = {}, calls = []
  const context = vm.createContext({
    ipcMain: {handle: (channel, fn) => { receive[channel] = fn }},
    mainWindow: {webContents: sender}, createSpaceApproval,
    backendControl: {request: async (method, params, options) => { calls.push({method, params, options}); return {ok: true} }},
  })
  vm.runInContext(handlers, context)
  assert.deepEqual(Object.keys(receive).sort(), ['nova:space:approval', 'nova:space:task'])
  // The delegated-task buttons (15 §P4) share the chat-window-only rule.
  await assert.rejects(receive['nova:space:task']({sender: {}}, {action: 'cancel', task: 't1'}), /rejected/)
  await assert.rejects(receive['nova:space:approval']({sender: {}}, {approval: 'a1', decision: 'approve'}), /rejected/)
  assert.deepEqual({...await receive['nova:space:approval']({sender}, {approval: 'a1', decision: 'approve'})}, {ok: true})
  assert.deepEqual(JSON.parse(JSON.stringify(calls.map(c => [c.method, c.params]))), [['space.approval.answer', {approval: 'a1', decision: 'approve'}]])
  context.backendControl = null
  assert.deepEqual({...await receive['nova:space:approval']({sender}, {approval: 'a1', decision: 'deny'})}, {error: 'unavailable'})
})
