import {test} from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {mkdtemp,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'
import {allowsProcessing,processingGrantSchema,type ProcessingGrant} from '../src/memory-substrate/source-state.js'
import {FeishuConnector,FEISHU_DIRECT_SCOPES} from '../src/connectors/feishu/index.js'

const prefix='personal:fixture:',model='mac-model'
interface Batch {id:string;items:{evidence_id:string}[]}

/** A computer pulling with the phone's login in every-chat mode, over a real memory store and processing queue. */
async function fixture(){
 const directory=await mkdtemp(join(tmpdir(),'nova-feishu-scope-grow-')),db=new DatabaseSync(':memory:');initializeMemory(db)
 let chats=['oc_a','oc_b'],clock=Date.parse('2026-12-15T08:00:00Z'),sent=0,failRescope:Error|null=null,expired=false
 const grantOf=(id:string)=>{const raw=memoryOperation(db,'source_grant',{source_id:id,action:'get'});return raw===null?null:processingGrantSchema.parse(raw)}
 const connector=new FeishuConnector({executable:'unused',credentialRoot:directory,statePath:join(directory,'state.json'),now:()=>new Date(clock),
  policy:()=>({enabled:true,history_days:14,organize:true}),pullsHere:()=>true,deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),
  processingGrant:(allowed,revision,scope_revision)=>({revision,scope_revision,extraction_provider:allowed?model:null,embedding_provider:null,conversation_providers:[]}),
  processingConsentTransition:(mode,sources,grant,pending)=>mode==='rescope'&&failRescope?Promise.reject(failRescope):Promise.resolve(memoryOperation(db,'source_grant',{action:'feishu_consent',scope:prefix+'feishu:',mode,sources:sources.map(id=>prefix+id),grant,pending}) as ProcessingGrant),
  // As the memory resource ingests: the evidence, then the grant the message was read under for a source that has none newer.
  ingestBatch:async messages=>{for(const m of messages){
   const source_id=prefix+m.source_id
   memoryOperation(db,'append_evidence',{id:prefix+'e:'+m.id,source_id,source_kind:'im',locator:m.locator,raw_text:m.raw_text,hash:m.id,observed_at:m.observed_at,recorded_at:m.observed_at,trust:'untrusted_external',source_metadata:{provider:'feishu',sender_type:'user',sender_id:'ou_self',account_id:'a',recipient_id:'ou_self',chat_id:m.chat_id,message_id:m.message_id,mention:'none'}})
   const grant=m.processing_consent,old=grantOf(source_id)
   if(grant&&(old?.revision??0)<grant.revision)memoryOperation(db,'source_grant',{source_id,expected_revision:old?.revision??0,grant})
  }},
  run:args=>Promise.resolve(args[0]==='--version'?'1.0.97':args[1]==='status'?JSON.stringify({appId:'cli_mac',identities:{}}):'{}'),
  directRun:async args=>{
   if(args[0]==='--version')return '1.0.69 (direct)'
   if(args[1]==='status')return JSON.stringify({code:0,data:{appId:'cli_phone',identities:{user:{openId:'ou_self',tenantKey:'t1',name:'Me',scopes:FEISHU_DIRECT_SCOPES,status:expired?'expired':'authenticated',tokenStatus:expired?'expired':'valid',verified:!expired}}}})
   if(args[1]==='+chat-list')return JSON.stringify({code:0,data:{items:chats.map(id=>({chat_id:id,name:id})),has_more:false}})
   if(args[1]==='+chat-messages-list'){const chat=args[args.indexOf('--chat-id')+1]!;return JSON.stringify({code:0,data:{items:[{message_id:'om_'+chat+'_'+(++sent),msg_type:'text',body:{content:JSON.stringify({text:'Synthetic note in '+chat})},create_time:String(clock-60_000),sender:{id:'ou_self',id_type:'open_id',sender_type:'user'},chat_id:chat}],has_more:false}})}
   throw Error('unexpected '+args.join(' '))
  }})
 const f_selected=()=>connector.snapshot().chats.filter(chat=>chat.selected).map(chat=>chat.id).sort()
 const process=(q:Record<string,unknown>)=>memoryOperation(db,'source_processing',{prefix,provider:model,...q})
 /** Every batch the queue still holds, committed as processed; the chats each one read. */
 const drain=()=>{const read:string[]=[];for(let batch=process({action:'claim'}) as Batch|null;batch;batch=process({action:'claim'}) as Batch|null){
  const owner={batch_id:batch.id,task_id:'task:'+batch.id,run_id:'run:'+batch.id};process({action:'bind',...owner});process({action:'commit',...owner,topics:[]})
  for(const item of batch.items)read.push(String(db.prepare('SELECT source_id FROM memory_evidence WHERE id=?').get(item.evidence_id)?.source_id).split(':').at(-1)!)}
  return read.sort()}
 const grants=()=>Object.fromEntries((db.prepare("SELECT source_id,payload_json FROM source_grants WHERE source_id LIKE ? ORDER BY source_id").all(prefix+'feishu:%')).map(row=>[String(row.source_id).split(':').at(-1),JSON.parse(String(row.payload_json)) as ProcessingGrant]))
 return {connector,db,drain,grants,process,addChat(id:string){chats=[...chats,id]},later(){clock+=15*60_000},failRescope(value:Error|null){failRescope=value},expire(value:boolean){expired=value},selected(){return f_selected()},
  async close(){await connector.close();db.close();await rm(directory,{recursive:true,force:true})}}
}

