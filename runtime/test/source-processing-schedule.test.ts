import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,rm,realpath,readFile,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import type {PersonalMemoryResource} from '../src/memory/personal-memory.js'
import type {ProcessingBatch,ProcessingRequest} from '../src/memory-substrate/source-processing.js'

const pipelinePrefix='personal:test:',pipelineProvider='provider'
function pipelineFixture(dir:string,extra:()=>Record<string,unknown>=()=>({})){
 const db=new DatabaseSync(join(dir,'ledger.sqlite'));initializeMemory(db)
 const op=(request:ProcessingRequest)=>Promise.resolve(memoryOperation(db,'source_processing',{prefix:pipelinePrefix,provider:pipelineProvider,...request}))
 let consumer=pipelineProvider
 // One stable resource: the host treats a new memory object as a changed authorization context.
 let resource:PersonalMemoryResource|undefined
 const memory=()=>resource??=({sourceProcessing:op,sourceProcessingConsumer:()=>consumer,...extra()}) as unknown as PersonalMemoryResource
 const make=()=>new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory,pool:new SuggestionPool(),evidence:()=>null})
 let n=0
 const add=()=>{const at=new Date().toISOString(),id=pipelinePrefix+'e:'+ ++n,source_id=pipelinePrefix+'s:'+n;memoryOperation(db,'append_evidence',{id,source_id,source_kind:'file',locator:'notes-'+n+'.md',raw_text:'Sample notes '+n+'.',hash:'v'+n,observed_at:at,recorded_at:at,trust:'untrusted_external'});memoryOperation(db,'source_grant',{source_id,expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:pipelineProvider,embedding_provider:null,conversation_providers:[]}});return id}
 const ended=(host:PersonalAgentHost)=>host.sourceProcessingAgent.job.runs().filter(run=>run.ended_at)
 const settled=async(host:PersonalAgentHost,count:number)=>{const end=Date.now()+15000;while(Date.now()<end&&ended(host).length<count)await new Promise(r=>setTimeout(r,10));await host.sourceProcessingAgent.idle()}
 return {db,op,make,add,settled,ended,revoke:()=>{consumer='changed'}}
}

test('a source change runs its batch through the pipeline with no task, conversation, feed item or message',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-pipeline-')),f=pipelineFixture(dir);let host=f.make()
 try{
  await host.open();assert.equal(f.ended(host).length,0)
  f.add();await host.sourceChanged({revision:1,phase:'ready'});await f.settled(host,1)
  const first=f.ended(host)
  assert.equal(first.length,1);assert.equal(first[0]!.outcome,'completed',host.sourceProcessingAgent.lastFailure??'')
  assert.equal((await f.op({action:'status'}) as {completed_batches:number}).completed_batches,1)
  // The next batch in the same host completes too: nothing from the first run is left holding the rule.
  f.add();await host.sourceChanged({revision:2,phase:'ready'});await f.settled(host,2)
  assert.deepEqual(f.ended(host).map(run=>run.outcome),['completed','completed'])
  assert.equal(host.sourceProcessingAgent.job.activeRuns().length,0);assert.deepEqual(host.schedules.list(),[],'no schedule rule stands in for the job');assert.equal(host.schedules.terminalRuns().length,0);assert.equal(host.tasks.list().length,0);assert.equal(host.snapshot().tasks.length,0);assert.equal(host.snapshot().feed.length,0)
  assert.equal(host.conversationSnapshot().messages.length,0)
  assert.equal(host.sourceProcessingAgent.profileSnapshot().processing.length,2)
  await host.close();host=f.make();await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle()
  assert.equal(f.ended(host).length,2,'a restart with nothing new starts nothing');assert.equal(host.tasks.list().length,0)
 }finally{await host.close();f.db.close();await rm(dir,{recursive:true,force:true})}
})

