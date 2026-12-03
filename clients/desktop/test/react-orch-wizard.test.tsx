import React from 'react'
import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,fireEvent,mountOrch,waitFor} from './react-fixtures/orch.tsx'
import {canAdvance,initialWizard,visibleChats,wizardReducer} from '../src/renderer/react/orchestration/onboarding.ts'
import {FeishuWizard} from '../src/renderer/react/orchestration/feishu-wizard.tsx'

let current:any
afterEach(()=>{current?.dispose();current=null;cleanup()})
const text=(root:HTMLElement)=>root.textContent??''
const click=async(el:Element)=>act(async()=>{fireEvent.click(el)})
const button=(root:HTMLElement,label:string)=>[...root.querySelectorAll('button')].find(b=>b.textContent?.includes(label))!

test('the reducer walks connect → chats → mode and clamps at both ends',()=>{
 let s=initialWizard()
 s=wizardReducer(s,{type:'back'});assert.equal(s.step,'connect')
 s=wizardReducer(wizardReducer(s,{type:'next'}),{type:'next'});assert.equal(s.step,'mode')
 assert.equal(wizardReducer(s,{type:'next'}).step,'mode')
 assert.equal(wizardReducer(s,{type:'mode',mode:'observe'}).mode,'observe')
})

test('a refreshed list restores server selections alongside local changes',()=>{
 let s=wizardReducer(initialWizard(),{type:'selection',ids:['a']})
 s=wizardReducer(s,{type:'all',ids:['a','b']})
 assert.deepEqual(s.selected,['a','b'])
 assert.deepEqual(wizardReducer(s,{type:'selection',ids:[]}).selected,[])
})

test('advancing needs a connection, then at least one selected chat',()=>{
 const s=initialWizard()
 assert.equal(canAdvance(s,false),false);assert.equal(canAdvance(s,true),true)
 assert.equal(canAdvance({...s,step:'chats'},true),false)
 assert.equal(canAdvance({...s,step:'chats',selected:['a']},true),true)
})

test('chat search is a plain case-insensitive substring match, never a regex',()=>{
 const chats=[{chat_id:'1',name:'Release (v2)',kind:'group',last_active:null,selected:false},{chat_id:'2',name:'release',kind:'p2p',last_active:'2026-01-01T00:00:00Z',selected:false}] as any
 assert.deepEqual(visibleChats(chats,'RELEASE').map(c=>c.chat_id),['2','1'])
 assert.deepEqual(visibleChats(chats,'(v2)').map(c=>c.chat_id),['1'])
 assert.deepEqual(visibleChats(chats,'.*'),[])
})

test('finishing saves chats first, then the policy, then calls onDone',async()=>{
 let done=0
 current=mountOrch(<FeishuWizard onDone={()=>{done++}}/>,'setup')
 const root=current.container as HTMLElement
  assert.ok(text(root).includes('连接飞书'))
  assert.ok(!text(root).includes('已检测到飞书登录'))
  assert.match(text(root),/你在设置里授权的飞书账号/u)
 await click(button(root,'下一步'))
 assert.equal(button(root,'下一步').disabled,true)
 const boxes=root.querySelectorAll<HTMLInputElement>('.orch-chat-row input')
 assert.ok(boxes.length>1)
 await click(boxes[0]);await click(boxes[1])
 assert.ok(text(root).includes(`已选 2 / ${boxes.length}`))
 const search=root.querySelector<HTMLInputElement>('input[type="search"]')!
 await act(async()=>{fireEvent.change(search,{target:{value:'不存在的会话'}})})
 assert.ok(text(root).includes('没有匹配的会话'))
 await act(async()=>{fireEvent.change(search,{target:{value:''}})})
 await click(button(root,'下一步'))
 await click(root.querySelector('[role="radio"][aria-checked="false"]')!)
 await click(button(root,'完成'))
 await waitFor(()=>assert.equal(done,1))
 const methods=current.log.map((l:any)=>l[0])
 assert.deepEqual(methods,['orch.feishu.chats','orch.feishu.configure','orch.policy.set','orch.feishu.resume'])
 assert.equal(current.log[1][1].chat_ids.length,2)
 assert.equal(current.log[2][1].source,'feishu');assert.equal(current.log[2][1].mode,'auto')
})

