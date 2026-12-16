import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {TimelineBrief,type TimelineInput,type TimelineGenerator} from '../src/personal-agent/timeline-brief.js'
import {BackgroundJobLedger} from '../src/personal-agent/background-job.js'

const input:TimelineInput={id:'message',version:'v1',kind:'im',text:'Synthetic node is still down',observed_at:'2026-10-17T01:00:00Z',relation:'participant'}
const reply={cards:[{category:'需要关注',title:'Check the node',why_now:'Repeated alert needs checking',facts:[{text:'The node is down',quote:'node is still down',ref:'message'}],uncertainty:'No recovery confirmed',actions:[{label:'Draft a question',kind:'draft' as const}],refs:['message']}]}
const policy={maxCalls:1000,maxTokens:1e9,backoff:(failures:number)=>60000*2**(failures-1)}
const pause=(ms:number)=>new Promise(resolve=>setTimeout(resolve,ms))
async function fixture(run:(f:{dir:string;ledger:BackgroundJobLedger;make:(generate:TimelineGenerator,busy?:()=>boolean)=>TimelineBrief})=>Promise<void>){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-job-')),ledger=new BackgroundJobLedger(join(dir,'jobs.json')),briefs:TimelineBrief[]=[]
 try{
  await ledger.open()
  await run({dir,ledger,make:(generate,busy)=>{const brief=new TimelineBrief(join(dir,'timeline.json'),generate,()=>undefined,{job:()=>ledger.job('timeline',policy),...(busy?{foregroundBusy:busy}:{})});briefs.push(brief);return brief}})
 }finally{for(const brief of briefs)await brief.close();await ledger.close();await rm(dir,{recursive:true,force:true})}
}

test('a first synthesis that keeps failing backs off instead of retrying every second; a refresh the user asks for still runs',()=>fixture(async f=>{
 let calls=0;const brief=f.make(()=>{calls++;return Promise.reject(Error('model unavailable'))}),job=f.ledger.job('timeline',policy)
 await brief.open();brief.startGeneration();brief.update([input],'2026-10-17','Asia/Shanghai')
 await pause(3600)
 assert.equal(brief.snapshot().status,'failed');assert.equal(calls,1)
 assert.deepEqual(job.runs().map(run=>run.outcome),['failed']);assert.equal(job.failures,1);assert.equal(job.ready(),false)
 await brief.refresh();assert.equal(calls,2);assert.equal(job.failures,2)
}))

test('a synthesis is recorded with its model calls; one with failed batches counts as failed',()=>fixture(async f=>{
 let failed=false
 const diagnostics=()=>({input_count:1,selected_inputs:1,screened_topics:1,composition_batches:2,pending_batches:0,failed_batches:failed?[{batch:1,reason:'generation_failed'}]:[],stages:[]})
 const brief=f.make((_inputs,_context,_signal,_progress,run)=>{run?.onModelCall?.();run?.onModelCall?.();return Promise.resolve({...reply,diagnostics:diagnostics()})}),job=f.ledger.job('timeline',policy)
 await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');await brief.refresh()
 assert.deepEqual(job.runs().map(run=>[run.outcome,run.model_calls,run.tag]),[['completed',2,'timeline']]);assert.equal(job.ready(),true)
 failed=true;brief.update([input,{...input,id:'second'}],'2026-10-17','Asia/Shanghai');await brief.refresh()
 assert.equal(brief.snapshot().cards.length,1,'the batches that succeeded are still published')
 assert.deepEqual(job.runs().map(run=>run.outcome),['completed','failed']);assert.equal(job.ready(),false)
}))

test('a scheduled synthesis does not start while the user is in a conversation; a refresh the user asks for does',()=>fixture(async f=>{
 let calls=0;const brief=f.make(()=>{calls++;return Promise.resolve(reply)},()=>true)
 await brief.open();brief.startGeneration();brief.update([input],'2026-10-17','Asia/Shanghai')
 await pause(1500);assert.equal(calls,0);assert.equal(brief.snapshot().status,'queued')
 await brief.refresh();assert.equal(calls,1);assert.equal(brief.snapshot().cards.length,1)
}))

