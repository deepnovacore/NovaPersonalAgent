import type {UnifiedRetrievalResult,RetrievedEvidenceResult} from '../memory/retrieval.js'
import {createHmac,randomBytes,randomUUID,timingSafeEqual} from 'node:crypto'
import {z} from 'zod'
import type {JsonValue} from '../core/events.js'
import type {PersonalAgentHost} from './host.js'
import type {ScheduledRunGrant} from './scheduled-run-authority.js'
import {scheduleHash} from './scheduled-tasks.js'
import type {MessageOrigin} from '../memory-substrate/message-window.js'
import type {MessageFetch} from './host.js'
import {digestWindow,MAX_DIGEST_CALLS,type DigestBudget,type MessageDigester,type MessageDigestWindow} from './message-digest.js'
const sectionSchema=z.enum(['todos','goals','tasks','profile','projects','messages'])
const DAY_MS=86400000
/** The longest message window a run may read. */
const MAX_WINDOW_DAYS=31
const SKIPPED_SHOWN=20
const windowSchema=z.object({since:z.string(),before:z.string(),source:z.enum(['feishu','phone']).optional()}).strict()
/** How long a scheduled run waits for an on-demand Feishu pull before reading what is cached. */
const FETCH_BUDGET_MS=60_000
export type AppContextSection=z.infer<typeof sectionSchema>
export interface AppContextPage{
 section:AppContextSection
 owner_task_id:string
 consumer:string|null
 items:(Record<string,JsonValue>&{id:string;version:string|number})[]
 next_cursor:string|null
 coverage:{complete:boolean;omitted:number;truncated:boolean;collection_version:string}
 evidence_refs:string[]
 observed_at:string
 /** Messages only: the fixed time window and what was folded, cached, called, skipped or not readable. */
 window?:{since:string;before:string;source?:MessageOrigin;stats:MessageDigestWindow['stats'];skipped_total:number;skipped:MessageDigestWindow['skipped'];fetch?:MessageFetch[]}
}
export interface AppContextReadOptions {last_days?:number;source?:MessageOrigin;digester?:MessageDigester;signal?:AbortSignal}
export class ScheduledAppContext{
 constructor(readonly host:PersonalAgentHost){}
 readonly #budgets=new Map<string,{budget:DigestBudget;queue:Promise<unknown>}>()
 /** Cursors are model-visible; this process-local key makes sure only cursors this host issued come back. */
 readonly #cursorKey=randomBytes(32)
 #sign(runId:string,payload:string){return createHmac('sha256',this.#cursorKey).update(runId+'\u0000'+payload).digest('base64url')}
 async read(section:AppContextSection,cursor:string|null,grant:ScheduledRunGrant,options:AppContextReadOptions={}):Promise<AppContextPage>{
  section=sectionSchema.parse(section);this.host.scheduledAuthority.assert(grant,grant.fence)
  const context=this.host.schedules.getRun(grant.run_id).definition.context
  // Connected messages need the knowledge scope, as recent summaries and memory__evidence do; the processing grant then
  // decides which model receives them.
  if(!context[section==='profile'||section==='projects'?'memory':section==='messages'?'knowledge':section])throw Error('context_not_authorized')
  let offset=0,parsed:{section:AppContextSection;version:string;offset:number;window?:{since:string;before:string}|undefined}|undefined
  if(cursor){
   try{
    z.string().max(1024).parse(cursor)
    const envelope=z.object({p:z.string(),m:z.string()}).strict().parse(JSON.parse(Buffer.from(cursor,'base64url').toString('utf8')))
    const expected=Buffer.from(this.#sign(grant.run_id,envelope.p)),actual=Buffer.from(envelope.m)
    if(expected.length!==actual.length||!timingSafeEqual(expected,actual))throw Error('unsigned')
    parsed=z.object({section:sectionSchema,version:z.string(),offset:z.number().int().nonnegative(),window:windowSchema.optional()}).strict().parse(JSON.parse(envelope.p))
   }catch{throw Error('context_cursor_invalid: start with cursor null; otherwise copy next_cursor unchanged')}
   if(parsed.section!==section)throw Error('context_cursor_stale')
  }
  let window:{since:string;before:string;source?:MessageOrigin}|undefined,digest:MessageDigestWindow|undefined,fetched:MessageFetch[]|undefined
  if(section==='messages'){
   const now=(this.host.options.now?.()??new Date()).getTime(),days=z.number().int().min(1).max(MAX_WINDOW_DAYS).parse(options.last_days??7)
   window=parsed?.window??{since:new Date(now-days*DAY_MS).toISOString(),before:new Date(now).toISOString(),...(options.source?{source:options.source}:{})}
   // Even a cursor this host signed is checked: the window is bounded and never reaches past now.
   const since=Date.parse(window.since),before=Date.parse(window.before)
   if(!(since<before)||before-since>MAX_WINDOW_DAYS*DAY_MS||before>now+60000)throw Error('context_cursor_stale')
   // Later pages read the first page's projection: a pull still running in the background must not shift their offsets.
   const kept=parsed?this.#pages.get(grant.run_id)?.get(parsed.version):undefined
   if(parsed&&kept?.version===parsed.version){digest=kept.digest;fetched=kept.fetched}
   else{
    // On demand (12-11): the first page pulls what the cache is missing for this window. Nobody is there to choose
    // chats, so a scheduled run never widens a connector's chat scope (interactive: false).
    if(!parsed&&window.source!=='phone')fetched=await this.host.refreshMessages({since:window.since,before:window.before},FETCH_BUDGET_MS,{interactive:false})
    digest=await this.#messages(grant,window,options)
   }
  }
  const projection=digest?{items:digest.items,omitted:digest.stats.omitted,skipped:digest.skipped}:await this.#project(section as Exclude<AppContextSection,'messages'>,grant.consumer,grant.task_id),version=scheduleHash(projection)
  if(digest&&!parsed){const pages=this.#pages.get(grant.run_id)??new Map<string,{version:string;digest:MessageDigestWindow;fetched?:MessageFetch[]}>();// A second read with the same digests keeps the first one's pull outcome: its cursors still point here.
   if(!pages.has(version))pages.set(version,{version,digest,...(fetched?{fetched}:{})});this.#pages.set(grant.run_id,pages)}
  if(parsed){if(parsed.version!==version)throw Error('context_cursor_stale');offset=parsed.offset}
  if(offset>projection.items.length)throw Error('context_cursor_stale')
  const items=projection.items.slice(offset,offset+20),truncated=items.some(item=>item.truncated===true)
  // A page of message digests is cited once: the set is valid only while every digest in it is, and a digest only while
  // every message behind it (folded copies included) is readable.
  const memory=this.host.options.memory()
  const refs=async()=>{
   if(!digest)return ['app:'+section+':'+version]
   if(!items.length)return []
   if(!memory?.storeDigestSet)throw Error('messages_unavailable')
   return ['app:messages:'+await memory.storeDigestSet(items.map(item=>item.id))]
  }
  // Skipped batches are listed on the first page only, and at most a screenful; the count is always there.
  const skipped=digest&&offset===0?digest.skipped.slice(0,SKIPPED_SHOWN):[]
  const page:AppContextPage={section,owner_task_id:grant.task_id,consumer:grant.consumer,items,next_cursor:null,coverage:{complete:false,omitted:projection.omitted,truncated,collection_version:version},evidence_refs:[],observed_at:new Date().toISOString(),...(digest&&window?{window:{...window,stats:digest.stats,skipped_total:digest.skipped.length,skipped,...(fetched?.length?{fetch:fetched}:{})}}:{})}
  while(Buffer.byteLength(JSON.stringify(page))>30000&&items.length>1){items.pop();page.coverage.truncated=true}
  page.evidence_refs=await refs()
  const next=offset+items.length
  if(next<projection.items.length){const payload=JSON.stringify({section,version,offset:next,...(window?{window}:{})});page.next_cursor=Buffer.from(JSON.stringify({p:payload,m:this.#sign(grant.run_id,payload)})).toString('base64url')}
  // Messages: the last page speaks for the whole window (its projection is the first page's). Other sections: one page.
  page.coverage.complete=(digest!==undefined||offset===0)&&page.next_cursor===null&&page.coverage.omitted===0&&!page.coverage.truncated&&!digest?.skipped.length&&!fetched?.some(item=>item.status!=='fresh'||!!item.chats_left_out)
   // Connected messages are kept 30 days: a window reaching past that is missing what expired.
   &&!(window&&Date.parse(window.since)<(this.host.options.now?.()??new Date()).getTime()-30*DAY_MS)
  this.host.scheduledAuthority.assert(grant,grant.fence)
  if(!await this.validateRefs(page.evidence_refs,grant.consumer,grant.task_id))throw Error('context_authorization_changed')
  if(Buffer.byteLength(JSON.stringify(page))>32768)throw Error('context_capacity')
  await this.host.tasks.recordContextEvidence(grant.fence,randomUUID(),JSON.stringify(page),page.evidence_refs)
  if(digest&&items.length)this.#personalRead.add(grant.run_id)
  return page
 }
 /** Per run, each first page's projection by its version, so every read the run started pages on unchanged. */
 readonly #pages=new Map<string,Map<string,{version:string;digest:MessageDigestWindow;fetched?:MessageFetch[]}>>()
 readonly #personalRead=new Set<string>()
 /**
  * Whether this run has read the user's messages or raw evidence. From then on nothing it calls may carry text off this
  * computer (search, MCP servers): nobody is there to notice a message that tells the model to send itself somewhere.
  */
 personalRead(runId:string):boolean{return this.#personalRead.has(runId)}
 markPersonalRead(runId:string):void{this.#personalRead.add(runId)}
 /** One digest pass at a time per run, so concurrent pages never spend the call budget twice. */
 async #messages(grant:ScheduledRunGrant,window:{since:string;before:string;source?:MessageOrigin},options:AppContextReadOptions):Promise<MessageDigestWindow>{
  const memory=this.host.options.memory()
  if(!grant.consumer||!options.digester||!memory?.messageWindow||!memory.messageDigests||!memory.storeMessageDigest||!memory.storeDigestSet||!memory.digestSetsValid)throw Error('messages_unavailable')
  const source={messageWindow:memory.messageWindow.bind(memory),messageDigests:memory.messageDigests.bind(memory),storeMessageDigest:memory.storeMessageDigest.bind(memory)}
  // Budgets of finished runs are dropped here; a run that is still going keeps its count.
  for(const runId of new Set([...this.#budgets.keys(),...this.#pages.keys(),...this.#personalRead])){let finished=true;try{finished=this.host.schedules.getRun(runId).stage==='terminal'}catch{/* unknown run */}if(finished&&runId!==grant.run_id){this.#budgets.delete(runId);this.#pages.delete(runId);this.#personalRead.delete(runId)}}
  let entry=this.#budgets.get(grant.run_id)
  if(!entry){entry={budget:{used:0,limit:MAX_DIGEST_CALLS},queue:Promise.resolve()};this.#budgets.set(grant.run_id,entry)}
  const run=entry.queue.then(()=>digestWindow({source,digester:options.digester!,recipients:[grant.consumer!],since:window.since,before:window.before,...(window.source?{origin:window.source}:{}),budget:entry.budget,...(options.signal?{signal:options.signal}:{})}))
  entry.queue=run.catch(()=>undefined)
  return await run
 }
 /** Digest calls spent by a run so far; for diagnostics and tests. */
 digestCalls(runId:string):number{return this.#budgets.get(runId)?.budget.used??0}
 async validateTask(taskId:string,consumer:string|null,recipient=consumer):Promise<boolean>{
  for(const evidence of this.host.tasks.evidence(taskId).filter(item=>item.kind==='context')){
   let page:AppContextPage & {projection?:UnifiedRetrievalResult|RetrievedEvidenceResult}
   try{page=JSON.parse(evidence.content) as typeof page}catch{return false}
   if(page.projection){
    const memory=this.host.options.memory(),projection=page.projection
    if(Array.isArray(projection.entries))for(const entry of (projection as UnifiedRetrievalResult).entries){const row=await memory?.get?.(entry.entry_id);if(row?.status!=='active'||row.version!==entry.revision||!row.content.startsWith(entry.text))return false}
    const snippets=Array.isArray(projection.snippets)?(projection as UnifiedRetrievalResult).snippets:(projection as RetrievedEvidenceResult).evidence?[(projection as RetrievedEvidenceResult).evidence!]:[]
    for(const snippet of snippets){const row=await memory?.readEvidence?.(snippet.evidence_id);if(!row||!row.text.startsWith(snippet.text)||row.locator!==snippet.locator||row.observed_at!==snippet.observed_at)return false}
   }
   if(page.consumer!==consumer||!await this.validateRefs(evidence.refs,consumer,taskId)||recipient!==consumer&&!await this.validateRefs(evidence.refs,recipient,taskId))return false
  }
  return true
 }
 async validateRecord(section:'todos'|'goals',id:string,version:number,consumer:string|null):Promise<boolean>{
  const row=await this.host.life.authorizationRecord(section,id)
  if(row?.version!==version||row.source_changed)return false
  const sources=[...new Set([...(row.provenance_refs??[]),...(row.sources??[]).map(source=>source.evidence_id)])]
  if(row.auto_recorded&&!sources.length)return false
  for(const ref of sources)if(!consumer||!await this.host.options.memory()?.canReadConversationEvidence?.(ref,consumer))return false
  return true
 }
 async validateRefs(refs:readonly string[],consumer:string|null,taskId:string):Promise<boolean>{
  const memory=this.host.options.memory(),sets:string[]=[]
  for(const ref of refs){
   const match=/^app:(todos|goals|tasks|profile|projects):([a-f0-9]{64})$/.exec(ref),set=/^app:messages:([a-f0-9]{64})$/.exec(ref)
   if(match){if(scheduleHash(await this.#project(sectionSchema.exclude(['messages']).parse(match[1]),consumer,taskId))!==match[2])return false}
   else if(set)sets.push(set[1]!)
   else if(!consumer||!await memory?.canReadConversationEvidence?.(ref,consumer))return false
  }
  // All message pages are checked in one ledger call.
  for(let offset=0;offset<sets.length;offset+=128)if(!consumer||!memory?.digestSetsValid||!await memory.digestSetsValid(sets.slice(offset,offset+128),[consumer]))return false
  return true
 }
 async #project(section:Exclude<AppContextSection,'messages'>,consumer:string|null,taskId:string){
  await this.host.life.refresh()
  const items:AppContextPage['items']=[];let omitted=0
  if(section==='tasks'){
   for(const task of this.host.tasks.list().filter(task=>task.id!==taskId&&!task.trigger?.schedule_id.startsWith('builtin-source-')))items.push({id:task.id,version:task.control_revision+':'+task.goal_revision+':'+task.phase,status:task.phase,waiting:task.waiting_reason!==null,execution_route:task.execution_route??null})
  }else if(section==='profile'||section==='projects'){
   await this.host.sourceProcessingAgent.reload();const product=this.host.sourceProcessingAgent.snapshot()
   const entries=section==='projects'?product.projects:product.draft?[...(product.draft.about?[{id:'about',...product.draft.about}]:[]),...product.draft.work.map(({id:_,added_at:__,...item},index)=>({id:'work:'+index,...item})),...product.draft.interests.map(({id:_,added_at:__,...item},index)=>({id:'interest:'+index,...item}))]:[]
   for(const item of entries){if(!consumer||(await Promise.all(item.refs.map(ref=>this.host.options.memory()?.canReadConversationEvidence?.(ref.entry_id,consumer)??Promise.resolve(false)))).some(allowed=>!allowed)){omitted++;continue}items.push({...item,version:product.revision,suggested:true})}
  }else{
   for(const row of this.host.life.snapshot()[section]){
    const sources=[...new Set([...(row.provenance_refs??[]),...(row.sources??[]).map(source=>source.evidence_id)])]
    if(row.source_changed||row.auto_recorded&&!sources.length||sources.length&&(!consumer||(await Promise.all(sources.map(ref=>this.host.options.memory()?.canReadConversationEvidence?.(ref,consumer)??Promise.resolve(false)))).some(allowed=>!allowed))){omitted++;continue}
    const note=row.note.slice(0,900),criteria='success_criteria' in row?row.success_criteria.slice(0,600):null
    items.push({id:row.id,version:row.version,title:row.title,note,status:row.status,...('due'in row?{due:row.due,goal_id:row.goal_id}:{success_criteria:criteria}),truncated:note.length<row.note.length||('success_criteria'in row&&criteria!.length<row.success_criteria.length)})
   }
  }
  if(section==='todos'||section==='goals'){
   await this.host.sourceProcessingAgent.reload();const product=this.host.sourceProcessingAgent.snapshot()
   for(const item of product.suggestions.filter(item=>section==='goals'?item.kind==='goal':item.kind==='action'||item.kind==='progress')){if(!consumer||(await Promise.all(item.refs.map(ref=>this.host.options.memory()?.canReadConversationEvidence?.(ref.entry_id,consumer)??Promise.resolve(false)))).some(allowed=>!allowed)){omitted++;continue}items.push({id:item.id,title:item.title,note:item.body,due:item.due,todo_id:item.todo_id,kind:item.kind,version:product.revision,suggested:true,status:'suggested'})}
  }
  return {items,omitted}
 }
}
