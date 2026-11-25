import {createHash,randomUUID} from 'node:crypto'
import {isDeepStrictEqual} from 'node:util'
import {z} from 'zod'
import {BoundedJsonStore} from '../storage/bounded-json.js'
import {canonicalJson} from '../text/canonical-json.js'

const id=z.string().min(1).max(512),instant=z.string().datetime(),count=z.number().int().nonnegative()
const runSchema=z.object({run_id:id,job:id,subject:id,tag:id,started_at:instant,ended_at:instant.nullable(),outcome:z.enum(['completed','failed','cancelled']).nullable(),model_calls:count,reserved_output_tokens:count})
export type JobRun=z.infer<typeof runSchema>
const stateSchema=z.object({jobs:z.record(z.string(),z.object({failures:count,next_attempt:instant})),runs:z.array(runSchema).max(1024)})
type State=z.infer<typeof stateSchema>
const empty=():State=>({jobs:{},runs:[]})
/** For a producer that only records its runs: it keeps its own budget and its own wait after failures. */
export const RECORD_ONLY:JobPolicy={maxCalls:Number.MAX_SAFE_INTEGER,maxTokens:Number.MAX_SAFE_INTEGER,backoff:()=>0}
/** A scheduled run held back by foreground work looks again this often. */
export const FOREGROUND_RETRY_MS=30_000
/** What the host gives a producer that runs as a job. */
export interface JobPort{readonly job?:()=>BackgroundJob;readonly foregroundBusy?:()=>boolean;/** How often a held run looks again; FOREGROUND_RETRY_MS unless given. */readonly foregroundRetryMs?:number}
/** Finished runs kept per job, for status and diagnostics: a busy job never pushes out another job's history. */
const RETAINED=50
/** Finished runs kept in all, whatever the number of jobs; well under the stored limit. */
const RETAINED_TOTAL=800

/** How a run ended: `cancelled` is a run stopped for a reason that says nothing about the work. */
export type JobOutcome='completed'|'failed'|'cancelled'
/** Open runs all stay. Of the finished ones each job keeps its newest, and the ledger as a whole keeps a bounded number. */
export function retainedRuns(runs:readonly JobRun[]):JobRun[]{
 // Oldest finish first: a long run that ends after many short ones is the newest, not the first to go.
 const ended=runs.filter(run=>run.ended_at).sort((a,b)=>a.ended_at!.localeCompare(b.ended_at!)),retire=new Set<string>()
 for(const name of new Set(ended.map(run=>run.job))){const own=ended.filter(run=>run.job===name);for(const run of own.slice(0,Math.max(0,own.length-RETAINED)))retire.add(run.run_id)}
 const kept=ended.filter(run=>!retire.has(run.run_id));for(const run of kept.slice(0,Math.max(0,kept.length-RETAINED_TOTAL)))retire.add(run.run_id)
 return runs.filter(run=>!retire.has(run.run_id))
}
export interface JobPolicy{
 /** Model calls and reserved output tokens one run may spend. */
 readonly maxCalls:number
 readonly maxTokens:number
 /** Milliseconds to wait after the nth consecutive failure (n starts at 1). */
 readonly backoff:(failures:number)=>number
}

/**
 * Durable state of the host's background jobs: each job's runs, what a run has spent, and the backoff after failures.
 * A job is work the host starts for itself. It has no task, no conversation and nothing a user can open.
 */
