import test from 'node:test'
import assert from 'node:assert/strict'
import {createCloseGuard} from '../src/main/close-guard.mjs'

function guard(answer, {enabled, onSave} = {}) {
  let asked = 0, requested = 0, timer = null
  const g = createCloseGuard({
    ask: () => { asked += 1; return typeof answer === 'function' ? answer() : answer },
    requestSave: id => { requested += 1; onSave?.(g, id) },
    ...(enabled ? {enabled} : {}),
    setTimer: fn => { timer = fn; return 1 }, clearTimer: () => { timer = null },
  })
  return {g, asked: () => asked, requested: () => requested, expire: () => timer?.()}
}

test('a clean window closes without a question', async () => {
  const {g, asked} = guard('cancel')
  assert.equal(g.blocks(), false)
  assert.equal(await g.confirm(), true)
  assert.equal(asked(), 0)
})

test('a pending edit saves itself on close without a question', async () => {
  const {g, asked, requested} = guard('cancel', {onSave: (g, id) => g.saved(id, true)})
  g.markDirty(true)
  assert.equal(await g.confirm(), true)
  assert.equal(asked(), 0)
  assert.equal(requested(), 1)
  assert.equal(g.blocks(), false)
})

test('only a save that fails asks; continue editing keeps the window and the unsaved state', async () => {
  const {g, asked} = guard('cancel', {onSave: (g, id) => g.saved(id, false)})
  g.markDirty(true)
  assert.equal(await g.confirm(), false)
  assert.equal(asked(), 1)
  assert.equal(g.blocks(), true)
})

test('after a failed save, discard closes without saving again', async () => {
  const {g, requested} = guard('discard', {onSave: (g, id) => g.saved(id, false)})
  g.markDirty(true)
  assert.equal(await g.confirm(), true)
  assert.equal(requested(), 1)
  assert.equal(g.blocks(), false)
})

test('after a failed save, choosing save tries once more and closes only when it lands', async () => {
  for (const ok of [true, false]) {
    let tries = 0
    const {g} = guard('save', {onSave: (g, id) => g.saved(id, ++tries > 1 && ok)})
    g.markDirty(true)
    assert.equal(await g.confirm(), ok)
    assert.equal(tries, 2)
    assert.equal(g.blocks(), !ok)
  }
})

test('a quiet save that never answers asks, and a late answer changes nothing', async () => {
  const {g, expire, asked} = guard('cancel')
  g.markDirty(true)
  const closing = g.confirm()
  await new Promise(resolve => setImmediate(resolve))
  expire()
  assert.equal(await closing, false)
  assert.equal(asked(), 1)
  g.saved(1, true)
  assert.equal(g.blocks(), true)
})

test('closing and quitting together share one save and one question', async () => {
  let answer
  const {g, asked, requested} = guard(() => new Promise(resolve => { answer = resolve }), {onSave: (g, id) => g.saved(id, false)})
  g.markDirty(true)
  const first = g.confirm(), second = g.confirm()
  assert.equal(g.asking, true)
  await new Promise(resolve => setImmediate(resolve))
  await new Promise(resolve => setImmediate(resolve))
  answer('cancel')
  assert.deepEqual(await Promise.all([first, second]), [false, false])
  assert.equal(asked(), 1)
  assert.equal(requested(), 1)
  assert.equal(g.asking, false)
})

test('a crashed renderer has nothing left to save', async () => {
  const {g} = guard('save')
  g.markDirty(true)
  const closing = g.confirm()
  await new Promise(resolve => setImmediate(resolve))
  g.reset()
  assert.equal(await closing, true)
  assert.equal(g.blocks(), false)
})

test('a failing dialog never discards edits, and unattended runs never wait', async () => {
  const failing = guard(() => { throw Error('dialog') }, {onSave: (g, id) => g.saved(id, false)})
  failing.g.markDirty(true)
  assert.equal(await failing.g.confirm(), false)
  const smoke = guard('cancel', {enabled: () => false})
  smoke.g.markDirty(true)
  assert.equal(smoke.g.blocks(), false)
  assert.equal(await smoke.g.confirm(), true)
})
