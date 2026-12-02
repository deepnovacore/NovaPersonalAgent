import React from 'react'
import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,fireEvent,mountOrch} from './react-fixtures/orch.tsx'
import {CardFeed,OrchCardView,httpsURL} from '../src/renderer/react/orchestration/cards.tsx'
import {ThreadTimeline} from '../src/renderer/react/orchestration/worker-thread.tsx'
import {createFixture} from '../src/renderer/react/orchestration/fixture.ts'

let current:any
afterEach(()=>{current?.dispose();current=null;cleanup()})
const SCRIPT='<script>window.__pwned=1</script>',IMG='<img src=x onerror="window.__pwned=1">'
const base=()=>{const f=createFixture('active');f.dispose();return f.snapshot().cards.find(c=>c.id==='c-gh-2')!}

test('card text is rendered as plain text and never as markup',()=>{
 const card={...base(),title:SCRIPT,why_now:IMG,facts:[IMG],next_steps:[SCRIPT],steps_text:SCRIPT,source:{...base().source,observe_note:IMG}}
 current=mountOrch(<CardFeed cards={[card]}/>)
 const root=current.container as HTMLElement
 assert.equal(root.querySelectorAll('script, img, iframe, object').length,0)
 assert.ok(root.textContent!.includes(SCRIPT))
 assert.ok(root.textContent!.includes(IMG))
 assert.equal((globalThis as any).window.__pwned,undefined)
})

test('only https links render as anchors, with safe rel and target',()=>{
 const links=[
  {label:'bad js',url:'javascript:alert(1)'},{label:'bad data',url:'data:text/html,<b>x</b>'},{label:'bad http',url:'http://example.com/a'},
  {label:'bad file',url:'file:///etc/passwd'},{label:'bad rel',url:'//evil.example/x'},{label:'ok',url:'https://github.com/example-org/x/issues/1'},
 ]
 current=mountOrch(<CardFeed cards={[{...base(),links}]}/>)
 const anchors=[...current.container.querySelectorAll('a')] as HTMLAnchorElement[]
 assert.deepEqual(anchors.map(a=>a.textContent),['ok'])
 assert.equal(anchors[0].getAttribute('href'),'https://github.com/example-org/x/issues/1')
 assert.equal(anchors[0].rel,'noopener noreferrer')
 assert.equal(anchors[0].target,'_blank')
 assert.ok(!current.container.innerHTML.includes('javascript:'))
})

test('httpsURL rejects non-https and malformed values',()=>{
 for(const bad of ['javascript:alert(1)','http://a.b','ftp://a.b','','   ',null,undefined,42,{},'not a url'])assert.equal(httpsURL(bad),null,String(bad))
 assert.equal(typeof httpsURL('https://example.com/x'),'string')
})

test('agent thread items render text only',()=>{
 const items:any[]=[
  {kind:'message',role:'agent',text:SCRIPT,at:new Date().toISOString()},
  {kind:'tool',title:IMG,status:'done',at:new Date().toISOString()},
  {kind:'permission',request_id:'r',summary:IMG,decision:'pending',at:new Date().toISOString()},
  {kind:'report',report:{state:'waiting',summary:SCRIPT,attention:{kind:'approval',prompt:IMG}}},
 ]
 current=mountOrch(<ThreadTimeline items={items} disabled={false} decide={()=>{}}/>)
 const root=current.container as HTMLElement
 assert.equal(root.querySelectorAll('script, img').length,0)
 assert.ok(root.textContent!.includes(SCRIPT));assert.ok(root.textContent!.includes(IMG))
})

test('orchestration sources never use dangerouslySetInnerHTML',async()=>{
 const {readdirSync,readFileSync}=await import('node:fs')
 const dir=new URL('../src/renderer/react/orchestration/',import.meta.url)
 for(const name of readdirSync(dir).filter(n=>/\.tsx?$/.test(n)&&!/fixture/.test(n)))
  assert.ok(!readFileSync(new URL(name,dir),'utf8').includes('dangerouslySetInnerHTML'),name)
})

test('Feishu dispatch opens the returned worker and hides historical template steps',async()=>{
 const sample=base()
 const card={...sample,steps_text:'只读分析来源内容并给出建议',source:{...sample.source,source_kind:'feishu' as const}}
 const view=mountOrch(<OrchCardView card={card}/>,'active',{
  override:()=>({'orch.card.act':async()=>({worker_id:'new-worker',task_id:'new-task'})}),
  openTask:async()=>{throw Error('Feishu dispatch should open the agent tab')},
 })
 try{
  assert.doesNotMatch(view.container.textContent??'',/只读分析来源内容并给出建议|给我行动步骤/u)
  const dispatch=[...view.container.querySelectorAll('button')].find(button=>button.textContent?.includes('派遣智能体'))!
  await act(async()=>{fireEvent.click(dispatch);fireEvent.click(dispatch)})
  assert.deepEqual(view.log,[['orch.card.act',{card_id:card.id,revision:card.source.revision,action:'run'}],['open','new-worker']])
 }finally{view.dispose()}
})
