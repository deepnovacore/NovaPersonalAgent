import test from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'https://nova.local',pretendToBeVisual:true})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,Event:dom.window.Event,KeyboardEvent:dom.window.KeyboardEvent,IS_REACT_ACT_ENVIRONMENT:true})
Object.defineProperty(globalThis,'navigator',{value:dom.window.navigator,configurable:true})
const {render,act,fireEvent}=await import('@testing-library/react')
const {usePendingDelete}=await import('../src/renderer/react/ui/pending-delete.tsx')

test('an earlier delete that fails never hides the undo of the next one',async()=>{
 const written:string[]=[];let api:any
 function Host(){api=usePendingDelete({windowMs:50});return api.notice}
 const v=render(<Host/>)
 await act(async()=>api.remove({key:'a',title:'A',commit:async()=>{throw Error('nope')}}))
 // B starts: A is written now and fails, B keeps its undo.
 await act(async()=>{api.remove({key:'b',title:'B',commit:()=>{written.push('b')}});await new Promise(resolve=>setTimeout(resolve,0))})
 const text=document.body.textContent??''
 assert.ok(text.includes('没删掉，已放回'),'A says it is back');assert.ok(text.includes('已删除「B」'),'B still offers undo')
 assert.equal(api.isHidden('a'),false,'A shows again')
 await act(async()=>{fireEvent.keyDown(document,{key:'z',metaKey:true})})
 await act(async()=>{await new Promise(resolve=>setTimeout(resolve,80))})
 assert.deepEqual(written,[],'⌘Z took B back, so nothing was written');assert.equal(api.isHidden('b'),false)
 v.unmount()
})
