import {effectiveTimezone} from './daily-brief.js'
import {lifeEvidenceMatches} from './life.js'
import {withUsageContext} from '../usage/context.js'
import {inspectProject} from './project-history.js'
import {basename} from 'node:path'
import {emptyUnderstanding,understandingSourceTags,type UnderstandingSnapshot,type UnderstandingProducts,type ProductGenerationContext} from './understanding-products.js'
import type {WorkbenchContext} from './workbench-context.js'
import {canonicalJson} from '../text/canonical-json.js'
import {profileSourceInput} from '../memory-substrate/profile-source-input.js'
import type {EvidenceRecord} from '../memory-substrate/store.js'
import {createHash} from 'node:crypto'
import {z} from 'zod'
import {processingRefSchema,type ProcessingBatch,type ProcessingRequest,type ProcessingObservation} from '../memory-substrate/source-processing.js'
import type {PersonalAgentHost} from './host.js'
import type {BackgroundJob,JobOutcome,JobRun} from './background-job.js'
import type {ProfileInput,ProfileDraft,ProfileObservation,ProfileCandidates} from './profile-warmup.js'
import type {ProfileHistoryItem} from '../memory-substrate/source-processing.js'
import {appendProfileEntries,visibleProfile} from './profile-entries.js'
import {PROFILE_STATEMENT_LOCATOR} from '../memory-substrate/profile-statement.js'

const batchResult=z.object({batch:z.custom<ProcessingBatch>(),valid:z.boolean(),observed:z.boolean().optional(),published:z.boolean().optional()})
const originalSchema=z.object({items:z.array(processingRefSchema.and(z.object({source_key:z.string(),text:z.string(),version:z.string(),source_kind:z.string(),observed_at:z.string(),locator:z.string(),source_metadata:z.record(z.string(),z.unknown()).nullable()})))})

/** Runs each claimed source batch through fixed steps in this process, as a background job. Woken by the host's tick; owns no timer. */
/** The introduction the user wrote themself (empty text: cleared), and what each shown profile entry was read from. */
export interface WrittenAbout {text:string;version:number;at:string}
export type ItemSources=Record<string,{observed_at:string;type:string;provider?:string;text:string}[]>
/**
 * How often incoming messages are organized while they only trickle in (12-15: organizing one or two messages at a time ran
 * the products and profile calls each time). A quiet stretch is organized at most once per `windowMs`, or as soon as
 * `pendingChanges` source changes have piled up; once started it drains the queue, so a backlog keeps full speed. Anything
 * the user wrote or asked for, a recipe change and a fresh start are never held.
 */
