import {test} from 'node:test'
import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import {mkdir,mkdtemp,realpath,rm,readFile,stat} from 'node:fs/promises'
import {join} from 'node:path'
import {tmpdir} from 'node:os'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {orchSnapshotSchema} from '../src/orchestration/contracts.js'
import {gitWorkspace} from './fixtures/git-workspace.js'
import {WorkerManager,type WorkerLaunch} from '../src/orchestration/workers.js'
import {eventCard} from '../src/orchestration/sources.js'
import type {CodexAppServerTransport} from '../src/executors/codex/app-server-transport.js'

test('host publishes orchestration and restricts its personal.command channel to local desktop',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-host-')))
  const host=new PersonalAgentHost({path:join(directory,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
  t.after(async()=>{await host.close();await rm(directory,{recursive:true,force:true})})
  await host.open({deferBackground:true})
  orchSnapshotSchema.parse(host.snapshot().orchestration)
  // A project a few levels down, as real ones are: its label then names only its last two folders, never the root.
  const project=join(directory,'code','projects','test');await mkdir(project,{recursive:true})
  gitWorkspace(project)
  const request={type:'personal.command',request_id:'orch-bind',method:'orch.workspace.bind',params:{name:'Test',directory:project,repo_url:'acme/test',backend:'opencode'}}
  assert.deepEqual(await host.command(request,{client_id:'remote:test'}),{type:'personal.result',request_id:'orch-bind',ok:false,error:'local_desktop_required'})
  const result=await host.command(request,{client_id:'desktop:local'}) as {ok:boolean}
  assert.equal(result.ok,true)
  assert.equal(host.snapshot().orchestration.workspaces.length,1)
  assert.doesNotMatch(JSON.stringify(host.snapshot().orchestration),new RegExp(directory,'u'))
  const before=await readFile(join(directory,'personal.json'),'utf8'),modified=(await stat(join(directory,'personal.json'))).mtimeMs
  for(const method of ['orch.workspace.list','orch.workspace.backends','orch.github.status','orch.feishu.status','orch.worker.get']){
    for(let i=0;i<2;i++)await host.command({type:'personal.command',request_id:`read-${method}`,method,params:method==='orch.worker.get'?{worker_id:'missing'}:{}},{client_id:'desktop:local'})
  }
  assert.equal(await readFile(join(directory,'personal.json'),'utf8'),before)
  assert.equal((await stat(join(directory,'personal.json'))).mtimeMs,modified)
  await host.close()
  await host.open({deferBackground:true})
  assert.equal(host.snapshot().orchestration.workspaces.length,1)
})

test('tasks.cancel stops its orchestration worker and denies pending permissions',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-host-cancel-')))
  const host=new PersonalAgentHost({path:join(directory,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
  t.after(async()=>{await host.close();await rm(directory,{recursive:true,force:true})})
  await host.open({deferBackground:true});gitWorkspace(directory)
  execFileSync('git',['-C',directory,'-c','user.name=NearSide Test','-c','user.email=fixture@example.com','commit','--allow-empty','-qm','fixture'])
  await host.command({type:'personal.command',request_id:'bind',method:'orch.workspace.bind',params:{directory,repo_url:'acme/test',backend:'opencode'}},{client_id:'desktop:local'})
  const managers:WorkerManager[]=[]
  let launch!:WorkerLaunch,closed=false,allowed:boolean|undefined,requested!:()=>void
  const pending=new Promise<void>(resolve=>{requested=resolve})
  const transport:CodexAppServerTransport={preflight:()=>Promise.resolve({protocol:'acp',version:'1',backend:'opencode',connected:true}),prewarm:()=>Promise.resolve(null),steer:()=>Promise.resolve({code:'unsupported',written:false}),close:()=>{closed=true;return Promise.resolve()},run:async()=>{
    const permission=launch.permission({sessionId:'s',toolCallId:'edit',kind:'edit',summary:'Edit',allowOnce:true},new AbortController().signal)
    requested();allowed=await permission
    return {classification:'completed',code:'completed',turnStartWritten:true,completion:null}
  }}
  // The wrapper below restores the receiver explicitly with call().
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const run=WorkerManager.prototype.run
  t.mock.method(WorkerManager.prototype,'run',function(this:WorkerManager,id:string,revision:string){
    managers.push(this);t.mock.method(this,'transportFactory',(input:WorkerLaunch)=>{launch=input;return transport})
    const card=eventCard('github','https://github.com/acme/test/issues/1','1','1','Review','Updated',host.snapshot().orchestration.workspaces[0]!.workspace_id)
    card.id=id;card.source.revision=revision;this.store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},card)
    return run.call(this,id,revision)
  })
  const started=await host.command({type:'personal.command',request_id:'run',method:'orch.card.act',params:{card_id:'card',revision:'1',action:'run'}},{client_id:'desktop:local'}) as {ok:boolean}
  assert.equal(started.ok,true);await pending
  const manager=managers[0]!
  const worker=host.snapshot().orchestration.workers[0]!,task=host.tasks.get(worker.task_id!)
  assert.equal(task.conversation_id,`orch:${worker.worker_id}`)
  assert(host.snapshot().tasks.some(item=>item.id===task.id))
  const result=await host.command({type:'personal.command',request_id:'cancel',method:'tasks.cancel',params:{task_id:task.id,control_revision:task.control_revision,goal_revision:task.goal_revision}},{client_id:'desktop:local'}) as {ok:boolean}
  assert.equal(result.ok,true);assert.equal(closed,true);assert.equal(allowed,false)
  assert.equal(manager.get(worker.worker_id).state,'cancelled')
  const notices=host.snapshot().conversations.messages.filter(message=>message.id.startsWith(`orchestration:${worker.worker_id}:`))
  assert.deepEqual(notices,[])
  const permission=manager.store.thread(worker.worker_id).map(entry=>entry.item).findLast(item=>item.kind==='permission')
  assert.equal(permission?.kind==='permission'&&permission.decision,'denied')
  assert.equal(permission?.kind==='permission'&&manager.permissions.decide(worker.worker_id,permission.request_id,true).accepted,false)
})