test('a chat found in every-chat mode takes the grant the others hold; what was organized stays organized',async()=>{
 const f=await fixture()
 try{
  await f.connector.open()
  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:[]})
  await f.connector.sync()
  assert.deepEqual(f.drain(),['oc_a','oc_b'])
  const before=f.grants();assert.equal(before.oc_a?.extraction_provider,model)

  f.addChat('oc_c');f.later();await f.connector.discoverSynced()
  assert.deepEqual(f.connector.snapshot().chats.filter(chat=>chat.selected).map(chat=>chat.id).sort(),['oc_a','oc_b','oc_c'])
  assert.equal(f.connector.snapshot().processing_consent_required,false)
  // The chats already organized keep their grant (and with it every stamp), so nothing of theirs is queued again.
  assert.deepEqual({oc_a:f.grants().oc_a,oc_b:f.grants().oc_b},{oc_a:before.oc_a,oc_b:before.oc_b})
  assert.deepEqual(f.drain(),[])

  // The new chat's messages are read under the same grant and organized; the others' only for what is new in them.
  await f.connector.sync()
  assert.deepEqual(f.grants().oc_c,before.oc_a)
  assert.deepEqual(f.drain(),['oc_a','oc_b','oc_c'])
  // A restart finds the scope consistent and keeps the consent as it is.
  await f.connector.close();await f.connector.open()
  assert.deepEqual(f.grants(),{oc_a:before.oc_a,oc_b:before.oc_b,oc_c:before.oc_a})
  assert.equal(f.connector.snapshot().processing_consent_required,false)
 }finally{await f.close()}
})

test('removing a chat withdraws only it, and adding it back grants only it: the others keep their grant and queue',async()=>{
 const f=await fixture()
 try{
  await f.connector.open()
  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:[]})
  await f.connector.sync()
  assert.deepEqual(f.drain(),['oc_a','oc_b'])
  const before=f.grants()

  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:['oc_b']})
  const narrowed=f.grants()
  assert.deepEqual(narrowed.oc_a,before.oc_a,'the chat kept is untouched')
  assert.equal(narrowed.oc_b?.extraction_provider,null);assert.ok(narrowed.oc_b!.revision>before.oc_b!.revision)
  assert.equal(f.connector.snapshot().processing_consent_required,false)
  assert.deepEqual(f.drain(),[])

  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:[]})
  const after=f.grants()
  assert.deepEqual(after.oc_a,before.oc_a,'still untouched')
  // Only the chat added back changes: its own revision moves, the consent (epoch and models) is the scope's.
  assert.equal(after.oc_b?.extraction_provider,model);assert.equal(after.oc_b!.scope_revision,before.oc_a!.scope_revision)
  assert.ok(after.oc_b!.revision>narrowed.oc_b!.revision)
  assert.deepEqual(f.drain(),['oc_b'])
  await f.connector.close();await f.connector.open()
  assert.deepEqual(f.grants(),after);assert.equal(f.connector.snapshot().processing_consent_required,false)
 }finally{await f.close()}
})

