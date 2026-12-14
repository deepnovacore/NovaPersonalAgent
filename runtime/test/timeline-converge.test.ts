import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,readFile,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {GatewayPersonalWriter} from '../src/model/personal-writer.js'
import {foldNotificationStreams,notificationTemplate} from '../src/model/timeline-anchors.js'
import {failTimelineGroups,retryTimelineGroupsSetAside,timelineGroupFailures,timelineRefsHash,TIMELINE_GROUP_INDEX_VERSION,type TimelineGroup} from '../src/model/timeline-groups.js'
import {clipTimelineCard,timelineAgedOut,TimelineBrief,type TimelineContext,type TimelineInput} from '../src/personal-agent/timeline-brief.js'
import {TimelineCache} from '../src/personal-agent/timeline-cache.js'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import type {PersonalMemoryResource} from '../src/memory/personal-memory.js'
import type {CompleteRequest,GatewayCompletion,ModelGateway} from '../src/model/model-gateway.js'

const DAY=86400000
const directory=async(prefix:string)=>mkdtemp(join(await realpath(tmpdir()),prefix))
const message=(id:string,text:string,at:string,extra:Partial<TimelineInput>={}):TimelineInput=>({id,version:'v1',kind:'im',text,observed_at:at,group:'chat-'+id,...extra})
const draft=(key:string,text:string,extra:Record<string,unknown>={})=>({temporal:{kind:'event' as const,dates:[]},category:'Work',title:text.slice(0,40),why_now:'A result was recorded',facts:[{text,quote:text,ref:key}],uncertainty:'',actions:[],refs:[key],...extra})

/** Screens every input as its own topic, groups each topic alone, and writes one card per input unless `compose` says otherwise. */
class Gateway implements ModelGateway {
 readonly requests:CompleteRequest[]=[]
 constructor(private readonly compose?:(body:{inputs:{key:string;text:string}[]},request:CompleteRequest)=>string|undefined){}
 ops(prefix:string){return this.requests.filter(request=>(request.usage?.operation??'').startsWith(prefix))}
 async *stream():AsyncIterable<never>{/* complete only */}
 complete(request:CompleteRequest):Promise<GatewayCompletion>{
  this.requests.push(request)
  // A retry wraps the first request ({original, previous, repair}); it is answered like the first.
  const raw=JSON.parse(request.prompt) as {original?:string},operation=request.usage?.operation??'',body=JSON.parse(raw.original??request.prompt) as {inputs:{key:string;text:string}[];topics:{id:string}[];cards:unknown[]}
  if(operation==='select')return Promise.resolve({text:JSON.stringify({topics:body.inputs.map(input=>({title:input.text,refs:[input.key]}))})})
  if(operation==='reconcile')return Promise.resolve({text:JSON.stringify({new_groups:body.topics.map(topic=>({members:[topic.id]}))})})
  if(operation.startsWith('review'))return Promise.resolve({text:JSON.stringify({cards:body.cards})})
  const custom=this.compose?.(body,request)
  return Promise.resolve({text:custom??JSON.stringify({cards:body.inputs.map(input=>draft(input.key,input.text))})})
 }
}

test('forgetting a withdrawn original drops only what depends on it',async()=>{
 const dir=await directory('timeline-forget-')
 try{
  const cache=new TimelineCache(join(dir,'cache.json'));await cache.open()
  const run=cache.beginRun('feishu:a')
  run.appendBatchResult({topics:[{title:'Kept',members:[{id:'keep',version:'1'}]},{title:'Withdrawn',members:[{id:'gone',version:'1'},{id:'other',version:'1'}]}],screened:[{id:'rejected',version:'1'},{id:'gone-too',version:'1'}]})
  const group=(id:string,refs:string[]):TimelineGroup=>({group_id:id,title:id,refs,chats:['c'],first_at:'2026-12-01T00:00:00Z',last_at:'2026-12-01T00:00:00Z',card_ids:['card-'+id],published_refs_hash:timelineRefsHash(refs),last_written_at:'2026-12-01T00:00:00Z'})
  run.putGroupIndex!({schema_version:TIMELINE_GROUP_INDEX_VERSION,groups:[group('g1',['keep']),group('g2',['gone','other']),group('g3',['gone'])]})
  run.putStage('stage','batch',{cards:[]})
  await run.commit()
  await cache.forget(['gone','gone-too'])
  const after=cache.beginRun('feishu:a')
  assert.deepEqual(after.getTopics().map(topic=>topic.title),['Kept'],'a topic holding the withdrawn original is screened again; others stay')
  assert.deepEqual(after.getScreened().map(entry=>entry.id),['rejected'])
  const groups=after.getGroupIndex!().groups
  assert.deepEqual(groups.map(entry=>[entry.group_id,entry.refs]),[['g1',['keep']],['g2',['other']]],'the ref leaves its group; a group left empty goes')
  assert.equal(groups[0]!.published_refs_hash,timelineRefsHash(['keep']),'an untouched group stays written')
  assert.deepEqual(groups.map(entry=>entry.title),['g1',''],'a group that lost a member drops the title the model may have written from it')
  assert.notEqual(groups[1]!.published_refs_hash,timelineRefsHash(groups[1]!.refs),'a group that lost a source is written again')
  assert.equal(after.getStage('stage'),undefined,'stage replies may quote it anywhere and are dropped')
  const reopened=new TimelineCache(join(dir,'cache.json'));await reopened.open()
  assert.deepEqual(reopened.beginRun('feishu:a').getTopics().map(topic=>topic.title),['Kept'],'the forgetting is persisted')
 }finally{await rm(dir,{recursive:true,force:true})}
})

