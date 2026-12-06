import assert from 'node:assert/strict'
import {once} from 'node:events'
import {mkdtempSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {test} from 'node:test'
import {WebSocket} from 'ws'
import {ClientPairing} from '../src/server/client-pairing.js'
import {ClientServer} from '../src/server/client-server.js'
import {SPACE_ADMIN_PATH, SpaceAdmin} from '../src/server/space-admin.js'
import {handleSpace} from '../src/desktop/space-control.js'

const master = 'a'.repeat(32)

async function exchange(port: number, frame: unknown): Promise<Record<string, unknown>> {
  const socket = new WebSocket(`ws://127.0.0.1:${port}${SPACE_ADMIN_PATH}`)
  await once(socket, 'open')
  socket.send(JSON.stringify(frame))
  const [data] = await once(socket, 'message') as [Buffer]
  socket.close()
  return JSON.parse(String(data)) as Record<string, unknown>
}

test('space-admin forwards allowed Space actions with the master token only', {skip: process.platform === 'win32' && 'POSIX device store integration'}, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-space-admin-'))
  const pairing = new ClientPairing(master, join(dir, 'devices.json'))
  const admin = new SpaceAdmin(master)
  pairing.routes.push(admin)
  const server = new ClientServer({token: master, pairing, port: 0} as unknown as ConstructorParameters<typeof ClientServer>[0])
  t.after(async () => { await server.close(); rmSync(dir, {recursive: true, force: true}) })
  const {port} = await server.start()

  // Before the composition exists the host answers, but has no Space yet.
  assert.deepEqual(await exchange(port, {type: 'space.action', token: master, params: {action: 'status'}}), {error: 'space_unavailable'})

  const seen: unknown[] = []
  const control = {
    space: (input: Readonly<Record<string, unknown>>) => { seen.push(input); return Promise.resolve(input.action === 'invite' ? {invitation: 'nova-space:abc'} : {mode: 'synced', device: 'd1', members: ['d1']}) },
    deviceNames: () => ({}), self: {name: 'server', kind: 'desktop'} as never,
  }
  admin.answer = params => handleSpace(control, params)
  const invited = await exchange(port, {type: 'space.action', token: master, params: {action: 'invite'}})
  assert.equal(invited.invitation, 'nova-space:abc')
  assert.equal(Object.hasOwn(invited, 'qr'), false, 'the terminal draws its own QR')
  assert.equal((await exchange(port, {type: 'space.action', token: master, params: {action: 'status'}})).mode, 'synced')

  // Wrong or device credentials, unknown frames and actions outside the headless set never reach the Space.
  const device = pairing.redeem(pairing.create('wss://mac.example').code, 'phone').token
  for (const token of ['b'.repeat(32), device]) {
    assert.deepEqual(await exchange(port, {type: 'space.action', token, params: {action: 'status'}}), {error: 'invalid_request'})
  }
  assert.deepEqual(await exchange(port, {type: 'pair.create', token: master}), {error: 'invalid_request'})
  for (const action of ['join', 'recover', 'erase', 'leave', 'call', 'owner']) {
    assert.deepEqual(await exchange(port, {type: 'space.action', token: master, params: {action}}), {error: 'invalid_action'})
  }
  assert.equal(seen.length, 2)
})
