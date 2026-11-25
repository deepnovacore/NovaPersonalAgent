import {createHash} from 'node:crypto'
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
/** Finished runs kept per ledger, for status and diagnostics. */
const RETAINED=200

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
 constructor(readonly path:string,readonly changed:()=>void=()=>{/* no observer */},readonly now:()=>Date=()=>new Date()){this.#store=new BoundedJsonStore(path,stateSchema)}
 // Everything here can be rebuilt: an unreadable file costs a backoff and some history, never a start-up.
 async open(){try{this.#state=await this.#store.read(empty())}catch{this.#state=empty()}}
 async close(){await this.#tail}
 /** One handle per name; the policy of the first call stands. */
 job(name:string,policy:JobPolicy):BackgroundJob{let job=this.#jobs.get(name);if(!job){job=new BackgroundJob(this,id.parse(name),policy);this.#jobs.set(name,job)}return job}
 read(){return this.#state}
 mutate<T>(change:(next:State)=>T):Promise<T>{
  const pending=this.#tail.then(async()=>{
   const next=structuredClone(this.#state),result=change(next)
   // Oldest finish first: a long run that ends after many short ones is the newest, not the first to go.
   const ended=next.runs.filter(run=>run.ended_at).sort((a,b)=>a.ended_at!.localeCompare(b.ended_at!)),retire=new Set(ended.slice(0,Math.max(0,ended.length-RETAINED)).map(run=>run.run_id))
   next.runs=next.runs.filter(run=>!retire.has(run.run_id))
   if(isDeepStrictEqual(next,this.#state))return result
   await this.#store.write(next);this.#state=next
   try{this.changed()}catch{/* persistence already committed */}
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
  return this.ledger.mutate(next=>{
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
  return this.ledger.mutate(next=>{
   const run=next.runs.find(run=>run.job===this.name&&run.run_id===runId);if(!run||run.ended_at)throw Error('job_run_ended')
   if(run.model_calls>=this.policy.maxCalls||run.reserved_output_tokens+maxTokens>this.policy.maxTokens)throw Error('job_budget_exhausted')
   run.model_calls++;run.reserved_output_tokens+=maxTokens
  })
 }
 /**
  * Ends a run once; a success clears the backoff, a failure lengthens it, and a cancelled run (stopped for a reason that
  * says nothing about the work) leaves it alone. `modelCalls` records calls the run counted itself instead of reserving.
  */
 finish(runId:string,outcome:'completed'|'failed'|'cancelled',modelCalls?:number):Promise<JobRun>{
  return this.ledger.mutate(next=>{
   const run=next.runs.find(run=>run.job===this.name&&run.run_id===runId);if(!run)throw Error('job_run_not_found')
   if(run.ended_at)return structuredClone(run)
   const now=this.ledger.now();run.ended_at=now.toISOString();run.outcome=outcome;if(modelCalls!==undefined)run.model_calls=modelCalls
   if(outcome==='cancelled')return structuredClone(run)
   const failures=outcome==='completed'?0:(next.jobs[this.name]?.failures??0)+1
   next.jobs[this.name]={failures,next_attempt:new Date(now.getTime()+(failures?this.policy.backoff(failures):0)).toISOString()}
   return structuredClone(run)
  })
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