export class BackgroundJobLedger{
 #state:State=empty();#tail:Promise<unknown>=Promise.resolve();#store:BoundedJsonStore<State>;#jobs=new Map<string,BackgroundJob>()
 constructor(readonly path:string,readonly changed:(job:string)=>void=()=>{/* no observer */},readonly now:()=>Date=()=>new Date()){this.#store=new BoundedJsonStore(path,stateSchema)}
 // Everything here can be rebuilt: an unreadable file costs a backoff and some history, never a start-up.
 async open(){try{this.#state=await this.#store.read(empty())}catch{this.#state=empty()}}
 async close(){await this.#tail}
 /** One handle per name; the policy of the first call stands. */
 job(name:string,policy:JobPolicy):BackgroundJob{let job=this.#jobs.get(name);if(!job){job=new BackgroundJob(this,id.parse(name),policy);this.#jobs.set(name,job)}return job}
 read(){return this.#state}
 mutate<T>(job:string,change:(next:State)=>T):Promise<T>{
  const pending=this.#tail.then(async()=>{
   const next=structuredClone(this.#state),result=change(next)
   next.runs=retainedRuns(next.runs)
   if(isDeepStrictEqual(next,this.#state))return result
   await this.#store.write(next);this.#state=next
   try{this.changed(job)}catch{/* persistence already committed */}
   return result
  })
  this.#tail=pending.catch(()=>{/* no observer */});return pending
 }
}

/**
 * One background job. The durable half records runs, budget and backoff in the ledger; the in-memory half lets one piece
 * of work run at a time, aborts it on close and lets shutdown wait for it.
 */
export class BackgroundJob{
 constructor(readonly ledger:BackgroundJobLedger,readonly name:string,readonly policy:JobPolicy){}
 /** Runs of this job, oldest first. */
 runs():JobRun[]{return structuredClone(this.ledger.read().runs.filter(run=>run.job===this.name))}
 activeRuns():JobRun[]{return this.runs().filter(run=>!run.ended_at)}
 getRun(runId:string):JobRun{const run=this.ledger.read().runs.find(run=>run.job===this.name&&run.run_id===runId);if(!run)throw Error('job_run_not_found');return structuredClone(run)}
 get failures(){return this.ledger.read().jobs[this.name]?.failures??0}
 /** False while the job is backing off after a failure. */
 ready(){return this.retryIn()===0}
 /** Milliseconds until the backoff ends; 0 when the job may start. */
 retryIn(){const state=this.ledger.read().jobs[this.name];return state?Math.max(0,Date.parse(state.next_attempt)-+this.ledger.now()):0}
 /** Starts the run for this subject and tag, or returns the one already recorded for them. `force` is a run the user asked for: it does not wait out a backoff. */
 start(subject:string,tag:string,force=false):Promise<JobRun>{
  return this.ledger.mutate(this.name,next=>{
   const run_id=createHash('sha256').update(canonicalJson([this.name,id.parse(subject),id.parse(tag)])).digest('hex'),prior=next.runs.find(run=>run.run_id===run_id)
   if(prior)return structuredClone(prior)
   if(!force&&!this.ready())throw Error('job_backoff')
   if(next.runs.some(run=>run.job===this.name&&!run.ended_at))throw Error('job_running')
   const run:JobRun={run_id,job:this.name,subject,tag,started_at:this.ledger.now().toISOString(),ended_at:null,outcome:null,model_calls:0,reserved_output_tokens:0}
   next.runs.push(run);return structuredClone(run)
  })
 }
 /** Reserves one model call before it is made; a run that has spent its budget gets no more. */
 reserve(runId:string,maxTokens:number):Promise<void>{
  return this.ledger.mutate(this.name,next=>{
   const run=next.runs.find(run=>run.job===this.name&&run.run_id===runId);if(!run||run.ended_at)throw Error('job_run_ended')
   if(run.model_calls>=this.policy.maxCalls||run.reserved_output_tokens+maxTokens>this.policy.maxTokens)throw Error('job_budget_exhausted')
   run.model_calls++;run.reserved_output_tokens+=maxTokens
  })
 }
 /**
  * Ends a run once; a success clears the backoff, a failure lengthens it, and a cancelled run (stopped for a reason that
  * says nothing about the work) leaves it alone. `modelCalls` records calls the run counted itself instead of reserving.
  */
 finish(runId:string,outcome:JobOutcome,modelCalls?:number):Promise<JobRun>{
  return this.ledger.mutate(this.name,next=>{
   const run=next.runs.find(run=>run.job===this.name&&run.run_id===runId);if(!run)throw Error('job_run_not_found')
   if(run.ended_at)return structuredClone(run)
   const now=this.ledger.now();run.ended_at=now.toISOString();run.outcome=outcome;if(modelCalls!==undefined)run.model_calls=modelCalls
   if(outcome==='cancelled')return structuredClone(run)
   const failures=outcome==='completed'?0:(next.jobs[this.name]?.failures??0)+1
   next.jobs[this.name]={failures,next_attempt:new Date(now.getTime()+(failures?this.policy.backoff(failures):0)).toISOString()}
   return structuredClone(run)
  })
 }
 /** Ends every run still open as cancelled: for a job that runs one piece of work at a time, they are records that lost their ending. */
 async cancelActive(){for(const stale of this.activeRuns())await this.finish(stale.run_id,'cancelled').catch(()=>undefined)}
 /**
  * Opens the record of one run for a producer that schedules itself, and returns how to close it. The record is
  * bookkeeping: a ledger that cannot take it never stops the work, so neither step throws. The producer runs one piece
  * of work at a time, so a run still open here lost its ending to a failed write and is closed first. Every call is a
 * run of its own, whatever the label.
  */
 async begin(label:string):Promise<(outcome:JobOutcome,modelCalls?:number)=>Promise<void>>{
  let run:JobRun|undefined
  try{await this.cancelActive();run=await this.start((label+':'+this.ledger.now().toISOString()).slice(0,400)+':'+randomUUID(),this.name,true)}catch{/* unrecorded */}
  return async(outcome,modelCalls)=>{if(run)await this.finish(run.run_id,outcome,modelCalls).catch(()=>undefined)}
 }

 #running:Promise<void>|undefined;#abort=new AbortController();#stopped=false
 get busy(){return !!this.#running}
 get stopped(){return this.#stopped}
 /** Aborted when the job closes; stays aborted until the next open. */
 get signal():AbortSignal{return this.#abort.signal}
 open(){if(this.#stopped){this.#abort=new AbortController();this.#stopped=false}}
 /** Stops new work, aborts the work in flight and waits for it. */
 async close(){this.#stopped=true;this.#abort.abort();try{await this.#running}catch{/* settled on the next start */}}
 /** Resolves when the work in flight, if any, has finished. */
 idle(){return this.#running??Promise.resolve()}
 /** Runs one piece of work as the job's only one. The caller checks busy and stopped first. */
 launch(work:()=>Promise<void>):Promise<void>{
  if(this.#running||this.#stopped)return Promise.reject(Error('job_busy'))
  const running=work().finally(()=>{if(this.#running===running)this.#running=undefined})
  this.#running=running;return running
 }
}
