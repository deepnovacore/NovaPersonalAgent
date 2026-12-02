import {test} from 'node:test'
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {mkdtemp,realpath,stat,rm} from 'node:fs/promises'
import {join} from 'node:path'
import {tmpdir} from 'node:os'
import {TaskService} from '../src/personal-agent/tasks.js'
import {OrchestrationService} from '../src/orchestration/service.js'
import {AcpProcessScope} from '../src/executors/acp/process-owner.js'
import {projectResourceKey,quarantineTaskResources,taskResourcesBusy} from '../src/executors/orchestration.js'
import type {WorkerView} from '../src/orchestration/contracts.js'

test('local unknown resolution fails closed until scope is verified gone, then releases without rerun',async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-resolve-'))),info=await stat(directory),tasks=new TaskService(join(directory,'tasks.json'))
  await tasks.open()
  const service=new OrchestrationService(join(directory,'orch.sqlite'),{tasks,changed:()=>{ /* test observer */ },coding:()=>undefined,feishu:()=>Promise.resolve({})})
  t.after(async()=>{await service.close();await tasks.close();await rm(directory,{recursive:true,force:true})})
  const id=randomUUID(),at=new Date().toISOString(),worker:WorkerView={worker_id:id,task_id:null,workspace_id:'w',workspace_name:'Test',backend:'opencode',title:'Test',state:'unknown',controller:'router',origin:{source:'user',card_id:null},started_at:at,updated_at:at,last_report:null}
  service.store.bind({workspace_id:'w',name:'Test',repo:null,directory_label:'test',backend:'opencode',default_branch:null,busy_worker_id:id,canonical_path:directory,identity:{dev:info.dev,ino:info.ino}})
  service.store.put('worker',id,worker)
  const params={worker_id:id,outcome:'release'},key=projectResourceKey(directory)
  quarantineTaskResources([key])
  await assert.rejects(service.command('orch.worker.resolve',params),/local_desktop_required/u)
  await assert.rejects(service.command('orch.worker.resolve',params,true),/ownership_unavailable/u)
  service.store.put('process_scope',id,{token:id})
  let occupied=true,fail=false
  t.mock.method(AcpProcessScope.prototype,'members',()=>fail?Promise.reject(Error('ps failed')):Promise.resolve(occupied?new Map([[123,'identity']]):new Map()))
  await assert.rejects(service.command('orch.worker.resolve',params,true),/still_running/u)
  fail=true;await assert.rejects(service.command('orch.worker.resolve',params,true),/ps failed/u)
  assert.equal(taskResourcesBusy([key]),true)
  occupied=false;fail=false
  const resolved=await service.command('orch.worker.resolve',params,true) as WorkerView
  assert.equal(resolved.state,'failed')
  assert.match(resolved.last_report!.summary,/不会重跑/u)
  assert.equal(service.snapshot().workspaces[0]!.busy_worker_id,null)
  assert.equal(taskResourcesBusy([key]),false)
  assert.equal(tasks.list().length,0)
  await assert.rejects(service.command('orch.worker.resolve',params,true),/not_resolvable/u)
})
