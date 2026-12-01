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

test('continue editing keeps the window and the unsaved state', async () => {
  const {g} = guard('cancel')
  g.markDirty(true)
  assert.equal(await g.confirm(), false)
  assert.equal(g.blocks(), true)
})

test('discard closes without asking the renderer to save', async () => {
  const {g, requested} = guard('discard')
  g.markDirty(true)
  assert.equal(await g.confirm(), true)
  assert.equal(requested(), 0)
  assert.equal(g.blocks(), false)
})

test('save closes only when the renderer confirms it', async () => {
  for (const ok of [true, false]) {
    const {g} = guard('save', {onSave: (g, id) => g.saved(id, ok)})
    g.markDirty(true)
    assert.equal(await g.confirm(), ok)
    assert.equal(g.blocks(), !ok)
  }
})

test('a save that never answers leaves the window open, and a late answer changes nothing', async () => {
  const {g, expire} = guard('save')
  g.markDirty(true)
  const closing = g.confirm()
  await new Promise(resolve => setImmediate(resolve))
  expire()
  assert.equal(await closing, false)
  g.saved(1, true)
  assert.equal(g.blocks(), true)
  // Nor does it answer the next save.
  const again = g.confirm()
  await new Promise(resolve => setImmediate(resolve))
  g.saved(1, true)
  let settled = false
  void again.then(() => { settled = true })
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(settled, false)
  g.saved(2, true)
  assert.equal(await again, true)
})

test('closing and quitting together share one question', async () => {
  let answer
  const {g, asked} = guard(() => new Promise(resolve => { answer = resolve }))
  g.markDirty(true)
  const first = g.confirm(), second = g.confirm()
  assert.equal(g.asking, true)
  await new Promise(resolve => setImmediate(resolve))
  answer('cancel')
  assert.deepEqual(await Promise.all([first, second]), [false, false])
  assert.equal(asked(), 1)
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
  const failing = guard(() => { throw Error('dialog') })
  failing.g.markDirty(true)
  assert.equal(await failing.g.confirm(), false)
  const smoke = guard('cancel', {enabled: () => false})
  smoke.g.markDirty(true)
  assert.equal(smoke.g.blocks(), false)
  assert.equal(await smoke.g.confirm(), true)
})