test('a batch claimed under another recipe fails its run, is retired and backs off',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-recipe-')),f=pipelineFixture(dir),host=f.make()
 try{
  await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle();f.add()
  const batch=await f.op({action:'claim'}) as ProcessingBatch
  const run=await host.sourceProcessingAgent.runBatch({...batch,provider:'recipe-before-upgrade'})
  assert.equal(run.outcome,'failed');assert.equal(host.sourceProcessingAgent.lastFailure,'processing_recipe_changed')
  const status=await f.op({action:'status'}) as {active_batch:ProcessingBatch|null;completed_batches:number}
  assert.equal(status.active_batch,null);assert.equal(status.completed_batches,0)
  assert.equal(host.sourceProcessingAgent.job.failures,1);assert.equal(host.sourceProcessingAgent.job.ready(),false)
  // Backoff holds the next claim; the sources are still there for the attempt after it.
  await host.scheduledTaskTick();await host.sourceProcessingAgent.idle();assert.equal(f.ended(host).length,1)
 }finally{await host.close();f.db.close();await rm(dir,{recursive:true,force:true})}
})

test('authorization changed mid-batch publishes nothing, fails the run and leaves user schedules running',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-revoked-'))
 let published=0
 const f=pipelineFixture(dir,()=>({sourceProcessingObserve:(entries:{id:string;version:string}[])=>{f.revoke();return Promise.resolve({observations:[{kind:'work',text:'Works on samples',refs:[{entry_id:entries[0]!.id,version:entries[0]!.version}]}],candidates:{work:[],interests:[],keywords:[]},stats:{candidates:0,dedup_dropped:0}})},sourceProcessingProfile:()=>{published++;return Promise.resolve({about:null,work:[],interests:[]})}})),host=f.make()
 try{
  await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle();f.add()
  const run=await host.sourceProcessingAgent.runBatch((await f.op({action:'claim'}) as ProcessingBatch))
  assert.equal(run.outcome,'failed');assert.equal(host.sourceProcessingAgent.lastFailure,'processing_context_unavailable')
  assert.equal(published,0);assert.equal(f.db.prepare('SELECT count(*) AS n FROM processing_profiles').get()!.n,0)
  const context={todos:true,goals:false,tasks:false,memory:false,knowledge:false,messages:false,search:false}
  const mine=await host.schedules.create('mine',{title:'Review',goal:'Review priorities',acceptance:['State priorities'],rule:{kind:'daily',timezone:'UTC',time:'10:00'},context},{user_scope:'test',source:'ui',origin_ref:'ui:create',source_refs:[],allowed_context:context})
  const manual=await host.schedules.runNow('run',mine.id,1);await host.scheduledTaskTick()
  assert.ok(host.schedules.getRun(manual.run_id).task_id,'an ordinary schedule is still reconciled')
 }finally{await host.close();f.db.close();await rm(dir,{recursive:true,force:true})}
})

test('a batch committed before its run was recorded recovers as a success',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-recover-')),f=pipelineFixture(dir);let host=f.make()
 try{
  await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle();f.add()
  // The ledger commit landed, the process stopped before the run was marked finished.
  const first=await f.op({action:'claim'}) as ProcessingBatch
  const committed=await host.sourceProcessingAgent.job.start(first.id,first.provider),owner={batch_id:first.id,task_id:'pipeline:'+committed.run_id,run_id:committed.run_id}
  await f.op({action:'bind',...owner});await f.op({action:'read',batch_id:first.id});await f.op({action:'commit',...owner,topics:[]})
  await host.close();host=f.make();await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle()
  assert.equal(host.sourceProcessingAgent.job.getRun(committed.run_id).outcome,'completed')
  assert.equal(host.sourceProcessingAgent.job.failures,0,'a lost receipt is not a failure and does not back off')
 }finally{await host.close();f.db.close();await rm(dir,{recursive:true,force:true})}
})