export const SOURCE_PROCESSING_CADENCE={windowMs:30*60_000,pendingChanges:50}
export class SourceProcessingAgent{
 constructor(readonly host:PersonalAgentHost){}
 /** Budget of one batch, and the wait after consecutive failed batches: one minute doubling up to an hour. */
 get job():BackgroundJob{return this.host.jobs.job('source-processing',{maxCalls:8,maxTokens:64000,backoff:failures=>Math.min(3600000,60000*2**Math.min(failures-1,6))})}
 #products=emptyUnderstanding();#history:ProfileHistoryItem[]=[];#refreshPending=false;#revision=0;#error=false;#loaded=false;#lastGitCheck=0;#gitOffset=0
 /** A drain under way (it runs until the queue is empty), and when the last one ended. */
 #draining=false;#drainedAt=Number.NEGATIVE_INFINITY
 #admit(status:{active_batch:ProcessingBatch|null;pending_changes?:number;immediate?:boolean}){
  if(this.#draining||status.active_batch||status.immediate!==false||!status.pending_changes)return true
  return status.pending_changes>=SOURCE_PROCESSING_CADENCE.pendingChanges||this.host.sourceProcessingNow()-this.#drainedAt>=SOURCE_PROCESSING_CADENCE.windowMs
 }
 get enabled(){return !!this.host.options.memory()?.sourceProcessing}
 #source(item:UnderstandingProducts['suggestions'][number]){const anchor=item.anchor,ref=anchor&&item.refs.find(ref=>ref.entry_id===anchor.entry_id);return anchor?.quote&&ref?{candidate_id:item.id,refs:[{...ref,version:String(ref.version),quote:anchor.quote}]}:undefined}
 #captured(item:UnderstandingProducts['suggestions'][number]){
  const life=this.host.life.snapshot(),rows=item.kind==='goal'?life.goals:item.kind==='idea'?life.ideas:life.todos,source=this.#source(item)
  return rows.find(row=>row.source_suggestion_id===item.id||(!item.todo_id&&source&&lifeEvidenceMatches(source.refs,[...(row.workbench_source?.refs??[]),...(row.suggestion_source?.refs??[])])))
 }
 #account(){const feishu:unknown=this.host.snapshot().feishu;return typeof feishu==='object'&&feishu!==null&&'account_id' in feishu?feishu.account_id:undefined}
 snapshot(){const products=structuredClone(this.#products);products.suggestions=products.suggestions.filter(item=>item.kind!=='action'&&!this.#captured(item));return products}
 #presentationAccount:string|undefined
 #writtenAbout:WrittenAbout|null=null
 #itemSources:ItemSources={}
 setPresentationAccount(account:string|undefined){if(account!==this.#presentationAccount){this.#products=emptyUnderstanding();this.#history=[];this.#writtenAbout=null;this.#itemSources={};this.#refreshPending=false;this.#error=false;this.#loaded=false;this.#revision++;this.#presentationAccount=account}}
 async reload(){
  if(!this.enabled)return
  const account=this.#account()
  const revision=++this.#revision
  try{const snapshot=await this.operation({action:'products',presentation:true,...(typeof account==='string'?{account_scope:account}: {})}) as UnderstandingSnapshot&{history?:ProfileHistoryItem[];refresh_pending?:boolean;written_about?:WrittenAbout|null;item_sources?:ItemSources};const current=this.#account();if(revision!==this.#revision||current!==account)return
   const {history,refresh_pending,written_about,item_sources,...products}=snapshot
   this.#writtenAbout=written_about??null;this.#itemSources=item_sources??{}
   // Between compactions the stored profile may exceed the caps; presentation shows the newest entries of each kind.
   this.#products={...products,draft:products.draft?visibleProfile(products.draft):products.draft,...(products.last_success?{last_success:{...products.last_success,draft:visibleProfile(products.last_success.draft)}}:{})};this.#history=Array.isArray(history)?history:[];this.#refreshPending=refresh_pending===true;this.#presentationAccount=typeof account==='string'?account:undefined;this.#error=false;this.#loaded=true
   if(products.news_cleanup_pending)try{await this.host.news.clearSeededInterests();await this.operation({action:'confirm_cleanup'});this.#products.news_cleanup_pending=false}catch{/* Durable marker survives a failed write; retry on the next wake. */}}
  catch{const current=this.#account();if(revision!==this.#revision)return;const sameAccount=(typeof current==='string'?current:undefined)===this.#presentationAccount,retained=sameAccount?this.#products.last_success:null;this.#products={...emptyUnderstanding(),last_success:retained??null};this.#history=sameAccount?this.#history:[];this.#refreshPending=false;this.#error=true;this.#loaded=false}
 }
 /** Read-only published versions, newest first; compact enough for every state projection. */
 #historyView(){return this.#history.map(item=>({generated_at:item.generated_at,generation_version:item.generation_version,about:item.draft.about?.text.slice(0,240)??null,work:item.draft.work.map(work=>work.title).slice(0,6),interests:item.draft.interests.map(interest=>interest.text).slice(0,8),unavailable_sources:item.unavailable_sources}))}
 /** The products were read for the current account: only then does an empty draft mean the profile is empty rather than unknown. */
 get loaded(){return this.#loaded}
 profileSnapshot(){
  const runs=this.job.runs().sort((a,b)=>b.started_at.localeCompare(a.started_at)),active=runs.filter(run=>!run.ended_at),latest=runs.find(run=>run.ended_at&&run.outcome!=='cancelled')
  // A queued refresh is an accepted request that has not started a run yet; last_attempt_at comes from the job ledger.
  // A run stopped by shutdown says nothing: the status follows the last run that reached an outcome.
  const status=active.length?'working':this.#error||latest?.outcome==='failed'?'failed':this.#products.profile_pending?'working':this.#refreshPending?'queued':this.#products.draft?'ready':'idle'
  return {status,draft:this.#products.draft,written_about:this.#writtenAbout,item_sources:this.#itemSources,last_success:this.#products.last_success,history:this.#historyView(),last_attempt_at:runs[0]?.started_at??null,last_success_at:this.#products.generated_at??this.#history[0]?.generated_at??null,needs_update:this.#products.profile_needs_update===true,sources:this.#products.sources,processing:runs.slice(0,5).map(run=>({started_at:run.started_at,status:run.outcome??'running',model_calls:run.model_calls,tool_calls:0}))}}
 /** Forget profile entries by the names shown; later publications drop them as well. */
 async suppressProfile(section:'about'|'work'|'interests'|'keywords',names:string[]){await this.operation({action:'profile.suppress',section,names});await this.reload();this.host.connectionChanged()}
 /** Write (or, with empty text, clear) the user's own introduction. */
 async writeAbout(about:string,expectedVersion:number){const result=await this.operation({action:'profile.about',about,expected_version:expectedVersion}) as {version:number};await this.reload();this.host.connectionChanged();return result}
 /** Full read-only publication history for an explicit client request. */
 async profileHistory(limit=10){if(!this.enabled)return {items:[]};const account=this.#account();return await this.operation({action:'profile.history',limit,...(typeof account==='string'?{account_scope:account}: {})})}
 contextSnapshot():ReturnType<WorkbenchContext['snapshot']>{
  const p=this.snapshot(),status=this.profileSnapshot().status
  const cards=p.suggestions.filter(item=>item.kind==='goal'||item.kind==='idea').map(item=>({id:item.id,candidate_id:item.id,tab:item.kind==='goal'?'goals' as const:'ideas' as const,title:item.title,body:item.body,why:null,next:null,refs:item.refs.map(ref=>({...ref,label:p.sources.find(source=>source.id===ref.entry_id)?.label??'来源'})),sources:understandingSourceTags(item.refs,p.sources)}))
  return {status,candidate_count:cards.length,recap:{text:null,projects:p.projects.filter(item=>item.relation==='participating'&&item.status==='current').map(item=>({name:item.name,line:item.summary}))},empty_reason:cards.length?null:'no_eligible_sources',empty_reasons:{ideas:'no_eligible_sources',goals:'no_eligible_sources'},cards}
 }
 async adopt(id:string){
  await this.host.life.refresh()
  const receipt=this.host.life.receipt('understanding-adopt:'+id);if(receipt)return receipt
  const life=this.host.life.snapshot(),prior=[...life.todos,...life.ideas,...life.goals].find(todo=>todo.source_suggestion_id===id)
  if(prior)return {id:prior.id,version:prior.version}
  await this.reload();const item=this.#products.suggestions.find(item=>item.id===id);if(!item||item.kind==='action')throw Error('card_not_found')
  const captured=this.#captured(item);if(captured){await this.operation({action:'dismiss',id});await this.reload();return {id:captured.id,version:captured.version}}
  const sources=understandingSourceTags(item.refs,this.#products.sources),source=this.#source(item)
  const guard=()=>{if(!this.#products.suggestions.some(current=>current.id===id&&canonicalJson(current)===canonicalJson(item)))throw Error('candidate_stale_source')}
  const result=await this.host.life.mutate({op:'from_suggestion',...(source?{source}:{}),suggestion_id:id,title:item.title,note:item.body,kind:item.kind==='goal'?'goal':item.kind==='idea'?'idea':'todo',due:item.due,sources,provenance_refs:item.refs.map(ref=>ref.entry_id),todo_id:item.todo_id},'understanding-adopt:'+id,guard)
  await this.operation({action:'dismiss',id});await this.reload();return result
 }
 async refresh(){await this.refreshProjectState(true);await this.operation({action:'refresh'});await this.host.scheduledTaskTick();await this.reload();this.host.connectionChanged()}

 async projects(refs:readonly {evidence_id:string}[]){
  const roots=this.host.sourceProjectRoots(refs.map(ref=>ref.evidence_id)),groups=new Map<string,Awaited<ReturnType<typeof inspectProject>>&{evidence_ids:string[]}>()
  for(const root of [...new Set(roots.map(row=>row.root))].slice(0,8)){
   const project=await inspectProject(root),existing=groups.get(project.id),evidence_ids=roots.filter(row=>row.root===root).map(row=>row.evidence_id)
   groups.set(project.id,existing?{...existing,evidence_ids:[...new Set([...existing.evidence_ids,...evidence_ids])],commits:[...new Map([...existing.commits,...project.commits].map(c=>[c.id,c])).values()].slice(0,30),unmerged:[...new Map([...existing.unmerged,...project.unmerged].map(c=>[c.id,c])).values()].slice(0,30)}:{...project,evidence_ids})
  }
  return [...groups.values()]
 }
 async operation(request:ProcessingRequest){const memory=this.host.options.memory();if(!memory?.sourceProcessing)throw Error('source_processing_unavailable');return memory.sourceProcessing(request)}
 async refreshProjectState(force=false){
  if(!force&&this.host.sourceProcessingNow()-this.#lastGitCheck<60000)return
  this.#lastGitCheck=this.host.sourceProcessingNow()
  const rows=this.host.sourceProjectRoots(),roots=[...new Set(rows.map(row=>row.root))]
  if(this.#gitOffset>=roots.length)this.#gitOffset=0
  for(const root of roots.slice(this.#gitOffset,this.#gitOffset+8)){
   const project=await inspectProject(root),fingerprint=createHash('sha256').update(canonicalJson(project)).digest('hex'),ids=rows.filter(row=>row.root===root).map(row=>row.evidence_id)
   for(let n=0;n<ids.length;n+=512)await this.operation({action:'project_state',ids:ids.slice(n,n+512),fingerprint})
  }
  this.#gitOffset+=8
 }
 /**
  * Admission (retire, claim) and execution share the job's single flight, for the tick and for a direct runBatch alike,
  * so shutdown can wait for whichever stage is in flight and two callers never work the same batch.
  */
 /** Called when the host opens: a closed agent admits nothing until then. */
 async open(){
  this.job.open()
  // Before the job ledger each batch ran as a task under a built-in schedule rule. One an older version left unfinished
  // ends here, whoever controls it; its reply had no effect outside the fenced ledger writes, so an undelivered one is
  // simply dropped.
  for(const legacy of this.host.tasks.list())if(legacy.trigger?.schedule_id.startsWith('builtin-source-'))try{
   if(legacy.phase!=='completed'&&legacy.phase!=='cancelled')await this.host.cancelTask('processing-retired:'+legacy.id,{task_id:legacy.id,goal_revision:legacy.goal_revision,control_revision:legacy.control_revision},legacy.controller)
   const pending=this.host.tasks.get(legacy.id).pending_delivery;if(pending)await this.host.tasks.finishDelivery(legacy.id,pending)
  }catch{/* tried again on the next start */}
 }
 /** Stops admission, aborts the batch in flight and waits for it. The abort stays in force until the next open. */
 close(){return this.job.close()}
 /** Resolves when the batch being admitted or processed, if any, has finished. */
 idle(){return this.job.idle()}
 async tick(){
  const memory=this.host.options.memory();if(!memory?.sourceProcessing||!memory.sourceProcessingConsumer)return
  if(!this.host.sourceProcessingForegroundBusy())await this.refreshProjectState()
  await this.reload()
  const job=this.job;if(job.busy||job.stopped)return
  let processed=false
  const admission=job.launch(async()=>{
   // No pipeline is behind a run that is still active here: an earlier process stopped mid-batch. Derived writes are
   // fenced and idempotent, so the run is settled from the ledger.
   for(const run of job.activeRuns())await this.#recover(run)
   if(job.stopped||this.host.sourceProcessingForegroundBusy()||!job.ready())return
   const status=await this.operation({action:'status',hold_below:SOURCE_PROCESSING_CADENCE.pendingChanges}) as {active_batch:ProcessingBatch|null;reconciliation_required:boolean;pending_changes?:number;immediate?:boolean}
   const active=status.active_batch
   if(active&&(status.reconciliation_required||active.task_id))await this.operation({action:'retire',batch_id:active.id,task_id:active.task_id,run_id:active.run_id,reason:active.task_id?'task_terminal':'no_task_dispatched'})
   if(!this.#admit(status))return
   const batch=await this.operation({action:'claim',local_day:new Date().toLocaleDateString('en-CA',{timeZone:effectiveTimezone(this.host.snapshot().settings)})}) as ProcessingBatch|null
   if(!batch){
    // A claim scans a bounded number of pages: nothing organizable in them, but more beyond, is not a drained queue.
    if((await this.operation({action:'status'}) as {pending_changes?:number}).pending_changes){this.#draining=true;processed=true;return}
    // Drained (or held nothing this provider may organize): the round ends and the window starts.
    if(this.#draining||status.pending_changes){this.#draining=false;this.#drainedAt=this.host.sourceProcessingNow()}
    return
   }
   if(job.stopped)return
   this.#draining=true
   processed=true;await this.#process(await job.start(batch.id,batch.provider))
  })
  // Detached: a tick never waits for a batch. A rejected admission is retried by the next tick.
  void admission.then(()=>{if(processed&&!job.stopped)void this.host.scheduledTaskTick().catch(()=>{/* the next tick retries */})},error=>{this.#failure=error instanceof Error?error.message:'processing_admission_failed'})
 }
 /** Processes one claimed batch to its end and returns its finished run. Failure is an outcome, never a rejection. */
 async runBatch(batch:ProcessingBatch):Promise<JobRun>{
  const job=this.job;if(job.busy||job.stopped)throw Error('processing_busy')
  let run:JobRun|undefined
  await job.launch(async()=>{run=await job.start(batch.id,batch.provider);await this.#process(run)})
  return job.getRun(run!.run_id)
 }
 /** The batch still belongs to this run, under the current recipe and source authorization. */
 async valid(run:JobRun){
  if(run.ended_at)return false
  try{const result=batchResult.parse(await this.operation({action:'batch',batch_id:run.subject}));return result.valid&&result.batch.provider===run.tag&&result.batch.run_id===run.run_id&&result.batch.task_id==='pipeline:'+run.run_id&&['bound','completed'].includes(result.batch.status)}catch{return false}
 }
 /** Settles a run that has no pipeline behind it. A batch the ledger already committed is a success whose receipt was lost; anything else failed. */
 async #recover(run:JobRun){
  let committed=false
  try{const state=batchResult.parse(await this.operation({action:'batch',batch_id:run.subject}));committed=state.batch.status==='completed'&&state.batch.run_id===run.run_id}catch{/* an unknown batch never committed */}
  await this.#end(run,committed?'completed':'failed')
 }
 /** Fixed steps: bind the batch, publish what it yields, commit it. The ledger's owner ids fence every write. */
 async #process(run:JobRun){
  const owner={batch_id:run.subject,task_id:'pipeline:'+run.run_id,run_id:run.run_id}
  // The model authorization and the lifetime this batch started under must still hold when it commits.
  const memory=this.host.options.memory(),consumer=memory?.sourceProcessingConsumer?.(),signal=this.job.signal
  let outcome:JobOutcome='failed';this.#failure=null
  try{
   signal.throwIfAborted()
   // The same batch and recipe always map to the same run; one that already ended is not run again.
   if(run.ended_at)throw Error('processing_run_ended')
   const status=await this.operation({action:'status'}) as {recipe:string}
   if(status.recipe!==run.tag)throw Error('processing_recipe_changed')
   await this.operation({action:'bind',...owner})
   await this.operation({action:'read',batch_id:owner.batch_id})
   // Without a profile writer the batch is only accounted for; with one, nothing commits before a durable publication.
   if(memory?.sourceProcessingProfile)await this.compose(run,owner)
   const state=batchResult.parse(await this.operation({action:'batch',batch_id:owner.batch_id}))
   signal.throwIfAborted()
   if(!state.valid||!consumer||consumer!==this.host.options.memory()?.sourceProcessingConsumer?.())throw Error('processing_context_unavailable')
   if(memory?.sourceProcessingProfile&&!state.published)throw Error('processing_incomplete')
   const result=await this.operation({action:'commit',...owner,topics:[]}) as {applied:boolean}
   if(!result.applied)throw Error('processing_context_unavailable')
   outcome='completed'
  }catch(error){this.#failure=error instanceof Error?error.message:'processing_failed'
   // Stopped by shutdown: that says nothing about the batch, so it neither counts as a failure nor backs off.
   if(signal.aborted)outcome='cancelled'}
  try{await this.#end(run,outcome)}catch{/* the next tick settles a run left active */}
  try{await this.reload()}catch{/* presentation reloads on the next tick */}
 }
 /** Last pipeline failure code, for diagnostics only. */
 #failure:string|null=null
 get lastFailure(){return this.#failure}
 async #end(run:JobRun,outcome:JobOutcome){
  await this.job.finish(run.run_id,outcome)
  const status=await this.operation({action:'status'}) as {active_batch:ProcessingBatch|null}
  if(status.active_batch?.id===run.subject){const batch=status.active_batch;await this.operation({action:'retire',batch_id:batch.id,task_id:batch.task_id,run_id:batch.run_id,reason:batch.task_id?'task_terminal':'no_task_dispatched'})}
 }
 /** Publishes what the batch yields: products, appended profile entries and, when one is due, a compaction. */
 compose(run:JobRun,owner:{batch_id:string;task_id:string;run_id:string}){
  return withUsageContext({feature:'profile',runId:run.run_id,trigger:'scheduled'},async()=>{
   const memory=this.host.options.memory(),generate=memory?.sourceProcessingProfile?.bind(memory);if(!generate)throw Error('profile_generation_unavailable')
   const batch=batchResult.parse(await this.operation({action:'batch',batch_id:owner.batch_id})).batch
   const processingRefs=batch.items
   const original=originalSchema.parse(await this.operation({action:'evidence',refs:processingRefs,...owner}))
   const previous=await this.operation({action:'profile',batch_id:owner.batch_id}) as {revision:number;draft:ProfileDraft|null}
   const inputs=(items:z.infer<typeof originalSchema>['items']):ProfileInput[]=>items.map(item=>item.source_kind==='conversation'||item.source_kind==='user_correction'?{id:item.evidence_id,version:item.version,content:item.text,origin:item.source_kind==='user_correction'||item.locator.startsWith(PROFILE_STATEMENT_LOCATOR)?'stated':'inferred',observed_at:item.observed_at,source:{project:'Conversation',document:item.locator}}:item.source_kind==='file'?{id:item.evidence_id,version:item.version,content:item.text,origin:'inferred',source:{project:'资料',document:item.locator}}:profileSourceInput({id:item.evidence_id,hash:item.version,raw_text:item.text,observed_at:item.observed_at,source_kind:item.source_kind as 'im'|'mail',source_id:item.locator,source_metadata:item.source_metadata as EvidenceRecord['source_metadata']},4000))
   const entries=inputs(original.items)
   // The model authorization this batch was claimed under must still be the current one at every step.
   const consumer=memory?.sourceProcessingConsumer?.()
   const signal=AbortSignal.any([this.job.signal,AbortSignal.timeout(600000)]),authorize=async()=>{signal.throwIfAborted();if(!consumer||consumer!==this.host.options.memory()?.sourceProcessingConsumer?.()||!await this.valid(this.job.getRun(run.run_id)))throw Error('processing_context_unavailable')}
   const projects=await this.projects(processingRefs),projectStamp=canonicalJson(projects),todoContext=await memory?.sourceProcessingTodoContext?.()
   const authorizeWithProjects=async()=>{await authorize();await todoContext?.authorize();if(canonicalJson(await this.projects(processingRefs))!==projectStamp)throw Error('project_context_changed')}
   for(const entry of entries){const project=projects.find(p=>p.evidence_ids.includes(entry.id));if(project&&entry.source){entry.source.project=project.name;entry.source.document=basename(entry.source.document)}}
   await this.reload()
   const modelCall=async(maxTokens:number)=>{await this.job.reserve(run.run_id,maxTokens)}
   original.items.forEach((item,index)=>{entries[index]!.identity_key=item.source_key})
   const identities=(await this.operation({action:'identities',...owner,refs:processingRefs}) as {items:ProductGenerationContext['identities']}).items
   const previousProducts=await this.operation({action:'products',include_dismissed:true}) as UnderstandingSnapshot
   // Anyone can write an issue that mentions the user, so GitHub informs Profile but never proposes Workbench items.
   const offered=entries.filter((_,index)=>original.items[index]!.source_metadata?.provider!=='github')
   const products=batch.profile_only||!memory?.sourceProcessingProducts?undefined:entries.length&&!offered.length?{projects:[],suggestions:[]}:await memory.sourceProcessingProducts(offered,{projects,identities:identities??[],previous:previousProducts,corrections:this.#products.corrections,timezone:effectiveTimezone(this.host.snapshot().settings),todos:todoContext?.todos??[]},signal,authorizeWithProjects,modelCall)
   let profileEntries=entries,observations:ProfileObservation[]|undefined,profileContextKey:string|undefined,profileRefs=processingRefs,deferProfile=false,unchangedProfile=false
   // Append between compactions: the observe call proposes new entries and the host appends them. A compaction runs on the
   // first generation, a rebuild, a manual refresh, an oversized kind, or once per new local day after appends.
   let candidates:ProfileCandidates|undefined,compaction:string|null=null,stats:Record<string,number>={}
   const localDay=new Date().toLocaleDateString('en-CA',{timeZone:effectiveTimezone(this.host.snapshot().settings)})
   if(memory?.sourceProcessingObserve){
    if(!batch.profile_only){
    const observed=await memory.sourceProcessingObserve(entries,signal,authorizeWithProjects,modelCall,previous.draft)
    const indexed:ProcessingObservation[]=observed.observations.map(item=>({...item,refs:[...new Map(item.refs.flatMap(ref=>processingRefs.filter(original=>original.evidence_id===ref.entry_id)).map(ref=>[canonicalJson(ref),ref])).values()]}))
    candidates=observed.candidates;stats={...observed.stats}
    await authorizeWithProjects()
    await this.operation({action:'observe',...owner,refs:processingRefs,observations:indexed})
    }
    const context=await this.operation({action:'profile_context',...owner,local_day:localDay}) as z.infer<typeof originalSchema>&{observations:ProcessingObservation[];refs:typeof processingRefs;key:string;ready:boolean;unchanged:boolean;compaction:string|null}
    compaction=context.compaction??null
    if(compaction){
     const grouped=new Map<string,ProfileInput>();for(const entry of inputs(context.items)){const existing=grouped.get(entry.id);grouped.set(entry.id,existing?{...existing,content:existing.content+'\n\n'+entry.content}:entry)}
     // A daily, oversized or manual compaction must rewrite even when the observation selection is unchanged.
     profileEntries=[...grouped.values()];profileRefs=[...new Map([...processingRefs,...context.refs].map(ref=>[canonicalJson(ref),ref])).values()];profileContextKey=context.key;deferProfile=!context.ready;unchangedProfile=context.unchanged&&!['daily','oversize','manual'].includes(compaction)
     // Rehydrate current original slices; cached observations are never used as factual text.
     observations=context.observations.map(item=>({...item,refs:item.refs.map(ref=>({entry_id:ref.evidence_id,version:context.items.find(original=>original.evidence_id===ref.evidence_id)!.version}))}))
    }
   }
   // A deferred compaction still keeps this batch's candidates: they are appended now and compacted later.
   if(compaction&&deferProfile&&!batch.profile_only){compaction=null;profileContextKey=undefined;deferProfile=false;profileRefs=processingRefs}
   const append=!!memory?.sourceProcessingObserve&&!compaction
   const empty:ProfileDraft={about:null,work:[],interests:[]}
   const candidateDraft:ProfileDraft={...empty,work:candidates?.work??[],interests:candidates?.interests??[],...(candidates?.keywords.length?{keywords:candidates.keywords}:{})}
   let draft:ProfileDraft
   if(append)draft=candidateDraft
   else if(deferProfile||unchangedProfile&&!candidates)draft=previous.draft??empty
   else{
    // This batch's candidates join the stored entries first, so the compaction sees them; an empty result keeps that merged
    // profile (the host never replaces an existing profile with nothing).
    const base=candidates?appendProfileEntries(previous.draft??empty,candidateDraft,new Date().toISOString()).draft:previous.draft
    const {stats:compacted,...result}=await generate(profileEntries,signal,authorizeWithProjects,modelCall,observations,base)
    const generated=result as ProfileDraft
    draft=!generated.about&&!generated.work.length&&!generated.interests.length&&!generated.keywords?.length&&base?base:generated;stats={...stats,...compacted}
   }

   await authorizeWithProjects()
   const result=await this.operation({action:'publish',...owner,expected_revision:previous.revision,draft,refs:profileRefs,product_refs:processingRefs,local_day:localDay,...(append?{profile_mode:'append' as const}:{}),...(Object.keys(stats).length?{profile_stats:stats}:{}),...(profileContextKey?{profile_context_key:profileContextKey,...(deferProfile?{defer_profile:true}:{})}:{}),...(products?{products}:{})});await this.reload();this.host.understandingProductsChanged();return result
  })
 }
}
