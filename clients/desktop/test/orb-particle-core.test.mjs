import test from 'node:test'
import assert from 'node:assert/strict'
import { createParticleCoreVisual } from '../src/renderer/orb-particle-core.mjs'

function fixture(options = {}) {
  const listeners = new Map(),
    pending = new Map()
  let seq = 0,
    reads = 0
  const colors = []
  const query = { addEventListener() {}, removeEventListener() {} }
  const win = {
    devicePixelRatio: 2,
    matchMedia: () => query,
    setTimeout(fn) {
      const id = ++seq
      pending.set(id, fn)
      return id
    },
    clearTimeout: (id) => pending.delete(id),
    requestAnimationFrame(fn) {
      const id = ++seq
      pending.set(id, fn)
      return id
    },
    cancelAnimationFrame: (id) => pending.delete(id)
  }
  const doc = {
    defaultView: win,
    hidden: false,
    addEventListener: (n, fn) => listeners.set(n, fn),
    removeEventListener: (n) => listeners.delete(n)
  }
  const ctx = new Proxy(
    { createRadialGradient: () => ({ addColorStop() {} }) },
    {
      get(o, k) {
        return k in o ? o[k] : () => {}
      },
      set(o, k, v) {
        o[k] = v
        if (k === 'fillStyle') colors.push(v)
        return true
      }
    }
  )
  const canvas = { ownerDocument: doc, getContext: () => ctx }
  const visual = createParticleCoreVisual(canvas, {
    skin: {
      color: '#5cddff',
      accent: '#dcc399',
      particleCount: 480,
      rotationSpeed: 0.17
    },
    getSpeakingLevel() {
      reads++
      return 0.8
    },
    ...options
  })
  return {
    visual,
    canvas,
    doc,
    pending,
    listeners,
    colors,
    get reads() {
      return reads
    }
  }
}
test('real playback callback only used while speaking; input levels stay bounded', () => {
  const f = fixture()
  f.visual.setState('idle')
  assert.equal(f.reads, 0)
  f.visual.setLevel(5)
  assert.equal(f.visual.level, 1)
  f.visual.setState('listening')
  assert.ok(f.visual.smoothedLevel > 0)
  assert.equal(f.reads, 0)
  f.visual.setState('speaking')
  assert.ok(f.reads > 0)
  f.visual.setLevel(NaN)
  assert.equal(f.visual.level, 0)
  f.visual.destroy()
})
test('error and mute remain distinct states, Retina size is retained', () => {
  const f = fixture()
  assert.equal(f.canvas.width, 232)
  f.visual.setState('authentication-failed')
  assert.equal(f.visual.state, 'authentication-failed')
  assert.ok(f.colors.includes('#ff9d88'))
  f.visual.setState('muted')
  assert.equal(f.visual.state, 'muted')
  f.visual.destroy()
})
test('a canvas that is not displayed cancels animation work until it is shown', () => {
  const f = fixture()
  assert.ok(f.pending.size > 0)
  f.visual.setVisible(false)
  assert.equal(f.pending.size, 0)
  f.visual.setState('speaking')
  assert.equal(f.pending.size, 0)
  f.visual.setVisible(true)
  assert.ok(f.pending.size > 0)
  f.visual.destroy()
})
test('the skin visual pauses its renderer while the canvas does not intersect, across skin changes', async () => {
  const {createSkinVisual} = await import('../src/renderer/orb-skin-visual.mjs')
  let report, disconnected = false
  class Observer { constructor(callback) { report = callback } observe() {} disconnect() { disconnected = true } }
  const created = []
  const factory = () => { const v = {visible: true, setPalette() {}, setAccessibility() {}, setLevel() {}, setState() {}, setVisible(value) { v.visible = value }, destroy() {}}; created.push(v); return v }
  const visual = createSkinVisual({ownerDocument: {defaultView: {IntersectionObserver: Observer}}}, {}, {nova: factory, 'particle-core': factory})
  report([{isIntersecting: false}])
  assert.equal(created[0].visible, false)
  const {importSkin} = await import('../src/renderer/orb-skins.mjs')
  const {readFile} = await import('node:fs/promises')
  visual.setSkin(importSkin({}, await readFile(new URL('../../../skins/jarvis.nova-skin.json', import.meta.url), 'utf8')))
  assert.equal(created.length, 2, 'the imported skin gets its own renderer')
  assert.equal(created[1].visible, false, 'a replacement renderer starts paused too')
  report([{isIntersecting: true}])
  assert.equal(created.at(-1).visible, true)
  visual.destroy()
  assert.equal(disconnected, true)
})
test('hidden and destroyed surfaces cancel animation work', () => {
  const f = fixture()
  assert.ok(f.pending.size > 0)
  f.doc.hidden = true
  f.listeners.get('visibilitychange')()
  assert.equal(f.pending.size, 0)
  f.doc.hidden = false
  f.listeners.get('visibilitychange')()
  assert.ok(f.pending.size > 0)
  f.visual.destroy()
  assert.equal(f.pending.size, 0)
  assert.equal(f.listeners.size, 0)
  f.visual.setState('speaking')
  assert.equal(f.pending.size, 0)
})
test('reduced motion draws once without starting an animation loop', () => {
  const f = fixture({ reducedMotion: true })
  assert.equal(f.visual.fps, 0)
  assert.equal(f.pending.size, 0)
  f.visual.setState('speaking')
  assert.equal(f.pending.size, 0)
  f.visual.destroy()
})

test('audio frames do not redraw an unchanged state or a hidden particle surface', () => {
 for(const options of [{},{reducedMotion:true},{highContrast:true},{staticPreview:true}]) {
  const f=fixture(options)
  f.visual.setState('speaking')
  const before=f.colors.length
  for(let i=0;i<100;i++){f.visual.setLevel(i/100);f.visual.setState('speaking')}
  assert.equal(f.colors.length,before,'same-state audio updates wait for the animation scheduler')
  f.doc.hidden=true;f.listeners.get('visibilitychange')()
  f.visual.setState('thinking',{codexWorking:true})
  assert.equal(f.colors.length,before,'hidden surfaces retain state without painting')
  assert.equal(f.pending.size,0)
  f.doc.hidden=false;f.listeners.get('visibilitychange')()
  assert.ok(f.colors.length>before,'visible surfaces redraw the latest state')
  f.visual.destroy()
 }
})
