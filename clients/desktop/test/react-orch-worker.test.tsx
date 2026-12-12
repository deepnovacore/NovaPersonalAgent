import React from 'react'
import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,fireEvent,mountOrch,waitFor} from './react-fixtures/orch.tsx'
import {WorkerPage} from '../src/renderer/react/orchestration/worker-page.tsx'
import {ThreadTimeline} from '../src/renderer/react/orchestration/worker-thread.tsx'
import {setLanguage} from '../src/renderer/locale.mjs'

let current:any
afterEach(()=>{current?.dispose();current=null;cleanup()})
const button=(root:HTMLElement,label:string)=>[...root.querySelectorAll('button')].find(b=>b.textContent?.includes(label))!
const click=(el:Element)=>act(async()=>{fireEvent.click(el)})
const calls=(method:string)=>current.log.filter((l:any)=>l[0]===method)

async function open(id='w-approve',scenario:'active'|'error'='active'){
 current=mountOrch(<WorkerPage workerId={id} onBack={()=>{}}/>,scenario)
 const root=current.container as HTMLElement
 await waitFor(()=>assert.ok(root.querySelector('.orch-thread')),{timeout:15000})
 return root
}

test('the worker page shows the controller and a pending permission request',async()=>{
 const root=await open()
 assert.ok(root.querySelector('.orch-controller')!.textContent!.includes('NearSide'))
 await waitFor(()=>assert.ok(root.querySelector('.orch-perm[data-decision="pending"]')))
 assert.ok(root.textContent!.includes('有待处理的许可请求'))
})

test('worker backend permissions use a focusable info icon, not inline prose',async()=>{
 const root=await open()
 const info=root.querySelector<HTMLButtonElement>('button[aria-label="OpenCode 权限说明"]')!
 assert.ok(info?.querySelector('svg'))
 assert.equal(info.disabled,false)
 assert.equal(info.tabIndex,0)
 assert.doesNotMatch(root.textContent??'',/读取自动运行|写文件、命令和联网需审批/u)
 await act(async()=>{info.focus()})
 assert.equal(document.activeElement,info)
 await waitFor(()=>assert.match(document.querySelector('[role="tooltip"]')?.textContent??'',/OpenCode：读取自动运行/u))
})

test('allowing a permission sends the request id and decision',async()=>{
 const root=await open()
 await click(button(root,'允许一次'))
 await waitFor(()=>assert.equal(calls('orch.worker.permission').length,1))
  assert.deepEqual(calls('orch.worker.permission')[0][1],{worker_id:'w-approve',request_id:'perm-1',allow:true})
  await act(async()=>{await new Promise(resolve=>setTimeout(resolve,400))})
 await waitFor(()=>assert.ok(root.querySelector('.orch-perm[data-decision="allowed"]')))
})

test('a refused permission shows that the request expired',async()=>{
 current=mountOrch(<WorkerPage workerId="w-approve" onBack={()=>{}}/>,'active',{override:()=>({'orch.worker.permission':async()=>({accepted:false})})})
 const root=current.container as HTMLElement
 await waitFor(()=>assert.ok(root.querySelector('.orch-perm[data-decision="pending"]')),{timeout:6000})
 await click(button(root,'允许一次'))
 await waitFor(()=>assert.ok(root.textContent!.includes('审批请求已失效，请刷新后重试。')))
 assert.deepEqual(calls('orch.worker.permission')[0][1],{worker_id:'w-approve',request_id:'perm-1',allow:true})
})

test('sending a message takes over, then hand-back returns control to NearSide',async()=>{
 const root=await open()
 assert.equal(button(root,'交还 NearSide').disabled,true)
 const box=root.querySelector<HTMLTextAreaElement>('textarea')!
 await act(async()=>{fireEvent.change(box,{target:{value:'请先跑一遍 lint'}})})
 await click(button(root,'发送'))
 await waitFor(()=>assert.equal(calls('orch.worker.input').length,1))
 assert.equal(calls('orch.worker.input')[0][1].text,'请先跑一遍 lint')
  await waitFor(()=>assert.equal(root.querySelector<HTMLTextAreaElement>('textarea')?.value,''))
  await waitFor(()=>assert.ok(root.querySelector('.orch-controller')!.textContent!.includes('你')),{timeout:6000})
 await waitFor(()=>assert.equal(button(root,'交还 NearSide').disabled,false))
 await click(button(root,'交还 NearSide'))
  await waitFor(()=>assert.equal(calls('orch.worker.handback').length,1))
  await act(async()=>{await new Promise(resolve=>setTimeout(resolve,400))})
  await waitFor(()=>assert.ok(root.querySelector('.orch-controller')!.textContent!.includes('NearSide')),{timeout:6000})
})

test('cancel sends orch.worker.cancel and then locks the composer',async()=>{
 const root=await open()
 await click(button(root,'停止执行'))
 await waitFor(()=>assert.equal(calls('orch.worker.cancel').length,1))
 await waitFor(()=>assert.equal(root.querySelector<HTMLTextAreaElement>('textarea')!.disabled,true))
})

