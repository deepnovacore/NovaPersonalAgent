import assert from 'node:assert/strict'
import {EventEmitter} from 'node:events'
import {readFile} from 'node:fs/promises'
import test from 'node:test'
import vm from 'node:vm'
import {LANGUAGE_CHANGED_CHANNEL, languageArgument, syncInterfaceLanguage} from '../src/main/interface-language.mjs'

const PRELOADS = ['preload.cjs', 'visor.cjs', 'computer-overlay.cjs']

function memoryStorage() {
  const values = new Map()
  return {getItem: key => values.get(key) ?? null, setItem: (key, value) => { values.set(key, String(value)) }}
}

// One browser tab: the launch argument stays fixed, session storage survives a reload, and
// every load runs the preload again from scratch.
async function tab(file, argv) {
  const source = await readFile(new URL(`../src/preload/${file}`, import.meta.url), 'utf8')
  const sessionStorage = memoryStorage()
  const state = {reloads: 0, ipcRenderer: null, language: null}
  const load = () => {
    const ipcRenderer = Object.assign(new EventEmitter(), {invoke: async () => ({}), send() {}})
    let exposed
    vm.runInNewContext(source, {
      process: {argv},
      require: () => ({contextBridge: {exposeInMainWorld: (_name, value) => { exposed = value }}, ipcRenderer}),
      sessionStorage,
      location: {reload: () => { state.reloads += 1; load() }},
      Object,
    })
    state.ipcRenderer = ipcRenderer
    state.language = exposed.language
  }
  load()
  return state
}

test('a saved language switches main and notifies every live renderer once', () => {
  let language = 'en'
  const sent = [], menus = []
  const contents = name => ({destroyed: false, isDestroyed() { return this.destroyed }, send: (...args) => sent.push([name, ...args])})
  const workbench = contents('workbench'), settings = contents('settings'), closed = contents('closed')
  closed.destroyed = true
  const sync = saved => syncInterfaceLanguage({
    language: saved, current: () => language, setLanguage: value => { language = value },
    contents: [workbench, settings, settings, closed, null], onChanged: value => menus.push(value),
  })
  assert.equal(sync('zh-CN'), true)
  assert.equal(language, 'zh-CN')
  assert.deepEqual(sent, [['workbench', LANGUAGE_CHANGED_CHANNEL, 'zh-CN'], ['settings', LANGUAGE_CHANGED_CHANNEL, 'zh-CN']])
  assert.deepEqual(menus, ['zh-CN'])
  // Saving anything else afterwards leaves the windows alone.
  assert.equal(sync('zh-CN'), false)
  assert.equal(sent.length, 2)
  assert.equal(languageArgument('en'), '--nova-language=en')
  assert.equal(languageArgument('fr'), '--nova-language=zh-CN')
})

test('every preload reloads into a changed language although its launch argument is fixed', async () => {
  for (const file of PRELOADS) {
    const window = await tab(file, ['--nova-language=en'])
    assert.equal(window.language, 'en', file)
    window.ipcRenderer.emit(LANGUAGE_CHANGED_CHANNEL, {}, 'zh-CN')
    assert.equal(window.reloads, 1, file)
    assert.equal(window.language, 'zh-CN', file)
    window.ipcRenderer.emit(LANGUAGE_CHANGED_CHANNEL, {}, 'en')
    assert.equal(window.language, 'en', file)
    // Anything else is ignored rather than reloading the window.
    window.ipcRenderer.emit(LANGUAGE_CHANGED_CHANNEL, {}, 'fr')
    assert.equal(window.reloads, 2, file)
  }
})

test('main applies a saved language once a save settles, to every window and the tray', async () => {
  const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')
  // Saves, rollbacks and recoveries all end on a settled status; only then do renderers reload.
  const status = source.slice(source.indexOf('function publishSettingsApplyStatus('), source.indexOf('const settingsWriter'))
  assert.match(status, /if \(!\['saving', 'refreshing', 'restarting'\]\.includes\(status\)\) setTimeout\(applySavedInterfaceLanguage\)/)
  const body = source.slice(source.indexOf('function applySavedInterfaceLanguage('), source.indexOf('function visorUsage('))
  for (const window of ['mainWindow', 'boardWindow', 'setupWindow', 'settingsWindow', 'visor?.windows()', 'computerOverlay?.windows()']) {
    assert.ok(body.includes(window), window)
  }
  assert.match(body, /tray\?\.setContextMenu\(trayMenu\(\)\)/)
})
