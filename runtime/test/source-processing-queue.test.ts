import assert from 'node:assert/strict'
import {test} from 'node:test'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'
import {compactProcessingQueue,type ProcessingBatch,type ProcessingRequest} from '../src/memory-substrate/source-processing.js'

const prefix='personal:test:',provider='provider'
function fixture(){
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const op=(request:ProcessingRequest)=>memoryOperation(db,'source_processing',{prefix,provider,...request})
 const at=new Date().toISOString()
 const add=(id:string,source:string,text='Sample notes.')=>memoryOperation(db,'append_evidence',{id:prefix+id,source_id:prefix+source,source_kind:'file',locator:id+'.md',raw_text:text,hash:'v1',observed_at:at,recorded_at:at,trust:'untrusted_external'})
 const grant=(source:string,revision:number,to=provider)=>memoryOperation(db,'source_grant',{source_id:prefix+source,expected_revision:revision-1,grant:{revision,scope_revision:0,extraction_provider:to,embedding_provider:null,conversation_providers:[]}})
 const rows=()=>db.prepare('SELECT evidence_id,count(*) AS n FROM processing_events GROUP BY evidence_id ORDER BY evidence_id').all().map(row=>({evidence_id:String(row.evidence_id),n:Number(row.n)}))
 const total=()=>Number(db.prepare('SELECT count(*) AS n FROM processing_events').get()!.n)
 return {db,op,add,grant,rows,total}
}

test('the queue holds one row per item however often its source changes, and none for a deleted item',()=>{
 const f=fixture()
 try{
  for(let i=0;i<5;i++)f.add('doc'+i,'s')
  f.grant('s',1);for(let revision=2;revision<=40;revision++)f.grant('s',revision)
  assert.deepEqual(f.rows().map(row=>row.n),[1,1,1,1,1],'forty authorization changes still queue each item once')
  const before=Number(f.db.prepare('SELECT max(seq) AS seq FROM processing_events').get()!.seq)
  f.grant('s',41)
  assert.ok(Number(f.db.prepare('SELECT min(seq) AS seq FROM processing_events').get()!.seq)>before,'a changed item moves behind every cursor')
  f.db.prepare('DELETE FROM memory_evidence WHERE id=?').run(prefix+'doc0')
  assert.deepEqual(f.rows().map(row=>row.evidence_id),[1,2,3,4].map(i=>prefix+'doc'+i))
 }finally{f.db.close()}
})

test('a change log written by an older version is compacted in resumable spans, without replaying or losing work',()=>{
 const f=fixture()
 try{
  f.add('done','s');f.add('changed','s');f.grant('s',1)
  const first=f.op({action:'claim'}) as ProcessingBatch,owner={batch_id:first.id,task_id:'t',run_id:'r'}
  f.op({action:'bind',...owner});f.op({action:'read',batch_id:first.id});f.op({action:'commit',...owner,topics:[]})
  assert.equal(f.op({action:'claim'}),null)
  // Rebuild the old shape: append-only triggers, no item index, many rows per item, rows for items that no longer exist.
  f.db.exec('DROP TRIGGER processing_events_latest; DROP TRIGGER processing_evidence_delete; DROP INDEX processing_events_item; DELETE FROM processing_meta WHERE id=2;')
  const insert=f.db.prepare('INSERT INTO processing_events(prefix,evidence_id) VALUES(?,?)')
  for(let i=0;i<300;i++){insert.run(prefix,prefix+'done');insert.run(prefix,prefix+'gone'+i)}
  const marked=()=>!!f.db.prepare('SELECT 1 FROM processing_meta WHERE id=2').get(),high=()=>Number(f.db.prepare('SELECT max(seq) AS seq FROM processing_events').get()!.seq)
  assert.ok(f.total()>600)
  // Opening the ledger never compacts: a large queue would hold its lock through start-up.
  initializeMemory(f.db);assert.ok(f.total()>600);assert.equal(marked(),false)
  assert.equal(f.db.prepare("SELECT 1 FROM sqlite_master WHERE name='processing_events_item'").get(),undefined,'no index is built over an uncompacted queue')
  // The first span notes the early rows and remembers where it stopped; the queue itself changes only at the end.
  assert.equal(compactProcessingQueue(f.db,200),false);assert.ok(f.total()>600);assert.equal(marked(),false)
  // While the compaction is under way: an item already noted is deleted, one is created and deleted, one arrives late.
  f.db.prepare('DELETE FROM memory_evidence WHERE id=?').run(prefix+'changed')
  f.add('fleeting','s');f.db.prepare('DELETE FROM memory_evidence WHERE id=?').run(prefix+'fleeting')
  f.add('late','s')
  // The rest runs through real claims. A status call never compacts.
  f.op({action:'status'});assert.equal(marked(),false)
  let batch:ProcessingBatch|null=null,claims=0,discarded=0
  while(!marked()){discarded=high();batch=f.op({action:'claim'}) as ProcessingBatch|null;if(++claims>20)assert.fail('compaction does not finish')}
  assert.deepEqual(f.rows(),[{evidence_id:prefix+'done',n:1},{evidence_id:prefix+'late',n:1}],'deleted items stay gone, the late one survives')
  batch??=f.op({action:'claim'}) as ProcessingBatch|null
  assert.deepEqual(batch?.items.map(item=>item.evidence_id),[prefix+'late'],'only unprocessed work is claimed; processed slices are not replayed')
  initializeMemory(f.db);assert.equal(compactProcessingQueue(f.db),true);assert.equal(f.total(),2,'a compacted queue is left alone')
  // The queue now replaces rows, and the sequence never falls back below a discarded one.
  f.grant('s',2);assert.equal(f.total(),2);assert.ok(Number(f.db.prepare('SELECT min(seq) AS seq FROM processing_events').get()!.seq)>discarded)
 }finally{f.db.close()}
})

test('one claim reads past a long stretch of items this provider may not process',()=>{
 const f=fixture()
 try{
  for(let i=0;i<650;i++)f.add('other'+String(i).padStart(4,'0'),'elsewhere')
  f.grant('elsewhere',1,'another-provider')
  f.add('mine','s');f.grant('s',1)
  // The first claim is the warm-up over recent statements; none of these files qualifies, so it falls through to the queue.
  const batch=f.op({action:'claim'}) as ProcessingBatch|null
  assert.deepEqual(batch?.items.map(item=>item.evidence_id),[prefix+'mine'],'651 queued items and one claim')
 }finally{f.db.close()}
})
