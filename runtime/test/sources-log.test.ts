import test from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'
import {SourcesLogModel,SOURCE_RETENTION_MS,type SourceInputItem,type SourceScope,type SourcesHost} from '../src/ledger-v2/sources-log.js'
import type {LoggedOp,Obj} from '../src/ledger-v2/op-log.js'
import {repoFile} from './support/repo-file.js'

// docs/specs/space-source-sync.md §1.2/§1.4: the desktop reads the `sources` log a phone writes. The ops below follow the
// spec's shapes, as clients/flutter/lib/sync/sources_log.dart writes them.

const now=Date.parse('2026-12-10T12:00:00.000Z'),iso=(ms:number)=>new Date(ms).toISOString()
const grant=(id:string,source='chat-1',revision=1):Obj=>({id,type:'source.grant',source_id:source,revision})
const fact=(id:string,resource:string,options:{source?:string,kind?:string,text?:string,at?:number,version?:string}={}):Obj=>({id,type:'source.fact',source_id:options.source??'chat-1',grant_revision:1,
 resource_id:resource,source_version:options.version??'v1',source_kind:options.kind??'im',group:'nova',text:options.text??'text of '+resource,relation:'self',occurred_at:iso(options.at??now-60000),fetched_at:iso(options.at??now-60000)})
let n=0
const logged=(op:Obj,from='phone',own=false):LoggedOp=>({op:{...op,n:++n,at:iso(now)},from,own})

class RecordingHost implements SourcesHost {
 calls:{scope:SourceScope,items:SourceInputItem[]}[]=[]
 failing=false
 async receiveSourceInputs(scope:SourceScope,items:readonly SourceInputItem[]){if(this.failing)throw Error('personal_memory_unavailable');this.calls.push({scope,items:[...items]})}
}

test('own ops are skipped; others go to memory grouped by sender, in order, as ledger inputs',async()=>{
 const host=new RecordingHost(),model=new SourcesLogModel(host,'space-1',null,()=>now)
 await model.apply([logged(grant('g1')),logged(grant('g2'),'tablet'),logged(fact('f1','m1')),logged(fact('mine','m9'),'mac',true),logged(fact('f2','m2'),'tablet')])
 assert.deepEqual(host.calls.map(c=>[c.scope.sender,c.scope.space,c.items.map(i=>i.opId)]),[['phone','space-1',['g1','f1']],['tablet','space-1',['g2','f2']]])
 assert.deepEqual(host.calls[0]!.items[0]!.input,{kind:'grant',source_id:'chat-1',revision:1,allow_upload:true,allow_processing:true})
 const input=host.calls[0]!.items[1]!.input
 assert.equal(input.kind,'source_fact');assert.equal(input.source_kind,'im');assert.equal(input.group,'nova');assert.equal('type' in input||'id' in input||'n' in input,false)
 assert.deepEqual(model.senders.sort(),['phone','tablet'])
 assert.deepEqual(await model.changes(),[])
})

test('memory not open throws, and the model keeps its state for the retry',async()=>{
 const host=new RecordingHost(),model=new SourcesLogModel(host,'space-1',null,()=>now)
 await model.apply([logged(grant('g1'))])
 const before=structuredClone(model.state)
 host.failing=true
 await assert.rejects(model.apply([logged(fact('f1','m1'))]),/personal_memory_unavailable/)
 // What it published is unchanged; what it was about to hand memory stays held, so a restore can still delete it.
 assert.deepEqual(model.state.senders,before.senders)
 assert.deepEqual(Object.keys(model.state.held.phone['chat-1'].facts),['m1'])
})

test('deletes leave the state, and are what a compaction must erase',async()=>{
 const model=new SourcesLogModel(new RecordingHost(),'space-1',null,()=>now)
 await model.apply([logged(grant('g1')),logged(fact('f1','m1')),logged(fact('f2','m2')),logged(grant('gc','calendar-1')),logged(fact('fc','e1',{source:'calendar-1',kind:'calendar'}))])
 await model.apply([logged({id:'d1',type:'source.delete_fact',source_id:'chat-1',resource_id:'m1'}),logged({id:'d2',type:'source.delete_source',source_id:'calendar-1'})])
 const sources=(model.state.senders as Obj).phone
 assert.deepEqual(Object.keys(sources),['chat-1']);assert.deepEqual(Object.keys(sources['chat-1'].facts),['m2'])
 // The phone's deletes, compacted by this desktop: it holds the whole state, the phone none of it.
 for(const type of ['source.delete_fact','source.delete_source'])assert.equal(model.erasesForeign({type}),true)
 for(const type of ['source.grant','source.fact'])assert.equal(model.erasesForeign({type}),false)
 assert.equal(model.erases(),false)
})

