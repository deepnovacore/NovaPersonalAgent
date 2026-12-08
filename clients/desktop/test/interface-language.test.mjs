import assert from 'node:assert/strict'
import {EventEmitter} from 'node:events'
import {readFile, readdir} from 'node:fs/promises'
import {createRequire} from 'node:module'
import test from 'node:test'
import vm from 'node:vm'
import {LANGUAGE_CHANGED_CHANNEL, languageArgument, syncInterfaceLanguage} from '../src/main/interface-language.mjs'
import {currentLanguage, followInterfaceLanguage, setLanguage, subscribeLanguage} from '../src/renderer/locale.mjs'
import {compactOrbLabel} from '../src/renderer/state.mjs'
import {SETTINGS_CATEGORIES} from '../src/renderer/settings-categories.mjs'

const PRELOADS = [['preload.cjs', 'novaPersonalAgentDesktop'], ['visor.cjs', 'visor'], ['computer-overlay.cjs', 'computerOverlay']]

async function loadPreload(file, argv) {
  const source = await readFile(new URL(`../src/preload/${file}`, import.meta.url), 'utf8')
  const invokes = []
  const ipcRenderer = Object.assign(new EventEmitter(), {invoke: async channel => { invokes.push(channel); return 'en' }, send() {}})
  let exposed
  vm.runInNewContext(source, {
    process: {argv},
    require: () => ({contextBridge: {exposeInMainWorld: (_name, value) => { exposed = value }}, ipcRenderer}),
    Object,
  })
  return {exposed, ipcRenderer, invokes, source}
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

test('every preload forwards language changes and never reloads the page', async () => {
  for (const [file] of PRELOADS) {
    const {exposed, ipcRenderer, invokes, source} = await loadPreload(file, ['--nova-language=en'])
    // A reload would rerun startup: unsent drafts, unsaved edits and the presentation would be lost.
    assert.doesNotMatch(source, /reload\(|sessionStorage|sendSync/, file)
    assert.equal(exposed.language, 'en', file)
    const seen = []
    const stop = exposed.onLanguageChanged(value => seen.push(value))
    ipcRenderer.emit(LANGUAGE_CHANGED_CHANNEL, {}, 'zh-CN')
    ipcRenderer.emit(LANGUAGE_CHANGED_CHANNEL, {}, 'fr')
    stop()
    ipcRenderer.emit(LANGUAGE_CHANGED_CHANNEL, {}, 'en')
    assert.deepEqual(seen, ['zh-CN'], file)
    assert.equal(await exposed.interfaceLanguage(), 'en', file)
    assert.deepEqual(invokes, ['nova:language:get'], file)
  }
})

test('a renderer follows pushed changes and catches up on start and on focus', async () => {
  setLanguage('zh-CN')
  const pushed = new Set(), focus = new EventEmitter()
  let main = 'en', asked = 0
  const target = {
    interfaceLanguage: async () => { asked += 1; return main },
    onLanguageChanged: callback => { pushed.add(callback); return () => pushed.delete(callback) },
  }
  const seen = []
  const stop = subscribeLanguage(value => seen.push(value))
  followInterfaceLanguage(target, {addEventListener: (name, listener) => focus.on(name, listener)})
  await new Promise(resolve => setImmediate(resolve))
  // The window was launched before the last save: it catches up on start.
  assert.equal(asked, 1)
  assert.equal(currentLanguage(), 'en')
  for (const callback of pushed) callback('zh-CN')
  assert.equal(currentLanguage(), 'zh-CN')
  // A push it missed (a failed save-and-close, a listener not yet bound) is picked up on focus.
  main = 'en'
  focus.emit('focus')
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(currentLanguage(), 'en')
  // An unchanged answer does not notify again.
  focus.emit('focus')
  await new Promise(resolve => setImmediate(resolve))
  stop()
  assert.deepEqual(seen, ['en', 'zh-CN', 'en'])
  // Tables built at module load still answer in the current language.
  assert.equal(compactOrbLabel('listening'), 'Listening')
  assert.equal(SETTINGS_CATEGORIES.find(category => category.id === 'general').label, 'General')
  setLanguage('zh-CN')
  assert.equal(compactOrbLabel('listening'), '聆听中')
  assert.equal(SETTINGS_CATEGORIES.find(category => category.id === 'general').label, '通用')
})

test('an answer to an earlier question never overrides a newer push', async () => {
  setLanguage('zh-CN')
  const pushed = [], answers = []
  const target = {
    interfaceLanguage: () => new Promise(resolve => answers.push(resolve)),
    onLanguageChanged: callback => { pushed.push(callback); return () => {} },
  }
  const focus = new EventEmitter()
  followInterfaceLanguage(target, {addEventListener: (name, listener) => focus.on(name, listener)})
  // The start-up question is still in flight when the user's save is pushed.
  assert.equal(answers.length, 1)
  pushed[0]('en')
  answers[0]('zh-CN')
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(currentLanguage(), 'en')
  // Two focus questions: only the later answer may apply, whichever arrives last.
  focus.emit('focus'); focus.emit('focus')
  answers[2]('en'); answers[1]('zh-CN')
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(currentLanguage(), 'en')
  setLanguage('zh-CN')
})

test('no renderer module translates a string at load time, where a language switch could not reach it', async () => {
  const ts = createRequire(import.meta.url)('typescript')
  const root = new URL('../src/renderer/', import.meta.url)
  const offenders = []
  for (const entry of await readdir(root, {recursive: true})) {
    if (!/\.(mjs|tsx|ts)$/.test(entry) || entry.endsWith('.d.ts')) continue
    const text = await readFile(new URL(entry, root), 'utf8')
    const source = ts.createSourceFile(entry, text, ts.ScriptTarget.Latest, true, entry.endsWith('x') ? ts.ScriptKind.TSX : ts.ScriptKind.TS)
    const visit = (node, deferred) => {
      if (!deferred && ts.isCallExpression(node) && ts.isIdentifier(node.expression) && node.expression.text === 't') {
        offenders.push(`${entry}:${source.getLineAndCharacterOfPosition(node.getStart()).line + 1}`)
      }
      ts.forEachChild(node, child => visit(child, deferred || ts.isFunctionLike(node) || ts.isPropertyDeclaration(node)))
    }
    visit(source, false)
  }
  assert.deepEqual(offenders, [])
})

test('main answers the language query and applies a saved language once a save settles', async () => {
  const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')
  assert.match(source, /ipcMain\.handle\('nova:language:get', \(\) => currentLanguage\(\)\)/)
  const status = source.slice(source.indexOf('function publishSettingsApplyStatus('), source.indexOf('const settingsWriter'))
  assert.match(status, /if \(!\['saving', 'refreshing', 'restarting'\]\.includes\(status\)\) setTimeout\(applySavedInterfaceLanguage\)/)
  const body = source.slice(source.indexOf('function applySavedInterfaceLanguage('), source.indexOf('function visorUsage('))
  for (const window of ['mainWindow', 'boardWindow', 'setupWindow', 'settingsWindow', 'visor?.windows()', 'computerOverlay?.windows()']) {
    assert.ok(body.includes(window), window)
  }
  assert.match(body, /tray\?\.setContextMenu\(trayMenu\(\)\)/)
})