test('a message aging out of the two-week window is neither a withdrawal nor a reason to stop the run',async t=>{
 const dir=await directory('timeline-aging-host-')
 const clears=t.mock.method(TimelineCache.prototype,'clear'),forgets=t.mock.method(TimelineCache.prototype,'forget')
 // Inside the window when first read; the window then slides past it while the run is in flight.
 const old={id:'personal:old',version:'1',kind:'im',text:'Rollout finished',observed_at:new Date(Date.now()-14*DAY+60_000).toISOString()}
 const fresh={id:'personal:new',version:'1',kind:'im',text:'Release passed',observed_at:new Date().toISOString()}
 let aged=false,checked=0
 // Like the ledger: the window query leaves an aged message out, a read by id (retained ids) still returns it.
 const memory={productSurfaces:true,timelineEvidence:(retained:readonly string[]=[])=>Promise.resolve([fresh,...!aged||retained.includes(old.id)?[{...old,history_only:aged}]:[]])} as unknown as PersonalMemoryResource
 const host=new PersonalAgentHost({path:join(dir,'state.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,generateTimeline:async(inputs,_context,_signal,progress,run)=>{
  assert.deepEqual(inputs.map(input=>input.id).sort(),[fresh.id,old.id].sort())
  aged=true;host.connectionChanged()
  await run!.beforeModelCall!(false);checked++
  const cards=inputs.map(input=>({temporal:{kind:'event' as const,dates:[]},category:'Work',title:input.text,why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.id}],uncertainty:'',actions:[],refs:[input.id]}))
  await progress?.({cards,completed_input_ids:inputs.map(input=>input.id)})
  return {cards}
 }})
 try{
  await host.open({deferBackground:true});await host.refreshTimeline();await host.timeline.refresh()
  assert.equal(checked,1,'the model call went out');assert.equal(host.snapshot().timeline.error,null)
  assert.equal(host.snapshot().timeline.cards.length,2,'both cards are published, the aged one included')
  assert.equal(clears.mock.callCount(),0);assert.equal(forgets.mock.callCount(),0,'nothing was withdrawn, so nothing is forgotten')
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('a message deleted between runs retires its card and is forgotten by the indexes too',async t=>{
 const dir=await directory('timeline-deleted-between-')
 const clears=t.mock.method(TimelineCache.prototype,'clear'),forgets=t.mock.method(TimelineCache.prototype,'forget')
 const kept={id:'personal:kept',version:'1',kind:'im',text:'Release passed',observed_at:new Date().toISOString()}
 const doomed={id:'personal:doomed',version:'1',kind:'im',text:'Budget approved',observed_at:new Date().toISOString()}
 let deleted=false
 const memory={productSurfaces:true,timelineEvidence:()=>Promise.resolve(deleted?[kept]:[kept,doomed]),timelineRetired:(ids:readonly string[])=>Promise.resolve(deleted?ids.filter(id=>id===doomed.id):[])} as unknown as PersonalMemoryResource
 const host=new PersonalAgentHost({path:join(dir,'state.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,generateTimeline:async(inputs,_context,_signal,progress)=>{
  const cards=inputs.map(input=>({temporal:{kind:'event' as const,dates:[]},category:'Work',title:input.text,why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.id}],uncertainty:'',actions:[],refs:[input.id]}))
  await progress?.({cards,completed_input_ids:inputs.map(input=>input.id)})
  return {cards}
 }})
 try{
  await host.open({deferBackground:true});await host.refreshTimeline();await host.timeline.refresh()
  assert.equal(host.snapshot().timeline.cards.length,2)
  deleted=true;await host.refreshTimeline()
  assert.deepEqual(host.snapshot().timeline.cards.map(card=>card.title),['Release passed'],'the card citing the deleted message is retired')
  assert.ok(forgets.mock.calls.some(call=>(call.arguments[0] as string[]).includes(doomed.id)),'the deleted message leaves the indexes as well')
  assert.equal(clears.mock.callCount(),0)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('a refresh in flight survives inputs aging out under it, but not a deletion',async()=>{
 const dir=await directory('timeline-aging-brief-')
 let release!:()=>void;const gate=new Promise<void>(resolve=>{release=resolve});let signal!:AbortSignal
 const now=Date.now(),old=message('old','Rollout finished',new Date(now-14*DAY+60_000).toISOString()),fresh=message('new','Release passed',new Date(now).toISOString())
 const generate=async(inputs:readonly TimelineInput[],_context:TimelineContext,current:AbortSignal)=>{signal=current;await gate;return {cards:inputs.map(input=>draft(input.id,input.text))}}
 const brief=new TimelineBrief(join(dir,'timeline.json'),generate,()=>undefined,{agedOut:input=>timelineAgedOut(input,now+5*60_000)})
 const date=new Date(now).toISOString().slice(0,10)
 try{
  await brief.open();brief.update([old,fresh],date,'UTC');const run=brief.refresh()
  while(!signal)await new Promise(resolve=>setImmediate(resolve))
  brief.update([fresh],date,'UTC')
  assert.equal(signal.aborted,false,'the aged message withdrew nothing');release();await run
  assert.equal(brief.snapshot().cards.length,2,'the run publishes')
  // A message read as retained history was already past the window: its disappearance is a deletion.
  assert.equal(timelineAgedOut({...old,history_only:true},now+5*60_000),false)
  assert.equal(timelineAgedOut(fresh,now),false)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('screening is paid once per original: a later round screens only what is new',async()=>{
 const dir=await directory('timeline-stable-screen-')
 const gateway=new Gateway(),writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 const cache=new TimelineCache(join(dir,'cache.json')),brief=new TimelineBrief(join(dir,'timeline.json'),writer.generateTimeline,()=>undefined,{cache})
 const day=(n:number)=>`2026-12-${String(n).padStart(2,'0')}T09:00:00Z`
 const first=Array.from({length:12},(_,i)=>message('m'+i,'Update '+i,day(1+i)))
 try{
  await cache.open();await brief.open();brief.update(first,'2026-12-14','UTC');await brief.refresh()
  const screened=gateway.ops('select').reduce((sum,request)=>sum+(JSON.parse(request.prompt) as {inputs:unknown[]}).inputs.length,0)
  assert.equal(screened,12)
  // The oldest original left and one new message arrived: day batches shift, yet nothing already read is screened again.
  const before=gateway.requests.length
  brief.update([...first.slice(1),message('m12','Update 12',day(13))],'2026-12-14','UTC');await brief.refresh()
  const later=gateway.requests.slice(before)
  const rows=later.filter(request=>request.usage?.operation==='select').flatMap(request=>(JSON.parse(request.prompt) as {inputs:{text:string}[]}).inputs.map(input=>input.text))
  assert.deepEqual(rows,['Update 12'])
  assert.equal(brief.snapshot().diagnostics?.cache_reused_topics,11)
  assert.deepEqual(later.filter(request=>request.usage?.operation==='compose').map(request=>(JSON.parse(request.prompt) as {inputs:{text:string}[]}).inputs.map(input=>input.text)),[['Update 12']],'only the new group is written')
 }finally{await brief.close();await cache.flush();await rm(dir,{recursive:true,force:true})}
})

test('an unusable reply sets only its group aside: retried alone once, then left until its sources change',async()=>{
 const dir=await directory('timeline-isolate-')
 // Group of 'Broken' always gets an unusable reply; the others are fine.
 const gateway=new Gateway(body=>body.inputs.some(input=>input.text==='Broken')?'{"cards":[{"oops"':undefined)
 const writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 const cache=new TimelineCache(join(dir,'cache.json')),brief=new TimelineBrief(join(dir,'timeline.json'),writer.generateTimeline,()=>undefined,{cache})
 const inputs=['Alpha','Broken','Gamma','Delta','Epsilon','Zeta'].map((text,i)=>message('m'+i,text,'2026-12-10T0'+i+':00:00Z'))
 const composed=()=>gateway.ops('compose').filter(request=>request.usage?.operation==='compose').map(request=>(JSON.parse(request.prompt) as {inputs:{text:string}[]}).inputs.map(input=>input.text))
 try{
  await cache.open();await brief.open();brief.update(inputs,'2026-12-14','UTC');await brief.refresh({force:false})
  const first=brief.snapshot()
  assert.equal(first.diagnostics?.failed_batches.length,1)
  const failedTexts=composed().find(texts=>texts.includes('Broken'))!
  assert.equal(first.cards.length,inputs.length-failedTexts.length,'every other batch is published')
  const groups=()=>JSON.parse(String(JSON.stringify(cache.beginRun('local').getGroupIndex!().groups))) as TimelineGroup[]
  assert.ok(groups().filter(group=>failedTexts.some(text=>group.title===text)).every(group=>timelineGroupFailures(group)===1),'each group of the failed part is marked once')
  // Second round: each marked group is written alone; the innocent neighbours succeed, the broken one fails again and is set aside.
  const before=composed().length
  await brief.refresh({force:false})
  const retried=composed().slice(before)
  assert.ok(retried.every(texts=>texts.length===1),'marked groups are written alone')
  assert.equal(retried.length,failedTexts.length)
  assert.equal(brief.snapshot().diagnostics?.groups_set_aside,1)
  assert.equal(brief.snapshot().cards.length,inputs.length-1)
  // Third round: nothing is left to write; the checkpoint completes and no model call is made.
  const calls=gateway.requests.length
  await brief.refresh({force:false})
  assert.equal(gateway.requests.length,calls,'a set-aside group is not retried on schedule')
  assert.equal(brief.snapshot().diagnostics?.pending_batches,0);assert.deepEqual(brief.snapshot().diagnostics?.failed_batches,[])
  const saved=JSON.parse(await readFile(join(dir,'timeline.json'),'utf8')) as {key:string;checkpoint:{generation:string}}
  assert.equal(saved.checkpoint.generation,saved.key,'the briefing is complete')
  // A manual refresh retries the set-aside group.
  await brief.refresh({force:true})
  assert.deepEqual(composed().at(-1),['Broken'])
 }finally{await brief.close();await cache.flush();await rm(dir,{recursive:true,force:true})}
})

test('a first synthesis whose every part is unusable stops retrying once its groups are set aside',async()=>{
 const dir=await directory('timeline-all-fail-')
 const gateway=new Gateway(()=>'{"cards":[{"oops"')
 const writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 const cache=new TimelineCache(join(dir,'cache.json')),brief=new TimelineBrief(join(dir,'timeline.json'),writer.generateTimeline,()=>undefined,{cache})
 const inputs=['Alpha','Beta','Gamma'].map((text,i)=>message('m'+i,text,'2026-12-10T0'+i+':00:00Z'))
 const composes=()=>gateway.ops('compose').length
 try{
  await cache.open();await brief.open();brief.update(inputs,'2026-12-14','UTC')
  // Nothing is ever published, so every run regroups from scratch; the failure record must survive that.
  const spent:number[]=[]
  for(let round=0;round<4;round++){const before=composes();await brief.refresh({force:false});spent.push(composes()-before)}
  assert.ok(spent[0]!>0)
  assert.equal(spent.at(-1),0,'after the groups are set aside a scheduled run writes nothing: '+spent.join(','))
 }finally{await brief.close();await cache.flush();await rm(dir,{recursive:true,force:true})}
})

test('group failure bookkeeping: counted per source set, cleared by a change or a manual retry',()=>{
 const group:TimelineGroup={group_id:'g',title:'g',refs:['a'],chats:['c'],first_at:'x',last_at:'x',card_ids:[],published_refs_hash:null,last_written_at:null}
 const once=failTimelineGroups([group],['g']).groups[0]!
 assert.equal(timelineGroupFailures(once),1);assert.equal(once.published_refs_hash,null,'still to be written')
 const twice=failTimelineGroups([once],['g'])
 assert.equal(twice.set_aside,1);assert.equal(twice.groups[0]!.published_refs_hash,timelineRefsHash(['a']),'set aside: counts as written')
 assert.equal(timelineGroupFailures({...twice.groups[0]!,refs:['a','b']}),0,'a new source starts over')
 const retried=retryTimelineGroupsSetAside(twice.groups)[0]!
 assert.equal(retried.published_refs_hash,null);assert.equal(timelineGroupFailures(retried),0)
})

test('routine app notifications fold per stream and day into their first copy; failures and people stay apart',()=>{
 const slurm=(id:string,job:number,name:string,state:string,at:string,extra:Partial<TimelineInput>={})=>message(id,`<card title="[A800-2 集群] Slurm Job_id=${job} Name=${name} ${state}">\nSlurm 作业通知 作业ID：${job}`,at,{group:'ops',relation:'system',author:{key:'mailbot',kind:'system',is_user:false},...extra})
 const inputs=[
  slurm('a1',3186,'a82-minimax','Began, Queued time 00:00:01','2026-12-08T01:00:00Z'),
  slurm('a2',3629,'ces-primary','Ended, Run time 21:59:15, COMPLETED','2026-12-08T03:00:00Z'),
  slurm('a3',3630,'ces-standby','Began, Queued time 00:00:00','2026-12-08T02:00:00Z'),
  slurm('f1',6324,'ces-intro-qc','Failed, Run time 00:00:06, FAILED, ExitCode 1','2026-12-08T04:00:00Z'),
  slurm('f2',6327,'ces-intro-qc','Failed, Run time 00:00:20, FAILED, ExitCode 1','2026-12-08T05:00:00Z'),
  slurm('b1',7001,'worker','Began, Queued time 00:00:00','2026-12-09T01:00:00Z'),
  message('p1','<card title="[A800-2 集群] Slurm Job_id=1 Name=x Began">','2026-12-08T06:00:00Z',{group:'ops',author:{key:'u1',kind:'person',is_user:false}}),
 ]
 const folded=foldNotificationStreams(inputs,'UTC')
 assert.deepEqual(folded.inputs.map(input=>input.id),['a1','f1','b1','p1'],'one routine stream per day, one failure stream, a new day, and the person')
 assert.deepEqual(folded.members.get('a1'),['a3','a2'],'the first copy stands for the later ones, oldest first')
 assert.deepEqual(folded.members.get('f1'),['f2'])
 assert.equal(folded.last_at.get('a1'),'2026-12-08T03:00:00Z','only the newest copy\'s time travels')
 assert.ok(!JSON.stringify([...folded.last_at]).includes('ces-standby'),'no folded copy\'s words travel: a card cites only the kept copy')
 assert.equal(notificationTemplate('<card title="[A800-2 集群] Slurm Job_id=3186 Name=x">'),notificationTemplate('<card title="[A800-2 集群] Slurm Job_id=42 Name=y">'))
 // The kept copy does not move when a later copy arrives, so its topic and group stay valid.
 assert.deepEqual(foldNotificationStreams([...inputs,slurm('a4',9999,'late','Began','2026-12-08T23:00:00Z')],'UTC').inputs.map(input=>input.id),['a1','f1','b1','p1'])
})

test('a drafted card a little over a limit is cut to fit, and one bad card is dropped alone without re-sending the batch',async()=>{
 const long='很长'.repeat(100)
 const clipped=clipTimelineCard(draft('e0','ok',{title:long,why_now:long,facts:[{label:long,text:long,quote:'ok',ref:'e0'},{text:'b',quote:'ok',ref:'e0'},{text:'c',quote:'ok',ref:'e0'},{text:'d',quote:'ok',ref:'e0'}]})) as {title:string;why_now:string;facts:{label:string;text:string;quote:string}[]}
 assert.equal(clipped.title.length,96);assert.equal(clipped.why_now.length,160);assert.equal(clipped.facts.length,3);assert.equal(clipped.facts[0]!.label.length,32);assert.equal(clipped.facts[0]!.quote,'ok','quotes are never cut')
 const gateway=new Gateway(body=>JSON.stringify({cards:[...body.inputs.map(input=>draft(input.key,input.text,{title:long})),{...draft(body.inputs[0]!.key,'x'),facts:[{text:'invented',quote:'not in the original',ref:'e99'}],refs:['e99']},{category:'Work'}]}))
 const inputs=['Alpha','Beta','Gamma'].map((text,i)=>message('m'+i,text,'2026-12-10T0'+i+':00:00Z',{group:'one'}))
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{local_date:'2026-12-14',timezone:'UTC'},new AbortController().signal)
 assert.equal(gateway.ops('compose.retry').length,0,'no whole-batch retry for a minority of bad cards')
 assert.equal(result.cards.length,3)
 assert.ok((result.diagnostics?.cards_dropped_unusable??0)>=1)
 // A reply that is mostly unusable is still asked for once more.
 const bad=new Gateway((_body,request)=>request.usage?.operation==='compose'?JSON.stringify({cards:[{category:'x'},{category:'y'},draft('e0','Alpha')]}):undefined)
 await new GatewayPersonalWriter({gateway:bad,model:'fixture'}).generateTimeline(inputs,{local_date:'2026-12-14',timezone:'UTC'},new AbortController().signal)
 assert.equal(bad.ops('compose.retry').length,1)
})
