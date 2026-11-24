import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,rm,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import type {PersonalMemoryResource} from '../src/memory/personal-memory.js'
import type {ProcessingBatch,ProcessingRequest} from '../src/memory-substrate/source-processing.js'
import type {ProfileDraft,ProfileInput} from '../src/personal-agent/profile-warmup.js'

// Real publish path: host -> source-processing agent -> ledger operations. Only the two model calls are fixtures.
test('appends keep the compaction metadata; a compaction runs once per configured-time-zone day and once per manual refresh',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'profile-sequence-')),db=new DatabaseSync(':memory:');initializeMemory(db)
 const prefix='personal:test:',provider='provider',op=(request:ProcessingRequest)=>Promise.resolve(memoryOperation(db,'source_processing',{prefix,provider,...request}))
 let observed=0,compacted=0
 const memory={sourceProcessing:op,sourceProcessingConsumer:()=>provider,
  sourceProcessingObserve:(entries:ProfileInput[])=>{observed++;const doc=entries[0]!.id.replace(/^.*doc/u,''),ref={entry_id:entries[0]!.id,version:entries[0]!.version!};return Promise.resolve({observations:[{kind:'work',text:'Works on sample '+doc,refs:[ref]}],candidates:{work:[{title:'Sample '+doc,text:'Works on sample '+doc+'.',refs:[ref]}],interests:[],keywords:[]},stats:{candidates:1,dedup_dropped:0}})},
  sourceProcessingProfile:(entries:ProfileInput[],_signal:unknown,_authorize:unknown,_modelCall:unknown,_observations:unknown,previous:ProfileDraft|null)=>{compacted++;return Promise.resolve({about:{text:'Portrait '+compacted,refs:[{entry_id:entries[0]!.id,version:entries[0]!.version!}]},work:previous?.work??[],interests:previous?.interests??[]})},
 } as unknown as PersonalMemoryResource
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null})
 const timeZone='Pacific/Auckland',today=()=>new Date().toLocaleDateString('en-CA',{timeZone})
 const revision=()=>Number((db.prepare('SELECT revision FROM processing_profiles WHERE prefix=?').get(prefix) as {revision:number}).revision)
 let n=0
 const add=()=>{const at=new Date().toISOString(),id=prefix+'doc'+ ++n;memoryOperation(db,'append_evidence',{id,source_id:prefix+'s'+n,source_kind:'file',locator:'notes-'+n+'.md',raw_text:'Sample notes '+n+'.',hash:'v'+n,observed_at:at,recorded_at:at,trust:'untrusted_external'});memoryOperation(db,'source_grant',{source_id:prefix+'s'+n,expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:provider,embedding_provider:null,conversation_providers:[]}})}
 const claim=async()=>await op({action:'claim',local_day:today()}) as ProcessingBatch|null
 const run=async(batch:ProcessingBatch)=>{
  const schedule=await host.schedules.ensureSourceProcessing('test'),scheduled=await host.schedules.claimSourceProcessing(schedule.id,batch.id,batch.provider),task=await host.tasks.delegate('scheduled:'+scheduled.run_id,scheduled.input)
  await host.schedules.bindTask(scheduled.run_id,task.id);await op({action:'bind',batch_id:batch.id,task_id:task.id,run_id:scheduled.run_id})
  const grant=host.scheduledAuthority.issue(host.schedules.getRun(scheduled.run_id),task,new AbortController().signal,provider)
  // Tool call ids are unique per call, as a real model run issues them.
  await host.sourceProcessingAgent.call(grant,'read-'+batch.id,{action:'read'});await host.sourceProcessingAgent.call(grant,'compose-'+batch.id,{action:'compose',refs:batch.items});await host.sourceProcessingAgent.call(grant,'finish-'+batch.id,{action:'finish',topics:[]})
  await host.schedules.markFinished(scheduled.run_id,{outcome:'completed',text:'done',evidence_refs:[],published:true})
 }
 try{
  await host.open();await host.command({type:'personal.command',request_id:'timezone',method:'discovery.configure',params:{timezone:timeZone}})
  add();await run((await claim())!)
  assert.equal(compacted,1,'the first profile is a compaction');assert.equal(revision(),1)
  // Two more batches on the same day only append: the compaction metadata survives each append.
  add();await run((await claim())!);add();await run((await claim())!)
  assert.equal(compacted,1,'no rewrite on the same local day');assert.equal(observed,3);assert.equal(revision(),3)
  const stored=()=>JSON.parse(String((db.prepare('SELECT payload_json FROM processing_profiles WHERE prefix=?').get(prefix) as {payload_json:string}).payload_json)) as {synthesis_key?:string;generation_version?:string;appended_since?:number;draft:ProfileDraft}
  assert.ok(stored().synthesis_key&&stored().generation_version,'appends inherit the last compaction');assert.equal(stored().appended_since,2)
  assert.equal(await claim(),null,'nothing is due on the same day without new sources')
  // The configured time zone's midnight passes: the stored compaction day is now yesterday there.
  db.prepare("UPDATE processing_profiles SET payload_json=json_set(payload_json,'$.compacted_day',?) WHERE prefix=?").run('2000-01-01',prefix)
  const daily=await claim();assert.ok(daily?.profile_only,'a due daily compaction gets a batch without a new source event')
  await run(daily);assert.equal(compacted,2);assert.equal(observed,3,'a profile-only batch observes nothing');assert.equal(stored().appended_since,0)
  assert.equal(await claim(),null,'one daily compaction per day')
  // A manual refresh asks for one more compaction, again without a new source.
  await op({action:'refresh'})
  const manual=await claim();assert.ok(manual);await run(manual);assert.equal(compacted,3);assert.ok(observed>=3,'a refresh may re-read sources; re-observed entries dedup by name')
  assert.equal(await claim(),null)
  assert.equal(revision(),5,'three appends... one first compaction, two appends, one daily and one manual compaction')
  assert.deepEqual(stored().draft.work.map(item=>item.title),['Sample 1','Sample 2','Sample 3'],'no candidate was lost')
 }finally{await host.close();db.close();await rm(dir,{recursive:true,force:true})}
})
