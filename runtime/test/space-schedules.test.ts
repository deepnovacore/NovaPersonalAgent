import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {existsSync,readdirSync,readFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join,resolve} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {SpaceHost,type SpaceHostTransport} from '../src/space-host/service.js'
import {displaySnapshot,scheduleProjection} from '../src/space-host/projection.js'
import {displaySchedulesSchema,intentSchema,scheduleAdoptResultSchema,scheduleMutateSchema,SCHEDULE_SNAPSHOT_ITEMS,SCHEDULE_SNAPSHOT_RUNS} from '../src/space-host/contracts.js'
import './helpers/space-host-sync-open.js'

// The compiled test runs from runtime/dist/test, or from an isolated Space
// stack build whose working directory is the repository.
const fixtures='tests/fixtures/personal-agent/v1/contract/space-schedules'
const root=[resolve(import.meta.dirname,'../../..'),process.cwd()].map(base=>join(base,fixtures)).find(existsSync)
  ?? resolve(import.meta.dirname,'../../..',fixtures)
const context={todos:true,goals:false,tasks:false,memory:false,knowledge:false,search:false}
const input={title:'Review',goal:'Prioritize today',acceptance:['One action'],rule:{kind:'daily' as const,timezone:'UTC',time:'10:00'},context}
const authority={user_scope:'test',source:'ui' as const,origin_ref:'ui:create',source_refs:[],allowed_context:context}
type Sent=Record<string,unknown>
async function setup(prefix:string){
 const dir=await mkdtemp(join(await realpath(tmpdir()),prefix)),sent:Sent[]=[]
 const transport:SpaceHostTransport={start:()=>Promise.resolve(()=>undefined),send:(_to,body)=>{sent.push(body);return Promise.resolve()},stream:()=>Promise.resolve(),clients:()=>['owner','guest']}
 const makeHost=()=>new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 const makeSpace=(host:PersonalAgentHost)=>new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport,owner:()=>'owner'})
 const receipts=(op:string)=>sent.filter(row=>row.type==='receipt'&&row.op_id===op)
 return {dir,sent,makeHost,makeSpace,receipts}
}
const mutate=(op_id:string,body:Record<string,unknown>)=>({v:1,type:'intent',op_id,kind:'schedule.mutate',input:body,created_at:Date.now()})
/** A manual run driven to a published, adoptable result, as the scheduled runtime leaves it. */
async function finishedRun(host:PersonalAgentHost,scheduleId:string,revision:number,key:string,text:string){
 const run=await host.schedules.runNow('run-'+key,scheduleId,revision),task=await host.tasks.delegate('scheduled:'+run.run_id,run.input),fence={task_id:task.id,control_revision:0,goal_revision:0}
 await host.schedules.bindTask(run.run_id,task.id);await host.schedules.markPrepared(run.run_id,'schedule-run:'+run.run_id)
 await host.readAppContext('todos',null,host.scheduledRunGrant(run.run_id,new AbortController().signal))
 await host.tasks.recordDelivery(fence,'reply-'+key,text)
 await host.tasks.applyDecision(fence,{kind:'complete',evidence_refs:['task-delivery:reply-'+key],criteria:[{index:0,evidence_refs:['task-delivery:reply-'+key]}]})
 await host.publishScheduledResult(run.run_id)
 return run
}

test('shared fixtures: every valid schedule snapshot and intent is accepted and every invalid one refused',()=>{
 const check=(name:string,value:unknown)=>{
  if(name.startsWith('snapshot-'))return displaySchedulesSchema.safeParse(value).success
  const intent=intentSchema.safeParse(value);if(!intent.success)return false
  if(name.startsWith('mutate-'))return intent.data.kind==='schedule.mutate'&&scheduleMutateSchema.safeParse(intent.data.input).success
  if(name.startsWith('adopt-'))return intent.data.kind==='schedule.adopt_result'&&scheduleAdoptResultSchema.safeParse(intent.data.input).success
  throw Error('unclassified fixture '+name)
 }
 const files=(dir:string)=>readdirSync(resolve(root,dir)).filter(name=>name.endsWith('.json')).sort()
 const read=(dir:string,name:string)=>JSON.parse(readFileSync(resolve(root,dir,name),'utf8')) as unknown
 assert.ok(files('valid').length>=12&&files('invalid').length>=25)
 for(const name of files('valid'))assert.equal(check(name,read('valid',name)),true,name)
 for(const name of files('invalid'))assert.equal(check(name,read('invalid',name)),false,name)
})

