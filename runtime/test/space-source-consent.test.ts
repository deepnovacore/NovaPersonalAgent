import test from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation,type EvidenceRecord} from '../src/memory-substrate/store.js'
import {allowsProcessing} from '../src/memory-substrate/source-state.js'

// docs/specs/space-source-sync.md: syncing a phone's source is the consent, so the desktop's model may change under it.
const prefix='personal:fixture:',before='desktop-model-a',after='desktop-model-b'
const grant={kind:'grant',source_id:'chat-1',revision:1,allow_upload:true,allow_processing:true}
const fact={kind:'source_fact',source_id:'chat-1',grant_revision:1,resource_id:'m1',source_version:'v1',source_kind:'im',text:'I run on Tuesdays',relation:'self',occurred_at:new Date().toISOString()}
function fixture(){
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const apply=(op:string,input:unknown,consumer=before)=>memoryOperation(db,'space_source_input',{prefix,space:'space',sender:'phone',op_id:op,provider:'',consumer,input})
 return {db,apply}
}

test('a synced phone source stays processable after the desktop switches models',()=>{
 const {db,apply}=fixture();try{
  apply('grant',grant);const {evidence_id}=apply('fact',fact) as {evidence_id:string}
  const record=memoryOperation(db,'evidence',{id:evidence_id}) as EvidenceRecord
  assert.ok(allowsProcessing(db,record.source_id,'extraction',before))
  assert.ok(allowsProcessing(db,record.source_id,'extraction',after),'a new model is not a withdrawal')
  assert.ok(memoryOperation(db,'processing_stamp',{ids:[evidence_id],purpose:'extraction',provider:after}))
  assert.equal(allowsProcessing(db,record.source_id,'embedding',after),false,'embedding is not granted')
  assert.ok(allowsProcessing(db,record.source_id,'conversation',after),'a conversation or scheduled run may read it')
  const window=memoryOperation(db,'message_window',{action:'read',source_prefix:prefix,providers:[after],since:new Date(Date.now()-86400000).toISOString(),before:new Date(Date.now()+60000).toISOString(),after:null,limit:10}) as {records:EvidenceRecord[];omitted:number}
  assert.deepEqual([window.records.length,window.omitted],[1,0],'the message window returns it')
  const from=(origin:string)=>(memoryOperation(db,'message_window',{action:'read',source_prefix:prefix,providers:[after],since:new Date(Date.now()-86400000).toISOString(),before:new Date(Date.now()+60000).toISOString(),after:null,limit:10,origin}) as {records:EvidenceRecord[]}).records.length
  assert.deepEqual([from('phone'),from('feishu')],[1,0],'the source filter keeps phone chats out of a Feishu read')
  apply('withdraw',{...grant,revision:2,allow_processing:false},after)
  assert.equal(allowsProcessing(db,record.source_id,'extraction',after),false,'a withdrawn grant allows no model')
  assert.equal(allowsProcessing(db,record.source_id,'conversation',after),false,'nor any conversation')
 }finally{db.close()}
})

test('a connector source still needs the model its grant names',()=>{
 const db=new DatabaseSync(':memory:');initializeMemory(db);try{
  const source=prefix+'connector:abc:1:def'
  memoryOperation(db,'source_grant',{source_id:source,expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:before,embedding_provider:null,conversation_providers:[]}})
  assert.ok(allowsProcessing(db,source,'extraction',before))
  assert.equal(allowsProcessing(db,source,'extraction',after),false)
 }finally{db.close()}
})
