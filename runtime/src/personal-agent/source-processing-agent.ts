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
import type {ScheduleRun} from './scheduled-tasks.js'
import type {ProfileInput,ProfileDraft,ProfileObservation,ProfileCandidates} from './profile-warmup.js'
import type {ProfileHistoryItem} from '../memory-substrate/source-processing.js'
import {appendProfileEntries,visibleProfile} from './profile-entries.js'
import {PROFILE_STATEMENT_LOCATOR} from '../memory-substrate/profile-statement.js'

const batchResult=z.object({batch:z.custom<ProcessingBatch>(),valid:z.boolean(),observed:z.boolean().optional(),published:z.boolean().optional()})
const originalSchema=z.object({items:z.array(processingRefSchema.and(z.object({source_key:z.string(),text:z.string(),version:z.string(),source_kind:z.string(),observed_at:z.string(),locator:z.string(),source_metadata:z.record(z.string(),z.unknown()).nullable()})))})

/** Runs each claimed source batch through fixed steps in this process. Uses the ScheduleRun ledger for budget, backoff and history, and the scheduler wake; owns no timer. */
export class SourceProcessingAgent{
 constructor(readonly host:PersonalAgentHost){}
 #products=emptyUnderstanding();#history:ProfileHistoryItem[]=[];#refreshPending=false;#revision=0;#error=false;#lastGitCheck=0;#gitOffset=0
 get enabled(){return !!this.host.options.memory()?.sourceProcessing}
 #source(item:UnderstandingProducts['suggestions'][number]){const anchor=item.anchor,ref=anchor&&item.refs.find(ref=>ref.entry_id===anchor.entry_id);return anchor?.quote&&ref?{candidate_id:item.id,refs:[{...ref,version:String(ref.version),quote:anchor.quote}]}:undefined}
 #captured(item:UnderstandingProducts['suggestions'][number]){
  const life=this.host.life.snapshot(),rows=item.kind==='goal'?life.goals:item.kind==='idea'?life.ideas:life.todos,source=this.#source(item)
  return rows.find(row=>row.source_suggestion_id===item.id||(!item.todo_id&&source&&lifeEvidenceMatches(source.refs,[...(row.workbench_source?.refs??[]),...(row.suggestion_source?.refs??[])])))
 }
 #account(){const feishu:unknown=this.host.snapshot().feishu;return typeof feishu==='object'&&feishu!==null&&'account_id' in feishu?feishu.account_id:undefined}
 snapshot(){const products=structuredClone(this.#products);products.suggestions=products.suggestions.filter(item=>item.kind!=='action'&&!this.#captured(item));return products}
 #presentationAccount:string|undefined
 setPresentationAccount(account:string|undefined){if(account!==this.#presentationAccount){this.#products=emptyUnderstanding();this.#history=[];this.#refreshPending=false;this.#error=false;this.#revision++;this.#presentationAccount=account}}
 async reload(){
  if(!this.enabled)return
  const account=this.#account()
  const revision=++this.#revision
  try{const snapshot=await this.operation({action:'products',presentation:true,...(typeof account==='string'?{account_scope:account}: {})}) as UnderstandingSnapshot&{history?:ProfileHistoryItem[];refresh_pending?:boolean};const current=this.#account();if(revision!==this.#revision||current!==account)return
   const {history,refresh_pending,...products}=snapshot
   // Between compactions the stored profile may exceed the caps; presentation shows the newest entries of each kind.
   this.#products={...products,draft:products.draft?visibleProfile(products.draft):products.draft,...(products.last_success?{last_success:{...products.last_success,draft:visibleProfile(products.last_success.draft)}}:{})};this.#history=Array.isArray(history)?history:[];this.#refreshPending=refresh_pending===true;this.#presentationAccount=typeof account==='string'?account:undefined;this.#error=false
   if(products.news_cleanup_pending)try{await this.host.news.clearSeededInterests();await this.operation({action:'confirm_cleanup'});this.#products.news_cleanup_pending=false}catch{/* Durable marker survives a failed write; retry on the next wake. */}}
  catch{const current=this.#account();if(revision!==this.#revision)return;const sameAccount=(typeof current==='string'?current:undefined)===this.#presentationAccount,retained=sameAccount?this.#products.last_success:null;this.#products={...emptyUnderstanding(),last_success:retained??null};this.#history=sameAccount?this.#history:[];this.#refreshPending=false;this.#error=true}
 }
 /** Read-only published versions, newest first; compact enough for every state projection. */
 #historyView(){return this.#history.map(item=>({generated_at:item.generated_at,generation_version:item.generation_version,about:item.draft.about?.text.slice(0,240)??null,work:item.draft.work.map(work=>work.title).slice(0,6),interests:item.draft.interests.map(interest=>interest.text).slice(0,8),unavailable_sources:item.unavailable_sources}))}
 profileSnapshot(){
  const active=this.host.schedules.activeRuns().filter(run=>run.processing),terminal=this.host.schedules.terminalRuns().filter(run=>run.processing),runs=[...active,...terminal].sort((a,b)=>b.claimed_at.localeCompare(a.claimed_at)),latest=terminal.sort((a,b)=>b.claimed_at.localeCompare(a.claimed_at))[0]
  // A queued refresh is an accepted request that has not started a run yet; last_attempt_at comes from the run ledger.
  const status=active.length?'working':this.#error||latest?.terminal_summary?.outcome==='failed'?'failed':this.#products.profile_pending?'working':this.#refreshPending?'queued':this.#products.draft?'ready':'idle'
  return {status,draft:this.#products.draft,last_success:this.#products.last_success,history:this.#historyView(),last_attempt_at:runs[0]?.claimed_at??null,last_success_at:this.#products.generated_at??this.#history[0]?.generated_at??null,needs_update:this.#products.profile_needs_update===true,sources:this.#products.sources,processing:runs.slice(0,5).map(run=>({started_at:run.claimed_at,status:run.terminal_summary?.outcome??'running',model_calls:run.processing?.model_calls??0,tool_calls:run.processing?.calls.length??0}))}}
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
  * The one batch being admitted or processed. Admission (retire, claim) and execution share this owner, for the tick
  * and for a direct runBatch alike, so shutdown can wait for whichever stage is in flight and two callers never work
  * the same batch.
  */
 #running:Promise<void>|undefined;#abort=new AbortController();#stopped=false
 /** Called when the host opens: a closed agent admits nothing until then. */
 open(){if(this.#stopped){this.#abort=new AbortController();this.#stopped=false}}
 /** Stops admission, aborts the batch in flight and waits for it. The abort stays in force until the next open. */
 async close(){this.#stopped=true;this.#abort.abort();try{await this.#running}catch{/* the run is settled on the next start */}}
 /** Resolves when the batch being admitted or processed, if any, has finished. */
 idle(){return this.#running??Promise.resolve()}
 #launch(work:()=>Promise<void>):Promise<void>{
  const running=work().finally(()=>{if(this.#running===running)this.#running=undefined})
  this.#running=running;return running
 }
 async tick(){
  const memory=this.host.options.memory();if(!memory?.sourceProcessing||!memory.sourceProcessingConsumer)return
  if(!this.host.sourceProcessingForegroundBusy())await this.refreshProjectState()
  await this.reload()
  const rule=await this.host.schedules.ensureSourceProcessing(this.host.options.userScope)
  if(this.#running||this.#stopped)return
  let processed=false
  const admission=this.#launch(async()=>{
   // No pipeline is behind a run that is still active here: an earlier process stopped mid-batch, or an older version
   // left it bound to a task. Derived writes are fenced and idempotent, so the run is settled from the ledger.
   for(const run of this.host.schedules.activeRuns().filter(run=>run.processing))await this.#recover(run)
   if(this.#stopped||this.host.sourceProcessingForegroundBusy()||Date.parse(this.host.schedules.get(rule.id).processing!.next_attempt)>this.host.sourceProcessingNow())return
   const status=await this.operation({action:'status'}) as {active_batch:ProcessingBatch|null;reconciliation_required:boolean}
   const active=status.active_batch
   if(active&&(status.reconciliation_required||active.task_id))await this.operation({action:'retire',batch_id:active.id,task_id:active.task_id,run_id:active.run_id,reason:active.task_id?'task_terminal':'no_task_dispatched'})
   const batch=await this.operation({action:'claim',local_day:new Date().toLocaleDateString('en-CA',{timeZone:this.host.snapshot().settings.timezone??'UTC'})}) as ProcessingBatch|null
   if(!batch||this.#stopped)return
   processed=true;await this.#process(await this.host.schedules.claimSourceProcessing(rule.id,batch.id,batch.provider))
  })
  // Detached: a tick never waits for a batch. A rejected admission is retried by the next tick.
  void admission.then(()=>{if(processed&&!this.#stopped)void this.host.scheduledTaskTick().catch(()=>{/* the next tick retries */})},error=>{this.#failure=error instanceof Error?error.message:'processing_admission_failed'})
 }
 /** Processes one claimed batch to its end and returns its finished run. Failure is an outcome, never a rejection. */
 async runBatch(batch:ProcessingBatch):Promise<ScheduleRun>{
  if(this.#running||this.#stopped)throw Error('processing_busy')
  let run:ScheduleRun|undefined
  await this.#launch(async()=>{
   const rule=await this.host.schedules.ensureSourceProcessing(this.host.options.userScope)
   run=await this.host.schedules.claimSourceProcessing(rule.id,batch.id,batch.provider);await this.#process(run)
  })
  return this.host.schedules.getRun(run!.run_id)
 }
 /** The batch still belongs to this run, under the current recipe and source authorization. */
 async valid(run:ScheduleRun){
  if(!run.processing||run.stage==='terminal')return false
  try{const result=batchResult.parse(await this.operation({action:'batch',batch_id:run.processing.batch_id}));return result.valid&&result.batch.provider===run.processing.recipe&&result.batch.run_id===run.run_id&&result.batch.task_id===run.task_id&&['bound','completed'].includes(result.batch.status)}catch{return false}
 }
 /**
  * Settles a run that has no pipeline behind it. A batch the ledger already committed is a success whose receipt was
  * lost; anything else failed. A task an older version bound to the run is ended with it.
  */
 async #recover(run:ScheduleRun){
  let committed=false
  try{const state=batchResult.parse(await this.operation({action:'batch',batch_id:run.processing!.batch_id}));committed=state.batch.status==='completed'&&state.batch.run_id===run.run_id}catch{/* an unknown batch never committed */}
  if(run.task_id&&!run.task_id.startsWith('pipeline:'))try{
   const task=this.host.tasks.get(run.task_id)
   if(task.phase!=='completed'&&task.phase!=='cancelled')await this.host.cancelTask('processing-retired:'+run.run_id,{task_id:task.id,goal_revision:task.goal_revision,control_revision:task.control_revision},{kind:'nova'})
   // The built-in reply had no effect outside these fenced writes, so an undelivered one is simply dropped.
   const pending=this.host.tasks.get(run.task_id).pending_delivery;if(pending)await this.host.tasks.finishDelivery(run.task_id,pending)
  }catch{/* a retired task record needs no settling */}
  await this.#end(run,committed?'completed':'failed')
 }
 /** Fixed steps: bind the batch, publish what it yields, commit it. The ledger's owner ids fence every write. */
 async #process(claimed:ScheduleRun){
  const owner={batch_id:claimed.processing!.batch_id,task_id:'pipeline:'+claimed.run_id,run_id:claimed.run_id}
  // The model authorization and the lifetime this batch started under must still hold when it commits.
  const memory=this.host.options.memory(),consumer=memory?.sourceProcessingConsumer?.(),signal=this.#abort.signal
  let outcome:'completed'|'failed'='failed';this.#failure=null
  try{
   signal.throwIfAborted()
   const run=await this.host.schedules.bindTask(claimed.run_id,owner.task_id)
   const status=await this.operation({action:'status'}) as {recipe:string}
   if(status.recipe!==run.processing!.recipe)throw Error('processing_recipe_changed')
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
  }catch(error){this.#failure=error instanceof Error?error.message:'processing_failed'}
  try{await this.#end(this.host.schedules.getRun(claimed.run_id),outcome)}catch{/* the next tick settles a run left active */}
  try{await this.reload()}catch{/* presentation reloads on the next tick */}
 }
 /** Last pipeline failure code, for diagnostics only. */
 #failure:string|null=null
 get lastFailure(){return this.#failure}
 async #end(run:ScheduleRun,outcome:'completed'|'failed'){
  if(!run.processing)return
  if(!run.terminal_summary)await this.host.schedules.markFinished(run.run_id,{outcome,text:outcome==='completed'?'Source batch processed':'Source batch deferred',evidence_refs:[],published:true})
  const status=await this.operation({action:'status'}) as {active_batch:ProcessingBatch|null}
  if(status.active_batch?.id===run.processing.batch_id){const batch=status.active_batch;await this.operation({action:'retire',batch_id:batch.id,task_id:batch.task_id,run_id:batch.run_id,reason:batch.task_id?'task_terminal':'no_task_dispatched'})}
 }
 /** Publishes what the batch yields: products, appended profile entries and, when one is due, a compaction. */
 compose(run:ScheduleRun,owner:{batch_id:string;task_id:string;run_id:string}){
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
   const signal=AbortSignal.any([this.#abort.signal,AbortSignal.timeout(600000)]),authorize=async()=>{signal.throwIfAborted();if(!consumer||consumer!==this.host.options.memory()?.sourceProcessingConsumer?.()||!await this.valid(this.host.schedules.getRun(run.run_id)))throw Error('processing_context_unavailable')}
   const projects=await this.projects(processingRefs),projectStamp=canonicalJson(projects),todoContext=await memory?.sourceProcessingTodoContext?.()
   const authorizeWithProjects=async()=>{await authorize();await todoContext?.authorize();if(canonicalJson(await this.projects(processingRefs))!==projectStamp)throw Error('project_context_changed')}
   for(const entry of entries){const project=projects.find(p=>p.evidence_ids.includes(entry.id));if(project&&entry.source){entry.source.project=project.name;entry.source.document=basename(entry.source.document)}}
   await this.reload()
   const modelCall=async(maxTokens:number)=>{await this.host.schedules.reserveSourceProcessingModelCall(run.run_id,maxTokens)}
   original.items.forEach((item,index)=>{entries[index]!.identity_key=item.source_key})
   const identities=(await this.operation({action:'identities',...owner,refs:processingRefs}) as {items:ProductGenerationContext['identities']}).items
   const previousProducts=await this.operation({action:'products',include_dismissed:true}) as UnderstandingSnapshot
   const products=!batch.profile_only&&memory?.sourceProcessingProducts?await memory.sourceProcessingProducts(entries,{projects,identities:identities??[],previous:previousProducts,corrections:this.#products.corrections,timezone:this.host.snapshot().settings.timezone??'UTC',todos:todoContext?.todos??[]},signal,authorizeWithProjects,modelCall):undefined
   let profileEntries=entries,observations:ProfileObservation[]|undefined,profileContextKey:string|undefined,profileRefs=processingRefs,deferProfile=false,unchangedProfile=false
   // Append between compactions: the observe call proposes new entries and the host appends them. A compaction runs on the
   // first generation, a rebuild, a manual refresh, an oversized kind, or once per new local day after appends.
   let candidates:ProfileCandidates|undefined,compaction:string|null=null,stats:Record<string,number>={}
   const localDay=new Date().toLocaleDateString('en-CA',{timeZone:this.host.snapshot().settings.timezone??'UTC'})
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