test('the owner snapshot carries user rules, presets and recent runs without authority or cursor',async()=>{
 const {dir,makeHost,makeSpace}=await setup('space-schedules-projection-'),host=makeHost(),space=makeSpace(host)
 try{
  await host.open({deferBackground:true});await space.open()
  const rule=await host.schedules.create('create',input,authority)
  const once=await host.schedules.create('once',{...input,title:'One-off',rule:{kind:'once',timezone:'UTC',date:'2099-01-01',time:'08:00'}},authority)
  const run=await finishedRun(host,rule.id,1,'a','First, draft the proposal.')
  for(const key of ['b','c','d']){const next=await host.schedules.runNow('run-'+key,rule.id,1);await host.schedules.markFinished(next.run_id,{outcome:'failed',text:'failed '+key,evidence_refs:[],published:false})}
  const active=await host.schedules.runNow('run-active',rule.id,1)
  const stored=host.schedules.get(rule.id);assert.ok(stored.authority.origin_ref&&stored.cursor,'the stored rule has the private fields the projection must drop')
  const snapshot=space.snapshot('owner'),schedules=snapshot.schedules!
  assert.deepEqual(displaySchedulesSchema.parse(schedules),schedules,'the projection is exactly the strict contract shape')
  assert.deepEqual(schedules.items.map(item=>item.id),[rule.id,once.id])
  assert.deepEqual({goal:schedules.items[0]!.goal,acceptance:schedules.items[0]!.acceptance,context:schedules.items[0]!.context,rule:schedules.items[0]!.rule,enabled:true,revision:1},{goal:input.goal,acceptance:input.acceptance,context,rule:input.rule,enabled:schedules.items[0]!.enabled,revision:schedules.items[0]!.revision})
  assert.ok(schedules.items[0]!.next_slot?.scheduled_at)
  const text=JSON.stringify(schedules)
  for(const leaked of ['authority','cursor','origin_ref','allowed_context','processing','definition_hash','evidence_refs'])assert.equal(text.includes(leaked),false,leaked)
  // Newest first, at most SCHEDULE_SNAPSHOT_RUNS per rule; the active run is among them.
  const runs=schedules.runs[rule.id]!;assert.equal(runs.length,SCHEDULE_SNAPSHOT_RUNS);assert.equal(runs[0]!.run_id,active.run_id);assert.equal(runs[0]!.stage,'claimed');assert.equal(runs[0]!.summary,null)
  assert.deepEqual(runs.slice(1).map(row=>row.summary?.text),['failed d','failed c']);assert.equal(runs.some(row=>row.run_id===run.run_id),false)
  assert.deepEqual(schedules.runs[once.id],[])
  assert.deepEqual(schedules.presets.map(preset=>preset.id),['daily-priorities','weekly-project-progress']);assert.equal(schedules.presets[0]!.input.rule.timezone,schedules.timezone)
  // A one-time rule that already ran stays listed and says so.
  await host.schedules.markFinished(active.run_id,{outcome:'cancelled',text:'',evidence_refs:[],published:false})
  const guest=space.snapshot('guest');assert.equal('schedules' in guest,false);assert.deepEqual(guest.capabilities,{schedules:false});assert.equal(JSON.stringify(guest).includes(input.goal),false)
  assert.equal('schedules' in displaySnapshot(host),false,'a projection without an established owner carries no rules')
  // The capability follows the Host: no conversation runtime means scheduled tasks cannot run here.
  assert.deepEqual(snapshot.capabilities,{schedules:false})
  host.setConversationRuntime(()=>Promise.resolve({runTurn:()=>Promise.resolve({assistant:'ok'}),close:()=>Promise.resolve()}),()=>undefined)
  assert.deepEqual(space.snapshot('owner').capabilities,{schedules:true});assert.deepEqual(space.snapshot('guest').capabilities,{schedules:false})
 }finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
})

