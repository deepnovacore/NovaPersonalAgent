import React from 'react'
import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,mountOrch,waitFor} from './react-fixtures/orch.tsx'
import {WorkspaceForm} from '../src/renderer/react/orchestration/workspace-form.tsx'
import {WorkerPage} from '../src/renderer/react/orchestration/worker-page.tsx'

let current:any
afterEach(()=>{current?.dispose();current=null;cleanup()})

test('Workspace form backend choices have separate focusable permission icons, even when not installed',async()=>{
 current=mountOrch(<WorkspaceForm onClose={()=>{}}/>,'active',{override:()=>({'orch.workspace.backends':async()=>({backends:[{id:'opencode',label:'OpenCode',installed:true},{id:'codex',label:'Codex',installed:false}]})})})
 const root=current.container as HTMLElement
 await waitFor(()=>assert.equal(root.querySelectorAll('.orch-backend-info').length,2))
 assert.doesNotMatch(root.textContent??'',/只读命令在系统沙箱内自动运行|读取自动运行/u)
 const info=root.querySelector<HTMLButtonElement>('button[aria-label="Codex 权限说明"]')!
 assert.equal(info.closest('[role="radio"]'),null)
 assert.equal(info.disabled,false)
 assert.equal(info.tabIndex,0)
 assert.ok(info.querySelector('svg'))
 await act(async()=>{info.focus()})
 assert.equal(document.activeElement,info)
 await waitFor(()=>assert.match(document.querySelector('[role="tooltip"]')?.textContent??'',/Codex：只读命令在系统沙箱内自动运行/u))
})

test('Codex worker header uses the sandbox permission tooltip',async()=>{
 current=mountOrch(<WorkerPage workerId="w-approve" onBack={()=>{}}/>,'active',{override:fx=>({'orch.worker.get':async(p:any)=>{const result=await fx.command('orch.worker.get',p);return {...result,worker:{...result.worker,backend:'codex'}}}})})
 const root=current.container as HTMLElement
 await waitFor(()=>assert.ok(root.querySelector('button[aria-label="Codex 权限说明"]')))
 assert.doesNotMatch(root.textContent??'',/只读命令在系统沙箱内自动运行/u)
 const info=root.querySelector<HTMLButtonElement>('.orch-backend-info')!
 await act(async()=>{info.focus()})
 assert.equal(document.activeElement,info)
 await waitFor(()=>assert.match(document.querySelector('[role="tooltip"]')?.textContent??'',/写文件、联网和越出沙箱需审批/u))
})
