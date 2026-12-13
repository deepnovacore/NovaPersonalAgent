import test from 'node:test'
import assert from 'node:assert/strict'
import React,{act} from 'react'
import {JSDOM} from 'jsdom'
import {SpaceTaskCards} from '../src/renderer/react/chat/space-tasks.tsx'

// 15 §P4, board A ①: the desktop's delegated-task cards.

async function mount(cards:any[],selectedId='chat:main',progress:(input:any)=>any=()=>({ok:true})){
 const dom=new JSDOM('<!doctype html><html><body><div id="root"></div></body></html>',{url:'http://localhost',pretendToBeVisual:true})
 Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,Element:dom.window.Element,Node:dom.window.Node,Event:dom.window.Event,IS_REACT_ACT_ENVIRONMENT:true})
 const {createRoot}=await import('react-dom/client')
 const sent:any[]=[],c:any={connected:true,selectedId,snapshot:{space_tasks:cards}}
 const api={space:{task:async(input:any)=>{sent.push(input);return input.action==='progress'?progress(input):{ok:true}}}}
 const root=createRoot(document.getElementById('root')!),render=()=>root.render(<SpaceTaskCards c={c} api={api} run={(f:any)=>Promise.resolve().then(f)}/>)
 await act(async()=>{render()})
 const buttons=()=>[...document.querySelectorAll('button')].map(b=>b.textContent)
 const press=async(text:string)=>{const b=[...document.querySelectorAll('button')].find(n=>n.textContent===text) as HTMLButtonElement;assert.ok(b,`no button ${text}: ${buttons()}`);await act(async()=>{b.click()});await act(async()=>{})}
 const text=()=>document.querySelector('.space-tasks')?.textContent??''
 return {sent,buttons,press,text,update:async(next:any[])=>{c.snapshot={space_tasks:next};await act(async()=>{render()})},connect:async(v:boolean)=>{c.connected=v;await act(async()=>{render()});await act(async()=>{})},close:async()=>{await act(async()=>root.unmount());dom.window.close()}}
}

const card=(over:any={})=>({task:'t1',by:'phone',executor:'mac',executor_name:'MacBook Pro',title:'升级 nova-site 依赖',conversation:'chat:main',state:'running',created:new Date(Date.now()-3*3600000).toISOString(),expires:'2026-12-05T08:00:00.000Z',since:new Date(Date.now()-3*60000).toISOString(),cancelRequested:false,mine:true,others:[{device:'pad',name:'iPad'}],...over})

test('running: where and how long; the creator may move it or cancel it',async()=>{
 const h=await mount([card()]);try{
  assert.match(h.text(),/升级 nova-site 依赖在 MacBook Pro 上做 · 3 分钟/)
  assert.deepEqual(h.buttons(),['查看进展','换一台','取消'])
  await h.press('换一台')
  assert.deepEqual(h.sent,[{task:'t1',action:'reassign',device:'pad'}])
  // On a device that did not hand it over: status and progress only.
  await h.update([card({mine:false})])
  assert.deepEqual(h.buttons(),['查看进展'])
  await h.update([card({cancelRequested:true})])
  assert.match(h.text(),/正在停下…/)
 }finally{await h.close()}
})

test('waiting, the long-wait question, unknown and expired; finished tasks and other conversations show no card',async()=>{
 const h=await mount([card({state:'waiting',since:undefined})]);try{
  assert.match(h.text(),/等 MacBook Pro 上线上线后自动开始 · 24 小时内有效/)
  await h.press('取消')
  assert.deepEqual(h.sent.at(-1),{task:'t1',action:'cancel'})
  await h.update([card({state:'confirm',mine:false})])
  assert.match(h.text(),/MacBook Pro 上线了这个任务排了 3 小时，还要做吗？/)
  await h.press('开始')
  assert.deepEqual(h.sent.at(-1),{task:'t1',action:'confirm',start:true})
  await h.update([card({state:'unknown'})])
  assert.match(h.text(),/结果未知MacBook Pro 中途断开/)
  await h.press('重新做')
  assert.deepEqual(h.sent.at(-1),{task:'t1',action:'redo'})
  assert.deepEqual(h.buttons(),['查看进展','重新做','×'])
  await h.update([card({state:'expired'})])
  assert.match(h.text(),/已过期MacBook Pro 24 小时内没有上线/)
  assert.deepEqual(h.buttons(),['重新交代','×'])
  await h.press('×')
  assert.equal(document.querySelector('.space-tasks'),null)
  await h.update([card({task:'t2',state:'done'}),card({task:'t3',conversation:'other'})])
  assert.equal(document.querySelector('.space-tasks'),null)
 }finally{await h.close()}
})