test('a finished worker cannot be messaged',async()=>{
 const root=await open('w-fail')
 assert.equal(root.querySelector<HTMLTextAreaElement>('textarea')!.disabled,true)
 assert.equal(button(root,'发送').disabled,true)
 const target=button(root,'发送').parentElement!
 await act(async()=>{target.focus()})
 await waitFor(()=>assert.match(document.querySelector('[role="tooltip"]')?.textContent??'',/本次执行已结束/u))
})

test('corrupt thread records are localized from their structured marker',async()=>{
 setLanguage('en')
 try{
  const root=await open('w-fail')
  assert.ok(root.textContent!.includes('Corrupt record skipped'))
  assert.ok(!root.textContent!.includes('记录损坏'))
  assert.ok(root.querySelector('.orch-msg[data-role="router"] time'))
 }finally{setLanguage('zh-CN')}
})

test('undelivered input keeps composer text and controller',async()=>{
  current=mountOrch(<WorkerPage workerId="w-approve" onBack={()=>{}}/>,'active',{override:()=>({'orch.worker.input':async()=>{throw Error('worker_input_not_delivered:unsupported')}})})
  const root=current.container as HTMLElement
  await waitFor(()=>assert.ok(root.querySelector('textarea')))
  const box=root.querySelector<HTMLTextAreaElement>('textarea')!
  await act(async()=>{fireEvent.change(box,{target:{value:'请保留'}})})
  await click(button(root,'发送'))
  await waitFor(()=>assert.match(root.querySelector('[role="alert"]')?.textContent??'',/未送达/u))
  assert.equal(box.value,'请保留')
  assert.match(root.querySelector('.orch-controller')!.textContent!,/NearSide/u)
  await act(async()=>{await new Promise(resolve=>setTimeout(resolve,1800))})
  assert.match(root.querySelector('[role="alert"]')?.textContent??'',/未送达/u)
  assert.equal(root.querySelector<HTMLTextAreaElement>('textarea')!.value,'请保留')
})

test('a missing worker shows an error with a way back instead of crashing',async()=>{
 current=mountOrch(<WorkerPage workerId="nope" onBack={()=>{}}/>)
 const root=current.container as HTMLElement
 await waitFor(()=>assert.ok(root.querySelector('[role="alert"]')))
 assert.ok(button(root,'返回智能体'))
})

test('controls are disabled while the backend is disconnected',async()=>{
 current=mountOrch(<WorkerPage workerId="w-approve" onBack={()=>{}}/>,'active',{connected:false})
 const root=current.container as HTMLElement
 await waitFor(()=>assert.ok(root.querySelector('.orch-thread')),{timeout:6000})
 assert.equal(button(root,'允许一次').disabled,true)
 assert.equal(button(root,'停止执行').disabled,true)
})

test('unknown worker offers manual release with workspace inspection warning',async()=>{
  current=mountOrch(<WorkerPage workerId="w-unknown" onBack={()=>{}}/>)
  const root=current.container as HTMLElement
  await waitFor(()=>assert.ok(button(root,'我已核对，释放')))
  assert.match(root.textContent!,/人工检查工作区改动/u)
  await click(button(root,'我已核对，释放'))
  await waitFor(()=>assert.deepEqual(calls('orch.worker.resolve')[0][1],{worker_id:'w-unknown',outcome:'release'}))
  await waitFor(()=>assert.ok(!button(root,'我已核对，释放')))
})

test('the fixture only releases a worker whose result is unknown',async()=>{
 const {createFixture}=await import('../src/renderer/react/orchestration/fixture.ts')
 const fx=createFixture('active')
 try{
  const input=await fx.command('orch.worker.input',{worker_id:'w-approve',text:'hi'})
  assert.equal(input.input_status,'accepted')
  await assert.rejects(()=>fx.command('orch.worker.resolve',{worker_id:'w-approve',outcome:'release'}),/worker_not_resolvable/u)
  const released=await fx.command('orch.worker.resolve',{worker_id:'w-unknown',outcome:'release'})
  assert.equal(released.state,'failed')
 }finally{fx.dispose()}
})

test('the timeline folds adjacent calls and joins streamed notes without moving the approval',()=>{
 const at=new Date().toISOString()
 current=mountOrch(<ThreadTimeline disabled={false} decide={()=>{}} items={[
  {kind:'message',role:'agent',text:'检查',at},
  {kind:'message',role:'agent',text:'仓库。',at},
  {kind:'tool',call_id:'read',title:'读取',status:'running',at},
  {kind:'tool',call_id:'search',title:'搜索',status:'failed',at},
  {kind:'permission',request_id:'permission',summary:'确认写入',decision:'pending',at},
  {kind:'tool',call_id:'read',title:'读取 README.md',status:'done',at},
  {kind:'message',role:'agent',text:'已找到。',at},
 ]}/>)
 const [note,tools,approval,reply]=[...current.container.querySelector('.orch-msg').parentElement.children]
 assert.match(note.textContent??'',/检查仓库。/u)
 assert.equal((tools as HTMLDetailsElement).open,false)
 assert.equal(tools.getAttribute('data-state'),'error')
 assert.equal(tools.querySelectorAll('li').length,2)
 assert.match(tools.textContent??'',/读取 README.md/u)
 assert.ok(approval.querySelector('button'))
 assert.match(reply.textContent??'',/已找到。/u)
})