test('a synthesis stopped by changed inputs, and one an earlier process left unfinished, end as cancelled without backing off',()=>fixture(async f=>{
 const job=f.ledger.job('timeline',policy),stale=await job.start('left-by-an-earlier-process','timeline')
 let started!:()=>void;const generating=new Promise<void>(resolve=>{started=resolve})
 const brief=f.make((_inputs,_context,signal)=>new Promise((_resolve,reject)=>{started();signal.addEventListener('abort',()=>reject(Error('aborted')))}))
 await brief.open();assert.equal(job.getRun(stale.run_id).outcome,'cancelled')
 brief.update([input],'2026-10-17','Asia/Shanghai');const running=brief.refresh();await generating
 brief.update([{...input,version:'v2',kind:'file'}],'2026-10-18','Asia/Shanghai');await running
 assert.deepEqual(job.runs().map(run=>run.outcome),['cancelled','cancelled']);assert.equal(job.failures,0);assert.equal(job.ready(),true)
}))

test('a published card goes back to the model only while every source it was written from is an input of the run',()=>fixture(async f=>{
 const other:TimelineInput={...input,id:'mail',kind:'mail',text:'Synthetic invoice is overdue'}
 const both={cards:[{...reply.cards[0]!,title:'Node and invoice',facts:[{text:'The node is down',quote:'node is still down',ref:'message'},{text:'The invoice is overdue',quote:'invoice is overdue',ref:'mail'}],refs:['message','mail']}]}
 const seen:(string[]|undefined)[]=[]
 const brief=f.make((_inputs,context)=>{seen.push(context.prior_cards?.map(card=>card.title));return Promise.resolve(seen.length===1?both:{cards:[]})})
 await brief.open();brief.update([input,other],'2026-10-17','Asia/Shanghai');await brief.refresh();assert.equal(brief.snapshot().cards.length,1)
 // Every source still there: the card is offered for revision.
 const added:TimelineInput={...input,id:'new',text:'Synthetic disk is filling up'}
 brief.update([input,other,added],'2026-10-17','Asia/Shanghai');await brief.refresh();assert.deepEqual(seen[1],['Node and invoice'])
 // The mail was withdrawn: the card stays on screen as history, but its text is not sent again.
 brief.update([input,added,{...input,id:'newer',text:'Synthetic fan is failing'}],'2026-10-17','Asia/Shanghai');await brief.refresh()
 assert.equal(seen[2],undefined);assert.equal(brief.snapshot().cards.length,1)
}))

test('a card written from an earlier version of a note is not sent back once the note was corrected',()=>fixture(async f=>{
 const note:TimelineInput={id:'memory:note',version:'v1',kind:'memory',text:'Synthetic plan: ship on Friday',observed_at:'2026-10-17T01:00:00Z'}
 const card={cards:[{...reply.cards[0]!,title:'Ship on Friday',facts:[{text:'Ship on Friday',quote:'ship on Friday',ref:'memory:note'}],refs:['memory:note']}]}
 const seen:(string[]|undefined)[]=[]
 const brief=f.make((_inputs,context)=>{seen.push(context.prior_cards?.map(item=>item.title));return Promise.resolve(seen.length===1?card:{cards:[]})})
 await brief.open();brief.update([note],'2026-10-17','Asia/Shanghai');await brief.refresh();assert.equal(brief.snapshot().cards.length,1)
 brief.update([{...note,version:'v2',text:'Synthetic plan: date withdrawn'}],'2026-10-17','Asia/Shanghai');await brief.refresh()
 assert.deepEqual(seen,[undefined,undefined],'the old wording never reaches the model again')
}))