test('查看进展 asks the executor when opened, again while open, and stops when closed',async()=>{
 const steps=[{text:'读取文件：package.json',at:'2026-12-04T03:01:00.000Z'},{text:'运行命令：npm install',at:'2026-12-04T03:02:00.000Z',narration:'依赖缺了，装一下。'}]
 let answer:any={ok:true,steps}
 const h=await mount([card()],'chat:main',()=>answer);try{
  assert.deepEqual(h.buttons(),['查看进展','换一台','取消'],'offered whenever it runs: the card holds no steps to decide by')
  assert.equal(h.sent.length,0,'nothing is asked while closed')
  await h.press('查看进展')
  assert.deepEqual(h.sent,[{task:'t1',action:'progress'}])
  assert.match(h.text(),/读取文件：package\.json.*运行命令：npm install.*来自 MacBook Pro · 刚刚/)
  assert.equal(document.querySelectorAll('.space-task-steps li').length,2)
  // What the model said before a step reads above it (board task-narration-1213 ②).
  assert.deepEqual([...document.querySelectorAll('.space-task-said')].map(e=>e.textContent),['依赖缺了，装一下。'])
  await h.press('收起进展')
  assert.equal(document.querySelector('.space-task-progress'),null)
  // Unreachable: said plainly, no retry button.
  answer={error:'unreachable'}
  await h.press('查看进展')
  assert.match(h.text(),/MacBook Pro 暂时连不上，看不到进展。.*MacBook Pro 上线后自动刷新/)
  assert.deepEqual(h.buttons(),['收起进展','换一台','取消'])
  await h.update([card({state:'unknown'})])
  assert.match(h.text(),/MacBook Pro 上线后可以在这里看它做到了哪一步。/)
  assert.deepEqual(h.buttons(),['收起进展','重新做','×'])
  // Finished: no progress at all.
  await h.update([card({state:'expired'})])
  assert.equal(document.querySelector('.space-task-progress'),null)
 }finally{await h.close()}
})

test('查看进展 on an executor too old to answer says so, with the steps it still wrote to the log',async()=>{
 let answer:any={error:'unsupported',steps:[]}
 const h=await mount([card()],'chat:main',()=>answer);try{
  await h.press('查看进展')
  assert.match(h.text(),/MacBook Pro 的版本较旧，看不到实时进展。/)
  assert.doesNotMatch(h.text(),/暂时连不上|刚刚/)
  assert.equal(document.querySelector('.space-task-steps'),null)
  await h.press('收起进展')
  answer={error:'unsupported',steps:[{text:'运行命令：npm install'}]}
  await h.press('查看进展')
  assert.match(h.text(),/运行命令：npm install.*MacBook Pro 早先报告的步骤/)
  await h.update([card({state:'unknown'})])
  assert.match(h.text(),/MacBook Pro 的版本较旧，看不到它做到了哪一步。/)
 }finally{await h.close()}
})

test('cut off from the runtime, 查看进展 says so at once, stops asking, and dates the steps it kept',async(t)=>{
 t.mock.timers.enable({apis:['setInterval']})
 const steps=[{text:'读取文件：package.json',at:'2026-12-04T03:01:00.000Z'}]
 const h=await mount([card()],'chat:main',()=>({ok:true,steps}));try{
  await h.connect(false)
  await h.press('查看进展')
  assert.match(h.text(),/和本机服务断开了，暂时看不到进展。/)
  assert.doesNotMatch(h.text(),/正在问/)
  assert.equal(h.sent.length,0,'nobody to ask')
  t.mock.timers.tick(60_000)
  assert.equal(h.sent.length,0,'no polling while disconnected')
  await h.connect(true)
  assert.equal(h.sent.length,1,'asked as soon as it is back')
  assert.match(h.text(),/读取文件：package\.json.*来自 MacBook Pro · 刚刚/)
  await h.connect(false)
  assert.match(h.text(),/和本机服务断开了.*读取文件：package\.json.*来自 MacBook Pro · \d\d:\d\d 更新/)
  assert.doesNotMatch(h.text(),/刚刚/)
  t.mock.timers.tick(60_000)
  assert.equal(h.sent.length,1,'polling stopped')
 }finally{await h.close()}
})
