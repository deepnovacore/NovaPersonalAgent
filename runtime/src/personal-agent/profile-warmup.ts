import {createHash} from 'node:crypto'
import {z} from 'zod'
import {BoundedJsonStore} from '../storage/bounded-json.js'
import {versionSchema} from './contracts.js'
import type {MemoryEntry} from '../memory/entry.js'
import {interestDisplayText,legacyInterestParts,PROFILE_INTEREST_DETAIL_MAX,PROFILE_INTEREST_LABEL_MAX} from './display-contract.js'
const refs=z.array(z.object({entry_id:z.string().min(1).max(256),version:versionSchema}).strict()).min(1).max(8)
/** A stored/model interest in either shape. Legacy `{text}` derives label/detail; structured `{label, detail}` derives text; a stored superset re-derives text from label/detail. */
export const profileInterestSchema=z.object({text:z.string().trim().min(1).max(160).optional(),label:z.string().trim().min(1).max(PROFILE_INTEREST_LABEL_MAX).optional(),detail:z.string().trim().max(PROFILE_INTEREST_DETAIL_MAX).optional(),refs}).strict()
 .refine(item=>item.label!==undefined||item.text!==undefined&&item.text.length<=100,{message:'interest_label_or_text_required'})
 .transform(({text,label,detail,refs}):{text:string;label:string;detail:string;refs:typeof refs}=>{
  const parts=label!==undefined?{label,detail:detail??''}:legacyInterestParts(text!)
  return {text:label!==undefined?interestDisplayText(parts):text!,...parts,refs}
 })
