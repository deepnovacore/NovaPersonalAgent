import test from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation,type EvidenceRecord} from '../src/memory-substrate/store.js'
import {SPACE_SOURCE_RECEIPT_CAP} from '../src/memory-substrate/space-source-input.js'
const prefix='personal:fixture:',provider='https://model.invalid|fixture',consumer='model-fingerprint';
const grant={kind:'grant',source_id:'chat',revision:1,provider,allow_upload:true,allow_processing:true};
const fact={kind:'source_fact',source_id:'chat',grant_revision:1,resource_id:'message',source_version:'v1',source_kind:'im',group:'nova-chat',text:'I prefer short replies',relation:'self',occurred_at:new Date().toISOString()};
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


const count=(db:DatabaseSync,sql='SELECT count(*) n FROM memory_evidence')=>Number(db.prepare(sql).get()!.n);
test('syncing is the consent: a phone on another model still grants this desktop\'s own',()=>{
 const {db,apply}=fixture();try{
  apply('grant',{...grant,provider:'https://phone.invalid|other-model'});const saved=apply('fact',fact) as {evidence_id:string};
  assert.ok(memoryOperation(db,'processing_stamp',{ids:[saved.evidence_id],purpose:'extraction',provider:consumer}));
  const {provider:_provider,...bare}=grant;void _provider;apply('grant-bare',{...bare,source_id:'calendar'});
  assert.ok(memoryOperation(db,'processing_stamp',{ids:[(apply('cal',{...fact,source_id:'calendar',resource_id:'event'}) as {evidence_id:string}).evidence_id],purpose:'extraction',provider:consumer}));
 }finally{db.close()}
});
test('calendar and photo facts keep their kind, the group and the phone as provider; a self chat is the user\'s own',()=>{
 const {db,apply}=fixture();try{
  apply('grant',grant);
  const chat=memoryOperation(db,'evidence',{id:(apply('chat',fact) as {evidence_id:string}).evidence_id}) as EvidenceRecord;
  assert.equal(chat.source_kind,'im');assert.equal(chat.source_metadata?.provider,'nova_phone');assert.equal(chat.source_metadata?.chat_id,'nova-chat');
  assert.equal(chat.source_metadata?.sender_id,'self');assert.equal(chat.source_metadata?.recipient_id,'self');
  for(const kind of ['calendar','photo'] as const){
   const saved=apply(kind,{...fact,resource_id:kind+'-1',source_kind:kind,group:kind,relation:'unknown'}) as {evidence_id:string};
   const record=memoryOperation(db,'evidence',{id:saved.evidence_id}) as EvidenceRecord;assert.equal(record.source_kind,kind);assert.equal(record.source_metadata?.chat_id,kind);
   assert.equal(record.trust,'untrusted_external');assert.equal(record.source_metadata?.sender_id,'external');
  }
  assert.throws(()=>apply('mail',{...fact,resource_id:'m',source_kind:'mail'}));
 }finally{db.close()}
});
test('a future time is cut to now and accepted (a future event sends its own time as event_at)',()=>{
 const {db,apply}=fixture();try{
  apply('grant',grant);const later=new Date(Date.now()+7*86400000).toISOString(),before=Date.now();
  const saved=apply('future',{...fact,resource_id:'event',source_kind:'calendar',occurred_at:later,event_at:later}) as {evidence_id:string,retained:boolean};
  assert.equal(saved.retained,true);
  const record=memoryOperation(db,'evidence',{id:saved.evidence_id}) as EvidenceRecord;
  assert.ok(Date.parse(record.observed_at)>=before&&Date.parse(record.observed_at)<=Date.now());
  // A phone clock ahead of this one: its fetch time counts as now, rather than the fact being rejected and lost.
  const ahead=apply('fetched-later',{...fact,resource_id:'late',fetched_at:later}) as {evidence_id:string,retained:boolean};
  assert.equal(ahead.retained,true);
  assert.ok(Date.parse(String((memoryOperation(db,'evidence',{id:ahead.evidence_id}) as EvidenceRecord).retention_until))<=Date.now()+30*86400000);
 }finally{db.close()}
});
test('a new version of a resource retires the old evidence; delete_fact retires the current one',()=>{
 const {db,apply}=fixture();try{
  apply('grant',grant);
  const first=apply('v1',fact) as {evidence_id:string},second=apply('v2',{...fact,source_version:'v2',text:'I prefer long replies'}) as {evidence_id:string};
  assert.notEqual(first.evidence_id,second.evidence_id);
  assert.equal((memoryOperation(db,'evidence',{id:first.evidence_id}) as EvidenceRecord).raw_text,null);
  assert.equal((memoryOperation(db,'evidence',{id:second.evidence_id}) as EvidenceRecord).raw_text,'I prefer long replies');
  assert.deepEqual(apply('drop',{kind:'delete_fact',source_id:'chat',resource_id:'message'}),{resource_id:'message',deleted:true});
  assert.equal((memoryOperation(db,'evidence',{id:second.evidence_id}) as EvidenceRecord).raw_text,null);
  assert.equal(count(db,'SELECT count(*) n FROM space_source_facts WHERE evidence_id IS NOT NULL'),0);
  assert.deepEqual(apply('drop-again',{kind:'delete_fact',source_id:'chat',resource_id:'message'}),{resource_id:'message',deleted:false});
  assert.throws(()=>apply('no-source',{kind:'delete_fact',source_id:'never',resource_id:'message'}),/INVALID_OPERATION/);
 }finally{db.close()}
});
test('receipts older than 31 days are cleared, so the cap counts only live ones',()=>{
 const {db,apply}=fixture();try{
  apply('grant',grant);const actor=String(db.prepare('SELECT scope FROM space_source_receipts').get()!.scope),old=Date.now()-32*86400000;
  const insert=db.prepare('INSERT INTO space_source_receipts VALUES(?,?,?,?,?)');
  db.exec('BEGIN');for(let n=0;n<10000;n++)insert.run(actor,'old-'+n,'h','{}',old);db.exec('COMMIT');
  assert.ok((apply('after-cleanup',fact) as {retained:boolean}).retained);
  assert.equal(count(db,'SELECT count(*) n FROM space_source_receipts'),2);
  db.exec('BEGIN');for(let n=0;n<SPACE_SOURCE_RECEIPT_CAP;n++)insert.run(actor,'live-'+n,'h','{}',Date.now());db.exec('COMMIT');
  assert.throws(()=>apply('over-cap',{...fact,resource_id:'other'}),/INVALID_OPERATION/);
 }finally{db.close()}
});
test('after a source is deleted the phone grants a new source id and its facts are taken again',()=>{
 const {db,apply}=fixture();try{
  apply('grant',{...grant,source_id:'chat-1'});apply('fact',{...fact,source_id:'chat-1'});
  apply('delete',{kind:'delete_source',source_id:'chat-1'});assert.equal(count(db),0);
  assert.throws(()=>apply('reuse',{...grant,source_id:'chat-1',revision:2}),/INVALID_OPERATION/);
  apply('regrant',{...grant,source_id:'chat-2'});
  const saved=apply('refact',{...fact,source_id:'chat-2'}) as {evidence_id:string};
  assert.equal((memoryOperation(db,'evidence',{id:saved.evidence_id}) as EvidenceRecord).raw_text,fact.text);
 }finally{db.close()}
});
test('a batch takes each op on its own: a rejected one is reported, the rest commit',()=>{
 const {db}=fixture();try{
  const results=memoryOperation(db,'space_source_inputs',{prefix,space:'space',sender:'phone',provider,consumer,items:[
   {op_id:'g',input:grant},{op_id:'bad',input:{...fact,grant_revision:9}},{op_id:'malformed',input:{kind:'source_fact'}},{op_id:'f',input:fact}]}) as {op_id:string,error?:string}[];
  assert.deepEqual(results.map(r=>r.error??'ok'),['ok','STORE_INVALID_OPERATION','STORE_INVALID_INPUT','ok']);
  assert.equal(count(db),1);assert.equal(count(db,'SELECT count(*) n FROM space_source_receipts'),2);
 }finally{db.close()}
});
test('forgetting a sender deletes every source it sent, and only its own',()=>{
 const {db,apply}=fixture();try{
  apply('grant',grant);apply('fact',fact);apply('grant-cal',{...grant,source_id:'calendar'});apply('fact-cal',{...fact,source_id:'calendar',resource_id:'e',source_kind:'calendar'});
  apply('other-grant',grant,'tablet');apply('other-fact',fact,'tablet');
  assert.equal(count(db),3);
  assert.deepEqual(memoryOperation(db,'space_source_forget_sender',{prefix,space:'space',sender:'phone'}),{forgotten:2});
  assert.equal(count(db),1);
  assert.deepEqual(memoryOperation(db,'space_source_forget_sender',{prefix,space:'space',sender:'phone'}),{forgotten:0});
  assert.throws(()=>apply('late',{...fact,resource_id:'late'}),/INVALID_OPERATION/);
 }finally{db.close()}
});
