import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdir,mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {TaskService} from '../src/personal-agent/tasks.js'
import {OrchestrationService} from '../src/orchestration/service.js'
import {orchSnapshotSchema} from '../src/orchestration/contracts.js'
import {gitWorkspace} from './fixtures/git-workspace.js'
import type {WorkspaceBinding} from '../src/orchestration/store.js'
import {eventCard} from '../src/orchestration/sources.js'

test('service binds host-only paths and frozen snapshots validate',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-service-'))),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{tasks,changed:()=>{ /* test observer */ },coding:()=>undefined,feishu:()=>Promise.resolve({chats:[{id:'test-chat',name:'Test'}]}),feishuUser:{identity:async()=>({account:'test',self:'ou_self'}),page:async()=>({messages:[],next:null})}})
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  // A project a few levels down, as real ones are: its label then names only its last two folders, never the root.
  const project=join(directory,'code','projects','test');await mkdir(project,{recursive:true})
  gitWorkspace(project)
  const params={name:'Test',directory:project,repo_url:'https://github.com/acme/test',backend:'opencode'}
  await assert.rejects(service.command('orch.workspace.bind',params),/local_desktop_required/u)
  await assert.rejects(service.command('orch.worker.permission',{worker_id:'w',request_id:'forged',allow:true}),/local_desktop_required/u)
  assert.deepEqual(await service.command('orch.worker.permission',{worker_id:'w',request_id:'forged',allow:true},true),{accepted:false})
  await assert.rejects(service.command('orch.worker.permission',{worker_id:'w',request_id:'forged',allow:true,extra:true},true))
  await service.command('orch.workspace.bind',params,true)
  orchSnapshotSchema.parse(service.snapshot())
  assert.equal(service.snapshot().workspaces.length,1)
  assert.doesNotMatch(JSON.stringify(service.snapshot()),new RegExp(directory,'u'))
  const workspaceId=service.snapshot().workspaces[0]!.workspace_id
  await assert.rejects(service.command('orch.workspace.unbind',{workspace_id:workspaceId}),/local_desktop_required/u)
  assert.equal(service.snapshot().workspaces.length,1)
  await service.command('orch.workspace.bind',{workspace_id:workspaceId,backend:'codex'},true)
  assert.equal(service.snapshot().workspaces[0]!.backend,'codex')
  const binding=service.store.get<WorkspaceBinding>('workspace',workspaceId)!
  service.store.bind({...binding,busy_worker_id:'busy'})
  await assert.rejects(service.command('orch.workspace.bind',{workspace_id:workspaceId,backend:'opencode'},true),/project_busy/u)
  await assert.rejects(service.command('orch.workspace.unbind',{workspace_id:workspaceId},true),/project_busy/u)
  service.store.bind({...binding,busy_worker_id:null})
    await service.command('orch.workspace.unbind',{workspace_id:workspaceId},true)
  assert.equal(service.snapshot().github.bound_repos.length,0)
  await assert.rejects(service.command('orch.workspace.bind',{...params,directory:'relative'},true))
  await assert.rejects(service.command('orch.workspace.bind',{name:'x',directory:project,backend:'opencode'},true),/repo_url/u)
  await assert.rejects(service.command('orch.workspace.bind',{...params,repo_url:'acme/other'},true),/workspace_remote_mismatch/u)
  await service.command('orch.feishu.configure',{chat_ids:['test-chat']})
  assert.equal(service.snapshot().feishu.chats[0]!.selected,true)
  await assert.rejects(service.command('orch.feishu.configure',{chat_ids:['unknown-chat']}),/feishu_chat_unknown/u)
  await assert.rejects(service.command('orch.policy.set',{source:'github',mode:'auto',daily_budget:1,allowed_actions:['analyze']}))
  await service.command('orch.policy.set',{source:'github',mode:'auto',daily_budget:1,allowed_actions:['analyze']},true)
  assert.equal(service.snapshot().policies.find(policy=>policy.source==='github')?.mode,'auto')
})

