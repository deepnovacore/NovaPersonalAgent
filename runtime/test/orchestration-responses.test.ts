import {gitWorkspace} from './fixtures/git-workspace.js'
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {TaskService} from '../src/personal-agent/tasks.js'
import {OrchestrationService} from '../src/orchestration/service.js'
import {ORCHESTRATION_METHODS} from '../src/orchestration/methods.js'
import {parseOrchResponse} from '../src/orchestration/responses.js'
import {eventCard} from '../src/orchestration/sources.js'
import type {WorkerView} from '../src/orchestration/contracts.js'
import type {CodexAppServerTransport} from '../src/executors/codex/app-server-transport.js'
import type {WorkerLaunch} from '../src/orchestration/workers.js'

test('every desktop orch command returns the shared response contract through real service dispatch',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-response-'))),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{tasks,changed:()=>{ /* test observer */ },coding:()=>undefined,feishu:()=>Promise.resolve({chats:[{id:'chat',name:'Test'}]}),feishuUser:{identity:async()=>({account:'test',self:'ou_self'}),page:async()=>({messages:[],next:null})}})
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  t.mock.method(service.github,'token',()=>Promise.resolve('test'))
  t.mock.method(service.github,'request',(url:unknown)=>Promise.resolve(new Response(JSON.stringify(String(url).endsWith('/user')?{login:'test'}:String(url).includes('/user/repos')?[{full_name:'acme/repo'}]:[]))))
  t.mock.method(service.feishu,'start',()=>{ /* no CLI consumer in this dispatch test */ })
  let stop!:()=>void
  const gate=new Promise<void>(resolve=>{stop=resolve})
  const transport:CodexAppServerTransport={preflight:()=>Promise.resolve({protocol:'acp',version:'1',backend:'opencode',connected:true}),prewarm:()=>Promise.resolve(null),steer:()=>Promise.resolve({code:'accepted',written:true}),close:()=>{stop();return Promise.resolve()},run:async()=>{await gate;return {classification:'completed',code:'completed',turnStartWritten:true,completion:null}}}
  t.mock.method(service.workers,'transportFactory',({worker,ownScope}:WorkerLaunch)=>{ownScope(worker.worker_id);return transport})
  const seen=new Set<string>()
  const command=async(method:string,params:unknown={})=>{const value=await service.command(method,params,true);parseOrchResponse(method,value);seen.add(method);return value}
  for(const method of ['orch.workspace.list','orch.workspace.backends','orch.github.status','orch.github.connect','orch.github.repos','orch.feishu.status','orch.feishu.chats'])await command(method)
  gitWorkspace(directory,'acme/repo')
  execFileSync('git',['-C',directory,'-c','user.name=NearSide Test','-c','user.email=fixture@example.com','commit','--allow-empty','-qm','fixture'])
  await command('orch.workspace.validate',{directory,repo_url:'acme/repo'})
  await command('orch.workspace.bind',{name:'Test',directory,repo_url:'acme/repo',backend:'opencode'})
  const workspace=service.snapshot().workspaces[0]!
  await command('orch.github.bind_repo',{repo:'acme/repo',workspace_id:workspace.workspace_id})
  await command('orch.github.poll_now')
  await command('orch.feishu.configure',{chat_ids:['chat']});await command('orch.feishu.resume');await command('orch.feishu.pause')
  await command('orch.policy.set',{source:'github',mode:'suggest',daily_budget:5,allowed_actions:['analyze']})
  const card=eventCard('github','https://github.com/acme/repo/issues/1','1','1','Review','Text',workspace.workspace_id)
  service.store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},card)
  await command('orch.card.act',{card_id:card.id,revision:card.source.revision,action:'steps'})
  const worker=await command('orch.card.act',{card_id:card.id,revision:card.source.revision,action:'run'}) as WorkerView
  for(let i=0;i<100&&service.workers.get(worker.worker_id).state==='queued';i++)await new Promise(resolve=>setTimeout(resolve,1))
  await command('orch.worker.get',{worker_id:worker.worker_id})
  const rowAt='2026-11-07T10:15:30.000Z'
  for(const json of ['{broken','{"kind":"unknown"}'])service.store.db.prepare('INSERT INTO thread(worker_id,json,at) VALUES(?,?,?)').run(worker.worker_id,json,rowAt)
  const recovered=await command('orch.worker.get',{worker_id:worker.worker_id}) as {thread:{kind:string;code?:string;at?:string}[];next:number}
  assert.deepEqual(recovered.thread.filter(item=>item.kind==='notice'),Array.from({length:2},()=>({kind:'notice',code:'corrupt_record',at:rowAt})))
  assert.ok(recovered.next>0)
  await command('orch.worker.permission',{worker_id:worker.worker_id,request_id:'forged',allow:false})
  await command('orch.worker.input',{worker_id:worker.worker_id,text:'Test'})
  await command('orch.worker.handback',{worker_id:worker.worker_id})
  await command('orch.worker.cancel',{worker_id:worker.worker_id})
  service.store.updateWorker({...service.workers.get(worker.worker_id),state:'unknown'})
  await command('orch.worker.resolve',{worker_id:worker.worker_id,outcome:'release'})
  await command('orch.workspace.unbind',{workspace_id:workspace.workspace_id})
  await command('orch.github.disconnect')
  assert.deepEqual([...seen].sort(),[...ORCHESTRATION_METHODS].sort())
  assert.throws(()=>parseOrchResponse('orch.github.repos',[]))
  assert.throws(()=>parseOrchResponse('orch.workspace.backends',{backends:[{id:'codex',name:'Wrong key',installed:true}]}))
})
