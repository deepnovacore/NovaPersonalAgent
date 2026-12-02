import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {OrchestrationStore} from '../src/orchestration/store.js'
import {WorkerPermissions} from '../src/orchestration/permissions.js'
import type {WorkerThreadItem,WorkerView} from '../src/orchestration/contracts.js'

const worker=(id:string):WorkerView=>({worker_id:id,task_id:null,workspace_id:'ws',workspace_name:'Test',backend:'opencode',title:'Test',state:'working',controller:'router',origin:{source:'github',card_id:null},started_at:new Date().toISOString(),updated_at:new Date().toISOString(),last_report:null})
const request={sessionId:'s',toolCallId:'t',kind:'edit',summary:'edit file',allowOnce:true}
const pending=(store:OrchestrationStore)=>store.thread('w').map(row=>row.item).find((item):item is Extract<WorkerThreadItem,{kind:'permission'}>=>item.kind==='permission'&&item.decision==='pending')!.request_id

for(const kind of ['read','search','think'])test(`${kind} auto allows only an agent-provided allow_once`,async()=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-permissions-'))),store=new OrchestrationStore(join(directory,'db'))
  try {store.updateWorker(worker('w'));const permissions=new WorkerPermissions(store,()=>{ /* observer */ })
    assert.equal(await permissions.request('w',{...request,kind,contained:true},new AbortController().signal),true)
    assert.equal(store.thread('w').length,0)
  }finally{store.close();await rm(directory,{recursive:true,force:true})}
})

for(const kind of ['read','search'])test(`${kind} outside the workspace waits for a local decision`,async()=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-permissions-'))),store=new OrchestrationStore(join(directory,'db'))
  try{
    store.updateWorker(worker('w'));const permissions=new WorkerPermissions(store,()=>{ /* observer */ })
    const result=permissions.request('w',{...request,kind,contained:false},new AbortController().signal)
    assert.equal(permissions.waiting('w'),true)
    assert.equal(permissions.decide('w',pending(store),false).accepted,true)
    assert.equal(await result,false)
  }finally{store.close();await rm(directory,{recursive:true,force:true})}
})

for(const kind of ['edit','delete','move','execute','fetch','other','unknown'])test(`${kind} requires a pending local decision`,async()=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-permissions-'))),store=new OrchestrationStore(join(directory,'db'))
  try{
    store.updateWorker(worker('w'));const permissions=new WorkerPermissions(store,()=>{ /* observer */ })
    const result=permissions.request('w',{...request,kind},new AbortController().signal),id=pending(store)
    assert.equal(permissions.waiting('w'),true)
    assert.equal(permissions.decide('w',id,false).accepted,true)
    assert.equal(await result,false)
  }finally{store.close();await rm(directory,{recursive:true,force:true})}
})

for(const action of ['allow','deny','timeout','cancel','end'] as const)test(`pending permission ${action} is fail-closed and clicks are fenced`,async()=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-permissions-'))),store=new OrchestrationStore(join(directory,'db'))
  try {
    store.updateWorker(worker('w'));store.updateWorker(worker('other'))
    const permissions=new WorkerPermissions(store,()=>{ /* observer */ },action==='timeout'?10:1000),abort=new AbortController()
    const result=permissions.request('w',request,abort.signal),id=pending(store)
    assert.equal(store.get<WorkerView>('worker','w')!.state,'waiting')
    assert.equal(store.get<WorkerView>('worker','w')!.last_report!.attention!.kind,'approval')
    assert.equal(permissions.decide('other',id,true).accepted,false)
    assert.equal(permissions.decide('w','forged',true).accepted,false)
    if(action==='cancel')abort.abort()
    else if(action==='end')permissions.end('w')
    else if(action!=='timeout')assert.equal(permissions.decide('w',id,action!=='deny').accepted,true)
    const keepAlive=setTimeout(()=>{ /* keep unref timeout alive */ },100)
    assert.equal(await result,action==='allow');clearTimeout(keepAlive)
    assert.equal(permissions.decide('w',id,true).accepted,false)
    assert.equal(store.thread('w').at(-1)!.item.kind,'permission')
    assert.equal(store.get<{decision:string}>('permission_context',id)!.decision,action==='allow'?'allowed':'denied')
  }finally{store.close();await rm(directory,{recursive:true,force:true})}
})

test('missing allow_once immediately denies even read and never offers approval',async()=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-permissions-'))),store=new OrchestrationStore(join(directory,'db'))
  try{
    store.updateWorker(worker('w'));const permissions=new WorkerPermissions(store,()=>{ /* observer */ })
    assert.equal(await permissions.request('w',{...request,kind:'read',allowOnce:false},new AbortController().signal),false)
    assert.equal(permissions.waiting('w'),false)
    assert.equal(store.get<WorkerView>('worker','w')!.state,'working')
    const item=store.thread('w').at(-1)!.item
    assert.equal(item.kind==='permission'&&item.decision,'denied')
  }finally{store.close();await rm(directory,{recursive:true,force:true})}
})

test('restart denies persisted pending permissions without rerunning workers',async()=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-permissions-'))),path=join(directory,'db')
  let store=new OrchestrationStore(path)
  try {
    store.updateWorker(worker('w'))
    store.transaction(()=>store.put('permission_context','request',{run_id:'w',session_id:'s',tool_id:'t',decision:'pending'}))
    store.close();store=new OrchestrationStore(path)
    assert.equal(store.get<{decision:string}>('permission_context','request')!.decision,'denied')
    assert.equal(store.get<WorkerView>('worker','w')!.state,'unknown')
    assert.equal(new WorkerPermissions(store,()=>{ /* observer */ }).decide('w','request',true).accepted,false)
  }finally{store.close();await rm(directory,{recursive:true,force:true})}
})
