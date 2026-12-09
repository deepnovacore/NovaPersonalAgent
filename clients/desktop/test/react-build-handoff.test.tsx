import test from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom = new JSDOM('<!doctype html><html><body></body></html>', {url: 'https://nova.local/'})
Object.assign(globalThis, {window: dom.window, document: dom.window.document, HTMLElement: dom.window.HTMLElement, Node: dom.window.Node, IS_REACT_ACT_ENVIRONMENT: true})
const {renderToStaticMarkup} = await import('react-dom/server')
const {withHandoff} = await import('../src/renderer/react/chat/build.tsx')

const group = (steps: any[], key: string) => <div data-group={key}>{steps.length}</div>
const at = '2026-12-08T10:00:00.000Z'
const step = (minute: number, message_id?: string) => ({id: `s${minute}`, started_at: `2026-12-08T10:0${minute}:00.000Z`, ...(message_id ? {message_id} : {})})

test('steps with no message get the takeover divider too', () => {
  const steps = [step(0), step(2)]
  const html = renderToStaticMarkup(<>{withHandoff(steps, steps, {at: '2026-12-08T10:01:00.000Z', side: 'background'}, 'unlinked', group)}</>)
  assert.match(html, /handoff-divider/)
  assert.match(html, /data-group="unlinked:handoff"/)
})

test('only the message the takeover continued shows the divider', () => {
  const all = [step(0, 'm1'), step(2, 'm2')]
  const first = renderToStaticMarkup(<>{withHandoff(all, [all[0]], {at, side: 'desktop'}, 'm1', group)}</>)
  assert.doesNotMatch(first, /handoff-divider/)
  const second = renderToStaticMarkup(<>{withHandoff(all, [all[1]], {at: '2026-12-08T10:01:00.000Z', side: 'desktop'}, 'm2', group)}</>)
  assert.match(second, /handoff-divider/)
})
