import type {PersonalMemoryResource} from '../src/memory/personal-memory.js';
import test from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation,type EvidenceRecord} from '../src/memory-substrate/store.js'
const prefix='personal:fixture:',provider='https://model.invalid|fixture',consumer='model-fingerprint';
const grant={kind:'grant',source_id:'chat',revision:1,provider,allow_upload:true,allow_processing:true};
const fact={kind:'source_fact',source_id:'chat',grant_revision:1,resource_id:'message',source_version:'v1',text:'I prefer short replies',relation:'self',occurred_at:new Date().toISOString()};
function fixture(){const db=new DatabaseSync(':memory:');initializeMemory(db);const apply=(op:string,input:unknown,sender='phone')=>memoryOperation(db,'space_source_input',{prefix,space:'space',sender,op_id:op,provider,consumer,input});return {db,apply}}
test('source admission, source consent and idempotency receipts commit in one Host ledger',()=>{
 const {db,apply}=fixture();try{
  assert.throws(()=>apply('no-consent',fact));
  apply('grant',grant);
  const saved=apply('fact',fact) as {evidence_id:string};assert.ok(saved.evidence_id.startsWith(prefix));
  assert.deepEqual(apply('fact',fact),saved);
  assert.equal(db.prepare('SELECT count(*) n FROM memory_evidence').get()!.n,1);
  assert.throws(()=>apply('fact',{...fact,text:'changed'}),/IDEMPOTENCY/);
  const evidence=memoryOperation(db,'evidence',{id:saved.evidence_id}) as EvidenceRecord;
  assert.equal(evidence.trust,'untrusted_external');assert.equal(evidence.source_metadata?.sender_id,evidence.source_metadata?.recipient_id);
  assert.ok(memoryOperation(db,'processing_stamp',{ids:[saved.evidence_id],purpose:'extraction',provider:consumer}));
  assert.equal(memoryOperation(db,'processing_stamp',{ids:[saved.evidence_id],purpose:'embedding',provider:consumer}),null);
  assert.throws(()=>apply('spoof',{...fact,device:'another-device'}));
  assert.throws(()=>apply('other-device',fact,'other'));
  apply('revoke',{...grant,revision:2,allow_processing:false});
  assert.equal(memoryOperation(db,'processing_stamp',{ids:[saved.evidence_id],purpose:'extraction',provider:consumer}),null);
 }finally{db.close()}
});
test('source deletion fences late outboxes and retention cannot be renewed by replay',()=>{
 const {db,apply}=fixture();try{
  apply('grant',grant);const saved=apply('fact',fact) as {evidence_id:string};
  apply('delete',{kind:'delete_source',source_id:'chat'});
  assert.equal(memoryOperation(db,'evidence',{id:saved.evidence_id}),null);
  assert.throws(()=>apply('late',fact));assert.throws(()=>apply('regrant',{...grant,revision:3}));
  const expired={...fact,source_id:'old',occurred_at:'2020-01-01T00:00:00.000Z'};
  apply('old-grant',{...grant,source_id:'old'});const result=apply('old-fact',expired) as {retained:boolean};assert.equal(result.retained,false);
  assert.equal(db.prepare('SELECT count(*) n FROM memory_evidence').get()!.n,0);
 }finally{db.close()}
});
test('a profile correction from an older client is acknowledged and ignored: nothing is stored or read back',()=>{
 const {db,apply}=fixture();try{
  assert.deepEqual(apply('correction',{kind:'correction',key:'about',value:'I design software',provider}),{ignored:'correction'});
  assert.deepEqual(apply('correction',{kind:'correction',key:'about',value:'I design software',provider}),{ignored:'correction'},'a replay returns the same receipt');
  assert.deepEqual((memoryOperation(db,'space_source_snapshot',{prefix,provider}) as {corrections:unknown}).corrections,{});
  assert.equal(db.prepare('SELECT count(*) n FROM space_source_corrections').get()!.n,0);
  assert.equal(db.prepare('SELECT count(*) n FROM memory_evidence').get()!.n,0);
 }finally{db.close()}
});
test('a correction stored by an earlier version never reaches the model context',()=>{
 const {db}=fixture();try{
  db.prepare('INSERT INTO space_source_corrections VALUES(?,?,?,?)').run(prefix,provider,'about',JSON.stringify({value:'I design software',event_id:'old',sender:'phone'}))
  assert.deepEqual((memoryOperation(db,'space_source_snapshot',{prefix,provider}) as {corrections:unknown}).corrections,{});
 }finally{db.close()}
});

test('invalid source inputs return a bounded code without reflecting private field names',async()=>{
 const {applySpaceSourceInput}=await import('../src/space-host/context-input.js');
 await assert.rejects(applySpaceSourceInput({} as PersonalMemoryResource,{space:'space',sender:'phone',opId:'invalid'},{kind:'correction',key:'about',value:'I design software','private-account-and-secret':'private-text'}),error=>error instanceof Error&&error.message==='invalid_source_input');
});