test('only the owner can change rules, and a replayed op never runs twice, across a restart too',async()=>{
 const {dir,sent,makeHost,makeSpace,receipts}=await setup('space-schedules-mutate-');let host=makeHost(),space=makeSpace(host)
 const rules=()=>host.schedules.list()
 try{
  await host.open({deferBackground:true});await space.open()
  const create=mutate('create-1',{op:'create',input})
  await space.receive('guest',create)
  assert.deepEqual(receipts('create-1').map(row=>[row.status,row.error]),[['rejected','owner_required']]);assert.equal(rules().length,0)
  await space.receive('guest',mutate('adopt-guest',{run_id:'r',kind:'todo',title:'x',note:''}));await space.receive('guest',{...mutate('adopt-guest-2',{run_id:'r',kind:'todo',title:'x',note:''}),kind:'schedule.adopt_result'})
  assert.equal(receipts('adopt-guest-2')[0]?.error,'owner_required');assert.equal(host.life.snapshot().todos.length,0)
  sent.length=0
  await space.receive('owner',create);await space.receive('owner',create)
  const accepted=receipts('create-1');assert.equal(accepted.length,2);assert.deepEqual(accepted[0],accepted[1]);assert.equal(accepted[0]!.status,'accepted')
  const id=(accepted[0]!.result as {id:string;revision:number}).id;assert.deepEqual(accepted[0]!.result,{id,revision:1});assert.deepEqual(rules().map(item=>item.id),[id])
  assert.equal(rules()[0]!.authority.source,'ui');assert.ok(sent.some(row=>row.type==='snapshot'&&JSON.stringify(row).includes(id)),'the accepted change is followed by a snapshot that has the rule')
  // The same op id with a different body is a conflict, never a second rule.
  await space.receive('owner',mutate('create-1',{op:'create',input:{...input,title:'Other'}}))
  assert.equal(receipts('create-1').at(-1)?.error,'op_id_conflict');assert.equal(rules().length,1)
  // Refusals are readable codes, not validation dumps.
  await space.receive('owner',mutate('bad',{op:'create',input:{...input,acceptance:[]}}));assert.deepEqual([receipts('bad')[0]!.status,receipts('bad')[0]!.error],['rejected','invalid_params'])
  await space.receive('owner',mutate('smuggle',{op:'create',input:{...input,authority:{source:'builtin'}}}));assert.equal(receipts('smuggle')[0]!.error,'invalid_params')
  // A stale revision is a conflict: the current rules follow it, and again when the phone replays the request.
  const before=()=>sent.filter(row=>row.type==='snapshot'||row.type==='snapshot.chunk').length;let snapshots=before()
  const stale=mutate('stale',{op:'pause',id,expected_revision:9});await space.receive('owner',stale)
  assert.deepEqual([receipts('stale')[0]!.status,receipts('stale')[0]!.error],['conflict','stale_schedule']);assert.equal('snapshot' in receipts('stale')[0]!,false);assert.ok(before()>snapshots,'the current rules follow the conflict')
  snapshots=before();await space.receive('owner',stale);assert.equal(receipts('stale').at(-1)!.status,'conflict');assert.ok(before()>snapshots,'a replay sends them again')
  await space.receive('owner',mutate('missing',{op:'delete',id:'nope',expected_revision:1}));assert.equal(receipts('missing')[0]!.error,'schedule_not_found')
  assert.equal(rules().length,1)
  await space.receive('owner',mutate('update',{op:'update',id,expected_revision:1,input:{...input,title:'Renamed'}}));assert.deepEqual(receipts('update')[0]!.result,{id,revision:2});assert.equal(host.schedules.get(id).title,'Renamed')
  await space.receive('owner',mutate('pause',{op:'pause',id,expected_revision:2}));assert.equal(host.schedules.get(id).enabled,false)
  await space.receive('owner',mutate('resume',{op:'resume',id,expected_revision:3}));assert.equal(host.schedules.get(id).enabled,true)
  const revision=host.schedules.get(id).revision,run=mutate('run',{op:'run_now',id,expected_revision:revision})
  await space.receive('owner',run);await space.receive('owner',run)
  const started=receipts('run')[0]!.result as {id:string;run_id:string};assert.equal(started.id,id);assert.equal(host.schedules.history(id).items.length,1);assert.equal(host.schedules.history(id).items[0]!.run_id,started.run_id)
  await space.receive('owner',mutate('run-again',{op:'run_now',id,expected_revision:revision}));assert.equal(receipts('run-again')[0]!.error,'schedule_running')
  // After a restart the journal still answers the old ops without running them.
  await space.close();await host.close();host=makeHost();space=makeSpace(host);await host.open({deferBackground:true});await space.open();sent.length=0
  await space.receive('owner',create);await space.receive('owner',run)
  assert.deepEqual(receipts('create-1')[0]!.result,{id,revision:1});assert.equal(rules().length,1);assert.equal(host.schedules.history(id).items.length,1)
  await space.receive('owner',mutate('delete',{op:'delete',id,expected_revision:host.schedules.get(id).revision}));assert.equal(receipts('delete')[0]!.status,'accepted');assert.equal(rules().length,0)
 }finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
})