test('what an older version left under the built-in schedule rule is cleared on start: rule, runs, bound task and batch',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-legacy-')),f=pipelineFixture(dir);let host=f.make()
 try{
  await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle();f.add()
  const context={todos:false,goals:false,tasks:false,memory:false,knowledge:false,messages:false,search:false}
  const mine=await host.schedules.create('mine',{title:'Review',goal:'Review priorities',acceptance:['State priorities'],rule:{kind:'daily',timezone:'UTC',time:'10:00'},context},{user_scope:'test',source:'ui',origin_ref:'ui:create',source_refs:[],allowed_context:context})
  const batch=await f.op({action:'claim'}) as ProcessingBatch,ruleId='builtin-source-0123',runId='legacy-run'
  const input={execution_route:'nova' as const,conversation_id:'schedule:'+ruleId,conversation_generation:0,goal:'Process sources',acceptance:['Processed'],origin_ref:'schedule-run:'+runId,trigger:{kind:'schedule' as const,schedule_id:ruleId,run_id:runId,definition_revision:1,definition_hash:'0'.repeat(64)}}
  const task=await host.tasks.delegate('scheduled:'+runId,input)
  await f.op({action:'bind',batch_id:batch.id,task_id:task.id,run_id:runId});await host.tasks.recoveryWait(task.id,'task_origin_unavailable')
  // A client had taken the task over: it still ends.
  const waiting=host.tasks.get(task.id);await host.tasks.control('take',{task_id:task.id,goal_revision:waiting.goal_revision,control_revision:waiting.control_revision},{kind:'nova'},{kind:'user',client_id:'desk'})
  await host.close()
  const path=join(dir,'personal.json.schedules.json'),state=JSON.parse(await readFile(path,'utf8')) as {items:Record<string,unknown>[];runs:Record<string,unknown>[]}
  const rule={...state.items[0]!,id:ruleId,title:'资料增量整理',next_slot:null,authority:{user_scope:'test',source:'builtin',origin_ref:'builtin:source-processing',source_refs:[],allowed_context:context},processing:{failures:0,next_attempt:new Date().toISOString()}}
  state.items.push(rule);state.runs.push({processing:{batch_id:batch.id,recipe:batch.provider,attempts:[],exhausted:false,calls:[]},run_id:runId,schedule_id:ruleId,definition_revision:1,definition_hash:'0'.repeat(64),definition:{title:'资料增量整理',goal:'Process sources',acceptance:['Processed'],rule:{kind:'daily',timezone:'UTC',time:'00:00'},context},authority:rule.authority,slot:null,trigger:'scheduled',claimed_at:new Date().toISOString(),input,stage:'bound',task_id:task.id,prepared_namespace:null,terminal_summary:null})
  await writeFile(path,JSON.stringify(state))
  host=f.make();await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle()
  assert.deepEqual(host.schedules.list().map(item=>item.id),[mine.id]);assert.equal(host.schedules.findRun(runId),null)
  assert.equal(host.tasks.get(task.id).phase,'cancelled');assert.equal(host.tasks.get(task.id).pending_delivery,undefined)
  assert.equal(host.snapshot().conversations.items.some(item=>item.id==='schedule:'+ruleId),false)
  // The batch the old task held is released and its source is processed by the job.
  await f.settled(host,1)
  assert.equal(f.ended(host)[0]!.outcome,'completed',host.sourceProcessingAgent.lastFailure??'')
  assert.equal((await f.op({action:'status'}) as {active_batch:ProcessingBatch|null}).active_batch,null)
  await host.flushNotifications();assert.equal(host.conversationSnapshot().messages.length,0)
 }finally{await host.close();f.db.close();await rm(dir,{recursive:true,force:true})}
})

test('one batch at a time: a second caller is refused while a batch is in flight, and a closed agent admits nothing',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-single-'));let release!:()=>void;const held=new Promise<void>(resolve=>{release=resolve})
 const f=pipelineFixture(dir,()=>({sourceProcessingProfile:async()=>{await held;return {about:null,work:[],interests:[]}}})),host=f.make()
 try{
  await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle();f.add()
  const batch=await f.op({action:'claim'}) as ProcessingBatch,first=host.sourceProcessingAgent.runBatch(batch)
  await assert.rejects(host.sourceProcessingAgent.runBatch(batch),/processing_busy/)
  // Closing aborts the batch in flight and waits for it; nothing is published after the abort.
  const closing=host.sourceProcessingAgent.close();release();await closing
  // Shutdown says nothing about the batch: the run is cancelled and nothing backs off.
  assert.equal((await first).outcome,'cancelled');assert.equal(host.sourceProcessingAgent.job.failures,0)
  assert.equal(f.db.prepare('SELECT count(*) AS n FROM processing_profiles').get()!.n,0)
  await assert.rejects(host.sourceProcessingAgent.runBatch(batch),/processing_busy/)
 }finally{await host.close();f.db.close();await rm(dir,{recursive:true,force:true})}
})