test('a failed save keeps the wizard open and shows the error',async()=>{
 let done=0
 current=mountOrch(<FeishuWizard onDone={()=>{done++}}/>,'active',{override:()=>({'orch.feishu.configure':async()=>{throw Error('boom')}})})
 const root=current.container as HTMLElement
 await click(button(root,'下一步'));await click(button(root,'下一步'))
 await click(button(root,'完成'))
 await waitFor(()=>assert.ok(text(root).includes('boom')))
 assert.equal(done,0)
})

test('type filters and search compose without losing the selection',async()=>{
 const chats=[
  {chat_id:'group',name:'Release Team',kind:'group',last_active:null,selected:false},
  {chat_id:'p2p',name:'Release Owner',kind:'p2p',last_active:null,selected:true},
  {chat_id:'unknown',name:'Release Archive',kind:'unknown',last_active:null,selected:false},
  {chat_id:'other',name:'Other Team',kind:'group',last_active:null,selected:false},
 ]
 current=mountOrch(<FeishuWizard onDone={()=>{}}/>,'setup',{override:()=>({'orch.feishu.chats':async()=>({chats})})})
 const root=current.container as HTMLElement
 await click(button(root,'下一步'))
 await waitFor(()=>assert.match(text(root),/类型未知/u))
 const filters=root.querySelector('[aria-label="会话类型"]') as HTMLElement
 await click(button(filters,'群聊'))
 await act(async()=>{fireEvent.change(root.querySelector('input[type="search"]')!,{target:{value:'Release'}})})
 const rows=()=>[...root.querySelectorAll('.orch-chat-name')].map(row=>row.textContent)
 assert.deepEqual(rows(),['Release Team'])
 await click(button(root,'全选当前结果'))
 await click(button(filters,'单聊'))
 assert.deepEqual(rows(),['Release Owner'])
 await click(button(filters,'已选'))
 assert.deepEqual(rows(),['Release Team','Release Owner'])
})

test('the wizard lists candidate chats from the command when the snapshot has none',async()=>{
 current=mountOrch(<FeishuWizard onDone={()=>{}}/>,'setup',{override:fx=>{fx.snapshot().feishu.chats.length=0;return {'orch.feishu.chats':async()=>({chats:[{chat_id:'oc_1',name:'Test Group',kind:'group',last_active:null,selected:false}]})}}})
 const root=current.container as HTMLElement
 await click(button(root,'下一步'))
 await waitFor(()=>assert.ok(text(root).includes('Test Group')))
 assert.ok(text(root).includes('已选 0 / 1'))
})

test('the connect step offers a settings shortcut while Feishu itself is unauthorized',async()=>{
 current=mountOrch(<FeishuWizard onDone={()=>{}}/>,'setup')
 const root=current.container as HTMLElement
 const button_=button(root,'去设置连接')
 assert.ok(button_,'unauthorized Feishu shows 去设置连接')
 await click(button_)
 assert.deepEqual(current.log.at(-1),['openSettings','connectors'])
 cleanup();current.dispose()
 // An authorized runtime does not show the shortcut.
 current=mountOrch(<FeishuWizard onDone={()=>{}}/>,'active')
 assert.equal(button(current.container as HTMLElement,'去设置连接'),undefined)
})

test('a failed chat load shows the error instead of staying on loading',async()=>{
 current=mountOrch(<FeishuWizard onDone={()=>{}}/>,'setup',{override:fx=>{fx.snapshot().feishu.chats.length=0;return {'orch.feishu.chats':async()=>{throw Error('请先登录飞书')}}}})
 const root=current.container as HTMLElement
 await click(button(root,'下一步'))
 await waitFor(()=>assert.ok(text(root).includes('请先登录飞书')))
 assert.ok(!text(root).includes('加载中'))
})
