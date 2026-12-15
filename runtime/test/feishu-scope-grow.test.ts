import {test} from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {mkdtemp,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'
import {processingGrantSchema,type ProcessingGrant} from '../src/memory-substrate/source-state.js'
import {FeishuConnector,FEISHU_DIRECT_SCOPES} from '../src/connectors/feishu/index.js'

const prefix='personal:fixture:',model='mac-model'
interface Batch {id:string;items:{evidence_id:string}[]}

/** A computer pulling with the phone's login in every-chat mode, over a real memory store and processing queue. */
async function fixture(){
 const directory=await mkdtemp(join(tmpdir(),'nova-feishu-scope-grow-')),db=new DatabaseSync(':memory:');initializeMemory(db)
 let chats=['oc_a','oc_b'],clock=Date.parse('2026-12-15T08:00:00Z'),sent=0,failExtend=false
 const grantOf=(id:string)=>{const raw=memoryOperation(db,'source_grant',{source_id:id,action:'get'});return raw===null?null:processingGrantSchema.parse(raw)}
 const connector=new FeishuConnector({executable:'unused',credentialRoot:directory,statePath:join(directory,'state.json'),now:()=>new Date(clock),
  policy:()=>({enabled:true,history_days:14,organize:true}),pullsHere:()=>true,deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),
  processingGrant:(allowed,revision,scope_revision)=>({revision,scope_revision,extraction_provider:allowed?model:null,embedding_provider:null,conversation_providers:[]}),
  processingConsentTransition:(mode,sources,grant,pending)=>mode==='extend'&&failExtend?Promise.reject(Error('memory_unavailable')):Promise.resolve(memoryOperation(db,'source_grant',{action:'feishu_consent',scope:prefix+'feishu:',mode,sources:sources.map(id=>prefix+id),grant,pending}) as ProcessingGrant),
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
   if(args[1]==='status')return JSON.stringify({code:0,data:{appId:'cli_phone',identities:{user:{openId:'ou_self',tenantKey:'t1',name:'Me',scopes:FEISHU_DIRECT_SCOPES,status:'authenticated',tokenStatus:'valid',verified:true}}}})
   if(args[1]==='+chat-list')return JSON.stringify({code:0,data:{items:chats.map(id=>({chat_id:id,name:id})),has_more:false}})
   if(args[1]==='+chat-messages-list'){const chat=args[args.indexOf('--chat-id')+1]!;return JSON.stringify({code:0,data:{items:[{message_id:'om_'+chat+'_'+(++sent),msg_type:'text',body:{content:JSON.stringify({text:'Synthetic note in '+chat})},create_time:String(clock-60_000),sender:{id:'ou_self',id_type:'open_id',sender_type:'user'},chat_id:chat}],has_more:false}})}
   throw Error('unexpected '+args.join(' '))
  }})
 const process=(q:Record<string,unknown>)=>memoryOperation(db,'source_processing',{prefix,provider:model,...q})
 /** Every batch the queue still holds, committed as processed; the chats each one read. */
 const drain=()=>{const read:string[]=[];for(let batch=process({action:'claim'}) as Batch|null;batch;batch=process({action:'claim'}) as Batch|null){
  const owner={batch_id:batch.id,task_id:'task:'+batch.id,run_id:'run:'+batch.id};process({action:'bind',...owner});process({action:'commit',...owner,topics:[]})
  for(const item of batch.items)read.push(String(db.prepare('SELECT source_id FROM memory_evidence WHERE id=?').get(item.evidence_id)?.source_id).split(':').at(-1)!)}
  return read.sort()}
 const grants=()=>Object.fromEntries((db.prepare("SELECT source_id,payload_json FROM source_grants WHERE source_id LIKE ? ORDER BY source_id").all(prefix+'feishu:%')).map(row=>[String(row.source_id).split(':').at(-1),JSON.parse(String(row.payload_json)) as ProcessingGrant]))
 return {connector,db,drain,grants,process,addChat(id:string){chats=[...chats,id]},later(){clock+=15*60_000},failExtend(value:boolean){failExtend=value},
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

test('a chat added back after being excluded cannot take the current grant unchanged: the scope is consented anew',async()=>{
 const f=await fixture()
 try{
  await f.connector.open()
  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:[]})
  await f.connector.sync();f.drain()
  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:['oc_b']})
  const narrowed=f.grants();assert.equal(narrowed.oc_b?.extraction_provider,null)
  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:[]})
  const after=f.grants()
  assert.equal(after.oc_b?.extraction_provider,model);assert.deepEqual(after.oc_a,after.oc_b)
  assert.ok(after.oc_a!.revision>narrowed.oc_a!.revision)
  assert.equal(f.connector.snapshot().processing_consent_required,false)
 }finally{await f.close()}
})

test('extending a Feishu scope writes the held grant only where it is missing and refuses what it cannot keep unchanged',()=>{
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const scope=prefix+'feishu:',id=(n:number)=>scope+'acct:0:chat'+n
 const grant=(revision:number,allowed=true):ProcessingGrant=>({revision,scope_revision:1,extraction_provider:allowed?model:null,embedding_provider:null,conversation_providers:[]})
 const consent=(mode:string,sources:string[],value:ProcessingGrant)=>memoryOperation(db,'source_grant',{action:'feishu_consent',scope,mode,sources,grant:value}) as ProcessingGrant
 try{
  const held=consent('apply',[id(0),id(1)],grant(1));consent('activate',[id(0),id(1)],held)
  assert.throws(()=>consent('extend',[id(0),id(1),id(2)],grant(5)),/STORE_STALE_REVISION/,'only the grant the scope holds')
  assert.deepEqual(consent('extend',[id(0),id(1),id(2)],held),held)
  assert.deepEqual(memoryOperation(db,'source_grant',{source_id:id(2),action:'get'}),held)
  // A chat still holding the grant but no longer listed (an earlier history generation) leaves nothing to extend unchanged.
  assert.throws(()=>consent('extend',[id(0),id(2),id(3)],held),/STORE_STALE_REVISION/)
  assert.equal(memoryOperation(db,'source_grant',{source_id:id(3),action:'get'}),null)
  // Narrowed at a later revision, the left-out chat holds a withdrawal at that revision and cannot take the grant back unchanged.
  const narrowed=consent('apply',[id(0),id(1)],grant(2));consent('activate',[id(0),id(1)],narrowed)
  assert.throws(()=>consent('extend',[id(0),id(1),id(2)],narrowed),/STORE_STALE_REVISION/)
  assert.equal((memoryOperation(db,'source_grant',{source_id:id(2),action:'get'}) as ProcessingGrant).extraction_provider,null)
 }finally{db.close()}
})

test('a failure that is no refusal while extending leaves every grant as it was instead of consenting anew',async()=>{
 const f=await fixture()
 try{
  await f.connector.open()
  await f.connector.adoptSynced({chats:['oc_a','oc_b'],all_accessible:true,excluded:[]})
  await f.connector.sync();f.drain()
  const before=f.grants()
  // Added back after being left out, the chat's source is known, so the extension is asked for at once.
  await f.connector.adoptSynced({chats:['oc_a'],all_accessible:false})
  const narrowed=f.grants()
  f.failExtend(true)
  await assert.rejects(f.connector.adoptSynced({chats:['oc_a','oc_c'],all_accessible:false}),/memory_unavailable/)
  assert.deepEqual(f.grants(),narrowed,'nothing re-consented')
  assert.ok(narrowed.oc_a!.revision>before.oc_a!.revision)
 }finally{await f.close()}
})