test('rescoping a Feishu consent moves only the chats added or removed, and a new consent is a new epoch',()=>{
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const scope=prefix+'feishu:',id=(n:number)=>scope+'acct:0:chat'+n
 const grant=(revision:number,allowed=true):ProcessingGrant=>({revision,scope_revision:1,extraction_provider:allowed?model:null,embedding_provider:null,conversation_providers:[]})
 const consent=(mode:string,sources:string[],value:ProcessingGrant)=>memoryOperation(db,'source_grant',{action:'feishu_consent',scope,mode,sources,grant:value}) as ProcessingGrant
 const get=(n:number)=>memoryOperation(db,'source_grant',{source_id:id(n),action:'get'}) as ProcessingGrant|null
 try{
  const held=consent('apply',[id(0),id(1)],grant(2));consent('activate',[id(0),id(1)],held)
  // A chat takes a grant once it has messages (an empty one waits for its first read).
  const now=new Date().toISOString()
  memoryOperation(db,'append_evidence',{id:prefix+'e:chat2',source_id:id(2),source_kind:'im',locator:'chat2',raw_text:'Synthetic message',hash:'chat2',observed_at:now,recorded_at:now,trust:'untrusted_external'})
  assert.throws(()=>consent('rescope',[id(0),id(1),id(2)],{...held,scope_revision:held.scope_revision+1}),/STORE_STALE_REVISION/,'only the consent the scope holds')
  consent('rescope',[id(0),id(1),id(2)],held)
  assert.deepEqual([get(0),get(1),get(2)],[held,held,held])
  consent('rescope',[id(0),id(2)],held)
  assert.deepEqual(get(0),held);assert.deepEqual(get(1),{...held,revision:held.revision+1,extraction_provider:null,conversation_providers:[]})
  consent('rescope',[id(0),id(1),id(2)],held)
  assert.deepEqual(get(1),{...held,revision:held.revision+2});assert.deepEqual(get(0),held)
  assert.equal(allowsProcessing(db,id(1),'extraction',model),true)
  // A chat holding the consent but no longer chosen (an earlier history generation) is withdrawn alone.
  consent('rescope',[id(0),id(1)],held);assert.equal(get(2)?.extraction_provider,null);assert.deepEqual(get(0),held)
  // A grant older than the consent (a late message carried it from before) is not admitted, even in the same epoch.
  memoryOperation(db,'source_grant',{source_id:id(5),expected_revision:0,grant:{...held,revision:held.revision-1}})
  assert.equal(allowsProcessing(db,id(5),'extraction',model),false)
  // A fresh consent is a new epoch for every chat; the last one's grants are no longer admitted under it.
  const fresh=consent('apply',[id(0),id(1)],{...held,revision:held.revision+1})
  assert.equal(fresh.scope_revision,held.scope_revision+1)
  assert.equal(allowsProcessing(db,id(0),'extraction',model),false,'nothing admitted until the new consent is activated')
 }finally{db.close()}
})

test('a failed rescope keeps the earlier choice, so the same choice made again withdraws the chat left out',async()=>{
 const f=await fixture()
 try{
  await f.connector.open()
  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:[]})
  await f.connector.sync();f.drain()
  const before=f.grants()
  f.failRescope(Error('memory_unavailable'))
  await assert.rejects(f.connector.adoptSynced({chats:['oc_a'],all_accessible:false}),/memory_unavailable/)
  assert.deepEqual(f.grants(),before,'nothing re-consented');assert.deepEqual(f.selected(),['oc_a','oc_b'],'the choice is not saved')
  f.failRescope(null)
  await f.connector.adoptSynced({chats:['oc_a'],all_accessible:false})
  assert.deepEqual(f.selected(),['oc_a']);assert.deepEqual(f.grants().oc_a,before.oc_a);assert.equal(f.grants().oc_b?.extraction_provider,null)
 }finally{await f.close()}
})

test('a refusal as the memory client reports it consents the scope anew',async()=>{
 const f=await fixture()
 try{
  await f.connector.open()
  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:[]})
  await f.connector.sync();f.drain()
  const before=f.grants()
  f.failRescope(Object.assign(Error('memory ledger revision is stale'),{code:'STORE_STALE_REVISION'}))
  await f.connector.adoptSynced({chats:['oc_a'],all_accessible:false})
  const after=f.grants()
  assert.equal(after.oc_b?.extraction_provider,null);assert.equal(after.oc_a?.extraction_provider,model)
  assert.ok(after.oc_a!.scope_revision>before.oc_a!.scope_revision,'a new consent')
  assert.equal(f.connector.snapshot().processing_consent_required,false)
 }finally{await f.close()}
})

