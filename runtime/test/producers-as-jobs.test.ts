import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {createHash} from 'node:crypto'
import {BackgroundJobLedger,RECORD_ONLY,type BackgroundJob} from '../src/personal-agent/background-job.js'
import {ProjectDigests,type ProjectInput} from '../src/personal-agent/project-digests.js'
import {ProfileWarmup} from '../src/personal-agent/profile-warmup.js'
import {WorkbenchContext} from '../src/personal-agent/workbench-context.js'
import type {ContextInput} from '../src/personal-agent/context-candidates.js'
import {DailyWorkbench} from '../src/personal-agent/daily-workbench.js'
import {LifeService} from '../src/personal-agent/life.js'
import type {WorkbenchGenerator} from '../src/personal-agent/workbench-evidence.js'
import type {TimelineInput} from '../src/personal-agent/timeline-brief.js'

const pause=(ms:number)=>new Promise(resolve=>setTimeout(resolve,ms))
const until=async(check:()=>boolean)=>{for(let i=0;i<400&&!check();i++)await pause(5);assert.ok(check())}
async function withJob(name:string,run:(dir:string,job:BackgroundJob)=>Promise<void>){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'producer-job-')),ledger=new BackgroundJobLedger(join(dir,'jobs.json'))
 try{await ledger.open();await run(dir,ledger.job(name,RECORD_ONLY))}finally{await ledger.close();await rm(dir,{recursive:true,force:true})}
}
const outcomes=(job:BackgroundJob)=>job.runs().map(run=>run.outcome)

test('project digests: each batch is a recorded run, and a scheduled batch waits while the user is in a conversation',()=>withJob('project-digests',async(dir,job)=>{
 const file=(name:string,version='v1')=>({kind:'file' as const,id:'source:'+createHash('sha256').update(name).digest('hex').slice(0,12),version,content:name,source_id:'s',file_id:name,root:'/home/u/nova',rel_path:name,role:'document' as const,mtime_ms:Date.now(),priority:1})
 const answer=(projects:readonly ProjectInput[])=>({digests:projects.map(p=>({project_key:p.project_key,role:'own',summary:p.name+' summary',focus:null,next_step:null,refs:[{entry_id:p.documents[0]!.entry_id,version:p.documents[0]!.version}]}))})
 let busy=true,calls=0,fail=false,empty=false
 const service=new ProjectDigests(join(dir,'digests.json'),p=>{calls++;return fail?Promise.reject(Error('provider down')):Promise.resolve(empty?{digests:[]}:answer(p))},()=>undefined,{idleMs:10,job:()=>job,foregroundBusy:()=>busy,foregroundRetryMs:20})
 try{
  await service.open();service.update([file('README.md')]);await pause(150);assert.equal(calls,0);assert.deepEqual(job.runs(),[])
  // Once the conversation ends, the held batch starts on its own.
  busy=false;await until(()=>calls===1&&job.runs().length===1&&job.activeRuns().length===0);assert.deepEqual(outcomes(job),['completed']);assert.equal(job.runs()[0]!.model_calls,1)
  fail=true;service.update([file('README.md','v2')]);await until(()=>job.runs().length===2&&job.activeRuns().length===0);assert.deepEqual(outcomes(job),['completed','failed'])
  // A reply with no digest for the batch is a failed run, as the producer itself treats it.
  fail=false;empty=true;service.update([file('README.md','v3')]);await until(()=>job.runs().length===3&&job.activeRuns().length===0);assert.equal(outcomes(job)[2],'failed')
 }finally{await service.close()}
}))

