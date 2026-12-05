import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,realpath,writeFile,readFile,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {createRequire} from 'node:module'
import {AcpTransport} from '../src/executors/acp/transport.js'
import {WorkerPermissions} from '../src/orchestration/permissions.js'
import {OrchestrationStore} from '../src/orchestration/store.js'
import type {WorkerView} from '../src/orchestration/contracts.js'

const sdk=createRequire(import.meta.url).resolve('@agentclientprotocol/sdk')
const sleep=(ms:number)=>new Promise(resolve=>setTimeout(resolve,ms))
const until=async(check:()=>boolean)=>{for(let n=0;n<500;n++){if(check())return;await sleep(10)}throw Error('test_timeout')}
const deadline=()=>({expiresAtMs:Date.now()+15000})

async function fixture(mode:string,version='2.5.0',session:unknown={modes:{currentModeId:'read-only'},configOptions:[{id:'mode',currentValue:'read-only'}]},once='agent-once'){
  const cwd=await realpath(await mkdtemp(join(tmpdir(),'acp-worker-approval-'))),binaryPath=join(cwd,'agent')
  await writeFile(binaryPath,`#!${process.execPath}
import * as acp from ${JSON.stringify(sdk)};
import {Readable,Writable} from 'node:stream';
import {appendFileSync} from 'node:fs';
const mode=${JSON.stringify(mode)},path=${JSON.stringify(join(cwd,'trace'))};
const trace=value=>appendFileSync(path,JSON.stringify(value)+'\\n');
let cancelled=false,turn=0;
 acp.agent().onRequest('initialize',()=>({protocolVersion:1,agentCapabilities:{},agentInfo:{name:'fake',version:${JSON.stringify(version)}}}))
 .onRequest('session/new',()=>{trace({new:true});return {sessionId:'same-session',...${JSON.stringify(session)}}})
.onNotification('session/cancel',()=>{cancelled=true;trace({cancel:true})})
.onRequest('session/prompt',async({params,client})=>{
 const current=++turn;trace({prompt:params.prompt[0].text,session:params.sessionId});
 if(current===1&&mode!=='idle'){
  for(const kind of ['read','edit']){
   const response=await client.request('session/request_permission',{sessionId:params.sessionId,toolCall:{toolCallId:kind,kind,title:kind,rawInput:{path:'read.html'}},options:[{optionId:${JSON.stringify(once)},kind:'allow_once',name:'once'},{optionId:'agent-always',kind:'allow_always',name:'always'},...(mode==='decline'?[{optionId:'cancel',kind:'reject_once',name:'cancel turn'},{optionId:'decline',kind:'reject_once',name:'deny operation'}]:[{optionId:'agent-no',kind:'reject_once',name:'deny'}])]});
   trace({kind,outcome:response.outcome});
  }
 }
 if(mode==='replace'&&current===1){while(!cancelled)await new Promise(resolve=>setTimeout(resolve,5));return {stopReason:'cancelled'}}
 await client.notify('session/update',{sessionId:params.sessionId,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'report'}}});
 return {stopReason:'end_turn'};
}).connect(acp.ndJsonStream(Writable.toWeb(process.stdout),Readable.toWeb(process.stdin)));
`,{mode:0o700})
  const store=new OrchestrationStore(join(cwd,'db'))
  const worker:WorkerView={worker_id:'w',task_id:null,workspace_id:'ws',workspace_name:'Test',backend:'opencode',title:'Test',state:'working',controller:'router',origin:{source:'agent',card_id:null},started_at:new Date().toISOString(),updated_at:new Date().toISOString(),last_report:null}
  store.updateWorker(worker)
  return {cwd,binaryPath,store,clean:async()=>{store.close();await rm(cwd,{recursive:true,force:true})}}
}

