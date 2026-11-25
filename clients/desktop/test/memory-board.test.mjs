import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'

import {
  captureBoardScrollPositions,
  diagnosticScrollKey,
  restoreBoardScrollPositions,
} from '../src/renderer/board-scroll-state.mjs'
import * as channelTabs from '../src/renderer/channel-tabs.mjs'

class BoardElement extends EventTarget {
  constructor(id) {
    super()
    this.id = id
    this.dataset = {}
    this.children = []
    this.attributes = new Map()
    this.disabled = false
    this.documentElement = {}
    this.hidden = false
    this.tabIndex = 0
    this.textContent = ''
  }

  append(...children) { this.children.push(...children) }
  replaceChildren(...children) { this.children = [...children] }
  setAttribute(name, value) { this.attributes.set(name, String(value)) }
  focus() {}
  click() { this.dispatchEvent(new Event('click')) }
}

class BoardDocument extends EventTarget {
  constructor() {
    super()
    this.documentElement = {}
    this.hidden = false
    this.scrollingElement = new BoardElement('page')
    this.elements = new Map([
      'channels', 'status', 'refresh', 'export', 'copy-json', 'memory-tab',
      'diagnostics-tab', 'memory-panel', 'diagnostics-panel', 'personal-tab', 'personal-panel',
      'diagnostics',
      'clear-conversation', 'channel-tabs',
    ].map(id => [`#${id}`, new BoardElement(id)]))
  }

  createTreeWalker() { return {nextNode: () => null} }
  querySelector(selector) { return this.elements.get(selector) ?? null }
  querySelectorAll(selector) {
    assert.ok(['[data-scroll-key]', '[title], [placeholder], [aria-label], [alt]'].includes(selector))
    return []
  }
  createElement(tagName) { return new BoardElement(tagName) }
}

function settle() {
  return new Promise(resolve => setImmediate(resolve))
}

test('diagnostic scroll identity stays unique when kind and timestamp collide', () => {
  const first = diagnosticScrollKey(3, {seq: 41, kind: 'renderer.ack', ts: 7})
  const second = diagnosticScrollKey(3, {seq: 42, kind: 'renderer.ack', ts: 7})

  assert.equal(first, 'diagnostic:3:41')
  assert.equal(second, 'diagnostic:3:42')
})

test('diagnostic scroll identity changes when a replacement backend reuses a sequence', () => {
  const record = {seq: 1, kind: 'renderer.ack', ts: 7}

  assert.notEqual(diagnosticScrollKey(8, record), diagnosticScrollKey(9, record))
})

test('board refresh preserves page and keyed panel scroll positions after DOM replacement', () => {
  const page = {dataset: {}, scrollTop: 21, scrollLeft: 7}
  const oldChannel = {dataset: {scrollKey: 'channel:alpha'}, scrollTop: 83, scrollLeft: 11}
  const oldDiagnostic = {dataset: {scrollKey: 'diagnostic:one'}, scrollTop: 47, scrollLeft: 13}
  const document = {scrollingElement: page, querySelectorAll: selector => {
    assert.ok(['[data-scroll-key]', '[title], [placeholder], [aria-label], [alt]'].includes(selector))
    return [oldChannel, oldDiagnostic]
  }}

  const positions = captureBoardScrollPositions(document)
  const newChannel = {dataset: {scrollKey: 'channel:alpha'}, scrollTop: 0, scrollLeft: 0}
  const newDiagnostic = {dataset: {scrollKey: 'diagnostic:one'}, scrollTop: 0, scrollLeft: 0}
  document.querySelectorAll = () => [newChannel, newDiagnostic]

  restoreBoardScrollPositions(document, positions)

  assert.deepEqual(
    [page.scrollTop, page.scrollLeft, newChannel.scrollTop, newChannel.scrollLeft, newDiagnostic.scrollTop, newDiagnostic.scrollLeft],
    [21, 7, 83, 11, 47, 13],
  )
})

