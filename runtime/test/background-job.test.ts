import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,rm,realpath,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {BackgroundJobLedger,retainedRuns} from '../src/personal-agent/background-job.js'

const policy={maxCalls:3,maxTokens:5000,backoff:(failures:number)=>60000*2**(failures-1)}

test('a job records its runs, holds one at a time, enforces the run budget and backs off after failures across restarts',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'job-ledger-')),path=join(dir,'jobs.json');let now=new Date('2026-10-12T01:00:00Z'),changes=0
 const ledger=new BackgroundJobLedger(path,()=>{changes++},()=>now)
 try{
  await ledger.open();const job=ledger.job('sample',policy);assert.equal(ledger.job('sample',policy),job)
  assert.equal(job.ready(),true);assert.deepEqual(job.runs(),[])
  const run=await job.start('batch-1','recipe');assert.equal(changes,1)
  assert.deepEqual(await job.start('batch-1','recipe'),run,'the same subject and tag are the same run')
  await assert.rejects(job.start('batch-2','recipe'),/job_running/)
  const other=ledger.job('other',policy),long=await other.start('batch-1','recipe');assert.equal(long.job,'other','jobs do not hold each other')
  for(let n=0;n<3;n++)await job.reserve(run.run_id,1000)
  await assert.rejects(job.reserve(run.run_id,1000),/job_budget_exhausted/)
  await ledger.close()

  const reopened=new BackgroundJobLedger(path,undefined,()=>now);await reopened.open();const again=reopened.job('sample',policy)
  assert.deepEqual(again.activeRuns().map(item=>[item.run_id,item.model_calls,item.reserved_output_tokens]),[[run.run_id,3,3000]])
  assert.equal((await again.finish(run.run_id,'failed')).outcome,'failed');assert.equal(again.failures,1);assert.equal(again.ready(),false)
  assert.equal((await again.finish(run.run_id,'completed')).outcome,'failed','a run ends once')
  await assert.rejects(again.reserve(run.run_id,1),/job_run_ended/)
  await assert.rejects(again.start('batch-2','recipe'),/job_backoff/)
  now=new Date(now.getTime()+60000);const second=await again.start('batch-2','recipe')
  await again.finish(second.run_id,'failed');now=new Date(now.getTime()+60000);assert.equal(again.ready(),false,'the wait doubles')
  now=new Date(now.getTime()+60000);const third=await again.start('batch-3','recipe');await again.reserve(third.run_id,4000)
  await assert.rejects(again.reserve(third.run_id,1001),/job_budget_exhausted/)
  await again.finish(third.run_id,'completed');assert.equal(again.failures,0);assert.equal(again.ready(),true)
  // Finished runs are bounded per job; the newest stay, and a busy job never pushes out another job's history.
  for(let n=0;n<220;n++){const extra=await again.start('more-'+n,'recipe');await again.finish(extra.run_id,'completed')}
  // A run that started first and finished last is the newest.
  now=new Date(now.getTime()+1000);await reopened.job('other',policy).finish(long.run_id,'completed');assert.equal(reopened.job('other',policy).getRun(long.run_id).outcome,'completed')
  assert.equal(again.runs().length,50);assert.equal(reopened.job('other',policy).runs().length,1);assert.equal(again.runs().at(-1)!.subject,'more-219')
  await reopened.close()

  // Derived state: a file that cannot be read starts empty instead of stopping the host.
  await writeFile(path,'{not json');const broken=new BackgroundJobLedger(path);await broken.open()
  assert.deepEqual(broken.job('sample',policy).runs(),[]);await broken.close()
 }finally{await rm(dir,{recursive:true,force:true})}
})

test('one piece of work at a time; closing aborts it, waits for it and admits nothing until reopened',async()=>{
 const job=new BackgroundJobLedger(join(tmpdir(),'unused-job-ledger.json')).job('sample',policy)
 let release!:()=>void;const held=new Promise<void>(resolve=>{release=resolve});let finished=false
 const first=job.launch(async()=>{await held;finished=true})
 assert.equal(job.busy,true);await assert.rejects(job.launch(()=>Promise.resolve()),/job_busy/)
 const signal=job.signal,closing=job.close();assert.equal(signal.aborted,true);assert.equal(job.stopped,true)
 release();await closing;await first;assert.equal(finished,true);assert.equal(job.busy,false)
 await assert.rejects(job.launch(()=>Promise.resolve()),/job_busy/)
 job.open();assert.equal(job.signal.aborted,false);await job.launch(()=>Promise.resolve());await job.idle()
 // Work that throws frees the job and is not rethrown by close.
 await assert.rejects(job.launch(()=>Promise.reject(Error('boom'))),/boom/);assert.equal(job.busy,false)
})

test('every recorded run of a self-scheduling producer is its own run, and a ledger that cannot write never stops the work',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'job-begin-')),fixed=new Date('2026-10-12T01:00:00Z')
 try{
  const ledger=new BackgroundJobLedger(join(dir,'jobs.json'),undefined,()=>fixed);await ledger.open();const job=ledger.job('sample',policy)
  await (await job.begin('same inputs'))('completed');await (await job.begin('same inputs'))('failed')
  assert.deepEqual(job.runs().map(run=>run.outcome),['completed','failed'])
  // A run left open (its ending was never written) is closed by the next one.
  await job.begin('left open');await (await job.begin('next'))('completed')
  assert.deepEqual(job.runs().map(run=>run.outcome),['completed','failed','cancelled','completed']);await ledger.close()
  const broken=new BackgroundJobLedger(join(dir,'missing-directory','jobs.json'));await broken.open()
  const end=await broken.job('sample',policy).begin('unwritable');await end('completed');await broken.close()
 }finally{await rm(dir,{recursive:true,force:true})}
})

test('finished runs are kept per job and bounded in all; open runs always stay; the observer is told which job changed',async()=>{
 const run=(job:string,n:number,ended=true)=>({run_id:job+':'+n,job,subject:'s',tag:'t',started_at:'2026-10-12T01:00:00.000Z',ended_at:ended?new Date(Date.UTC(2026,9,12,1,0,n)).toISOString():null,outcome:ended?'completed' as const:null,model_calls:0,reserved_output_tokens:0})
 const many=Array.from({length:20},(_,job)=>Array.from({length:60},(_,n)=>run('job'+job,n))).flat(),open=run('job0',999,false)
 const kept=retainedRuns([...many,open])
 assert.equal(kept.filter(item=>item.ended_at).length,800);assert.ok(kept.includes(open))
 assert.ok(kept.filter(item=>item.job==='job3'&&item.ended_at).length<=50);assert.ok(kept.some(item=>item.run_id==='job3:59'),'the newest of each job stay')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'job-observer-')),told:string[]=[]
 try{
  const ledger=new BackgroundJobLedger(join(dir,'jobs.json'),job=>{told.push(job)});await ledger.open()
  const first=await ledger.job('one',policy).start('a','t');await ledger.job('two',policy).start('a','t');await ledger.job('one',policy).finish(first.run_id,'completed')
  assert.deepEqual(told,['one','two','one'])
  await ledger.job('two',policy).cancelActive();assert.deepEqual(ledger.job('two',policy).runs().map(item=>item.outcome),['cancelled']);await ledger.close()
 }finally{await rm(dir,{recursive:true,force:true})}
})