for(const backendId of ['opencode','codex'] as const)for(const action of ['allow','deny','timeout','cancel','replace','idle'] as const)test(`fake ACP ${backendId} worker ${action} keeps approval and session fences`,async()=>{
  const once=backendId==='codex'?'allow_once':'agent-once'
  const f=await fixture(action,undefined,undefined,once),permissions=new WorkerPermissions(f.store,()=>{ /* observer */ },action==='timeout'?30:5000),abort=new AbortController()
  let idle=false
  const transport=new AcpTransport({cwd:f.cwd,binaryPath:f.binaryPath,backendId,permissionMode:'ask',workerApproval:true,workerPermission:(request,signal)=>permissions.request('w',request,signal),workerSession:{idleMs:30,onIdle:()=>{idle=true}}})
  const pending=()=>f.store.thread('w').map(row=>row.item).find(item=>item.kind==='permission'&&item.decision==='pending')
  try{
    const done=transport.run({workOrder:'initial'},{},{...deadline(),signal:abort.signal})
    if(action==='idle'){
      await until(()=>idle)
      assert.equal((await transport.steer({instruction:'idle user input'},deadline())).written,true)
    }else{
      await until(()=>!!pending())
      const item=pending()!;assert.equal(item.kind,'permission')
      if(item.kind!=='permission')throw Error('missing_pending')
      assert.equal(f.store.get<WorkerView>('worker','w')!.state,'waiting')
      assert.equal(permissions.decide('other',item.request_id,true).accepted,false)
      assert.equal(permissions.decide('w','forged',true).accepted,false)
      if(action==='cancel')abort.abort()
      else if(action==='replace')assert.equal((await transport.steer({instruction:'new </user> instruction'},deadline())).written,true)
      else if(action!=='timeout')assert.equal(permissions.decide('w',item.request_id,action==='allow').accepted,true)
      if(action!=='allow'&&action!=='deny')await until(()=>f.store.get<{decision:string}>('permission_context',item.request_id)?.decision==='denied')
      assert.equal(permissions.decide('w',item.request_id,true).accepted,false)
    }
    const result=await done
    if(action!=='cancel')assert.equal(result.classification,'completed')
    const trace=(await readFile(join(f.cwd,'trace'),'utf8')).trim().split('\n').map(line=>JSON.parse(line) as Record<string,unknown>)
    assert.equal(trace.filter(row=>row.new).length,1)
    if(action!=='idle')assert.deepEqual(trace.find(row=>row.kind==='read')?.outcome,{outcome:'selected',optionId:once})
    if(action==='allow'||action==='deny'||action==='timeout')assert.deepEqual(trace.find(row=>row.kind==='edit')?.outcome,{outcome:'selected',optionId:action==='allow'?once:'agent-no'})
    if(action==='replace'||action==='idle'){
      assert.equal(trace.filter(row=>row.prompt).length,2)
      assert.equal(trace.filter(row=>row.prompt).every(row=>row.session==='same-session'),true)
      const second=trace.findIndex((row,index)=>!!row.prompt&&trace.slice(0,index).some(prior=>prior.prompt))
      assert.equal(trace.slice(0,second).filter(row=>row.cancel).length,action==='replace'?1:0)
      assert.match(String(trace.filter(row=>row.prompt)[1]!.prompt),/<user>/u)
    }
  }finally{await transport.close();permissions.end('w');await f.clean()}
})

for(const once of ['allow_permissions_turn','allow_permissions_turn_strict_auto_review'])test(`Codex refuses broader ${once} despite allow_once kind`,async()=>{
  const f=await fixture('allow',undefined,undefined,once),permissions=new WorkerPermissions(f.store,()=>{ /* observer */ })
  const transport=new AcpTransport({cwd:f.cwd,binaryPath:f.binaryPath,backendId:'codex',permissionMode:'ask',workerApproval:true,workerPermission:(request,signal)=>permissions.request('w',request,signal)})
  try{
    await transport.run({workOrder:'initial'},{},deadline())
    const trace=(await readFile(join(f.cwd,'trace'),'utf8')).trim().split('\n').map(line=>JSON.parse(line) as Record<string,unknown>)
    for(const kind of ['read','edit'])assert.deepEqual(trace.find(row=>row.kind===kind)?.outcome,{outcome:'selected',optionId:'agent-no'})
    assert.equal(permissions.waiting('w'),false)
    assert.ok(f.store.thread('w').some(row=>row.item.kind==='permission'&&row.item.decision==='denied'))
  }finally{await transport.close();await f.clean()}
})

test('Codex denial prefers declining one command over cancelling the entire turn',async()=>{
  const f=await fixture('decline',undefined,undefined,'allow_once')
  const transport=new AcpTransport({cwd:f.cwd,binaryPath:f.binaryPath,backendId:'codex',permissionMode:'ask',workerApproval:true,workerPermission:()=>Promise.resolve(false)})
  try{
    const result=await transport.run({workOrder:'initial'},{},deadline())
    assert.equal(result.classification,'completed')
    const trace=(await readFile(join(f.cwd,'trace'),'utf8')).trim().split('\n').map(line=>JSON.parse(line) as Record<string,unknown>)
    for(const kind of ['read','edit'])assert.deepEqual(trace.find(row=>row.kind===kind)?.outcome,{outcome:'selected',optionId:'decline'})
  }finally{await transport.close();await f.clean()}
})

for(const [name,version,session,allowed] of [
  ['old','1.12.0',{modes:{currentModeId:'read-only'}},false],
  ['missing version','',{modes:{currentModeId:'read-only'}},false],
  ['noncanonical version','02.5.0',{modes:{currentModeId:'read-only'}},false],
  ['unknown release','2.6.0',{modes:{currentModeId:'read-only'}},false],
  ['wrong mode','2.5.0',{modes:{currentModeId:'agent'}},false],
  ['missing mode','2.5.0',{},false],
  ['conflicting mode','2.5.0',{modes:{currentModeId:'read-only'},configOptions:[{id:'mode',currentValue:'workspace-write'}]},false],
  ['wrong reviewer','2.5.0',{modes:{currentModeId:'read-only'},reviewer:'auto_review'},false],
  ['reviewed user preset','2.5.0',{modes:{currentModeId:'read-only'},reviewer:'user'},true],
  ['config option only','2.5.0',{configOptions:[{id:'mode',currentValue:'read-only'}]},true],
] as const)test(`fake Codex startup: ${name}`,async()=>{
  const f=await fixture('idle',version,session)
  const transport=new AcpTransport({cwd:f.cwd,binaryPath:f.binaryPath,backendId:'codex',permissionMode:'ask',workerApproval:true})
  try{
    const result=await transport.run({workOrder:'initial'},{},deadline())
    assert.equal(result.turnStartWritten,allowed)
    assert.equal(result.classification,allowed?'completed':'refused')
    if(!allowed)assert.match(result.diagnostic?.message??'',/^codex_acp_/u)
  }finally{await transport.close();await f.clean()}
})