test('chats left out while the login lapsed are withdrawn alone, one narrowing after another; the others keep their consent',async()=>{
 const f=await fixture()
 try{
  f.addChat('oc_c')
  await f.connector.open()
  await f.connector.adoptSynced({chats:['oc_a','oc_b','oc_c'],all_accessible:true,excluded:[]})
  await f.connector.sync();f.drain()
  const before=f.grants()
  f.expire(true)
  await f.connector.adoptSynced({chats:['oc_a','oc_b','oc_c'],all_accessible:true,excluded:['oc_c']})
  assert.deepEqual(f.grants().oc_a,before.oc_a);assert.deepEqual(f.grants().oc_b,before.oc_b);assert.equal(f.grants().oc_c?.extraction_provider,null)
  await f.connector.adoptSynced({chats:['oc_a','oc_b','oc_c'],all_accessible:true,excluded:['oc_b','oc_c']})
  assert.deepEqual(f.grants().oc_a,before.oc_a);assert.equal(f.grants().oc_b?.extraction_provider,null)
  f.expire(false)
  await f.connector.adoptSynced({chats:['oc_a','oc_b','oc_c'],all_accessible:true,excluded:['oc_b','oc_c']})
  assert.deepEqual(f.selected(),['oc_a']);assert.deepEqual(f.grants().oc_a,before.oc_a)
  assert.equal(f.connector.snapshot().processing_consent_required,false)
  assert.deepEqual(f.drain(),[])
 }finally{await f.close()}
})


test('a chat removed before its first grant is withdrawn, and a restart fits the grants to the saved choice only while organizing',()=>{
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const scope=prefix+'feishu:',id=(n:number)=>scope+'acct:0:chat'+n,now=new Date().toISOString()
 const held:ProcessingGrant={revision:2,scope_revision:1,extraction_provider:model,embedding_provider:null,conversation_providers:[]}
 const consent=(mode:string,sources:string[],extra:Record<string,unknown>={})=>memoryOperation(db,'source_grant',{action:'feishu_consent',scope,mode,sources,grant:held,...extra}) as ProcessingGrant
 const get=(n:number)=>memoryOperation(db,'source_grant',{source_id:id(n),action:'get'}) as ProcessingGrant|null
 const message=(n:number)=>memoryOperation(db,'append_evidence',{id:prefix+'e:m'+n,source_id:id(n),source_kind:'im',locator:'m'+n,raw_text:'Synthetic message '+n,hash:'m'+n,observed_at:now,recorded_at:now,trust:'untrusted_external'})
 try{
  consent('apply',[id(0),id(1)]);consent('activate',[id(0),id(1)])
  // Chat 3 was being read when it was left out: its first grant had not been written yet.
  message(3);consent('rescope',[id(0),id(1)],{removed:[id(3)]})
  assert.equal(get(3)?.extraction_provider,null);assert.ok(get(3)!.revision>held.revision)
  assert.throws(()=>memoryOperation(db,'source_grant',{source_id:id(3),expected_revision:0,grant:held}),/STORE_STALE_REVISION/,'the late grant is refused')
  assert.equal(allowsProcessing(db,id(3),'extraction',model),false)
  // Under an older withdrawal too: a chat withdrawn before this consent and left out again.
  memoryOperation(db,'source_grant',{source_id:id(6),expected_revision:0,grant:{...held,revision:1,extraction_provider:null}})
  message(6);consent('rescope',[id(0),id(1)],{removed:[id(6)]})
  assert.ok(get(6)!.revision>held.revision);assert.equal(allowsProcessing(db,id(6),'extraction',model),false)

  // Stopped after chat 4's first message and before its grant, and after chat 1 was withdrawn but before the choice was saved.
  message(4);memoryOperation(db,'source_grant',{source_id:id(1),expected_revision:held.revision,grant:{...held,revision:held.revision+1,extraction_provider:null}})
  const fitted=consent('reconcile',[id(0),id(1),id(4)],{fit:true})
  assert.deepEqual(fitted,held);assert.deepEqual(get(0),held);assert.deepEqual(get(4),held)
  assert.deepEqual(get(1),{...held,revision:held.revision+2},'the saved choice still names chat 1')
  // With organizing off nothing is fitted: the mismatch withdraws every chat as before.
  message(5)
  const withdrawn=consent('reconcile',[id(0),id(1),id(4),id(5)])
  assert.equal(withdrawn.extraction_provider,null);assert.equal(get(0)?.extraction_provider,null)
 }finally{db.close()}
})
