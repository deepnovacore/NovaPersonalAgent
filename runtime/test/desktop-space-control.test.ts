import assert from 'node:assert/strict'
import {test} from 'node:test'
import {handleSpace, qrModules, type SpaceControl} from '../src/desktop/space-control.js'

const self = {name: 'studio-mac', model: 'Mac'}
function control(answer: Record<string, unknown>, names = {}): SpaceControl & {inputs: unknown[]} {
  const inputs: unknown[] = []
  return {inputs, self, deviceNames: () => names, space: input => { inputs.push(input); return Promise.resolve(answer) }}
}

test('a synced status carries every member name, this computer as it names itself', async () => {
  const c = control({mode: 'synced', device: 'mac1', members: ['mac1', 'phone1']}, {phone1: {name: 'iPhone 15', model: 'iPhone'}, mac1: {name: 'stale', model: 'Mac'}})
  const result = await handleSpace(c, {action: 'status'}) as {names: Record<string, unknown>}
  assert.deepEqual(result.names, {phone1: {name: 'iPhone 15', model: 'iPhone'}, mac1: self})
  assert.deepEqual(c.inputs, [{action: 'status'}])
})

test('a synced status with the last round\'s failure still gets its names: only `error` is a failure', async () => {
  const c = control({mode: 'synced', device: 'mac1', members: ['mac1'], health: 'offline', syncError: 'unreachable'})
  const result = await handleSpace(c, {action: 'status'}) as {names: Record<string, unknown>, syncError: string}
  assert.deepEqual(result.names, {mac1: self})
  assert.equal(result.syncError, 'unreachable')
})

test('a local status, failures and malformed requests pass through without names', async () => {
  assert.deepEqual(await handleSpace(control({mode: 'local', available: true, joining: false}), {action: 'status'}), {mode: 'local', available: true, joining: false})
  assert.deepEqual(await handleSpace(control({error: 'unreachable'}), {action: 'sync'}), {error: 'unreachable'})
  assert.deepEqual(await handleSpace(undefined, {action: 'status'}), {error: 'space_unavailable'})
  const c = control({mode: 'local'})
  for (const bad of [null, 'status', ['status']]) assert.deepEqual(await handleSpace(c, bad), {error: 'invalid_action'})
  assert.equal(c.inputs.length, 0)
})

test('an invitation comes with its QR code as a module matrix', async () => {
  const result = await handleSpace(control({invitation: 'nova-invite-example'}), {action: 'invite'}) as {qr: {size: number, cells: string}}
  assert.deepEqual(result.qr, qrModules('nova-invite-example'))
  assert.equal(result.qr.cells.length, result.qr.size ** 2)
  assert.match(result.qr.cells, /^[01]+$/u)
  // A version-2 or larger code: the 7x7 finder pattern sits in the top-left corner.
  assert.equal(result.qr.cells.slice(0, 7), '1111111')
})
