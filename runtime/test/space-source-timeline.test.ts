import test from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation,type EvidenceRecord} from '../src/memory-substrate/store.js'

// docs/specs/space-source-sync.md: what a phone syncs feeds the desktop's Timeline and profile like its own sources.
const prefix='personal:fixture:',consumer='desktop-model'
const now=Date.now(),at=(minutes:number)=>new Date(now-minutes*60000).toISOString()
function fixture(){
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const apply=(op:string,input:unknown)=>memoryOperation(db,'space_source_inputs',{prefix,space:'space',sender:'phone',provider:'',consumer,items:[{op_id:op,input}]}) as {error?:string}[]
 for(const source of ['chat-1','calendar-1','photos-1'])apply('grant-'+source,{kind:'grant',source_id:source,revision:1,allow_upload:true,allow_processing:true})
 const fact=(source:string,id:string,kind:string,text:string,relation:string,minutes:number)=>{const [result]=apply('fact-'+id,{kind:'source_fact',source_id:source,grant_revision:1,resource_id:id,source_version:'v1',source_kind:kind,group:source,text,relation,occurred_at:at(minutes)});assert.equal(result!.error,undefined)}
 fact('chat-1','said','im','I am training for a half marathon','self',30)
 fact('chat-1','heard','im','NearSide: good luck with the race','unknown',29)
 fact('calendar-1','event','calendar','Dentist, Friday 10:00','unknown',20)
 fact('photos-1','day','photo','Photos today: a park run, a coffee','unknown',10)
 return db
}

test('the Timeline reads synced chat, calendar and photo facts',()=>{
 const db=fixture();try{
  const rows=memoryOperation(db,'timeline_evidence',{source_prefix:prefix,provider:consumer}) as EvidenceRecord[]
  assert.deepEqual(new Set(rows.map(row=>row.locator)),new Set(['said','heard','event','day']))
  assert.deepEqual(new Set(rows.map(row=>row.source_kind)),new Set(['im','calendar','photo']))
  assert.ok(rows.every(row=>row.source_metadata?.provider==='nova_phone'))
 }finally{db.close()}
})

test('the profile reads what the user said in a synced chat, not what was said to them',()=>{
 const db=fixture();try{
  const rows=memoryOperation(db,'profile_evidence',{source_prefix:prefix,provider:consumer}) as EvidenceRecord[]
  assert.deepEqual(rows.map(row=>row.locator),['said'])
 }finally{db.close()}
})

test('a deleted or replaced fact leaves the Timeline',()=>{
 const db=fixture();try{
  memoryOperation(db,'space_source_inputs',{prefix,space:'space',sender:'phone',provider:'',consumer,items:[
   {op_id:'drop',input:{kind:'delete_fact',source_id:'calendar-1',resource_id:'event'}},
   {op_id:'edit',input:{kind:'source_fact',source_id:'photos-1',grant_revision:1,resource_id:'day',source_version:'v2',source_kind:'photo',group:'photos-1',text:'Photos today: a park run',relation:'unknown',occurred_at:at(5)}}]})
  const rows=memoryOperation(db,'timeline_evidence',{source_prefix:prefix,provider:consumer}) as EvidenceRecord[]
  assert.deepEqual(rows.filter(row=>row.source_kind!=='im').map(row=>row.raw_text),['Photos today: a park run'])
 }finally{db.close()}
})

test('a deleted fact sent again with the same version is back on the Timeline',()=>{
 const db=fixture();try{
  const event={kind:'source_fact',source_id:'calendar-1',grant_revision:1,resource_id:'event',source_version:'v1',source_kind:'calendar',group:'calendar-1',text:'Dentist, Friday 10:00',relation:'unknown',occurred_at:at(20)}
  const send=(op:string,input:unknown)=>(memoryOperation(db,'space_source_inputs',{prefix,space:'space',sender:'phone',provider:'',consumer,items:[{op_id:op,input}]}) as {error?:string}[])[0]!
  const calendar=()=>(memoryOperation(db,'timeline_evidence',{source_prefix:prefix,provider:consumer}) as EvidenceRecord[]).filter(row=>row.locator==='event')
  assert.equal(calendar().length,1)
  assert.equal(send('revoked',{kind:'delete_fact',source_id:'calendar-1',resource_id:'event'}).error,undefined)
  assert.equal(calendar().length,0)
  assert.equal(send('restored',event).error,undefined)
  assert.deepEqual(calendar().map(row=>row.raw_text),['Dentist, Friday 10:00'])
  assert.equal(send('revoked-again',{kind:'delete_fact',source_id:'calendar-1',resource_id:'event'}).error,undefined)
  assert.equal(send('restored-again',event).error,undefined)
  assert.equal(calendar().length,1,'every arrival after a delete is visible')
 }finally{db.close()}
})
