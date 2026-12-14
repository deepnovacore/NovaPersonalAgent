import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {createHash} from 'node:crypto'
import type {ModelGateway,CompleteRequest} from '../src/model/model-gateway.js'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js'
import {becomesMemory,sourceTargets} from '../src/memory-substrate/source-policy.js'

// Board feishu-scope-1213, option A: memory comes only from the conversation and 「记住」; Feishu, mail and the other
// sources are timeline, profile and suggestion material. Option 乙: an @-mention asking the user to do something
// becomes a Life todo. Memories that came only from Feishu or mail and were never confirmed expire once, undoably.

test('only the conversation becomes memory; every other source is material',()=>{
 assert.equal(becomesMemory('conversation'),true)
 for(const kind of ['im','mail','calendar','photo','task_result','file'] as const){
  assert.equal(becomesMemory(kind),false,kind)
  assert.deepEqual(sourceTargets(kind),['timeline','profile','suggestions'],kind)
 }
})

test('Feishu messages never reach memory extraction; an @-mention request becomes a Life todo, other words do not',async()=>{
 const root=await mkdtemp(join(tmpdir(),'nova-source-policy-'));const requests:CompleteRequest[]=[]
 const gateway:ModelGateway={async *stream(){/* unused */},complete(request){
  requests.push(request)
  if(request.usage?.operation==='life_capture'){
   const source=JSON.parse(request.prompt).source as string
   if(source.includes('周五前'))return Promise.resolve({text:JSON.stringify({request:true,title:'把季度报告发给张三',due:'2026-12-18',quote:'周五前把季度报告发我'})})
   // A date that does not exist is dropped; a quote the message does not contain means no request was read there.
   if(source.includes('月底'))return Promise.resolve({text:JSON.stringify({request:true,title:'整理月底账单',due:'2026-02-30',quote:'月底的账单整理下'})})
   if(source.includes('谢谢'))return Promise.resolve({text:JSON.stringify({request:true,title:'报价',due:null,quote:'请给我报价'})})
   if(source.includes('收到'))return Promise.resolve({text:JSON.stringify({request:true,title:'回复',due:null,quote:' '})})
   return Promise.resolve({text:JSON.stringify({request:false,title:null,due:null,quote:null})})
  }
  return Promise.resolve({text:'{"entries":[]}'})
 }}
 const memory=new SubstrateMemoryResource({client:new MemoryLedgerClient(join(root,'memory.sqlite')),userId:'policy',gateway,model:'fixture',inputConsent:true})
 try{
  await memory.open();const grant=memory.processingGrant(true),at=new Date().toISOString()
  const im=(text:string,meta:Record<string,unknown>)=>memory.ingestEvidence({sourceId:'im',locator:text,text,observedAt:at,kind:'im',im:{sender_id:'ou_other',recipient_id:'ou_me',account_id:'acc',sender_type:'user',provider:'feishu',chat_id:'oc_group',chat_type:'group',...meta},processingConsent:grant})
  await im('我下周交报告',{sender_id:'ou_me',message_id:'om_1'})
  await im('@吴乐乐 设计咋样了',{message_id:'om_2',mention:'none'})
  await im('@王俊杰 周五前把季度报告发我',{message_id:'om_3',mention:'direct',auto_capture:true})
  await im('@王俊杰 辛苦了',{message_id:'om_4',mention:'direct',auto_capture:true})
  await im('@王俊杰 月底的账单整理下',{message_id:'om_6',mention:'direct',auto_capture:true})
  await im('@王俊杰 谢谢',{message_id:'om_7',mention:'direct',auto_capture:true})
  await im('@王俊杰 收到',{message_id:'om_8',mention:'direct',auto_capture:true})
  await im('待你审批',{message_id:'om_5',sender_type:'app',mention:'direct',auto_capture:true})
  await memory.remember({sourceId:'chat',sessionId:'s',sequence:1,occurredAt:at,text:'我不吃辣'})
  await memory.flush()
  const extract=requests.filter(r=>r.usage?.operation==='extract').map(r=>JSON.parse(r.prompt).source)
  assert.deepEqual(extract,['我不吃辣'],'only the conversation is extracted')
  const asked=requests.filter(r=>r.usage?.operation==='life_capture').map(r=>JSON.parse(r.prompt).source).sort()
  assert.deepEqual(asked,['@王俊杰 周五前把季度报告发我','@王俊杰 收到','@王俊杰 月底的账单整理下','@王俊杰 谢谢','@王俊杰 辛苦了'],'only people\'s @-mentions are judged; app notices never')
  const life=((await memory.options.client.memory('life_load',{namespace:memory.prefix+'life:'})) as {state:{todos:{title:string;due:string|null;auto_recorded?:boolean;provenance_refs?:string[]}[]}}).state
  assert.deepEqual(life.todos.map(todo=>[todo.title,todo.due,todo.auto_recorded]).sort(),[['把季度报告发给张三','2026-12-18',true],['整理月底账单',null,true]])
  assert.ok(life.todos.every(todo=>todo.provenance_refs?.length===1),'each todo keeps its source')
  // Nothing waits: Feishu evidence was settled without a model call and is not taken up again.
  const before=requests.length;await memory.flush()
  assert.equal(requests.length,before)
 }finally{await memory.close();await rm(root,{recursive:true,force:true})}
})

