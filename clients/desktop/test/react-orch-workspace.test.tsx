import React from 'react'
import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,fireEvent,mountOrch,waitFor} from './react-fixtures/orch.tsx'
import {WorkspacesPage} from '../src/renderer/react/orchestration/workspaces-page.tsx'

let current:any
afterEach(()=>{current?.dispose();cleanup()})
const click=(element:Element)=>act(async()=>{fireEvent.click(element)})
const button=(root:Element,label:string)=>[...root.querySelectorAll('button')].find(b=>b.textContent?.includes(label))!
const type=(element:Element,value:string)=>act(async()=>{fireEvent.change(element,{target:{value}})})
const api=(path:string|null)=>({personal:{chooseWorkspaceDirectory:async()=>path}})
const mount=(dir:string|null='/Users/me/code/new-repo',override?:any)=>{current=mountOrch(<WorkspacesPage/>,'active',{api:api(dir),override});return current.container as HTMLElement}
const openNew=async(root:HTMLElement)=>{await click(button(root,'新建工作区'));await waitFor(()=>assert.ok(root.querySelector('form')))}

test('cards show repo, directory, agent and status; busy links to the agent and incomplete is flagged',async()=>{
 const root=mount()
 await waitFor(()=>assert.ok(root.querySelectorAll('.orch-ws-card').length>=3))
 const busy=root.querySelector('[data-state="busy"]')!,incomplete=root.querySelector('[data-state="incomplete"]')!
 assert.match(busy.textContent!,/example-org\/nova-desktop/u);assert.match(busy.textContent!,/~\/code\/nova-desktop/u);assert.match(busy.textContent!,/OpenCode/u)
 assert.equal(busy.querySelector('a')!.getAttribute('href')?.startsWith('https://'),true)
 await click(button(busy as HTMLElement,'智能体运行中'))
 assert.ok(current.log.some(([m]:any)=>m==='open'))
 assert.match(incomplete.textContent!,/配置不完整/u)
})

test('save stays disabled until repo, directory and agent are all valid',async()=>{
 const root=mount();await openNew(root)
 const save=()=>button(root,'保存') as HTMLButtonElement
 assert.equal(save().disabled,true);assert.match(root.textContent!,/还需要填写/u)
 await type(root.querySelector('#ws-repo')!,'not a repo');assert.ok(root.querySelector('[role="alert"]'))
 await type(root.querySelector('#ws-repo')!,'https://github.com/example-org/new-repo')
 assert.equal(save().disabled,true)
 await click(button(root,'选择目录'))
 await waitFor(()=>assert.match(root.textContent!,/目录与仓库匹配/u))
 assert.equal(save().disabled,false)
 await click(save())
 await waitFor(()=>assert.ok(current.log.some(([m,p]:any)=>m==='orch.workspace.bind'&&p.directory==='/Users/me/code/new-repo'&&p.repo_url==='https://github.com/example-org/new-repo'&&p.backend==='opencode')))
})

test('a directory whose origin does not match shows an error and blocks saving',async()=>{
 const root=mount('/Users/me/code/mismatch');await openNew(root)
 await type(root.querySelector('#ws-repo')!,'example-org/new-repo')
 await click(button(root,'选择目录'))
 await waitFor(()=>assert.match(root.querySelector('[role="alert"]')!.textContent!,/origin 与仓库不一致/u))
 assert.equal((button(root,'保存') as HTMLButtonElement).disabled,true)
})

test('the fixture validates the directory name against the repository like a real origin check',async()=>{
 const fx=(await import('../src/renderer/react/orchestration/fixture.ts')).createFixture('active')
 try{
  const ok=await fx.command('orch.workspace.validate',{directory:'/Users/me/code/new-repo',repo_url:'https://github.com/example-org/new-repo'})
  assert.equal(ok.directory_label,'~/new-repo')
  await assert.rejects(()=>fx.command('orch.workspace.validate',{directory:'/Users/me/code/other-repo',repo_url:'https://github.com/example-org/new-repo'}),/workspace_remote_mismatch/u)
 }finally{fx.dispose()}
})