test('adopting a result from the phone writes one item, and a goal that changed is a conflict',async()=>{
 const {dir,sent,makeHost,makeSpace,receipts}=await setup('space-schedules-adopt-'),host=makeHost(),space=makeSpace(host)
 const adopt=(op_id:string,body:Record<string,unknown>)=>({v:1,type:'intent',op_id,kind:'schedule.adopt_result',input:body,created_at:Date.now()})
 try{
  await host.open({deferBackground:true});await space.open()
  const rule=await host.schedules.create('create',input,authority),run=await finishedRun(host,rule.id,1,'a','First, draft the proposal.')
  assert.equal(space.snapshot('owner').schedules!.runs[rule.id]![0]!.summary?.text,'First, draft the proposal.')
  // A completed report the Host has not published yet may still be withheld, so its text stays on the Host.
  const draft=await host.schedules.runNow('unpublished',rule.id,1);await host.schedules.markFinished(draft.run_id,{outcome:'completed',text:'Unverified private report',evidence_refs:[],published:false})
  assert.deepEqual(space.snapshot('owner').schedules!.runs[rule.id]![0]!.summary,{outcome:'completed',text:'',published:false});assert.equal(JSON.stringify(space.snapshot('owner')).includes('Unverified private report'),false)
  const goal=await host.life.mutate({op:'create',kind:'goal',title:'Ship'},'goal')
  await space.receive('owner',adopt('stale-goal',{run_id:run.run_id,kind:'todo',title:'Draft',note:'',goal_id:goal.id,goal_version:goal.version+5}))
  assert.deepEqual([receipts('stale-goal')[0]!.status,receipts('stale-goal')[0]!.error],['conflict','version_conflict']);assert.equal('snapshot' in receipts('stale-goal')[0]!,false,'the fresh state follows as a chunkable snapshot, not inside the receipt');assert.ok(sent.some(row=>row.type==='snapshot'||row.type==='snapshot.chunk'));assert.equal(host.life.snapshot().todos.length,0)
  const intent=adopt('adopt',{run_id:run.run_id,kind:'todo',title:'Draft proposal',note:'First step',goal_id:goal.id,goal_version:goal.version})
  await space.receive('owner',intent);await space.receive('owner',intent)
  const result=receipts('adopt')[0]!.result as {id:string};assert.equal(receipts('adopt')[0]!.status,'accepted');assert.deepEqual(receipts('adopt')[0],receipts('adopt')[1])
  assert.deepEqual(host.life.snapshot().todos.map(item=>[item.id,item.title,item.goal_id]),[[result.id,'Draft proposal',goal.id]])
  await space.receive('owner',adopt('unknown-run',{run_id:'missing',kind:'todo',title:'x',note:''}));assert.equal(receipts('unknown-run')[0]!.error,'schedule_run_not_found')
  await space.receive('owner',adopt('bad',{run_id:run.run_id,kind:'goal',title:'x',note:''}));assert.equal(receipts('bad')[0]!.error,'invalid_params')
  assert.equal(host.life.snapshot().todos.length,1)
 }finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
})