test('a run left active by a stopped process fails on the next start without surfacing anything',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-restart-')),f=pipelineFixture(dir);let host=f.make()
 try{
  await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle();f.add()
  const batch=await f.op({action:'claim'}) as ProcessingBatch
  const run=await host.sourceProcessingAgent.job.start(batch.id,batch.provider),owner={batch_id:batch.id,task_id:'pipeline:'+run.run_id,run_id:run.run_id}
  await f.op({action:'bind',...owner})
  await host.close();host=f.make();await host.open();await host.scheduledTaskTick();await host.sourceProcessingAgent.idle()
  assert.equal(host.sourceProcessingAgent.job.getRun(run.run_id).outcome,'failed')
  assert.equal((await f.op({action:'status'}) as {active_batch:ProcessingBatch|null}).active_batch,null)
  await host.flushNotifications()
  assert.equal(host.tasks.list().length,0);assert.equal(host.snapshot().tasks.length,0);assert.equal(host.conversationSnapshot().messages.length,0)
  assert.equal(host.sourceProcessingAgent.profileSnapshot().processing.length,1)
 }finally{await host.close();f.db.close();await rm(dir,{recursive:true,force:true})}
})


import {profileSourceInput} from '../src/memory-substrate/profile-source-input.js'
test('shared source mapping preserves addressed author and reply context with a hashed account id',()=>{
 const input=profileSourceInput({id:'e',hash:'v',raw_text:'帮我验证接口',observed_at:new Date().toISOString(),source_kind:'im',source_id:'s',source_metadata:{sender_id:'colleague',sender_name:'陈宁',recipient_id:'my-open-id',account_id:'local-account-hash',mention:'direct',mention_ids:['my-open-id'],recipient_ids:['my-open-id'],thread_id:'thread',message_id:'message',parent_id:'parent'}})
 assert.equal(input.source?.relation,'addressed');assert.notEqual(input.source?.sender_id,'self');assert.equal(input.source?.sender_name,'陈宁');assert.deepEqual(input.source?.mention_ids,['self']);assert.deepEqual(input.source?.recipient_ids,['self']);assert.ok(input.source?.parent_id);assert.ok(input.source?.thread_id)
})

test('profile input tells the author, a direct request and another participant apart',()=>{
 const make=(sender:string,mention:'direct'|'none')=>profileSourceInput({id:'e'+sender,hash:'v',raw_text:'先把版本锁定',observed_at:new Date().toISOString(),source_kind:'im',source_id:'s',source_metadata:{sender_id:sender,sender_name:sender,recipient_id:'me',account_id:'acct',mention,mention_ids:mention==='direct'?['me']:[],thread_id:'t',message_id:'m'+sender}})
 const own=make('me','none'),direct=make('colleague','direct'),other=make('colleague','none')
 assert.deepEqual([own,direct,other].map(item=>item.source?.relation),['self','addressed','participant'])
 assert.equal(own.source?.sender_id,'self');assert.notEqual(other.source?.sender_id,'self');assert.equal(other.source?.document,'会话中他人的发言')
})

