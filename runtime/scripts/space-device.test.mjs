import test from 'node:test'
import assert from 'node:assert/strict'
import {EventEmitter} from 'node:events'
import {PassThrough} from 'node:stream'
import {terminalSpace} from './space-device.mjs'

function terminal() {
  const input = new PassThrough(); input.isTTY = true
  const output = new PassThrough(); output.isTTY = true; output.columns = 200
  let text = ''
  output.on('data', bytes => { text += bytes })
  return {input, output, events: new EventEmitter(), text: () => text}
}

const config = {port: 1, token: 'private'}

test('invite shows the QR, compares the six digits and admits only on y', async () => {
  const io = terminal()
  const calls = []
  let polls = 0
  const request = async (_config, params) => {
    calls.push(params.action)
    if (params.action === 'status') return {mode: 'synced', members: ['me']}
    if (params.action === 'invite') return {invitation: 'nova-space:invite'}
    if (params.action === 'requests') {
      polls++
      if (polls === 1) setImmediate(() => io.input.write('y\n'))
      return {requests: [{device: 'me', code: '000000'}, {device: 'phone', code: '123456'}]}
    }
    if (params.action === 'admit') { assert.equal(params.device, 'phone'); return {mode: 'synced'} }
  }
  assert.equal(await terminalSpace(config, ['invite'], {...io, request, pollMs: 1}), 0)
  assert.deepEqual(calls, ['status', 'invite', 'requests', 'admit'])
  assert.match(io.text(), /\x1b\[47m/u)
  assert.match(io.text(), /nova-space:invite/u)
  assert.match(io.text(), /123456/u)
})

test('a mismatch never admits, and create shows the recovery code until saved', async () => {
  const io = terminal()
  const calls = []
  const request = async (_config, params) => {
    calls.push(params.action)
    if (params.action === 'status') return {mode: 'synced', members: []}
    if (params.action === 'invite') return {invitation: 'nova-space:invite'}
    if (params.action === 'requests') { setImmediate(() => io.input.write('\n')); return {requests: [{device: 'phone', code: '123456'}]} }
  }
  assert.equal(await terminalSpace(config, ['invite'], {...io, request, pollMs: 1}), 1)
  assert.ok(!calls.includes('admit'))

  const created = terminal()
  const actions = []
  const create = async (_config, params) => {
    actions.push(params)
    if (params.action === 'status') return {mode: 'local'}
    if (params.action === 'create') { setImmediate(() => created.input.write('\n')); return {mode: 'synced', recoveryCode: 'ABCD-EFGH'} }
    return {mode: 'synced'}
  }
  assert.equal(await terminalSpace(config, ['create'], {...created, request: create, environment: {NOVA_HUB_URL: 'https://hub.example'}}), 0)
  assert.deepEqual(actions.map(a => a.action), ['status', 'create', 'recovery_saved'])
  assert.equal(actions[1].hubUrl, 'https://hub.example')
  assert.match(created.text(), /ABCD-EFGH/u)
})

test('commands that show secrets refuse redirected output; a stopped host is named', async () => {
  const io = terminal(); io.output.isTTY = false
  assert.equal(await terminalSpace(config, ['invite'], {...io, request: async () => assert.fail('no request')}), 2)
  const down = terminal()
  assert.equal(await terminalSpace(config, ['status'], {...down, request: async () => { throw new Error('host_unreachable') }}), 1)
  assert.match(down.text(), /nearside-server gateway start/u)
})

test('an English host shows no Chinese', async () => {
  const environment = {PROMPT_LANGUAGE: 'en'}
  const io = terminal()
  const request = async (_config, params) => {
    if (params.action === 'status') return {mode: 'synced', hub: 'https://hub.example', device: 'me', members: ['me']}
    if (params.action === 'invite') return {invitation: 'nova-space:invite'}
    if (params.action === 'requests') { setImmediate(() => io.input.write('\n')); return {requests: [{device: 'phone', code: '123456'}]} }
    return {mode: 'synced'}
  }
  for (const args of [['status'], ['remove', 'x'], ['create'], ['invite']]) await terminalSpace(config, args, {...io, request, pollMs: 1, environment})
  await terminalSpace(config, ['status'], {...io, request: async () => { throw new Error('down') }, environment})
  assert.match(io.text(), /Scan to join/u)
  assert.doesNotMatch(io.text(), /\p{Script=Han}/u)
})
