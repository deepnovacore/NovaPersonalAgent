import test from 'node:test'
import assert from 'node:assert/strict'
import React, {act, useState} from 'react'
import {JSDOM} from 'jsdom'

test('a language switch re-renders every window in place, keeping drafts, unsaved edits and mounted state', async () => {
 const dom = new JSDOM('<!doctype html><html><body><div id="root"></div></body></html>', {url: 'http://localhost', pretendToBeVisual: true})
 Object.assign(globalThis, {window: dom.window, document: dom.window.document, HTMLElement: dom.window.HTMLElement, Element: dom.window.Element, Node: dom.window.Node, Event: dom.window.Event, IS_REACT_ACT_ENVIRONMENT: true})
 dom.window.matchMedia = (() => ({matches: false, addEventListener() {}, removeEventListener() {}})) as any
 const pushed: Array<(value: string) => void> = []
 ;(dom.window as any).novaPersonalAgentDesktop = {language: 'zh-CN', interfaceLanguage: async () => 'zh-CN', onLanguageChanged: (callback: any) => { pushed.push(callback); return () => {} }}
 const {createRoot} = await import('react-dom/client')
 const {DesktopTheme, ErrorBoundary} = await import('../src/renderer/react/theme.tsx')
 const {t} = await import('../src/renderer/locale.mjs')
 let mounts = 0
 function Editor() {
  // Unsaved settings edits and composer drafts live in component state like this one.
  const [draft, setDraft] = useState('')
  React.useEffect(() => { mounts += 1 }, [])
  return <label>{t('消息草稿')}<input aria-label="draft" value={draft} onChange={event => setDraft(event.target.value)}/></label>
 }
 function App() { return <main><h1>{t('设置')}</h1><Editor/></main> }
 const root = createRoot(document.getElementById('root')!)
 try {
  await act(async () => { root.render(<DesktopTheme><ErrorBoundary><App/></ErrorBoundary></DesktopTheme>) })
  await act(async () => { await new Promise(resolve => setTimeout(resolve, 0)) })
  const input = document.querySelector('input[aria-label="draft"]') as HTMLInputElement
  const setter = Object.getOwnPropertyDescriptor(dom.window.HTMLInputElement.prototype, 'value')!.set!
  await act(async () => { setter.call(input, '还没发出去的话'); input.dispatchEvent(new dom.window.Event('input', {bubbles: true})) })
  assert.equal(document.querySelector('h1')!.textContent, '设置')
  assert.equal(pushed.length, 1, 'the window follows saved language changes')

  await act(async () => { pushed[0]('en') })
  assert.equal(document.querySelector('h1')!.textContent, 'Settings')
  assert.match(document.querySelector('label')!.textContent!, /Message draft/)
  assert.equal(document.documentElement.lang, 'en')
  // Same node, same value, never remounted: nothing the user typed is lost.
  assert.equal(document.querySelector('input[aria-label="draft"]'), input)
  assert.equal(input.value, '还没发出去的话')
  assert.equal(mounts, 1)

  await act(async () => { pushed[0]('zh-CN') })
  assert.equal(document.querySelector('h1')!.textContent, '设置')
  assert.equal(input.value, '还没发出去的话')
  assert.equal(mounts, 1)
 } finally {
  await act(async () => root.unmount())
  dom.window.close()
 }
})
