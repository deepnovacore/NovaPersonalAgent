import assert from 'node:assert/strict'
import test from 'node:test'

import {appMenuTemplate} from '../src/main/app-menu.mjs'

const calls = []
const actions = new Proxy({}, {get: (_target, name) => (...args) => calls.push([name, ...args])})
const rows = template => template.flatMap(menu => menu.submenu ?? [])

test('the menu bar reaches settings, a new task and every presentation mode', () => {
  const template = appMenuTemplate({productName: 'NearSide', ready: true, actions})
  assert.equal(template[0].label, 'NearSide')
  const settings = rows(template).find(row => row.accelerator === 'Command+,')
  const newTask = rows(template).find(row => row.accelerator === 'Command+N')
  assert.ok(settings && settings.enabled && newTask && newTask.enabled)
  settings.click(); newTask.click()
  const modes = rows(template).filter(row => ['工作台', '悬浮球', '藏到后台'].includes(row.label))
  assert.equal(modes.length, 3)
  assert.deepEqual(modes.map(row => [row.type, row.checked, row.accelerator]), [['radio', true, 'Command+1'], ['radio', false, 'Command+2'], ['radio', false, 'Command+3']], 'the current mode is checked')
  assert.ok(appMenuTemplate({productName: 'NearSide', ready: true, presentation: 'orb', actions}).flatMap(menu => menu.submenu ?? []).find(row => row.label === '悬浮球').checked)
  const back = rows(template).find(row => row.accelerator === 'Command+Shift+Space')
  assert.ok(back && back.registerAccelerator === false, 'the global shortcut is named, not taken over')
  modes[2].click()
  assert.deepEqual(calls.splice(0), [['settings'], ['newTask'], ['presentation', 'background']])
  assert.ok(template.some(menu => menu.role === 'editMenu') && template.some(menu => menu.role === 'windowMenu'))
})

test('the menu names the window shortcuts without taking them over, and waits for a launch', () => {
  const template = appMenuTemplate({productName: 'NearSide', ready: false, actions})
  const named = rows(template).filter(row => ['Control+M', 'Control+L', 'Command+Shift+J'].includes(row.accelerator))
  assert.equal(named.length, 3)
  assert.ok(named.every(row => row.registerAccelerator === false))
  assert.ok(rows(template).filter(row => row.accelerator === 'Command+,' || row.accelerator === 'Command+N').every(row => row.enabled === false))
  // ⌘M stays the system's minimize (Window menu role); nothing here claims it.
  assert.ok(!rows(template).some(row => row.accelerator === 'Command+M'))
})

test('with the background on, quit says it keeps working and a second row stops it too', () => {
  let stopped = 0
  const actions = new Proxy({quitStoppingBackground: () => { stopped++ }}, {get: (target, key) => target[key] ?? (() => {})})
  const rows = appMenuTemplate({productName: 'NearSide', ready: true, background: true, actions}).flatMap(menu => menu.submenu ?? [])
  assert.equal(rows.find(row => row.role === 'quit').sublabel, '后台会接着做')
  rows.find(row => row.label === '退出并停止后台').click()
  assert.equal(stopped, 1)
  assert.equal(appMenuTemplate({productName: 'NearSide', ready: true, actions}).flatMap(menu => menu.submenu ?? []).some(row => row.label === '退出并停止后台'), false)
})
