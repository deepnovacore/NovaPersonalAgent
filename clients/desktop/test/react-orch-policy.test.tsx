import React from 'react'
import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,fireEvent,mountOrch,waitFor} from './react-fixtures/orch.tsx'
import {PolicyPanel} from '../src/renderer/react/orchestration/policy.tsx'

let current:any
afterEach(()=>{current?.dispose();cleanup()})

test('policy shows approval and real Auto with a token warning, and preserves the tier when toggled',async()=>{
 current=mountOrch(<PolicyPanel sources={['feishu']}/>,'active')
 const root=current.container as HTMLElement
 await waitFor(()=>assert.ok(root.querySelector('.orch-policy')))
 const radios=()=>[...root.querySelectorAll<HTMLButtonElement>('[role=radio]')]
 assert.deepEqual(radios().map(r=>r.textContent),['NearSide 让我审批','NearSide 直接做'])
 assert.match(radios()[1]!.getAttribute('aria-description')??'',/可能会消耗大量 token/)
 assert.equal(radios()[0]!.getAttribute('aria-checked'),'true')
 assert.ok(radios().every(r=>r.getAttribute('aria-description')))
 await act(async()=>{fireEvent.click(radios()[1])})
 await waitFor(()=>assert.ok(current.log.some(([m,p]:any)=>m==='orch.policy.set'&&p.mode==='auto')))
 const sw=root.querySelector<HTMLElement>('[role=switch]')!
 await act(async()=>{fireEvent.click(sw)})
 await waitFor(()=>assert.ok(current.log.some(([m,p]:any)=>m==='orch.policy.set'&&p.mode==='off')))
 await waitFor(()=>assert.ok(radios().every(r=>r.disabled)))
 await act(async()=>{fireEvent.click(root.querySelector('[role=switch]')!)})
 await waitFor(()=>assert.ok(current.log.filter(([m]:any)=>m==='orch.policy.set').at(-1)[1].mode==='auto'),'re-enabling restores the last tier')
})