test('github repo list uses the shape the desktop expects and marks bound repos',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-repos-'))),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{tasks,changed:()=>{ /* test observer */ },coding:()=>undefined,feishu:()=>Promise.resolve({chats:[]})})
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  gitWorkspace(directory,'acme/bound')
  await service.command('orch.workspace.bind',{name:'b',directory,repo_url:'https://github.com/acme/bound',backend:'opencode'},true)
  ;(service as unknown as {github:{repos:()=>Promise<unknown[]>}}).github.repos=()=>Promise.resolve([
    {full_name:'acme/bound',description:null,private:true,updated_at:'2026-11-06T00:00:00Z',default_branch:'main'},
    {full_name:'acme/free',description:'d',private:false,updated_at:null,default_branch:null},{id:3}])
  const {repos}=await service.command('orch.github.repos',{}) as {repos:{full_name:string;bound_workspace_id:string|null;description:string}[]}
  assert.deepEqual(repos.map(repo=>repo.full_name),['acme/bound','acme/free'])
  assert.equal(typeof repos[0]!.bound_workspace_id,'string')
  assert.equal(repos[1]!.bound_workspace_id,null)
  assert.equal(repos[0]!.description,'')
})

test('cross-repo rebind detaches old cards and execution rechecks source identity',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-rebind-'))),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{tasks,changed:()=>{ /* test observer */ },coding:()=>undefined,feishu:()=>Promise.resolve({})})
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  const first=await mkdtemp(join(directory,'first-')),second=await mkdtemp(join(directory,'second-'))
  gitWorkspace(first,'acme/first');gitWorkspace(second,'acme/second')
  await service.binder.save({directory:first,repo_url:'acme/first',backend:'opencode'})
  const workspace=service.snapshot().workspaces[0]!
  const card=eventCard('github','https://github.com/acme/first/issues/1','1','1','Review','Updated',workspace.workspace_id)
  service.store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},card)
  await service.binder.save({workspace_id:workspace.workspace_id,backend:'codex'})
  assert.equal(service.store.requireCard(card.id,card.source.revision).source.workspace_id,workspace.workspace_id)
  await service.binder.save({workspace_id:workspace.workspace_id,directory:second,repo_url:'acme/second'})
  const detached=service.store.requireCard(card.id,card.source.revision)
  assert.equal(detached.source.workspace_id,null);assert.ok(!detached.source.actions.includes('run'))
  await assert.rejects(service.workers.run(card.id,card.source.revision),/workspace_required/u)
  detached.source.workspace_id=service.snapshot().workspaces[0]!.workspace_id
  service.store.transaction(()=>service.store.put('card',card.id,detached))
  await assert.rejects(service.workers.run(card.id,card.source.revision),/workspace_remote_mismatch/u)
  assert.equal(tasks.list().length,0)
})

test('backend choices carry the label the bind dialog renders',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-backends-'))),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{tasks,changed:()=>{ /* test observer */ },coding:()=>undefined,feishu:()=>Promise.resolve({chats:[]})})
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  const {backends}=await service.command('orch.workspace.backends',{}) as {backends:{id:string;label:string;installed:boolean}[]}
  assert.deepEqual(backends.map(({id,label})=>[id,label]),[['opencode','OpenCode'],['codex','Codex ACP']])
})

test('feishu chat choices use the NearSide connector and preserve the chat type',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-chats-'))),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  const choices=[{chat_id:'oc_1',chat_mode:'group',name:'G'},{chat_id:'oc_2',chat_mode:'p2p',name:'P'},{chat_id:'oc_3',chat_mode:'topic',name:'T'},{chat_id:'oc_4',name:'U'}]
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{tasks,changed:()=>{},coding:()=>undefined,feishu:()=>Promise.resolve({chats:choices})})
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  const result=await service.command('orch.feishu.chats',{}) as {chats:{chat_id:string;kind:string}[]}
  assert.deepEqual(result.chats.map(chat=>[chat.chat_id,chat.kind]),[['oc_1','group'],['oc_2','p2p'],['oc_3','group'],['oc_4','unknown']])
})

