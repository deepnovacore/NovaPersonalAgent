import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import vm from 'node:vm'
import test from 'node:test'
import {createSpaceApproval, touchIdAvailable} from '../src/main/space-approval.mjs'

function approval({available = true, prompt = async () => {}, replies = []} = {}) {
  const sent = [], prompts = []
  const answer = createSpaceApproval({
    request: async params => { sent.push(params); return replies.shift() ?? {ok: true} },
    touchId: {available: () => available, prompt: async reason => { prompts.push(reason); return prompt(reason) }},
  }).answer
  return {sent, prompts, answer}
}

test('an ordinary answer goes straight through, without Touch ID', async () => {
  const {sent, prompts, answer} = approval()
  assert.deepEqual(await answer({approval: 'a1', decision: 'approve', forTask: true}), {ok: true})
  assert.deepEqual(await answer({approval: 'a1', decision: 'deny'}), {ok: true})
  assert.deepEqual(sent, [{approval: 'a1', decision: 'approve', for_task: true}, {approval: 'a1', decision: 'deny'}])
  assert.deepEqual(prompts, [])
})

test('a critical approval is sent as verified only after Touch ID passes', async () => {
  // The prompt names the operation as the runtime holds it, never the renderer's words.
  const ok = approval({replies: [{error: 'local_auth_required', summary: '删除 12 个文件', binding: 3}, {ok: true}]})
  assert.deepEqual(await ok.answer({approval: 'a1', decision: 'approve', summary: '整理桌面'}), {ok: true})
  assert.deepEqual(ok.prompts, ['允许：删除 12 个文件'])
  assert.deepEqual(ok.sent, [{approval: 'a1', decision: 'approve'}, {approval: 'a1', decision: 'approve', verified: true, binding: 3}])

  const cancelled = approval({replies: [{error: 'local_auth_required'}], prompt: async () => { throw new Error('cancelled') }})
  assert.deepEqual(await cancelled.answer({approval: 'a1', decision: 'approve'}), {error: 'local_auth_failed'})
  assert.equal(cancelled.sent.length, 1)

  const none = approval({available: false, replies: [{error: 'local_auth_required'}]})
  assert.deepEqual(await none.answer({approval: 'a1', decision: 'approve'}), {error: 'local_auth_unavailable'})
  assert.deepEqual(none.prompts, [])
  assert.equal(none.sent.length, 1)
})

test('malformed input never reaches the runtime; the renderer cannot send verified itself', async () => {
  const {sent, answer} = approval()
  for (const input of [null, [], {}, {approval: 'a1'}, {approval: 'bad id', decision: 'approve'}, {approval: 'a1', decision: 'maybe'},
    {approval: 'a1', decision: 'approve', forTask: 'yes'}, Object.assign(Object.create({approval: 'a1', decision: 'approve'}))]) {
    assert.deepEqual(await answer(input), {error: 'invalid'}, JSON.stringify(input))
  }
  assert.equal(sent.length, 0)
  await answer({approval: 'a1', decision: 'approve', verified: true})
  assert.deepEqual(sent, [{approval: 'a1', decision: 'approve'}])
})

test('Touch ID counts only on a Mac that can prompt', () => {
  assert.equal(touchIdAvailable({canPromptTouchID: () => true}, 'darwin'), true)
  assert.equal(touchIdAvailable({canPromptTouchID: () => false}, 'darwin'), false)
  assert.equal(touchIdAvailable({canPromptTouchID: () => true}, 'win32'), false)
  assert.equal(touchIdAvailable({canPromptTouchID: () => { throw new Error('x') }}, 'darwin'), false)
  assert.equal(touchIdAvailable(undefined, 'darwin'), false)
})

const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')
const handlers = source.slice(source.indexOf("  ipcMain.handle('nova:space:local-auth'"), source.indexOf("  ipcMain.handle('nova:space:action'"))

test('Main answers approval cards only for the chat window, through space.approval.answer', async () => {
  const receive = {}, sender = {}, calls = []
  const context = vm.createContext({
    ipcMain: {handle: (channel, fn) => { receive[channel] = fn }},
    mainWindow: {webContents: sender}, createSpaceApproval, touchIdAvailable, process: {platform: 'darwin'},
    systemPreferences: {canPromptTouchID: () => true, promptTouchID: async () => {}},
    backendControl: {request: async (method, params, options) => { calls.push({method, params, options}); return params.verified ? {ok: true} : {error: 'local_auth_required'} }},
  })
  vm.runInContext(handlers, context)
  assert.deepEqual(Object.keys(receive).sort(), ['nova:space:approval', 'nova:space:local-auth', 'nova:space:task'])
  // The delegated-task buttons (15 §P4) share the chat-window-only rule.
  await assert.rejects(receive['nova:space:task']({sender: {}}, {action: 'cancel', task: 't1'}), /rejected/)
  assert.throws(() => receive['nova:space:local-auth']({sender: {}}), /rejected/)
  assert.equal(receive['nova:space:local-auth']({sender}), true)
  await assert.rejects(receive['nova:space:approval']({sender: {}}, {approval: 'a1', decision: 'approve'}), /rejected/)
  assert.deepEqual({...await receive['nova:space:approval']({sender}, {approval: 'a1', decision: 'approve'})}, {ok: true})
  assert.deepEqual(JSON.parse(JSON.stringify(calls.map(c => [c.method, c.params]))), [
    ['space.approval.answer', {approval: 'a1', decision: 'approve'}], ['space.approval.answer', {approval: 'a1', decision: 'approve', verified: true}]])
  context.backendControl = null
  assert.deepEqual({...await receive['nova:space:approval']({sender}, {approval: 'a1', decision: 'deny'})}, {error: 'unavailable'})
})