test('host projects shared profile and suggestions while legacy generators stay idle',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'shared-profile-')),db=new DatabaseSync(':memory:');initializeMemory(db)
 const prefix='personal:test:',provider='provider',op=(request:ProcessingRequest)=>Promise.resolve(memoryOperation(db,'source_processing',{prefix,provider,...request}))
 const at=new Date().toISOString(),evidence=prefix+'e';memoryOperation(db,'append_evidence',{id:evidence,source_id:prefix+'s',source_kind:'file',locator:'plan.md',raw_text:'Review the interface.',hash:'v1',observed_at:at,recorded_at:at,trust:'untrusted_external'});memoryOperation(db,'source_grant',{source_id:prefix+'s',expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:provider,embedding_provider:null,conversation_providers:[]}})
 const batch=await op({action:'claim'}) as ProcessingBatch,owner={batch_id:batch.id,task_id:'fixture',run_id:'fixture'};await op({action:'bind',...owner});await op({action:'read',batch_id:batch.id})
 const refs=[{entry_id:evidence,version:'v1'}]
 await op({action:'publish',...owner,expected_revision:0,draft:{about:{text:'Shared profile',refs},work:[],interests:[]},refs:batch.items,products:{projects:[],suggestions:[{id:'review',kind:'idea',title:'Review interface',body:'Review the interface.',project_id:null,todo_id:null,due:null,refs},{id:'act',kind:'action',title:'Send the report',body:'Send it.',project_id:null,todo_id:null,due:null,refs}]}})
 await op({action:'commit',...owner,topics:[]})
 let legacy=0
 const memory={sourceProcessing:op,sourceProcessingConsumer:()=>provider} as unknown as PersonalMemoryResource
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,generateProfile:()=>{legacy++;return Promise.resolve({about:null,work:[],interests:[]})}})
 try{await host.open();await host.refreshMemory();assert.equal(host.snapshot().profile_preparation.draft?.about?.text,'Shared profile');assert.deepEqual(host.snapshot().derived_understanding.suggestions.map(item=>item.id),['review'],'an action suggestion is no longer surfaced as a todo');await host.profileWarmup.refresh(true);assert.equal(legacy,0)
 const adopt=await host.command({type:'personal.command',request_id:'adopt-one',method:'understanding.adopt',params:{id:'review'}}) as {ok:boolean};assert.equal(adopt.ok,true);assert.equal(host.snapshot().life.ideas.length,1);assert.deepEqual(host.snapshot().life.ideas[0]?.provenance_refs,[evidence]);assert.equal(host.snapshot().derived_understanding.suggestions.length,0)
 await host.command({type:'personal.command',request_id:'adopt-two',method:'understanding.adopt',params:{id:'review'}});assert.equal(host.snapshot().life.ideas.length,1)
 const action=await host.command({type:'personal.command',request_id:'adopt-action',method:'understanding.adopt',params:{id:'act'}}) as {ok:boolean};assert.equal(action.ok,false);assert.equal(host.snapshot().life.todos.length,0)}finally{await host.close();db.close();await rm(dir,{recursive:true,force:true})}
})


test('host startup does not wait for optional background maintenance',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-startup-'))
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 let release!:()=>void,started=false;const blocked=new Promise<void>(resolve=>{release=resolve})
 host.scheduledTaskTick=async()=>{started=true;await blocked}
 const opening=host.open();let timer:ReturnType<typeof setTimeout>|undefined
 try{assert.equal(await Promise.race([opening.then(()=>true),new Promise<boolean>(resolve=>{timer=setTimeout(()=>resolve(false),10000)})]),true);assert.equal(started,true)}
 finally{clearTimeout(timer);release();await opening;await host.close();await rm(dir,{recursive:true,force:true})}
})

