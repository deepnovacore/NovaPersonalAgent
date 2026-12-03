import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,realpath,stat,rm} from 'node:fs/promises'
import {join} from 'node:path'
import {tmpdir} from 'node:os'
import {TaskService} from '../src/personal-agent/tasks.js'
import {OrchestrationStore} from '../src/orchestration/store.js'
import {WorkerManager,type WorkerLaunch} from '../src/orchestration/workers.js'
import {eventCard} from '../src/orchestration/sources.js'
import type {CodexAppServerTransport} from '../src/executors/codex/app-server-transport.js'

test('full thread cannot turn a completed worker into unknown or lose its durable report',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-complete-'))),info=await stat(directory)
  const store=new OrchestrationStore(join(directory,'orch.sqlite')),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  store.bind({workspace_id:'w',name:'Test',repo:null,directory_label:'test',backend:'opencode',default_branch:null,busy_worker_id:null,canonical_path:directory,identity:{dev:info.dev,ino:info.ino}})
  const card=eventCard('agent','test','test','1','Review','Text','w')
  store.admit({provider:'agent',account:'test',event_id:'1',payload:'{}'},card)
  let launch!:WorkerLaunch,closed=false
  const transport:CodexAppServerTransport={preflight:()=>Promise.resolve({protocol:'acp',version:'1',backend:'opencode',connected:true}),prewarm:()=>Promise.resolve(null),steer:()=>Promise.resolve({code:'unsupported',written:false}),close:()=>{closed=true;return Promise.resolve()},run:()=>{
    store.db.prepare("WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<10000) INSERT INTO thread(worker_id,json,at) SELECT ?,?,? FROM n").run(launch.worker.worker_id,JSON.stringify({kind:'message',role:'agent',text:'old',at:new Date().toISOString()}),new Date().toISOString())
    launch.message('buffered output')
    return Promise.resolve({classification:'completed',code:'completed',turnStartWritten:true,completion:{status:'completed',final_text:'Completed',internal_activity:0}})
  }}
  const manager=new WorkerManager(store,tasks,()=>{ /* test observer */ },input=>{launch=input;return transport})
  t.after(async()=>{await manager.close();store.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  const worker=await manager.run(card.id,card.source.revision)
  for(let i=0;i<100&&['queued','working'].includes(manager.get(worker.worker_id).state);i++)await new Promise(resolve=>setTimeout(resolve,5))
  assert.equal(manager.get(worker.worker_id).state,'ready');assert.equal(closed,true)
  assert.equal(manager.get(worker.worker_id).last_report?.summary,'Completed')
  assert.equal(store.snapshot().workspaces[0]!.busy_worker_id,null)
  assert.equal(tasks.get(worker.task_id!).phase,'completed')
  assert.ok(tasks.events(worker.task_id!,0).items.some(event=>event.sender==='nova'))
})

test('a revision arriving during Task report persistence is released with the final worker state',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-revision-race-'))),info=await stat(directory)
  const store=new OrchestrationStore(join(directory,'orch.sqlite')),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  store.bind({workspace_id:'w',name:'Test',repo:null,directory_label:'test',backend:'opencode',default_branch:null,busy_worker_id:null,canonical_path:directory,identity:{dev:info.dev,ino:info.ino}})
  const card=eventCard('agent','test','test','1','Review','Text','w')
  store.admit({provider:'agent',account:'test',event_id:'1',payload:'{}'},card)
  let release!:()=>void,started!:()=>void
  const gate=new Promise<void>(resolve=>{release=resolve}),pending=new Promise<void>(resolve=>{started=resolve}),append=tasks.appendEvent.bind(tasks)
  tasks.appendEvent=async(...args)=>{started();await gate;return append(...args)}
  const transport:CodexAppServerTransport={preflight:()=>Promise.resolve({protocol:'acp',version:'1',backend:'opencode',connected:true}),prewarm:()=>Promise.resolve(null),steer:()=>Promise.resolve({code:'unsupported',written:false}),close:()=>Promise.resolve(),run:()=>Promise.resolve({classification:'completed',code:'completed',turnStartWritten:true,completion:null})}
  const manager=new WorkerManager(store,tasks,()=>{ /* test observer */ },()=>transport)
  t.after(async()=>{release();await manager.close();store.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  const worker=await manager.run(card.id,card.source.revision);await pending
  assert.equal(manager.get(worker.worker_id).state,'working')
  assert.equal(store.requireCard(card.id,card.source.revision).source.disposition,'running')
  const revision='new-revision'
  store.admit({provider:'agent',account:'test',event_id:'2',payload:'{}'},{...card,source:{...card.source,revision}})
  await assert.rejects(manager.run(card.id,revision),/card_revision_conflict/u)
  release()
  for(let i=0;i<100&&manager.get(worker.worker_id).state==='working';i++)await new Promise(resolve=>setTimeout(resolve,5))
  assert.equal(manager.get(worker.worker_id).state,'ready')
  assert.equal(store.requireCard(card.id,revision).worker_id,null)
  assert.equal(store.requireCard(card.id,revision).source.disposition,'suggest')
  const retry=await manager.run(card.id,revision)
  assert.notEqual(retry.worker_id,worker.worker_id)
})