test('automatic memories from Feishu or mail alone expire once and come back on undo; confirmed or conversation ones stay',async()=>{
 const root=await mkdtemp(join(tmpdir(),'nova-external-expiry-'));const path=join(root,'memory.sqlite')
 const gateway:ModelGateway={async *stream(){/* unused */},complete(){return Promise.resolve({text:'{"entries":[]}'})}}
 const make=()=>new SubstrateMemoryResource({client:new MemoryLedgerClient(path),userId:'expiry',gateway,model:'fixture',inputConsent:true})
 // An older install: rows written before option A, seeded through the store directly.
 const seed=new MemoryLedgerClient(path);await seed.open()
 const sha=(value:string)=>createHash('sha256').update(value).digest('hex')
 const prefix='personal:'+sha('expiry')+':',at='2026-12-10T08:00:00.000Z'
 const evidence=async(name:string,kind:'im'|'mail'|'conversation'|'user_correction',retention?:string)=>{const id=prefix+'e:'+sha(name);await seed.memory('append_evidence',{id,source_id:prefix+name,source_kind:kind,locator:name,observed_at:at,recorded_at:at,raw_text:name,hash:sha('h'+name),...(retention?{retention_until:retention}:{}),trust:kind==='user_correction'?'trusted_user':kind==='conversation'?'trusted_system':'untrusted_external'});return id}
 const row=async(name:string,refs:string[],extra:Record<string,unknown>={})=>seed.memory('merge',{entry_id:prefix+name,expected_revision:0,kind:'fact',origin:'inferred',written_by:'merge',evidence_refs:refs,entity_refs:[],content:{key:name,text:name},valid_until:null,recorded_at:at,...extra})
 try{
 await row('others-task',[await evidence('@吴乐乐 设计咋样了','im')])
 // A message past its retention by the time the expiry runs does not hold the others back.
 await row('aged-out',[await evidence('一个月前的消息','im',new Date(Date.now()+1500).toISOString())])
 await row('mail-promise',[await evidence('周五前回复','mail')])
 await seed.memory('merge',{entry_id:prefix+'contact',expected_revision:0,kind:'entity',origin:'inferred',written_by:'merge',evidence_refs:[await evidence('联系人来源','im')],entity_refs:[],content:{entity_kind:'person',text:'飞书联系人'},valid_until:null,recorded_at:at})
 await row('said-here',[await evidence('我不吃辣','conversation')])
 await row('mixed',[await evidence('群里说的','im'),await evidence('对话里也说了','conversation')])
 // Confirmed: the user corrected a Feishu-derived memory, which keeps its Feishu evidence beside the correction.
 await row('confirmed',[await evidence('确认过的','im'),await evidence('用户改过','user_correction')],{origin:'stated',written_by:'user_correction'})
 }finally{await seed.close()}
 await new Promise(resolve=>setTimeout(resolve,1600))
 let memory=make()
 const live=async()=>((await memory.options.client.memory('list',{entry_prefix:prefix})) as {entry_id:string}[]).map(row=>row.entry_id.slice(prefix.length)).sort()
 try{
  await memory.open()
  assert.deepEqual(await live(),['confirmed','mixed','said-here'],'Feishu-only and mail-only automatic rows, and the empty contact, expired')
  await memory.close();memory=make();await memory.open()
  assert.deepEqual(await live(),['confirmed','mixed','said-here'],'once only')
  assert.equal(await memory.restoreExternal(),4)
  assert.deepEqual(await live(),['aged-out','confirmed','contact','mail-promise','mixed','others-task','said-here'],'undo brings them back')
  await memory.close();memory=make();await memory.open()
  assert.equal((await live()).length,7,'an undone expiry is not run again')
 }finally{await memory.close();await rm(root,{recursive:true,force:true})}
})