test('schedule projection stays bounded: ordinary use is small and the largest storable rules cannot fill the snapshot',async()=>{
 const {dir,sent,makeHost,makeSpace}=await setup('space-schedules-size-'),host=makeHost(),space=makeSpace(host)
 const bytes=(value:unknown)=>Buffer.byteLength(JSON.stringify(value))
 try{
  await host.open({deferBackground:true});await space.open()
  // Ordinary use: five preset-sized rules, each with three reports of about 1,500 Chinese characters.
  const preset=scheduleProjection(host).presets[0]!.input
  for(let index=0;index<5;index++){
   const rule=await host.schedules.create('typical-'+index,{...preset,title:preset.title+index,context},authority)
   for(let n=0;n<SCHEDULE_SNAPSHOT_RUNS;n++){const run=await host.schedules.runNow(`typical-${index}-${n}`,rule.id,1);await host.schedules.markFinished(run.run_id,{outcome:'completed',text:'报'.repeat(1500),evidence_refs:[],published:true})}
  }
  const typical=scheduleProjection(host),typicalBytes=bytes(typical)
  assert.equal(typical.items.every(item=>!item.partial),true);assert.equal(Object.values(typical.runs).flat().every(run=>!run.summary?.truncated),true)
  assert.ok(typicalBytes<96*1024,'typical projection is '+typicalBytes+' bytes')
  // Worst case: the store's own limit of 64 rules, the new ones all over the per-rule size and with over-long reports, one of them
  // as large as the store accepts. (All of them at maximum size would not fit the 16 MiB schedule store itself.)
  const big={...input,goal:'目'.repeat(2500),acceptance:Array.from({length:8},()=>'验'.repeat(200))}
  for(let index=0;index<SCHEDULE_SNAPSHOT_ITEMS-5;index++){
   const largest=index===0,rule=await host.schedules.create('huge-'+index,{...big,...(largest?{goal:'目'.repeat(16000),acceptance:Array.from({length:64},()=>'验'.repeat(2000))}:{}),title:'题'.repeat(190)+index},authority)
   for(let n=0;n<(largest?1:SCHEDULE_SNAPSHOT_RUNS+1);n++){const run=await host.schedules.runNow(`huge-${index}-${n}`,rule.id,1);await host.schedules.markFinished(run.run_id,{outcome:'completed',text:'果'.repeat(largest?16000:6000),evidence_refs:[],published:true})}
  }
  const worst=displaySchedulesSchema.parse(scheduleProjection(host)),worstBytes=bytes(worst)
  assert.equal(worst.items.length,SCHEDULE_SNAPSHOT_ITEMS);assert.equal(worst.truncated,undefined);assert.equal(worst.items.filter(item=>item.partial===true&&item.goal.length===300).length,SCHEDULE_SNAPSHOT_ITEMS-5)
  await assert.rejects(host.schedules.create('one-more',input,authority),/schedule_capacity/u,'the store never holds more rules than a snapshot carries')
  assert.equal(Object.values(worst.runs).every(runs=>runs.length<=SCHEDULE_SNAPSHOT_RUNS),true);assert.equal(Object.values(worst.runs).flat().length,(SCHEDULE_SNAPSHOT_ITEMS-1)*SCHEDULE_SNAPSHOT_RUNS+1)
  const texts=Object.values(worst.runs).flat().map(run=>run.summary!);assert.equal(texts.every(summary=>summary.truncated===true&&summary.text.length<=4000),true);assert.ok(texts.some(summary=>summary.text.length===4000),'the newest reports keep an adoptable length')
  assert.ok(worstBytes<768*1024,'worst-case projection is '+worstBytes+' bytes')
  console.log(`schedule projection bytes: typical=${typicalBytes} worst=${worstBytes}`)
  // The whole snapshot still fits the Space outbox (16 MiB, 512 chunks) and is delivered.
  sent.length=0;await space.publishSnapshot('owner')
  const last=sent.filter(row=>row.type==='snapshot.chunk').at(-1)!,chunks=sent.filter(row=>row.snapshot_id===last.snapshot_id);assert.ok(chunks.length>1&&chunks.length<64,'chunks '+chunks.length);assert.equal(chunks.length,last.total)
 }finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
})