test('export handler saves through a dialog with the atomic write pattern', async () => {
  const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')
  const formatter = await readFile(new URL('../src/main/debug-board-client.mjs', import.meta.url), 'utf8')

  assert.match(source, /ipcMain\.handle\('nova:memory-board:export', async event => \{\n\s*if \(!boardWindow \|\| event\.sender !== boardWindow\.webContents\)/)
  assert.match(source, /requestBoardSnapshot\(connection, \{\s*board: 'memory',\s*detail: 'full',\s*\}\)/u)
  assert.match(source, /formatMemoryBoardExport\(snapshot\)/u)
  assert.match(formatter, /snapshot\.diagnostics\.records\.length > 128/u)
  assert.match(formatter, /Number\.isSafeInteger\(record\.seq\)/u)
  assert.match(formatter, /snapshot\.diagnostics\.records\.every/u)
  assert.match(formatter, /Buffer\.byteLength\(body, 'utf8'\) > MAX_MEMORY_BOARD_EXPORT_BYTES/u)
  assert.match(source, /dialog\.showSaveDialog/)
  assert.match(source, /memory-board-/)
  assert.match(formatter, /exported_at/)
  assert.match(source, /mode: 0o600/)
  assert.match(source, /randomBytes\(4\)\.toString\('hex'\)/)
  assert.match(source, /const temporary = [^\n]+\n\s*try \{\n\s*await writeFile\(temporary/)
  assert.match(source, /await rename\(temporary, filePath\)/)
})

test('main requests compact board snapshots directly without relaying through the orb', async () => {
  const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')
  assert.match(source, /createDebugBoardRequester\(\)/)
  assert.match(source, /ipcMain\.handle\('nova:memory-board:request', async \(event, detail\) =>/u)
  assert.match(source, /board: 'memory',\s*detail: detail === 'full' \? 'full' : 'compact'/u)
  assert.match(source, /backendGeneration \+= 1/u)
  assert.match(source, /backend_generation: generation/u)
  assert.doesNotMatch(source, /nova:memory-board:(?:fetch|data)/u)
  assert.doesNotMatch(source, /nova:workspace-graph-board:(?:fetch|data)/u)
  const exportBody = source.slice(source.indexOf("ipcMain.handle('nova:memory-board:export'"))
  assert.match(exportBody, /loadMemoryBoardExport\(\)/)
  assert.doesNotMatch(exportBody.slice(0, exportBody.indexOf("ipcMain.handle('nova:settings:get'")), /graph|workspace_graph/u)
})

test('channel labels mirror the runtime manifests and unwrap dynamic servers', () => {
  // The wire payload carries no display_name, so these must not drift from
  // the executor manifests they mirror.
  assert.equal(channelTabs.channelLabel('conversation'), '对话')
  assert.equal(channelTabs.channelLabel('watch'), 'Watch')
  assert.equal(channelTabs.channelLabel('guard'), 'Guard')
  assert.equal(channelTabs.channelLabel('codex'), 'Codex')
  assert.equal(channelTabs.channelLabel('search'), '搜索')
  assert.equal(channelTabs.channelLabel('mcp__nova_camera'), 'nova_camera')
  assert.equal(channelTabs.channelLabel('mcp__nova_knowledge'), '知识库')
  assert.equal(channelTabs.channelLabel('mcp__acme_tools'), 'acme_tools', 'a dynamic server sheds its prefix')
  assert.equal(channelTabs.channelLabel('unknown_channel'), 'unknown_channel')
  assert.equal(channelTabs.channelLabel(undefined), '')
})

test('conversation leads the rail and other channels keep payload order', () => {
  const ordered = channelTabs.orderChannelsConversationFirst([
    {name: 'codex'}, {name: 'guard'}, {name: 'conversation'}, {name: 'watch'},
  ])

  assert.deepEqual(ordered.map(channel => channel.name), ['conversation', 'codex', 'guard', 'watch'])
  assert.deepEqual(channelTabs.orderChannelsConversationFirst([]), [])
  assert.deepEqual(channelTabs.orderChannelsConversationFirst(null), [], 'a malformed payload yields no tabs')
  assert.deepEqual(
    channelTabs.orderChannelsConversationFirst([{name: 'watch'}, {}]).map(channel => channel.name),
    ['watch'],
    'a nameless channel cannot own a tab',
  )
})

test('rail navigation rolls over a runtime-sized channel list', () => {
  const names = ['conversation', 'watch', 'guard']

  assert.equal(channelTabs.channelTabForKey(names, 'conversation', 'ArrowRight'), 'watch')
  assert.equal(channelTabs.channelTabForKey(names, 'conversation', 'ArrowLeft'), 'guard', 'wraps backwards')
  assert.equal(channelTabs.channelTabForKey(names, 'guard', 'ArrowRight'), 'conversation', 'wraps forwards')
  assert.equal(channelTabs.channelTabForKey(names, 'guard', 'Home'), 'conversation')
  assert.equal(channelTabs.channelTabForKey(names, 'conversation', 'End'), 'guard')
  assert.equal(channelTabs.channelTabForKey(names, 'conversation', 'Tab'), null, 'other keys pass through')
  assert.equal(channelTabs.channelTabForKey(names, 'vanished', 'ArrowRight'), null)
  assert.equal(channelTabs.channelTabForKey([], 'conversation', 'ArrowRight'), null)
})

test('the selected channel survives a refresh and falls back when it disappears', () => {
  assert.equal(channelTabs.resolveActiveChannel(['conversation', 'guard'], 'guard'), 'guard')
  assert.equal(
    channelTabs.resolveActiveChannel(['conversation', 'watch'], 'guard'),
    'conversation',
    'a channel the backend stopped reporting yields to the first',
  )
  assert.equal(channelTabs.resolveActiveChannel(['conversation'], null), 'conversation')
  assert.equal(channelTabs.resolveActiveChannel([], 'guard'), null)
})

test('a channel accent follows its name, not its position in the rail', () => {
  assert.equal(channelTabs.channelAccent('watch'), channelTabs.channelAccent('watch'))
  assert.match(channelTabs.channelAccent('conversation'), /^#[0-9a-f]{6}$/)
  assert.match(channelTabs.channelAccent(''), /^#[0-9a-f]{6}$/, 'never yields undefined')
})


test('memory board keyboard navigation includes local memory', async () => {
  const {boardTabForKey} = await import('../src/renderer/channel-tabs.mjs')
  assert.equal(boardTabForKey('memory', 'ArrowRight'), 'personal')
  assert.equal(boardTabForKey('personal', 'ArrowRight'), 'diagnostics')
  assert.equal(boardTabForKey('diagnostics', 'ArrowRight'), 'memory')
  assert.equal(boardTabForKey('memory', 'ArrowLeft'), 'diagnostics')
  assert.equal(boardTabForKey('personal', 'Home'), 'memory')
  assert.equal(boardTabForKey('memory', 'End'), 'diagnostics')
  assert.equal(boardTabForKey('unknown', 'ArrowRight'), null)
  assert.equal(boardTabForKey('memory', 'Enter'), null)
})

test('the board stylesheet keeps the diagnostics record styling', async () => {
  const css = await readFile(new URL('../src/renderer/memory-board.css', import.meta.url), 'utf8')

  assert.match(css, /#diagnostics/u)
  assert.match(css, /\.diagnostic-record/u)
})

test('the board stylesheet keeps channel card, scroll region and tab styling', async () => {
  const css = await readFile(new URL('../src/renderer/memory-board.css', import.meta.url), 'utf8')

  assert.match(css, /#channels\s*\{\s*display:\s*block;\s*\}/)
  assert.doesNotMatch(css, /\.channel-card:nth-child/, 'accents follow the channel, not its slot')
  assert.match(css, /\.channel-items\s*\{[^}]*overflow:\s*auto;/s)
  assert.match(css, /font-family:\s*ui-monospace/)
  assert.match(css, /\.channel-tabs\s*\{[^}]*overflow-x:\s*auto;/s)
  assert.match(css, /\.channel-tabs \.channel-tab\[aria-selected="true"\]/)
})