test('compose deduplicates restored references across slices of one long document',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-slices-')),db=new DatabaseSync(':memory:');initializeMemory(db)
 const prefix='personal:test:',provider='provider',op=(request:ProcessingRequest)=>Promise.resolve(memoryOperation(db,'source_processing',{prefix,provider,...request}))
 let memory:PersonalMemoryResource|undefined
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null})
 try{
  await host.open();await host.scheduledTaskTick()
  const at=new Date().toISOString(),id=prefix+'long'
  memoryOperation(db,'append_evidence',{id,source_id:prefix+'s',source_kind:'file',locator:'project-notes.md',raw_text:'Long-term project research. '.repeat(550),hash:'v1',observed_at:at,recorded_at:at,trust:'untrusted_external'})
  memoryOperation(db,'source_grant',{source_id:prefix+'s',expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:provider,embedding_provider:null,conversation_providers:[]}})
  const batch=await op({action:'claim'}) as ProcessingBatch
  assert.equal(batch.items.length,4)
  let stored:{refs:unknown[]}[]=[]
  memory={sourceProcessing:(request:ProcessingRequest)=>{if(request.action==='observe')stored=request.observations;return op(request)},sourceProcessingConsumer:()=>provider,
   sourceProcessingObserve:()=>Promise.resolve({observations:[{kind:'work',text:'Long-term project research',refs:Array.from({length:3},()=>({entry_id:id,version:'v1'}))}],candidates:{work:[],interests:[],keywords:[]},stats:{candidates:0,dedup_dropped:0}}),
   sourceProcessingProfile:()=>Promise.resolve({about:{text:'Long-term project research',refs:[{entry_id:id,version:'v1'}]},work:[],interests:[]})} as unknown as PersonalMemoryResource
  const run=await host.sourceProcessingAgent.runBatch(batch)
  assert.equal(run.outcome,'completed',host.sourceProcessingAgent.lastFailure??'')
  assert.equal(stored.length,1)
  assert.deepEqual(stored[0]!.refs,batch.items)
 }finally{await host.close();db.close();await rm(dir,{recursive:true,force:true})}
})

test('profile rule migration reuses observations and products without regenerating either',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-profile-rewrite-')),db=new DatabaseSync(':memory:');initializeMemory(db)
 const prefix='personal:test:',provider='provider',op=(request:ProcessingRequest)=>Promise.resolve(memoryOperation(db,'source_processing',{prefix,provider,...request}))
 let memory:PersonalMemoryResource|undefined
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null})
 try{
  await host.open();await host.scheduledTaskTick()
  const at=new Date().toISOString(),id=prefix+'project',refs=[{entry_id:id,version:'v1'}]
  memoryOperation(db,'append_evidence',{id,source_id:prefix+'s',source_kind:'file',locator:'project.md',raw_text:'I lead Orchard. Review the prototype.',hash:'v1',observed_at:at,recorded_at:at,trust:'untrusted_external'})
  memoryOperation(db,'source_grant',{source_id:prefix+'s',expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:provider,embedding_provider:null,conversation_providers:[]}})
  const initial=await op({action:'claim'}) as ProcessingBatch,owner={batch_id:initial.id,task_id:'fixture',run_id:'fixture'}
  await op({action:'bind',...owner});await op({action:'read',batch_id:initial.id});await op({action:'observe',...owner,refs:initial.items,observations:[{kind:'work',text:'Leads Orchard',refs:initial.items}]})
  const context=await op({action:'profile_context',...owner}) as {key:string;refs:ProcessingBatch['items']}
  const products={projects:[],suggestions:[{id:'prototype',kind:'action' as const,title:'Review prototype',body:'Review the prototype.',project_id:null,todo_id:null,due:null,refs}]}
  await op({action:'publish',...owner,expected_revision:0,profile_context_key:context.key,refs:context.refs,draft:{about:{text:'Old portrait',refs},work:[],interests:[]},products});await op({action:'commit',...owner,topics:[]})
  db.prepare("UPDATE processing_profiles SET payload_json=json_remove(payload_json,'$.generation_version')").run()
  const batch=await op({action:'claim'}) as ProcessingBatch
  let generated=0
  memory={sourceProcessing:op,sourceProcessingConsumer:()=>provider,
   sourceProcessingProducts:()=>{throw Error('unchanged products must not regenerate')},sourceProcessingObserve:()=>{throw Error('unchanged observations must not regenerate')},
   sourceProcessingProfile:(_entries:unknown,_signal:unknown,_authorize:unknown,_modelCall:unknown,observations:unknown[])=>{generated++;assert.equal(observations.length,1);return Promise.resolve({about:{text:'Rewritten portrait',refs},work:[],interests:[]})}} as unknown as PersonalMemoryResource
  assert.equal((await host.sourceProcessingAgent.runBatch(batch)).outcome,'completed',host.sourceProcessingAgent.lastFailure??'')
  assert.equal(generated,1)
  const snapshot=await op({action:'products'}) as {draft:{about:{text:string}};suggestions:unknown[]}
  assert.equal(snapshot.draft.about.text,'Rewritten portrait');assert.deepEqual(snapshot.suggestions,products.suggestions)
  assert.equal(await op({action:'claim'}),null)
 }finally{await host.close();db.close();await rm(dir,{recursive:true,force:true})}
})