test('configured Feishu error state starts the user reader once at startup',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-feishu-recover-'))),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  let reads=0
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{
    tasks,changed:()=>{},coding:()=>undefined,feishu:()=>Promise.resolve({}),
    feishuUser:{identity:async()=>{reads++;return {account:'test',self:'ou_self'}},page:async()=>({messages:[],next:null})},
  })
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  service.store.put('config','feishu',{state:'error',chats:[{chat_id:'oc_test',name:'Test',kind:'group',last_active:null,selected:true}],last_event_at:null,error:'disconnected'})
  service.start();service.start()
  await service.command('orch.feishu.resume',{})
  assert.equal(reads,1)
})

test('source status avoids snapshots and change notifications trail bursts by 100ms',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-notify-'))),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open();let changes=0
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{tasks,changed:()=>{changes++},coding:()=>undefined,feishu:()=>Promise.resolve({})})
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  t.mock.method(service.store,'snapshot',()=>{throw Error('snapshot_not_needed')})
  assert.equal(service.github.status().state,'disconnected');assert.equal(service.feishu.status().state,'needs_setup')
  service.store.transaction(()=>{
    service.store.put('config','github',{...service.github.status(),bound_repos:['acme/test']})
    service.store.put('config','feishu',{...service.feishu.status(),chats:[{chat_id:'test',name:'Test',kind:'group',selected:true,last_active:null}]})
  })
  service.github.status().bound_repos.length=0
  service.feishu.status().chats[0]!.name='Changed'
  assert.deepEqual(service.github.status().bound_repos,['acme/test'])
  assert.equal(service.feishu.status().chats[0]!.name,'Test')
  t.mock.timers.enable({apis:['setTimeout']})
  for(let i=0;i<100;i++)service.workers.changed()
  t.mock.timers.tick(99);assert.equal(changes,0)
  t.mock.timers.tick(1);assert.equal(changes,1)
  service.workers.changed();t.mock.timers.tick(100);assert.equal(changes,2)
  service.workers.changed();await service.close();t.mock.timers.tick(100);assert.equal(changes,2)
})

test('workspace bindings allow multiple followed chats, but require unbinding before a transfer',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-chat-bind-'))),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  const chats=['group-a','group-b'].map(id=>({id,name:id,kind:'group'}))
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{tasks,changed:()=>{},coding:()=>undefined,
    feishu:async()=>({chats}),feishuUser:{identity:async()=>({account:'test',self:'ou_self'}),page:async()=>({messages:[],next:null})}})
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  await service.command('orch.feishu.configure',{chat_ids:['group-a','group-b']})
  const first=await mkdtemp(join(directory,'first-')),second=await mkdtemp(join(directory,'second-'))
  gitWorkspace(first,'acme/first');gitWorkspace(second,'acme/second')
  await service.binder.save({directory:first,repo_url:'acme/first',backend:'opencode',feishu_chat_ids:['group-a','group-b']})
  const other={directory:second,repo_url:'acme/second',backend:'opencode',feishu_chat_ids:['group-a']}
  await assert.rejects(service.binder.save(other),/workspace_chat_already_bound/u)
  const workspace=service.snapshot().workspaces[0]!
  assert.deepEqual(workspace.feishu_chat_ids,['group-a','group-b'])
  await service.binder.save({workspace_id:workspace.workspace_id,feishu_chat_ids:['group-b']})
  await service.binder.save(other)
  const card=eventCard('feishu','feishu://message/om_test','test','test','Review','Updated',workspace.workspace_id,new Date().toISOString(),{id:'group-a',name:'Group A'})
  assert.equal(service.store.workspaceForCard(card)?.repo?.name,'second')
})
