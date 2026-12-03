import React from 'react'
import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,fireEvent,mountOrch,waitFor} from './react-fixtures/orch.tsx'
import {CardFeed} from '../src/renderer/react/orchestration/cards.tsx'
import {COPY,FEISHU_MODES} from '../src/renderer/react/orchestration/types.ts'

let current:any
afterEach(()=>{current?.dispose();current=null;cleanup()})
const card=(root:HTMLElement,title:string)=>[...root.querySelectorAll<HTMLElement>('.orch-card')].find(c=>c.textContent!.includes(title))!
const btn=(el:HTMLElement,label:string)=>[...el.querySelectorAll('button')].find(b=>b.textContent===label)!
const click=(el:Element)=>act(async()=>{fireEvent.click(el)})

test('suggest cards show the fixed button copy and call card.act with id, revision and action',async()=>{
 const fx=await import('../src/renderer/react/orchestration/fixture.ts')
 const f=fx.createFixture('active');f.dispose()
 const target=f.snapshot().cards.find((c:any)=>c.id==='c-gh-2')!
 const opened:string[][]=[]
 current=mountOrch(<CardFeed cards={[target]}/>,'active',{
  openTask:async(...args)=>{opened.push(args)},
  override:()=>({'orch.card.act':async()=>({task_id:'task-1',worker_id:'worker-1'})}),
 })
 const root=current.container as HTMLElement
 const el=card(root,'PR #229')
 assert.deepEqual([...el.querySelectorAll('.orch-card-actions button')].map(b=>b.textContent),[COPY.run,COPY.steps,'隐藏'])
 await click(btn(el,COPY.run))
 await waitFor(()=>assert.equal(current.log.length,1))
 assert.deepEqual(current.log[0],['orch.card.act',{card_id:'c-gh-2',revision:target.source.revision,action:'run'}])
 assert.deepEqual(opened,[['task-1','worker-1']])
})

test('each button maps to its own action',async()=>{
 const f=(await import('../src/renderer/react/orchestration/fixture.ts')).createFixture('active');f.dispose()
 const target=f.snapshot().cards.find((c:any)=>c.id==='c-gh-2')!
 current=mountOrch(<CardFeed cards={[target]}/>,'active',{override:()=>({'orch.card.act':async()=>({})})})
 const el=card(current.container,'PR #229')
 await click(btn(el,COPY.steps));await waitFor(()=>assert.equal(current.log.at(-1)[1].action,'steps'))
 await click(btn(el,'隐藏'));await waitFor(()=>assert.equal(current.log.at(-1)[1].action,'dismiss'))
})

test('Feishu cards show the sender and message once without presenting trial as Auto',async()=>{
 const f=(await import('../src/renderer/react/orchestration/fixture.ts')).createFixture('active');f.dispose()
 const target=f.snapshot().cards.find((c:any)=>c.source.disposition==='would_auto_run')!
 const message='请看这条消息'
 const card={...target,title:'飞书：@_user_1 '+message,why_now:message,facts:[message],next_steps:['只读分析来源内容并给出建议'],source:{...target.source,sender_name:'测试发送者'}}
 current=mountOrch(<CardFeed cards={[card]}/>)
 const text=current.container.textContent!
 assert.ok(text.includes(FEISHU_MODES.ask))
 assert.ok(text.includes('测试发送者'))
 assert.equal(text.split(message).length,2)
 assert.doesNotMatch(text,/Auto|@_user_|只读分析来源/u)
})

test('a revision conflict explains that the card changed',async()=>{
 const f=(await import('../src/renderer/react/orchestration/fixture.ts')).createFixture('active');f.dispose()
 const target=f.snapshot().cards.find((c:any)=>c.id==='c-gh-2')!
 current=mountOrch(<CardFeed cards={[target]}/>,'active',{override:()=>({'orch.card.act':async()=>{throw Error('revision_conflict')}})})
 const el=card(current.container,'PR #229')
 await click(btn(el,COPY.run))
 await waitFor(()=>assert.ok(el.querySelector('[role="alert"]')!.textContent!.includes('卡片已更新')))
})

test('buttons are disabled while a request is in flight and when offline',async()=>{
 const f=(await import('../src/renderer/react/orchestration/fixture.ts')).createFixture('active');f.dispose()
 const target=f.snapshot().cards.find((c:any)=>c.id==='c-gh-2')!
 let release=()=>{}
 current=mountOrch(<CardFeed cards={[target]}/>,'active',{override:()=>({'orch.card.act':()=>new Promise<any>(r=>{release=()=>r({})})})})
 const el=card(current.container,'PR #229')
 await click(btn(el,COPY.run))
 assert.equal(btn(el,COPY.steps).disabled,true)
 await click(btn(el,COPY.steps));assert.equal(current.log.length,1)
 await act(async()=>release())
 cleanup();current.dispose()
 current=mountOrch(<CardFeed cards={[target]}/>,'active',{connected:false})
 assert.equal(btn(card(current.container,'PR #229'),COPY.run).disabled,true)
})

test('running cards link to their agent instead of offering actions',async()=>{
 const f=(await import('../src/renderer/react/orchestration/fixture.ts')).createFixture('active');f.dispose()
 const target=f.snapshot().cards.find((c:any)=>c.source.disposition==='running')!
 current=mountOrch(<CardFeed cards={[target]}/>)
  const el=current.container.querySelector('.orch-card') as HTMLElement
  assert.equal(el.querySelectorAll('.orch-card-actions button').length,0)
 const linked=btn(el,'已派遣智能体')
 await act(async()=>{linked.focus()})
 await waitFor(()=>assert.match(document.querySelector('[role=tooltip]')?.textContent??'',/开始时间.*最后更新/u))
 await click(linked)
 assert.deepEqual(current.log.at(-1),['open',target.worker_id])
})

test('terminal cards never offer run; failed cards offer explicit retry',async()=>{
  const f=(await import('../src/renderer/react/orchestration/fixture.ts')).createFixture('active');f.dispose()
  const base=f.snapshot().cards[0]!
  const cards=['done','cancelled','failed'].map(disposition=>({...base,id:disposition,title:disposition,source:{...base.source,disposition,actions:['run','steps','dismiss']}}))
  current=mountOrch(<CardFeed cards={cards as any}/>)
  assert.equal([...current.container.querySelectorAll('button')].some((b:any)=>b.textContent===COPY.run),false)
  await click(btn(card(current.container,'failed'),'重试派遣'))
  await waitFor(()=>assert.equal(current.log.at(-1)[1].action,'run'))
})