test('uninstalled agents are disabled and explained',async()=>{
 const root=mount(undefined,()=>({'orch.workspace.backends':async()=>({backends:[{id:'opencode',label:'OpenCode',installed:true},{id:'codex',label:'Codex',installed:false}]})}))
 await openNew(root)
 await waitFor(()=>assert.equal(root.querySelectorAll('[role="radio"]').length,2))
 const codex=[...root.querySelectorAll<HTMLButtonElement>('[role="radio"]')].find(b=>b.textContent!.includes('Codex'))!
 assert.equal(codex.disabled,true);assert.match(codex.textContent!,/未安装/u)
})

test('editing a busy workspace is blocked with an explanation; delete is disabled',async()=>{
 const root=mount()
 await waitFor(()=>assert.ok(root.querySelector('[data-state="busy"]')))
 await click(root.querySelector('[data-state="busy"] .orch-ws-edit')!)
 await waitFor(()=>assert.ok(root.querySelector('form')))
 assert.match(root.querySelector('form')!.textContent!,/正在这个工作区运行/u)
 assert.equal((button(root,'保存') as HTMLButtonElement).disabled,true)
 assert.equal((button(root,'解除绑定') as HTMLButtonElement).disabled,true)
})

test('incomplete cards open the form to complete; idle workspaces can be unbound; cancel asks before discarding',async()=>{
 const root=mount()
 await waitFor(()=>assert.ok(root.querySelector('[data-state="incomplete"]')))
 await click(button(root.querySelector('[data-state="incomplete"]') as HTMLElement,'配置不完整'))
 await waitFor(()=>assert.ok(root.querySelector('form')))
 await type(root.querySelector('#ws-repo')!,'example-org/notes')
 await click(button(root,'取消'));assert.ok(root.querySelector('form'))
 await click(button(root,'放弃修改'));assert.equal(root.querySelector('form'),null)
 await click(root.querySelector('[data-state="idle"] .orch-ws-edit')!)
 await waitFor(()=>assert.ok(root.querySelector('form')))
 await click(button(root,'解除绑定'))
 await waitFor(()=>assert.ok(current.log.some(([m]:any)=>m==='orch.workspace.unbind')))
})

test('workspace cards carry a pending-event badge; the detail view lists that repository\'s cards and acts on them',async()=>{
 const root=mount()
 await waitFor(()=>assert.ok(root.querySelectorAll('.orch-ws-card').length>=3))
 const desktop=[...root.querySelectorAll('.orch-ws-card')].find(c=>c.textContent!.includes('nova-desktop'))!
 const badge=desktop.querySelector('.orch-ws-badge')!;assert.ok(Number(badge.textContent)>0)
 assert.equal(root.querySelector('.orch-feed'),null)
 await click(desktop.querySelector('.orch-ws-pending')!)
 await waitFor(()=>assert.ok(root.querySelector('.orch-ws-detail .orch-card')))
 const titles=[...root.querySelectorAll('.orch-card-title')].map(e=>e.textContent!)
 assert.ok(titles.every(title=>!title.includes('文档中的安装步骤')),'cards of other repositories stay out')
 assert.ok(titles.some(title=>title.includes('PR #229')))
 assert.equal(root.querySelectorAll('.orch-card[data-disposition="running"]').length,1)
 const card=[...root.querySelectorAll('.orch-card')].find(c=>c.textContent!.includes('PR #229'))!
 await click(button(card as HTMLElement,'给我行动步骤'))
 assert.ok(current.log.some(([m,p]:any)=>m==='orch.card.act'&&p.action==='steps'))
 await click(button(root,'返回工作区'))
 await waitFor(()=>assert.ok(root.querySelector('.orch-ws-grid')))
})
