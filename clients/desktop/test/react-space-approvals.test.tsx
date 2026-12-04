import test from 'node:test'
import assert from 'node:assert/strict'
import React,{act} from 'react'
import {JSDOM} from 'jsdom'
import {SpaceApprovalCards} from '../src/renderer/react/chat/space-approvals.tsx'

// 15 §P5, board A ②: the desktop's cross-device approval cards.

async function mount(cards:any[],{touchId=true,reply=async()=>({ok:true})}:{touchId?:boolean,reply?:(input:any)=>Promise<any>}={}){
 const dom=new JSDOM('<!doctype html><html><body><div id="root"></div></body></html>',{url:'http://localhost',pretendToBeVisual:true})
 Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,Element:dom.window.Element,Node:dom.window.Node,Event:dom.window.Event,IS_REACT_ACT_ENVIRONMENT:true})
 const {createRoot}=await import('react-dom/client')
 const sent:any[]=[],c:any={connected:true,snapshot:{space_approvals:cards}}
 const api={space:{touchId:async()=>touchId,answerApproval:async(input:any)=>{sent.push(input);return reply(input)}}}
 const root=createRoot(document.getElementById('root')!),render=()=>root.render(<SpaceApprovalCards c={c} api={api} run={(f:any)=>Promise.resolve().then(f)}/>)
 await act(async()=>{render()})
 const buttons=()=>[...document.querySelectorAll('button')].map(b=>b.textContent)
 const press=async(text:string)=>{const b=[...document.querySelectorAll('button')].find(n=>n.textContent===text) as HTMLButtonElement;assert.ok(b,`no button ${text}: ${buttons()}`);await act(async()=>{b.click()});await act(async()=>{})}
 return {c,sent,buttons,press,update:async(next:any[])=>{c.snapshot={space_approvals:next};await act(async()=>{render()})},close:async()=>{await act(async()=>root.unmount());dom.window.close()}}
}

const card=(over:any={})=>({approval:'a1',from:'mac',from_name:'MacBook Pro',task:'t1',critical:false,ask:{summary:'运行命令',title:'升级 nova-site 依赖',detail:'npm install -D vitest@3'},state:'pending',standing:null,answerable:true,mine:false,...over})

test('an ordinary card: who asks, what, and allow / deny / allow for this task',async()=>{
 const h=await mount([card()]);try{
  assert.match(document.querySelector('.space-approval-title')!.textContent!,/MacBook Pro 想运行命令/)
  assert.equal(document.querySelector('.space-approval-detail')!.textContent,'npm install -D vitest@3')
  assert.deepEqual(h.buttons(),['允许','不允许','这个任务里都允许'])
  await h.press('这个任务里都允许')
  assert.deepEqual(h.sent,[{approval:'a1',decision:'approve',forTask:true,summary:'运行命令'}])
  // Queued until read back: the buttons wait.
  await h.update([card({standing:'pending'})])
  assert.ok([...document.querySelectorAll('button')].every(b=>(b as HTMLButtonElement).disabled))
  // Answered elsewhere: one line.
  await h.update([card({state:'answered',decision:'approve',answeredBy:'phone',answered_by_name:'iPhone',standing:'lost'})])
  assert.equal(document.querySelector('.space-approval-card'),null)
  assert.match(document.querySelector('.space-approval-folded')!.textContent!,/已在 iPhone 上允许 · 运行命令/)
  await h.press('×')
  assert.equal(document.querySelector('.space-approvals'),null)
 }finally{await h.close()}
})

test('a critical card: Touch ID button, no blanket allow; without Touch ID or on the requester it points elsewhere',async()=>{
 let h=await mount([card({critical:true,ask:{summary:'删除 12 个文件'}})]);try{
  assert.deepEqual(h.buttons(),['用触控 ID 允许','不允许'])
  await h.press('用触控 ID 允许')
  assert.deepEqual(h.sent,[{approval:'a1',decision:'approve',summary:'删除 12 个文件'}])
 }finally{await h.close()}
 h=await mount([card({critical:true})],{touchId:false});try{
  assert.match(document.querySelector('.space-approval-actions')!.textContent!,/请在手机上确认/)
  assert.deepEqual(h.buttons(),['不允许'])
 }finally{await h.close()}
 h=await mount([card({critical:true,answerable:false,mine:true})]);try{
  assert.match(document.querySelector('.space-approval-actions')!.textContent!,/请在另一台设备上确认/)
  assert.deepEqual(h.buttons(),[])
 }finally{await h.close()}
})

test('a released card offers to start over; a refusal is explained; an old answer never shows',async()=>{
 const h=await mount([card({state:'released'}),card({approval:'old',state:'answered',decision:'deny',answeredBy:'mac'})],{reply:async()=>({error:'local_auth_failed'})});try{
  assert.match(document.querySelector('.space-approval-note')!.textContent!,/等了 15 分钟/)
  assert.deepEqual(h.buttons(),['允许并重做','不做了'])
  assert.equal(document.querySelector('.space-approval-folded'),null)
  await h.press('允许并重做')
  assert.match(document.querySelector('.space-approval-actions')!.textContent!,/没有通过触控 ID/)
 }finally{await h.close()}
})