export const profileDraftSchema=z.object({
 about:z.object({text:z.string().trim().min(1).max(2600),refs:z.array(refs.element).min(1).max(64)}).strict().nullable(),
 work:z.array(z.object({title:z.string().trim().min(1).max(80),text:z.string().trim().min(1).max(500),refs}).strict()).max(6).default([]),
 /** Reads the structured `{label, detail}` shape and the legacy one-line `{text}` shape; always yields all three so `text` readers keep working. */
 interests:z.array(profileInterestSchema).max(8),
 /** Short topic labels from the writer. Optional so profiles stored before keywords existed still parse. */
 keywords:z.array(z.object({text:z.string().trim().min(2).max(24),refs}).strict()).max(6).optional(),
}).strict()
export type ProfileDraft=z.infer<typeof profileDraftSchema>
export type ProfileInput=Pick<MemoryEntry,'id'|'version'|'content'|'origin'> & {identity_key?:string;observed_at?:string;source?:{project:string;document:string;kind?:'im'|'mail';relation?:'self'|'addressed'|'participant';sender_id?:string;sender_name?:string;thread_id?:string;message_id?:string;parent_id?:string;root_id?:string;upper_message_id?:string;recipient_ids?:string[];mention_ids?:string[]}}
export interface ProfileObservation {kind:'people'|'work'|'style';text:string;refs:{entry_id:string;version:ProfileInput['version']}[]}
/** The previously published profile as read-only continuity: tone and vocabulary only, never evidence and never citable. */
export interface ProfileContinuity {generated_at:string|null;about:string|null;work:{title:string;text:string}[];interests:string[]}
export type ProfileGenerator=(entries:readonly ProfileInput[],signal:AbortSignal,observations?:readonly ProfileObservation[],continuity?:ProfileContinuity)=>Promise<z.input<typeof profileDraftSchema>>
export interface ProfileOutcome {outcome:'ok'|'timeout'|'aborted'|'schema'|'evidence'|'consent'|'provider'|'persist';latency_ms:number;items:number}
export interface ProfileWarmupOptions {participants?:boolean;report?:(outcome:ProfileOutcome)=>void;timeoutMs?:number;backoffMs?:readonly number[];minIntervalMs?:number}
/** Raise this whenever the way a profile is generated changes: drafts written by an older pipeline are then replaced whole instead of being mixed into the new one. */
export const PROFILE_GENERATION_VERSION='understanding-v10'
const diskSchema=z.object({key:z.string(),generation_version:z.string().default(''),participants:z.boolean().default(false),news_cleanup_pending:z.boolean().default(false),draft:profileDraftSchema.nullable(),started_at:z.number().nonnegative().default(0),generated_at:z.number().nonnegative().default(0),last_attempt_at:z.string().nullable().default(null),stage:z.number().int().min(0).max(3).default(0),automatic_day:z.string().regex(/^$|^legacy$|^\d{4}-\d{2}-\d{2}$/).default('legacy')})
const localDay=(at:number)=>{const date=new Date(at);return [date.getFullYear(),String(date.getMonth()+1).padStart(2,'0'),String(date.getDate()).padStart(2,'0')].join('-')}
const nextDay=(at:number)=>{const date=new Date(at);date.setHours(24,0,0,0);return date.getTime()}
interface Ref {entry_id:string;version:ProfileInput['version']}
const inputKey=(entries:readonly ProfileInput[])=>entries.length?createHash('sha256').update(JSON.stringify({generation_version:PROFILE_GENERATION_VERSION,entries})).digest('hex'):''
const factCount=(draft:ProfileDraft)=>(draft.about?1:0)+draft.work.length+draft.interests.length
const classify=(error:unknown,signal:AbortSignal,controller:AbortController):ProfileOutcome['outcome']=>{
 if(controller.signal.aborted)return 'aborted'
 if(signal.aborted)return 'timeout'
 if(error instanceof z.ZodError)return 'schema'
 const message=error instanceof Error?error.message:''
 return message==='invalid_profile_evidence'?'evidence':message==='processing_consent_required'?'consent':message==='profile_persist_failed'?'persist':'provider'
}
/** Disposable suggestions only: never writes profile facts, news preferences, or consent. */
export class ProfileWarmup{
 #openError=false
 #deferGeneration=false
 #store:BoundedJsonStore<z.infer<typeof diskSchema>>;#cache:z.infer<typeof diskSchema>={key:'',generation_version:PROFILE_GENERATION_VERSION,participants:false,news_cleanup_pending:false,draft:null,started_at:0,generated_at:0,last_attempt_at:null,stage:0,automatic_day:''}
 #entries:ProfileInput[]=[];#eligible:ProfileInput[]=[];#key='';#opened=false
 #abort=new AbortController();#run:Promise<void>|undefined;#runEntries:ProfileInput[]=[];#writes:Promise<void>=Promise.resolve()
 #stale=false;#timer:ReturnType<typeof setTimeout>|undefined;#firstChangeAt=0;#lastRunAt=0;#failures=0;#failedKey='';#withdrawals=0;#withdrawnDuringRun=new Set<string>()
 readonly #participants:boolean;readonly #timeoutMs:number;readonly #minIntervalMs:number;readonly #report:((outcome:ProfileOutcome)=>void)|undefined
 constructor(path:string,readonly generate:ProfileGenerator|undefined,readonly changed:()=>void,options:ProfileWarmupOptions={}){
  this.#store=new BoundedJsonStore(path,diskSchema);this.#report=options.report;this.#participants=options.participants===true
  this.#timeoutMs=options.timeoutMs??180_000;this.#minIntervalMs=options.minIntervalMs??300_000
 }
 async open({deferGeneration=false}:{deferGeneration?:boolean}={}){this.#deferGeneration=deferGeneration;
  try{this.#cache=await this.#store.read(this.#cache);this.#openError=false}
  catch{
   // This is a disposable suggestion cache. Unknown quota fails closed; explicit retry may repair it.
   this.#openError=true;this.#cache={...this.#cache,automatic_day:localDay(Date.now())}
  }
  // A draft that was written while other people's messages were read cannot outlive that switch: facts grounded in them leave disk with it.
  if(this.#cache.participants&&!this.#participants){this.#cache={...this.#cache,key:'',draft:null,participants:false,news_cleanup_pending:true,started_at:0,generated_at:0,stage:0};await this.#persist(this.#cache)}
  if(this.#cache.automatic_day==='legacy')this.#cache.automatic_day=this.#cache.generated_at?localDay(this.#cache.generated_at):''
  this.#lastRunAt=this.#cache.generated_at
  // A draft written by an older pipeline stays visible until the new pipeline replaces it whole; with no draft there is nothing to replace, so the ordinary schedule applies.
  this.#stale=this.#cache.draft!==null&&this.#cache.generation_version!==PROFILE_GENERATION_VERSION;this.#opened=true
 }
 /** Shared by automatic warmup and source-processing composition; claim before any model call. */
 async claimAutomaticUpdate():Promise<boolean>{
  if(!this.#opened||this.#deferGeneration||this.#cache.automatic_day>=localDay(Date.now()))return false
  this.#cache={...this.#cache,automatic_day:localDay(Date.now())}
  try{await this.#persist(this.#cache)}catch{this.#openError=true;this.changed();throw Error('profile_persist_failed')}
  this.changed();return this.#opened
 }
 startGeneration(){if(!this.#opened)return;this.#deferGeneration=false;this.#schedule()}
 async close(){this.#opened=false;clearTimeout(this.#timer);this.#abort.abort();await this.#run;await this.#writes}
 #persist(cache:z.infer<typeof diskSchema>){const write=this.#writes.then(()=>this.#store.write(cache));this.#writes=write.catch(()=>{/* The caller reports a failed persistence attempt. */});return write}
 async clear(){this.invalidate();this.#cache={key:'',generation_version:PROFILE_GENERATION_VERSION,participants:false,news_cleanup_pending:this.#cache.news_cleanup_pending,draft:null,started_at:0,generated_at:0,last_attempt_at:this.#cache.last_attempt_at,stage:0,automatic_day:this.#cache.automatic_day};await this.#run;await this.#persist(this.#cache)}
 // A source file keeps its facts while it is re-read (its version moves); a stated memory must match exactly because a correction replaces it.
 #grounded(ref:Ref,entries:readonly ProfileInput[]){return entries.some(e=>e.id===ref.entry_id&&(e.source&&!e.source.kind?true:(e.source!==undefined||e.origin==='stated')&&e.version===ref.version))}
 #prune(draft:ProfileDraft,entries:readonly ProfileInput[]):ProfileDraft|null{
  const keep=(fact:{refs:Ref[]})=>fact.refs.every(ref=>this.#grounded(ref,entries))
  const pruned={about:draft.about&&keep(draft.about)?draft.about:null,work:draft.work.filter(keep),interests:draft.interests.filter(keep),...(draft.keywords?{keywords:draft.keywords.filter(keep)}:{})}
  return factCount(pruned)?pruned:null
 }
 /** Only consent withdrawal and explicit clearing discard the draft wholesale; source churn goes through update(). */
 invalidate(){clearTimeout(this.#timer);this.#timer=undefined;this.#firstChangeAt=0;this.#abort.abort();this.#entries=[];this.#eligible=[];this.#key='';this.#failures=0;this.#failedKey=''}
 snapshot(){
  const draft=this.#cache.draft&&this.#prune(this.#cache.draft,this.#eligible)
  // Refresh status is independent of the usable draft; failures keep grounded content visible.
  const queued=!this.#run&&!this.#openError&&!(this.#failures&&this.#failedKey===this.#key)&&(this.#timer!==undefined||this.#deferGeneration&&!!this.#key&&this.#cache.key!==this.#key)
  const status=this.#run?'working' as const:this.#openError||this.#failures&&this.#failedKey===this.#key?'failed' as const:draft?'ready' as const:queued?'queued' as const:'idle' as const
  return {status,automatic_available:this.#cache.automatic_day<localDay(Date.now()),last_attempt_at:this.#cache.last_attempt_at,draft:draft?structuredClone(draft):null,sources:this.#entries.map(e=>({id:e.id,version:e.version,label:e.source?e.source.document?`${e.source.project}/${e.source.document}`:e.source.project:'你提供的信息'}))}}
 /** Set on disk together with the purge of a draft written with other people's messages, and kept until the caller confirms that what was derived from the draft is gone too. */
 newsCleanupPending():boolean{return this.#cache.news_cleanup_pending}
 async confirmNewsCleanup(){if(!this.#cache.news_cleanup_pending)return;this.#cache={...this.#cache,news_cleanup_pending:false};await this.#persist(this.#cache)}
 retainedEvidenceIds():string[]{
  const draft=this.#cache.draft
  return [...new Set([...(draft?.about?.refs??[]),...(draft?.work.flatMap(item=>item.refs)??[]),...(draft?.interests.flatMap(item=>item.refs)??[]),...(draft?.keywords?.flatMap(item=>item.refs)??[])].map(ref=>ref.entry_id).concat(this.#runEntries.filter(input=>input.source?.kind).map(input=>input.id)))]
 }
 update(entries:readonly ProfileInput[]){
  const usable=entries.filter(e=>e.version!==null&&e.content.trim())
  this.#eligible=[...usable]
  const selected=[...usable.filter(e=>!e.source).slice(-16),...usable.filter(e=>e.source?.kind&&e.source.relation!=='participant').slice(0,96),...(this.#participants?usable.filter(e=>e.source?.relation==='participant').slice(0,32):[]),...usable.filter(e=>e.source&&!e.source.kind).slice(0,24)]
   .map(e=>({id:e.id,version:e.version,content:e.content.slice(0,1500),origin:e.origin,...(e.observed_at?{observed_at:e.observed_at}:{}),...(e.source?{source:e.source}:{})})).sort((a,b)=>a.id.localeCompare(b.id))
  const key=inputKey(selected)
  if(key!==this.#key){
   this.#key=key;this.#entries=selected
   // Nothing the running call can cite is still eligible, so its answer would be discarded anyway.
   if(this.#run&&!this.#runEntries.some(entry=>this.#grounded({entry_id:entry.id,version:entry.version},this.#eligible)))this.#abort.abort()
  }
  // Facts whose evidence is momentarily absent (a root still warming up, a file mid re-read) are hidden by snapshot(), not deleted.
  this.#schedule()
 }
 /**
  * Called after the user withdraws a source, with every source id that is still eligible (read synchronously, so a
  * superseded memory refresh cannot leave stale eligibility). Facts it grounded leave disk as well as the view.
  */
 async forgetUnavailable(eligibleSources:ReadonlySet<string>){
  const withdrawn=this.#eligible.filter(entry=>entry.source&&!eligibleSources.has(entry.id))
  for(const entry of [...withdrawn,...this.#runEntries.filter(entry=>entry.source&&!eligibleSources.has(entry.id))])this.#withdrawnDuringRun.add(entry.id)
  this.#entries=this.#entries.filter(entry=>!withdrawn.some(item=>item.id===entry.id));this.#eligible=this.#eligible.filter(entry=>!withdrawn.includes(entry));this.#key=inputKey(this.#entries);this.#withdrawals++
  const draft=this.#cache.draft
  const pruned=draft&&this.#prune(draft,this.#eligible)
  if(draft&&(!pruned||factCount(pruned)!==factCount(draft)))this.#cache={...this.#cache,key:pruned?this.#cache.key:'',draft:pruned}
  // Queued behind any in-flight draft write, so the pruned cache is what stays on disk.
  await this.#persist(this.#cache);this.changed()
 }
 #schedule(){
  clearTimeout(this.#timer);this.#timer=undefined
  if(this.#deferGeneration||!this.#opened||!this.#key||this.#run||!this.generate)return
  if(!this.#stale&&this.#cache.key===this.#key)return
  const now=Date.now(),sourced=this.#entries.some(entry=>entry.source)
  if(!this.#firstChangeAt)this.#firstChangeAt=now
  let due=this.#stale?now:sourced?this.#firstChangeAt+5*60_000:now
  if(this.#cache.draft)due=Math.max(due,this.#lastRunAt+this.#minIntervalMs)
  if(this.#stale)due=now
  // Count attempts, including failures; clock rollback and restart cannot grant another turn.
  if(this.#cache.automatic_day>=localDay(now))due=Math.max(due,nextDay(now))
  if(due<=now){void this.refresh(false,true);return}
  this.#timer=setTimeout(()=>{this.#timer=undefined;void this.refresh(false,true)},due-now)
  this.#timer.unref()
 }
 refresh(retry=false,automatic=false):Promise<void>{
  clearTimeout(this.#timer);this.#timer=undefined;this.#firstChangeAt=0
  if(this.#run)return this.#run
  if(this.#deferGeneration||!this.#opened||!this.#key||!this.generate)return Promise.resolve()
  if(automatic&&this.#cache.automatic_day>=localDay(Date.now())){this.#schedule();return Promise.resolve()}
  if(retry)this.#failures=0
  else if(!this.#stale&&this.#cache.key===this.#key)return Promise.resolve()
  // An explicit refresh, or the first one after the pipeline changed, replaces the draft whole: nothing the previous pipeline wrote is carried into the new draft.
  const whole=retry||this.#stale
  const key=this.#key,entries=structuredClone(this.#entries),controller=new AbortController(),started=Date.now()
  this.#abort=controller;this.#runEntries=entries;this.#lastRunAt=started;this.#withdrawnDuringRun=new Set()
  // Durable attempt time: a failed or interrupted refresh is still visible as an attempt, never as a success.
  this.#cache={...this.#cache,last_attempt_at:new Date(started).toISOString()}
  void this.#persist(this.#cache).catch(()=>undefined)
  const signal=AbortSignal.any([controller.signal,AbortSignal.timeout(this.#timeoutMs)])
  let outcome:ProfileOutcome={outcome:'ok',latency_ms:0,items:0}
  const run=(async()=>{
   let cancel:()=>void=()=>{/* Assigned when the abort listener is installed. */}
   try{
    if(automatic&&!await this.claimAutomaticUpdate())return
    signal.throwIfAborted()
    const result=await Promise.race([this.generate!(entries,signal),new Promise<never>((_,reject)=>{cancel=()=>reject(Error('warmup_aborted'));signal.addEventListener('abort',cancel,{once:true});if(signal.aborted)cancel()})])
    signal.throwIfAborted()
    // Facts citing anything outside this call's inputs are invented; drop them and keep the grounded rest.
    // Evidence withdrawn while the call ran stays withdrawn even if the same id (a re-digested project) is eligible again.
    const draft=this.#prune(profileDraftSchema.parse(result),entries.filter(entry=>!this.#withdrawnDuringRun.has(entry.id)))
    if(!draft)throw Error('invalid_profile_evidence')
    outcome.items=factCount(draft)
    const current=this.#prune(draft,this.#eligible)
    // A reply that leaves about out keeps the previous one only while every entry it cites is unchanged; a re-read source may now say something else.
    const previousAbout=this.#cache.draft?.about,kept=!whole&&previousAbout?.refs.every(ref=>!this.#withdrawnDuringRun.has(ref.entry_id)&&this.#eligible.some(e=>e.id===ref.entry_id&&e.version===ref.version&&!e.source?.kind))?previousAbout:null
    if(current&&!current.about&&kept)current.about=kept
    if(current&&this.#cache.draft&&!whole){
     const unchanged=(fact:{refs:Ref[]})=>fact.refs.every(ref=>!this.#withdrawnDuringRun.has(ref.entry_id)&&this.#eligible.some(e=>e.id===ref.entry_id&&e.version===ref.version&&!e.source?.kind))
     // A newly verified message draft may retire an old plan even when its original message still exists.
     current.work=[...current.work,...this.#cache.draft.work.filter(fact=>unchanged(fact)&&!current.work.some(item=>item.title===fact.title))].slice(0,6)
     current.interests=[...current.interests,...this.#cache.draft.interests.filter(fact=>unchanged(fact)&&!current.interests.some(item=>item.text===fact.text))].slice(0,8)
    }
    if(!this.#opened)return
    if(!current){this.#failures=0;this.#failedKey='';return}
    // Installed before the write so a withdrawal arriving mid-write prunes this draft and queues its own write after it.
    const previous=this.#cache,cache={key,generation_version:PROFILE_GENERATION_VERSION,participants:this.#participants,news_cleanup_pending:this.#cache.news_cleanup_pending,draft:current,started_at:this.#cache.started_at,generated_at:started,last_attempt_at:this.#cache.last_attempt_at,stage:3,automatic_day:this.#cache.automatic_day},withdrawals=this.#withdrawals;this.#cache=cache
    try{await this.#persist(cache)}catch{
     // A rollback must not bring back facts withdrawn since the previous draft was captured.
     if(this.#cache===cache){const kept=withdrawals===this.#withdrawals?previous.draft:previous.draft&&this.#prune(previous.draft,this.#eligible);this.#cache={...previous,key:kept?previous.key:'',draft:kept}}
     throw Error('profile_persist_failed')
    }
    this.#failures=0;this.#failedKey='';this.#stale=false;this.#openError=false
   }catch(error){
    outcome={...outcome,outcome:classify(error,signal,controller)}
    if(this.#opened&&outcome.outcome!=='aborted'){this.#failures++;this.#failedKey=key}
   }
   finally{signal.removeEventListener('abort',cancel);outcome.latency_ms=Date.now()-started}
  })()
  this.#run=run;this.changed()
  void run.finally(()=>{
   this.#run=undefined;this.#runEntries=[]
   try{this.#report?.(outcome)}catch{/* Reporting never changes the draft. */}
   if(!this.#opened)return
   this.#schedule();this.changed()
  })
  return run
 }
}
