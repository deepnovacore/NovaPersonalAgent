import {test} from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'

const prefix='personal:shown:',provider='fixture-provider'
interface Item {evidence_id:string;stamp:string;start:number;end:number}
interface Batch {id:string;items:Item[]}
interface Draft {work:{id?:string;title:string}[]}
interface Ref {entry_id:string;version:string}

function setup(){
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const process=(value:Record<string,unknown>)=>memoryOperation(db,'source_processing',{prefix,provider,...value})
 let revision=0
 /** Adds one file, claims its batch and publishes `titles` as work entries: appended, or as a compaction that replaces the profile. */
 const step=(key:string,titles:string[],mode:'append'|'compact')=>{
  const source_id=prefix+'source:'+key,id=prefix+'e:'+key,now=new Date().toISOString()
  memoryOperation(db,'append_evidence',{id,source_id,source_kind:'file',locator:key,raw_text:'Synthetic notes '+key,hash:key,observed_at:now,recorded_at:now,trust:'untrusted_external'})
  memoryOperation(db,'source_grant',{source_id,expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:provider,embedding_provider:null,conversation_providers:[]}})
  const batch=process({action:'claim'}) as Batch,owner={batch_id:batch.id,task_id:'task:'+batch.id,run_id:'run:'+batch.id}
  process({action:'bind',...owner});process({action:'read',batch_id:batch.id})
  // A claim may hand out a compaction batch first; cite what the claimed batch holds.
  const read=process({action:'evidence',refs:batch.items,...owner}) as {items:{evidence_id:string;version:string}[]}
  const ref:Ref={entry_id:read.items[0]!.evidence_id,version:read.items[0]!.version}
  const context=mode==='compact'?process({action:'profile_context',...owner}) as {key:string}:null
  const draft={about:{text:'Synthetic portrait.',refs:[ref]},work:titles.map(title=>({title,text:'Synthetic work '+title,refs:[ref]})),interests:[]}
  const result=process({action:'publish',...owner,expected_revision:revision,draft,refs:batch.items,...(context?{profile_context_key:context.key}:{profile_mode:'append'})}) as {applied:boolean;revision:number}
  assert.equal(result.applied,true);revision=result.revision
  process({action:'commit',...owner,topics:[]})
 }
 const shown=()=>(process({action:'products',presentation:true}) as {draft:Draft|null}).draft?.work.map(item=>item.title)??[]
 const stored=()=>(process({action:'profile'}) as {draft:Draft|null}).draft?.work.map(item=>item.title)??[]
 const history=()=>(process({action:'products',presentation:true}) as {history:unknown[]}).history.length
 return {db,process,step,shown,stored,history}
}
const titles=(tag:string,count:number)=>Array.from({length:count},(_,index)=>`${tag} ${index+1}`)

test('appends past the cap stay behind the last compacted profile until the next compaction',()=>{
 const {db,step,shown,stored,history}=setup()
 try{
  step('a',titles('First',6),'compact')
  assert.deepEqual(shown(),titles('First',6))
  const archived=history()
  for(const key of ['b','c','d'])step(key,titles('Appended '+key,3),'append')
  // The generator and the next compaction see every stored entry; the profile shown and archived does not move.
  assert.equal(stored().length,15)
  assert.deepEqual(shown(),titles('First',6))
  assert.equal(history(),archived)
  // The compaction decides: some appended entries enter, others are dropped or merged.
  step('e',[...titles('First',4),'Appended b 1','Appended d 2'],'compact')
  assert.deepEqual(shown(),[...titles('First',4),'Appended b 1','Appended d 2'])
  assert.equal(history(),archived+1)
 }finally{db.close()}
})

test('a profile never compacted shows its newest entries within the cap; its first compaction then holds',()=>{
 const {db,step,shown}=setup()
 try{
  step('a',titles('Early',4),'append')
  assert.deepEqual(shown(),titles('Early',4))
  step('b',titles('Later',4),'append')
  assert.deepEqual(shown(),[...titles('Early',4).slice(2),...titles('Later',4)])
  step('c',titles('Kept',5),'compact')
  step('d',titles('After',3),'append')
  assert.deepEqual(shown(),titles('Kept',5))
 }finally{db.close()}
})

test('a compacted profile stored before shown entries were recorded freezes what it showed at its next append',()=>{
 const {db,step,shown}=setup()
 try{
  step('a',titles('First',6),'compact')
  db.prepare("UPDATE processing_profiles SET payload_json=json_remove(payload_json,'$.shown_ids')").run()
  step('b',titles('Appended',3),'append')
  step('c',titles('More',3),'append')
  assert.deepEqual(shown(),titles('First',6))
 }finally{db.close()}
})

test('an appended entry that takes the id of a withdrawn shown entry stays hidden until the next compaction',()=>{
 const {db,step,shown}=setup()
 try{
  step('a',['Orchard'],'compact')
  step('b',titles('Other',2),'append')
  assert.deepEqual(shown(),['Orchard'])
  // Withdrawing the only source of the shown entry frees its id.
  memoryOperation(db,'source_grant',{source_id:prefix+'source:a',expected_revision:1,grant:{revision:2,scope_revision:0,extraction_provider:null,embedding_provider:null,conversation_providers:[]}})
  assert.deepEqual(shown(),[])
  step('c',['Orchard'],'append')
  assert.deepEqual(shown(),[])
 }finally{db.close()}
})

test('a profile never compacted fills its caps from the entries still readable after one is forgotten',()=>{
 const {db,process,step,shown}=setup()
 try{
  step('a',titles('Entry',8),'append')
  process({action:'profile.suppress',section:'work',names:['Entry 8']})
  assert.deepEqual(shown(),titles('Entry',8).slice(1,7))
 }finally{db.close()}
})