test('saved observations cannot commit a batch whose Profile publication failed',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-publish-failed-')),db=new DatabaseSync(':memory:');initializeMemory(db)
 const prefix='personal:test:',provider='provider',op=(request:ProcessingRequest)=>Promise.resolve(memoryOperation(db,'source_processing',{prefix,provider,...request}))
 let memory:PersonalMemoryResource|undefined
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null})
 try{
  await host.open();await host.scheduledTaskTick()
  const at=new Date().toISOString(),id=prefix+'project'
  memoryOperation(db,'append_evidence',{id,source_id:prefix+'s',source_kind:'conversation',locator:'project',raw_text:'I develop Orchard.',hash:'v1',observed_at:at,recorded_at:at,trust:'trusted_user'})
  memoryOperation(db,'source_grant',{source_id:prefix+'s',expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:provider,embedding_provider:null,conversation_providers:[]}})
  const batch=await op({action:'claim'}) as ProcessingBatch
  memory={sourceProcessing:op,sourceProcessingConsumer:()=>provider,sourceProcessingObserve:()=>Promise.resolve({observations:[{kind:'work',text:'Develops Orchard',refs:[{entry_id:id,version:'v1'}]}],candidates:{work:[],interests:[],keywords:[]},stats:{candidates:0,dedup_dropped:0}}),sourceProcessingProfile:()=>{throw new DOMException('Model timed out','TimeoutError')}} as unknown as PersonalMemoryResource
  const run=await host.sourceProcessingAgent.runBatch(batch)
  assert.equal(run.outcome,'failed');assert.match(host.sourceProcessingAgent.lastFailure??'',/timed out/iu)
  const state=await op({action:'batch',batch_id:batch.id}) as {observed:boolean;published?:boolean;batch:ProcessingBatch}
  assert.equal(state.observed,true);assert.equal(state.published,false);assert.notEqual(state.batch.status,'completed')
  assert.equal((await op({action:'status'}) as {completed_batches:number}).completed_batches,0)
 }finally{await host.close();db.close();await rm(dir,{recursive:true,force:true})}
})