test('profile warm-up: a generation is a recorded run, and an automatic one waits while the user is in a conversation',()=>withJob('profile-warmup',async(dir,job)=>{
 const entries=[{id:'a',version:1,content:'I study voice interfaces',origin:'stated' as const}],draft={about:{text:'I study voice interfaces',refs:[{entry_id:'a',version:1}]},work:[],interests:[]}
 let calls=0,busy=true
 const service=new ProfileWarmup(join(dir,'draft.json'),()=>{calls++;return calls===1?Promise.resolve(draft):Promise.reject(Error(calls===2?'provider down':'processing_consent_required'))},()=>undefined,{job:()=>job,foregroundBusy:()=>busy,foregroundRetryMs:20})
 try{
  await service.open();service.update(entries);await pause(150);assert.equal(calls,0);assert.equal(service.snapshot().status,'queued')
  // Once the conversation ends, the held generation starts on its own.
  busy=false;await until(()=>calls===1&&job.runs().length===1&&job.activeRuns().length===0);assert.deepEqual(outcomes(job),['completed'])
  await service.refresh(true);assert.equal(calls,2);await service.refresh(true);assert.equal(calls,3)
  // A provider failure is a failed run; withdrawn consent says nothing about the work.
  await until(()=>job.runs().length===3&&job.activeRuns().length===0);assert.deepEqual(outcomes(job),['completed','failed','cancelled'])
 }finally{await service.close()}
}))

test('context cards: a generation is a recorded run',()=>withJob('context-cards',async(dir,job)=>{
 const refs=[{entry_id:'source:nova',version:'v1'}],digests=[{project_key:'k',name:'nova',role:'own' as const,summary:'Voice agent',focus:'Fixing workbench content',next_step:null,refs}]
 const refFile=(ref:{entry_id:string;version:string}):Extract<ContextInput,{kind:'file'}>=>({kind:'file',id:ref.entry_id,version:ref.version,content:'Project notes.',source_id:'s',file_id:ref.entry_id,root:'/nova',rel_path:'notes.md',role:'document',mtime_ms:1,priority:1})
 const context=new WorkbenchContext(join(dir,'cards.json'),candidates=>Promise.resolve({cards:candidates.map(c=>({candidate_id:c.candidate_id,tab:c.tab,title:'Finish the digest layer',body:'一周里大部分事情都交给它。',why:null,next:null,refs}))}),()=>undefined,{job:()=>job})
 try{
  await context.open();context.update(digests.flatMap(d=>d.refs.map(refFile)),{items:digests,pending:0});await context.refresh()
  assert.deepEqual(outcomes(job),['completed']);await context.refresh();assert.equal(job.runs().length,1,'unchanged inputs start no run')
 }finally{await context.close()}
}))

test('daily workbench: a run that reaches the model is recorded once; a refresh with nothing new is not',()=>withJob('workbench',async(dir,job)=>{
 const input:TimelineInput={id:'m1',version:'1',text:'我会整理发布材料。长期目标是让助手成为每日工作入口。',kind:'im',group:'chat:a',relation:'self',author:{key:'me',kind:'person',is_user:true},observed_at:'2026-10-18T01:00:00Z'}
 let calls=0,scope='local',switchDuring=false
 const generate:WorkbenchGenerator=(request,signal)=>{calls++;if(switchDuring)scope='other';return answer(request,signal)}
 const answer:WorkbenchGenerator=request=>Promise.resolve(request.phase==='reconcile'?{groups:request.matters.map(m=>({members:[m.id],state:m.state,current:m.id,basis:[m.id]}))}:request.phase==='extract'?{matters:[]}:{matches:[],suggestions:[]})
 const life=new LifeService(join(dir,'life.json'));await life.open()
 const daily=new DailyWorkbench({path:join(dir,'daily.json'),life:()=>life,inputs:()=>Promise.resolve(switchDuring?[input,{...input,id:'m2',group:'chat:b'}]:[input]),timezone:()=>'Asia/Shanghai',now:()=>new Date('2026-10-18T03:00:00Z'),ready:()=>true,changed:()=>undefined,generate,scope:()=>scope,job:()=>job})
 try{
  await daily.open();await daily.refresh(true);assert.equal(daily.snapshot().error,null);assert.deepEqual(outcomes(job),['completed'])
  assert.equal(job.runs()[0]!.model_calls,calls);assert.ok(calls>0)
  await daily.refresh();assert.equal(job.runs().length,1)
  // The account changed while the model was answering: the run was stopped, it did not fail.
  switchDuring=true;await daily.refresh(false,true);assert.equal(daily.snapshot().status,'failed');assert.deepEqual(outcomes(job),['completed','cancelled'])
 }finally{await daily.close();await life.close()}
}))
