import React from 'react'
import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,fireEvent,mountOrch,waitFor} from './react-fixtures/orch.tsx'
import {FeishuPage} from '../src/renderer/react/orchestration/feishu-page.tsx'
import {WorkspacePage} from '../src/renderer/react/pages.tsx'

let current:any
afterEach(()=>{current?.dispose();cleanup();localStorage.clear()})
const click=(element:Element)=>act(async()=>{fireEvent.click(element)})
const chip=(root:Element,label:string)=>[...root.querySelectorAll<HTMLButtonElement>('.orch-chip')].find(c=>c.textContent!.startsWith(label))!
const titles=(root:Element)=>root.querySelectorAll('.orch-card').length

test('Feishu page filters by followed chat, counts per chat and remembers the choice',async()=>{
 current=mountOrch(<FeishuPage/>,'active');const root=current.container as HTMLElement
 await waitFor(()=>assert.ok(root.querySelector('.orch-chips')))
 const all=titles(root);assert.ok(all>1)
 await click(chip(root,'产品评审群'))
 assert.ok(titles(root)<all);assert.equal(chip(root,'产品评审群').getAttribute('aria-pressed'),'true')
 assert.equal(localStorage.getItem('nova:feishu-chat-filter')!.length>0,true)
 cleanup();current.dispose()
 current=mountOrch(<FeishuPage/>,'active')
 await waitFor(()=>assert.equal(chip(current.container,'产品评审群').getAttribute('aria-pressed'),'true'))
})

test('more than five followed chats switch to a searchable dropdown',async()=>{
 current=mountOrch(<FeishuPage/>,'active',{override:fx=>{const s=fx.snapshot();for(let i=0;i<6;i++)s.feishu.chats.push({chat_id:`oc_extra_${i}`,name:`扩展群 ${i}`,kind:'group',selected:true} as any);return {}}})
 const root=current.container as HTMLElement
 await waitFor(()=>assert.ok(root.querySelector('.orch-chip-select')))
 await click(root.querySelector('.orch-chip-select')!)
 await waitFor(()=>assert.ok(document.querySelector('.orch-chat-options')))
 await act(async()=>{fireEvent.change(document.querySelector('.orch-search input')!,{target:{value:'扩展群 3'}})})
 const options=[...document.querySelectorAll('.orch-chat-options [role="option"]')]
 assert.equal(options.length,1);assert.match(options[0].textContent!,/扩展群 3/u)
})

test('the timeline page never shows orchestration cards or a source filter',async()=>{
 const c={snapshot:{life:{items:[]},timeline:{},sources:[]},connected:true,command:async()=>({})}
 current=mountOrch(<WorkspacePage identity={null} page="timeline" c={c} run={(a:any)=>a()} api={{}} discuss={()=>{}} startConversation={()=>{}} openTask={()=>{}} openSettings={()=>{}}/>,'active')
 const root=current.container as HTMLElement
 assert.ok(current.fx.snapshot().cards.length>0)
 await act(async()=>{await new Promise(r=>setTimeout(r,50))})
 // The timeline page really rendered, and no orchestration surface came with it.
 assert.ok(root.querySelector('.timeline-content'),'timeline content rendered')
 assert.equal(root.querySelectorAll('.orch-card,.orch-feed,.orch-page,[aria-label="按来源筛选"]').length,0)
 const text=root.textContent??''
 for(const card of current.fx.snapshot().cards)assert.equal(text.includes(card.title),false,`${card.title} leaked into the timeline`)
})