// 12-15: a trickle of incoming messages is organized at most once per window, or sooner once enough have piled up; a
// backlog drains at full speed and anything the user wrote or asked for is not held.
test('incoming messages trickle in: organized once per window or once enough pile up, never one batch each',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-cadence-'))
 const {SOURCE_PROCESSING_CADENCE}=await import('../src/personal-agent/source-processing-agent.js')
 let clock=Date.parse('2026-12-15T09:00:00Z')
 const f=pipelineFixture(dir)
 let resource:PersonalMemoryResource|undefined
 const memory=()=>resource??=({sourceProcessing:(request:ProcessingRequest)=>f.op(request),sourceProcessingConsumer:()=>pipelineProvider}) as unknown as PersonalMemoryResource
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory,pool:new SuggestionPool(),evidence:()=>null,now:()=>new Date(clock)})
 // Messages you wrote yourself are organized; another chat's chatter is not, but still counts as a change.
 const source_id=pipelinePrefix+'chat:team';let n=0
 const message=(self=true)=>{const at=new Date(clock).toISOString();n++
  memoryOperation(f.db,'append_evidence',{id:pipelinePrefix+'e:m'+n,source_id,source_kind:'im',locator:'chat://message/m'+n,raw_text:'Message '+n,hash:'m'+n,observed_at:at,recorded_at:at,trust:'untrusted_external',source_metadata:{provider:'feishu',sender_type:'user',sender_id:self?'ou_self':'ou_other',account_id:'a',recipient_id:'ou_self',chat_id:'oc',message_id:'m'+n,mention:'none'}})}
 const pending=async()=>(await f.op({action:'status'}) as {pending_changes:number}).pending_changes
 const batches=()=>f.ended(host).filter(run=>run.outcome==='completed').length
 // A round runs until the queue is empty: each tick admits at most one batch.
 const settle=async()=>{for(let i=0;i<40;i++){await host.sourceProcessingAgent.tick();await host.sourceProcessingAgent.idle()}}
 try{
  memoryOperation(f.db,'source_grant',{source_id,expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:pipelineProvider,embedding_provider:null,conversation_providers:[]}})
  await host.open()
  // Catching up after a start: what is waiting is organized right away, to the end of the queue.
  for(let i=0;i<20;i++)message()
  await settle();assert.equal(await pending(),0,'a start catches up at once');const caught=batches();assert.ok(caught>=3,'twenty messages fill several batches')
  // A few messages a minute apart: held, and nothing is organized.
  for(let i=0;i<5;i++){clock+=60_000;message();await settle()}
  assert.equal(batches(),caught,'a trickle waits for the window');assert.equal(await pending(),5)
  // Once the window has passed, what waited is organized in one go.
  clock+=SOURCE_PROCESSING_CADENCE.windowMs;await settle()
  assert.equal(batches(),caught+1,'five held messages make one batch');assert.equal(await pending(),0)
  // Inside the next window: one short of the threshold waits, the threshold does not.
  for(let i=0;i<SOURCE_PROCESSING_CADENCE.pendingChanges-1;i++)message(false)
  clock+=60_000;await settle();assert.equal(await pending(),SOURCE_PROCESSING_CADENCE.pendingChanges-1,'one short of the threshold waits')
  message();await settle();assert.equal(await pending(),0,'the threshold admits at once');assert.equal(batches(),caught+2)
  // Something other than an incoming message (a file, the conversation, a correction) is not held.
  clock+=60_000;message();await settle();assert.equal(await pending(),1)
  f.add();await settle();assert.equal(await pending(),0,'a non-message source is not held')
 }finally{await host.close();f.db.close();await rm(dir,{recursive:true,force:true})}
})

test('a claim that scanned its page budget without anything to organize keeps the round going',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'source-cadence-scan-'))
 const clock=Date.parse('2026-12-15T09:00:00Z')
 const f=pipelineFixture(dir)
 let resource:PersonalMemoryResource|undefined
 const memory=()=>resource??=({sourceProcessing:(request:ProcessingRequest)=>f.op(request),sourceProcessingConsumer:()=>pipelineProvider}) as unknown as PersonalMemoryResource
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory,pool:new SuggestionPool(),evidence:()=>null,now:()=>new Date(clock)})
 const source_id=pipelinePrefix+'chat:busy',at=new Date(clock).toISOString()
 const message=(n:number,self:boolean)=>memoryOperation(f.db,'append_evidence',{id:pipelinePrefix+'e:b'+n,source_id,source_kind:'im',locator:'chat://message/b'+n,raw_text:'Busy '+n,hash:'b'+n,observed_at:at,recorded_at:at,trust:'untrusted_external',source_metadata:{provider:'feishu',sender_type:'user',sender_id:self?'ou_self':'ou_other',account_id:'a',recipient_id:'ou_self',chat_id:'oc',message_id:'b'+n,mention:'none'}})
 try{
  memoryOperation(f.db,'source_grant',{source_id,expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:pipelineProvider,embedding_provider:null,conversation_providers:[]}})
  await host.open();await host.sourceProcessingAgent.tick();await host.sourceProcessingAgent.idle()
  // Just more of other people's chatter than one claim scans (25 pages of 200), then one message of yours: what is left
  // after the first claim is below the threshold.
  for(let n=0;n<5010;n++)message(n,false)
  message(9999,true)
  for(let i=0;i<10;i++){await host.sourceProcessingAgent.tick();await host.sourceProcessingAgent.idle()}
  assert.equal((await f.op({action:'status'}) as {pending_changes:number}).pending_changes,0,'the round reaches your message without waiting for the window')
  assert.equal(f.ended(host).filter(run=>run.outcome==='completed').length,1)
 }finally{await host.close();f.db.close();await rm(dir,{recursive:true,force:true})}
})
