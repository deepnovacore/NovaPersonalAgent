import assert from 'node:assert/strict'
import {test} from 'node:test'
import {readFileSync} from 'node:fs'
import {mkdtemp,realpath,rm,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {PersonalStore,initialState,type PersonalState} from '../src/personal-agent/store.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {proactiveEnvelopeSchema,type ProactiveEnvelope} from '../src/personal-agent/proactive-envelope.js'
import {noticeTag} from '../src/personal-agent/space-schedules.js'
import {resultMessageId} from '../src/personal-agent/space-tasks.js'
import {NOTICE_TAG,type Notice} from '../src/ledger-v2/push-notice.js'
import {OrchestrationService} from '../src/orchestration/service.js'
import type {WorkerNotice} from '../src/orchestration/workers.js'
import type {WorkerView} from '../src/orchestration/contracts.js'
import type {ApprovalView} from '../src/core/approval-port.js'
import type {NotificationChannelAdapter,NotificationInput} from '../src/notifications/contracts.js'
import {scheduledRun} from './support/scheduled-run.js'

// 0-WP5: every proactive assistant message goes through one host outlet: one envelope, one bubble, one phone push.

const context={todos:true,goals:false,tasks:false,memory:false,search:false,knowledge:false,messages:false}
const now=new Date('2026-10-12T12:00:00Z')
type Message=PersonalState['conversations']['items'][number]['messages'][number]

// The orchestration service is built inside open(); keep the notice port it is given so a test can call it.
let workerNotice:WorkerNotice|undefined
// eslint-disable-next-line @typescript-eslint/unbound-method -- re-applied to each instance below
const start=OrchestrationService.prototype.start
OrchestrationService.prototype.start=function(this:OrchestrationService){workerNotice=this.workers.notice;start.call(this)}

async function fixture(options:{news?:unknown;settings?:Partial<PersonalState['settings']>;adapters?:NotificationChannelAdapter[];push?:false|((notice:Notice,tag:string)=>Promise<unknown>);clock?:()=>Date}={}){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-outlet-')),path=join(dir,'personal.json'),pool=new SuggestionPool()
 const state=initialState();state.settings={...state.settings,timezone:'UTC',...options.settings};await new PersonalStore(path).write(state)
 if(options.news)await writeFile(path+'.news.json',JSON.stringify(options.news),{mode:0o600})
 const host=new PersonalAgentHost({path,userScope:'test',memory:()=>undefined,pool,evidence:ref=>({subject_key:ref,source:{type:'conversation',ref}}),now:options.clock??(()=>now),...(options.adapters?{notificationAdapters:options.adapters}:{})})
 const pushes:{notice:Notice;tag:string}[]=[]
 await host.open()
 if(options.push!==false)host.proactivePush=options.push??((notice,tag)=>{pushes.push({notice,tag});return Promise.resolve()})
 const messages=()=>host.syncConversations().state().items.flatMap(c=>c.messages)
 const proactive=()=>messages().filter(m=>m.role==='assistant')
 // Pushes leave after the write queue moves on: wait for the queue to drain, then for the fire-and-forget call.
 const settle=async()=>{await host.syncConversations().edit(()=>{/* only waits its turn */});await new Promise(resolve=>setTimeout(resolve,10))}
 return {dir,path,host,pool,pushes,messages,proactive,settle,async close(){await host.close();await rm(dir,{recursive:true,force:true})}}
}
type Fixture=Awaited<ReturnType<typeof fixture>>

async function completedRun(host:PersonalAgentHost,title='Review',text='First, draft the proposal.',trigger:'scheduled'|'manual'='scheduled'){
 const s=await host.schedules.create('create:'+title,{title,goal:'Prioritize',acceptance:['Suggest one action'],rule:{kind:'daily',timezone:'UTC',time:'10:00'},context},{user_scope:'test',source:'ui',origin_ref:'ui:create',source_refs:[],allowed_context:context})
 const run=trigger==='manual'?await host.schedules.runNow('run:'+title,s.id,1):await scheduledRun(host,'run:'+title,s.id,1),task=await host.tasks.delegate('scheduled:'+run.run_id,run.input),fence={task_id:task.id,control_revision:0,goal_revision:0}
 await host.schedules.bindTask(run.run_id,task.id);await host.schedules.markPrepared(run.run_id,'schedule-run:'+run.run_id)
 await host.readAppContext('todos',null,host.scheduledRunGrant(run.run_id,new AbortController().signal))
 await host.tasks.recordDelivery(fence,'reply',text)
 await host.tasks.applyDecision(fence,{kind:'complete',evidence_refs:['task-delivery:reply'],criteria:[{index:0,evidence_refs:['task-delivery:reply']}]})
 return {schedule:s,run,task}
}
function envelope(message:Message|undefined):ProactiveEnvelope{
 assert.ok(message,'message exists');assert.equal(message.origin,'proactive','every enveloped message is proactive')
 return proactiveEnvelopeSchema.parse(message.proactive)
}
const notice=(key:string,over:Partial<NotificationInput>={}):NotificationInput=>({event_key:key,revision:'1',occurrence:'initial',kind:'suggestion',title:key,body:key+' body',source:{type:'runtime',id:key},created_at:now.getTime(),expires_at:null,not_before:0,priority:40,coalesce_key:null,feedback:[],guard:{requires_runtime:true},...over})
const suggest=async(f:Fixture,summary='Reminder',ref='conversation:1')=>{await f.host.admit({kind:'notify',summary,why_now:'Evidence',evidence_refs:[ref],memory_refs:[],timing:'now'},{...(await f.host.discoverySnapshot()),evidence_refs:[ref]});await f.host.flushNotifications()}

test('a scheduled run that succeeds leaves exactly one assistant message, enveloped and pushed once',async()=>{
 const f=await fixture()
 try{
  const {schedule,run,task}=await completedRun(f.host)
  await f.host.publishScheduledResult(run.run_id);await f.host.flushNotifications();await f.host.flushNotifications();await f.host.publishScheduledResult(run.run_id);await f.settle()
  const key='scheduled-result:'+run.run_id
  const related=f.proactive().filter(m=>m.id.includes(run.run_id)||m.id.includes(task.id)||m.turn_id==='task:'+task.id||m.text.includes('First, draft the proposal.'))
  assert.deepEqual(related.map(m=>m.id),[key],'stored messages')
  const snapshot=f.host.conversationSnapshot(),home=[...snapshot.messages,...snapshot.home_messages].filter(m=>m.role==='assistant')
  assert.deepEqual(home.map(m=>m.id),[key],'desktop snapshot: no receipt bubble either')
  const message=related[0]!
  assert.deepEqual(envelope(message),{v:1,kind:'task_result',source:{type:'schedule',id:schedule.id,title:'Review'},admission:'exempt',urgency:'normal'})
  assert.equal(message.turn_id,'task:'+task.id);assert.equal(message.schedule_ref?.run_id,run.run_id);assert.deepEqual(message.task_ids,[task.id]);assert.equal(message.conversation_id,'chat:main')
  assert.deepEqual(f.pushes,[{notice:{kind:'result',title:'Review',body:'First, draft the proposal.',conversation:'chat:main',message:key},tag:noticeTag(schedule.id)}],'one push, after the commit')
 }finally{await f.close()}
})

test('a "run now" result stays on the task page: no main-conversation message, still published once',async()=>{
 const f=await fixture()
 try{
  const {run}=await completedRun(f.host,'Review','First, draft the proposal.','manual')
  assert.equal(run.trigger,'manual')
  await f.host.publishScheduledResult(run.run_id);await f.host.flushNotifications();await f.host.publishScheduledResult(run.run_id);await f.settle()
  const key='scheduled-result:'+run.run_id
  assert.deepEqual(f.proactive().map(m=>m.id),[],'nothing is written to any conversation')
  const snapshot=f.host.conversationSnapshot()
  assert.deepEqual([...snapshot.messages,...snapshot.home_messages].filter(m=>m.role==='assistant'),[])
  assert.equal(f.host.snapshot().feed.filter(item=>item.id===key).length,1,'the feed item is the delivery receipt')
  assert.equal(f.host.schedules.getRun(run.run_id).terminal_summary?.published,true)
  assert.deepEqual(f.pushes,[],'no phone push points at a main-conversation message that does not exist')
 }finally{await f.close()}
})

test('a failed or missed "run now" is settled without a main-conversation notice',async()=>{
 const f=await fixture()
 try{
  for(const outcome of ['failed','missed'] as const){
   const s=await f.host.schedules.create('c-'+outcome,{title:'Digest '+outcome,goal:'Read',acceptance:['A digest'],rule:{kind:'daily',timezone:'UTC',time:'10:00'},context},{user_scope:'test',source:'ui',origin_ref:'ui:create',source_refs:[],allowed_context:context})
   const run=await f.host.schedules.runNow('r-'+outcome,s.id,1)
   await f.host.schedules.markFinished(run.run_id,{outcome,text:outcome,evidence_refs:[],published:false})
   await f.host.publishScheduledResult(run.run_id);await f.settle()
   assert.equal(f.host.schedules.getRun(run.run_id).terminal_summary?.published,true,outcome)
  }
  assert.deepEqual(f.proactive(),[]);assert.deepEqual(f.pushes,[])
 }finally{await f.close()}
})

test('a scheduled result still reaches an external channel, and only one bubble is written',async()=>{
 const received:string[]=[]
 const adapter:NotificationChannelAdapter={providerId:'test-im',inspect:()=>Promise.resolve(true),prepare:n=>Promise.resolve([{title:n.title,body:n.body}]),send:p=>{received.push(p.body);return Promise.resolve({kind:'accepted',receipt:{message_id:String(received.length)}})}}
 const f=await fixture({adapters:[adapter]})
 try{
  await f.host.notifications.bind({id:'im',provider:'test-im',user_scope:'test',identity:'self',generation:1,status:'ready'});await f.host.configureNotifications('im')
  const {run}=await completedRun(f.host)
  await f.host.publishScheduledResult(run.run_id);await f.host.flushNotifications();await f.settle()
  assert.deepEqual(received,['First, draft the proposal.'])
  assert.deepEqual(f.proactive().map(m=>m.id),['scheduled-result:'+run.run_id])
 }finally{await f.close()}
})

test('a failed scheduled run is announced once through the outlet, without schedule_ref',async()=>{
 const f=await fixture()
 try{
  const s=await f.host.schedules.create('c',{title:'Digest',goal:'Read',acceptance:['A digest'],rule:{kind:'daily',timezone:'UTC',time:'10:00'},context},{user_scope:'test',source:'ui',origin_ref:'ui:create',source_refs:[],allowed_context:context})
  const run=await scheduledRun(f.host,'r',s.id,1)
  await f.host.schedules.markFinished(run.run_id,{outcome:'failed',text:'boom',evidence_refs:[],published:false})
  await f.host.publishScheduledResult(run.run_id);await f.host.publishScheduledResult(run.run_id);await f.settle()
  const messages=f.proactive()
  assert.deepEqual(messages.map(m=>m.id),['scheduled-outcome:'+run.run_id])
  assert.equal(messages[0]!.schedule_ref,undefined);assert.equal(messages[0]!.delivery,'completed')
  assert.deepEqual(envelope(messages[0]),{v:1,kind:'task_outcome',source:{type:'schedule',id:s.id,title:'Digest'},admission:'exempt',urgency:'normal'})
  assert.equal(f.pushes.length,1);assert.equal(f.pushes[0]!.notice.kind,'result');assert.equal(f.pushes[0]!.notice.title,'Digest');assert.equal(f.pushes[0]!.tag,noticeTag(s.id))
  assert.equal(f.pushes[0]!.notice.message,'scheduled-outcome:'+run.run_id)
 }finally{await f.close()}
})

test('a missed scheduled run is written but not pushed: another device may have run that slot',async()=>{
 const f=await fixture()
 try{
  const s=await f.host.schedules.create('c',{title:'Digest',goal:'Read',acceptance:['A digest'],rule:{kind:'daily',timezone:'UTC',time:'10:00'},context},{user_scope:'test',source:'ui',origin_ref:'ui:create',source_refs:[],allowed_context:context})
  const run=await scheduledRun(f.host,'r',s.id,1)
  await f.host.schedules.markFinished(run.run_id,{outcome:'missed',text:'missed',evidence_refs:[],published:false})
  await f.host.publishScheduledResult(run.run_id);await f.settle()
  const messages=f.proactive()
  assert.deepEqual(messages.map(m=>m.id),['scheduled-outcome:'+run.run_id])
  assert.deepEqual(envelope(messages[0]),{v:1,kind:'task_outcome',source:{type:'schedule',id:s.id,title:'Digest'},admission:'exempt',urgency:'low'})
  assert.deepEqual(f.pushes,[],'a missed notice would replace the other device\'s result under the same tag')
 }finally{await f.close()}
})

test('orchestration worker notices: start is low and silent, the result is pushed; each once',async()=>{
 const f=await fixture()
 try{
  assert.ok(workerNotice,'the host wires the worker notice port')
  const worker={worker_id:'worker-1',task_id:'task-1'} as WorkerView
  await workerNotice(worker,'start','Started');await workerNotice(worker,'start','Started');await workerNotice(worker,'result','Done')
  await f.settle()
  const messages=f.proactive()
  assert.deepEqual(messages.map(m=>[m.id,m.text]),[['orchestration:worker-1:start','Started'],['orchestration:worker-1:result','Done']])
  assert.deepEqual(envelope(messages[0]),{v:1,kind:'task_progress',source:{type:'orchestration',id:'worker-1'},admission:'exempt',urgency:'low'})
  assert.deepEqual(envelope(messages[1]),{v:1,kind:'task_result',source:{type:'orchestration',id:'worker-1'},admission:'exempt',urgency:'normal'})
  assert.deepEqual(messages[1]!.task_ids,['task-1'])
  assert.equal(f.pushes.length,1);assert.equal(f.pushes[0]!.notice.kind,'result');assert.equal(f.pushes[0]!.notice.message,'orchestration:worker-1:result')
  assert.match(f.pushes[0]!.tag,NOTICE_TAG)
 }finally{await f.close()}
})

test('a delegated Space task result goes to its conversation once, enveloped and low (no push)',async()=>{
 const f=await fixture()
 try{
  // The shape SpaceTasks hands over: a prefixed message id beside the task id itself.
  const result=(task:string,conversation='chat:main',text='Translated.')=>({id:resultMessageId(task),conversation,text,task})
  assert.equal(await f.host.deliverSpaceResult(result('abc')),true)
  assert.equal(await f.host.deliverSpaceResult(result('abc')),false)
  assert.equal(await f.host.deliverSpaceResult(result('def','missing','x')),false)
  await f.settle()
  const messages=f.proactive()
  assert.deepEqual(messages.map(m=>[m.id,m.conversation_id,m.read]),[['task-result:abc','chat:main',false]],'the message id keeps its prefix')
  assert.deepEqual(envelope(messages[0]),{v:1,kind:'task_result',source:{type:'space_task',id:'abc'},admission:'exempt',urgency:'low'},'the source is the task id, as the phone writes it')
  assert.deepEqual(f.pushes,[])
 }finally{await f.close()}
})

test('gated messages carry their feed envelope; suggestions share one tag, task results each get their own',async()=>{
 const f=await fixture()
 try{
  await suggest(f);await f.settle()
  const feed=f.host.snapshot().feed[0]!,[message]=f.proactive()
  assert.equal(message!.id,'feed:'+feed.id)
  // The source id names the object its type names (the feed's source ref), not the feed row.
  assert.deepEqual(envelope(message),{v:1,kind:'suggestion',source:{type:'conversation',id:'conversation:1',title:'Reminder'},admission:'gated',urgency:'normal',why_now:'Evidence',evidence_refs:['conversation:1']})
  await suggest(f,'Another','conversation:2');await f.settle()
  assert.equal(f.pushes.length,2);assert.deepEqual(f.pushes.map(p=>p.notice.kind),['message','message'])
  assert.equal(f.pushes[0]!.tag,f.pushes[1]!.tag,'brief/suggestion/news/checkin/attention share one tag')
  assert.deepEqual(f.pushes[0]!.notice,{kind:'message',title:'Reminder',body:'Evidence',conversation:'chat:main',message:'feed:'+feed.id})
  await f.host.taskResult('work-a','Complete result');await f.host.taskResult('work-b','Other result');await f.settle()
  const a=f.proactive().find(m=>m.id==='task:work-a'),b=f.proactive().find(m=>m.id==='task:work-b')
  assert.equal(a?.turn_id,'task:work-a');assert.equal(a?.delivery,'completed')
  assert.deepEqual(envelope(a),{v:1,kind:'task_result',source:{type:'task',id:'work-a',title:'Complete result'},admission:'gated',urgency:'normal',why_now:'任务已有结果'})
  assert.equal(envelope(b).source.id,'work-b')
  const results=f.pushes.filter(p=>p.notice.kind==='result')
  assert.deepEqual(results.map(p=>p.notice.message),['task:work-a','task:work-b']);assert.notEqual(results[0]!.tag,results[1]!.tag)
  for(const push of f.pushes)assert.match(push.tag,NOTICE_TAG)
 }finally{await f.close()}
})

test('a news message is sourced to its article, not to the feed row',async()=>{
 const article={id:'article-1',source_id:'bbc',title:'Voice model 1',summary:'Voice models improve latency',url:'https://example.com/n1',published_at:now.toISOString(),first_seen:now.toISOString(),content_hash:'h1',read:false,saved:false,ranking:null}
 const reason='与你关注的 Voice AI 相关'
 let clock=now
 const f=await fixture({clock:()=>clock,news:{version:1,profile_version:1,enabled:true,explore:false,interests:[{id:'voice',text:'Voice AI',weight:1}],blocked:[],sources:[],rank_error:null,items:[{...article,ranking:{id:article.id,matches:[{interest_id:'voice',score:1,quote:article.title}],reason,profile_version:1,ready_at:now.toISOString()}}]}})
 try{
  assert.equal(await f.host.admitNews(article,reason),'admitted');await f.settle()
  const feed=f.host.snapshot().feed.find(item=>item.subject_key==='news:'+article.id)!
  assert.equal(feed.arbitration?.tier,'digest','news waits for a digest instead of interrupting');assert.equal(f.proactive().length,0)
  // A snoozed item comes back on its own: the one path that brings a news item into the conversation by itself before digests are sent.
  await f.host.action({id:feed.id,action:'snooze',snooze_until:new Date(now.getTime()+3600_000).toISOString()});clock=new Date(now.getTime()+3600_000+1000);await f.host.flushNotifications();await f.settle()
  // A snoozed occurrence gets its own message id under the feed row's prefix.
  const message=f.proactive().find(m=>m.id.startsWith('feed:'+feed.id))
  assert.equal(envelope(message).kind,'news')
  assert.deepEqual(envelope(message).source,{type:'news',id:article.id,title:'Voice model 1'})
  assert.notEqual(feed.id,article.id)
 }finally{await f.close()}
})

test('a text change updates the message in place and does not push again; progress is low and silent; attention is pushed',async()=>{
 const f=await fixture()
 try{
  await f.host.taskResult('work-a','First');await f.settle()
  await f.host.taskResult('work-a','Second');await f.settle()
  const rows=f.proactive().filter(m=>m.id==='task:work-a')
  assert.deepEqual(rows.map(m=>m.text),['Second'],'same id, text replaced');assert.equal(f.pushes.length,1,'the update is not pushed')
  assert.equal(envelope(rows[0]).source.id,'work-a','the source stays stable across deliveries')
  await f.host.publishNotification(notice('progress',{kind:'task_progress'}),()=>true);await f.settle()
  const progress=f.proactive().find(m=>m.text==='progress\nprogress body')
  assert.deepEqual(envelope(progress),{v:1,kind:'task_progress',source:{type:'conversation',id:'progress',title:'progress'},admission:'gated',urgency:'low'})
  assert.equal(f.pushes.length,1,'low urgency is never pushed')
  await f.host.publishNotification(notice('alert',{kind:'attention_required'}),()=>true);await f.settle()
  const attention=f.proactive().find(m=>m.text==='alert\nalert body')
  assert.equal(envelope(attention).kind,'attention');assert.ok(attention!.id.startsWith('notification:'))
  assert.equal(f.pushes.length,2);assert.equal(f.pushes[1]!.notice.kind,'message');assert.equal(f.pushes[1]!.notice.message,attention!.id)
 }finally{await f.close()}
})

test('a waiting task asks for attention with a task source; approvals write no bubble and push nothing',async()=>{
 const f=await fixture()
 try{
  const task=await f.host.tasks.delegate('t',{conversation_id:'chat:main',goal:'Work',acceptance:[],origin_ref:'conversation:1'})
  await f.host.tasks.bindWork({task_id:task.id,goal_revision:0,control_revision:0},'work-x')
  f.host.setApprovalView(()=>({pending_approval:true,pending_approval_busy:false,pending_approval_id:'approval-1',kind:null,local_detail:null,operation_summary:'Delete a file',expires_at:null,work:{work_id:'work-x',project:'p',title:'t'}} as ApprovalView))
  await f.host.flushNotifications();await f.settle()
  assert.ok(f.host.notifications.snapshot().deliveries.some(d=>d.title==='需要你处理'),'the approval notice was delivered')
  assert.deepEqual(f.proactive(),[],'an approval has its card, not a bubble');assert.deepEqual(f.pushes,[])
  // progressDuringDecision: a task's progress while its approval is pending is not shown.
  await f.host.publishNotification(notice('during',{kind:'task_progress',guard:{requires_runtime:true,task_id:task.id,goal_revision:0}}),()=>true);await f.settle()
  assert.deepEqual(f.proactive(),[]);assert.deepEqual(f.pushes,[])
 }finally{await f.close()}
})

test('exempt deliveries skip the daily cap and quiet hours; gated ones are still held by both',async()=>{
 const quiet=await fixture({settings:{quiet_start:'00:00',quiet_end:'23:59'}})
 try{
  await quiet.host.publishNotification(notice('held'),()=>true);await quiet.settle()
  assert.deepEqual(quiet.proactive(),[],'a gated suggestion waits out quiet hours')
  const {run}=await completedRun(quiet.host);await quiet.host.publishScheduledResult(run.run_id)
  await quiet.host.deliverSpaceResult({id:'space-1',conversation:'chat:main',text:'Done',task:'t1'});await quiet.settle()
  assert.deepEqual(quiet.proactive().map(m=>m.id).sort(),['scheduled-result:'+run.run_id,'space-1'].sort(),'exempt messages land in quiet hours')
  assert.equal(quiet.pushes.length,1,'and the non-low one is pushed')
 }finally{await quiet.close()}
 const capped=await fixture({settings:{proactive_daily_cap:1}})
 try{
  await capped.host.publishNotification(notice('s1'),()=>true);await capped.host.publishNotification(notice('s2'),()=>true);await capped.settle()
  const status=(key:string)=>capped.host.notifications.snapshot().deliveries.find(d=>d.title===key)?.status
  assert.equal(status('s1'),'accepted');assert.equal(status('s2'),'pending','the cap still holds gated messages')
  const {run}=await completedRun(capped.host);await capped.host.publishScheduledResult(run.run_id);await capped.host.flushNotifications()
  await capped.host.deliverSpaceResult({id:'space-1',conversation:'chat:main',text:'Done',task:'t1'});await capped.settle()
  assert.ok(capped.proactive().some(m=>m.id==='scheduled-result:'+run.run_id)&&capped.proactive().some(m=>m.id==='space-1'),'exempt messages land over the cap')
  assert.equal(capped.host.notifications.deliveredToday(['brief','suggestion'],'UTC',now.getTime()),1,'and use none of it')
  assert.equal(status('s2'),'pending')
 }finally{await capped.close()}
})

test('the push runs after the commit and outside the write queue; a failing or missing push never affects the write',async()=>{
 // What each push saw: was its own message already on disk when it started, and could it write while it ran?
 const seen:{message:string|undefined;onDisk:boolean;wrote:boolean}[]=[]
 let pushed!:()=>void;const firstPush=new Promise<void>(resolve=>{pushed=resolve})
 const f=await fixture({push:async notice=>{
  // Read synchronously, before anything else can run: conversations live one file each beside the state file.
  const onDisk=(JSON.parse(readFileSync(join(new PersonalStore(f.path).conversationDirectory,Buffer.from(notice.conversation!,'utf8').toString('base64url')+'.json'),'utf8')) as {messages:Message[]}).messages.some(m=>m.id===notice.message)
  // A push awaited inside the write queue would hold this edit forever; give up after a second instead of hanging.
  const wrote=await Promise.race([f.host.syncConversations().edit(()=>{/* only waits its turn */}).then(()=>true),new Promise<false>(resolve=>setTimeout(()=>resolve(false),1000))])
  seen.push({message:notice.message,onDisk,wrote});pushed();throw Error('network down')
 }})
 try{
  await f.host.taskResult('work-a','Result');await Promise.race([firstPush,new Promise(resolve=>setTimeout(resolve,3000))]);await f.settle()
  assert.deepEqual(seen,[{message:'task:work-a',onDisk:true,wrote:true}],'the push saw its own message committed and the write queue free')
  f.host.proactivePush=()=>{throw Error('sync failure')}
  await f.host.taskResult('work-b','Result B');await f.settle()
  f.host.proactivePush=undefined
  await f.host.taskResult('work-c','Result C');await f.settle()
  assert.deepEqual(f.proactive().map(m=>m.id),['task:work-a','task:work-b','task:work-c'])
 }finally{await f.close()}
})

test('kept behaviour: an owner conversation of another generation gets nothing; an already generated reply is not repeated',async()=>{
 const f=await fixture()
 try{
  const task=await f.host.tasks.delegate('t',{conversation_id:'chat:main',conversation_generation:0,goal:'Work',acceptance:[],origin_ref:'conversation:1'})
  await f.host.tasks.bindWork({task_id:task.id,goal_revision:0,control_revision:0},'work-old');await f.host.rememberWorkOwner('work-old','chat:main')
  await f.host.command({type:'personal.command',request_id:'clear',method:'conversations.clear',params:{id:'chat:main'}})
  assert.notEqual(f.host.conversationSnapshot().items.find(c=>c.id==='chat:main')?.generation,0)
  await f.host.taskResult('work-old','Stale result');await f.settle()
  assert.deepEqual(f.proactive(),[],'the conversation was cleared since the task started');assert.equal(f.pushes.length,0)
  f.host.setConversationRuntime(()=>Promise.resolve({runTurn:()=>Promise.resolve({assistant:'Same answer'}),close:()=>Promise.resolve()}),()=>{/* no observer */})
  await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  const generation=f.host.conversationSnapshot().items.find(c=>c.id==='chat:main')!.generation
  const fresh=await f.host.tasks.delegate('t2',{conversation_id:'chat:main',conversation_generation:generation,goal:'Work',acceptance:[],origin_ref:'conversation:2'})
  await f.host.tasks.bindWork({task_id:fresh.id,goal_revision:0,control_revision:0},'work-new');await f.host.rememberWorkOwner('work-new','chat:main')
  await f.host.taskResult('work-new','Same answer');await f.settle()
  assert.deepEqual(f.proactive().filter(m=>m.text==='Same answer').map(m=>m.origin),[undefined],'alreadyGenerated: the reply is not repeated as a bubble')
  assert.ok(!f.proactive().some(m=>m.id==='task:work-new'));assert.ok(!f.pushes.some(p=>p.notice.kind==='result'))
  // The first task now waits on its lost session: a task_waiting attention notice, sourced to the task.
  const waiting=f.proactive().find(m=>m.text.startsWith('需要你处理'))
  assert.deepEqual(envelope(waiting).source,{type:'task',id:task.id,title:'需要你处理'});assert.equal(envelope(waiting).kind,'attention')
 }finally{await f.close()}
})

test('kept behaviour: a feed that is not written again is still pooled',async()=>{
 const f=await fixture()
 try{
  const {run}=await completedRun(f.host);await f.host.publishScheduledResult(run.run_id);await f.host.flushNotifications()
  assert.ok(f.pool.all().some(s=>s.content.personal_feed_id==='scheduled-result:'+run.run_id),'the scheduled feed is pooled though its bubble came from the outlet')
 }finally{await f.close()}
})