test('messages replaced every minute for an hour stop the synthesis, which waits for them to settle instead of restarting each minute',async t=>{
 t.mock.timers.enable({apis:['setTimeout','Date'],now:Date.parse('2026-10-17T02:00:00Z')})
 // File writes and the job ledger finish on real I/O, which mocked timers do not advance.
 const drain=async(until?:()=>boolean)=>{const end=performance.now()+(until?5000:40);while(performance.now()<end&&!until?.())await new Promise(resolve=>setImmediate(resolve))}
 const minute=60_000,ids=Array.from({length:80},(_,i)=>'m'+i)
 const pool=(replaced:number)=>ids.map((id,i):TimelineInput=>({...input,id:i<replaced?id+'-again':id,text:'Synthetic message '+i}))
 await fixture(async f=>{
  let starts=0;const brief=f.make((_inputs,_context,signal)=>new Promise((_resolve,reject)=>{starts++;signal.addEventListener('abort',()=>reject(Error('aborted')))}))
  await brief.open();brief.startGeneration();brief.update(pool(0),'2026-10-17','Asia/Shanghai')
  t.mock.timers.tick(1000);await drain(()=>starts===1);assert.equal(starts,1)
  // A re-import records one message again under a new id each minute: the earlier id is withdrawn.
  brief.update(pool(1),'2026-10-17','Asia/Shanghai');await drain();t.mock.timers.tick(minute);await drain(()=>starts===2)
  for(let replaced=2;replaced<=20;replaced++){brief.update(pool(replaced),'2026-10-17','Asia/Shanghai');await drain();t.mock.timers.tick(minute);await drain()}
  assert.equal(starts,2,'one ordinary restart a minute after the first stop, then none while messages keep being withdrawn')
  for(let i=0;i<3;i++){t.mock.timers.tick(minute);await drain()}
  assert.equal(starts,2,'four quiet minutes are not yet settled')
  for(let i=0;i<2;i++){t.mock.timers.tick(minute);await drain(()=>starts===3)}
  assert.equal(starts,3,'one run once they settle')
 })
})

test('a source that never quiets down still gets a run half an hour after the second stop in a row',async t=>{
 t.mock.timers.enable({apis:['setTimeout','Date'],now:Date.parse('2026-10-17T02:00:00Z')})
 const drain=async(until?:()=>boolean)=>{const end=performance.now()+(until?5000:40);while(performance.now()<end&&!until?.())await new Promise(resolve=>setImmediate(resolve))}
 const minute=60_000,ids=Array.from({length:80},(_,i)=>'m'+i)
 const pool=(replaced:number)=>ids.map((id,i):TimelineInput=>({...input,id:i<replaced?id+'-again':id,text:'Synthetic message '+i}))
 await fixture(async f=>{
  let starts=0;const brief=f.make((_inputs,_context,signal)=>new Promise((_resolve,reject)=>{starts++;signal.addEventListener('abort',()=>reject(Error('aborted')))}))
  await brief.open();brief.startGeneration();brief.update(pool(0),'2026-10-17','Asia/Shanghai')
  t.mock.timers.tick(1000);await drain(()=>starts===1);assert.equal(starts,1)
  // The first stop restarts a minute later as before; the second (at 1 min) begins the wait.
  brief.update(pool(1),'2026-10-17','Asia/Shanghai');await drain();t.mock.timers.tick(minute);await drain(()=>starts===2)
  for(let replaced=2;replaced<=30;replaced++){brief.update(pool(replaced),'2026-10-17','Asia/Shanghai');await drain();t.mock.timers.tick(minute);await drain()}
  assert.equal(starts,2,'still waiting 29 minutes after the second stop')
  brief.update(pool(31),'2026-10-17','Asia/Shanghai');await drain();t.mock.timers.tick(minute);await drain(()=>starts===3)
  assert.equal(starts,3)
 })
})