test('only well-formed ops of the four types are valid',()=>{
 const model=new SourcesLogModel(new RecordingHost(),'space-1',null,()=>now)
 assert.ok(model.valid(grant('g1')));assert.ok(model.valid(fact('f1','m1')));assert.ok(model.valid(fact('p','day',{kind:'photo'})))
 assert.ok(model.valid({id:'d',type:'source.delete_fact',source_id:'chat-1',resource_id:'m1'}));assert.ok(model.valid({id:'d',type:'source.delete_source',source_id:'chat-1'}))
 assert.equal(model.valid({...fact('f1','m1'),source_kind:'mail'}),false)
 assert.equal(model.valid({...fact('f1','m1'),text:''}),false)
 assert.equal(model.valid({...grant('g1'),revision:0}),false)
 assert.equal(model.valid({type:'source.grant',source_id:'chat-1',revision:1}),false)
 assert.equal(model.valid({id:'x',type:'derived.card.set'}),false)
})

test('a snapshot drops facts past 30 days; restoring it into memory twice changes nothing the second time',async()=>{
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const prefix='personal:fixture:'
 const host:SourcesHost={async receiveSourceInputs(scope,items){
  const results=memoryOperation(db,'space_source_inputs',{prefix,space:scope.space,sender:scope.sender,provider:'',consumer:'desktop-model',items:items.map(i=>({op_id:i.opId,input:i.input}))}) as {error?:string}[]
  assert.deepEqual(results.filter(r=>r.error),[])
 }}
 try{
  const clock=Date.now(),model=new SourcesLogModel(host,'space-1',null,()=>clock)
  await model.apply([logged(grant('g1')),logged(fact('old','m-old',{at:clock-SOURCE_RETENTION_MS-60000})),logged(fact('new','m-new',{at:clock-60000}))])
  const snapshot=model.snapshot(),facts=(snapshot.senders as Obj).phone['chat-1'].facts
  assert.deepEqual(Object.keys(facts),['m-new']);assert.equal(facts['m-new'].id,'new');assert.equal('n' in facts['m-new'],false)
  const count=()=>Number(db.prepare('SELECT count(*) n FROM memory_evidence').get()!.n),receipts=()=>Number(db.prepare('SELECT count(*) n FROM space_source_receipts').get()!.n)
  const evidence=count(),taken=receipts()
  const fresh=new SourcesLogModel(host,'space-1',null,()=>clock)
  await fresh.restore(JSON.parse(JSON.stringify(snapshot)) as Obj)
  await fresh.restore(JSON.parse(JSON.stringify(snapshot)) as Obj)
  assert.equal(count(),evidence);assert.equal(receipts(),taken)
  assert.deepEqual(fresh.state.senders,snapshot.senders)
 }finally{db.close()}
})

test('a snapshot restored into a desktop that never saw it feeds memory from scratch',async()=>{
 const source=new SourcesLogModel(new RecordingHost(),'space-1',null,()=>now)
 await source.apply([logged(grant('g1')),logged(fact('f2','m2',{at:now-1000})),logged(fact('f1','m1',{at:now-5000}))])
 const host=new RecordingHost(),fresh=new SourcesLogModel(host,'space-1',null,()=>now)
 await fresh.restore(source.snapshot())
 assert.deepEqual(host.calls.map(c=>c.items.map(i=>i.opId)),[['g1','f1','f2']],'the grant first, then facts oldest first')
})

// The ops the phone's writer produces (clients/flutter/test/sync/sources_log_test.dart reads the same file).
const sharedOps=JSON.parse(readFileSync(repoFile('clients/flutter/test/sync/fixtures/sources-ops.json'),'utf8')) as Obj[]

test('the shared fixture: every op the phone writes is valid here and accepted by the ledger',async()=>{
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const rejected:unknown[]=[],taken:string[]=[]
 const host:SourcesHost={async receiveSourceInputs(scope,items){
  const results=memoryOperation(db,'space_source_inputs',{prefix:'personal:fixture:',space:scope.space,sender:scope.sender,provider:'',consumer:'desktop-model',items:items.map(i=>({op_id:i.opId,input:i.input}))}) as {op_id:string,error?:string}[]
  for(const r of results)if(r.error)rejected.push(r);else taken.push(r.op_id)
 }}
 try{
  assert.ok(sharedOps.length>0)
  const model=new SourcesLogModel(host,'space-1',null)
  for(const op of sharedOps)assert.ok(model.valid(op),`valid: ${String(op.type)} ${String(op.id)}`)
  assert.deepEqual(new Set(sharedOps.map(op=>op.type)),new Set(['source.grant','source.fact','source.delete_fact','source.delete_source']))
  await model.apply(sharedOps.map(op=>logged(op)))
  assert.deepEqual(rejected,[]);assert.deepEqual(taken,sharedOps.map(op=>op.id))
 }finally{db.close()}
})
